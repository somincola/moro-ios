import Foundation
import Combine
import UserNotifications
import Testing
@testable import moro

@MainActor
struct PushSessionLifecycleTests {
    typealias Session = PushSubscriptionCoordinator.Session

    private func session(_ id: String, _ api: MockMastodonAPI, token: String = "first", scope: Bool? = true) -> Session {
        Session(id: id, instance: URL(string: "https://fixture.invalid")!, token: token,
                client: api, pushScopeGranted: scope)
    }

    private func fixture() -> MockMastodonAPI {
        let api = MockMastodonAPI()
        api.fetchPushSubscriptionHandler = { throw APIError.http(statusCode: 404, data: nil) }
        api.createPushSubscriptionHandler = { alerts, policy in
            PushSubscription(alerts: alerts, policy: policy)
        }
        return api
    }

    private func coordinator(retryDelays: [Duration] = []) -> PushSubscriptionCoordinator {
        PushSubscriptionCoordinator(userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
                                    retryDelays: retryDelays)
    }

    private final class Registration: PushRegistrationSource {
        nonisolated deinit {}
        var authorizationStatus: UNAuthorizationStatus = .authorized
        @Published var deviceTokenHex: String? = "01"
        var tokens: AnyPublisher<String?, Never> { $deviceTokenHex.eraseToAnyPublisher() }
        var refresh: (() async -> Void)?
        func refreshAuthorizationStatus() async { await refresh?() }
        func requestAuthorizationAndRegister() async { Issue.record("unexpected prompt") }
        func registerForRemoteNotifications() {}
    }

    @Test func activationReReadsStoredCredentialsAndOnlyRetiresTheReplacedToken() async throws {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        let keychain = KeychainService(service: name, accessGroup: nil)
        defer {
            try? keychain.deleteAll()
            defaults.removePersistentDomain(forName: name)
        }
        let sessions = AccountSessionStore(keychain: keychain, userDefaults: defaults, syncBootstrapOnInit: false)
        let registration = Registration()
        let store = PushSubscriptionCoordinator(userDefaults: defaults, retryDelays: [], registration: registration)
        let old = fixture(), new = fixture(), other = fixture()
        var deleted = 0
        old.deletePushSubscriptionHandler = { deleted += 1 }
        new.deletePushSubscriptionHandler = { Issue.record("deleted current credential") }
        other.deletePushSubscriptionHandler = { Issue.record("deleted unrelated session") }
        let auth = AuthService(keychain: keychain, sessionStore: sessions, pushCoordinator: store,
                               pushClient: { _, token in token == "old" ? old : token == "new" ? new : other })
        let url = URL(string: "https://fixture.invalid")!
        auth.persistSession(token: "old", account: ThreadReadingFixtures.author, instanceURL: url, activate: false)
        auth.persistSession(token: "other", account: ThreadReadingFixtures.other, instanceURL: url, activate: false)
        store.activate { auth.pushSessions() }
        for _ in 0..<200 where old.pushEndpoints.isEmpty || other.pushEndpoints.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(old.pushEndpoints.count == 1 && other.pushEndpoints.count == 1)
        auth.persistSession(token: "new", account: ThreadReadingFixtures.author, instanceURL: url, activate: false)
        registration.deviceTokenHex = "02"
        for _ in 0..<200 where new.pushEndpoints.isEmpty || deleted == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(new.pushEndpoints.count == 1 && other.pushEndpoints.count == 2)
        #expect(deleted == 1)
        #expect(auth.pushSessions().count == 2)
    }

    @Test func permissionCooldownIsCredentialSpecificAndOnlyExplicitScopeDenialRequiresLogin() async {
        for explicit in [true, false] {
            let store = coordinator(), api = fixture(), fresh = fixture()
            var attempts = 0
            api.fetchPushSubscriptionHandler = {
                attempts += 1
                throw APIError.serverError(MastodonServerError(error: explicit ? "insufficient_scope" : "pending", httpCode: 403))
            }
            for _ in 0..<3 { await store.synchronize([session("a", api, scope: nil)], deviceToken: "01") }
            #expect(attempts == 1)
            #expect(store.missingPushScope.contains("a") == explicit)
            await store.synchronize([session("a", fresh, token: "new", scope: nil)], deviceToken: "01")
            #expect(store.missingPushScope.isEmpty && fresh.pushEndpoints.count == 1)
        }
    }

