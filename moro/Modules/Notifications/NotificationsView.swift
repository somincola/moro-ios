//
//  NotificationsView.swift
//  moro
//
//  Notifications list view with pull-to-refresh and infinite scroll.
//

import Combine
import SwiftUI

enum NotificationsPresentation {
    case standalone
    case inbox
}

enum NotificationFilter: String, CaseIterable, Identifiable {
    case all
    case mentions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return MoroL10n.Notifications.filterAll
        case .mentions:
            return MoroL10n.Notifications.filterMentions
        }
    }

    func matches(_ item: NotificationDisplayItem) -> Bool {
        switch self {
        case .all:
            return true
        case .mentions:
            return item.kind.descriptor.filterCategory == .mentions
        }
    }

    var serverScope: MastodonNotificationScope {
        switch self {
        case .all: return .everything
        case .mentions: return .mentions
        }
    }
}

struct NotificationsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.settingsContext) private var settingsContext
    @StateObject private var models: NotificationFeedStore
    @StateObject private var actionSurface = PostActionSurfaceCenter()
    @State private var localSelectedFilter: NotificationFilter = .all
    @State private var pendingQuoteAfterBoostSheet: Status?
    private let presentation: NotificationsPresentation
    private let isActive: Bool
    private let selectedFilterOverride: Binding<NotificationFilter>?

    init(
        apiClient: MastodonAPI,
        sessionID: String? = nil,
        presentation: NotificationsPresentation = .standalone,
        isActive: Bool = true,
        selectedFilter: Binding<NotificationFilter>? = nil
    ) {
        self.presentation = presentation
        self.isActive = isActive
        self.selectedFilterOverride = selectedFilter
        _models = StateObject(wrappedValue: NotificationFeedStore(apiClient: apiClient, sessionID: sessionID))
    }

    private var hasLocalModal: Bool {
        models.reply != nil
            || models.pendingBoost != nil
            || models.boostDialogTarget != nil
            || actionSurface.composeContext != nil
            || actionSurface.multiAccountActionRequest != nil
            || actionSurface.multiAccountReplyRequest != nil
            || actionSurface.reportStatus != nil
            || actionSurface.deleteRequest != nil
    }

    var body: some View {
        NotificationFeedView(
            feed: models,
            menuActionCenter: models.menuActionCenter,
            actionSurface: actionSurface,
            viewModel: models.model(for: selectedFilterBinding.wrappedValue.serverScope),
            selectedFilter: selectedFilterBinding,
            presentation: presentation,
            isActive: isActive,
            hasParentModal: hasLocalModal,
            onDeleteStatus: performDelete
        )
        .id(selectedFilterBinding.wrappedValue.serverScope)
        .environment(\.moroFilterContext, .notifications)
        .onChange(of: models.reply, initial: true) { _, target in
            guard let target, actionSurface.composeContext == nil else { return }
            actionSurface.startReply(to: target)
        }
        .alert(item: $models.pendingBoost) { item in
            Alert(
                title: Text(MoroL10n.Timeline.confirmBoostTitle),
                message: Text(MoroL10n.Timeline.confirmBoostMessage),
                primaryButton: .default(Text(MoroL10n.Timeline.confirmBoostAction)) {
                    guard isActive else { return }
                    let scope = selectedFilterBinding.wrappedValue.serverScope
                    Task { await models.perform(.boost, on: item, scope: scope, confirmed: true) }
                },
                secondaryButton: .cancel(Text(MoroL10n.Common.cancel))
            )
        }
        .sheet(item: $models.boostDialogTarget, onDismiss: {
            guard let quoted = pendingQuoteAfterBoostSheet else { return }
            pendingQuoteAfterBoostSheet = nil
            guard isActive, models.isCurrent else { return }
            actionSurface.startQuote(from: quoted)
        }) { target in
            let quoteInfo = QuoteButtonInfo.forStatus(
                target.status,
                currentUserID: appState.currentAccount?.id
            )
            BoostOrQuoteDialog(
                status: target.status,
                isBoosted: target.status.reblogged,
                canQuote: quoteInfo.isEnabled,
                quoteButtonTitle: quoteInfo.title,
                quoteButtonSubtitle: quoteInfo.subtitle,
                onBoost: {
                    guard isActive else { return }
                    Task { await models.perform(.boost, on: target.item, scope: target.scope, confirmed: true) }
                },
                onUnboost: {
                    guard isActive else { return }
                    Task { await models.perform(.boost, on: target.item, scope: target.scope, confirmed: true) }
                },
                onQuote: {
                    guard isActive, models.isCurrent else { return }
                    pendingQuoteAfterBoostSheet = target.status
                },
                onDismiss: {
                    models.boostDialogTarget = nil
                }
            )
        }
        .background {
            Color.clear
                .multiAccountActionSheet(actionSurface: actionSurface)
                .sheet(item: $actionSurface.reportStatus) { status in
                    ReportView(
                        status: status,
                        apiClient: models.interactionClient,
                        onDismiss: { actionSurface.dismissReport() }
                    )
                }
                .alert(
                    MoroL10n.ComposeDrafts.deleteConfirmTitle,
                    isPresented: Binding(
                        get: { actionSurface.deleteRequest != nil },
                        set: { if !$0 { actionSurface.clearDeleteRequest() } }
                    )
                ) {
                    Button(
                        actionSurface.deleteRequest?.shouldRedraft == true
                            ? MoroL10n.ComposeDrafts.deleteAndRedraftAction
                            : MoroL10n.ComposeDrafts.deleteAction,
                        role: .destructive
                    ) {
                        if let request = actionSurface.deleteRequest {
                            performDelete(request.status, redraft: request.shouldRedraft)
                        }
                        actionSurface.clearDeleteRequest()
                    }
                    Button(MoroL10n.Common.cancel, role: .cancel) {
                        actionSurface.clearDeleteRequest()
                    }
                } message: {
                    Text(MoroL10n.ComposeDrafts.deleteConfirmMessage)
                }
        }
        .routedComposePresentation(
            actionSurface: actionSurface,
            apiClient: models.interactionClient,
            onBeforeForward: { models.reply = nil },
            onComposeDismiss: { models.reply = nil },
            onPublish: { wrapper, _ in
                let shouldRefreshScope: Bool = {
                    switch wrapper.context {
                    case .reply, .edit: return true
                    case .newPost, .quote: return false
                    }
                }()
                if shouldRefreshScope {
                    let scope = selectedFilterBinding.wrappedValue.serverScope
                    let feedModels = models
                    Task { _ = await feedModels.model(for: scope).refresh() }
                }
            }
        )
    }

    private func performDelete(_ status: Status, redraft: Bool) {
        guard isActive, models.isCurrent else { return }
        let accountID = appState.currentAccount?.id
        let owner = FeedCoordinator.shared.currentSession
        Task {
            guard await models.deleteStatus(status), owner == FeedCoordinator.shared.currentSession else { return }
            if redraft {
                await actionSurface.startRedraft(from: status, accountID: accountID, sessionID: owner, using: models.interactionClient)
                if !status.displayStatus.mediaAttachments.isEmpty {
                    AppFeedbackCenter.shared.showInfo(MoroL10n.ComposeDrafts.redraftMediaOmitted)
                }
            } else {
                AppFeedbackCenter.shared.showSuccess(MoroL10n.PostInteraction.deleted)
            }
        }
    }

    private var selectedFilterBinding: Binding<NotificationFilter> {
        selectedFilterOverride ?? $localSelectedFilter
    }
}

