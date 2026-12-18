//
//  CloudSettingsSync.swift
//  moro
//
//  Lightweight cross-device sync via iCloud Key-Value Storage (NSUbiquitousKeyValueStore)
//  for preferences, pinned timelines, list order, and saved remote instances.
//

import Combine
import Foundation

protocol KeyValueSyncBackend: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ value: Data?, forKey key: String)
    @discardableResult
    func synchronize() -> Bool
}

final class UbiquitousKeyValueSyncBackend: KeyValueSyncBackend {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private let store: NSUbiquitousKeyValueStore

    init(store: NSUbiquitousKeyValueStore = .default) {
        self.store = store
    }

    func data(forKey key: String) -> Data? {
        store.data(forKey: key)
    }

    func set(_ value: Data?, forKey key: String) {
        if let value {
            store.set(value, forKey: key)
        } else {
            store.removeObject(forKey: key)
        }
    }

    @discardableResult
    func synchronize() -> Bool {
        store.synchronize()
    }
}

struct SyncedPreferencesSnapshot: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = Self.currentSchemaVersion
    var updatedAt: Date

    // Appearance & reading
    var appearanceRawValue: Int
    var themeColorRawValue: String
    var customThemeColor: UInt32
    var postFontSizeRawValue: Int
    var playAnimations: Bool
    var autoplayGIFs: Bool
    var sensitiveMediaDisplayRawValue: String
    var expandContentWarnings: Bool
    var videoAutoplayModeRawValue: String
    var contentTranslationModeRawValue: String
    var openLinksInRawValue: String
    var defaultPostLanguage: String

    // Timeline reading position
    var timelineInAppNewPostBannerEnabled: Bool
    var timelineOpenBehaviorRawValue: String
    var smartRefreshIntervalMinutes: Int
    var syncReadingPositionWithServer: Bool
    var postSwipeLeftActionRawValue: String?
    var postSwipeRightActionRawValue: String?
    var postToolbarLongPressEnabled: Bool? = nil

    // Confirm-before-action
    var askBeforePostingWithoutAltText: Bool
    var askBeforeUnfollowingAUser: Bool
    var askBeforeMutingAUser: Bool
    var askBeforeBlockingAUser: Bool
    var askBeforeBoostingAPost: Bool
    var askBeforeDeletingAPost: Bool

    // Timelines & organization
    var savedRemoteInstances: [String]
    var pinnedTimelineListsByAccount: [String: [AppSettings.PinnedTimelineList]]
    var listOrderByAccount: [String: [String]]
}

