//
//  MainTabView.swift
//  moro
//
//  App-level navigation shell with bottom tabs.
//

import Combine
import SwiftUI

#if os(iOS)
    import UIKit
#endif

/// Injects a `MoroTheme` derived from the *live* system color scheme + the user's selected accent
/// into a UIKit-hosted tab root, so a dark/light or accent change updates the hosted SwiftUI in
/// place — the shell no longer re-roots every tab just to push a fresh theme in. Mirrors the
/// app-root `AppCoordinatorView.effectiveTheme`; keep the two in sync.
private struct SystemColorSchemeMoroTheme: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var settings = AppSettings.shared

    func body(content: Content) -> some View {
        content
            .moroTheme(
                MoroTheme(
                    colorScheme: colorScheme,
                    accent: settings.accentStyle,
                    themeColor: settings.themeColor,
                    customThemeColor: settings.customThemeColor,
                    postFontSize: settings.postFontSize,
                    colorSchemeContrast: colorSchemeContrast,
                    dynamicTypeSize: dynamicTypeSize
                )
            )
            .environment(
                \.moroMediaPrefs,
                MoroMediaPreferences(settings: settings)
            )
    }
}

struct MainTabView: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.cacheManager) private var cacheManager
    @Environment(\.openURL) private var systemOpenURL
    @Environment(\.moroSceneRoutingBridge) private var sceneRoutingBridge
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var appState: AppState

    let apiClient: MastodonAPI
    let onLogout: () -> Void
    let accountSessions: [StoredAccountSession]
    let activeSessionID: String?
    let onSwitchAccount: (String) -> Void
    let onRemoveAccount: (String) -> Void
    let onAccountAuthenticated: (String, Account, URL) -> Void
    private let showcaseStart: ShowcaseStart?

    @StateObject private var coordinator: RootTabCoordinator
    @StateObject private var composeCoordinator = ComposeSessionCoordinator()
    @StateObject private var threadSplitSelection = ThreadSplitSelection()
    @ObservedObject private var notificationUnreadStore = NotificationUnreadStore.shared
    @ObservedObject private var inboxUnreadStore = InboxUnreadStore.shared
    private let sharedComposeImportCoordinator = SharedComposeImportCoordinator()

    init(
        apiClient: MastodonAPI,
        onLogout: @escaping () -> Void,
        accountSessions: [StoredAccountSession],
        activeSessionID: String?,
        onSwitchAccount: @escaping (String) -> Void,
        onRemoveAccount: @escaping (String) -> Void,
        onAccountAuthenticated: @escaping (String, Account, URL) -> Void,
        showcaseStart: ShowcaseStart? = nil
    ) {
        self.apiClient = apiClient
        self.onLogout = onLogout
        self.accountSessions = accountSessions
        self.activeSessionID = activeSessionID
        self.onSwitchAccount = onSwitchAccount
        self.onRemoveAccount = onRemoveAccount
        self.onAccountAuthenticated = onAccountAuthenticated
        self.showcaseStart = showcaseStart
        let session = accountSessions.first { $0.id == activeSessionID }
        _coordinator = StateObject(wrappedValue: RootTabCoordinator(
            tabPreferences: NavigationTabPreferences(session: session)
        ))
    }

    private struct NotificationOpenTaskID: Equatable {
        let requestID: UUID?
        let sessionID: String?
        let isActive: Bool
        let isUnobstructed: Bool
    }

    private var notificationOpenTaskID: NotificationOpenTaskID {
        NotificationOpenTaskID(
            requestID: notificationUnreadStore.pendingOpenRequest?.id,
            sessionID: activeSessionID,
            isActive: scenePhase == .active,
            isUnobstructed: coordinator.presentedSheet == nil
                && !coordinator.isFullComposerPresented && !composeCoordinator.isPublishing
                && !composeCoordinator.pendingAccountSwitchAlertPresented && !coordinator.showAddAccountLogin
        )
    }

    private var activeAccountIDForSharedImport: String? {
        appState.currentAccount?.id
            ?? accountSessions.first(where: { $0.id == activeSessionID })?.account.id
    }

    /// Identity of the *content* the shell hosts — decides when the tab hosting controllers
    /// get re-rooted. Now just the account: the tab roots derive their theme from the live
    /// system color scheme (`SystemColorSchemeMoroTheme`), so dark/light updates in place
    /// without a re-root; accent is fixed to `.monochrome`; and the bottom tab bar re-reads
    /// its icon theme itself on every `apply`. (Account changes recreate MainTabView via
    /// `.id`, so this is effectively constant per instance — kept as a safety net.)
    private var contentVersion: String {
        activeSessionID ?? "no-active-session"
    }

    /// Touch and hold the Me tab to switch accounts.
    private var accountSwitcherConfiguration: AccountSwitcherConfiguration {
        AccountSwitcherConfiguration(
            sessions: accountSessions,
            activeSessionID: activeSessionID,
            onSwitch: { sessionID in
                composeCoordinator.confirmBeforeAccountChange {
                    onSwitchAccount(sessionID)
                }
            },
            onAddAccount: presentAddAccount,
            onPresentationChange: { coordinator.isAccountSwitcherPresented = $0 }
        )
    }

    private var currentTabAvatarURL: URL? {
        appState.currentAccount?.avatarURL
            ?? accountSessions.first(where: { $0.id == activeSessionID })?.account.avatarURL
            ?? accountSessions.first?.account.avatarURL
    }

    private var currentDrawerAccount: Account? {
        appState.currentAccount
            ?? accountSessions.first(where: { $0.id == activeSessionID })?.account
            ?? accountSessions.first?.account
    }

    private var shellStack: some View {
        ZStack(alignment: .topLeading) {
            MainShellContainerRepresentable(
                coordinator: coordinator,
                theme: theme,
                unreadInboxCount: inboxUnreadStore.totalUnreadCount,
                currentUserAvatarURL: currentTabAvatarURL,
                contentVersion: contentVersion,
                homeView: homeRootView,
                exploreView: exploreRootView,
                inboxView: inboxRootView,
                meView: meRootView,
                routeView: routeView(for:router:),
                accountSwitcher: accountSwitcherConfiguration,
                additionalRootView: additionalRootView(for:)
            )

            ComposeOverlayHost(
                composeCoordinator: composeCoordinator,
                tabCoordinator: coordinator,
                fallbackAccount: currentDrawerAccount,
                onAfterSheetDismiss: consumePendingSharedDraftIfNeeded
            )
            .zIndex(40)

            MoroNavigationDrawerHost(
                coordinator: coordinator,
                currentAccount: currentDrawerAccount,
                accountSessions: accountSessions,
                activeSessionID: activeSessionID,
                onSwitchAccount: { sessionID in
                    composeCoordinator.confirmBeforeAccountChange {
                        coordinator.popAllToRoot()
                        onSwitchAccount(sessionID)
                    }
                },
                onAddAccount: {
                    coordinator.popAllToRoot()
                    presentAddAccount()
                }
            )
            .zIndex(50)
        }
        // UIKit owns the system bars and their safe-area backgrounds. Give the shell the
        // full window so pushed scenes can carry their canvas through the bottom inset, and
        // so the tab bar controller reaches the display edge: on iPhone Duo the status bar
        // sits on the side, and a shell inset from that edge keeps its bars horizontal.
        .ignoresSafeArea(.container)
        .background(composeSheetHost)
        .onChange(of: coordinator.composeContext?.id, initial: true) { _, _ in
            guard let wrapper = coordinator.composeContext else { return }
            coordinator.composeContext = nil
            configureComposeCoordinator()
            composeCoordinator.open(ComposeLaunchRequest(wrapper: wrapper))
        }
    }

    private var composeSheetHost: some View {
        let allowInline = ComposeInlineLayoutPolicy.supportsInlineDock(
            verticalSizeClass: verticalSizeClass,
            dynamicTypeSize: dynamicTypeSize
        )
        return Color.clear
            .sheet(
                item: $composeCoordinator.presentedSheetSession,
                onDismiss: {
                    composeCoordinator.handleSheetDismissed(
                        onAfterDismiss: consumePendingSharedDraftIfNeeded
                    )
                }
            ) { session in
                ComposeView(
                    session: session,
                    onMinimize: { composeCoordinator.minimize() },
                    onSwitchToInline: allowInline ? { composeCoordinator.switchToInlineDock() } : nil,
                    onFinishDismiss: { finished, discardDraft in
                        composeCoordinator.finishSession(finished, discardDraft: discardDraft)
                    }
                )
                .environmentObject(appState)
                .moroNavigationSheetSurface(detents: [.large])
                .onAppear { composeCoordinator.sheetDidAppear(session) }
            }
            .onChange(of: verticalSizeClass) { _, _ in configureComposeCoordinator() }
            .onChange(of: dynamicTypeSize) { _, _ in configureComposeCoordinator() }
            .onChange(of: accountSessions.map(\.id)) { _, _ in configureComposeCoordinator() }
    }

    var body: some View {
        shellStack
        .sheet(item: $coordinator.presentedSheet, onDismiss: coordinator.runActionsAfterSheetDismiss) { destination in
            switch destination {
            case .settings:
                SettingsSheetView(apiClient: apiClient)
                    .environment(\.settingsContext, settingsContext)
                    .environment(\.composeSessionCoordinator, composeCoordinator)
                    .environment(\.activeAccountKey, activeSessionID ?? "no-active-session")
                    .moroNavigationSheetSurface(detents: [.large])
            case .navigationCustomization:
                NavigationStack {
                    NavigationCustomizationView(
                        coordinator: coordinator, accountHandle: settingsContext.activeAccountHandle
                    )
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(MoroL10n.Common.done) { coordinator.dismissPresentedSheet() }
                                .accessibilityIdentifier("navigationCustomization.done")
                        }
                    }
                }
                .moroNavigationSheetSurface(detents: [.large])
            case .search(let autoFocus):
                SearchSheetView(
                    apiClient: apiClient,
                    autoFocusSearch: autoFocus,
                    routeView: routeView(for:router:)
                )
                .environment(\.activeAccountKey, activeSessionID ?? "no-active-session")
                .environment(\.settingsContext, settingsContext)
                .environment(\.composeSessionCoordinator, composeCoordinator)
                .environment(\.settingsPresentationAction) {
                    coordinator.dismissPresentedSheet { coordinator.presentSettings() }
                }
                .moroNavigationSheetSurface(detents: [.large])
            }
        }
        .fullScreenCover(isPresented: $coordinator.showAddAccountLogin) {
            AddAccountLoginContainer {
                coordinator.showAddAccountLogin = false
            } onAuthSuccess: { token, account, instanceURL in
                coordinator.showAddAccountLogin = false
                onAccountAuthenticated(token, account, instanceURL)
            }
        }
        .onAppear {
            configureComposeCoordinator()
            consumePendingQuickActionIfNeeded()
            consumePendingShortcutActionIfNeeded()
            consumePendingSpotlightTargetIfNeeded()
            consumePendingSharedDraftIfNeeded()
            syncHomeScreenQuickActions()
            MoroSpotlightIndexer.shared.indexRemoteInstances(AppSettings.shared.savedRemoteInstances)
            ensureInboxStreamSubscription()
            updateNotificationListVisibility()
            #if DEBUG
            applyShowcaseStart()
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: SharedComposeHandoff.received)) { _ in
            guard scenePhase == .active else { return }
            consumePendingSharedDraftIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: AppQuickActionCenter.didReceiveDestination)) { _ in
            consumePendingQuickActionIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: MoroWidgetHandoffStore.didWriteNotification)) { _ in
            consumePendingQuickActionIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: AppQuickActionCenter.didReceiveShortcutAction)) { _ in
            consumePendingShortcutActionIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: MoroShortcutHandoffStore.didWriteNotification)) { _ in
            consumePendingShortcutActionIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: AppQuickActionCenter.didReceiveSpotlightTarget)) { _ in
            consumePendingSpotlightTargetIfNeeded()
        }
        .onReceive(sceneRoutingBridge?.$revision.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { _ in
            consumePendingQuickActionIfNeeded()
            consumePendingShortcutActionIfNeeded()
            consumePendingSpotlightTargetIfNeeded()
        }
        .focusedSceneValue(\.moroWindowActions, windowActions)
        .environment(\.postSwipeDrawerGate, coordinator.drawerGate)
        .task(id: activeSessionID) {
            async let instanceMetadataLoad: Void = refreshInstanceMetadataIfNeeded()
            ensureInboxStreamSubscription()
            await notificationUnreadStore.activate(
                sessionID: activeSessionID,
                availableSessionIDs: accountSessions.map(\.id),
                apiClient: apiClient
            )
            await inboxUnreadStore.activate(
                sessionID: activeSessionID,
                availableSessionIDs: accountSessions.map(\.id),
                apiClient: apiClient
            )
            updateNotificationListVisibility()
            syncHomeScreenQuickActions()
            await instanceMetadataLoad
        }
        .onChange(of: scenePhase) { _, newPhase in
            composeCoordinator.handleScenePhaseChange(newPhase)
            syncHomeScreenQuickActions()
            guard newPhase == .active else { return }
            coordinator.noteAppBecameActive()
            consumePendingQuickActionIfNeeded()
            consumePendingShortcutActionIfNeeded()
            consumePendingSpotlightTargetIfNeeded()
            consumePendingSharedDraftIfNeeded()
            ensureInboxStreamSubscription()
            // The socket may have died or given up while suspended; app-wide background/foreground
            // suspension is managed by StreamWatcher itself so multi-window iPad scenes stay isolated.
            StreamWatcher.shared.ensureConnected(skipBackoff: true)
            Task {
                async let instanceMetadataRefresh: Void = refreshInstanceMetadataIfNeeded()
                async let notificationRefresh: Void = notificationUnreadStore.reconcileActiveCount()
                async let inboxRefresh: Void = inboxUnreadStore.reconcileActiveCount()
                _ = await (
                    instanceMetadataRefresh,
                    notificationRefresh,
                    inboxRefresh
                )
            }
        }
        .onChange(of: activeSessionID) { _, _ in
            configureComposeCoordinator()
            consumePendingQuickActionIfNeeded()
            consumePendingShortcutActionIfNeeded()
            consumePendingSpotlightTargetIfNeeded()
            consumePendingSharedDraftIfNeeded()
            syncHomeScreenQuickActions()
        }
        .onChange(of: appState.currentAccount?.id) { _, _ in
            consumePendingQuickActionIfNeeded()
            consumePendingShortcutActionIfNeeded()
            consumePendingSpotlightTargetIfNeeded()
            consumePendingSharedDraftIfNeeded()
            syncHomeScreenQuickActions()
        }
        .onChange(of: appState.currentAccount?.acct) { _, _ in
            syncHomeScreenQuickActions()
        }
        .onChange(of: notificationUnreadStore.activeUnreadCount) { _, _ in
            syncHomeScreenQuickActions()
        }
        .onChange(of: coordinator.isInboxVisible) { _, _ in
            updateNotificationListVisibility()
        }
        .task(id: notificationOpenTaskID) {
            await handlePendingNotificationOpenIfNeeded()
        }
    }

    private func configureComposeCoordinator() {
        coordinator.composeSessionCoordinator = composeCoordinator
        let allowInlineDock = ComposeInlineLayoutPolicy.supportsInlineDock(
            verticalSizeClass: verticalSizeClass,
            dynamicTypeSize: dynamicTypeSize
        )
        composeCoordinator.activeSession?.viewModel.availablePostingAccounts.removeAll { account in
            !accountSessions.contains { $0.id == account.sessionID }
        }
        let currentAPIClient = apiClient
        let currentAppState = appState
        let sessions = accountSessions
        let sessionID = activeSessionID
        composeCoordinator.configure(
            accountSessionID: sessionID,
            dismissOverlyingRootSheet: { [weak coordinator] then in
                if let coordinator {
                    coordinator.dismissPresentedSheet(then: then)
                } else {
                    then()
                }
            },
            inlineDockAllowed: { allowInlineDock },
            sessionFactory: { request in
                ComposeLiveSession(
                    context: request.wrapper.context,
                    apiClient: currentAPIClient,
                    currentUserID: currentAppState.currentAccount?.id,
                    accountSwitching: ComposeAccountSwitching.live(
                        sessions: sessions,
                        activeSessionID: sessionID
                    ),
                    initialDraft: request.wrapper.draft,
                    sharedImport: request.wrapper.sharedImport,
                    onPublish: request.onPublish
                )
            }
        )
    }

    private func refreshInstanceMetadataIfNeeded() async {
        _ = try? await InstanceMetadataStore.shared.load(apiClient: apiClient)
    }

    private func presentAddAccount() {
        composeCoordinator.confirmBeforeAccountChange {
            coordinator.showAddAccountLogin = true
        }
    }

    private var settingsContext: SettingsContext {
        SettingsContext(
            onLogout: {
                coordinator.dismissPresentedSheet {
                    composeCoordinator.confirmBeforeAccountChange {
                        onLogout()
                    }
                }
            },
            accountSessions: accountSessions,
            activeSessionID: activeSessionID,
            onSwitchAccount: { sessionID in
                coordinator.dismissPresentedSheet {
                    composeCoordinator.confirmBeforeAccountChange {
                        coordinator.popAllToRoot()
                        onSwitchAccount(sessionID)
                    }
                }
            },
            onAddAccount: {
                coordinator.popAllToRoot()
                coordinator.dismissPresentedSheet(then: presentAddAccount)
            },
            onRemoveAccount: { sessionID in
                if sessionID == activeSessionID || composeCoordinator.activeSession?.viewModel.postingSessionID == sessionID {
                    coordinator.dismissPresentedSheet {
                        composeCoordinator.confirmBeforeAccountChange { onRemoveAccount(sessionID) }
                    }
                } else {
                    onRemoveAccount(sessionID)
                }
            },
            onOpenAccount: { acct in
                // Push once the sheet is gone so the profile lands on the visible stack.
                coordinator.dismissPresentedSheet { coordinator.navigate(to: .accountLookup(acct)) }
            },
            tabCoordinator: coordinator,
            composeCoordinator: composeCoordinator
        )
    }

    private var homeRootView: AnyView {
        routedView(
            AnyView(
                HomeTabRootView(
                    coordinator: coordinator,
                    composeCoordinator: composeCoordinator,
                    apiClient: apiClient,
                    cacheClientID: activeSessionID ?? "no-active-session"
                )
            ),
            router: coordinator.homeRouter
        )
    }

    private var exploreRootView: AnyView {
        routedView(
            AnyView(
                ThreadSplitView(
                    coordinator: coordinator, tab: .explore, router: coordinator.exploreRouter, apiClient: apiClient,
                    opensProfilesAndTopics: true
                ) {
                    ExploreTabRootView(coordinator: coordinator, apiClient: apiClient)
                }
            ),
            router: coordinator.exploreRouter
        )
    }

    private var inboxRootView: AnyView {
        routedView(
            AnyView(
                ThreadSplitView(
                    coordinator: coordinator, tab: .inbox, router: coordinator.inboxRouter, apiClient: apiClient
                ) {
                    InboxView(coordinator: coordinator, apiClient: apiClient, sessionID: activeSessionID)
                }
            ),
            router: coordinator.inboxRouter
        )
    }

    private var meRootView: AnyView {
        routedView(
            AnyView(
                ThreadSplitView(
                    coordinator: coordinator, tab: .me, router: coordinator.meRouter, apiClient: apiClient
                ) {
                    MeTabRootView(
                        coordinator: coordinator,
                        apiClient: apiClient,
                        accountSessions: accountSessions,
                        activeSessionID: activeSessionID
                    )
                }
            ),
            router: coordinator.meRouter
        )
    }

    private func additionalRootView(for tab: MainTab) -> AnyView {
        let content: AnyView
        switch tab {
        case .lists:
            content = AnyView(ListsRouteView(apiClient: apiClient))
        case .bookmarks:
            content = AnyView(BookmarksRouteView(apiClient: apiClient))
        case .favourites:
            content = AnyView(FavouritesRouteView(apiClient: apiClient))
        case .settings:
            var context = settingsContext
            context.isSettingsTab = true
            content = AnyView(
                SettingsSheetView(apiClient: apiClient, showsCloseButton: false)
                    .environment(\.settingsContext, context)
            )
        case .home, .explore, .inbox, .me:
            return AnyView(EmptyView())
        }
        return routedView(content, router: coordinator.router(for: tab))
    }

    private func routeView(for route: Route, router: AppRouter) -> AnyView {
        routedView(
            AppRouteViewFactory(
                apiClient: apiClient,
                appState: appState,
                cacheManager: cacheManager
            )
            .view(for: route),
            router: router
        )
    }

    private func routedView(_ content: AnyView, router: AppRouter) -> AnyView {
        AnyView(
            content
                .modifier(SystemColorSchemeMoroTheme())
                .environment(\.threadSplitSelection, threadSplitSelection)
                .environment(\.activeAccountKey, activeSessionID ?? "no-active-session")
                .environment(\.mastodonAPIClient, apiClient)
                .environment(\.settingsContext, settingsContext)
                .environment(\.composeSessionCoordinator, composeCoordinator)
                .environment(\.settingsPresentationAction) {
                    coordinator.presentSettings()
                }
                .environmentObject(appState)
                .environmentObject(router)
                .environment(\.appRouter, router)
                .environment(
                    \.openURL,
                    OpenURLAction { url in
                        URLHandler.shared.handleURL(
                            url,
                            router: router,
                            systemOpenURL: systemOpenURL
                        )
                        return .handled
                    }
                )
        )
    }

    #if DEBUG
    private func applyShowcaseStart() {
        guard let start = showcaseStart else { return }
        coordinator.selectTab(start.tab)
        guard let status = start.status else { return }
        // After the tab's list has laid out (and, on iPhone Duo's wide display, its split).
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            coordinator.router(for: start.tab).navigate(to: .statusDetail(status))
        }
    }
    #endif

    private func consumePendingSharedDraftIfNeeded() {
        guard scenePhase == .active, !composeCoordinator.isPublishing else { return }
        if let session = composeCoordinator.activeSession {
            guard !session.viewModel.isEditContext, !composeCoordinator.isFullSheetPresented,
                  session.nextPendingSharedImport() != nil else { return }
            coordinator.dismissPresentedSheet {
                guard composeCoordinator.activeSession?.id == session.id else { return }
                _ = composeCoordinator.handleIncomingSharedHandoffIfMinimized()
            }
            return
        }
        guard let resolution = coordinator.presentPendingSharedImport(
            using: sharedComposeImportCoordinator, accountID: activeAccountIDForSharedImport, sessionID: activeSessionID
        ) else {
            return
        }

        if resolution.sharedImport == nil {
            AppFeedbackCenter.shared.showInfo(MoroL10n.MainTab.sharedContent)
        } else {
            AppFeedbackCenter.shared.showInfo(MoroL10n.MainTab.sharedContentAttachments)
        }
    }

    private var windowActions: MoroWindowActions {
        MoroWindowActions(
            newPost: {
                coordinator.openQuickDestination(.compose, account: currentDrawerAccount)
            },
            openSearch: {
                coordinator.openQuickDestination(.search, account: currentDrawerAccount)
            },
            openSettings: {
                coordinator.presentSettings()
            },
            selectTab: { tab in
                coordinator.openTabOrRoute(tab, account: currentDrawerAccount)
            },
            toggleDrawer: {
                if coordinator.isDrawerPresented {
                    coordinator.closeDrawer()
                } else {
                    coordinator.openDrawer()
                }
            },
            refreshActiveTab: {
                coordinator.selectTab(coordinator.selectedTab)
            }
        )
    }

    private func consumePendingQuickActionIfNeeded() {
        let destination: MoroWidgetDestination?
        if let sceneDestination = sceneRoutingBridge?.consumePendingDestination() {
            destination = sceneDestination
        } else if scenePhase == .active {
            destination = AppQuickActionCenter.shared.consumePendingDestination()
        } else {
            destination = nil
        }
        guard let destination else { return }

        coordinator.openQuickDestination(destination, account: currentDrawerAccount)
        if destination == .inbox {
            updateNotificationListVisibility()
        }
    }

    private func consumePendingShortcutActionIfNeeded() {
        let action: MoroShortcutAction?
        if let sceneAction = sceneRoutingBridge?.consumePendingShortcutAction() {
            action = sceneAction
        } else if scenePhase == .active {
            action = AppQuickActionCenter.shared.consumePendingShortcutAction()
        } else {
            action = nil
        }
        guard let action else { return }

        coordinator.openShortcutAction(action, account: currentDrawerAccount, activeSessionID: activeSessionID)
    }

    private func consumePendingSpotlightTargetIfNeeded() {
        let target: MoroSpotlightTarget?
        if let sceneTarget = sceneRoutingBridge?.consumePendingSpotlightTarget() {
            target = sceneTarget
        } else if scenePhase == .active {
            target = AppQuickActionCenter.shared.consumePendingSpotlightTarget()
        } else {
            target = nil
        }
        guard let target else { return }

        switch target {
        case .remoteInstance(let domain):
            coordinator.openShortcutAction(
                .openRemoteInstance(domain: domain), account: currentDrawerAccount, activeSessionID: activeSessionID
            )

        case .bookmark(let indexedAccountKey, let statusID):
            let lookupKey = activeSessionID ?? indexedAccountKey
            let cached = BookmarkLibraryStore(accountKey: lookupKey).cachedStatuses
                .first { $0.id == statusID || $0.displayStatus.id == statusID }
            if let cached {
                coordinator.openSpotlightStatus(cached)
                return
            }
            Task { @MainActor in
                if let fetched = try? await apiClient.fetchStatusDetail(id: statusID) {
                    coordinator.openSpotlightStatus(fetched)
                } else {
                    AppFeedbackCenter.shared.showError(MoroL10n.Spotlight.openFailed)
                }
            }

        case .list(let indexedAccountKey, let listID):
            let lookupKey = activeSessionID ?? indexedAccountKey
            Task { @MainActor in
                if let lists = try? await apiClient.fetchLists(),
                    let list = lists.first(where: { $0.id == listID })
                {
                    coordinator.openSpotlightList(list, accountKey: lookupKey)
                } else {
                    coordinator.openShortcutAction(.openLists, account: currentDrawerAccount, activeSessionID: activeSessionID)
                }
            }
        }
    }

    private func syncHomeScreenQuickActions() {
        AppQuickActionCenter.shared.syncShortcutItems(
            account: currentDrawerAccount,
            unreadCount: notificationUnreadStore.activeUnreadCount
        )
    }

    private func updateNotificationListVisibility() {
        notificationUnreadStore.setNotificationListVisible(coordinator.isInboxVisible)
    }

    private func handlePendingNotificationOpenIfNeeded() async {
        guard notificationOpenTaskID.isActive, notificationOpenTaskID.isUnobstructed,
            let activeSessionID, let request = notificationUnreadStore.pendingOpenRequest,
            !Task.isCancelled
        else {
            return
        }

        // Show a usable fallback before either account switching or target lookup.
        coordinator.openPushNotification(.notifications)
        updateNotificationListVisibility()

        if let requestedSessionID = request.sessionID, requestedSessionID != activeSessionID {
            if accountSessions.contains(where: { $0.id == requestedSessionID }) {
                composeCoordinator.confirmBeforeAccountChange(isCurrent: {
                    notificationUnreadStore.pendingOpenRequest?.id == request.id
                }, onCancel: {
                    notificationUnreadStore.consumePendingNotificationOpen(id: request.id)
                }) {
                    guard notificationUnreadStore.pendingOpenRequest?.id == request.id else { return }
                    onSwitchAccount(requestedSessionID)
                }
            } else {
                // A removed account's server IDs must never be resolved on another account.
                notificationUnreadStore.consumePendingNotificationOpen(id: request.id)
            }
            return
        }

        let destination = await PushNotificationResolver.resolve(request.payload, apiClient: apiClient)
        guard !Task.isCancelled, self.activeSessionID == activeSessionID,
            notificationUnreadStore.pendingOpenRequest?.id == request.id
        else { return }

        notificationUnreadStore.consumePendingNotificationOpen(id: request.id)
        // Do not pull the user away if they started navigating while resolution ran.
        guard notificationOpenTaskID.isUnobstructed, coordinator.isInboxVisible,
            coordinator.inboxFilter == .all
        else { return }
        coordinator.openPushNotification(destination)
        updateNotificationListVisibility()
        if request.opensReplyComposer, case .status(let status) = destination {
            configureComposeCoordinator()
            composeCoordinator.open(
                ComposeLaunchRequest(
                    wrapper: ComposeContextWrapper(context: .reply(to: status)),
                    preferredMode: .inlineDock,
                    initialPostingSessionID: activeSessionID
                )
            )
        }
    }

    private func ensureInboxStreamSubscription() {
        StreamWatcher.shared.ensureUserSession(accessToken: appState.authToken)
    }

}

