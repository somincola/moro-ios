//
//  NotificationsViewModel.swift
//  moro
//
//  ViewModel for managing notifications data and state.
//

import Foundation
import Combine
import UIKit

struct NotificationBoostDialogTarget: Identifiable {
    let item: NotificationDisplayItem
    let status: Status
    let scope: MastodonNotificationScope

    var id: String { "\(item.id):\(status.id)" }
}

@MainActor
final class NotificationFeedStore: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private let apiClient: MastodonAPI
    private let coordinator: FeedCoordinator
    private let settings: AppSettings
    private var observer: AnyCancellable?
    private var deleted = Set<String>()
    private let snapshotStore: NotificationSnapshotStore
    private let snapshotSession: NotificationSnapshotStore.Session?
    private let automaticRefreshTTL: TimeInterval
    private let isOffline: @MainActor () -> Bool
    private var models: [MastodonNotificationScope: NotificationsViewModel] = [:]

    // A session-local interaction service publishes to its own coordinator. Only the
    // current snapshot lease can commit results or forward them to other post surfaces.
    let interactionClient: MastodonAPI
    let menuActionCenter: PostMenuActionCenter
    @Published var reply: Status?
    @Published var pendingBoost: NotificationDisplayItem?
    @Published var boostDialogTarget: NotificationBoostDialogTarget?
    private var inFlight: [String: NotificationPostAction] = [:]
    private var pendingUpdates: [String: NotificationInteractionUpdate] = [:]
    fileprivate private(set) var revision = 0
    private var settled: [String: [NotificationPostAction: (Int, NotificationInteractionUpdate)]] = [:]

    var isCurrent: Bool {
        guard let snapshotSession else { return false }
        return snapshotStore.isCurrent(snapshotSession)
    }

    /// A picker remains open across toggles. Resolve its captured row on each tap while
    /// keeping perform's stale-state rejection for one-shot swipe and confirmation actions.
    func performPickerAction(_ action: NotificationPostAction, on item: NotificationDisplayItem,
                             scope: MastodonNotificationScope) async -> Bool {
        guard let current = models[scope]?.notifications.first(where: { $0.id == item.id }),
              current.interactiveStatus?.id == item.interactiveStatus?.id else { return false }
        return await perform(action, on: current, scope: scope, confirmed: true)
    }

    @discardableResult
    func perform(_ action: NotificationPostAction, on item: NotificationDisplayItem,
                 scope: MastodonNotificationScope, confirmed: Bool = false) async -> Bool {
        guard isCurrent, let original = item.interactiveStatus,
              let current = models[scope]?.notifications.first(where: { $0.id == item.id }),
              let target = current.interactiveStatus, target.id == original.id,
              action.isAvailable(for: target) else { return false }
        if action == .reply {
            guard reply == nil else { return false }
            reply = target
            return true
        }
        guard inFlight[target.id] == nil else { return false }
        switch action {
        case .boost:
            guard original.reblogged == target.reblogged else { return false }
            if !target.reblogged, !confirmed, settings.askBeforeBoostingAPost {
                guard pendingBoost == nil else { return false }
                pendingBoost = current
                return true
            }
        case .favourite:
            guard original.favourited == target.favourited else { return false }
        case .bookmark:
            guard original.bookmarked == target.bookmarked else { return false }
        case .reply:
            break
        }

        inFlight[target.id] = action
        // Isolate the response channel for this request. A mismatched server response
        // must neither settle an optimistic value nor update a different pending row.
        let channel = FeedCoordinator(sessionID: snapshotSession?.id)
        let interactions = PostInteractionService(apiClient: interactionClient, feedCoordinator: channel)
        let observer = channel.updates.sink { [weak self] event in
            guard let self, self.isCurrent, case .post(let status) = event,
                  status.displayStatus.id == target.id, self.pendingUpdates[target.id] == nil else { return }
            let update = NotificationInteractionUpdate(status.displayStatus, action: action)
            self.pendingUpdates[update.id] = update
            for model in self.models.values { model.applyInteraction(update, settled: false) }
        }
        defer {
            observer.cancel()
            inFlight[target.id] = nil
            pendingUpdates[target.id] = nil
        }
        let start = revision
        let result = await interactions.confirmedToggle(action, on: target)
        guard isCurrent else { return false }
        pendingUpdates[target.id] = nil
        guard let result, !Task.isCancelled, !deleted.contains(target.id),
              (settled[target.id]?[action]?.0 ?? 0) <= start else {
            // Refreshes update rawNotifications underneath the optimistic overlay.
            for model in models.values { model.restoreConfirmedDisplay() }
            return false
        }
        let update = NotificationInteractionUpdate(result, action: action)
        commit(update)
        if coordinator.currentSession == snapshotSession?.id {
            coordinator.publishUpdate(.interaction(update))
        }
        return true
    }

    @discardableResult
    func requestBoost(
        on item: NotificationDisplayItem,
        scope: MastodonNotificationScope,
        currentUserID: String?
    ) async -> Bool {
        guard isCurrent, let original = item.interactiveStatus,
              let current = models[scope]?.notifications.first(where: { $0.id == item.id }),
              let target = current.interactiveStatus, target.id == original.id,
              NotificationPostAction.boost.isAvailable(for: target),
              inFlight[target.id] == nil,
              original.reblogged == target.reblogged else { return false }

        if settings.askBeforeBoostingAPost,
           QuoteButtonInfo.forStatus(target, currentUserID: currentUserID).isEnabled {
            guard boostDialogTarget == nil else { return false }
            boostDialogTarget = NotificationBoostDialogTarget(item: current, status: target, scope: scope)
            return true
        }
        return await perform(.boost, on: item, scope: scope)
    }

    func togglePin(_ status: Status) async {
        guard isCurrent else { return }
        let target = status.displayStatus
        let isPinned = target.pinned == true
        do {
            let updatedStatus = try await (
                isPinned
                    ? interactionClient.unpinStatus(id: target.id)
                    : interactionClient.pinStatus(id: target.id)
            )
            guard isCurrent else { return }
            if coordinator.currentSession == snapshotSession?.id {
                coordinator.publishUpdate(.post(updatedStatus))
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            AppFeedbackCenter.shared.showSuccess(
                isPinned ? MoroL10n.PostInteraction.unpinned : MoroL10n.PostInteraction.pinned
            )
        } catch {
            guard isCurrent else { return }
            AppFeedbackCenter.shared.showError(MoroL10n.PostInteraction.pinFailed)
            AppLogger.error("Failed to pin/unpin status from notifications: \(error)")
        }
    }

    @discardableResult
    func deleteStatus(_ status: Status) async -> Bool {
        guard isCurrent else { return false }
        let target = status.displayStatus
        do {
            try await interactionClient.deleteStatus(id: target.id)
            guard isCurrent else { return false }
            if coordinator.currentSession == snapshotSession?.id {
                coordinator.publishUpdate(.deletedPost(target.id))
            } else {
                incorporate(.deletedPost(target.id))
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        } catch {
            guard isCurrent else { return false }
            AppFeedbackCenter.shared.showError(MoroL10n.PostInteraction.deleteFailed)
            AppLogger.error("Failed to delete status from notifications: \(error)")
            return false
        }
    }

    private func commit(_ update: NotificationInteractionUpdate, persist: Bool = true) {
        guard !deleted.contains(update.id) else { return }
        revision += 1
        settled[update.id, default: [:]][update.action] = (revision, update)
        for model in models.values { model.applyInteraction(update, settled: true) }
        if persist, let snapshotSession { snapshotStore.applyInteraction(update, for: snapshotSession) }
    }

    private func incorporate(_ event: UpdatedElement) {
        // The app coordinator also persists when no inbox has been created yet.
        let persist = coordinator.notificationSnapshots !== snapshotStore
        switch event {
        case .interaction(let update):
            commit(update, persist: persist)
        case .deletedPost(let id):
            deleted.insert(id)
            settled[id] = nil
            pendingUpdates[id] = nil
            if pendingBoost?.effectiveStatusTarget?.id == id { pendingBoost = nil }
            if boostDialogTarget?.status.id == id { boostDialogTarget = nil }
            for model in models.values { model.restoreConfirmedDisplay() }
            if persist, let snapshotSession { snapshotStore.erasePost(id, for: snapshotSession) }
        default: break
        }
    }

    /// Reapply only actions which finished after this load began. A later fresh
    /// response may legitimately carry a newer value from another client.
    fileprivate func reconcile(_ items: inout [NotificationItem], since version: Int) {
        if !deleted.isEmpty {
            for index in items.indices where items[index].referencesAnyPost(in: deleted) {
                items[index].removeStatus()
            }
        }
        for index in items.indices {
            guard let status = items[index].status, let changes = settled[status.displayStatus.id] else { continue }
            var current = status
            for (revision, change) in changes.values where revision > version {
                current = change.applying(to: current)
            }
            items[index].status = current
        }
    }

    fileprivate func overlayPending(on model: NotificationsViewModel) {
        for update in pendingUpdates.values { model.applyInteraction(update, settled: false) }
    }

    init(apiClient: MastodonAPI, sessionID: String? = nil,
        snapshotStore: NotificationSnapshotStore? = nil, automaticRefreshTTL: TimeInterval = 300,
        feedCoordinator: FeedCoordinator? = nil,
        settings: AppSettings? = nil,
        isOffline: @escaping @MainActor () -> Bool = { NetworkMonitor.shared.isOffline }) {
        self.apiClient = apiClient
        let resolvedCoordinator = feedCoordinator ?? .shared
        self.coordinator = resolvedCoordinator
        self.settings = settings ?? .shared
        let client = (apiClient as? MastodonClient)?.sessionSnapshot() ?? apiClient
        interactionClient = client
        menuActionCenter = PostMenuActionCenter(apiClient: client, feedCoordinator: resolvedCoordinator)
        let snapshotStore = snapshotStore ?? .shared
        self.snapshotStore = snapshotStore
        self.snapshotSession = sessionID.map { snapshotStore.session(for: $0) }
        self.automaticRefreshTTL = automaticRefreshTTL
        self.isOffline = isOffline
        observer = coordinator.committedPosts.sink { [weak self] change in
            guard let self, self.isCurrent, change.session == self.snapshotSession?.id else { return }
            self.incorporate(change.event)
        }
    }

    func model(for scope: MastodonNotificationScope) -> NotificationsViewModel {
        if let model = models[scope] { return model }
        let model = NotificationsViewModel(apiClient: apiClient, scope: scope,
            snapshotStore: snapshotStore, snapshotSession: snapshotSession,
            automaticRefreshTTL: automaticRefreshTTL, isOffline: isOffline) { [weak self] item in
            guard let self else { return }
            for (otherScope, otherModel) in models where otherScope != scope {
                otherModel.removeDisplayItem(item)
            }
        }
        model.feed = self
        models[scope] = model
        return model
    }
}

struct NotificationFilterInsight: Equatable {
    let fetchedCount: Int
    let visibleCount: Int
    let hiddenByTypeCount: Int
    let hiddenByPolicyCount: Int
    let policy: AppSettings.NotificationPolicy

    static let empty = NotificationFilterInsight(
        fetchedCount: 0,
        visibleCount: 0,
        hiddenByTypeCount: 0,
        hiddenByPolicyCount: 0,
        policy: .anyone
    )

    var hiddenCount: Int {
        hiddenByTypeCount + hiddenByPolicyCount
    }

    var hidesEverything: Bool {
        fetchedCount > 0 && visibleCount == 0 && hiddenCount > 0
    }

    var hidesAnything: Bool {
        hiddenCount > 0
    }
}

@MainActor
final class NotificationsViewModel: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}


    enum LoadingState {
        case idle
        case loading
        case refreshing
        case loadingMore
        case loaded
        case error(Error)
    }

    @Published var notifications: [NotificationDisplayItem] = []
    @Published var loadingState: LoadingState = .idle
    /// True when the most recent load-more page failed; drives the inline retry footer.
    @Published var loadMoreFailed: Bool = false
    @Published private(set) var refreshFailed = false
    @Published private(set) var hasMore = true
    @Published private(set) var acceptingFollowRequestIDs: Set<String> = []
    @Published private(set) var rejectingFollowRequestIDs: Set<String> = []
    @Published private(set) var filterInsight: NotificationFilterInsight = .empty

    private let apiClient: MastodonAPI
    let scope: MastodonNotificationScope
    var instanceURL: URL? { apiClient.instanceURL }
    private var activationTask: Task<String?, Never>?
    private var refreshTask: Task<String?, Never>?
    private var currentMaxID: String?
    private var newestNotificationID: String?
    private var rawNotifications: [NotificationItem] = []
    fileprivate weak var feed: NotificationFeedStore?

    fileprivate func applyInteraction(_ update: NotificationInteractionUpdate, settled: Bool) {
        guard isCurrentSession else { return }
        if settled { update.apply(to: &rawNotifications) }
        for index in notifications.indices {
            guard let status = notifications[index].status, status.displayStatus.id == update.id else { continue }
            notifications[index].status = update.applying(to: status)
        }
    }

    fileprivate func restoreConfirmedDisplay() {
        rebuildDisplay(since: feed?.revision ?? 0)
    }

    private func rebuildDisplay(since revision: Int) {
        feed?.reconcile(&rawNotifications, since: revision)
        notifications = NotificationDisplayItem.consolidate(filterNotifications(rawNotifications))
        feed?.overlayPending(on: self)
    }
    private let prefetchCoordinator: StatusDetailPrefetchCoordinator
    private let detailPerfTracker: StatusDetailPerformanceTracker
    private let onFollowRequestResolved: ((NotificationDisplayItem) -> Void)?
    private let snapshotStore: NotificationSnapshotStore
    private let snapshotSession: NotificationSnapshotStore.Session?
    private let isOffline: @MainActor () -> Bool
    /// Opening the page, switching back to it or foregrounding refreshes only once the
    /// content is older than the TTL (or a check skipped offline is owed); unread
    /// notifications, signals and the reader's own refreshes always run.
    private var autoRefresh: AutoRefreshSchedule
    private var currentRefreshIsAutomatic = false
    private var didAttemptSnapshotRestore = false
    private var needsSnapshotRevalidation = false
    private var lastSuccessfulRefresh: Date?
    private var removedNotificationIDs: Set<String> = []

    // Cache for relationships to avoid repeated API calls
    private var relationshipCache: [String: Relationship] = [:]

    init(
        apiClient: MastodonAPI,
        scope: MastodonNotificationScope = .everything,
        prefetchCoordinator: StatusDetailPrefetchCoordinator? = nil,
        detailPerfTracker: StatusDetailPerformanceTracker? = nil,
        snapshotStore: NotificationSnapshotStore? = nil,
        snapshotSession: NotificationSnapshotStore.Session? = nil,
        automaticRefreshTTL: TimeInterval = 300,
        isOffline: @escaping @MainActor () -> Bool = { NetworkMonitor.shared.isOffline },
        onFollowRequestResolved: ((NotificationDisplayItem) -> Void)? = nil
    ) {
        self.apiClient = apiClient
        self.scope = scope
        self.prefetchCoordinator = prefetchCoordinator ?? .shared
        self.detailPerfTracker = detailPerfTracker ?? .shared
        self.onFollowRequestResolved = onFollowRequestResolved
        self.snapshotStore = snapshotStore ?? .shared
        self.snapshotSession = snapshotSession
        self.isOffline = isOffline
        self.autoRefresh = AutoRefreshSchedule(ttl: automaticRefreshTTL)
    }

    // MARK: - Public Methods

    @discardableResult
    func activate(forceRefresh: Bool = false) async -> String? {
        if let activationTask { return await activationTask.value }
        // The cached feed owns this request, so switching tabs cannot cancel its
        // initial load and leave the next visit waiting on a cancelled view task.
        let task = Task { @MainActor in
            switch self.loadingState {
            case .idle, .error:
                return await self.loadInitial()
            case .loaded:
                // Unread notifications are a signal: they skip the TTL and the failure
                // backoff, though not the connection (asking offline only fails).
                let offline = self.isOffline()
                let due = self.autoRefresh.shouldRefresh(isOffline: offline)
                guard due || (forceRefresh && !offline) else { return nil }
                return await self.startRefresh(automatic: true)
            case .loading, .refreshing, .loadingMore:
                return nil
            }
        }
        activationTask = task
        defer { activationTask = nil }
        return await task.value
    }

    @discardableResult
    func loadInitial() async -> String? {
        guard isCurrentSession else { return nil }
        // Allow retrying from .error (the empty-state retry button calls this); only bail
        // out when a load is already in flight.
        switch loadingState {
        case .idle, .error:
            break
        default:
            return nil
        }

        loadingState = .loading
        refreshFailed = false

        let revision = feed?.revision ?? 0
        if !didAttemptSnapshotRestore {
            didAttemptSnapshotRestore = true
            if let snapshotSession,
                let snapshot = await snapshotStore.load(for: snapshotSession, scope: scope),
                isCurrentSession {
                rawNotifications = snapshot.notifications
                newestNotificationID = snapshot.newestID
                currentMaxID = snapshot.olderCursor
                hasMore = snapshot.hasMore
                relationshipCache = snapshot.relationships
                needsSnapshotRevalidation = true
                rebuildDisplay(since: revision)
                loadingState = .loaded
                // Disk hydration is never a read acknowledgement or a reason to
                // skip this launch's first network refresh, even for an empty snapshot.
                return await performRefresh()
            }
        }
        guard isCurrentSession else { return nil }

        do {
            let items = try await apiClient.fetchNotifications(
                maxID: nil,
                sinceID: nil,
                limit: 30,
                scope: scope
            )
            guard isCurrentSession else { return nil }
            rawNotifications = items
            rebuildDisplay(since: revision)
            currentMaxID = items.last?.paginationCursor
            newestNotificationID = items.first?.id
            hasMore = items.count >= 30
            lastSuccessfulRefresh = Date()
            autoRefresh.recordSuccess()
            await persistSnapshot()
            guard isCurrentSession else { return nil }
            loadingState = .loaded
            return items.first?.id
        } catch {
            loadingState = .error(error)
            return nil
        }
    }

    /// A refresh the reader asked for (`automatic` false: it also ends any failure backoff)
    /// or one a signal started while the list is showing.
    @discardableResult
    func refresh(automatic: Bool = false) async -> String? {
        if !automatic { autoRefresh.resetBackoff() }
        if let refreshTask { return await refreshTask.value }
        // A pull while opening the page is still loading joins that request instead of
        // finding the feed busy and ending at once.
        if let activationTask { return await activationTask.value }
        return await startRefresh(automatic: automatic)
    }

    private func startRefresh(automatic: Bool) async -> String? {
        if let refreshTask { return await refreshTask.value }
        currentRefreshIsAutomatic = automatic
        // SwiftUI can cancel a refresh action as its content changes. Keep the
        // cached feed's request alive and let concurrent callers share its result.
        let task = Task {
            if !self.didAttemptSnapshotRestore, case .idle = self.loadingState {
                return await self.loadInitial()
            }
            return await self.performRefresh()
        }
        refreshTask = task
        defer { refreshTask = nil }
        return await task.value
    }

    private func performRefresh() async -> String? {
        guard isCurrentSession else { return nil }
        // Don't race an in-flight initial load or pagination (which mutate the same state).
        switch loadingState {
        case .loading, .loadingMore, .refreshing:
            return nil
        default:
            break
        }

        loadingState = .refreshing
        refreshFailed = false
        let revision = feed?.revision ?? 0
        let sinceID = newestNotificationID
        let revalidateSnapshot = needsSnapshotRevalidation
        do {
            // Fetch all new pages up to the previous newest item, without moving
            // the independent cursor used to read older notifications.
            var items: [NotificationItem] = []
            var revalidatedHead: [NotificationItem] = []
            var pageMaxID: String?
            var visitedCursors: Set<String> = []
            repeat {
                let page = try await apiClient.fetchNotifications(
                    maxID: pageMaxID,
                    sinceID: revalidateSnapshot && pageMaxID == nil ? nil : sinceID,
                    limit: 30,
                    scope: scope
                )
                try Task.checkCancellation()
                guard isCurrentSession else { return nil }
                items.append(contentsOf: page)
                if revalidateSnapshot, pageMaxID == nil {
                    revalidatedHead = page
                    // The latest page already covers the saved head. Otherwise
                    // bridge every new page before joining the old history.
                    if let sinceID, page.contains(where: { $0.id == sinceID })
                        || page.last.map({ Self.isNewerID($0.id, than: sinceID) == false }) == true {
                        break
                    }
                }
                guard sinceID != nil, page.count >= 30,
                    let next = page.last?.paginationCursor, visitedCursors.insert(next).inserted
                else { break }
                pageMaxID = next
            } while true

            var seenIDs: Set<String> = []
            let retained: [NotificationItem]
            if revalidateSnapshot, revalidatedHead.count < 30 {
                // A complete latest page is authoritative, including an empty inbox.
                retained = []
            } else if revalidateSnapshot, let boundary = revalidatedHead.last?.id {
                let overlap = rawNotifications.lastIndex { saved in revalidatedHead.contains { $0.id == saved.id } }
                retained = rawNotifications.enumerated().compactMap { index, saved in
                    if saved.id == boundary { return nil }
                    if let isNewer = Self.isNewerID(saved.id, than: boundary) { return isNewer ? nil : saved }
                    // Preserve opaque IDs unless the response proves their window.
                    return overlap.map { index > $0 ? saved : nil } ?? saved
                }
            } else {
                retained = rawNotifications
            }
            let merged = (items + retained).filter {
                !removedNotificationIDs.contains($0.id) && seenIDs.insert($0.id).inserted
            }
            try Task.checkCancellation()
            guard isCurrentSession else { return nil }
            rawNotifications = merged
            rebuildDisplay(since: revision)
            if revalidateSnapshot {
                newestNotificationID = items.first?.id
                currentMaxID = merged.last?.paginationCursor
                hasMore = revalidatedHead.count >= 30
                needsSnapshotRevalidation = false
            } else {
                newestNotificationID = items.first?.id ?? newestNotificationID
            }
            if !revalidateSnapshot, sinceID == nil {
                currentMaxID = items.last?.paginationCursor
                hasMore = items.count >= 30
            }
            lastSuccessfulRefresh = Date()
            autoRefresh.recordSuccess()
            await persistSnapshot()
            guard isCurrentSession else { return nil }
            loadingState = .loaded
            return newestNotificationID
        } catch {
            // Keep the existing list usable and pagination enabled on a transient refresh
            // failure; only show the full error state when there's nothing to display.
            loadingState = notifications.isEmpty ? .error(error) : .loaded
            refreshFailed = true
            if !(error is CancellationError) {
                autoRefresh.recordFailure(automatic: currentRefreshIsAutomatic)
            }
            return nil
        }
    }

    func loadMore() async {
        guard isCurrentSession, hasMore, case .loaded = loadingState else { return }

        let revision = feed?.revision ?? 0
        loadingState = .loadingMore
        loadMoreFailed = false

        do {
            let items = try await apiClient.fetchNotifications(
                maxID: currentMaxID,
                sinceID: nil,
                limit: 30,
                scope: scope
            )
            guard isCurrentSession else { return }
            appendRawNotifications(items)
            rebuildDisplay(since: revision)
            let nextCursor = items.last?.paginationCursor
            hasMore = items.count >= 30 && nextCursor != currentMaxID
            currentMaxID = nextCursor ?? currentMaxID
            await persistSnapshot()
            guard isCurrentSession else { return }
            loadingState = .loaded
        } catch {
            loadingState = .loaded
            loadMoreFailed = true
        }
    }

    func isAcceptingFollowRequest(id: String) -> Bool {
        acceptingFollowRequestIDs.contains(id)
    }

    func isRejectingFollowRequest(id: String) -> Bool {
        rejectingFollowRequestIDs.contains(id)
    }

    func fetchGroupAccounts(groupKey: String) async -> [Account] {
        (try? await apiClient.fetchNotificationGroupAccounts(groupKey: groupKey)) ?? []
    }

    func acceptFollowRequest(_ item: NotificationDisplayItem) async {
        guard item.type == "follow_request",
            let accountID = item.primaryAccount?.id
        else { return }
        guard !acceptingFollowRequestIDs.contains(item.id),
            !rejectingFollowRequestIDs.contains(item.id)
        else { return }

        acceptingFollowRequestIDs.insert(item.id)
        defer { acceptingFollowRequestIDs.remove(item.id) }

        do {
            _ = try await apiClient.authorizeFollowRequest(accountID: accountID)
            removeDisplayItem(item)
            onFollowRequestResolved?(item)
            await persistResolvedRequest(item)
            AppFeedbackCenter.shared.showSuccess(MoroL10n.Notifications.toastAccepted)
        } catch {
            AppFeedbackCenter.shared.showError(MoroL10n.Notifications.toastAcceptFailed)
        }
    }

    func rejectFollowRequest(_ item: NotificationDisplayItem) async {
        guard item.type == "follow_request",
            let accountID = item.primaryAccount?.id
        else { return }
        guard !acceptingFollowRequestIDs.contains(item.id),
            !rejectingFollowRequestIDs.contains(item.id)
        else { return }

        rejectingFollowRequestIDs.insert(item.id)
        defer { rejectingFollowRequestIDs.remove(item.id) }

        do {
            _ = try await apiClient.rejectFollowRequest(accountID: accountID)
            removeDisplayItem(item)
            onFollowRequestResolved?(item)
            await persistResolvedRequest(item)
            AppFeedbackCenter.shared.showSuccess(MoroL10n.Notifications.toastRejected)
        } catch {
            AppFeedbackCenter.shared.showError(MoroL10n.Notifications.toastRejectFailed)
        }
    }
    
    // MARK: - Notification Filtering
    
    /// The server owns notification intake policy, while server-side content filters
    /// with `filter_action == .hide` in the `notifications` context must suppress
    /// matching notifications on the client.
    private func filterNotifications(_ items: [NotificationItem]) -> [NotificationItem] {
        let visible = items.filter { !($0.status?.shouldHideByFilter(in: .notifications) ?? false) }
        filterInsight = NotificationFilterInsight(
            fetchedCount: items.count,
            visibleCount: visible.count,
            hiddenByTypeCount: 0,
            hiddenByPolicyCount: items.count - visible.count,
            policy: .anyone
        )
        return visible
    }

    private func appendRawNotifications(_ newItems: [NotificationItem]) {
        guard !newItems.isEmpty else { return }
        var existingIDs = Set(rawNotifications.map(\.id))
        let uniqueItems = newItems.filter {
            !removedNotificationIDs.contains($0.id) && existingIDs.insert($0.id).inserted
        }
        rawNotifications.append(contentsOf: uniqueItems)
    }

    fileprivate func removeDisplayItem(_ item: NotificationDisplayItem) {
        let sourceIDs = Set(item.sourceNotificationIDs)
        removedNotificationIDs.formUnion(sourceIDs)
        rawNotifications.removeAll { sourceIDs.contains($0.id) }
        notifications.removeAll { $0.id == item.id }
        if let accountID = item.primaryAccount?.id {
            relationshipCache.removeValue(forKey: accountID)
        }
    }

    private var isCurrentSession: Bool {
        snapshotSession.map { snapshotStore.isCurrent($0) } ?? true
    }

    // MARK: - Read Boundary

    /// True once this launch has loaded the newest page from the server. Rows restored from
    /// disk may predate a marker another client saved, so they must not move it.
    var hasCurrentHead: Bool {
        lastSuccessfulRefresh != nil && !needsSnapshotRevalidation
    }

    var isRefreshing: Bool {
        if case .refreshing = loadingState { return true }
        return activationTask != nil || refreshTask != nil
    }

    /// Orders two notification IDs: by value for numeric IDs, otherwise by list position
    /// (the list is newest first). Nil when neither tells.
    func isNotification(_ lhs: String, newerThan rhs: String) -> Bool? {
        if let isNewer = Self.isNewerID(lhs, than: rhs) { return isNewer }
        guard let lhsIndex = rawNotifications.firstIndex(where: { $0.id == lhs }),
            let rhsIndex = rawNotifications.firstIndex(where: { $0.id == rhs })
        else { return nil }
        return lhsIndex < rhsIndex
    }

    /// The newest notification a row stands for (a grouped row stands for several).
    func newestSourceID(of item: NotificationDisplayItem) -> String? {
        item.sourceNotificationIDs.reduce(nil) { newest, id in
            guard let newest else { return id }
            return isNotification(id, newerThan: newest) == true ? id : newest
        }
    }

    /// Loaded notifications newer than `notificationID`: what stays unread once it is seen.
    func loadedNotificationCount(newerThan notificationID: String) -> Int {
        if let index = rawNotifications.firstIndex(where: { $0.id == notificationID }) {
            return index
        }
        return rawNotifications.filter { Self.isNewerID($0.id, than: notificationID) == true }.count
    }

    private static func isNewerID(_ lhs: String, than rhs: String) -> Bool? {
        guard !lhs.isEmpty, !rhs.isEmpty,
            lhs.utf8.allSatisfy({ (48...57).contains($0) }),
            rhs.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        // Snowflake IDs may exceed signed integer storage; compare decimal strings.
        return lhs.count == rhs.count ? lhs > rhs : lhs.count > rhs.count
    }

    private func persistSnapshot() async {
        guard let snapshotSession else { return }
        let snapshot = NotificationSnapshotStore.Snapshot(
            notifications: rawNotifications, newestID: newestNotificationID,
            olderCursor: currentMaxID, hasMore: hasMore, relationships: relationshipCache,
            savedAt: lastSuccessfulRefresh ?? Date())
        await snapshotStore.save(snapshot, for: snapshotSession, scope: scope)?.value
    }

    private func persistResolvedRequest(_ item: NotificationDisplayItem) async {
        guard let snapshotSession else { return }
        // Include scopes not instantiated during this launch, so an accepted
        // request cannot return when a different filter restores from disk.
        await snapshotStore.removeNotifications(Set(item.sourceNotificationIDs), for: snapshotSession)?.value
    }

    func prefetchStatusAndQuoteIfNeeded(for status: Status) async {
        await prefetchCoordinator.prefetchStatusAndQuoteIfNeeded(
            for: status,
            apiClient: apiClient
        )
    }

    func prefetchStatusDetailIfNeeded(for status: Status) async {
        await prefetchCoordinator.prefetchStatusIfNeeded(
            for: status,
            apiClient: apiClient
        )
    }

    func traceAndWarmStatusDetailOpen(for status: Status, source: String) async {
        let statusID = status.id
        let coordinator = prefetchCoordinator
        let beforeState = coordinator.warmupState(for: statusID)
        let startMillis = nowMillis()
        await coordinator.prefetchStatusIfNeeded(for: status, apiClient: apiClient)
        let afterState = coordinator.warmupState(for: statusID)
        detailPerfTracker.recordWarmup(
            source: source,
            statusID: statusID,
            before: beforeState,
            after: afterState,
            elapsedMillis: nowMillis() - startMillis
        )
    }

    private func nowMillis() -> Double {
        CFAbsoluteTimeGetCurrent() * 1000
    }
}
