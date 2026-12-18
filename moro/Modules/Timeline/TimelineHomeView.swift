//
//  TimelineHomeView.swift
//  moro
//
//  Home timeline with real data fetching, pull-to-refresh, and infinite scroll.
//  Supports timeline switching (Home/Local/Federated).
//

import Combine
import SwiftUI

#if os(iOS)
    import UIKit
    import os
#endif

struct TimelineHomeView: View {
    // MARK: - Independent ViewModels for each timeline
    @StateObject var homeViewModel: TimelineViewModel
    @StateObject var localViewModel: TimelineViewModel
    @StateObject var federatedViewModel: TimelineViewModel

    @StateObject var interactionService: PostInteractionService
    @Environment(\.moroTheme) var theme
    @Environment(\.moroSceneDescriptor) var sceneDescriptor
    @Environment(\.cacheManager) var cacheManager
    @Environment(\.appRouter) var router
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    /// iPhone Duo: the split panel is open and its controls take over the system bar.
    @Environment(\.threadSplitPanelOwnsBar) var panelOwnsSystemBar
    @Environment(\.threadSplitSelection) var threadSplitSelection
    @Environment(\.postSwipeDrawerGate) var postSwipeDrawerGate
    @Environment(\.settingsContext) var settingsContext
    @EnvironmentObject var appState: AppState
    @StateObject var actionSurface = PostActionSurfaceCenter()

    /// StreamWatcher for real-time updates
    var streamWatcher = StreamWatcher.shared

    /// Detection manager for policy-based new post detection
    @StateObject var detectionManager = TimelineDetectionManager.shared

    /// Settings for banner visibility control
    @StateObject var settings = AppSettings.shared

    /// Lazily-built view models for pinned timelines (lists).
    @StateObject var pinnedTimelineStore = PinnedTimelineViewModelStore()

    /// Scroll proxies, header visibility and per-timeline at-top flags — shared by
    /// reference so they survive the pager's per-timeline UIHostingController boundary.
    @StateObject var scrollBridge = TimelineScrollBridge()
    @StateObject var pageSessionStore = TimelinePageSessionStore()
    @StateObject var swipeCoordinatorStore = PostSwipeListCoordinatorStore()
    @StateObject var textCollapseCoordinatorStore = PostTextCollapseCoordinatorStore()

    let apiClient: MastodonAPI
    /// Per-account cache/persistence key (`activeSessionID` or "no-active-session");
    /// also scopes which pinned timelines this account shows.
    let cacheClientID: String
    let onAvatarTap: (() -> Void)?
    let onOpenSearch: (() -> Void)?
    let navigationPolicy: NavigationAccessPolicy
    let onTimelineSelectionChange: ((TimelineType) -> Void)?
    /// Optional observer for consumers that coordinate other chrome with the timeline header.
    let onChromeFraction: ((CGFloat) -> Void)?
    /// Optional observer for scroll-driven compose button visibility changes.
    let onComposeVisibilityChange: ((Bool) -> Void)?
    /// iPhone Duo: the header controls live in the system navigation bar (toolbar items) instead
    /// of the custom floating header, so the system can move them into the vertical side bar.
    let usesSystemNavigationBar: Bool
    /// The system bars currently run vertically along the side (iPhone Duo).
    @State var toolbarIsVertical = false
    /// False while a detail/profile route is pushed over the timeline. The timeline remains
    /// mounted as the UIKit navigation root, but must not keep publishing hidden scroll geometry.
    let isActive: Bool

    /// Bottom inset (= the shell's tab bar height incl. safe area) applied to the scroll content, so
    /// the last post clears the overlaid tab bar while the timeline still fills edge to edge — and
    /// the strip the tab bar vacates on scroll is filled by content, not a blank band.
    let bottomContentInset: CGFloat
    /// Overlaid tab bar height (incl. bottom safe area) so floating timeline controls
    /// such as the long-post collapse pill align cleanly above the tab bar.
    let floatingTabBarHeight: CGFloat
    @StateObject var postMenuActionCenter: PostMenuActionCenter

    /// Thread contexts for timeline statuses
    @State var threadContexts: [String: TimelineThreadContext] = [:]

    /// Selected timeline type
    @Binding var selectedTimeline: TimelineType

