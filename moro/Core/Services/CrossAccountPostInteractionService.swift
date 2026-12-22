//
//  CrossAccountPostInteractionService.swift
//  moro
//
//  Resolves and executes post interactions (favourite / boost) across any signed-in
//  account session while keeping non-active accounts strictly isolated from the active
//  session's FeedCoordinator state.
//

import Foundation

/// Interaction actions supported by the toolbar long-press multi-account picker.
enum MultiAccountPostAction: String, Hashable, Sendable {
    case favourite
    case boost
    case bookmark

    var sheetTitle: String {
        switch self {
        case .favourite: return MoroL10n.MultiAccountAction.titleFavourite
        case .boost: return MoroL10n.MultiAccountAction.titleBoost
        case .bookmark: return MoroL10n.MultiAccountAction.titleBookmark
        }
    }

    var accessibilityActionTitle: String {
        switch self {
        case .favourite: return MoroL10n.MultiAccountAction.accessibilityFavouriteWithAccount
        case .boost: return MoroL10n.MultiAccountAction.accessibilityBoostWithAccount
        case .bookmark: return MoroL10n.MultiAccountAction.accessibilityBookmarkWithAccount
        }
    }

    var activeStateAccessibilityLabel: String {
        switch self {
        case .favourite: return MoroL10n.MultiAccountAction.stateFavourited
        case .boost: return MoroL10n.MultiAccountAction.stateBoosted
        case .bookmark: return MoroL10n.MultiAccountAction.stateBookmarked
        }
    }
}

/// Extensible toolbar long-press behavior policy. Currently switches between
/// disabled and the multi-account action picker based on user settings and account count.
enum PostToolbarLongPressBehavior: Equatable, Sendable {
    case disabled
    case accountPicker

    @MainActor
    static func resolved(
        isEnabled: Bool? = nil,
        accountCount: Int
    ) -> Self {
        let enabled = isEnabled ?? AppSettings.shared.postToolbarLongPressEnabled
        guard enabled, accountCount >= 2 else { return .disabled }
        return .accountPicker
    }
}

/// Presentation payload for opening `MultiAccountActionSheet`.
struct MultiAccountActionRequest: Identifiable {
    let id = UUID()
    let status: Status
    let action: MultiAccountPostAction
    let sourceHost: String?
    let onActAsActiveAccount: (@MainActor (Bool) async -> Bool?)?

    init(
        status: Status,
        action: MultiAccountPostAction,
        sourceHost: String? = nil,
        onActAsActiveAccount: (@MainActor (Bool) async -> Bool?)? = nil
    ) {
        self.status = status
        self.action = action
        self.sourceHost = sourceHost
        self.onActAsActiveAccount = onActAsActiveAccount
    }
}

/// Resolved server-local status identity and interaction flags for a single account session.
struct ResolvedCrossAccountStatus: Equatable, Sendable {
    let localStatusID: String
    let favourited: Bool
    let reblogged: Bool
    let bookmarked: Bool
    let allowsReblogAction: Bool
    let resolvedAt: Date

    init(
        localStatusID: String,
        favourited: Bool,
        reblogged: Bool,
        bookmarked: Bool = false,
        allowsReblogAction: Bool,
        resolvedAt: Date
    ) {
        self.localStatusID = localStatusID
        self.favourited = favourited
        self.reblogged = reblogged
        self.bookmarked = bookmarked
        self.allowsReblogAction = allowsReblogAction
        self.resolvedAt = resolvedAt
    }

    func isActed(for action: MultiAccountPostAction) -> Bool {
        switch action {
        case .favourite: return favourited
        case .boost: return reblogged
        case .bookmark: return bookmarked
        }
    }

    func canPerform(_ action: MultiAccountPostAction) -> Bool {
        switch action {
        case .favourite, .bookmark: return true
        case .boost: return allowsReblogAction || reblogged
        }
    }
}

enum CrossAccountStatusFailure: Equatable, Sendable, Error {
    case credentialsMissing
    case unavailableOnServer
    case cannotBoost
    case actionFailed

    var localizedMessage: String {
        switch self {
        case .credentialsMissing:
            return MoroL10n.MultiAccountAction.errorCredentialsMissing
        case .unavailableOnServer:
            return MoroL10n.MultiAccountAction.errorUnavailableOnServer
        case .cannotBoost:
            return MoroL10n.MultiAccountAction.errorCannotBoost
        case .actionFailed:
            return MoroL10n.MultiAccountAction.errorActionFailed
        }
    }

    var isRetryable: Bool {
        switch self {
        case .unavailableOnServer, .actionFailed:
            return true
        case .credentialsMissing, .cannotBoost:
            return false
        }
    }
}

/// Builds an isolated `MastodonClient` bound strictly to a stored session's credentials
/// without touching global `AppState` or `AccountSessionStore.activeSessionID`.
enum IsolatedSessionClientFactory {
    static func makeClient(
        for session: StoredAccountSession,
        keychain: KeychainService = KeychainService(),
        urlSession: URLSession = MastodonClient.defaultSession
    ) -> MastodonAPI? {
        guard let instanceURL = session.instanceURL,
              let token = try? keychain.get(forKey: session.tokenStorageKey),
              !token.isEmpty else {
            return nil
        }
        return MastodonClient(
            baseURL: instanceURL,
            session: urlSession,
            authInterceptor: .staticToken(token)
        )
    }
}