private struct HomeTabRootView: View {
    @ObservedObject var coordinator: RootTabCoordinator
    @ObservedObject var composeCoordinator: ComposeSessionCoordinator
    @ObservedObject private var inboxUnreadStore = InboxUnreadStore.shared
    @EnvironmentObject private var appState: AppState
    @Environment(\.moroTheme) private var theme
    @State private var composeVisibilitySubject = PassthroughSubject<Bool, Never>()

    let apiClient: MastodonAPI
    let cacheClientID: String

    private let composeButtonSize: CGFloat = 52
    private let composeButtonTabBarSpacing: CGFloat = 10

    private var navigationPolicy: NavigationAccessPolicy {
        NavigationAccessPolicy(
            tabLayout: coordinator.tabLayout,
            unreadInboxCount: inboxUnreadStore.totalUnreadCount,
            unreadAnnouncementsCount: appState.unreadAnnouncementsCount
        )
    }

    private var composeButtonBottomPadding: CGFloat {
        coordinator.tabBarHeight == 0 ? 22 : composeButtonTabBarSpacing
    }

    @ViewBuilder
    private var composeButtonOverlay: some View {
        HomeComposeButtonOverlay(
            size: composeButtonSize,
            isObscured: coordinator.isAccountSwitcherPresented
                || coordinator.isDrawerPresented
                || composeCoordinator.isMinimizedPillVisible
                || composeCoordinator.isInlineDockVisible,
            visibilitySubject: composeVisibilitySubject,
            onCompose: { coordinator.openCompose() }
        )
        .padding(.trailing, coordinator.tabBarTrailingInset)
        .padding(.bottom, composeButtonBottomPadding)
    }

