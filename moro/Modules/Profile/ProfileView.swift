//
//  ProfileView.swift
//  moro
//
//  User profile view with posts, replies, and media tabs.
//

import Combine
import SwiftUI

// MARK: - Profile View

private struct ProfileStatButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct ProfileDisableTopScrollEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

struct ProfileView: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.moroPlaybackScope) private var playbackScope
    @Environment(\.moroSceneDescriptor) private var sceneDescriptor
    /// iPhone Duo: a post is open in the Me tab's panel and its controls take over the bar.
    @Environment(\.threadSplitPanelOwnsBar) private var panelOwnsBar
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var reading: MoroPostReadingMetrics { theme.postReadingMetrics }
    @Environment(\.cacheManager) private var cacheManager
    @Environment(\.appRouter) private var router
    @Environment(\.activeAccountKey) private var activeAccountKey
    @StateObject private var profilePreferences = ProfilePresentationPreferences.shared
    @Environment(\.settingsPresentationAction) private var presentSettings
    @Environment(\.settingsContext) private var settingsContext
    @EnvironmentObject private var appState: AppState

    @StateObject private var viewModel: ProfileViewModel
    @StateObject private var textCollapseCoordinatorStore = PostTextCollapseCoordinatorStore()

    let account: Account?
    let accountID: String?
    let onLogout: () -> Void
    private let showsSettingsButtonOverride: Bool?
    private let apiClient: MastodonAPI
    @StateObject private var postMenuActionCenter: PostMenuActionCenter

    @State private var emojiSource: ProfileEmojiSource?
    @State private var catalogEmoji: [Account.Emoji] = []
    @State private var chromeState = ProfileChromeState()
    /// The Me tab's own profile refreshes quietly on coming back to it once older than five
    /// minutes (pushed profiles never get tab activations).
    @State private var autoRefresh = AutoRefreshSchedule(ttl: 5 * 60)
    @State private var retainedTabs: Set<ProfileViewModel.TabContentID> = []
    @State private var inactivePlayback = MediaPlaybackScope()
    @State private var scrollToTopRequest = 0
    @State private var collapseScrollRequest = 0
    @State private var actionPresentation = ProfileActionPresentationState()
    @State private var avatarPreview: Status.Attachment?
    @State private var isAvatarVisible = true
    @StateObject private var actionSurface = PostActionSurfaceCenter()

    @StateObject private var interactionService: PostInteractionService
    private let pullRefreshVisualThreshold: CGFloat = 72
    private let refreshFeedbackMinimumDuration: TimeInterval = 0.85
    private let pullRefreshIndicatorSize: CGFloat = 34
    // Used only before the native navigation bar has completed its first layout.
    @State private var navigationBarHeight: CGFloat = 44
    /// The native bar's bottom edge in window coordinates, once measured.
    @State private var navigationBarBottom: CGFloat?
    /// iPhone Duo with the bar in the vertical side bar: the page draws its own title band.
    @State private var navigationBarIsVertical = false

    private var profileChromeProgress: CGFloat {
        chromeState.headerProgress(
            bannerHeight: profileBannerBaseHeight,
            navigationBarHeight: navigationBarHeight
        )
    }

    /// The bar reads as solid once the collapsing chrome is mostly opaque.
    private var isNavigationChromeSolid: Bool { profileChromeProgress >= 0.55 }

    /// Bar controls: white over the banner, the theme's text color on the solid bar.
    /// Set explicitly because iOS 18 keeps the shell's white tint (invisible on a light
    /// bar) and resolves a plain menu label to the system accent in dark mode.
    private var navigationForeground: Color {
        isNavigationChromeSolid ? theme.colors.textPrimary : .white
    }

    private var navChromeVisible: Bool {
        profileChromeProgress >= 1
    }

    // Check if this is the current user's profile
    private var isCurrentUser: Bool {
        guard let currentAccountID = appState.currentAccount?.id,
            let profileAccountID = viewModel.account?.id ?? account?.id ?? accountID
        else {
            return false
        }
        return currentAccountID == profileAccountID
    }

    private var showsProfileSettingsButton: Bool {
        if let showsSettingsButtonOverride {
            return showsSettingsButtonOverride
        }
        if let coordinator = settingsContext.tabCoordinator {
            return NavigationAccessPolicy(tabLayout: coordinator.tabLayout).showsProfileSettingsButton
        }
        return true
    }

    init(
        account: Account?,
        accountID: String? = nil,
        onLogout: @escaping () -> Void,
        apiClient: MastodonAPI,
        showsSettingsButton: Bool? = nil
    ) {
        self.account = account
        self.accountID = accountID
        self.onLogout = onLogout
        self.showsSettingsButtonOverride = showsSettingsButton

        let resolvedAccountID = accountID ?? account?.id ?? ""
        // Required: a fallback client built here had no token, so every request on the
        // page failed silently.
        let resolvedClient = apiClient

        self.apiClient = resolvedClient
        _postMenuActionCenter = StateObject(
            wrappedValue: PostMenuActionCenter(apiClient: resolvedClient))

        _viewModel = StateObject(
            wrappedValue: ProfileViewModel(apiClient: resolvedClient, accountID: resolvedAccountID))
        _interactionService = StateObject(
            wrappedValue: PostInteractionService(apiClient: resolvedClient))
    }

    var body: some View {
        let source = ProfileEmojiSource(account: resolvedProfileAccount, server: apiClient.instanceURL)
        let emoji = ProfileAccountEmoji(accountID: source?.id,
            emojis: (source?.embedded ?? []) + (source == emojiSource ? catalogEmoji : []))
        return GeometryReader { geometry in
            let topSafeInset = resolvedTopSafeInset(geometry.safeAreaInsets.top)
            let topChromeHeight = navigationChromeHeight(topSafeInset: topSafeInset)
            let contentID = viewModel.selectedContentID
            let chromeLayout = chromeState.layout(
                for: contentID.tab, viewportHeight: geometry.size.height, topChromeHeight: topChromeHeight
            )
            // Keep a tab's native list and measured rows only while it has content to return to.
            let pages = viewModel.availableTabs.map { viewModel.contentID(for: $0) }.filter {
                $0 == contentID || (retainedTabs.contains($0) && viewModel.hasContent(for: $0.tab))
            }
            let pin = ProfileStickyTabLogic.pinThreshold(headerHeight: chromeState.headerHeight,
                                                         topChromeHeight: topChromeHeight)
            let firstOffset: CGFloat = retainedTabs.isEmpty
                ? 0
                : ProfileStickyTabLogic.activatedTabOffset(
                    savedOffset: 0,
                    currentScrollOffset: chromeState.scrollOffset,
                    currentPlacement: chromeLayout.tabPlacement,
                    pinThreshold: pin
                )

            ZStack(alignment: .top) {
                sceneCanvasColor
                    .ignoresSafeArea()

                profileHeaderBackground(
                    topSafeInset: topSafeInset,
                    scrollOffset: chromeState.scrollOffset,
                    pullDistance: chromeState.pullDistance
                )
                .allowsHitTesting(false)
                // The cover runs to the display edges, under a landscape notch or iPhone Duo's
                // vertical side bar, instead of stopping beside them.
                .ignoresSafeArea(.container, edges: .horizontal)

                ForEach(pages, id: \.self) { page in
                    let pageLayout = page == contentID ? chromeLayout : chromeState.layout(
                        for: page.tab, viewportHeight: geometry.size.height, topChromeHeight: topChromeHeight
                    )
                    profileScrollPage(page, profileEmoji: emoji, isActive: page == contentID, topSafeInset: topSafeInset,
                                      viewportHeight: geometry.size.height, topChromeHeight: topChromeHeight,
                                      chromeLayout: pageLayout, pinThreshold: pin, initialOffset: firstOffset)
                }

                profileNavigationChromeBackground(
                    topChromeHeight: topChromeHeight,
                    progress: profileChromeProgress,
                    showsBottomDivider: chromeLayout.tabPlacement != .topPinned
                )
                .ignoresSafeArea(.container, edges: .horizontal)
                .zIndex(1)

                if let tabOverlayOffset = chromeLayout.tabOverlayOffset {
                    tabBarSection(
                        hidesAccessibility: false,
                        placement: chromeLayout.tabPlacement
                    )
                        .offset(y: tabOverlayOffset)
                        .zIndex(2)
                }

                profilePullRefreshIndicator(topChromeHeight: topChromeHeight)
                    .zIndex(3)
            }
            .onChange(of: pages, initial: true) { _, pages in retainedTabs = Set(pages) }
        }
        .ignoresSafeArea(.container, edges: .top)
        .modifier(ProfileDisableTopScrollEdgeEffect())
        .background(sceneCanvasColor)
        .background {
            // The panel's controls sit on the plain side bar, not over the banner.
            ProfileNavigationBarHeightReader(
                tint: UIColor(panelOwnsBar ? theme.colors.textPrimary : navigationForeground)
            ) { metrics in
                navigationBarHeight = metrics.height
                navigationBarBottom = metrics.bottom
                navigationBarIsVertical = metrics.isVertical
            }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        // Keep system title empty and render the collapsed account name via `.principal`
        // (or the vertical-bar band on iPhone Duo) so custom emojis, empty-name fallback,
        // and long-name tightening/truncation behave consistently.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(
            isNavigationChromeSolid || panelOwnsBar ? colorScheme : .dark,
            for: .navigationBar
        )
        .toolbar {
            if !panelOwnsBar {
                if navChromeVisible && !navigationBarIsVertical {
                    ToolbarItem(placement: .principal) {
                        collapsedNavigationTitleView
                            .allowsHitTesting(false)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    profileNavigationAction
                }
            }
        }
        .environment(\.profileAccountEmoji, emoji)
        .environment(\.moroFilterContext, .account)
        .task(id: source) {
            guard let source else { return }
            let codes = source.missingCodes
            guard !codes.isEmpty,
                  let catalog = EmojiService.shared.dequeueCustomEmojiViewModel(for: source.domain, apiClient: apiClient)
            else { return }
            for await dictionary in catalog.$emojiDict.values {
                guard !Task.isCancelled else { return }
                guard let dictionary else { continue }
                catalogEmoji = codes.sorted().compactMap { code in
                    dictionary[code]?.first.map { Account.Emoji(shortcode: code, url: $0.url, staticURL: $0.staticURL) }
                }
                emojiSource = source
            }
        }
        .task {
            // Update currentAccountID in viewModel
            viewModel.currentAccountID = appState.currentAccount?.id
            await viewModel.setFeaturedTagsEnabled(profilePreferences.showsFeaturedTags(accountKey: activeAccountKey))
            await viewModel.loadInitial()
            autoRefresh.recordSuccess()
            await viewModel.loadFeaturedTags()
            syncCurrentUserProfileFromAppState()
        }
        .onChange(of: viewModel.selectedTab) { _, tab in
            Task { await viewModel.loadTabIfNeeded(tab) }
        }
        .onChange(of: viewModel.mediaPreferenceRevision) { _, _ in
            if viewModel.selectedTab == .media { Task { await viewModel.loadTabIfNeeded(.media) } }
        }
        .onChange(of: profilePreferences.revision) { _, _ in
            Task {
                await viewModel.setFeaturedTagsEnabled(profilePreferences.showsFeaturedTags(accountKey: activeAccountKey))
                await viewModel.loadFeaturedTags()
            }
        }
        .onChange(of: currentAccountSyncKey) { _, _ in
            syncCurrentUserProfileFromAppState()
        }
        .onTabActivate(.me) { refreshIfStale() }
        // Only the Me tab's root profile receives re-tap events (pushed profiles don't).
        .onTabReselect(.me) {
            if chromeState.scrollOffset > 1 {
                scrollToTopRequest += 1
            } else if chromeState.beginRefresh() {
                MoroRefreshFeedback.armed()
                runRefresh()
            }
        }
        .fullScreenCover(item: $avatarPreview) { attachment in
            ImagePreviewView(attachments: [attachment])
                .moroTheme(theme)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
        }
        .profileActionPresentations(
            presentation: $actionPresentation,
            actionSurface: actionSurface,
            interactionService: interactionService,
            viewModel: viewModel,
            appState: appState,
            fallbackAccount: account,
            apiClient: apiClient,
            refreshProfile: refreshProfileData,
            performDelete: performDelete
        )
    }

    private func profileScrollPage(_ id: ProfileViewModel.TabContentID, profileEmoji: ProfileAccountEmoji, isActive: Bool, topSafeInset: CGFloat,
                                   viewportHeight: CGFloat, topChromeHeight: CGFloat,
                                   chromeLayout: ProfileChromeLayout, pinThreshold: CGFloat,
                                   initialOffset: CGFloat) -> some View {
        let textCollapseCoordinator = textCollapseCoordinatorStore.coordinator(forKey: "\(id.tab.rawValue)")
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if isActive {
                        profileHeaderRow(topSafeInset: topSafeInset, profileEmoji: profileEmoji)
                            .background {
                                GeometryReader { proxy in
                                    Color.clear.preference(key: ProfileHeaderHeightKey.self, value: proxy.size.height)
                                }
                            }
                    } else {
                        Color.clear.frame(height: chromeState.headerHeight)
                    }
                    // Retained tabs measure their own bar when text, width or featured tags change.
                    naturalTabBarSection(isHidden: !isActive || chromeLayout.hidesNaturalTab, tab: id.tab)
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: ProfileTabBarHeightKey.self, value: proxy.size.height)
                            }
                        }

                    ProfileContentStream(viewModel: viewModel, tab: id.tab, apiClient: apiClient, postActions: postActions)
                        .equatable()
                        .moroReadableColumn()
                        .frame(minHeight: chromeLayout.pinnedContentHeight, alignment: .top)
                        .background(theme.colors.surfaceBase)
                }
            }
            .modifier(ProfileTabScrollPosition(
                initialOffset: initialOffset,
                isActive: isActive,
                currentScrollOffset: chromeState.scrollOffset,
                currentPlacement: chromeLayout.tabPlacement,
                pinThreshold: pinThreshold,
                viewportHeight: viewportHeight,
                scrollToTopRequest: scrollToTopRequest,
                collapseScrollRequest: collapseScrollRequest,
                phaseChanged: { oldPhase, newPhase in
                    if id == viewModel.selectedContentID, chromeState.didReleasePull(oldPhase: oldPhase, newPhase: newPhase) {
                        startPullRefreshIfNeeded()
                    }
                }
            ) { offset in
                if id == viewModel.selectedContentID { updateScrollState(offset) }
            })
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.always, axes: .vertical)
            .scrollDisabled(!isActive)
            .modifier(ProfileDisableTopScrollEdgeEffect())
            .ignoresSafeArea(.container, edges: .top)
            .postTextCollapseContainer(
                coordinator: textCollapseCoordinator,
                isActive: isActive,
                topExtraInset: topChromeHeight + chromeLayout.tabBarHeight,
                bottomOverlayPadding: 12,
                onPrepareScrollBack: { _ in collapseScrollRequest &+= 1 },
                onScrollToRow: { rowID in
                    if reduceMotion {
                        proxy.scrollTo(rowID, anchor: .top)
                    } else {
                        withAnimation(.easeInOut(duration: 0.44)) {
                            proxy.scrollTo(rowID, anchor: .top)
                        }
                    }
                }
            )
            .environment(\.animatesPostEmoji, true)
            .onPreferenceChange(ProfileHeaderHeightKey.self) { height in
                if id == viewModel.selectedContentID { chromeState.updateHeaderHeight(height) }
            }
            .onPreferenceChange(ProfileTabBarHeightKey.self) { height in
                chromeState.updateTabBarHeight(height, for: id.tab)
            }
            .environment(\.moroPlaybackScope, isActive ? playbackScope : inactivePlayback)
            .opacity(isActive ? 1 : 0)
            .accessibilityHidden(!isActive)
            .allowsHitTesting(isActive)
        }
    }

    private var sceneCanvasColor: Color {
        (sceneDescriptor?.canvas ?? .hero).backgroundColor(in: theme)
    }

    private var currentAccountSyncKey: String {
        guard let current = appState.currentAccount else { return "none" }
        let fieldsDigest = current.fields.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
        return [
            current.id,
            current.displayName,
            String(current.emojis.hashValue),
            current.note,
            current.avatar,
            current.avatarStatic,
            current.header,
            current.headerStatic,
            fieldsDigest,
            String(describing: current.showMedia),
            String(describing: current.showMediaReplies),
            String(describing: current.showFeatured),
            String(describing: current.credentialHideCollections),
        ].joined(separator: "|")
    }

    private func syncCurrentUserProfileFromAppState() {
        guard let current = appState.currentAccount else { return }
        let profileAccountID = viewModel.account?.id ?? account?.id ?? accountID
        guard current.id == profileAccountID else { return }

        viewModel.account = current
        cacheManager.accountCache.set(current)
    }

    private func refreshProfileData() async {
        _ = await refreshProfileDataReportingResult()
    }

    private func refreshProfileDataReportingResult() async -> Bool {
        let succeeded = await viewModel.refresh()
        syncAppStateFromCurrentProfileIfNeeded()
        return succeeded
    }

    private func updateScrollState(_ scrolled: CGFloat) {
        let didArm = chromeState.updateScroll(
            scrolled,
            pullRefreshThreshold: pullRefreshVisualThreshold
        )
        if didArm {
            MoroRefreshFeedback.armed(.light)
        }
    }

    private func startPullRefreshIfNeeded() {
        guard chromeState.beginRefreshIfArmed() else { return }
        MoroRefreshFeedback.armed()
        runRefresh()
    }

    /// Shared by pull and tab re-tap: same result feedback as Home, then the spinner stays
    /// up for at least `refreshFeedbackMinimumDuration` so a fast answer doesn't flicker.
    private func runRefresh() {
        Task { @MainActor in
            let started = Date()
            let succeeded = await refreshProfileDataReportingResult()
            MoroRefreshFeedback.deliver(succeeded ? .succeeded : .failed)
            if succeeded {
                autoRefresh.recordSuccess()
            } else {
                autoRefresh.recordFailure(automatic: false)
            }

            let remaining = refreshFeedbackMinimumDuration - Date().timeIntervalSince(started)
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }

            chromeState.finishRefresh()
        }
    }

    /// Automatic and silent: no spinner, no haptics, and only at the top, so the posts
    /// being read never move.
    private func refreshIfStale() {
        guard chromeState.scrollOffset <= 1, !chromeState.isRefreshing,
            autoRefresh.shouldRefresh(isOffline: NetworkMonitor.shared.isOffline)
        else { return }
        Task { @MainActor in
            if await refreshProfileDataReportingResult() {
                autoRefresh.recordSuccess()
            } else {
                autoRefresh.recordFailure(automatic: true)
            }
        }
    }

    private func syncAppStateFromCurrentProfileIfNeeded() {
        guard let refreshed = viewModel.account else { return }
        guard refreshed.id == appState.currentAccount?.id else { return }

        appState.currentAccount = refreshed
        cacheManager.accountCache.set(refreshed)
    }

    @ViewBuilder
    private var profileNavigationAction: some View {
        if isCurrentUser {
            ProfileMoreButton(
                account: viewModel.account ?? account,
                relationship: nil,
                iconColor: navigationForeground,
                onShare: shareUser,
                onSettings: showsProfileSettingsButton ? presentSettings : nil,
                onCopyLink: copyUserLink,
                onOpenInBrowser: openUserInBrowser
            )
        } else if !isCurrentUser {
            profileMoreButton
        }
    }

    // MARK: - Profile Tabs

    private func resolvedTopSafeInset(_ geometryTopSafeInset: CGFloat) -> CGFloat {
        max(geometryTopSafeInset, Self.activeKeyWindow?.safeAreaInsets.top ?? 0)
    }

    /// Where the solid bar background, its hairline and the pinned tabs end: the native bar's
    /// measured bottom. Safe area + bar height is only the first-layout fallback; on Dynamic
    /// Island iPhones the bar starts above the safe-area top, so that sum left a strip below
    /// the real bar (about 6 pt on iPhone 16 Pro).
    private func navigationChromeHeight(topSafeInset: CGFloat) -> CGFloat {
        navigationBarBottom ?? (topSafeInset + navigationBarHeight)
    }

    private var profileChromeHairlineColor: Color {
        if colorScheme == .dark {
            return Color.white.opacity(colorSchemeContrast == .increased ? 0.24 : 0.12)
        }
        return Color.black.opacity(colorSchemeContrast == .increased ? 0.22 : 0.09)
    }

    private var profileChromeEdgeShadowColor: Color {
        Color.black.opacity(colorScheme == .dark ? 0.24 : 0.055)
    }

    private var resolvedProfileAccount: Account? {
        viewModel.account ?? account
    }

    @ViewBuilder
    private var collapsedNavigationTitleView: some View {
        if let resolvedProfileAccount {
            AccountDisplayNameView(
                account: resolvedProfileAccount,
                typography: .subtitle,
                textColor: theme.colors.textPrimary,
                lineLimit: 1,
                fitsInlineWidth: true,
                truncationMode: .tail,
                minimumScaleFactor: 0.9,
                allowsTightening: true
            )
        } else {
            Text(MoroL10n.Profile.navTitle)
                .font(.system(.headline, weight: .semibold))
                .foregroundStyle(theme.colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.9)
                .allowsTightening(true)
        }
    }

    @ViewBuilder
    private func profileNavigationChromeBackground(
        topChromeHeight: CGFloat,
        progress: CGFloat,
        showsBottomDivider: Bool
    ) -> some View {
        VStack(spacing: 0) {
            theme.colors.surfaceBase
                .frame(height: topChromeHeight)
                .overlay(alignment: .bottom) {
                    // The collapsed name goes in the band (the system title is left empty).
                    if navigationBarIsVertical {
                        collapsedNavigationTitleView
                            .padding(.horizontal, theme.spacing.contentHorizontalInset)
                            .frame(height: navigationBarHeight)
                            .opacity(navChromeVisible ? 1 : 0)
                            .animation(.easeOut(duration: 0.15), value: navChromeVisible)
                    }
                }

            if showsBottomDivider {
                Rectangle()
                    .fill(profileChromeHairlineColor)
                    .frame(height: 0.5)
            }
        }
        .frame(maxWidth: .infinity)
        .opacity(progress)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static var activeKeyWindow: UIWindow? {
        UIApplication.shared.moroActiveKeyWindow
    }

    @ViewBuilder
    private func profilePullRefreshIndicator(topChromeHeight: CGFloat) -> some View {
        let progress = chromeState.pullProgress(threshold: pullRefreshVisualThreshold)
        let indicatorTop = max(
            0,
            topChromeHeight - navigationBarHeight
                + (navigationBarHeight - pullRefreshIndicatorSize) / 2
        )

        if chromeState.pullDistance > 6 || chromeState.isRefreshing {
            MoroPetalSpinner(
                progress: chromeState.isRefreshing ? 1 : progress,
                isAnimating: chromeState.isRefreshing,
                style: .profile,
                tint: .fading(.white)
            )
                .frame(width: pullRefreshIndicatorSize, height: pullRefreshIndicatorSize)
                .background(.black.opacity(0.12), in: Circle())
                .padding(.top, indicatorTop)
                .opacity(chromeState.isRefreshing ? 1 : max(0.35, progress))
                .transition(.opacity)
                .accessibilityLabel(MoroL10n.Timeline.refreshing)
                .animation(.easeOut(duration: 0.16), value: chromeState.isRefreshing)
        }
    }

    @ViewBuilder
    private func naturalTabBarSection(
        isHidden: Bool, tab: ProfileViewModel.Tab
    ) -> some View {
        if isHidden {
            tabBarSection(
                hidesAccessibility: true, tab: tab
            )
            .hidden()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else {
            tabBarSection(
                hidesAccessibility: false
            )
        }
    }

    @ViewBuilder
    private func tabBarSection(
        hidesAccessibility: Bool, tab: ProfileViewModel.Tab? = nil,
        placement: ProfileTabPlacement = .natural
    ) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                tabBar(hidesAccessibility: hidesAccessibility, tab: tab ?? viewModel.selectedTab)
                if viewModel.showsFeaturedTags && (tab ?? viewModel.selectedTab) == .posts {
                    ProfileFeaturedTagBar(tags: viewModel.featuredTags, selection: viewModel.selectedFeaturedTag) { tag in
                        Task { await viewModel.selectFeaturedTag(tag) }
                    }
                    .accessibilityHidden(hidesAccessibility)
                }
            }
            .moroReadableColumn()

            Rectangle()
                .fill(profileChromeHairlineColor)
                .frame(height: 0.5)
        }
        .frame(maxWidth: .infinity)
        .background(theme.colors.surfaceBase)
        .overlay(alignment: .top) {
            if placement == .bottomDocked {
                Rectangle()
                    .fill(profileChromeHairlineColor)
                    .frame(height: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if placement == .bottomDocked {
                LinearGradient(
                    colors: [.clear, profileChromeEdgeShadowColor],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 6)
                .offset(y: -6)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if placement == .topPinned {
                LinearGradient(
                    colors: [profileChromeEdgeShadowColor, .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 6)
                .offset(y: 6)
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var profileMoreButton: some View {
        ProfileMoreButton(
            account: viewModel.account ?? account,
            relationship: viewModel.relationship,
            iconColor: navigationForeground,
            onShare: shareUser,
            onCopyLink: copyUserLink,
            onOpenInBrowser: openUserInBrowser,
            onAddToList: addCurrentProfileToList,
            onEditNote: editCurrentProfileNote,
            onMute: requestMuteToggle,
            onBlock: requestBlockToggle,
            onReport: reportCurrentProfile
        )
    }

    private func editCurrentProfileNote() {
        guard let targetAccount = viewModel.account ?? account else { return }
        actionPresentation.noteAccount = targetAccount
    }

    private func addCurrentProfileToList() {
        guard viewModel.relationship?.following == true else {
            AppFeedbackCenter.shared.showInfo(MoroL10n.AddToList.followRequired)
            return
        }
        guard let targetAccount = viewModel.account ?? account else { return }
        actionPresentation.addToListAccount = targetAccount
    }

    private func requestMuteToggle() {
        if viewModel.relationship?.muting == true {
            Task { await viewModel.unmute() }
        } else if let targetAccount = viewModel.account ?? account {
            actionPresentation.muteAccountTarget = targetAccount
        } else {
            toggleMute()
        }
    }

    private func requestBlockToggle() {
        let isBlocking = viewModel.relationship?.blocking != true
        if AppSettings.shared.askBeforeBlockingAUser && isBlocking {
            actionPresentation.pendingAction = toggleBlock
            actionPresentation.showBlockConfirmation = true
        } else {
            toggleBlock()
        }
    }

    private func reportCurrentProfile() {
        guard let targetAccount = viewModel.account ?? account else { return }
        guard targetAccount.id != appState.currentAccount?.id else { return }
        actionPresentation.reportAccount = targetAccount
    }

    private func shareUser() {
        guard let url = profileURL else { return }

        let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)

        // Present from the top of the window the person is using: the first connected
        // scene may be another Moro window on iPhone Duo, and the root controller may
        // already be presenting a sheet.
        UIApplication.shared.moroTopViewController()?.present(activityVC, animated: true)
    }

    private func copyUserLink() {
        guard let url = profileURL else { return }
        UIPasteboard.general.url = url
        AppFeedbackCenter.shared.showSuccess(MoroL10n.Profile.linkCopied)
    }

    private func openUserInBrowser() {
        guard let url = profileURL else { return }
        UIApplication.shared.open(url)
    }

    private var profileURL: URL? {
        guard let account = viewModel.account ?? account else { return nil }

        if let urlString = account.url, let url = URL(string: urlString) {
            return url
        }

        let domain = account.acct.split(separator: "@").last.map(String.init) ?? ""
        guard !domain.isEmpty else { return nil }
        return URL(string: "https://\(domain)/@\(account.username)")
    }

    // MARK: - Profile Header

    @ViewBuilder
    private func profileHeaderRow(topSafeInset: CGFloat, profileEmoji: ProfileAccountEmoji) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(height: profileBannerBaseHeight + topSafeInset)

            if let acc = viewModel.account ?? account {
                VStack(alignment: .leading, spacing: 0) {
                    avatarAndActionsRow

                    profileContent

                    statsSection(account: acc)
                }
                .moroReadableColumn()
                .background(theme.colors.surfaceBase)

                VStack(alignment: .leading, spacing: 0) {
                    let resolved = profileEmoji.applying(to: acc)
                    profileBioSection(account: resolved)
                    profileInfoSection(account: resolved)
                    profilePersonalNoteSection
                }
                .moroReadableColumn()
                .background(theme.colors.surfaceBase)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    avatarAndActionsRow
                    profileContent
                }
                .moroReadableColumn()
                .background(theme.colors.surfaceBase)
            }
        }
    }

    // MARK: - Profile Header Background

    private let profileBannerBaseHeight: CGFloat = 180

    @ViewBuilder
    private func profileHeaderBackground(
        topSafeInset: CGFloat,
        scrollOffset: CGFloat,
        pullDistance: CGFloat
    ) -> some View {
        let acc = viewModel.account ?? account
        let totalHeight = profileBannerBaseHeight + topSafeInset
        let visibleHeight = totalHeight + pullDistance

        ZStack(alignment: .bottom) {
            if let headerURL = acc?.profileHeaderURL {
                ProfileMediaImage(
                    url: headerURL,
                    staticURL: acc?.headerURL,
                    thumbnailPixelSize: MoroNetworkImage.thumbnailPixelSize,
                    isVisible: profileChromeProgress < 1 && avatarPreview == nil
                )
                    .frame(maxWidth: .infinity)
                    .frame(height: visibleHeight + 2)
                    .clipped()
            } else if let acc {
                // No cover: the avatar blurred into a wash, or the account's own tone.
                ProfileGeneratedHeader(avatarURL: acc.profileAvatarURL, seed: acc.placeholderSeed)
                    .frame(maxWidth: .infinity)
                    .frame(height: visibleHeight + 2)
                    .clipped()
            } else {
                // Account still loading: stay neutral rather than flash a guessed tone.
                theme.colors.surfaceSubtle
            }

            LinearGradient(
                colors: [
                    .clear,
                    theme.colors.surfaceBase.opacity(0.6),
                    theme.colors.surfaceBase,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 56)
        }
        .frame(height: visibleHeight)
        .frame(maxWidth: .infinity)
        // No bottom rule: the gradient alone fades the banner into the page.
        .offset(y: -max(scrollOffset, 0))
        .overlay(alignment: .top) {
            LinearGradient(
                colors: [.black.opacity(0.28), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: navigationChromeHeight(topSafeInset: topSafeInset) + 18)
            .allowsHitTesting(false)
        }
        .clipped()
        .accessibilityIdentifier("profile.header")
    }

    // MARK: - Avatar & Actions Row (overlaps banner bottom)

    @ViewBuilder
    private var avatarAndActionsRow: some View {
        let acc = viewModel.account ?? account
        let avatarSize: CGFloat = 76

        let avatar = profileAvatar(account: acc, size: avatarSize)
            .overlay(
                Circle()
                    .stroke(theme.colors.surfaceBase, lineWidth: 3)
            )
            .shadow(color: .black.opacity(0.14), radius: 5, x: 0, y: 2)

        // Keep the avatar on the banner edge if the full set of controls needs its own row.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: theme.spacing.m) {
                avatar
                Spacer(minLength: 0)
                profileActions.fixedSize()
            }
            VStack(alignment: .leading, spacing: theme.spacing.s) {
                avatar
                profileActions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
        .padding(.top, -(avatarSize / 2))  // Overlap banner by half avatar
        .padding(.bottom, theme.spacing.xs)
    }

    @ViewBuilder
    private func profileAvatar(account: Account?, size: CGFloat) -> some View {
        if let account, let url = account.profileAvatarURL {
            Button {
                avatarPreview = Status.Attachment(
                    id: "profile-avatar-\(account.id)", type: "image", url: url,
                    previewURL: account.avatarURL
                )
            } label: {
                ZStack {
                    theme.colors.primary50
                    ProfileMediaImage(
                        url: url,
                        staticURL: account.avatarURL,
                        thumbnailPixelSize: size * displayScale,
                        isVisible: isAvatarVisible && avatarPreview == nil,
                        maximumAnimatedBufferSize: 2 * 1024 * 1024
                    )
                }
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().stroke(theme.colors.primary300, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(MoroL10n.EditProfile.mediaAvatar)
            .accessibilityHint(MoroL10n.ImagePreview.zoomAction)
            .accessibilityIdentifier("profile.avatar")
            .onScrollVisibilityChange(threshold: 0.1) { isAvatarVisible = $0 }
        } else {
            MoroAvatar(
                initials: account?.displayNameInitials ?? "?",
                seed: account?.placeholderSeed,
                size: size
            )
        }
    }

    // MARK: - Profile Identity

    @ViewBuilder
    private var profileContent: some View {
        let acc = viewModel.account ?? account

        VStack(alignment: .leading, spacing: reading.detailSectionSpacing) {
            // Display Name
            if let acc {
                AccountDisplayNameView(
                    account: acc,
                    typography: .title,
                    textColor: theme.colors.textPrimary,
                    lineLimit: 2,
                    truncationMode: .tail,
                    allowsTightening: true,
                    fontOverride: Font(reading.profileTitleUIFont),
                    uiFontOverride: reading.profileTitleUIFont
                )
                .accessibilityIdentifier("profile.displayName")
            }

            if let acc {
                profileHandleRow(account: acc)
            }
        }
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
        .padding(.top, theme.spacing.xs)
    }

    @ViewBuilder
    private func profileHandleRow(account: Account) -> some View {
        HStack(spacing: theme.spacing.s) {
            Text("\u{200E}@\(account.acct.isEmpty ? account.username : account.acct)")
                .font(reading.detailHandleFont)
                .foregroundStyle(theme.colors.textSecondary)
                .moroIdentityHandleLine()
                .layoutPriority(1)

            if account.bot {
                Text(MoroL10n.Profile.badgeBot)
                    .moroScaledFont(size: 11, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)
                    .textCase(.uppercase)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(theme.colors.surfaceSubtle)
                    )
                    .overlay {
                        Capsule()
                            .stroke(theme.colors.textTertiary.opacity(0.35), lineWidth: 0.75)
                    }
                    .fixedSize(horizontal: true, vertical: false)
            }

            if account.locked {
                Image(systemName: "lock.fill")
                    .moroScaledFont(size: 11, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)
                    .accessibilityLabel(MoroL10n.Profile.badgeProtected)
                    .fixedSize()
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Action Buttons

    @ViewBuilder
    private var profileActions: some View {
        if isCurrentUser { editProfileButton } else { actionButtons }
    }

    private var editProfileButton: some View {
        Button {
            router.navigate(to: .editProfile)
        } label: {
            Text(MoroL10n.Profile.editProfileButton)
                .font(Font(reading.profileActionUIFont))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(theme.colors.textPrimary)
                .padding(.horizontal, 20)
                .padding(.vertical, theme.spacing.xs)
                .frame(minHeight: 36)
                .moroRelationshipControlSurface(.secondary, theme: theme)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(MoroCapsulePressStyle())
        // Wait for the profile to load so the editor never opens on empty data.
        .disabled(viewModel.account == nil)
        .accessibilityIdentifier("profile.editButton")
    }

    private var actionButtons: some View {
        HStack(spacing: theme.spacing.s) {
            FollowButton(
                relationship: viewModel.relationship,
                isResolved: viewModel.isRelationshipResolved,
                isLoading: viewModel.isUpdatingRelationship,
                isInteractionDisabled: viewModel.isUpdatingNotification || viewModel.isUpdatingReblogs,
                onFollow: toggleFollow,
                onUnfollow: requestUnfollow,
                onCancelRequest: toggleFollow,
                onUnblock: toggleBlock
            )

            // Notification & boost visibility toggles (only show if following)
            if viewModel.relationship?.following == true {
                NotificationToggleButton(
                    isNotifying: viewModel.relationship?.notifying == true,
                    isLoading: viewModel.isUpdatingNotification,
                    isInteractionDisabled: viewModel.isUpdatingRelationship || viewModel.isUpdatingReblogs,
                    onToggle: toggleNotification
                )

                ReblogToggleButton(
                    isShowingReblogs: viewModel.relationship?.showingReblogs ?? true,
                    isLoading: viewModel.isUpdatingReblogs,
                    isInteractionDisabled: viewModel.isUpdatingRelationship || viewModel.isUpdatingNotification,
                    onToggle: toggleReblogs
                )
            }
        }
    }

    private func requestUnfollow() {
        if AppSettings.shared.askBeforeUnfollowingAUser {
            actionPresentation.pendingAction = toggleFollow
            actionPresentation.showUnfollowConfirmation = true
        } else {
            toggleFollow()
        }
    }

    private func toggleFollow() {
        Task { await viewModel.toggleFollow() }
    }

    private func toggleMute() {
        Task { await viewModel.toggleMute() }
    }

    private func toggleBlock() {
        Task { await viewModel.toggleBlock() }
    }

    private func toggleNotification() {
        Task { await viewModel.toggleNotification() }
    }

    private func toggleReblogs() {
        Task {
            if let showingReblogs = await viewModel.toggleReblogs() {
                AppFeedbackCenter.shared.showInfo(
                    showingReblogs
                        ? MoroL10n.Profile.reblogToggleShownToast
                        : MoroL10n.Profile.reblogToggleHiddenToast,
                    autoDismissAfter: 2.6
                )
            } else if viewModel.relationship?.following == true {
                AppFeedbackCenter.shared.showError(MoroL10n.Profile.reblogToggleFailedToast)
            }
        }
    }

    // MARK: - Stats Section

    @ViewBuilder
    private func statsSection(account: Account) -> some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: theme.spacing.l) {
                    profileStats(account: account)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: theme.spacing.xs) {
                profileStats(account: account)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
        .padding(.top, theme.spacing.xs)
        .padding(.bottom, 0)
    }

    @ViewBuilder
    private func profileStats(account: Account) -> some View {
        profileStatItem(
            value: formatCount(account.statusesCount),
            label: MoroL10n.Profile.statPosts
        )
        profileStatButton(
            account: account,
            kind: .following,
            count: account.followingCount,
            label: MoroL10n.Profile.statFollowing
        )
        profileStatButton(
            account: account,
            kind: .followers,
            count: account.followersCount,
            label: MoroL10n.Profile.statFollowers
        )
    }

    private func profileStatButton(
        account: Account,
        kind: ProfileConnectionKind,
        count: Int,
        label: String
    ) -> some View {
        let collectionsAreHidden = account.hideCollections == true && !isCurrentUser
        let value = formatCount(count)

        return Button {
            if collectionsAreHidden {
                AppFeedbackCenter.shared.showInfo(MoroL10n.Profile.collectionsHiddenMessage)
            } else {
                router.navigate(to: .profileConnections(accountID: account.id, kind: kind, totalCount: count))
            }
        } label: {
            profileStatItem(
                value: value,
                label: label,
                showsPrivacyIndicator: collectionsAreHidden
            )
        }
        .buttonStyle(ProfileStatButtonStyle())
        .contentShape(Rectangle())
        .accessibilityLabel(Text(verbatim: "\(value) \(label)"))
        .accessibilityValue(
            collectionsAreHidden ? MoroL10n.Profile.collectionsHiddenAccessibilityValue : ""
        )
        .accessibilityIdentifier("profile.stat.\(kind.rawValue)")
    }

    @ViewBuilder
    private func profileStatItem(
        value: String,
        label: String,
        showsPrivacyIndicator: Bool = false
    ) -> some View {
        HStack(spacing: 4) {
            Text(value)
                .font(Font(reading.sectionTabUIFont))
                .fontWeight(.bold)
                .foregroundStyle(theme.colors.textPrimary)
            Text(label)
                .font(Font(reading.sectionTabUIFont))
                .foregroundStyle(theme.colors.textSecondary)
            if showsPrivacyIndicator {
                Image(systemName: "eye.slash")
                    .moroScaledFont(size: 11, weight: .medium)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(theme.colors.textTertiary)
                    .accessibilityHidden(true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func formatCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        }
        return "\(count)"
    }

    // MARK: - Profile Details

    @ViewBuilder
    private func profileBioSection(account: Account) -> some View {
        if !account.note.isEmpty {
            RichTextContentView(
                elements: account.noteContentElements,
                emojiSize: reading.profileBodyUIFont.pointSize + 1,
                isSelectable: true,
                fontOverride: Font(reading.profileBodyUIFont),
                uiFontOverride: reading.profileBodyUIFont,
                textColorOverride: theme.colors.textPrimary,
                linkColorOverride: theme.colors.contentLink,
                underlinesLinks: true,
                lineSpacing: theme.postLineSpacing(base: 2, font: reading.profileBodyUIFont),
                paragraphSpacing: theme.postLineSpacing(base: 6, font: reading.profileBodyUIFont)
            )
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            .accessibilityIdentifier("profile.bio")
            .padding(.horizontal, theme.spacing.contentHorizontalInset)
            .padding(.top, theme.spacing.xs)
            .padding(.bottom, account.fields.isEmpty ? theme.spacing.s : 0)
        }
    }

    @ViewBuilder
    private func profileInfoSection(account: Account) -> some View {
        let hasFields = !account.fields.isEmpty

        if hasFields {
            VStack(spacing: 0) {
                ForEach(Array(account.fields.enumerated()), id: \.element.id) {
                    index,
                    field in
                    profileFieldRow(field: field, account: account)

                    if index < account.fields.count - 1 {
                        Rectangle()
                            .fill(theme.colors.borderSubtle)
                            .frame(height: 0.5)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, theme.spacing.contentHorizontalInset)
            .padding(.top, theme.spacing.s)
            .padding(.bottom, theme.spacing.xs)
        }
    }

    @ViewBuilder
    private var profilePersonalNoteSection: some View {
        if !isCurrentUser,
           let rawNote = viewModel.relationship?.note?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawNote.isEmpty
        {
            let resolvedAccount = viewModel.account ?? account
            let hasContentAbove = resolvedAccount.map { !$0.note.isEmpty || !$0.fields.isEmpty } ?? false

            VStack(alignment: .leading, spacing: 0) {
                if hasContentAbove {
                    Rectangle()
                        .fill(theme.colors.borderSubtle)
                        .frame(height: 0.5)
                }

                Button(action: editCurrentProfileNote) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(MoroL10n.AccountNote.badgeTitle)
                                .font(Font(reading.metadataMediumUIFont))
                                .foregroundStyle(theme.colors.textSecondary)
                            Spacer(minLength: 0)
                            Image(systemName: "pencil")
                                .font(Font(reading.metadataMediumUIFont))
                                .foregroundStyle(theme.colors.textTertiary)
                                .accessibilityHidden(true)
                        }

                        Text(rawNote)
                            .font(Font(reading.profileBodyUIFont))
                            .foregroundStyle(theme.colors.textPrimary)
                            .lineSpacing(theme.postLineSpacing(base: 2, font: reading.profileBodyUIFont))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("profile.personalNote")
            }
            .padding(.horizontal, theme.spacing.contentHorizontalInset)
            .padding(.top, hasContentAbove ? 0 : theme.spacing.xs)
            .padding(.bottom, theme.spacing.xs)
        }
    }

    @ViewBuilder
    private func profileFieldRow(field: AccountField, account: Account) -> some View {
        let emojis = account.contentEmojis
        let nameElements = field.nameContentElements(
            emojis: emojis,
            contentBaseURL: account.contentBaseURL
        )
        let valueElements = field.valueContentElements(
            emojis: emojis,
            contentBaseURL: account.contentBaseURL
        )

        // Vertical layout keeps the name above the value.
        // The value spans the full row width to wrap into, so a long URL can never
        // push the row past the screen edge and eat the horizontal margin — which a
        // side-by-side [fixed-name | value] layout does (the value's min width =
        // the unbreakable URL width, overflowing the row).
        VStack(alignment: .leading, spacing: 3) {
            RichTextContentView(
                elements: nameElements,
                emojiSize: reading.metadataMediumUIFont.pointSize + 1,
                isSelectable: false,
                fontOverride: reading.metadataMediumFont,
                uiFontOverride: reading.metadataMediumUIFont,
                textColorOverride: theme.colors.textSecondary,
                linkColorOverride: theme.colors.contentLink,
                lineSpacing: 2,
                lineLimit: 1,
                truncationMode: .tail
            )
            .accessibilityLabel(
                field.isVerified
                    ? "\(nameElements.plainTextValue), \(MoroL10n.Profile.verifiedField)"
                    : nameElements.plainTextValue
            )

            if !valueElements.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: theme.spacing.xs) {
                    RichTextContentView(
                        elements: valueElements,
                        emojiSize: reading.profileBodyUIFont.pointSize + 1,
                        isSelectable: true,
                        fontOverride: Font(reading.profileBodyUIFont),
                        uiFontOverride: reading.profileBodyUIFont,
                        textColorOverride: theme.colors.textPrimary,
                        linkColorOverride: theme.colors.contentLink,
                        underlinesLinks: false,
                        lineSpacing: theme.postLineSpacing(base: 3, font: reading.profileBodyUIFont),
                        trailingSystemImage: field.isVerified ? "checkmark.seal.fill" : nil,
                        trailingSystemImageColor: theme.colors.success,
                        trailingSystemImageSize: max(11, reading.metadataUIFont.pointSize - 1)
                    )
                    .multilineTextAlignment(.leading)

                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, theme.spacing.s)
    }

    // MARK: - Tab Bar

    @ViewBuilder
    private func tabBar(
        hidesAccessibility: Bool, tab: ProfileViewModel.Tab
    ) -> some View {
        MoroSectionTabBar(
            tabs: viewModel.availableTabs,
            selection: tab,
            usesReadingSize: true,
            compactTopSpacing: true,
            title: { $0.localizedTitle },
            accessibilityIdentifier: { "profile.tab.\($0.rawValue.lowercased())" },
            onSelect: selectProfileTab
        )
        .accessibilityHidden(hidesAccessibility)
    }

    private func selectProfileTab(_ tab: ProfileViewModel.Tab) {
        guard tab != viewModel.selectedTab else { return }
        viewModel.selectTab(tab)
    }

    // MARK: - Helpers

    private func postActions(for status: Status) -> PostActions {
        handlers.buildPostActions(
            for: status,
            onPollVote: { pollID, choices in
                await viewModel.votePoll(pollID: pollID, choices: choices)
            }
        )
    }

    private func performDelete(_ status: Status, redraft: Bool) {
        handlers.performDelete(status, redraft: redraft)
    }

    // MARK: - Interaction Handlers

    // MARK: - Post Interaction Handlers

    private var handlers: PostInteractionHandlers {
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

#Preview {
    let sampleAccount = Account(
        id: "1",
        username: "moro",
        acct: "moro@mastodon.social",
        displayName: "Moro User",
        note: "Building a friendly Mastodon client for iOS 🦣",
        avatar: "",
        avatarStatic: "",
        header: "",
        headerStatic: "",
        followersCount: 1234,
        followingCount: 567,
        statusesCount: 890,
        createdAt: Date().addingTimeInterval(-86400 * 365),
        locked: false,
        bot: false,
        fields: [
            AccountField(
                name: "Website", value: "<a href=\"https://getmoro.app\">getmoro.app</a>",
                verifiedAt: Date()),
            AccountField(
                name: "GitHub", value: "<a href=\"https://github.com/moro\">github.com/moro</a>"),
            AccountField(name: "Location", value: "San Francisco, CA"),
        ]
    )

    let state = AppState()
    state.currentAccount = sampleAccount

    return ProfileView(
        account: sampleAccount,
        onLogout: {},
        apiClient: MastodonClient(authInterceptor: AuthInterceptor(tokenProvider: state))
    )
        .environmentObject(state)
        .moroTheme(MoroTheme())
}