@MainActor
final class CrossAccountPostInteractionService {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    static let shared = CrossAccountPostInteractionService(notificationSnapshots: .shared)

    private struct CacheKey: Hashable {
        let canonicalKey: String
        let sessionID: String
    }

    private typealias Lookup = Task<Result<ResolvedCrossAccountStatus, CrossAccountStatusFailure>, Never>
    private var lookups: [CacheKey: Lookup] = [:]
    private let makeClient: @MainActor (StoredAccountSession) -> MastodonAPI?
    private let notificationSnapshots: NotificationSnapshotStore?
    private let nowProvider: () -> Date
    private let cacheTTL: TimeInterval
    private var resolvedCache: [CacheKey: ResolvedCrossAccountStatus] = [:]

    init(
        makeClient: (@MainActor (StoredAccountSession) -> MastodonAPI?)? = nil,
        notificationSnapshots: NotificationSnapshotStore? = nil,
        nowProvider: @escaping () -> Date = Date.init,
        cacheTTL: TimeInterval = 60
    ) {
        self.makeClient = makeClient ?? { IsolatedSessionClientFactory.makeClient(for: $0) }
        self.notificationSnapshots = notificationSnapshots
        self.nowProvider = nowProvider
        self.cacheTTL = cacheTTL
    }

    static func canonicalKey(for status: Status) -> String {
        let target = status.displayStatus
        if let urlString = target.url?.absoluteString, !urlString.isEmpty {
            return urlString.lowercased()
        }
        if let uri = target.uri, !uri.isEmpty {
            return uri.lowercased()
        }
        return "id:\(target.id)"
    }