    /// Track if each timeline has been loaded
    @State var hasLoadedHome = false
    @State var topicRefreshRevision = 0
    @State var hasLoadedLocal = false
    @State var hasLoadedFederated = false
    /// Loaded pinned timelines, keyed by `TimelineType.id`.
    @State var loadedPinnedTimelineIDs: Set<String> = []
    @State var announcementBadgeTask: Task<Void, Never>?
    @State var startupDeferredTask: Task<Void, Never>?
    @State var lastAnnouncementRefreshAt: Date = .distantPast
    @State var lastInactiveAt: Date?
    /// The root header grows for larger content sizes while keeping its normal compact height.
    @ScaledMetric(relativeTo: .body) var scaledHeaderHeight: CGFloat = 48
    /// Zero when the system bar holds the controls: the safe area already clears it.
    var headerHeight: CGFloat {
        usesSystemNavigationBar ? 0 : min(max(scaledHeaderHeight, 48), 72)
    }
    let announcementRefreshCooldown: TimeInterval = 12
    let minimumPullRefreshIndicatorDuration: TimeInterval = 0.65
    let pullRefreshReservedHeight: CGFloat = 40
    let pullRefreshTriggerDistance: CGFloat = 40
    let startupStreamDelayNanoseconds: UInt64 = 2_600_000_000
    let startupMarkerDelayAfterStreamNanoseconds: UInt64 = 2_200_000_000
    let startupMarkerBackoffOnInteractionNanoseconds: UInt64 = 1_800_000_000

    /// Pinned timelines for the active account.
    var pinnedTimelineTypes: [TimelineType] {
        return settings.pinnedTimelineLists(for: cacheClientID)
            .map { .list(id: $0.id, title: $0.title) }
    }

    func pinnedViewModel(for type: TimelineType) -> TimelineViewModel {
        pinnedTimelineStore.viewModel(
            for: type,
            apiClient: apiClient,
            cacheClientID: cacheClientID
        )
    }

    /// Current active ViewModel based on selected timeline
    var viewModel: TimelineViewModel {
        switch selectedTimeline {
        case .home: return homeViewModel
        case .local: return localViewModel
        case .federated: return federatedViewModel
        case .list: return pinnedViewModel(for: selectedTimeline)
        }
    }

    init(
        apiClient: MastodonAPI,
        cacheClientID: String = "active-session",
        selectedTimeline: Binding<TimelineType> = .constant(.home),
        onAvatarTap: (() -> Void)? = nil,
        onOpenSearch: (() -> Void)? = nil,
        navigationPolicy: NavigationAccessPolicy = NavigationAccessPolicy(tabLayout: NavigationTabLayout()),
        onTimelineSelectionChange: ((TimelineType) -> Void)? = nil,
        onChromeFraction: ((CGFloat) -> Void)? = nil,
        onComposeVisibilityChange: ((Bool) -> Void)? = nil,
        usesSystemNavigationBar: Bool = false,
        isActive: Bool = true,
        bottomContentInset: CGFloat = 0,
        floatingTabBarHeight: CGFloat = 0,
        homeViewModel: TimelineViewModel? = nil
    ) {
        self.apiClient = apiClient
        self.cacheClientID = cacheClientID
        _selectedTimeline = selectedTimeline
        self.onAvatarTap = onAvatarTap
        self.onOpenSearch = onOpenSearch
        self.navigationPolicy = navigationPolicy
        self.onTimelineSelectionChange = onTimelineSelectionChange
        self.onChromeFraction = onChromeFraction
        self.onComposeVisibilityChange = onComposeVisibilityChange
        self.usesSystemNavigationBar = usesSystemNavigationBar
        self.isActive = isActive
        self.bottomContentInset = bottomContentInset
        self.floatingTabBarHeight = floatingTabBarHeight
        _postMenuActionCenter = StateObject(
            wrappedValue: PostMenuActionCenter(apiClient: apiClient))
        _homeViewModel = StateObject(
            wrappedValue: homeViewModel ?? TimelineViewModel(
                apiClient: apiClient,
                timelineType: .home,
                cacheClientID: cacheClientID,
                defersLivePresentation: true
            ))
        _localViewModel = StateObject(
            wrappedValue: TimelineViewModel(
                apiClient: apiClient,
                timelineType: .local,
                cacheClientID: cacheClientID,
                defersLivePresentation: true
            ))
        _federatedViewModel = StateObject(
            wrappedValue: TimelineViewModel(
                apiClient: apiClient,
                timelineType: .federated,
                cacheClientID: cacheClientID,
                defersLivePresentation: true
            ))
        _interactionService = StateObject(
            wrappedValue: PostInteractionService(apiClient: apiClient))
    }

