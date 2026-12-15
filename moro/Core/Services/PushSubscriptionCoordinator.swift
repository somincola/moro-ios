//
//  PushSubscriptionCoordinator.swift
//  moro
//
//  Keep Web Push subscriptions isolated by stored session and credential.
//

import CryptoKit
import Combine
import Foundation
import UserNotifications

@MainActor
final class PushSubscriptionCoordinator: ObservableObject {
    nonisolated deinit {}
    static let shared = PushSubscriptionCoordinator()

    struct Preferences: Codable, Equatable {
        var policy: String
        var mentions: Bool
        var boosts: Bool
        var favourites: Bool
        var followers: Bool
        var followRequests: Bool?

        static func serverPolicy(_ value: String) -> String {
            value == "following" ? "followed" : value
        }

        init(settings: AppSettings) {
            switch settings.notificationPolicy {
            case .anyone: policy = "all"
            case .followers: policy = "follower"
            case .followed: policy = "followed"
            case .noone: policy = "none"
            }
            mentions = settings.receiveMentionsAndReplies
            boosts = settings.receiveBoosts
            favourites = settings.receiveFavourites
            followers = settings.receiveNewFollowers
            followRequests = followers
        }

        /// The choice a server subscription currently carries.
        init(subscription: PushSubscription) {
            policy = Self.serverPolicy(subscription.policy ?? "all")
            mentions = subscription.alerts.mention
            boosts = subscription.alerts.reblog
            favourites = subscription.alerts.favourite
            followers = subscription.alerts.follow
            followRequests = subscription.alerts.followRequest
        }

        func applying(to alerts: PushSubscription.Alerts) -> PushSubscription.Alerts {
            var alerts = alerts
            alerts.mention = mentions
            alerts.reblog = boosts
            alerts.favourite = favourites
            alerts.follow = followers
            alerts.followRequest = followRequests ?? followers
            return alerts
        }
    }

    @Published private(set) var missingPushScope = Set<String>()
    @Published private(set) var savingSettings = Set<String>()
    @Published private(set) var failedSettings = Set<String>()
    private static let pendingSettingsKey = "push_pending_settings_v1"
    /// Last choice confirmed by each account's server. Persisted so a subscription
    /// recreated after relaunch (new token, expired record) keeps the user's choice.
    private static let syncedSettingsKey = "push_synced_settings_v1"
    private let userDefaults: UserDefaults
    private var pendingSettings: [String: Preferences]
    private var syncedSettings: [String: Preferences]
    private var settingsTasks: [String: Task<Void, Never>] = [:]
    private var settingsWorkIDs: [String: UUID] = [:]

    struct Session {
        let id: String
        let client: MastodonAPI
        let pushScopeGranted: Bool?
        fileprivate let identity: SHA256.Digest

        init(id: String, instance: URL, token: String, client: MastodonAPI, pushScopeGranted: Bool?) {
            self.id = id
            self.client = client
            self.pushScopeGranted = pushScopeGranted
            // Only an in-memory digest is needed for deduplication after a credential change.
            identity = SHA256.hash(data: Data((instance.absoluteString + "\u{0}" + token).utf8))
        }
    }

    private struct Binding {
        let session: Session
        let token: String
        let generation = UUID()
    }

    private var tokenCancellable: AnyCancellable?
    private var readSessions: (() -> [Session])?
    private var authorizationTask: Task<Void, Never>?
    private var identities: [String: SHA256.Digest] = [:]
    private var ensuredTokens: [String: String] = [:]
    private var bindings: [String: Binding] = [:]
    private var workers: [String: Task<Void, Never>] = [:]
    private var delays: [String: Task<Void, Never>] = [:]
    private let retryDelays: [Duration]

    init(userDefaults: UserDefaults = .standard, retryDelays: [Duration] = [.seconds(2), .seconds(8)]) {
        self.retryDelays = retryDelays
        self.userDefaults = userDefaults
        pendingSettings = Self.loadSettings(userDefaults, key: Self.pendingSettingsKey)
        syncedSettings = Self.loadSettings(userDefaults, key: Self.syncedSettingsKey)
    }