private struct NotificationFeedView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var feed: NotificationFeedStore
    @ObservedObject var menuActionCenter: PostMenuActionCenter
    @ObservedObject var actionSurface: PostActionSurfaceCenter
    @ObservedObject var viewModel: NotificationsViewModel
    @Binding var selectedFilter: NotificationFilter
    let presentation: NotificationsPresentation
    let isActive: Bool
    let hasParentModal: Bool
    let onDeleteStatus: (Status, Bool) -> Void

    @Environment(\.moroTheme) private var theme
    @Environment(\.appRouter) private var router
    @ObservedObject private var notificationUnreadStore = NotificationUnreadStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var swipeCoordinator = PostSwipeListCoordinator()
    @State private var actorsSheet: NotificationActorsSheetState?
    @State private var scrollPositionID: String?
    @State private var paginationFooterVisible = false
    @State private var isScrolledToTop = true
    @State private var refreshBridge = ScrollViewRefreshBridge()
    @State private var isPullRefreshing = false
    /// Rows at least half on screen. Only these may move the read marker.
    @State private var visibleRowIDs: Set<String> = []
    @State private var isUserScrolling = false
    /// Bumped each time the reader puts a finger on the list, so a refresh can tell whether
    /// they took over the scroll position while it ran.
    @State private var userScrollGeneration = 0
    /// New or grown rows the reader hasn't seen yet; counted by the "new notifications" pill.
    @State private var unseenNewRowIDs: Set<String> = []
    /// New rows that just came into view, tinted briefly so the eye finds them.
    @State private var highlightedRowIDs: Set<String> = []
    /// Bumped to scroll the list to its newest row (only the list's reader proxy can).
    @State private var scrollToNewestRequest = 0
    @State private var playbackScope = MediaPlaybackScope(allowsAnimatedAvatars: true)
    @State private var isPresented = false

    private static let topAnchorID = "notifications.top"
    /// How long a refresh opened over unread notifications stays silent before the spinner
    /// shows, so a fast answer never flashes one.
    private static let lateIndicatorDelay: Duration = .milliseconds(800)
    private static let highlightDuration: Duration = .seconds(2)

    var body: some View {
        Group {
            if presentation == .inbox {
                notificationsContent
            } else {
                PageScaffold(
                    title: MoroL10n.Notifications.title,
                    titleSize: 24,
                    trailing: { notificationSettingsButton }
                ) {
                    notificationsContent
                }
            }
        }
        .environment(\.moroPlaybackScope, playbackScope)
        .onAppear {
            isPresented = true
            updatePlaybackActivity()
        }
        .onDisappear {
            isPresented = false
            playbackScope.isActive = false
            playbackScope.isScrolling = false
        }
        .onChange(of: isActive) { _, _ in updatePlaybackActivity() }
        .onChange(of: actorsSheet?.id) { _, _ in updatePlaybackActivity() }
        .onChange(of: hasParentModal) { _, _ in updatePlaybackActivity() }
        .task(id: isActive) {
            guard isActive else { return }
            await openFeed()
        }
        .onChange(of: notificationUnreadStore.refreshVersion) { _, _ in
            guard isActive, notificationUnreadStore.isNotificationListVisible else { return }
            Task { await refreshFeed(userInitiated: false) }
        }
        // Rows already on screen count as seen as soon as the list is showing and has
        // something unread (a push can raise the count under a row the reader is looking at).
        .onChange(of: notificationUnreadStore.isNotificationListVisible) { _, _ in markSeenRows() }
        .onChange(of: notificationUnreadStore.activeUnreadCount) { _, _ in markSeenRows() }
        // Automatic refreshes pause offline; back online, a check skipped meanwhile runs once.
        .onReceive(NetworkMonitor.shared.$isConnected.removeDuplicates().dropFirst()) { connected in
            guard connected, isActive, notificationUnreadStore.isNotificationListVisible else { return }
            Task { await openFeed() }
        }
        // VoiceOver hears about new notifications once, when the pill appears.
        .onChange(of: unseenNewRowCount > 0) { _, hasUnseen in
            guard hasUnseen else { return }
            AccessibilityNotification.Announcement(
                MoroL10n.Notifications.newNotifications(unseenNewRowCount)
            ).post()
        }
        .onChange(of: canResumePagination) { _, ready in
            if ready { loadMoreFromVisibleFooter() }
        }
        .sheet(item: $actorsSheet) { item in
            NotificationActorsSheet(
                title: item.title,
                initialAccounts: item.accounts,
                serverGroupKey: item.serverGroupKey,
                totalActorCount: item.totalActorCount,
                loadGroupAccounts: { groupKey in
                    await viewModel.fetchGroupAccounts(groupKey: groupKey)
                }
            ) { account in
                router.navigate(to: .userProfile(account))
            }
            .moroNavigationSheetSurface(detents: [.medium, .large])
        }
    }

    private func perform(_ action: NotificationPostAction, on item: NotificationDisplayItem, confirmed: Bool = false) {
        guard isActive else { return }
        Task { await feed.perform(action, on: item, scope: viewModel.scope, confirmed: confirmed) }
    }

    private func requestBoost(on item: NotificationDisplayItem) {
        guard isActive else { return }
        let currentUserID = appState.currentAccount?.id
        Task { await feed.requestBoost(on: item, scope: viewModel.scope, currentUserID: currentUserID) }
    }

    private func postActions(for notification: NotificationDisplayItem) -> PostActions? {
        guard feed.isCurrent, let status = notification.interactiveStatus else { return nil }
        let currentUserID = appState.currentAccount?.id
        let rawMenu = menuActionCenter.handlers(for: status, prefetchRelationship: false) { reportStatus in
            guard isActive, feed.isCurrent else { return }
            actionSurface.presentReport(for: reportStatus)
        }
        let menu = PostMenuActionCenter.Handlers(
            onShare: { guard isActive, feed.isCurrent else { return }; rawMenu.onShare() },
            onCopyLink: { guard isActive, feed.isCurrent else { return }; rawMenu.onCopyLink() },
            onCopyText: { guard isActive, feed.isCurrent else { return }; rawMenu.onCopyText() },
            onOpenInBrowser: { guard isActive, feed.isCurrent else { return }; rawMenu.onOpenInBrowser() },
            onMuteUser: { guard isActive, feed.isCurrent else { return }; rawMenu.onMuteUser() },
            onBlockUser: { guard isActive, feed.isCurrent else { return }; rawMenu.onBlockUser() },
            onBlockAndReport: { guard isActive, feed.isCurrent else { return }; rawMenu.onBlockAndReport() },
            onReport: { guard isActive, feed.isCurrent else { return }; rawMenu.onReport() },
            isMutingUser: rawMenu.isMutingUser,
            isBlockingUser: rawMenu.isBlockingUser
        )
        return PostActions(
            menu: menu,
            onLike: { perform(.favourite, on: notification) },
            onLongPressLike: {
                presentMultiAccountAction(.favourite, on: notification, status: status)
            },
            onBoost: { requestBoost(on: notification) },
            onLongPressBoost: {
                presentMultiAccountAction(.boost, on: notification, status: status)
            },
            onQuote: QuoteButtonInfo.forStatus(status, currentUserID: currentUserID).isEnabled
                ? {
                    guard isActive, feed.isCurrent else { return }
                    actionSurface.startQuote(from: status)
                }
                : nil,
            onBookmark: { perform(.bookmark, on: notification) },
            onLongPressBookmark: {
                presentMultiAccountAction(.bookmark, on: notification, status: status)
            },
            onReply: { perform(.reply, on: notification) },
            onLongPressReply: {
                guard isActive, feed.isCurrent else { return }
                let target = status.displayStatus
                actionSurface.presentMultiAccountReply(
                    MultiAccountReplyRequest(status: target) { account in
                        guard isActive, feed.isCurrent else { return }
                        actionSurface.startReply(to: target, initialPostingSessionID: account.sessionID)
                    }
                )
            },
            onEdit: PostMoreMenuPolicy.canEditPost(status, currentUserID: currentUserID)
                ? {
                    guard isActive, feed.isCurrent else { return }
                    actionSurface.startEdit(status)
                }
                : nil,
            onPin: {
                guard isActive, feed.isCurrent else { return }
                Task { await feed.togglePin(status) }
            },
            onDeleteAndRedraft: {
                guard isActive, feed.isCurrent else { return }
                actionSurface.requestDeleteAndRedraft(status)
            },
            onDelete: {
                guard isActive, feed.isCurrent else { return }
                if AppSettings.shared.askBeforeDeletingAPost {
                    actionSurface.requestDelete(status)
                } else {
                    onDeleteStatus(status, false)
                }
            },
            isOwnPost: PostMoreMenuPolicy.isOwnPost(status, currentUserID: currentUserID)
        )
    }

    private func presentMultiAccountAction(
        _ action: MultiAccountPostAction,
        on notification: NotificationDisplayItem,
        status: Status
    ) {
        guard isActive, feed.isCurrent else { return }
        let scope = selectedFilter.serverScope
        let feed = self.feed
        let notificationID = notification.id
        actionSurface.presentMultiAccountAction(
            MultiAccountActionRequest(
                status: status.displayStatus,
                action: action
            ) { currentlyActed in
                let notificationAction: NotificationPostAction = switch action {
                case .favourite: .favourite
                case .boost: .boost
                case .bookmark: .bookmark
                }
                let succeeded = await feed.performPickerAction(notificationAction, on: notification, scope: scope)
                guard succeeded else { return nil }
                if let updated = feed.model(for: scope).notifications
                    .first(where: { $0.id == notificationID })?.interactiveStatus
                {
                    switch action {
                    case .favourite: return updated.favourited
                    case .boost: return updated.reblogged
                    case .bookmark: return updated.bookmarked
                    }
                }
                return !currentlyActed
            }
        )
    }

    private func open(_ status: Status, from notification: NotificationDisplayItem) {
        let target = status.displayStatus
        Task {
            await viewModel.traceAndWarmStatusDetailOpen(
                for: target,
                source: notification.kind == .quotedUpdate ? "notification-quoted-update" : "notification-main"
            )
        }
        router.navigate(to: .statusDetail(target))
    }

    private func showActors(of notification: NotificationDisplayItem) {
        actorsSheet = NotificationActorsSheetState(
            id: notification.id,
            title: actorsSheetTitle(for: notification),
            accounts: notification.accounts,
            serverGroupKey: notification.serverGroupKey,
            totalActorCount: notification.actorCount
        )
    }

    private func handleSwipe(_ action: NotificationSwipeAction, direction: PostSwipeDirection,
                             on item: NotificationDisplayItem) {
        guard isActive, feed.isCurrent,
              let current = viewModel.notifications.first(where: { $0.id == item.id }),
              current.effectiveStatusTarget?.id == item.effectiveStatusTarget?.id,
              settings.notificationSwipes.action(for: current, direction: direction) == action else { return }
        switch action {
        case .none: return
        case .viewPost:
            if let target = current.effectiveStatusTarget { open(target, from: current) }
        case .people:
            if current.actorCount > 1 {
                showActors(of: current)
            } else if let account = current.presentationAccount {
                router.navigate(to: .userProfile(account))
            }
        case .reply, .favourite, .boost:
            if let action = action.postAction { perform(action, on: item) }
        }
    }

    private func updatePlaybackActivity() {
        playbackScope.isActive = isPresented && isActive && actorsSheet == nil && !hasParentModal
        if !playbackScope.isActive { playbackScope.isScrolling = false }
    }

    private var notificationsContent: some View {
        ContentStateContainer(state: contentState) {
            notificationsList
        }
    }

    private var isLoadingMore: Bool {
        if case .loadingMore = viewModel.loadingState { return true }
        return false
    }

    private var contentState: ContentState {
        if viewModel.notifications.isEmpty {
            switch viewModel.loadingState {
            case .idle, .loading, .refreshing: return .loading(.list)
            default: break
            }
        }
        if viewModel.notifications.isEmpty, case .error(let error) = viewModel.loadingState {
            return .error(
                ErrorStateSpec(
                    title: MoroL10n.Notifications.loadFailed,
                    message: MoroErrorCopy.message(for: error),
                    actionTitle: MoroL10n.Notifications.retryAction,
                    action: {
                        Task {
                            await viewModel.loadInitial()
                            markSeenRows()
                        }
                    }
                ))
        }
        // An empty local filter is not the end of the server's notification list.
        if filteredNotifications.isEmpty, viewModel.hasMore {
            return .loaded
        }
        if viewModel.notifications.isEmpty {
            return .empty(
                EmptyStateSpec(
                    icon: "bell.badge",
                    title: MoroL10n.Notifications.emptyTitle,
                    message: MoroL10n.Notifications.emptyMessage,
                    actionTitle: MoroL10n.Notifications.refreshAction,
                    action: {
                        Task { await refreshFeed(userInitiated: true) }
                    }
                ))
        }
        if filteredNotifications.isEmpty {
            return .empty(
                EmptyStateSpec(
                    icon: "line.3.horizontal.decrease.circle",
                    title: MoroL10n.Notifications.filteredEmptyTitle,
                    message: selectedFilter == .all
                        ? MoroL10n.Notifications.filteredEmptyNoContent
                        : MoroL10n.Notifications.filteredEmptyMessage,
                    actionTitle: selectedFilter == .all ? MoroL10n.Notifications.refreshAction : MoroL10n.Notifications.viewAll,
                    action: {
                        if selectedFilter == .all {
                            Task { await refreshFeed(userInitiated: true) }
                        } else {
                            selectedFilter = .all
                        }
                    }
                ))
        }
        return .loaded
    }

    private var filteredNotifications: [NotificationDisplayItem] {
        viewModel.notifications.filter { selectedFilter.matches($0) }
    }

    private var canResumePagination: Bool {
        guard case .loaded = viewModel.loadingState else { return false }
        return viewModel.hasMore && !viewModel.loadMoreFailed && !viewModel.refreshFailed
            && !filteredNotifications.isEmpty
    }

    private func loadMoreFromVisibleFooter() {
        guard isActive, paginationFooterVisible, canResumePagination else { return }
        Task { await viewModel.loadMore() }
    }

    @ViewBuilder
    private var notificationsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // The top marker sits outside the scroll-target layout, so `scrollPositionID`
                // keeps tracking real rows (refresh still holds the reader's row in place).
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: 0)
                        .id(Self.topAnchorID)
                        .background(ScrollViewRefreshBridgeAnchor(bridge: refreshBridge))

                    LazyVStack(spacing: 0) {
                        if viewModel.refreshFailed {
                            MoroInlineNoticeBanner(
                                message: MoroL10n.Notifications.loadFailed,
                                tone: .error,
                                actionTitle: MoroL10n.Notifications.retryAction,
                                action: { Task { await refreshFeed(userInitiated: true) } }
                            )
                            .padding(.horizontal, theme.spacing.m)
                            .padding(.vertical, theme.spacing.s)
                            .accessibilityIdentifier("notifications.refreshRetry")
                        }

                        if filteredNotifications.isEmpty, viewModel.hasMore {
                            EmptyStateView(spec: EmptyStateSpec(
                                icon: "line.3.horizontal.decrease.circle",
                                title: MoroL10n.Notifications.filteredEmptyTitle,
                                message: MoroL10n.Notifications.moreAvailable,
                                actionTitle: viewModel.loadMoreFailed
                                    ? MoroL10n.Notifications.retryAction
                                    : MoroL10n.Notifications.loadMore,
                                action: { Task { await viewModel.loadMore() } }
                            ))
                            .disabled(isLoadingMore)
                            .padding(.vertical, theme.spacing.xl)
                            .accessibilityIdentifier("notifications.loadOlderEmptyState")
                        }

                        ForEach(filteredNotifications.indexed(), id: \.element.id) {
                            index, notification in
                            let isNearBottom = filteredNotifications.count - index <= 3

                            VStack(spacing: 0) {
                                NotificationRow(
                                    notification: notification,
                                    reportURL: notification.reportURL(on: viewModel.instanceURL),
                                    onAvatarTap: {
                                        if let account = notification.presentationAccount {
                                            router.navigate(to: .userProfile(account))
                                        }
                                    },
                                    onStatusTap: { open($0, from: notification) },
                                    onAccountTap: {
                                        if let account = notification.presentationAccount {
                                            router.navigate(to: .userProfile(account))
                                        }
                                    },
                                    onActorsTap: { showActors(of: notification) },
                                    onAcceptFollowRequest: {
                                        Task { await viewModel.acceptFollowRequest(notification) }
                                    },
                                    onRejectFollowRequest: {
                                        Task { await viewModel.rejectFollowRequest(notification) }
                                    },
                                    isAcceptingFollowRequest: viewModel.isAcceptingFollowRequest(id: notification.id),
                                    isRejectingFollowRequest: viewModel.isRejectingFollowRequest(id: notification.id),
                                    postActions: postActions(for: notification)
                                )
                                .background {
                                    if highlightedRowIDs.contains(notification.id) {
                                        theme.colors.themeTint.opacity(0.10)
                                            .accessibilityIdentifier("notifications.newRowHighlight")
                                    }
                                }
                                .modifier(NotificationSwipeModifier(
                                    item: notification, preferences: settings.notificationSwipes,
                                    isActive: isActive && feed.isCurrent, coordinator: swipeCoordinator
                                ) { action, direction in
                                    handleSwipe(action, direction: direction, on: notification)
                                })
                                .onAppear {
                                    let prefetchWindowSize = 8
                                    guard index < prefetchWindowSize else { return }
                                    guard let status = notification.status else { return }
                                    Task {
                                        await viewModel.prefetchStatusAndQuoteIfNeeded(for: status.displayStatus)
                                    }
                                }

                                if index < filteredNotifications.count - 1 {
                                    Rectangle()
                                        .fill(theme.colors.borderSubtle)
                                        .frame(height: 1)
                                }

                                if isNearBottom {
                                    Color.clear
                                        .frame(height: 1)
                                        .onAppear {
                                            Task { await viewModel.loadMore() }
                                        }
                                }
                            }
                            .onScrollVisibilityChange(threshold: 0.5) { isVisible in
                                rowVisibilityChanged(notification.id, isVisible: isVisible)
                            }
                            .id(notification.id)
                        }

                        PaginationFooter(
                            isLoadingMore: isLoadingMore,
                            didFail: viewModel.loadMoreFailed,
                            onRetry: { Task { await viewModel.loadMore() } }
                        )
                        // Restored/grouped rows can already fill less than one screen
                        // while refresh is running. Resume when ready even if the tail
                        // never disappeared and therefore will not get another onAppear.
                        Color.clear.frame(height: 1)
                            .onAppear {
                                paginationFooterVisible = true
                                loadMoreFromVisibleFooter()
                            }
                            .onDisappear { paginationFooterVisible = false }
                    }
                    .scrollTargetLayout()
                    .moroReadableColumn()
                }
            }
            .scrollPosition(id: $scrollPositionID, anchor: .top)
            .accessibilityIdentifier("notifications.list")
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top <= 1
            } action: { _, atTop in
                isScrolledToTop = atTop
            }
            .onScrollPhaseChange { _, phase in
                isUserScrolling = phase != .idle
                // Active avatars keep animating while scrolling; uncached decodes wait until idle.
                playbackScope.isScrolling = phase != .idle
                if phase == .interacting { userScrollGeneration &+= 1 }
            }
            .onChange(of: scrollToNewestRequest) { _, _ in
                withAnimation(.snappy) { proxy.scrollTo(Self.topAnchorID, anchor: .top) }
            }
            .refreshable {
                // Runs for a real pull and for a tab re-tap that started the same control.
                isPullRefreshing = true
                defer { isPullRefreshing = false }
                await refreshFeed(userInitiated: true)
            }
            .overlay(alignment: .top) { pullRefreshProbe }
            .overlay(alignment: .top) { newNotificationsPill }
            .animation(.snappy, value: unseenNewRowCount == 0)
            // Same as Home: re-tapping Inbox scrolls up, and at the top it refreshes the way a
            // pull does (spinner shown, rows pushed down). A re-tap during that refresh is ignored.
            .onTabReselect(.inbox) {
                guard isActive else { return }
                if !isScrolledToTop {
                    withAnimation(.snappy) { proxy.scrollTo(Self.topAnchorID, anchor: .top) }
                } else if !refreshBridge.isRefreshing {
                    MoroRefreshFeedback.armed()
                    if !refreshBridge.beginRefreshing() {
                        Task { await refreshFeed(userInitiated: true) }
                    }
                }
            }
        }
    }

    /// UI tests cannot see the system refresh control or the rows it pushes down, so DEBUG
    /// builds launched by them expose whether the pull-to-refresh action is running.
    @ViewBuilder
    private var pullRefreshProbe: some View {
        #if DEBUG
        if isPullRefreshing, ProcessInfo.processInfo.environment["UITEST_USE_FULL_APP"] == "1" {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel("pull refresh running")
                .accessibilityIdentifier("notifications.pullRefreshRunning")
        }
        #endif
    }

    // MARK: - Refresh

    /// Opening the page is an automatic refresh: silent, even with unread notifications, which
    /// only send the request at once. If it is slow and the reader is still resting at the top,
    /// the spinner shows after a moment (checked when it would show, not when it started).
    private func openFeed() async {
        let prioritized = notificationUnreadStore.activeUnreadCount > 0
        let before = rowSources()
        let settled = isSettledAtTop
        let generation = userScrollGeneration
        let lateIndicator = prioritized ? Task { @MainActor in
            try? await Task.sleep(for: Self.lateIndicatorDelay)
            guard !Task.isCancelled else { return }
            revealLateIndicatorIfStillWaiting()
        } : nil
        await viewModel.activate(forceRefresh: prioritized)
        lateIndicator?.cancel()
        presentRefreshResult(before: before, settled: settled, scrollGeneration: generation)
    }

    /// A pull, a re-tap at the top, a retry button, or a signal (push, streaming) while the
    /// list is showing. Signals that land during the request are not lost: when the signal
    /// version moved while it ran, it fetches once more.
    private func refreshFeed(userInitiated: Bool) async {
        var signal = notificationUnreadStore.refreshVersion
        for _ in 0..<3 {
            let before = rowSources()
            // The reader asked for this one, so new rows show at the top unless they take over
            // the scroll position while it runs.
            let settled = userInitiated || isSettledAtTop
            let generation = userScrollGeneration
            await viewModel.refresh(automatic: !userInitiated)
            // SwiftUI can cancel a refresh action as its content changes even while the feed
            // stays on screen; the result still has to be shown and its rows still counted.
            await Task { @MainActor in
                presentRefreshResult(before: before, settled: settled, scrollGeneration: generation)
            }.value
            let current = notificationUnreadStore.refreshVersion
            guard current != signal, isActive, notificationUnreadStore.isNotificationListVisible else {
                return
            }
            signal = current
        }
    }

    private var isSettledAtTop: Bool {
        isScrolledToTop && !isUserScrolling
    }

    private func revealLateIndicatorIfStillWaiting() {
        guard isActive, notificationUnreadStore.isNotificationListVisible, viewModel.isRefreshing,
            !viewModel.notifications.isEmpty, isSettledAtTop, !refreshBridge.isRefreshing
        else { return }
        // Starts the list's own pull to refresh, which joins the request already running.
        _ = refreshBridge.beginRefreshing()
    }

    /// Each row's notifications before a refresh, to tell new rows (and groups that grew)
    /// from ones already there.
    private func rowSources() -> [String: Set<String>] {
        Dictionary(
            filteredNotifications.map { ($0.id, Set($0.sourceNotificationIDs)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// New rows never move what the reader is looking at. Resting at the top (or after asking
    /// for the refresh), the list scrolls to them and tints them; otherwise the pill counts them.
    private func presentRefreshResult(before: [String: Set<String>], settled: Bool, scrollGeneration: Int) {
        defer { markSeenRows() }
        // A first load has nothing to compare against: all of it is simply the list.
        guard !before.isEmpty else { return }
        let newRowIDs = filteredNotifications.compactMap { row -> String? in
            guard let old = before[row.id] else { return row.id }
            return Set(row.sourceNotificationIDs).isSubset(of: old) ? nil : row.id
        }
        guard !newRowIDs.isEmpty else { return }

        let readerTookOver = scrollGeneration != userScrollGeneration || isUserScrolling
        if settled, !readerTookOver, isActive {
            highlight(newRowIDs)
            scrollToNewestRequest &+= 1
        } else {
            // A group that grew while on screen has been seen already.
            let onScreen = newRowIDs.filter(visibleRowIDs.contains)
            highlight(onScreen)
            unseenNewRowIDs.formUnion(newRowIDs.filter { !visibleRowIDs.contains($0) })
        }
    }

    private func highlight(_ rowIDs: [String]) {
        guard !rowIDs.isEmpty else { return }
        highlightedRowIDs.formUnion(rowIDs)
        Task { @MainActor in
            try? await Task.sleep(for: Self.highlightDuration)
            withAnimation(.easeOut(duration: 0.6)) { highlightedRowIDs.subtract(rowIDs) }
        }
    }

    // MARK: - Read Boundary

    private func rowVisibilityChanged(_ rowID: String, isVisible: Bool) {
        guard isVisible else {
            visibleRowIDs.remove(rowID)
            return
        }
        visibleRowIDs.insert(rowID)
        if unseenNewRowIDs.remove(rowID) != nil {
            highlight([rowID])
        }
        markSeenRows()
    }

    private var unseenNewRowCount: Int {
        guard !unseenNewRowIDs.isEmpty else { return 0 }
        return filteredNotifications.reduce(0) { $0 + (unseenNewRowIDs.contains($1.id) ? 1 : 0) }
    }

    /// Moves the read marker to the newest notification on screen: downloaded or merged rows
    /// the reader hasn't seen keep the badge. Only the "All" list of the current account,
    /// while it is showing, may move it, so "Mentions" never clears other kinds.
    private func markSeenRows() {
        guard isActive, selectedFilter == .all, viewModel.scope == .everything,
            notificationUnreadStore.isNotificationListVisible,
            notificationUnreadStore.activeUnreadCount > 0,
            viewModel.hasCurrentHead
        else { return }
        let viewModel = viewModel
        let newestSeen = filteredNotifications
            .filter { visibleRowIDs.contains($0.id) }
            .compactMap { viewModel.newestSourceID(of: $0) }
            .reduce(nil) { (newest: String?, id: String) -> String? in
                guard let newest else { return id }
                return viewModel.isNotification(id, newerThan: newest) == true ? id : newest
            }
        guard let newestSeen else { return }
        let sessionID = notificationUnreadStore.activeSessionID
        let remainingUnread = viewModel.loadedNotificationCount(newerThan: newestSeen)
        let store = notificationUnreadStore
        Task { @MainActor in
            guard sessionID == store.activeSessionID else { return }
            await store.markActiveNotificationsSeen(
                through: newestSeen,
                remainingUnread: remainingUnread,
                isNewer: { viewModel.isNotification($0, newerThan: $1) }
            )
        }
    }

    @ViewBuilder
    private var newNotificationsPill: some View {
        let count = unseenNewRowCount
        if isActive, count > 0 {
            Button {
                scrollToNewestRequest &+= 1
            } label: {
                MoroNoticePill(icon: "arrow.up", text: MoroL10n.Notifications.newNotifications(count))
            }
            .buttonStyle(.plain)
            .padding(.top, theme.spacing.s)
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityIdentifier("notifications.newNotifications")
        }
    }

    private var notificationSettingsButton: some View {
        Button {
            router.navigate(to: .notificationSettings)
        } label: {
            Image(systemName: "gearshape")
                .moroScaledFont(size: 18, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(MoroL10n.NotificationSettings.title)
        .accessibilityIdentifier("notifications.settings")
    }

    private func actorsSheetTitle(for notification: NotificationDisplayItem) -> String {
        switch notification.type {
        case "favourite":
            return MoroL10n.Notifications.actorListFavouriters
        case "reblog":
            return MoroL10n.Notifications.actorListRebloggers
        case "follow":
            return MoroL10n.Notifications.actorListFollowers
        case "follow_request":
            return MoroL10n.Notifications.actorListFollowRequesters
        default:
            return MoroL10n.Notifications.actorListRelated
        }
    }

}

private struct NotificationActorsSheetState: Identifiable {
    let id: String
    let title: String
    let accounts: [Account]
    let serverGroupKey: String?
    let totalActorCount: Int
}

private struct NotificationActorsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.moroTheme) private var theme
    @State private var playbackScope = MediaPlaybackScope(allowsAnimatedAvatars: true)
    @State private var accounts: [Account]
    @State private var isLoadingMoreActors = false

    let title: String
    let serverGroupKey: String?
    let totalActorCount: Int
    let loadGroupAccounts: (String) async -> [Account]
    let onSelect: (Account) -> Void

    init(
        title: String,
        initialAccounts: [Account],
        serverGroupKey: String?,
        totalActorCount: Int,
        loadGroupAccounts: @escaping (String) async -> [Account],
        onSelect: @escaping (Account) -> Void
    ) {
        self.title = title
        self._accounts = State(initialValue: initialAccounts)
        self.serverGroupKey = serverGroupKey
        self.totalActorCount = totalActorCount
        self.loadGroupAccounts = loadGroupAccounts
        self.onSelect = onSelect
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(accounts) { account in
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            onSelect(account)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            MoroAvatar(
                                imageURL: account.avatarAnimatedURL,
                                staticImageURL: account.avatarURL,
                                initials: account.displayNameInitials, seed: account.placeholderSeed,
                                size: 40,
                                allowsAnimation: true
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                AccountDisplayNameView(
                                    account: account,
                                    typography: .subtitle,
                                    textColor: theme.colors.textPrimary,
                                    lineLimit: theme.dynamicTypeSize.isAccessibilitySize ? nil : 2,
                                    fontOverride: theme.postReadingMetrics.detailDisplayNameFont,
                                    uiFontOverride: theme.postReadingMetrics.detailDisplayNameUIFont
                                )
                                Text("@\(account.acct)")
                                    .font(theme.postReadingMetrics.metadataFont)
                                    .foregroundStyle(theme.colors.textSecondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(theme.colors.surfaceBase)
                    .listRowSeparatorTint(theme.colors.borderSubtle)
                    .accessibilityIdentifier("notifications.actor.\(account.id)")
                }

                if isLoadingMoreActors {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(theme.colors.surfaceBase)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(theme.colors.surfaceBase)
            .onScrollPhaseChange { _, phase in playbackScope.isScrolling = phase != .idle }
            .moroReadableListMargins()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    MoroToolbarButton(MoroL10n.Common.close, kind: .close) {
                        dismiss()
                    }
                }
            }
            .task {
                await loadAllGroupAccountsIfNeeded()
            }
        }
        .environment(\.moroPlaybackScope, playbackScope)
        .onAppear { playbackScope.isActive = true }
        .onDisappear {
            playbackScope.isActive = false
            playbackScope.isScrolling = false
        }
    }

    private func loadAllGroupAccountsIfNeeded() async {
        guard let serverGroupKey,
            !serverGroupKey.isEmpty,
            totalActorCount > accounts.count
        else { return }

        isLoadingMoreActors = true
        defer { isLoadingMoreActors = false }

        let fetched = await loadGroupAccounts(serverGroupKey)
        if !fetched.isEmpty {
            var seen: Set<String> = []
            accounts = (accounts + fetched).filter { seen.insert($0.id).inserted }
        }
    }
}

#Preview {
    let appState = AppState()
    let interceptor = AuthInterceptor(tokenProvider: appState)
    let client = MastodonClient(authInterceptor: interceptor)
    
    return NotificationsView(apiClient: client)
        .environmentObject(appState)
        .moroTheme(MoroTheme())
}