    // MARK: - Computed Properties

    func threadContext(for status: Status) -> TimelineThreadContext {
        // Timeline list view: always return .none
        // Thread lines and "上接嘟文串" are only shown in detail view (StatusDetailView)
        // In timeline list, we always show "Replying to xxx" header, never thread lines
        return .none
    }

    func timelineHeaderSafeAnchorID(for statusID: String) -> String {
        "timeline-header-safe-\(statusID)"
    }

    func updateThreadContexts() {
        // Timeline list view: no thread context analysis needed
        // Thread context is only used in detail view (StatusDetailView) where we fetch full thread
        threadContexts = [:]
    }

    func syncDetectionTopID(for timeline: TimelineType) {
        let topID: String?
        let dimension: TimelineDimension

        switch timeline {
        case .home:
            topID = homeViewModel.detectionBaselineID
            dimension = .following
        case .local:
            topID = localViewModel.detectionBaselineID
            dimension = .local
        case .federated:
            topID = federatedViewModel.detectionBaselineID
            dimension = .federated
        case .list:
            // Pinned timelines have no detection dimension.
            return
        }

        guard let topID else { return }
        detectionManager.updateLastKnownTopID(topID, for: dimension)
    }

    func hasFinishedInitialLoad(for timeline: TimelineType) -> Bool {
        switch timeline {
        case .home:
            return hasLoadedHome
        case .local:
            return hasLoadedLocal
        case .federated:
            return hasLoadedFederated
        case .list:
            return loadedPinnedTimelineIDs.contains(timeline.id)
        }
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .top) {
            // The scroll content owns a fixed header spacer; the header itself stays visible.
            timelinePager

            if !usesSystemNavigationBar {
                ScrollElevatingHeader(
                    height: headerHeight,
                    backgroundColor: sceneCanvasColor,
                    dividerColor: theme.colors.borderSubtle,
                    initialState: scrollBridge.currentChromeState,
                    subject: scrollBridge.chromeStateSubject
                ) {
                    floatingHeader
                }
            }

            // Pinned models live in a retained store, so the notice observes the
            // active model directly as well as the three built-in StateObjects.
            TimelineObservedPage(viewModel: viewModel) { topIndicator }
        }
        .onChange(of: hasLocalModal) { _, modal in
            scrollBridge.setActive(isActive && scenePhase == .active && !modal)
        }
        .background(sceneCanvasColor)
        // Extend content + background under the bottom safe area.
        .ignoresSafeArea(.container, edges: .bottom)
        .modifier(SystemBarTitle(title: usesSystemNavigationBar ? selectedTimeline.localizedTitle : nil))
        .toolbar { systemBarToolbar }
        .background {
            ToolbarAxisReader { isVertical in
                Color.clear.onChange(of: isVertical, initial: true) { _, vertical in
                    toolbarIsVertical = vertical
                }
            }
        }
        .onAppear {
            scrollBridge.resumePresentation(for: selectedTimeline)
            scrollBridge.setActive(isActive && scenePhase == .active && !hasLocalModal)
            onTimelineSelectionChange?(selectedTimeline)
        }
        .task {
            // ── Phase 1: Critical Path (T=0) ──
            // Only timeline API; no WebSocket, no side-requests.
            let sourceModels: [TimelineType: TimelineViewModel] = [
                .home: homeViewModel, .local: localViewModel, .federated: federatedViewModel]
            detectionManager.configure(apiClient: apiClient, scopeID: cacheClientID,
                refreshTimeline: { timeline in
                    guard let target = sourceModels[timeline] else { return nil }
                    await target.refresh(trigger: .foreground)
                    return target.detectionBaselineID
                })
            detectionManager.setActiveDimension(.following)
            StartupPerformanceTracker.shared.markTimelineBootstrapProfile(
                tier: homeViewModel.bootstrapTierLabel,
                summary: homeViewModel.bootstrapProfileSummary
            )

            homeViewModel.currentAccountID = appState.currentAccount?.id
            localViewModel.currentAccountID = appState.currentAccount?.id
            federatedViewModel.currentAccountID = appState.currentAccount?.id
            await homeViewModel.loadInitial()
            StartupPerformanceTracker.shared.markTimelineDataReady(
                count: homeViewModel.statuses.count
            )
            hasLoadedHome = true
            refreshAnnouncementBadge(initialDelay: false)

            // Establish detection baseline (following only).
            syncDetectionTopID(for: .home)
            detectionManager.startDetection()

            // ── Phase 2/3: Post-First-Paint low priority work ──
            scheduleDeferredStartupTasks()
        }
        .task(id: hasLoadedHome ? topicRefreshRevision : nil, priority: .utility) {
            guard hasLoadedHome else { return }
            await homeViewModel.homeTopics?.refresh()
        }
        .onReceive(NetworkMonitor.shared.$isConnected.removeDuplicates().dropFirst()) { connected in
            if connected, hasLoadedHome, homeViewModel.homeTopics?.needsRefresh == true { topicRefreshRevision &+= 1 }
        }
        .onReceive(scrollBridge.layoutEvents) { timeline in
            guard timeline == selectedTimeline else { return }
            processLiveUpdates(for: timeline, viewModel: viewModel)
        }
        .onReceive(scrollBridge.composeVisibilitySubject) { isVisible in
            onComposeVisibilityChange?(isVisible)
        }
        .onReceive(detectionManager.pages) { event in
            guard event.scopeID == cacheClientID else { return }
            let target: TimelineViewModel
            switch event.timeline {
            case .home: target = homeViewModel
            case .local: target = localViewModel
            case .federated: target = federatedViewModel
            case .list: target = pinnedViewModel(for: event.timeline)
            }
            target.currentAccountID = appState.currentAccount?.id
            target.receiveDetectedPage(event.page, sinceID: event.sinceID)
            syncDetectionTopID(for: event.timeline)
        }
        .onChange(of: isActive) { _, active in
            scrollBridge.setActive(active && scenePhase == .active && !hasLocalModal)
            if active {
                scrollBridge.resumePresentation(for: selectedTimeline)
            }
            detectionManager.setActiveDimension(active ? detectionDimension(for: selectedTimeline) : nil)
            if active, viewModel.statuses.isEmpty {
                let target = viewModel
                let timeline = selectedTimeline
                Task {
                    await target.loadInitial()
                    syncDetectionTopID(for: timeline)
                    detectionManager.startDetection()
                }
            }
            if !active {
                viewModel.cancelBackgroundTasks()
                captureVisibleReadingAnchorForDeparture()
            }
        }
        .task(id: activeListPollingKey) {
            guard let _ = activeListPollingKey else { return }
            let target = viewModel
            while !Task.isCancelled {
                if !ProcessInfo.processInfo.isLowPowerModeEnabled,
                    !NetworkMonitor.shared.isOffline,
                    case .loaded = target.initialLoadState,
                    Date().timeIntervalSince(target.lastLatestCheckAt ?? .distantPast) >= 60 {
                    await target.refresh(trigger: .foreground)
                }
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
            }
        }
        .onChange(of: streamWatcher.connectionState) { old, new in
            guard new == .connected, old != .connected, hasLoadedHome,
                scenePhase == .active, detectionManager.isConfigured(for: cacheClientID) else { return }
            Task { await detectionManager.checkForNewItems(dimension: .following, force: true) }
        }
        .onReceive(streamWatcher.sourcedEvents) { message in
            if case .update = message.event, !message.canInsertIntoHome { return }
            handleStreamEvent(message.event)
        }
        .onReceive(FeedCoordinator.shared.updates) { update in
            handleFeedCoordinatorUpdate(update)
        }
        .onChange(of: selectedTimeline) { oldValue, newValue in
            // Only process if timeline type actually changed
            guard oldValue != newValue else { return }

            // Stop the departing timeline's deferred fill so it no longer mutates an
            // off-screen view model (and writes cache) after we've navigated away —
            // that runaway append was the source of the climbing memory on switches.
            switch oldValue {
            case .home: homeViewModel.cancelBackgroundTasks()
            case .local: localViewModel.cancelBackgroundTasks()
            case .federated: federatedViewModel.cancelBackgroundTasks()
            case .list: pinnedViewModel(for: oldValue).cancelBackgroundTasks()
            }

            let wasAlreadyLoaded = hasFinishedInitialLoad(for: newValue)
            let targetViewModel = viewModel
            targetViewModel.currentAccountID = appState.currentAccount?.id

            // Load the new timeline if not already loaded
            Task {
                switch newValue {
                case .home:
                    if !hasLoadedHome {
                        await homeViewModel.loadInitial()
                        hasLoadedHome = true
                    }
                case .local:
                    if !hasLoadedLocal {
                        await localViewModel.loadInitial()
                        hasLoadedLocal = true
                    }
                case .federated:
                    if !hasLoadedFederated {
                        await federatedViewModel.loadInitial()
                        hasLoadedFederated = true
                    }
                case .list:
                    if !loadedPinnedTimelineIDs.contains(newValue.id) {
                        await pinnedViewModel(for: newValue).loadInitial()
                        loadedPinnedTimelineIDs.insert(newValue.id)
                    }
                }
                guard selectedTimeline == newValue else { return }
                if wasAlreadyLoaded {
                    await targetViewModel.resumeCachedContentIfNeeded()
                }
                syncDetectionTopID(for: newValue)
                let dimension = detectionDimension(for: newValue)
                detectionManager.setActiveDimension(dimension)
                if let dimension {
                    if wasAlreadyLoaded {
                        await detectionManager.checkForNewItems(dimension: dimension)
                    }
                }
            }
            scrollBridge.prepareForTimelineSwitch()
            onTimelineSelectionChange?(newValue)
        }
        .onChange(of: pinnedTimelineTypes) { _, newPinned in
            // Unpin / rename / refund while a pinned page is selected: fall back to
            // Home (the pager itself already swaps the visible controller safely).
            if case .list = selectedTimeline, !newPinned.contains(selectedTimeline) {
                selectedTimeline = .home
            }
            let validIDs = Set(newPinned.map(\.id))
            pinnedTimelineStore.prune(keeping: validIDs)
            pageSessionStore.prunePinnedSessions(keeping: validIDs)
            loadedPinnedTimelineIDs.formIntersection(validIDs)
        }
        .onTabReselect(.home) {
            // Check if current timeline is at top
            let isAtTop = scrollBridge.isAtTop(selectedTimeline)

            if isAtTop {
                refreshCurrentTimelineFromTab()
            } else {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                loadDetectedPosts(scrollToTop: true, providesFeedback: false)
            }
        }
        .onChange(of: scenePhase) { _, newValue in
            scrollBridge.setActive(isActive && newValue == .active && !hasLocalModal)
            switch newValue {
            case .active:
                let inactiveAt = lastInactiveAt
                lastInactiveAt = nil
                let awayDuration = inactiveAt.map { Date().timeIntervalSince($0) } ?? 0
                let shouldJumpToLatest = inactiveAt != nil
                    && TimelineLaunchPolicy.shouldJumpToLatestOnResume(
                        behaviorRawValue: settings.timelineOpenBehavior.rawValue,
                        smartWindow: settings.smartRefreshWindow,
                        awayDuration: awayDuration
                    )

                // Coming back without jumping to latest keeps the post that was showing,
                // even at the top, and lets new posts wait behind the notice.
                if inactiveAt != nil, !shouldJumpToLatest {
                    scrollBridge.resumeAfterBackground()
                }
                guard hasLoadedHome else { return }
                if homeViewModel.homeTopics?.needsRefresh == true { topicRefreshRevision &+= 1 }
                refreshAnnouncementBadge(initialDelay: false)
                detectionManager.startDetection()
                streamWatcher.ensureUserSession(accessToken: appState.authToken)

                if shouldJumpToLatest {
                    let target = viewModel
                    let timeline = selectedTimeline
                    Task { @MainActor in
                        _ = await target.refresh(trigger: .foreground)
                        guard selectedTimeline == timeline, scenePhase == .active else { return }
                        syncDetectionTopID(for: timeline)
                        loadDetectedPosts(scrollToTop: true, providesFeedback: false)
                    }
                    return
                }

                if settings.syncReadingPositionWithServer,
                    selectedTimeline == .home,
                    awayDuration >= 15
                {
                    Task { @MainActor in
                        if let synced = await homeViewModel.syncRemoteMarkerOnResume(allowAdvance: true),
                            selectedTimeline == .home,
                            scenePhase == .active,
                            !scrollBridge.isUserDragging(.home),
                            !scrollBridge.isUserScrolling(.home)
                        {
                            scrollBridge.holdReadingPosition(synced, for: .home)
                            processLiveUpdates(for: .home, viewModel: homeViewModel)
                        }
                    }
                }

                guard inactiveAt != nil,
                    awayDuration >= 60,
                    let dimension = detectionDimension(for: selectedTimeline)
                else { return }

                Task {
                    await detectionManager.checkForNewItems(
                        dimension: dimension,
                        force: true
                    )
                }

            case .inactive, .background:
                // Capture the live visible post right before leaving (even mid-deceleration),
                // while preserving any untouched restored anchor.
                captureVisibleReadingAnchorForDeparture()
                TimelineLaunchPolicy.recordLeaving()
                let models = [homeViewModel, localViewModel, federatedViewModel] + pinnedTimelineStore.allViewModels
                for model in models { model.cancelBackgroundTasks() }
                flushTimelineCachesOnDeparture(models: models)
                if lastInactiveAt == nil {
                    lastInactiveAt = Date()
                }
            @unknown default:
                break
            }
        }
        .onDisappear {
            scrollBridge.setActive(false)
            startupDeferredTask?.cancel()
            announcementBadgeTask?.cancel()
        }
        // Boost/quote sheet + confirm-boost / delete-post alerts attach at the
        // body root rather than inside the scroll view's modifier chain — that
        // nested attachment was racing with navigation transitions and made
        // sheet/alert bindings flicker when the user pushed/popped status detail.
        .multiAccountActionSheet(actionSurface: actionSurface)
        .sheet(item: $actionSurface.boostDialogStatus) { status in
            let quoteInfo = QuoteButtonInfo.forStatus(
                status,
                currentUserID: appState.currentAccount?.id
            )
            BoostOrQuoteDialog(
                status: status,
                isBoosted: status.reblogged,
                canQuote: quoteInfo.isEnabled,
                quoteButtonTitle: quoteInfo.title,
                quoteButtonSubtitle: quoteInfo.subtitle,
                onBoost: {
                    Task {
                        await interactionService.toggleBoost(status, askFirst: false)
                    }
                },
                onUnboost: {
                    Task {
                        await interactionService.toggleBoost(status, askFirst: false)
                    }
                },
                onQuote: {
                    actionSurface.startQuote(from: status)
                },
                onDismiss: {
                    actionSurface.dismissBoostDialog()
                }
            )
        }
        .alert(
            item: Binding(
                get: { interactionService.activeAlert },
                set: { _ in interactionService.activeAlert = nil }
            )
        ) { alert in
            switch alert {
            case .confirmBoost(let didConfirm):
                return Alert(
                    title: Text(MoroL10n.Timeline.confirmBoostTitle),
                    message: Text(MoroL10n.Timeline.confirmBoostMessage),
                    primaryButton: .default(Text(MoroL10n.Timeline.confirmBoostAction)) {
                        didConfirm(true)
                    },
                    secondaryButton: .cancel(Text(MoroL10n.Common.cancel)) {
                        didConfirm(false)
                    }
                )
            }
        }
        .alert(
            MoroL10n.ComposeDrafts.deleteConfirmTitle,
            isPresented: Binding(
                get: { actionSurface.deleteRequest != nil },
                set: {
                    if !$0 { actionSurface.clearDeleteRequest() }
                }
            )
        ) {
            Button(
                actionSurface.deleteRequest?.shouldRedraft == true
                    ? MoroL10n.ComposeDrafts.deleteAndRedraftAction
                    : MoroL10n.ComposeDrafts.deleteAction,
                role: .destructive
            ) {
                if let request = actionSurface.deleteRequest {
                    handlers.performDelete(request.status, redraft: request.shouldRedraft)
                }
                actionSurface.clearDeleteRequest()
            }
            Button(MoroL10n.Common.cancel, role: .cancel) {
                actionSurface.clearDeleteRequest()
            }
        } message: {
            Text(MoroL10n.ComposeDrafts.deleteConfirmMessage)
        }
        .fullScreenCover(item: $actionSurface.composeContext) { wrapper in
            ComposeView(
                context: wrapper.context,
                apiClient: apiClient,
                currentUserID: appState.currentAccount?.id,
                accountSwitching: ComposeAccountSwitching.live(
                    sessions: settingsContext.accountSessions,
                    activeSessionID: settingsContext.activeSessionID
                ),
                initialDraft: wrapper.draft,
                onDismiss: { actionSurface.composeContext = nil }
            ) { _ in }
            .environmentObject(appState)
        }
        .sheet(item: $actionSurface.reportStatus) { status in
            ReportView(
                status: status,
                apiClient: apiClient,
                onDismiss: { actionSurface.dismissReport() }
            )
        }
    }

    private var hasLocalModal: Bool {
        actionSurface.composeContext != nil || actionSurface.boostDialogStatus != nil
            || actionSurface.multiAccountActionRequest != nil
            || actionSurface.reportStatus != nil || actionSurface.deleteRequest != nil
            || interactionService.activeAlert != nil
    }

    @MainActor
    private func captureVisibleReadingAnchorForDeparture() {
        let target = viewModel
        guard target.hasReadingState, !target.statuses.isEmpty, !target.isAwaitingInitialCacheCheck else {
            return
        }
        if let held = scrollBridge.heldRestoredAnchor(for: selectedTimeline),
            target.statuses.contains(where: { $0.id == held.statusID }) {
            target.saveReadingAnchor(held)
            return
        }
        if let anchor = scrollBridge.readingAnchors(for: selectedTimeline).first {
            target.saveReadingAnchor(anchor)
        }
    }

    @MainActor
    private func flushTimelineCachesOnDeparture(models: [TimelineViewModel]) {
        let modelsToFlush = models.filter(\.hasReadingState)
        guard !modelsToFlush.isEmpty else { return }
        let shouldSyncMarker = settings.syncReadingPositionWithServer
        let homeModel = homeViewModel
        #if os(iOS)
        let guardBox = BackgroundFlushGuard()
        guardBox.begin(name: "moro.timeline.flush")
        Task { @MainActor in
            defer { guardBox.end() }
            for model in modelsToFlush {
                await model.flushCacheWrites()
            }
            if shouldSyncMarker {
                await homeModel.flushPendingMarkerSave()
            }
        }
        #else
        Task {
            for model in modelsToFlush {
                await model.flushCacheWrites()
            }
            if shouldSyncMarker {
                await homeModel.flushPendingMarkerSave()
            }
        }
        #endif
    }

    private var activeListPollingKey: String? {
        guard isActive, scenePhase == .active, case .list = selectedTimeline else { return nil }
        return "\(cacheClientID):\(selectedTimeline.id)"
    }

    var sceneCanvasColor: Color {
        (sceneDescriptor?.canvas ?? .content).backgroundColor(in: theme)
    }

    @ViewBuilder
    var timelinePager: some View {
        #if os(iOS)
            TimelinePagerHost(
                selection: $selectedTimeline,
                pages: builtinPagerPages + pinnedPagerPages,
                onTransitionStarted: freezeTimelinePosition,
                onPagePresented: restorePresentedTimelinePosition
            )
        #else
            TabView(selection: $selectedTimeline) {
                timelineScrollView(viewModel: homeViewModel, timelineType: .home)
                    .tag(TimelineType.home)

                timelineScrollView(viewModel: localViewModel, timelineType: .local)
                    .tag(TimelineType.local)

                timelineScrollView(viewModel: federatedViewModel, timelineType: .federated)
                    .tag(TimelineType.federated)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        #endif
    }

    @MainActor
    private func freezeTimelinePosition(_ timeline: TimelineType) {
        let session = pageSessionStore.session(for: timeline)
        session.captureNativeContentOffset(scrollBridge.nativeContentOffset(for: timeline))
        session.freezeVisibility()
        scrollBridge.setFrozen(true, for: timeline)
    }

    @MainActor
    private func restorePresentedTimelinePosition(_ timeline: TimelineType) {
        let session = pageSessionStore.session(for: timeline)
        let savedOffset = session.contentOffsetY
        let nativeContentOffset = session.nativeContentOffset
        let statusID = session.topVisibleStatusID
        let shouldRestore = savedOffset > 1 && statusID != nil

        // Register the actual displayed page synchronously. Only layout/offset
        // restoration is deferred; selection onChange must not invalidate it.
        let presentation = scrollBridge.beginPresentation(for: timeline)
        session.freezeVisibility()
        Task { @MainActor in
            defer {
                if scrollBridge.isCurrentPresentation(presentation) {
                    session.resumeVisibilityTracking()
                    scrollBridge.finishPresentation(presentation)
                }
            }
            await Task.yield()
            guard selectedTimeline == timeline,
                scrollBridge.isCurrentPresentation(presentation) else { return }
            let chromeFraction = scrollBridge.setPresentedTimeline(timeline)
            onChromeFraction?(chromeFraction)
            if let nativeContentOffset,
                scrollBridge.restoreNativeContentOffset(nativeContentOffset, for: timeline)
            {
                await Task.yield()
            } else if shouldRestore, let statusID {
                let targetID = chromeFraction < 0.5
                    ? timelineHeaderSafeAnchorID(for: statusID)
                    : statusID
                scrollBridge.restoreScrollPosition(timeline, targetID: targetID)
                await Task.yield()
            }
            // The matching transaction's defer releases the page even when there
            // is no saved anchor or native scroll view yet. A superseded task
            // cannot unfreeze a newer presentation of the same timeline.
        }
    }

    #if os(iOS)
        private var pagerPageConfigurationID: String {
            [
                isActive ? "active" : "inactive",
                String(Int(bottomContentInset.rounded())),
            ].joined(separator: ":")
        }

        private var builtinPagerPages: [TimelinePagerPage] {
            [
                .init(
                    type: .home,
                    configurationID: pagerPageConfigurationID,
                    view: AnyView(
                        TimelineObservedPage(viewModel: homeViewModel) {
                            timelineScrollView(viewModel: homeViewModel, timelineType: .home)
                        }
                        .environment(\.threadSplitSelection, threadSplitSelection)
                        .environment(\.postSwipeDrawerGate, postSwipeDrawerGate)
                    )
                ),
                .init(
                    type: .local,
                    configurationID: pagerPageConfigurationID,
                    view: AnyView(
                        TimelineObservedPage(viewModel: localViewModel) {
                            timelineScrollView(viewModel: localViewModel, timelineType: .local)
                        }
                        .environment(\.threadSplitSelection, threadSplitSelection)
                        .environment(\.postSwipeDrawerGate, postSwipeDrawerGate)
                    )
                ),
                .init(
                    type: .federated,
                    configurationID: pagerPageConfigurationID,
                    view: AnyView(
                        TimelineObservedPage(viewModel: federatedViewModel) {
                            timelineScrollView(
                                viewModel: federatedViewModel,
                                timelineType: .federated
                            )
                        }
                        .environment(\.threadSplitSelection, threadSplitSelection)
                        .environment(\.postSwipeDrawerGate, postSwipeDrawerGate)
                    )
                ),
            ]
        }

        /// One pager page per pinned timeline, appended after the built-in three.
        private var pinnedPagerPages: [TimelinePagerPage] {
            pinnedTimelineTypes.map { type in
                let pageViewModel = pinnedViewModel(for: type)
                return TimelinePagerPage(
                    type: type,
                    configurationID: pagerPageConfigurationID,
                    view: AnyView(
                        TimelineObservedPage(viewModel: pageViewModel) {
                            timelineScrollView(viewModel: pageViewModel, timelineType: type)
                        }
                        .environment(\.threadSplitSelection, threadSplitSelection)
                        .environment(\.postSwipeDrawerGate, postSwipeDrawerGate)
                    )
                )
            }
        }
    #endif

    // MARK: - Interactions

    // MARK: - Post Interaction Handlers

    var handlers: PostInteractionHandlers {
        PostInteractionHandlers(
            interactionService: interactionService,
            actionSurface: actionSurface,
            postMenuActionCenter: postMenuActionCenter,
            apiClient: apiClient,
            appState: appState,
            router: router,
            onRemoveStatus: { id in viewModel.removeStatus(id: id) }
        )
    }

}

/// Titles the root only while the system bar is shown, so iPhone's pushed screens keep their
/// current back button.
private struct SystemBarTitle: ViewModifier {
    let title: String?

    func body(content: Content) -> some View {
        if let title {
            content.navigationTitle(title)
        } else {
            content
        }
    }
}

#if os(iOS)
private nonisolated final class BackgroundFlushGuard: Sendable {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private let taskID = OSAllocatedUnfairLock<UIBackgroundTaskIdentifier>(initialState: .invalid)

    @MainActor
    func begin(name: String) {
        let id = UIApplication.shared.beginBackgroundTask(withName: name) { [self] in
            self.end()
        }
        taskID.withLock { $0 = id }
    }

    func end() {
        let id = taskID.withLock { current -> UIBackgroundTaskIdentifier in
            let previous = current
            current = .invalid
            return previous
        }
        guard id != .invalid else { return }
        Task { @MainActor in
            UIApplication.shared.endBackgroundTask(id)
        }
    }
}
#endif