    var body: some View {
        ThreadSplitView(coordinator: coordinator, tab: .home, router: coordinator.homeRouter, apiClient: apiClient) {
            timelineColumn
                .overlay(alignment: .bottomTrailing) {
                    // On iPad split view, anchoring the FAB inside the timeline column keeps
                    // the right thread column's Reply bar completely unobstructed.
                    if !coordinator.usesSystemHomeBar {
                        composeButtonOverlay
                    }
                }
        }
        // On hinged devices (iPhone Duo), place the FAB at the outer root's corner so it
        // stays clear of the fold between columns (system guidance for half-open posture).
        .overlay(alignment: .bottomTrailing) {
            if coordinator.usesSystemHomeBar {
                composeButtonOverlay
            }
        }
    }

    private var timelineColumn: some View {
        TimelineHomeView(
            apiClient: apiClient,
            cacheClientID: cacheClientID,
            selectedTimeline: Binding(
                get: { coordinator.timelineSelection },
                set: {
                    guard coordinator.timelineSelection != $0 else { return }
                    coordinator.timelineSelection = $0
                }
            ),
            onAvatarTap: {
                coordinator.openDrawer()
            },
            onOpenSearch: {
                coordinator.openExplore(autoFocus: true)
            },
            navigationPolicy: navigationPolicy,
            onTimelineSelectionChange: { timeline in
                guard coordinator.timelineSelection != timeline else { return }
                coordinator.timelineSelection = timeline
            },
            onChromeFraction: nil,
            onComposeVisibilityChange: { isVisible in
                composeVisibilitySubject.send(isVisible)
            },
            usesSystemNavigationBar: coordinator.usesSystemHomeBar,
            isActive: coordinator.selectedTab == .home && coordinator.isAtRoot(.home)
                && coordinator.presentedSheet == nil && !coordinator.isFullComposerPresented
                && !coordinator.showAddAccountLogin && !coordinator.isDrawerPresented,
            bottomContentInset: coordinator.tabBarHeight + composeButtonClearance,
            floatingTabBarHeight: coordinator.tabBarHeight
        )
        .environment(\.tabReselection, coordinator.tabReselection)
        .environment(\.postSwipeDrawerGate, coordinator.drawerGate)
    }