    private static func loadSettings(_ userDefaults: UserDefaults, key: String) -> [String: Preferences] {
        let stored = userDefaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([String: Preferences].self, from: $0) } ?? [:]
        return stored.mapValues { saved in
            var result = saved
            result.policy = Preferences.serverPolicy(saved.policy)
            return result
        }
    }

    func saveSettings(_ preferences: Preferences, apiClient: MastodonAPI, accountKey: String) {
        pendingSettings[accountKey] = preferences
        persistPendingSettings()
        failedSettings.remove(accountKey)
        resumeSettings(apiClient: apiClient, sessionKey: accountKey)
    }

    func resumeSettings(apiClient: MastodonAPI, sessionKey: String?) {
        guard let key = sessionKey, !missingPushScope.contains(key), pendingSettings[key] != nil, settingsTasks[key] == nil else { return }
        let client: MastodonAPI = (apiClient as? MastodonClient)?.sessionSnapshot() ?? apiClient
        let workID = UUID()
        settingsWorkIDs[key] = workID
        savingSettings.insert(key)
        failedSettings.remove(key)
        // Owned by the coordinator, so popping Settings never cancels a pending save.
        settingsTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.settingsWorkIDs[key] == workID {
                    self.settingsTasks.removeValue(forKey: key)
                    self.settingsWorkIDs.removeValue(forKey: key)
                    self.savingSettings.remove(key)
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(600))
                while let preferences = self.pendingSettings[key] {
                    let subscription = try await client.fetchPushSubscription()
                    try Task.checkCancellation()
                    _ = try await client.updatePushSubscription(
                        alerts: preferences.applying(to: subscription.alerts), policy: preferences.policy)
                    try Task.checkCancellation()
                    self.recordSynced(preferences, for: key)
                    if self.pendingSettings[key] == preferences {
                        self.pendingSettings.removeValue(forKey: key)
                        self.persistPendingSettings()
                    }
                }
            } catch {
                guard !Task.isCancelled, self.settingsWorkIDs[key] == workID else { return }
                self.failedSettings.insert(key)
                AppLogger.error("[Push] settings sync failed")
                AppFeedbackCenter.shared.showError(MoroL10n.NotificationSettings.pushSaveFailed)
            }
        }
    }

    func removeSettings(for accountKey: String) {
        missingPushScope.remove(accountKey)
        invalidateBinding(for: accountKey)
        pendingSettings.removeValue(forKey: accountKey)
        syncedSettings.removeValue(forKey: accountKey)
        failedSettings.remove(accountKey)
        persistPendingSettings()
        persistSyncedSettings()
    }

    private func recordSynced(_ preferences: Preferences, for key: String) {
        guard syncedSettings[key] != preferences else { return }
        syncedSettings[key] = preferences
        persistSyncedSettings()
    }

    private func persistPendingSettings() {
        persist(pendingSettings, key: Self.pendingSettingsKey)
    }

    private func persistSyncedSettings() {
        persist(syncedSettings, key: Self.syncedSettingsKey)
    }

    private func persist(_ settings: [String: Preferences], key: String) {
        if settings.isEmpty {
            userDefaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(settings) {
            userDefaults.set(data, forKey: key)
        }
    }

    /// The provider reads fresh credential snapshots without retaining inactive accounts' tokens.
    func activate(readSessions: @escaping () -> [Session]) {
        guard PushRegistrationCenter.isPushCapabilityEnabled else { return }
        self.readSessions = readSessions
        let registration = PushRegistrationCenter.shared
        if tokenCancellable == nil {
            tokenCancellable = registration.$deviceTokenHex
                .removeDuplicates()
                .dropFirst() // Cached tokens are handled below, after checking OS permission.
                .sink { [weak self] _ in
                    Task { @MainActor in await self?.refreshBindings() }
                }
        }
        guard authorizationTask == nil else { return }
        authorizationTask = Task { [weak self] in
            await registration.refreshAuthorizationStatus()
            switch registration.authorizationStatus {
            case .notDetermined:
                await registration.requestAuthorizationAndRegister()
            case .authorized, .provisional, .ephemeral:
                registration.registerForRemoteNotifications()
            default:
                break
            }
            self?.authorizationTask = nil
            await self?.refreshBindings()
        }
    }

    private func refreshBindings() async {
        let registration = PushRegistrationCenter.shared
        let token: String?
        switch registration.authorizationStatus {
        case .authorized, .provisional, .ephemeral: token = registration.deviceTokenHex
        default: token = nil
        }
        await synchronize(readSessions?() ?? [], deviceToken: token)
    }

    /// All sessions are scheduled before awaiting any one instance. A slow server cannot
    /// delay another account. A newer token supersedes queued work for the same account.
    func synchronize(_ sessions: [Session], deviceToken: String?) async {
        missingPushScope = Set(sessions.filter { $0.pushScopeGranted == false }.map(\.id))
        let eligible = sessions.filter { $0.pushScopeGranted != false }
        let keys = Set(eligible.map(\.id))
        for key in Set(identities.keys).union(settingsTasks.keys).subtracting(keys) {
            invalidateBinding(for: key)
        }

        var scheduled: [Task<Void, Never>] = []
        for session in eligible {
            let key = session.id
            if let identity = identities[key], identity != session.identity {
                invalidateBinding(for: key)
            }
            identities[key] = session.identity
            guard let deviceToken, !deviceToken.isEmpty else {
                stopBinding(for: key)
                continue
            }
            resumeSettings(apiClient: session.client, sessionKey: key)
            guard ensuredTokens[key] != deviceToken else { continue }
            if bindings[key]?.token != deviceToken {
                ensuredTokens[key] = nil
                bindings[key] = Binding(session: session, token: deviceToken)
            }
            // A foreground event can resume an offline account without waiting for backoff.
            delays.removeValue(forKey: key)?.cancel()
            if workers[key] == nil {
                workers[key] = Task { [weak self] in
                    guard let self else { return }
                    await self.runBindings(for: key)
                }
            }
            if let worker = workers[key] { scheduled.append(worker) }
        }
        for worker in scheduled { await worker.value }
    }

    private func stopBinding(for key: String) {
        bindings[key] = nil
        ensuredTokens[key] = nil
        delays.removeValue(forKey: key)?.cancel()
    }

    private func invalidateBinding(for key: String) {
        stopBinding(for: key)
        identities[key] = nil
        settingsWorkIDs[key] = nil
        settingsTasks.removeValue(forKey: key)?.cancel()
        savingSettings.remove(key)
    }

    /// Do not cancel an in-flight POST. A server can apply it even after client cancellation.
    /// Drain it first, then issue the newest binding or DELETE on the original account.
    @discardableResult
    func unregister(_ session: Session) -> Task<Void, Never> {
        let worker = workers[session.id]
        let settings = settingsTasks[session.id]
        removeSettings(for: session.id)
        return Task {
            await worker?.value
            await settings?.value
            guard session.pushScopeGranted != false else { return }
            do {
                try await session.client.deletePushSubscription()
            } catch where Self.isMissingSubscription(error) {
                return
            } catch {
                AppLogger.error("[Push] subscription removal failed")
            }
        }
    }

    private func runBindings(for key: String) async {
        defer { workers[key] = nil }
        while let binding = bindings[key] {
            var retries = retryDelays.makeIterator()
            while bindings[key]?.generation == binding.generation {
                do {
                    try await bind(binding)
                    guard bindings[key]?.generation == binding.generation else { break }
                    ensuredTokens[key] = binding.token
                    bindings[key] = nil
                } catch {
                    guard bindings[key]?.generation == binding.generation else { break }
                    let transient = (error as? APIError)?.isRetryable ?? (error is URLError)
                    guard transient, let delay = retries.next() else {
                        bindings[key] = nil
                        AppLogger.error("[Push] subscription sync failed")
                        break
                    }
                    let wait = Task<Void, Never> { try? await Task.sleep(for: delay) }
                    delays[key] = wait
                    await wait.value
                    delays[key] = nil
                }
            }
        }
    }

    private func bind(_ binding: Binding) async throws {
        let key = binding.session.id
        let apiClient = binding.session.client
        let expectedEndpoint = PushRegistrationCenter.relayEndpointURL(
            deviceTokenHex: binding.token, sessionKey: key)
        let confirmedBeforeFetch = syncedSettings[key]
        let existing: PushSubscription?
        do {
            existing = try await apiClient.fetchPushSubscription()
        } catch where Self.isMissingSubscription(error) {
            existing = nil
        }
        guard bindings[key]?.generation == binding.generation else { return }
        // A fresh GET may reflect a more restrictive choice made on another client.
        // A cached choice is a fallback for a missing subscription or omitted policy.
        let serverChoice = existing.map { subscription in
            var preference = Preferences(subscription: subscription)
            if subscription.policy == nil, let saved = confirmedBeforeFetch {
                preference.policy = saved.policy
            }
            return preference
        }
        if let existing, existing.endpoint == expectedEndpoint {
            if pendingSettings[key] == nil, syncedSettings[key] == confirmedBeforeFetch, let serverChoice {
                recordSynced(serverChoice, for: key)
                if existing.policy == "following" {
                    saveSettings(serverChoice, apiClient: apiClient, accountKey: key)
                }
            }
            resumeSettings(apiClient: apiClient, sessionKey: key)
            return
        }

        let confirmedBeforePost = syncedSettings[key]
        let preferences = pendingSettings[key]
            ?? (confirmedBeforePost == confirmedBeforeFetch ? serverChoice : nil)
            ?? confirmedBeforePost
        let base = existing?.alerts ?? .standardDefaults
        let created = try await apiClient.createPushSubscription(
            endpoint: expectedEndpoint,
            p256dh: try WebPushKeyStore.publicKeyBase64URL(),
            auth: try WebPushKeyStore.authSecretBase64URL(),
            alerts: preferences?.applying(to: base) ?? base,
            policy: preferences?.policy ?? "all"
        )
        guard bindings[key]?.generation == binding.generation else { return }
        // Settings may have changed during the POST. Only reapply a newer choice.
        let changedDuringPost = syncedSettings[key] == confirmedBeforePost ? nil : syncedSettings[key]
        if let latest = pendingSettings[key] ?? changedDuringPost, latest != preferences {
            saveSettings(latest, apiClient: apiClient, accountKey: key)
        } else {
            recordSynced(preferences ?? Preferences(subscription: created), for: key)
            resumeSettings(apiClient: apiClient, sessionKey: key)
        }
    }

    /// Mastodon answers 404 when the token has no Web Push subscription yet.
    private static func isMissingSubscription(_ error: Error) -> Bool {
        (error as? APIError)?.httpStatusCode == 404
    }
}

extension PushSubscription.Alerts {
    /// Defaults for a fresh automatic subscription: the interaction types a
    /// typical client notifies about, with noisy/admin ones off.
    static var standardDefaults: PushSubscription.Alerts {
        PushSubscription.Alerts(
            mention: true,
            status: false,
            reblog: true,
            follow: true,
            followRequest: true,
            favourite: true,
            poll: true,
            update: false,
            adminSignUp: false,
            adminReport: false
        )
    }
}