    nonisolated static func normalizedHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate), let host = url.host?.lowercased(), !host.isEmpty else {
            return trimmed.lowercased()
        }
        if let port = url.port {
            return "\(host):\(port)"
        }
        return host
    }

    func clearCache() {
        for task in lookups.values { task.cancel() }
        lookups.removeAll()
        resolvedCache.removeAll()
    }

    func cachedState(for status: Status, sessionID: String) -> ResolvedCrossAccountStatus? {
        let key = CacheKey(canonicalKey: Self.canonicalKey(for: status), sessionID: sessionID)
        guard let entry = resolvedCache[key] else { return nil }
        if nowProvider().timeIntervalSince(entry.resolvedAt) > cacheTTL {
            resolvedCache.removeValue(forKey: key)
            return nil
        }
        return entry
    }

    func storeCachedState(_ state: ResolvedCrossAccountStatus, for status: Status, sessionID: String) {
        let key = CacheKey(canonicalKey: Self.canonicalKey(for: status), sessionID: sessionID)
        lookups.removeValue(forKey: key)?.cancel()
        resolvedCache[key] = state
    }

    func resolveState(
        for status: Status,
        targetSession: StoredAccountSession,
        activeSession: StoredAccountSession?,
        sourceHost: String? = nil,
        forceRefresh: Bool = false
    ) async -> Result<ResolvedCrossAccountStatus, CrossAccountStatusFailure> {
        let canonical = status.displayStatus
        let isActiveSession = targetSession.id == activeSession?.id
        let effectiveSourceHost = Self.normalizedHost(sourceHost) ?? Self.normalizedHost(activeSession?.instanceHost)
        let targetHost = Self.normalizedHost(targetSession.instanceHost)
        let isSameHost = effectiveSourceHost != nil && effectiveSourceHost == targetHost

        // Active session viewing a local/native status already holds its exact state in memory.
        if isActiveSession && sourceHost == nil {
            let state = ResolvedCrossAccountStatus(
                localStatusID: canonical.id,
                favourited: canonical.favourited,
                reblogged: canonical.reblogged,
                bookmarked: canonical.bookmarked,
                allowsReblogAction: canonical.allowsReblogAction,
                resolvedAt: nowProvider()
            )
            storeCachedState(state, for: canonical, sessionID: targetSession.id)
            return .success(state)
        }

        if !forceRefresh, let cached = cachedState(for: canonical, sessionID: targetSession.id) {
            return .success(cached)
        }

        // A tap while the row is loading joins that lookup. Only the task that owns
        // the cache slot can store its result; a completed write invalidates older reads.
        let key = CacheKey(canonicalKey: Self.canonicalKey(for: canonical), sessionID: targetSession.id)
        if let lookup = lookups[key] { return await lookup.value }
        guard let client = makeClient(targetSession) else { return .failure(.credentialsMissing) }
        let lookup = Lookup { @MainActor [weak self] in
            let resolved: Status?
            if isSameHost, let direct = try? await client.fetchStatusDetail(id: canonical.id),
               direct.displayStatus.id == canonical.id {
                resolved = direct.displayStatus
            } else {
                resolved = await RemoteStatusResolver.resolveStatus(canonical, using: client)?.displayStatus
            }
            guard let self, !Task.isCancelled else { return .failure(.unavailableOnServer) }
            self.lookups[key] = nil
            guard let resolved, !resolved.id.isEmpty else { return .failure(.unavailableOnServer) }
            let state = ResolvedCrossAccountStatus(
                localStatusID: resolved.id, favourited: resolved.favourited,
                reblogged: resolved.reblogged, bookmarked: resolved.bookmarked,
                allowsReblogAction: resolved.allowsReblogAction,
                resolvedAt: self.nowProvider()
            )
            self.resolvedCache[key] = state
            return .success(state)
        }
        lookups[key] = lookup
        return await lookup.value
    }

    func toggle(
        _ action: MultiAccountPostAction,
        for status: Status,
        targetSession: StoredAccountSession,
        activeSession: StoredAccountSession?,
        sourceHost: String? = nil,
        onActAsActiveAccount: (@MainActor (Bool) async -> Bool?)? = nil
    ) async -> Result<ResolvedCrossAccountStatus, CrossAccountStatusFailure> {
        let canonical = status.displayStatus
        let isActiveSession = targetSession.id == activeSession?.id

        // Active session delegates to the live foreground interaction path so optimistic UI,
        // counters, and FeedCoordinator stay completely in sync.
        if isActiveSession, let onActAsActiveAccount {
            let previous = cachedState(for: canonical, sessionID: targetSession.id)
                ?? ResolvedCrossAccountStatus(
                    localStatusID: canonical.id,
                    favourited: canonical.favourited,
                    reblogged: canonical.reblogged,
                    bookmarked: canonical.bookmarked,
                    allowsReblogAction: canonical.allowsReblogAction,
                    resolvedAt: nowProvider()
                )
            if action == .boost, !previous.canPerform(.boost) {
                return .failure(.cannotBoost)
            }
            guard let confirmedActive = await onActAsActiveAccount(previous.isActed(for: action)) else {
                return .failure(.actionFailed)
            }
            let updated = ResolvedCrossAccountStatus(
                localStatusID: previous.localStatusID,
                favourited: action == .favourite ? confirmedActive : previous.favourited,
                reblogged: action == .boost ? confirmedActive : previous.reblogged,
                bookmarked: action == .bookmark ? confirmedActive : previous.bookmarked,
                allowsReblogAction: previous.allowsReblogAction,
                resolvedAt: nowProvider()
            )
            storeCachedState(updated, for: canonical, sessionID: targetSession.id)
            return .success(updated)
        }

        let resolved: ResolvedCrossAccountStatus
        if let cached = cachedState(for: canonical, sessionID: targetSession.id) {
            resolved = cached
        } else {
            switch await resolveState(
                for: canonical,
                targetSession: targetSession,
                activeSession: activeSession,
                sourceHost: sourceHost
            ) {
            case .success(let state):
                resolved = state
            case .failure(let error):
                return .failure(error)
            }
        }

        guard !Task.isCancelled else { return .failure(.actionFailed) }
        if action == .boost, !resolved.canPerform(.boost) {
            return .failure(.cannotBoost)
        }

        guard let client = makeClient(targetSession) else {
            return .failure(.credentialsMissing)
        }

        do {
            let response: Status
            switch action {
            case .favourite:
                if resolved.favourited {
                    response = try await client.unfavouriteStatus(id: resolved.localStatusID)
                } else {
                    response = try await client.favouriteStatus(id: resolved.localStatusID)
                }
            case .boost:
                if resolved.reblogged {
                    response = try await client.unreblogStatus(id: resolved.localStatusID)
                } else {
                    response = try await client.reblogStatus(id: resolved.localStatusID)
                }
            case .bookmark:
                if resolved.bookmarked {
                    response = try await client.unbookmarkStatus(id: resolved.localStatusID)
                } else {
                    response = try await client.bookmarkStatus(id: resolved.localStatusID)
                }
            }

            let updatedStatus = response.displayStatus
            guard updatedStatus.id == resolved.localStatusID else { return .failure(.actionFailed) }
            let updatedState = ResolvedCrossAccountStatus(
                localStatusID: updatedStatus.id,
                favourited: updatedStatus.favourited,
                reblogged: updatedStatus.reblogged,
                bookmarked: updatedStatus.bookmarked,
                allowsReblogAction: updatedStatus.allowsReblogAction,
                resolvedAt: nowProvider()
            )
            storeCachedState(updatedState, for: canonical, sessionID: targetSession.id)

            // Sync only the target account's persisted notification snapshot; never publish
            // another account's status into the active session's FeedCoordinator.
            if let notificationSnapshots {
                let notificationAction: NotificationPostAction = switch action {
                case .favourite: .favourite
                case .boost: .boost
                case .bookmark: .bookmark
                }
                let delta = NotificationInteractionUpdate(updatedStatus, action: notificationAction)
                notificationSnapshots.applyInteraction(
                    delta,
                    for: notificationSnapshots.session(for: targetSession.id)
                )
            }

            return .success(updatedState)
        } catch {
            AppLogger.error("Cross-account \(action.rawValue) failed for \(targetSession.id): \(error)")
            return .failure(.actionFailed)
        }
    }
}