    private var composeButtonClearance: CGFloat {
        composeButtonSize + theme.spacing.xl
    }
}

/// Isolated floating compose button rendered with iOS 26 Liquid Glass (with automatic
/// solid high-contrast fallback) and scroll-responsive hide/reveal behavior.
private struct HomeComposeButtonOverlay: View {
    let size: CGFloat
    let isObscured: Bool
    let visibilitySubject: PassthroughSubject<Bool, Never>
    let onCompose: () -> Void

    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isScrollVisible = true

    private var isVisible: Bool {
        !isObscured && isScrollVisible
    }

    private var scale: CGFloat {
        if isObscured { return 0.6 }
        if !isScrollVisible { return reduceMotion ? 1 : 0.76 }
        return 1
    }

    private var verticalOffset: CGFloat {
        (!isObscured && !isScrollVisible && !reduceMotion) ? 12 : 0
    }

    var body: some View {
        Button(action: onCompose) {
            buttonSurface
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .accessibilityLabel(MoroL10n.Navigation.compose)
        .accessibilityIdentifier("home.composeButton")
        .scaleEffect(scale)
        .offset(y: verticalOffset)
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
        .animation(
            reduceMotion ? nil : .snappy(duration: 0.22),
            value: isObscured
        )
        .animation(
            reduceMotion
                ? nil
                : (isScrollVisible
                    ? .spring(response: 0.34, dampingFraction: 0.78)
                    : .snappy(duration: 0.22)),
            value: isScrollVisible
        )
        .onReceive(visibilitySubject) { nextVisible in
            guard isScrollVisible != nextVisible else { return }
            isScrollVisible = nextVisible
        }
        .onChange(of: isObscured) { _, obscured in
            if !obscured, !isScrollVisible {
                isScrollVisible = true
            }
        }
    }

    @ViewBuilder
    private var buttonSurface: some View {
        let glyph = Image(systemName: "plus")
            .font(.system(size: 21, weight: .semibold))
            .frame(width: size, height: size)

        if #available(iOS 26, *), !reduceTransparency, contrast != .increased {
            glyph
                .foregroundStyle(theme.colors.textPrimary)
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle())
        } else {
            glyph
                .foregroundStyle(theme.colors.primaryForeground)
                .background(theme.colors.primary500, in: Circle())
                .contentShape(Circle())
                .shadow(
                    color: Color.black.opacity(theme.colorScheme == .dark ? 0.30 : 0.18),
                    radius: 9,
                    y: 4
                )
        }
    }
}

