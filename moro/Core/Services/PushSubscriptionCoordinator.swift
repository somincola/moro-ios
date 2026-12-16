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
protocol PushRegistrationSource: AnyObject {
    var authorizationStatus: UNAuthorizationStatus { get }
    var deviceTokenHex: String? { get }
    var tokens: AnyPublisher<String?, Never> { get }
    func refreshAuthorizationStatus() async
    func requestAuthorizationAndRegister() async
    func registerForRemoteNotifications()
}

extension PushRegistrationCenter: PushRegistrationSource {
    var tokens: AnyPublisher<String?, Never> { $deviceTokenHex.eraseToAnyPublisher() }
}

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
        // v1 pending records were full replacements. New edits store their field mask.
        enum Field: String, Codable { case policy, mentions, boosts, favourites, followers }
        var edits: Set<Field>?
        var alerts: PushSubscription.Alerts?

        var source: AppSettings.NotificationPolicy {
            get {
                switch policy {
                case "none": return .noone
                case "followed": return .followed
                case "follower": return .followers
                default: return .anyone
                }
            }
            set {
                switch newValue {
                case .anyone: policy = "all"
                case .followers: policy = "follower"
                case .followed: policy = "followed"
                case .noone: policy = "none"
                }
            }
        }

        func merging(into base: Self) -> Self {
            guard let edits else { return self }
            var value = base
            if edits.contains(.policy) { value.policy = policy }
            if edits.contains(.mentions) { value.mentions = mentions }
            if edits.contains(.boosts) { value.boosts = boosts }
            if edits.contains(.favourites) { value.favourites = favourites }
            if edits.contains(.followers) { value.followers = followers }
            return value
        }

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
            alerts = subscription.alerts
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
    @Published private var pendingSettings: [String: Preferences]
    @Published private var syncedSettings: [String: Preferences]
    private var revisions = [String: UInt64]()
    private var retryAfter = [String: Date]()
    private var denied = [String: SHA256.Digest]()
    private var settingsTasks: [String: Task<Void, Never>] = [:]
    private var settingsWorkIDs: [String: UUID] = [:]

    struct Session {
        let id: String
        let client: MastodonAPI
        let pushScopeGranted: Bool?
        fileprivate let identity: SHA256.Digest

        func usesSameCredential(as other: Session) -> Bool { identity == other.identity }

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

    private let registration: PushRegistrationSource
    private var cleanupTasks: [SHA256.Digest: Task<Void, Never>] = [:]
    private var networkCancellable: AnyCancellable?
    private var tokenCancellable: AnyCancellable?
    private var readSessions: (() -> [Session])?
    private var authorizationTask: Task<Void, Never>?
    private var identities: [String: SHA256.Digest] = [:]
    private var ensuredTokens: [String: String] = [:]
    @Published private var bindings: [String: Binding] = [:]
    private var workerIDs = [String: UUID]()
    private var workers: [String: Task<Void, Never>] = [:]
    private var delays: [String: Task<Void, Never>] = [:]
    private let retryDelays: [Duration]

    init(userDefaults: UserDefaults = .standard, retryDelays: [Duration] = [.seconds(2), .seconds(8)],
         registration: PushRegistrationSource? = nil) {
        self.registration = registration ?? PushRegistrationCenter.shared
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

    private func base(for key: String, remote: PushSubscription?) -> Preferences {
        guard let remote else {
            return syncedSettings[key] ?? Preferences(subscription: PushSubscription(alerts: .standardDefaults))
        }
        var result = Preferences(subscription: remote)
        if remote.policy == nil, let saved = syncedSettings[key] { result.policy = saved.policy }
        return result
    }

    func hasPreferences(for key: String) -> Bool {
        syncedSettings[key] != nil || pendingSettings[key] != nil
    }

    func awaitingInitialPreferences(for key: String, finishedRead: Bool) -> Bool {
        (!finishedRead || bindings[key] != nil) && !hasPreferences(for: key) && !missingPushScope.contains(key)
    }

    func preferences(for key: String) -> Preferences {
        let base = base(for: key, remote: nil)
        return pendingSettings[key]?.merging(into: base) ?? base
    }

    func edit(_ field: Preferences.Field, accountKey key: String, apiClient: MastodonAPI,
              change: (inout Preferences) -> Void) {
        guard !missingPushScope.contains(key),
              readSessions?().contains(where: { $0.id == key && $0.pushScopeGranted != false }) != false
        else { return }
        var next = preferences(for: key)
        change(&next)
        if let pending = pendingSettings[key] {
            next.edits = pending.edits?.union([field])
        } else {
            next.edits = [field]
        }
        let client = readSessions?().first(where: { $0.id == key })?.client ?? apiClient
        saveSettings(next, apiClient: client, accountKey: key)
    }

    func refreshSettings(apiClient: MastodonAPI, accountKey key: String) async {
        guard !missingPushScope.contains(key), bindings[key] == nil, settingsTasks[key] == nil else { return }
        let session = readSessions?().first { $0.id == key }
        guard readSessions == nil || (session != nil && session?.identity == identities[key]) else { return }
        let client = session?.client ?? apiClient
        if pendingSettings[key] != nil {
            resumeSettings(apiClient: client, sessionKey: key)
            return
        }
        let version = revisions[key]
        let identity = identities[key]
        do {
            let subscription = try await client.fetchPushSubscription()
            guard !Task.isCancelled, revisions[key] == version, isCurrent(identity, for: key),
                  bindings[key] == nil else { return }
            recordSynced(base(for: key, remote: subscription), for: key)
        } catch {
            if !Task.isCancelled, isCurrent(identity, for: key), revisions[key] == version {
                noteDenial(error, key: key)
            }
        }
    }

    private func isCurrent(_ identity: SHA256.Digest?, for key: String) -> Bool {
        guard identities[key] == identity else { return false }
        guard let readSessions else { return true }
        return readSessions().contains { $0.id == key && $0.identity == identity }
    }

    private func noteDenial(_ error: Error, key: String) {
        guard let apiError = error as? APIError, apiError.httpStatusCode == 403 else { return }
        let denial: MastodonServerError?
        switch apiError {
        case .serverError(let server): denial = server
        case .http(_, let data): denial = data.flatMap { try? JSONDecoder().decode(MastodonServerError.self, from: $0) }
        default: denial = nil
        }
        if denial?.reportsInsufficientScope == true, let identity = identities[key] {
            denied[key] = identity
            missingPushScope.insert(key)
            failedSettings.remove(key)
            // A rejected edit must not be replayed silently after reauthorization.
            if pendingSettings.removeValue(forKey: key) != nil {
                revisions[key, default: 0] &+= 1
                persistPendingSettings()
            }
        } else {
            // Moderation, unverified accounts and temporary instance restrictions also use 403.
            retryAfter[key] = Date().addingTimeInterval(300)
        }
    }

    func saveSettings(_ preferences: Preferences, apiClient: MastodonAPI, accountKey: String) {
        revisions[accountKey, default: 0] &+= 1
        pendingSettings[accountKey] = preferences
        persistPendingSettings()
        failedSettings.remove(accountKey)
        resumeSettings(apiClient: apiClient, sessionKey: accountKey)
    }

    func resumeSettings(apiClient: MastodonAPI, sessionKey: String?) {
        guard let key = sessionKey, bindings[key] == nil, !missingPushScope.contains(key), pendingSettings[key] != nil, settingsTasks[key] == nil else { return }
        let identity = identities[key]
        let session = readSessions?().first { $0.id == key }
        guard readSessions == nil || (session != nil && session?.identity == identity) else { return }
        let client: MastodonAPI = session?.client ?? (apiClient as? MastodonClient)?.sessionSnapshot() ?? apiClient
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
                while self.bindings[key] == nil, self.pendingSettings[key] != nil {
                    let subscription = try await client.fetchPushSubscription()
                    try Task.checkCancellation()
                    guard self.isCurrent(identity, for: key), self.bindings[key] == nil,
                          let edit = self.pendingSettings[key] else { return }
                    let version = self.revisions[key]
                    let value = edit.merging(into: self.base(for: key, remote: subscription))
                    let updated = try await client.updatePushSubscription(
                        alerts: value.applying(to: subscription.alerts), policy: value.policy)
                    try Task.checkCancellation()
                    guard self.isCurrent(identity, for: key) else { return }
                    self.confirm(updated, fallback: value, version: version, key: key)
                }
            } catch {
                guard !Task.isCancelled, self.settingsWorkIDs[key] == workID, self.bindings[key] == nil,
                      self.isCurrent(identity, for: key) else { return }
                if Self.isMissingSubscription(error) {
                    self.ensuredTokens[key] = nil
                    if self.readSessions != nil { Task { await self.refreshBindings() } }
                    return
                }
                self.noteDenial(error, key: key)
                guard !self.missingPushScope.contains(key) else { return }
                self.failedSettings.insert(key)
                AppLogger.error("[Push] settings sync failed")
                AppFeedbackCenter.shared.showError(MoroL10n.NotificationSettings.pushSaveFailed)
            }
        }
    }

    private func confirm(_ result: PushSubscription, fallback: Preferences, version: UInt64?, key: String) {
        var confirmed = Preferences(subscription: result)
        if result.policy == nil { confirmed.policy = fallback.policy }
        if revisions[key] == version {
            pendingSettings[key] = nil
            persistPendingSettings()
            failedSettings.remove(key)
        }
        recordSynced(confirmed, for: key)
    }

    func removeSettings(for accountKey: String) {
        denied[accountKey] = nil
        missingPushScope.remove(accountKey)
        invalidateBinding(for: accountKey)
        pendingSettings.removeValue(forKey: accountKey)
        syncedSettings.removeValue(forKey: accountKey)
        failedSettings.remove(accountKey)
        persistPendingSettings()
        persistSyncedSettings()
    }

    private func recordSynced(_ preferences: Preferences, for key: String) {
        revisions[key, default: 0] &+= 1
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
        // Settings can issue a GET while the system permission prompt is still pending.
        _ = reconcileCredentials(readSessions())
        if tokenCancellable == nil {
            tokenCancellable = registration.tokens
                .removeDuplicates()
                .dropFirst() // Cached tokens are handled below, after checking OS permission.
                .sink { [weak self] _ in
                    Task { @MainActor in await self?.refreshBindings() }
                }
        }
        if networkCancellable == nil, registration is PushRegistrationCenter {
            networkCancellable = NetworkMonitor.shared.$isConnected.removeDuplicates().dropFirst()
                .filter { $0 }
                .sink { [weak self] _ in Task { await self?.refreshBindings() } }
        }
        guard authorizationTask == nil else { return }
        authorizationTask = Task { [weak self, registration] in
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
        let token: String?
        switch registration.authorizationStatus {
        case .authorized, .provisional, .ephemeral: token = registration.deviceTokenHex
        default: token = nil
        }
        await synchronize(readSessions?() ?? [], deviceToken: token)
    }

    private func reconcileCredentials(_ sessions: [Session]) -> [Session] {
        missingPushScope = Set(sessions.filter {
            $0.pushScopeGranted == false || denied[$0.id] == $0.identity
        }.map(\.id))
        let eligible = sessions.filter { !missingPushScope.contains($0.id) }
        let keys = Set(eligible.map(\.id))
        for key in Set(identities.keys).union(settingsTasks.keys).subtracting(keys) {
            invalidateBinding(for: key)
        }

        for session in eligible {
            let key = session.id
            if let identity = identities[key], identity != session.identity {
                invalidateBinding(for: key)
            }
            identities[key] = session.identity
        }
        return eligible
    }

    /// All sessions are scheduled before awaiting any one instance. A slow server cannot
    /// delay another account. A newer token supersedes queued work for the same account.
    func synchronize(_ sessions: [Session], deviceToken: String?) async {
        var scheduled: [Task<Void, Never>] = []
        for session in reconcileCredentials(sessions) {
            let key = session.id
            guard let deviceToken, !deviceToken.isEmpty else {
                stopBinding(for: key)
                continue
            }
            guard retryAfter[key].map({ $0 > Date() }) != true else { continue }
            if ensuredTokens[key] == deviceToken {
                resumeSettings(apiClient: session.client, sessionKey: key)
                continue
            }
            if bindings[key]?.token != deviceToken {
                ensuredTokens[key] = nil
                bindings[key] = Binding(session: session, token: deviceToken)
            }
            // A foreground event can resume an offline account without waiting for backoff.
            delays.removeValue(forKey: key)?.cancel()
            if workers[key] == nil {
                let workerID = UUID()
                workerIDs[key] = workerID
                workers[key] = Task { [weak self] in
                    guard let self else { return }
                    await self.runBindings(for: key, workerID: workerID)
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
        revisions[key, default: 0] &+= 1
        retryAfter[key] = nil
        settingsWorkIDs[key] = nil
        settingsTasks.removeValue(forKey: key)?.cancel()
        savingSettings.remove(key)
    }

    /// Retire only a superseded token. A subsequent login reusing that token
    /// must wait for DELETE before checking its own subscription.
    @discardableResult
    func retire(_ session: Session) -> Task<Void, Never> {
        if let existing = cleanupTasks[session.identity] { return existing }
        workerIDs[session.id] = nil
        let worker = workers.removeValue(forKey: session.id)
        let settings = settingsTasks[session.id]
        invalidateBinding(for: session.id)
        let task = Task {
            defer { cleanupTasks[session.identity] = nil }
            await worker?.value
            await settings?.value
            guard session.pushScopeGranted != false,
                  !identities.values.contains(session.identity),
                  readSessions?().contains(where: { $0.identity == session.identity }) != true else { return }
            do {
                try await session.client.deletePushSubscription()
            } catch where Self.isMissingSubscription(error) {
                return
            } catch {
                AppLogger.error("[Push] subscription removal failed")
            }
        }
        cleanupTasks[session.identity] = task
        return task
    }

    /// Do not cancel an in-flight POST. A server can apply it even after client cancellation.
    /// Drain it first, then issue the newest binding or DELETE on the original account.
    @discardableResult
    func unregister(_ session: Session) -> Task<Void, Never> {
        let cleanup = retire(session)
        removeSettings(for: session.id)
        return cleanup
    }

    private func runBindings(for key: String, workerID: UUID) async {
        defer {
            if workerIDs[key] == workerID {
                workers[key] = nil
                workerIDs[key] = nil
            }
        }
        await settingsTasks[key]?.value
        while workerIDs[key] == workerID, let binding = bindings[key] {
            await cleanupTasks[binding.session.identity]?.value
            var retries = retryDelays.makeIterator()
            while bindings[key]?.generation == binding.generation {
                do {
                    try await bind(binding)
                    guard bindings[key]?.generation == binding.generation else { break }
                    ensuredTokens[key] = binding.token
                    bindings[key] = nil
                    resumeSettings(apiClient: binding.session.client, sessionKey: key)
                } catch {
                    guard bindings[key]?.generation == binding.generation else { break }
                    guard isCurrent(binding.session.identity, for: key) else {
                        bindings[key] = nil
                        break
                    }
                    noteDenial(error, key: key)
                    let transient = (error as? APIError)?.isRetryable ?? (error is URLError)
                    guard transient, let delay = retries.next() else {
                        bindings[key] = nil
                        if pendingSettings[key] != nil { failedSettings.insert(key) }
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
        let existing: PushSubscription?
        do {
            existing = try await apiClient.fetchPushSubscription()
        } catch where Self.isMissingSubscription(error) {
            existing = nil
        }
        guard bindings[key]?.generation == binding.generation else { return }
        let remote = base(for: key, remote: existing)
        let version = revisions[key]
        let choice = pendingSettings[key]?.merging(into: remote) ?? remote
        let alerts = choice.applying(to: existing?.alerts ?? remote.alerts ?? .standardDefaults)
        let result: PushSubscription
        if let existing, existing.endpoint == expectedEndpoint {
            guard pendingSettings[key] != nil || existing.policy == "following" else {
                recordSynced(remote, for: key)
                return
            }
            result = try await apiClient.updatePushSubscription(alerts: alerts, policy: choice.policy)
        } else {
            result = try await apiClient.createPushSubscription(
                endpoint: expectedEndpoint,
                p256dh: try WebPushKeyStore.publicKeyBase64URL(),
                auth: try WebPushKeyStore.authSecretBase64URL(),
                alerts: alerts, policy: choice.policy)
        }
        guard bindings[key]?.generation == binding.generation else { return }
        confirm(result, fallback: choice, version: version, key: key)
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