    @Test func earlyRefreshBindsDenialToTheCredentialThatStartedTheRequest() async {
        for replace in [true, false] {
            let registration = Registration()
            registration.deviceTokenHex = nil
            let (gate, release) = AsyncStream<Void>.makeStream()
            registration.refresh = { for await _ in gate { break } }
            defer { release.finish() }
            let store = PushSubscriptionCoordinator(userDefaults: UserDefaults(suiteName: UUID().uuidString)!,
                                                    retryDelays: [], registration: registration)
            let old = fixture(), new = fixture()
            var current = session("a", old, scope: nil)
            store.activate { [current] }
            old.fetchPushSubscriptionHandler = {
                if replace { current = session("a", new, token: "other", scope: nil) }
                throw APIError.http(statusCode: 403, data: Data(#"{"error":"insufficient_scope"}"#.utf8))
            }
            await store.refreshSettings(apiClient: old, accountKey: "a")
            #expect(store.missingPushScope.contains("a") == !replace)
            old.fetchPushSubscriptionHandler = nil
            await store.synchronize([current], deviceToken: "01")
            #expect(store.missingPushScope.contains("a") == !replace)
            #expect(new.pushEndpoints.count == (replace ? 1 : 0))
        }
    }

    @Test func scopeDenialCancelsRejectedEditsWithoutReplayingOnReplacement() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = PushSubscriptionCoordinator(userDefaults: defaults, retryDelays: [])
        let old = fixture(), fresh = fixture()
        old.fetchPushSubscriptionHandler = { PushSubscription(alerts: .standardDefaults) }
        old.updatePushSubscriptionHandler = { _, _ in
            throw APIError.serverError(MastodonServerError(error: "insufficient_scope", httpCode: 403))
        }
        await store.synchronize([session("a", old, scope: nil)], deviceToken: nil)
        store.edit(.policy, accountKey: "a", apiClient: old) { $0.source = .noone }
        for _ in 0..<200 where store.savingSettings.contains("a") {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.missingPushScope == ["a"] && store.failedSettings.isEmpty)
        #expect(defaults.data(forKey: "push_pending_settings_v1") == nil)
        fresh.createPushSubscriptionHandler = { alerts, policy in
            #expect(policy == "all")
            return PushSubscription(alerts: alerts, policy: policy)
        }
        await store.synchronize([session("a", fresh, token: "new")], deviceToken: "01")
        #expect(fresh.pushEndpoints.count == 1)
    }

    @Test func delayedTokenAndForegroundRecoverEveryEligibleAccount() async {
        let store = coordinator()
        let a = fixture(), b = fixture(), denied = fixture()
        var offline = true
        b.fetchPushSubscriptionHandler = {
            if offline { throw URLError(.notConnectedToInternet) }
            throw APIError.http(statusCode: 404, data: nil)
        }
        let sessions = [session("a", a), session("b", b, scope: nil), session("c", denied, scope: false)]
        await store.synchronize(sessions, deviceToken: nil)
        #expect(a.pushEndpoints.isEmpty && b.pushEndpoints.isEmpty)
        await store.synchronize(sessions, deviceToken: "01")
        #expect(a.pushEndpoints.count == 1 && b.pushEndpoints.isEmpty)
        offline = false
        await store.synchronize(sessions.reversed(), deviceToken: "01")
        #expect(a.pushEndpoints.count == 1 && b.pushEndpoints.count == 1)
        await store.synchronize(sessions, deviceToken: "02")
        for (key, api) in [("a", a), ("b", b)] {
            #expect(api.pushEndpoints == ["01", "02"].map {
                PushRegistrationCenter.relayEndpointURL(deviceTokenHex: $0, sessionKey: key)
            })
        }
        #expect(denied.pushEndpoints.isEmpty)
        #expect(store.missingPushScope == ["c"])
    }

    @Test func missingServerPolicyDoesNotBroadenAnExistingChoice() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let saved = Data(#"{"a":{"policy":"following","mentions":true,"boosts":false,"favourites":true,"followers":false}}"#.utf8)
        defaults.set(saved, forKey: "push_synced_settings_v1")
        let store = PushSubscriptionCoordinator(userDefaults: defaults)
        let api = fixture()
        let endpoint = PushRegistrationCenter.relayEndpointURL(deviceTokenHex: "01", sessionKey: "a")
        api.fetchPushSubscriptionHandler = { PushSubscription(endpoint: endpoint, alerts: .init(mention: true)) }
        var rebound: String?
        api.createPushSubscriptionHandler = { alerts, policy in
            rebound = policy
            return PushSubscription(alerts: alerts, policy: policy)
        }
        await store.synchronize([session("a", api)], deviceToken: "01")
        await store.synchronize([session("a", api)], deviceToken: "02")
        #expect(rebound == "followed")
    }

    @Test func rotationRespectsNewerServerRestrictionsOverCachedDefaults() async {
        let store = coordinator()
        let api = fixture()
        let account = session("a", api)
        await store.synchronize([account], deviceToken: "01")
        let restricted = PushSubscription.Alerts(follow: true, followRequest: false)
        api.fetchPushSubscriptionHandler = { PushSubscription(alerts: restricted, policy: "none") }
        var created: PushSubscription?
        api.createPushSubscriptionHandler = { alerts, policy in
            let result = PushSubscription(alerts: alerts, policy: policy)
            created = result
            return result
        }
        await store.synchronize([account], deviceToken: "02")
        #expect(created?.alerts == restricted)
        #expect(created?.policy == "none")
        #expect(store.savingSettings.isEmpty)
    }

    @Test func unchangedUUIDAndDeviceStillRecheckNewCredentials() async {
        let store = coordinator()
        let old = fixture(), new = fixture()
        await store.synchronize([session("a", old)], deviceToken: "01")
        await store.synchronize([session("a", new, token: "new")], deviceToken: "01")
        #expect(old.pushEndpoints.count == 1 && new.pushEndpoints.count == 1)
    }

    @Test func transientRetryIsBoundedAndAuthorizationDoesNotLoop() async {
        let store = coordinator(retryDelays: [.zero, .zero])
        let a = fixture(), b = fixture()
        var counts = [0, 0]
        a.fetchPushSubscriptionHandler = {
            counts[0] += 1
            throw APIError.networkUnavailable
        }
        b.fetchPushSubscriptionHandler = {
            counts[1] += 1
            throw APIError.http(statusCode: 403, data: nil)
        }
        await store.synchronize([session("a", a), session("b", b)], deviceToken: "01")
        #expect(counts == [3, 1])
        #expect(a.pushEndpoints.isEmpty && b.pushEndpoints.isEmpty)
    }

    @Test func openingSettingsDuringFirstBindingWaitsForTheAccountWithoutIssuingAnotherRead() async {
        for fail in [false, true] {
            let store = coordinator()
            let api = fixture()
            let (started, signal) = AsyncStream<Void>.makeStream()
            let (wait, release) = AsyncStream<Void>.makeStream()
            var reads = 0
            api.fetchPushSubscriptionHandler = {
                reads += 1
                if reads == 1 {
                    signal.yield()
                    for await _ in wait { break }
                }
                throw APIError.http(statusCode: 404, data: nil)
            }
            api.createPushSubscriptionHandler = { alerts, policy in
                signal.yield()
                for await _ in wait { break }
                if fail { throw URLError(.notConnectedToInternet) }
                return PushSubscription(alerts: alerts, policy: policy)
            }
            let first = Task { await store.synchronize([session("a", api)], deviceToken: "01") }
            for await _ in started { break }
            await store.refreshSettings(apiClient: api, accountKey: "a")
            #expect(store.awaitingInitialPreferences(for: "a", finishedRead: true))
            #expect(!store.awaitingInitialPreferences(for: "b", finishedRead: true))
            release.yield()
            for await _ in started { break }
            #expect(store.awaitingInitialPreferences(for: "a", finishedRead: true))
            release.finish()
            await first.value
            #expect(!store.awaitingInitialPreferences(for: "a", finishedRead: true))
            #expect(store.hasPreferences(for: "a") == !fail)
            #expect(reads == 1 && api.pushEndpoints.count == 1)
        }
    }

    @Test func rotationDuringCreationWritesLatestEndpointLast() async throws {
        let store = coordinator()
        let api = fixture()
        let sessions = [session("a", api)]
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (wait, release) = AsyncStream<Void>.makeStream()
        api.createPushSubscriptionHandler = { alerts, policy in
            if api.pushEndpoints.count == 1 {
                signal.yield()
                for await _ in wait { break }
            }
            return PushSubscription(alerts: alerts, policy: policy)
        }
        let first = Task { await store.synchronize(sessions, deviceToken: "old") }
        for await _ in started { break }
        let last = Task { await store.synchronize(sessions, deviceToken: "new") }
        release.yield()
        await first.value
        await last.value
        #expect(api.pushEndpoints == ["old", "new"].map {
            PushRegistrationCenter.relayEndpointURL(deviceTokenHex: $0, sessionKey: "a")
        })
        api.createPushSubscriptionHandler = nil
    }

    @Test func removalWaitsForInflightPostAndLeavesAnotherAccountAlone() async {
        let store = coordinator()
        let a = fixture(), b = fixture()
        // Distinct accounts on the same instance cannot share an OAuth token.
        let first = session("a", a), other = session("b", b, token: "other")
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (wait, release) = AsyncStream<Void>.makeStream()
        var order: [String] = []
        a.createPushSubscriptionHandler = { alerts, policy in
            signal.yield()
            for await _ in wait { break }
            order.append("created")
            return PushSubscription(alerts: alerts, policy: policy)
        }
        a.deletePushSubscriptionHandler = { order.append("deleted") }
        b.deletePushSubscriptionHandler = { order.append("deleted b") }
        let pending = Task { await store.synchronize([first, other], deviceToken: "01") }
        for await _ in started { break }
        let cleanup = store.unregister(first)
        release.yield()
        await pending.value
        await cleanup.value
        await store.synchronize([other], deviceToken: "01")
        #expect(order == ["created", "deleted"])
        #expect(b.pushEndpoints.count == 1)
    }
}