private struct ExploreTabRootView: View {
    @ObservedObject var coordinator: RootTabCoordinator
    let apiClient: MastodonAPI

    var body: some View {
        SearchView(
            apiClient: apiClient, onEntryStateChanged: coordinator.setExploreSearchEntryActive,
            usesSystemBar: coordinator.usesSystemHomeBar)
            .environment(\.tabReselection, coordinator.tabReselection)
            .environment(\.tabActivation, coordinator.tabActivation)
    }
}

private struct MeTabRootView: View {
    /// Not observed: the profile only needs re-tap events, not every shell change.
    let coordinator: RootTabCoordinator
    @State private var tabReselection: TabReselection?
    @State private var tabActivation: TabActivation?
    @State private var showsSettingsButton: Bool
    @EnvironmentObject private var appState: AppState

    let apiClient: MastodonAPI
    let accountSessions: [StoredAccountSession]
    let activeSessionID: String?

    init(
        coordinator: RootTabCoordinator,
        apiClient: MastodonAPI,
        accountSessions: [StoredAccountSession],
        activeSessionID: String?
    ) {
        self.coordinator = coordinator
        self.apiClient = apiClient
        self.accountSessions = accountSessions
        self.activeSessionID = activeSessionID
        // Start from the current event so an earlier re-tap is not mistaken for a new one.
        _tabReselection = State(initialValue: coordinator.tabReselection)
        _tabActivation = State(initialValue: coordinator.tabActivation)
        _showsSettingsButton = State(
            initialValue: NavigationAccessPolicy(tabLayout: coordinator.tabLayout).showsProfileSettingsButton
        )
    }

