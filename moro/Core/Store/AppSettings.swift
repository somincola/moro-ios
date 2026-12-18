//
//  AppSettings.swift
//  moro
//
//  Centralized app settings management using UserDefaults.
//

import Combine
import Foundation
import MoroLocalization
import SwiftUI
import WidgetKit

/// Centralized app settings manager
@MainActor
final class AppSettings: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    static let shared = AppSettings()

    private let userDefaults: UserDefaults

    // MARK: - Keys

    private enum Keys {
        // Appearance
        static let appearance = "appearance"
        // Preserve the existing preference when promoting link colors to theme colors.
        static let themeColor = "contentLinkColor"
        static let customThemeColor = "customThemeColor"
        static let postFontSize = "postFontSize"
        static let appIcon = "appIcon"
        static let tabIconTheme = "tabIconTheme"
        static let navigationStyle = "navigationStyle"

        // Ask Before
        static let askBeforePostingWithoutAltText = "askBeforePostingWithoutAltText"
        static let askBeforeUnfollowingSomeone = "askBeforeUnfollowingSomeone"
        static let askBeforeMutingAUser = "askBeforeMutingAUser"
        static let askBeforeBlockingAUser = "askBeforeBlockingAUser"
        static let askBeforeBoostingAPost = "askBeforeBoostingAPost"
        static let askBeforeDeletingAPost = "askBeforeDeletingAPost"

        // Design
        static let playAnimations = "playAnimations"
        static let autoplayGIFs = "autoplayGIFs"
        static let sensitiveMediaDisplay = "sensitiveMediaDisplay"
        static let expandContentWarnings = "expandContentWarnings"

        // Language
        static let defaultPostLanguage = "defaultPostLanguage"
        static let recentPostLanguages = "recentPostLanguages"
        static let contentTranslationMode = "contentTranslationMode"

        // Links
        static let openLinksIn = "openLinksIn"

        // Media
        static let autoplayVideoMode = "autoplayVideoMode"

        // Notification Settings
        static let receiveMentionsAndReplies = "receiveMentionsAndReplies"
        static let receiveBoosts = "receiveBoosts"
        static let receiveFavourites = "receiveFavourites"
        static let receiveNewFollowers = "receiveNewFollowers"
        static let notificationPolicy = "notificationPolicy"

        // Privacy & Safety Settings
        static let manuallyApproveFollowRequests = "manuallyApproveFollowRequests"
        static let showFollowersAndFollowing = "showFollowersAndFollowing"
        static let suggestMyAccountToOthers = "suggestMyAccountToOthers"
        static let appearInSearchEngines = "appearInSearchEngines"
        static let defaultPostVisibility = "defaultPostVisibility"

        // Timeline Detection & Reading Position Settings
        static let timelineInAppNewPostBannerEnabled = "timelineInAppNewPostBannerEnabled"
        static let timelineOpenBehavior = "timelineOpenBehavior"
        static let timelineSmartRefreshMinutes = "timelineSmartRefreshMinutes"
        static let timelineSyncReadingPositionWithServer = "timelineSyncReadingPositionWithServer"
        static let notificationSwipes = "notificationSwipes"
        static let postSwipeLeftAction = "postSwipeLeftAction"
        static let postSwipeRightAction = "postSwipeRightAction"
        static let postToolbarLongPressEnabled = "postToolbarLongPressEnabled"

        // Emoji Management
        static let customEmojiGroupOrderByDomain = "customEmojiGroupOrderByDomain"

        // Pinned Timelines
        static let pinnedTimelineListsByAccount = "pinnedTimelineListsByAccount"

        // Remote Instances
        static let savedRemoteInstances = "savedRemoteInstances"

        // iCloud Sync
        static let iCloudSyncEnabled = "iCloudSyncEnabled"

        // Density
        static let timelineDensity = "timelineDensity"
    }

    // MARK: - Appearance

    enum Appearance: Int, CaseIterable {
        case system = 0
        case light = 1
        case dark = 2

        var title: String {
            switch self {
            case .system: return MoroL10n.AppSettings.appearanceSystem
            case .light: return MoroL10n.AppSettings.appearanceLight
            case .dark: return MoroL10n.AppSettings.appearanceDark
            }
        }
    }

    @Published var appearance: Appearance {
        didSet {
            userDefaults.set(appearance.rawValue, forKey: Keys.appearance)
        }
    }

    @Published var themeColor: MoroThemeColor {
        didSet {
            userDefaults.set(themeColor.rawValue, forKey: Keys.themeColor)
            syncWidgetAccent(reloadWidgets: true)
        }
    }

    @Published var customThemeColor: UInt32 {
        didSet {
            userDefaults.set(Int(customThemeColor), forKey: Keys.customThemeColor)
            syncWidgetAccent(reloadWidgets: true)
        }
    }

    @Published var postFontSize: MoroPostFontSize {
        didSet {
            userDefaults.set(postFontSize.rawValue, forKey: Keys.postFontSize)
        }
    }

    enum AppIconChoice: String, CaseIterable {
        case `default`            // geometric elephant head — the default + App Store icon
        case rainbow
        case liquidGlass
        case paintChaos
        case risoGlitch
        case tornCollage
        case appleGummy
        case zebraPrint
        case notAwake
        case forestCalf

        var title: String {
            switch self {
            case .default: return MoroL10n.AppSettings.appIconDefault
            case .rainbow: return MoroL10n.AppSettings.appIconRainbow
            case .liquidGlass: return MoroL10n.AppSettings.appIconLiquidGlass
            case .paintChaos: return MoroL10n.AppSettings.appIconPaintChaos
            case .risoGlitch: return MoroL10n.AppSettings.appIconRisoGlitch
            case .tornCollage: return MoroL10n.AppSettings.appIconTornCollage
            case .appleGummy: return MoroL10n.AppSettings.appIconAppleGummy
            case .zebraPrint: return MoroL10n.AppSettings.appIconZebraPrint
            case .notAwake: return MoroL10n.AppSettings.appIconNotAwake
            case .forestCalf: return MoroL10n.AppSettings.appIconForestCalf
            }
        }

        var alternateIconName: String? {
            switch self {
            case .default: return nil
            case .rainbow: return "AppIconRainbow"
            case .liquidGlass: return "AppIconLiquidGlass"
            case .paintChaos: return "AppIconPaintChaos"
            case .risoGlitch: return "AppIconRisoGlitch"
            case .tornCollage: return "AppIconTornCollage"
            case .appleGummy: return "AppIconAppleGummy"
            case .zebraPrint: return "AppIconZebraPrint"
            case .notAwake: return "AppIconNotAwake"
            case .forestCalf: return "AppIconForestCalf"
            }
        }

        var previewAssetName: String {
            switch self {
            case .default: return "AppIconPreviewDefault"
            case .rainbow: return "AppIconPreviewRainbow"
            case .liquidGlass: return "AppIconPreviewLiquidGlass"
            case .paintChaos: return "AppIconPreviewPaintChaos"
            case .risoGlitch: return "AppIconPreviewRisoGlitch"
            case .tornCollage: return "AppIconPreviewTornCollage"
            case .appleGummy: return "AppIconPreviewAppleGummy"
            case .zebraPrint: return "AppIconPreviewZebraPrint"
            case .notAwake: return "AppIconPreviewNotAwake"
            case .forestCalf: return "AppIconPreviewForestCalf"
            }
        }

        init?(alternateIconName: String?) {
            guard let choice = Self.allCases.first(where: { $0.alternateIconName == alternateIconName }) else {
                return nil
            }
            self = choice
        }
    }

    @Published var appIcon: AppIconChoice {
        didSet {
            userDefaults.set(appIcon.rawValue, forKey: Keys.appIcon)
        }
    }

    // MARK: - Tab Icon Theme

    enum TabIconTheme: String, CaseIterable {
        case modern
        case standard

        var title: String {
            switch self {
            case .standard: return MoroL10n.TabIconTheme.standard
            case .modern: return MoroL10n.TabIconTheme.modern
            }
        }

        var subtitle: String {
            switch self {
            case .standard: return MoroL10n.TabIconTheme.standardSubtitle
            case .modern: return MoroL10n.TabIconTheme.modernSubtitle
            }
        }

        func icon(for tab: MainTab) -> String {
            switch self {
            case .standard:
                return tab.defaultIcon
            case .modern:
                return tab.modernIcon
            }
        }

        func filledIcon(for tab: MainTab) -> String {
            switch self {
            case .standard:
                return tab.defaultFilledIcon
            case .modern:
                return tab.modernFilledIcon
            }
        }
    }

    @Published var tabIconTheme: TabIconTheme {
        didSet {
            userDefaults.set(tabIconTheme.rawValue, forKey: Keys.tabIconTheme)
        }
    }

    // MARK: - Navigation Style

    enum NavigationStyle: String, CaseIterable {
        case current
        case editorial

        var title: String {
            switch self {
            case .current: return MoroL10n.NavigationStyle.current
            case .editorial: return MoroL10n.NavigationStyle.editorial
            }
        }

        var subtitle: String {
            switch self {
            case .current: return MoroL10n.NavigationStyle.currentSubtitle
            case .editorial: return MoroL10n.NavigationStyle.editorialSubtitle
            }
        }

    }

    @Published var navigationStyle: NavigationStyle {
        didSet {
            userDefaults.set(navigationStyle.rawValue, forKey: Keys.navigationStyle)
        }
    }

    enum NavigationAppearance: String, CaseIterable {
        case modern
        case standard
        case typeBar

        var title: String {
            switch self {
            case .modern: return MoroL10n.TabIconTheme.modern
            case .standard: return MoroL10n.TabIconTheme.standard
            case .typeBar: return MoroL10n.NavigationStyle.editorial
            }
        }

        var subtitle: String {
            switch self {
            case .modern: return MoroL10n.TabIconTheme.modernSubtitle
            case .standard: return MoroL10n.TabIconTheme.standardSubtitle
            case .typeBar: return MoroL10n.NavigationStyle.editorialSubtitle
            }
        }

        var tabIconTheme: TabIconTheme {
            switch self {
            case .modern, .typeBar: return .modern
            case .standard: return .standard
            }
        }

        var navigationStyle: NavigationStyle {
            switch self {
            case .modern, .standard: return .current
            case .typeBar: return .editorial
            }
        }
    }

    static let defaultNavigationAppearance: NavigationAppearance = .standard

    var navigationAppearance: NavigationAppearance {
        if navigationStyle == .editorial {
            return .typeBar
        }
        switch tabIconTheme {
        case .standard:
            return .standard
        case .modern:
            return .modern
        }
    }

    func applyNavigationAppearance(_ appearance: NavigationAppearance) {
        tabIconTheme = appearance.tabIconTheme
        navigationStyle = appearance.navigationStyle
    }

    // MARK: - Brand Colour

    /// Moro uses one fixed monochrome product palette. Historical accent
    /// preferences are intentionally ignored after colour switching was retired.
    @Published private(set) var accentStyle: MoroAccentStyle

    // MARK: - Ask Before

    @Published var askBeforePostingWithoutAltText: Bool {
        didSet {
            userDefaults.set(
                askBeforePostingWithoutAltText, forKey: Keys.askBeforePostingWithoutAltText)
        }
    }

    @Published var askBeforeBoostingAPost: Bool {
        didSet {
            userDefaults.set(askBeforeBoostingAPost, forKey: Keys.askBeforeBoostingAPost)
        }
    }

    @Published var askBeforeUnfollowingAUser: Bool {
        didSet {
            userDefaults.set(askBeforeUnfollowingAUser, forKey: Keys.askBeforeUnfollowingSomeone)
        }
    }

    @Published var askBeforeMutingAUser: Bool {
        didSet {
            userDefaults.set(askBeforeMutingAUser, forKey: Keys.askBeforeMutingAUser)
        }
    }

    @Published var askBeforeBlockingAUser: Bool {
        didSet {
            userDefaults.set(askBeforeBlockingAUser, forKey: Keys.askBeforeBlockingAUser)
        }
    }

    @Published var askBeforeDeletingAPost: Bool {
        didSet {
            userDefaults.set(askBeforeDeletingAPost, forKey: Keys.askBeforeDeletingAPost)
        }
    }

    // MARK: - Design

    @Published var playAnimations: Bool {
        didSet {
            userDefaults.set(playAnimations, forKey: Keys.playAnimations)
        }
    }

    @Published var autoplayGIFs: Bool {
        didSet {
            userDefaults.set(autoplayGIFs, forKey: Keys.autoplayGIFs)
        }
    }

    // MARK: - Sensitive Content

    @Published var sensitiveMediaDisplay: SensitiveMediaDisplay {
        didSet { userDefaults.set(sensitiveMediaDisplay.rawValue, forKey: Keys.sensitiveMediaDisplay) }
    }

    @Published var expandContentWarnings: Bool {
        didSet { userDefaults.set(expandContentWarnings, forKey: Keys.expandContentWarnings) }
    }

    // MARK: - Video Autoplay Mode

    enum VideoAutoplayMode: String, CaseIterable {
        case never = "never"
        case wifi = "wifi"
        case always = "always"

        var title: String {
            switch self {
            case .never: return MoroL10n.AppSettings.videoAutoplayNever
            case .wifi: return MoroL10n.AppSettings.videoAutoplayWiFi
            case .always: return MoroL10n.AppSettings.videoAutoplayAlways
            }
        }
    }

    @Published var videoAutoplayMode: VideoAutoplayMode {
        didSet {
            userDefaults.set(videoAutoplayMode.rawValue, forKey: Keys.autoplayVideoMode)
        }
    }

    // MARK: - Language

    @Published var defaultPostLanguage: String {
        didSet {
            userDefaults.set(defaultPostLanguage, forKey: Keys.defaultPostLanguage)
        }
    }

    /// The signed-in account's server-side default posting language
    /// (`source.language` from verify_credentials). Updated when the current
    /// account changes; not persisted, since it belongs to the account and is
    /// re-fetched on launch / account switch.
    @Published var serverDefaultPostLanguage: String = ""

    /// The concrete default posting language for a new post, in priority order:
    /// an explicit in-app override, then the server account default
    /// (`source.language`), then — when the server is set to "Automatic" — the
    /// app UI language, so each localized UI gets a matching default.
    var effectiveDefaultPostLanguageCode: String {
        let explicit = defaultPostLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty { return explicit }
        if !serverDefaultPostLanguage.isEmpty { return serverDefaultPostLanguage }
        return MoroAppLanguage.current
    }

    @Published var recentPostLanguageCodes: [String] {
        didSet {
            userDefaults.set(recentPostLanguageCodes, forKey: Keys.recentPostLanguages)
        }
    }

    enum ContentTranslationMode: String, CaseIterable {
        case disabled = "disabled"
        case remote = "remote"

        var localizedName: String {
            switch self {
            case .disabled:
                return MoroL10n.Translation.modeDisabled
            case .remote:
                return MoroL10n.Translation.modeRemote
            }
        }
    }

    @Published var contentTranslationMode: ContentTranslationMode {
        didSet {
            userDefaults.set(contentTranslationMode.rawValue, forKey: Keys.contentTranslationMode)
        }
    }

    func recordRecentPostLanguage(_ code: String?) {
        guard let code else { return }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let canonical = PostLanguageCatalog.canonicalLanguageCode(for: trimmed)
        guard !canonical.isEmpty else { return }

        var updated = recentPostLanguageCodes.filter {
            $0.caseInsensitiveCompare(canonical) != .orderedSame
        }
        updated.insert(canonical, at: 0)
        recentPostLanguageCodes = Array(updated.prefix(3))
    }

    // MARK: - Links

    enum OpenLinksIn: String, CaseIterable {
        // ponytail: preserve the old raw value so existing preferences keep working.
        case moro = "mastodon"
        case browser = "browser"

        var title: String {
            switch self {
            case .moro: return MoroL10n.AppSettings.openLinksInMoro
            case .browser: return MoroL10n.AppSettings.openLinksInBrowser
            }
        }
    }

    @Published var openLinksIn: OpenLinksIn {
        didSet {
            userDefaults.set(openLinksIn.rawValue, forKey: Keys.openLinksIn)
        }
    }

    // MARK: - Notification Settings

    @Published var receiveMentionsAndReplies: Bool {
        didSet {
            userDefaults.set(receiveMentionsAndReplies, forKey: Keys.receiveMentionsAndReplies)
        }
    }

    @Published var receiveBoosts: Bool {
        didSet {
            userDefaults.set(receiveBoosts, forKey: Keys.receiveBoosts)
        }
    }

    @Published var receiveFavourites: Bool {
        didSet {
            userDefaults.set(receiveFavourites, forKey: Keys.receiveFavourites)
        }
    }

    @Published var receiveNewFollowers: Bool {
        didSet {
            userDefaults.set(receiveNewFollowers, forKey: Keys.receiveNewFollowers)
        }
    }

    enum NotificationPolicy: String, CaseIterable {
        case anyone = "anyone"
        case followers = "followers"
        case followed = "followed"
        case noone = "noone"

        var localizedName: String {
            switch self {
            case .anyone: return MoroL10n.AppSettings.notificationPolicyAnyone
            case .followers: return MoroL10n.AppSettings.notificationPolicyFollowers
            case .followed: return MoroL10n.AppSettings.notificationPolicyFollowed
            case .noone: return MoroL10n.AppSettings.notificationPolicyNoOne
            }
        }
    }

    @Published var notificationPolicy: NotificationPolicy {
        didSet {
            userDefaults.set(notificationPolicy.rawValue, forKey: Keys.notificationPolicy)
        }
    }

    // MARK: - Privacy & Safety Settings

    @Published var manuallyApproveFollowRequests: Bool {
        didSet {
            userDefaults.set(
                manuallyApproveFollowRequests, forKey: Keys.manuallyApproveFollowRequests)
        }
    }

    @Published var showFollowersAndFollowing: Bool {
        didSet {
            userDefaults.set(showFollowersAndFollowing, forKey: Keys.showFollowersAndFollowing)
        }
    }

    @Published var suggestMyAccountToOthers: Bool {
        didSet {
            userDefaults.set(suggestMyAccountToOthers, forKey: Keys.suggestMyAccountToOthers)
        }
    }

    @Published var appearInSearchEngines: Bool {
        didSet {
            userDefaults.set(appearInSearchEngines, forKey: Keys.appearInSearchEngines)
        }
    }

    enum PostVisibility: String, CaseIterable {
        case `public` = "public"
        case unlisted = "unlisted"
        case followersOnly = "followers_only"
        case mentionedOnly = "direct"

        var localizedName: String {
            switch self {
            case .public: return MoroL10n.AppSettings.postVisibilityPublic
            case .unlisted: return MoroL10n.AppSettings.postVisibilityUnlisted
            case .followersOnly: return MoroL10n.AppSettings.postVisibilityFollowersOnly
            case .mentionedOnly: return MoroL10n.AppSettings.postVisibilityMentionedOnly
            }
        }

        /// Convert to MastodonVisibility for API calls.
        var mastodonVisibility: MastodonVisibility? {
            switch self {
            case .public: return .public
            case .unlisted: return .unlisted
            case .followersOnly: return .followers
            case .mentionedOnly: return .direct
            }
        }

        /// Value for `source[privacy]` on update_credentials. Mastodon uses
        /// "private" (not "followers") for the followers-only default.
        var sourcePrivacyValue: String {
            switch self {
            case .public: return "public"
            case .unlisted: return "unlisted"
            case .followersOnly: return "private"
            case .mentionedOnly: return "direct"
            }
        }
    }

    @Published var defaultPostVisibility: PostVisibility {
        didSet {
            userDefaults.set(defaultPostVisibility.rawValue, forKey: Keys.defaultPostVisibility)
        }
    }

    // MARK: - Timeline Detection & Reading Position Settings

    /// Controls where the Home timeline opens on cold launch and after returning from background.
    enum TimelineOpenBehavior: String, CaseIterable {
        case keepPosition = "keep_position"
        case smartRefresh = "smart_refresh"
        case alwaysLatest = "always_latest"

        var title: String {
            switch self {
            case .keepPosition: return MoroL10n.ReadingPosition.keepPositionTitle
            case .smartRefresh: return MoroL10n.ReadingPosition.smartRefreshTitle
            case .alwaysLatest: return MoroL10n.ReadingPosition.alwaysLatestTitle
            }
        }

        func detail(smartMinutes: Int) -> String {
            switch self {
            case .keepPosition:
                return MoroL10n.ReadingPosition.keepPositionDetail
            case .smartRefresh:
                return MoroL10n.ReadingPosition.smartRefreshDetail(
                    AppSettings.formattedSmartRefreshDuration(minutes: smartMinutes)
                )
            case .alwaysLatest:
                return MoroL10n.ReadingPosition.alwaysLatestDetail
            }
        }

        func summary(smartMinutes: Int) -> String {
            switch self {
            case .keepPosition:
                return MoroL10n.ReadingPosition.keepPositionTitle
            case .smartRefresh:
                return MoroL10n.ReadingPosition.smartRefreshSummary(
                    AppSettings.formattedSmartRefreshDuration(minutes: smartMinutes)
                )
            case .alwaysLatest:
                return MoroL10n.ReadingPosition.alwaysLatestTitle
            }
        }
    }

    /// Discrete slider stops for `.smartRefresh` away threshold (30 min to 24 hours).
    static let smartRefreshMinuteSteps: [Int] = [30, 60, 120, 240, 360, 720, 1440]
    static let defaultSmartRefreshMinutes = 60

    static func normalizedSmartRefreshMinutes(_ rawMinutes: Int) -> Int {
        smartRefreshMinuteSteps.min { abs($0 - rawMinutes) < abs($1 - rawMinutes) }
            ?? defaultSmartRefreshMinutes
    }

    static func formattedSmartRefreshDuration(minutes: Int) -> String {
        let normalized = normalizedSmartRefreshMinutes(minutes)
        if normalized < 60 {
            return MoroL10n.ReadingPosition.durationMinutes(normalized)
        }
        return MoroL10n.ReadingPosition.durationHours(normalized / 60)
    }

    var smartRefreshWindow: TimeInterval {
        TimeInterval(smartRefreshIntervalMinutes * 60)
    }

    /// Whether to show in-app banner for new posts
    @Published var timelineInAppNewPostBannerEnabled: Bool {
        didSet {
            userDefaults.set(
                timelineInAppNewPostBannerEnabled, forKey: Keys.timelineInAppNewPostBannerEnabled)
        }
    }

    @Published var timelineOpenBehavior: TimelineOpenBehavior {
        didSet {
            userDefaults.set(timelineOpenBehavior.rawValue, forKey: Keys.timelineOpenBehavior)
        }
    }

    @Published var smartRefreshIntervalMinutes: Int {
        didSet {
            let normalized = Self.normalizedSmartRefreshMinutes(smartRefreshIntervalMinutes)
            if smartRefreshIntervalMinutes != normalized {
                smartRefreshIntervalMinutes = normalized
                return
            }
            userDefaults.set(normalized, forKey: Keys.timelineSmartRefreshMinutes)
        }
    }

    /// Syncs the Home timeline reading position with Mastodon's Marker API across devices.
    @Published var syncReadingPositionWithServer: Bool {
        didSet {
            userDefaults.set(
                syncReadingPositionWithServer,
                forKey: Keys.timelineSyncReadingPositionWithServer
            )
        }
    }

    // MARK: - Post Swipe Gestures

    @Published var notificationSwipes: NotificationSwipePreferences {
        didSet {
            if let data = try? JSONEncoder().encode(notificationSwipes) {
                userDefaults.set(data, forKey: Keys.notificationSwipes)
            }
        }
    }

    static let defaultPostSwipeLeftAction: PostSwipeAction = .like
    static let defaultPostSwipeRightAction: PostSwipeAction = .none

    @Published var postSwipeLeftAction: PostSwipeAction {
        didSet {
            userDefaults.set(postSwipeLeftAction.rawValue, forKey: Keys.postSwipeLeftAction)
        }
    }

    @Published var postSwipeRightAction: PostSwipeAction {
        didSet {
            userDefaults.set(postSwipeRightAction.rawValue, forKey: Keys.postSwipeRightAction)
        }
    }

    /// Enables long-pressing Favourite or Boost in the post action bar to pick which
    /// signed-in account executes the interaction.
    @Published var postToolbarLongPressEnabled: Bool {
        didSet {
            userDefaults.set(postToolbarLongPressEnabled, forKey: Keys.postToolbarLongPressEnabled)
        }
    }

    /// Compact summary shown in Reading & Media settings for the swipe gesture link.
    var postSwipeSummary: String {
        switch (postSwipeRightAction, postSwipeLeftAction) {
        case (.none, .none):
            return PostSwipeAction.none.title
        case (.none, let left):
            return left.title
        case (let right, .none):
            return right.title
        case (let right, let left):
            return "\(right.title) · \(left.title)"
        }
    }

    // MARK: - Emoji Management

    func emojiGroupOrder(for domain: String) -> [String] {
        guard !domain.isEmpty else { return [] }
        return customEmojiGroupOrderByDomain[domain] ?? []
    }

    func setEmojiGroupOrder(_ order: [String], for domain: String) {
        guard !domain.isEmpty else { return }
        var updated = customEmojiGroupOrderByDomain
        if order.isEmpty {
            updated.removeValue(forKey: domain)
        } else {
            updated[domain] = order
        }
        userDefaults.set(updated, forKey: Keys.customEmojiGroupOrderByDomain)
    }

    func resetEmojiGroupOrder(for domain: String) {
        guard !domain.isEmpty else { return }
        var updated = customEmojiGroupOrderByDomain
        updated.removeValue(forKey: domain)
        userDefaults.set(updated, forKey: Keys.customEmojiGroupOrderByDomain)
    }

    private var customEmojiGroupOrderByDomain: [String: [String]] {
        userDefaults.dictionary(forKey: Keys.customEmojiGroupOrderByDomain) as? [String: [String]] ?? [:]
    }

    // MARK: - Pinned Timelines

    /// A user list pinned into the home timeline switcher.
    struct PinnedTimelineList: Codable, Equatable, Identifiable {
        /// Mastodon list ID.
        let id: String
        var title: String
    }

    /// Pinned lists keyed by account session ID, so multi-account setups never
    /// leak one account's pinned timelines into another.
    @Published private(set) var pinnedTimelineListsByAccount: [String: [PinnedTimelineList]] {
        didSet {
            if pinnedTimelineListsByAccount.isEmpty {
                userDefaults.removeObject(forKey: Keys.pinnedTimelineListsByAccount)
            } else if let data = try? JSONEncoder().encode(pinnedTimelineListsByAccount) {
                userDefaults.set(data, forKey: Keys.pinnedTimelineListsByAccount)
            }
        }
    }

    func pinnedTimelineLists(for accountKey: String) -> [PinnedTimelineList] {
        pinnedTimelineListsByAccount[accountKey] ?? []
    }

    func isTimelineListPinned(_ listID: String, accountKey: String) -> Bool {
        pinnedTimelineLists(for: accountKey).contains { $0.id == listID }
    }

    func pinTimelineList(id: String, title: String, accountKey: String) {
        var items = pinnedTimelineLists(for: accountKey)
        guard !items.contains(where: { $0.id == id }) else { return }
        items.append(PinnedTimelineList(id: id, title: title))
        pinnedTimelineListsByAccount[accountKey] = items
    }

    func unpinTimelineList(id: String, accountKey: String) {
        var items = pinnedTimelineLists(for: accountKey)
        items.removeAll { $0.id == id }
        if items.isEmpty {
            pinnedTimelineListsByAccount.removeValue(forKey: accountKey)
        } else {
            pinnedTimelineListsByAccount[accountKey] = items
        }
    }

    /// Keep a pinned tab's title in sync when the underlying list is renamed.
    func renamePinnedTimelineList(id: String, title: String, accountKey: String) {
        guard var items = pinnedTimelineListsByAccount[accountKey],
            let index = items.firstIndex(where: { $0.id == id })
        else { return }
        items[index].title = title
        pinnedTimelineListsByAccount[accountKey] = items
    }

    func replacePinnedTimelineListsByAccount(_ map: [String: [PinnedTimelineList]]) {
        pinnedTimelineListsByAccount = map
    }

    // MARK: - Remote Instances

    @Published var savedRemoteInstances: [String] {
        didSet {
            userDefaults.set(savedRemoteInstances, forKey: Keys.savedRemoteInstances)
            if userDefaults == .standard {
                MoroSpotlightIndexer.shared.indexRemoteInstances(savedRemoteInstances)
            }
        }
    }

    @discardableResult
    func addRemoteInstance(_ rawDomain: String) -> String? {
        guard let normalized = RemoteInstanceTimelineClient.normalizeDomain(rawDomain) else {
            return nil
        }
        if !savedRemoteInstances.contains(normalized) {
            savedRemoteInstances.append(normalized)
        }
        return normalized
    }

    func removeRemoteInstance(_ domain: String) {
        let normalized = RemoteInstanceTimelineClient.normalizeDomain(domain) ?? domain.lowercased()
        savedRemoteInstances.removeAll { $0 == normalized }
    }

    func moveRemoteInstances(from source: IndexSet, to destination: Int) {
        savedRemoteInstances.move(fromOffsets: source, toOffset: destination)
    }

    // MARK: - iCloud Sync

    @Published var iCloudSyncEnabled: Bool {
        didSet {
            userDefaults.set(iCloudSyncEnabled, forKey: Keys.iCloudSyncEnabled)
        }
    }

    // MARK: - Timeline Density

    /// Timeline row density: line spacing, avatar size, and row padding.
    /// `comfortable` matches the pre-density defaults; `compact` tightens the rows.
    enum TimelineDensity: String, CaseIterable {
        case comfortable
        case compact

        var title: String {
            switch self {
            case .comfortable: return MoroL10n.AppSettings.densityComfortable
            case .compact: return MoroL10n.AppSettings.densityCompact
            }
        }

        var subtitle: String {
            switch self {
            case .comfortable: return MoroL10n.AppSettings.densityComfortableSubtitle
            case .compact: return MoroL10n.AppSettings.densityCompactSubtitle
            }
        }

        // Timeline row metrics.

        /// Top padding of a timeline row.
        var rowTopPadding: CGFloat {
            switch self {
            case .comfortable: return 12
            case .compact: return 10
            }
        }

        /// Bottom padding of a timeline row.
        var rowBottomPadding: CGFloat {
            switch self {
            case .comfortable: return 10
            case .compact: return 8
            }
        }

        /// Line spacing of the post body text (was the RichTextContentView default of 4).
        var contentLineSpacing: CGFloat {
            switch self {
            case .comfortable: return 3
            case .compact: return 3
            }
        }
    }

    static let defaultTimelineDensity: TimelineDensity = .comfortable

    @Published var timelineDensity: TimelineDensity {
        didSet {
            userDefaults.set(timelineDensity.rawValue, forKey: Keys.timelineDensity)
        }
    }

    // MARK: - Initialization

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        // Appearance
        let appearanceRaw = userDefaults.integer(forKey: Keys.appearance)
        self.appearance = Appearance(rawValue: appearanceRaw) ?? .system
        self.themeColor = MoroThemeColor(
            rawValue: userDefaults.string(forKey: Keys.themeColor) ?? ""
        ) ?? .blue
        let customRGB = userDefaults.object(forKey: Keys.customThemeColor) as? NSNumber
        self.customThemeColor = customRGB.flatMap { value in
            (0...0xFFFFFF).contains(value.int64Value) ? UInt32(value.int64Value) : nil
        } ?? MoroThemeColor.defaultCustomRGB
        self.postFontSize = MoroPostFontSize(rawValue: userDefaults.integer(forKey: Keys.postFontSize)) ?? .standard
        let appIconRaw = userDefaults.string(forKey: Keys.appIcon) ?? AppIconChoice.default.rawValue
        self.appIcon = AppIconChoice(rawValue: appIconRaw) ?? .default
        self.tabIconTheme = Self.defaultNavigationAppearance.tabIconTheme
        self.navigationStyle = Self.defaultNavigationAppearance.navigationStyle
        self.accentStyle = .monochrome

        // Ask Before (default: true for safety)
        self.askBeforePostingWithoutAltText =
            userDefaults.object(forKey: Keys.askBeforePostingWithoutAltText) as? Bool ?? true
        self.askBeforeUnfollowingAUser =
            userDefaults.object(forKey: Keys.askBeforeUnfollowingSomeone) as? Bool ?? true
        self.askBeforeMutingAUser =
            userDefaults.object(forKey: Keys.askBeforeMutingAUser) as? Bool ?? true
        self.askBeforeBlockingAUser =
            userDefaults.object(forKey: Keys.askBeforeBlockingAUser) as? Bool ?? true
        self.askBeforeBoostingAPost =
            userDefaults.object(forKey: Keys.askBeforeBoostingAPost) as? Bool ?? true
        self.askBeforeDeletingAPost =
            userDefaults.object(forKey: Keys.askBeforeDeletingAPost) as? Bool ?? true

        // Design (default: true for better UX)
        self.playAnimations = userDefaults.object(forKey: Keys.playAnimations) as? Bool ?? true
        self.autoplayGIFs = userDefaults.object(forKey: Keys.autoplayGIFs) as? Bool ?? true
        self.sensitiveMediaDisplay = userDefaults.string(forKey: Keys.sensitiveMediaDisplay)
            .flatMap(SensitiveMediaDisplay.init(rawValue:)) ?? .default
        self.expandContentWarnings = userDefaults.object(forKey: Keys.expandContentWarnings) as? Bool ?? false

        // Video Autoplay Mode (default: wifi)
        if let modeRaw = userDefaults.string(forKey: Keys.autoplayVideoMode),
            let mode = VideoAutoplayMode(rawValue: modeRaw)
        {
            self.videoAutoplayMode = mode
        } else {
            self.videoAutoplayMode = .wifi
        }

        // Language (default: empty, use system)
        self.defaultPostLanguage = userDefaults.string(forKey: Keys.defaultPostLanguage) ?? ""
        self.recentPostLanguageCodes =
            userDefaults.stringArray(forKey: Keys.recentPostLanguages)?
            .compactMap { rawCode in
                let normalized = PostLanguageCatalog.canonicalLanguageCode(for: rawCode)
                return normalized.isEmpty ? nil : normalized
            } ?? []
        if let translationModeRaw = userDefaults.string(forKey: Keys.contentTranslationMode),
            let translationMode = ContentTranslationMode(rawValue: translationModeRaw)
        {
            self.contentTranslationMode = translationMode
        } else {
            self.contentTranslationMode = .remote
        }

        // Links (default: Moro)
        if let linksRaw = userDefaults.string(forKey: Keys.openLinksIn),
            let links = OpenLinksIn(rawValue: linksRaw)
        {
            self.openLinksIn = links
        } else {
            self.openLinksIn = .moro
        }

        // Notification Settings (default: all enabled, policy: anyone)
        self.receiveMentionsAndReplies =
            userDefaults.object(forKey: Keys.receiveMentionsAndReplies) as? Bool ?? true
        self.receiveBoosts = userDefaults.object(forKey: Keys.receiveBoosts) as? Bool ?? true
        self.receiveFavourites =
            userDefaults.object(forKey: Keys.receiveFavourites) as? Bool ?? true
        self.receiveNewFollowers =
            userDefaults.object(forKey: Keys.receiveNewFollowers) as? Bool ?? true

        if let policyRaw = userDefaults.string(forKey: Keys.notificationPolicy),
            let policy = NotificationPolicy(rawValue: policyRaw)
        {
            self.notificationPolicy = policy
        } else {
            self.notificationPolicy = .anyone
        }

        // Privacy & Safety Settings (default: open/public settings)
        self.manuallyApproveFollowRequests =
            userDefaults.object(forKey: Keys.manuallyApproveFollowRequests) as? Bool ?? false
        self.showFollowersAndFollowing =
            userDefaults.object(forKey: Keys.showFollowersAndFollowing) as? Bool ?? true
        self.suggestMyAccountToOthers =
            userDefaults.object(forKey: Keys.suggestMyAccountToOthers) as? Bool ?? true
        self.appearInSearchEngines =
            userDefaults.object(forKey: Keys.appearInSearchEngines) as? Bool ?? true

        if let visibilityRaw = userDefaults.string(forKey: Keys.defaultPostVisibility),
            let visibility = PostVisibility(rawValue: visibilityRaw)
        {
            self.defaultPostVisibility = visibility
        } else {
            self.defaultPostVisibility = .public
        }

        // Timeline Detection & Reading Position Settings
        self.timelineInAppNewPostBannerEnabled =
            userDefaults.object(forKey: Keys.timelineInAppNewPostBannerEnabled) as? Bool ?? true
        if let behaviorRaw = userDefaults.string(forKey: Keys.timelineOpenBehavior),
            let behavior = TimelineOpenBehavior(rawValue: behaviorRaw)
        {
            self.timelineOpenBehavior = behavior
        } else {
            self.timelineOpenBehavior = .keepPosition
        }
        if let storedMinutes = userDefaults.object(forKey: Keys.timelineSmartRefreshMinutes) as? NSNumber {
            self.smartRefreshIntervalMinutes = Self.normalizedSmartRefreshMinutes(storedMinutes.intValue)
        } else {
            self.smartRefreshIntervalMinutes = Self.defaultSmartRefreshMinutes
        }
        self.syncReadingPositionWithServer =
            userDefaults.object(forKey: Keys.timelineSyncReadingPositionWithServer) as? Bool ?? true

        self.notificationSwipes = userDefaults.data(forKey: Keys.notificationSwipes)
            .flatMap { try? JSONDecoder().decode(NotificationSwipePreferences.self, from: $0) }
            ?? NotificationSwipePreferences()

        if let leftRaw = userDefaults.string(forKey: Keys.postSwipeLeftAction),
            let leftAction = PostSwipeAction(rawValue: leftRaw)
        {
            self.postSwipeLeftAction = leftAction
        } else {
            self.postSwipeLeftAction = Self.defaultPostSwipeLeftAction
        }

        if let rightRaw = userDefaults.string(forKey: Keys.postSwipeRightAction),
            let rightAction = PostSwipeAction(rawValue: rightRaw)
        {
            self.postSwipeRightAction = rightAction
        } else {
            self.postSwipeRightAction = Self.defaultPostSwipeRightAction
        }

        self.postToolbarLongPressEnabled =
            userDefaults.object(forKey: Keys.postToolbarLongPressEnabled) as? Bool ?? true

        // Pinned Timelines (default: none)
        if let pinnedData = userDefaults.data(forKey: Keys.pinnedTimelineListsByAccount),
            let pinned = try? JSONDecoder().decode(
                [String: [PinnedTimelineList]].self, from: pinnedData)
        {
            self.pinnedTimelineListsByAccount = pinned
        } else {
            self.pinnedTimelineListsByAccount = [:]
        }

        // Saved Remote Instances (default: none)
        if let storedRemotes = userDefaults.stringArray(forKey: Keys.savedRemoteInstances) {
            var seen: Set<String> = []
            self.savedRemoteInstances = storedRemotes.compactMap {
                guard let normalized = RemoteInstanceTimelineClient.normalizeDomain($0),
                    seen.insert(normalized).inserted
                else { return nil }
                return normalized
            }
        } else {
            self.savedRemoteInstances = []
        }

        // iCloud Sync (default: enabled)
        self.iCloudSyncEnabled = userDefaults.object(forKey: Keys.iCloudSyncEnabled) as? Bool ?? true

        // Hidden appearance controls use stable defaults until product tuning returns.
        self.timelineDensity = Self.defaultTimelineDensity

        // Replace legacy values so removed controls cannot continue affecting the UI.
        userDefaults.set(tabIconTheme.rawValue, forKey: Keys.tabIconTheme)
        userDefaults.set(navigationStyle.rawValue, forKey: Keys.navigationStyle)
        // Retired global scaling has different semantics from post reading size.
        userDefaults.removeObject(forKey: "typographyFontScale")
        userDefaults.set(timelineDensity.rawValue, forKey: Keys.timelineDensity)
        syncWidgetAccent(reloadWidgets: false)
    }

    private func syncWidgetAccent(reloadWidgets: Bool) {
        guard userDefaults === UserDefaults.standard else { return }
        let accent = MoroWidgetAccent(
            themeColorRawValue: themeColor.rawValue,
            customRGB: customThemeColor
        )
        MoroWidgetSharedStore.saveAccent(accent)
        guard reloadWidgets else { return }
        WidgetCenter.shared.reloadTimelines(ofKind: MoroWidgetKind.overview)
        WidgetCenter.shared.reloadTimelines(ofKind: MoroWidgetKind.quickActions)
        WidgetCenter.shared.reloadTimelines(ofKind: MoroWidgetKind.profileCard)
    }
}