@MainActor
final class CloudSettingsSync: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    static let shared = CloudSettingsSync()
    static let listOrderDidChangeNotification = Notification.Name("com.moro.cloudSync.listOrderDidChange")

    private static let snapshotStorageKey = "moro.sync.preferences.v1"
    private static let localModifiedAtDefaultsKey = "moro.sync.localLastModifiedAt"
    private static let lastSyncedAtDefaultsKey = "moro.sync.lastSyncedAt"
    private static let listOrderKeyPrefix = "list_order_v1."

    @Published private(set) var lastSyncedAt: Date?

    private let settings: AppSettings
    private let userDefaults: UserDefaults
    private let backend: KeyValueSyncBackend
    private let nowProvider: () -> Date
    private var cancellables: Set<AnyCancellable> = []
    private var isStarted = false
    private var isApplyingRemoteChange = false

    init(
        settings: AppSettings? = nil,
        userDefaults: UserDefaults = .standard,
        backend: KeyValueSyncBackend? = nil,
        nowProvider: @escaping () -> Date = Date.init
    ) {
        self.settings = settings ?? .shared
        self.userDefaults = userDefaults
        self.backend = backend ?? UbiquitousKeyValueSyncBackend()
        self.nowProvider = nowProvider
        if let timestamp = userDefaults.object(forKey: Self.lastSyncedAtDefaultsKey) as? Double {
            self.lastSyncedAt = Date(timeIntervalSince1970: timestamp)
        }
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        NotificationCenter.default.publisher(for: NSUbiquitousKeyValueStore.didChangeExternallyNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pullAndMergeIfNeeded()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: Self.listOrderDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .debounce(for: .milliseconds(400), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushLocalStateIfEnabled()
            }
            .store(in: &cancellables)

        settings.objectWillChange
            .filter { [weak self] _ in
                guard let self else { return false }
                return !self.isApplyingRemoteChange
            }
            .handleEvents(receiveOutput: { [weak self] _ in
                guard let self, self.settings.iCloudSyncEnabled else { return }
                self.recordLocalModifiedAt(self.nowProvider())
            })
            .debounce(for: .milliseconds(600), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushLocalStateIfEnabled()
            }
            .store(in: &cancellables)

        if settings.iCloudSyncEnabled {
            pullAndMergeIfNeeded()
        }
    }

    @discardableResult
    func syncNow() -> Bool {
        guard settings.iCloudSyncEnabled else { return false }
        let pulled = pullAndMergeIfNeeded()
        let pushed = pushLocalState(force: true)
        return pulled || pushed
    }

    @discardableResult
    func pushLocalStateIfEnabled() -> Bool {
        guard settings.iCloudSyncEnabled, !isApplyingRemoteChange else { return false }
        return pushLocalState(force: false)
    }

    @discardableResult
    func pushLocalState(force: Bool) -> Bool {
        guard settings.iCloudSyncEnabled, !isApplyingRemoteChange else { return false }
        let timestamp = nowProvider()
        let snapshot = makeLocalSnapshot(updatedAt: timestamp)
        guard let encoded = try? JSONEncoder().encode(snapshot) else { return false }

        if !force, let existing = backend.data(forKey: Self.snapshotStorageKey),
            let decodedExisting = try? JSONDecoder().decode(SyncedPreferencesSnapshot.self, from: existing),
            snapshotsHaveSameContent(decodedExisting, snapshot)
        {
            return false
        }

        backend.set(encoded, forKey: Self.snapshotStorageKey)
        let synced = backend.synchronize()
        recordLocalModifiedAt(timestamp)
        recordLastSyncedAt(timestamp)
        return synced
    }

    @discardableResult
    func pullAndMergeIfNeeded() -> Bool {
        guard settings.iCloudSyncEnabled else { return false }
        _ = backend.synchronize()

        guard let data = backend.data(forKey: Self.snapshotStorageKey),
            let remote = try? JSONDecoder().decode(SyncedPreferencesSnapshot.self, from: data)
        else {
            return false
        }

        let localModifiedAt = storedLocalModifiedAt()
        let isInitialSync = localModifiedAt == nil
        // Allow sub-millisecond tolerance so IEEE-754 precision differences between
        // JSON-encoded timeIntervalSinceReferenceDate and UserDefaults timeIntervalSince1970
        // cannot treat an already-applied snapshot as strictly newer.
        if let localModifiedAt, remote.updatedAt.timeIntervalSince(localModifiedAt) <= 0.001 {
            return false
        }

        isApplyingRemoteChange = true
        defer { isApplyingRemoteChange = false }

        apply(remote: remote, isInitialMerge: isInitialSync)
        recordLocalModifiedAt(remote.updatedAt)
        recordLastSyncedAt(nowProvider())
        return true
    }

    func makeLocalSnapshot(updatedAt: Date) -> SyncedPreferencesSnapshot {
        SyncedPreferencesSnapshot(
            schemaVersion: SyncedPreferencesSnapshot.currentSchemaVersion,
            updatedAt: updatedAt,
            appearanceRawValue: settings.appearance.rawValue,
            themeColorRawValue: settings.themeColor.rawValue,
            customThemeColor: settings.customThemeColor,
            postFontSizeRawValue: settings.postFontSize.rawValue,
            playAnimations: settings.playAnimations,
            autoplayGIFs: settings.autoplayGIFs,
            sensitiveMediaDisplayRawValue: settings.sensitiveMediaDisplay.rawValue,
            expandContentWarnings: settings.expandContentWarnings,
            videoAutoplayModeRawValue: settings.videoAutoplayMode.rawValue,
            contentTranslationModeRawValue: settings.contentTranslationMode.rawValue,
            openLinksInRawValue: settings.openLinksIn.rawValue,
            defaultPostLanguage: settings.defaultPostLanguage,
            timelineInAppNewPostBannerEnabled: settings.timelineInAppNewPostBannerEnabled,
            timelineOpenBehaviorRawValue: settings.timelineOpenBehavior.rawValue,
            smartRefreshIntervalMinutes: settings.smartRefreshIntervalMinutes,
            syncReadingPositionWithServer: settings.syncReadingPositionWithServer,
            postSwipeLeftActionRawValue: settings.postSwipeLeftAction.rawValue,
            postSwipeRightActionRawValue: settings.postSwipeRightAction.rawValue,
            postToolbarLongPressEnabled: settings.postToolbarLongPressEnabled,
            askBeforePostingWithoutAltText: settings.askBeforePostingWithoutAltText,
            askBeforeUnfollowingAUser: settings.askBeforeUnfollowingAUser,
            askBeforeMutingAUser: settings.askBeforeMutingAUser,
            askBeforeBlockingAUser: settings.askBeforeBlockingAUser,
            askBeforeBoostingAPost: settings.askBeforeBoostingAPost,
            askBeforeDeletingAPost: settings.askBeforeDeletingAPost,
            savedRemoteInstances: settings.savedRemoteInstances,
            pinnedTimelineListsByAccount: settings.pinnedTimelineListsByAccount,
            listOrderByAccount: readLocalListOrders()
        )
    }

    private func apply(remote: SyncedPreferencesSnapshot, isInitialMerge: Bool) {
        if let appearance = AppSettings.Appearance(rawValue: remote.appearanceRawValue) {
            settings.appearance = appearance
        }
        if let themeColor = MoroThemeColor(rawValue: remote.themeColorRawValue) {
            settings.themeColor = themeColor
        }
        settings.customThemeColor = remote.customThemeColor
        if let fontSize = MoroPostFontSize(rawValue: remote.postFontSizeRawValue) {
            settings.postFontSize = fontSize
        }
        settings.playAnimations = remote.playAnimations
        settings.autoplayGIFs = remote.autoplayGIFs
        if let sensitive = SensitiveMediaDisplay(rawValue: remote.sensitiveMediaDisplayRawValue) {
            settings.sensitiveMediaDisplay = sensitive
        }
        settings.expandContentWarnings = remote.expandContentWarnings
        if let videoMode = AppSettings.VideoAutoplayMode(rawValue: remote.videoAutoplayModeRawValue) {
            settings.videoAutoplayMode = videoMode
        }
        if let translationMode = AppSettings.ContentTranslationMode(rawValue: remote.contentTranslationModeRawValue) {
            settings.contentTranslationMode = translationMode
        }
        if let openLinks = AppSettings.OpenLinksIn(rawValue: remote.openLinksInRawValue) {
            settings.openLinksIn = openLinks
        }
        settings.defaultPostLanguage = remote.defaultPostLanguage

        settings.timelineInAppNewPostBannerEnabled = remote.timelineInAppNewPostBannerEnabled
        if let behavior = AppSettings.TimelineOpenBehavior(rawValue: remote.timelineOpenBehaviorRawValue) {
            settings.timelineOpenBehavior = behavior
        }
        settings.smartRefreshIntervalMinutes = remote.smartRefreshIntervalMinutes
        settings.syncReadingPositionWithServer = remote.syncReadingPositionWithServer
        if let leftRaw = remote.postSwipeLeftActionRawValue,
            let leftAction = PostSwipeAction(rawValue: leftRaw)
        {
            settings.postSwipeLeftAction = leftAction
        }
        if let rightRaw = remote.postSwipeRightActionRawValue,
            let rightAction = PostSwipeAction(rawValue: rightRaw)
        {
            settings.postSwipeRightAction = rightAction
        }
        if let longPressEnabled = remote.postToolbarLongPressEnabled {
            settings.postToolbarLongPressEnabled = longPressEnabled
        }

        settings.askBeforePostingWithoutAltText = remote.askBeforePostingWithoutAltText
        settings.askBeforeUnfollowingAUser = remote.askBeforeUnfollowingAUser
        settings.askBeforeMutingAUser = remote.askBeforeMutingAUser
        settings.askBeforeBlockingAUser = remote.askBeforeBlockingAUser
        settings.askBeforeBoostingAPost = remote.askBeforeBoostingAPost
        settings.askBeforeDeletingAPost = remote.askBeforeDeletingAPost

        if isInitialMerge {
            var seen: Set<String> = []
            settings.savedRemoteInstances = (remote.savedRemoteInstances + settings.savedRemoteInstances)
                .compactMap { domain in
                    guard let normalized = RemoteInstanceTimelineClient.normalizeDomain(domain),
                        seen.insert(normalized).inserted
                    else { return nil }
                    return normalized
                }
            var mergedPinned = settings.pinnedTimelineListsByAccount
            for (accountKey, lists) in remote.pinnedTimelineListsByAccount {
                mergedPinned[accountKey] = lists
            }
            settings.replacePinnedTimelineListsByAccount(mergedPinned)
        } else {
            settings.savedRemoteInstances = remote.savedRemoteInstances
            settings.replacePinnedTimelineListsByAccount(remote.pinnedTimelineListsByAccount)
        }

        writeLocalListOrders(remote.listOrderByAccount, mergeWithExisting: isInitialMerge)
    }

    private func readLocalListOrders() -> [String: [String]] {
        var result: [String: [String]] = [:]
        for (key, value) in userDefaults.dictionaryRepresentation() where key.hasPrefix(Self.listOrderKeyPrefix) {
            let accountKey = String(key.dropFirst(Self.listOrderKeyPrefix.count))
            if !accountKey.isEmpty, let order = value as? [String], !order.isEmpty {
                result[accountKey] = order
            }
        }
        return result
    }

    private func writeLocalListOrders(_ orders: [String: [String]], mergeWithExisting: Bool) {
        if !mergeWithExisting {
            let existingKeys = userDefaults.dictionaryRepresentation().keys
                .filter { $0.hasPrefix(Self.listOrderKeyPrefix) }
            for key in existingKeys {
                let accountKey = String(key.dropFirst(Self.listOrderKeyPrefix.count))
                if orders[accountKey] == nil {
                    userDefaults.removeObject(forKey: key)
                }
            }
        }
        for (accountKey, order) in orders where !accountKey.isEmpty {
            userDefaults.set(order, forKey: Self.listOrderKeyPrefix + accountKey)
        }
    }

    private func storedLocalModifiedAt() -> Date? {
        guard let timestamp = userDefaults.object(forKey: Self.localModifiedAtDefaultsKey) as? Double else {
            return nil
        }
        return Date(timeIntervalSince1970: timestamp)
    }

    private func recordLocalModifiedAt(_ date: Date) {
        userDefaults.set(date.timeIntervalSince1970, forKey: Self.localModifiedAtDefaultsKey)
    }

    private func recordLastSyncedAt(_ date: Date) {
        userDefaults.set(date.timeIntervalSince1970, forKey: Self.lastSyncedAtDefaultsKey)
        lastSyncedAt = date
    }

    private func snapshotsHaveSameContent(
        _ lhs: SyncedPreferencesSnapshot,
        _ rhs: SyncedPreferencesSnapshot
    ) -> Bool {
        var normalizedLHS = lhs
        var normalizedRHS = rhs
        normalizedLHS.updatedAt = .distantPast
        normalizedRHS.updatedAt = .distantPast
        return normalizedLHS == normalizedRHS
    }
}