    private var currentAccount: Account? {
        appState.currentAccount
            ?? accountSessions.first(where: { $0.id == activeSessionID })?.account
            ?? accountSessions.first?.account
    }

    var body: some View {
        ZStack(alignment: .top) {
            if let account = currentAccount {
                ProfileView(
                    account: account,
                    accountID: account.id,
                    onLogout: {},
                    apiClient: apiClient,
                    showsSettingsButton: showsSettingsButton
                )
                // The page's view models are created once per identity. While switching,
                // `currentAccount` can resolve to a fallback first; without this the real
                // account would then render with the fallback's loaded profile and posts.
                .id(account.id)
            } else {
                EmptyStateView(
                    spec: EmptyStateSpec(
                        icon: "person.crop.circle",
                        title: MoroL10n.Feedback.notLoggedIn,
                        message: MoroL10n.Timeline.emptyHomeMessage
                    )
                )
            }
        }
        .environment(\.tabReselection, tabReselection)
        .environment(\.tabActivation, tabActivation)
        .onReceive(coordinator.$tabReselection.removeDuplicates()) { tabReselection = $0 }
        .onReceive(coordinator.$tabActivation.removeDuplicates()) { tabActivation = $0 }
        .onReceive(
            coordinator.$tabLayout
                .map { NavigationAccessPolicy(tabLayout: $0).showsProfileSettingsButton }
                .removeDuplicates()
        ) {
            showsSettingsButton = $0
        }
    }
}

private struct AddAccountLoginContainer: View {
    @StateObject private var authService = AuthService()
    let onCancel: () -> Void
    let onAuthSuccess: (String, Account, URL) -> Void

    var body: some View {
        NavigationStack {
            LoginView(authService: authService, onAuthSuccess: onAuthSuccess)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        MoroToolbarButton(MoroL10n.Common.cancel, kind: .close) {
                            onCancel()
                        }
                    }
                }
        }
    }
}

#Preview {
    MainTabView(
        apiClient: MastodonClient(authInterceptor: AuthInterceptor(tokenProvider: AppState())),
        onLogout: {},
        accountSessions: [],
        activeSessionID: nil,
        onSwitchAccount: { _ in },
        onRemoveAccount: { _ in },
        onAccountAuthenticated: { _, _, _ in }
    )
    .environmentObject(AppState())
    .moroTheme(MoroTheme())
}

/// Store screenshots: where `MainTabView` starts, set by the screenshot harness.
struct ShowcaseStart {
    let tab: MainTab
    let status: Status?
}
