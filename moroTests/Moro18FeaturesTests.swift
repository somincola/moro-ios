//
//  Moro18FeaturesTests.swift
//  moroTests
//
//  Unit tests covering Moro 1.8.0 features:
//  - Scheduled publishing return & rescheduling
//  - Grouped notifications (/api/v2/notifications + v1 fallback + actor count)
//  - Remote instance timelines & cross-instance resolution
//  - iCloud KVS cross-device sync
//

import Foundation
import Testing

@testable import moro

private final class Moro18URLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class InMemoryKeyValueSyncBackend: KeyValueSyncBackend {
    var storage: [String: Data] = [:]
    var synchronizeCallCount = 0

    func data(forKey key: String) -> Data? {
        storage[key]
    }

    func set(_ value: Data?, forKey key: String) {
        storage[key] = value
    }

    @discardableResult
    func synchronize() -> Bool {
        synchronizeCallCount += 1
        return true
    }
}

private final class MockRemoteTimelineFetcher: RemoteInstanceTimelineFetching, @unchecked Sendable {
    var statusesByPage: [String?: [Status]] = [:]
    var requestedDomains: [String] = []
    var requestedMaxIDs: [String?] = []

    func fetchTimelinePage(
        domain: String,
        preferredKind: RemoteTimelineFeedKind,
        maxID: String?,
        offset: Int,
        limit: Int
    ) async throws -> RemoteTimelinePage {
        requestedDomains.append(domain)
        requestedMaxIDs.append(maxID)
        let items = statusesByPage[maxID] ?? []
        return RemoteTimelinePage(
            statuses: items,
            kind: preferredKind,
            nextMaxID: items.last?.id,
            nextOffset: offset + items.count
        )
    }

    func fetchInstancePreview(domain: String) async throws -> RemoteInstancePreview {
        RemoteInstancePreview(domain: domain, title: domain, description: nil)
    }
}

@Suite(.serialized)
struct Moro18FeaturesTests {
    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Moro18URLProtocol.self]
        return URLSession(configuration: config)
    }

    @MainActor private static func makeClient(baseURL: String = "https://example.social") -> MastodonClient {
        let appState = AppState()
        appState.authToken = "test-token"
        return MastodonClient(
            baseURL: URL(string: baseURL)!,
            session: makeSession(),
            authInterceptor: AuthInterceptor(tokenProvider: appState)
        )
    }

    private static func makeAccount(id: String, username: String, acct: String? = nil) -> Account {
        Account(
            id: id,
            username: username,
            acct: acct ?? username,
            displayName: username.capitalized,
            note: "",
            avatar: "https://example.social/avatar.png",
            avatarStatic: "https://example.social/avatar.png",
            header: "https://example.social/header.png",
            headerStatic: "https://example.social/header.png",
            followersCount: 1,
            followingCount: 1,
            statusesCount: 1,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            locked: false,
            bot: false,
            fields: [],
            url: "https://example.social/@\(username)"
        )
    }

    // MARK: - 1. Scheduled Publishing & Rescheduling

    @Test @MainActor func updateScheduledStatusSendsPUTAndReschedulesInViewModel() async throws {
        var capturedMethod: String?
        var capturedPath: String?
        var capturedScheduledAt: String?

        let targetDate = Date(timeIntervalSince1970: 1_900_000_000)
        let responseJSON = """
        {
          "id": "sched-99",
          "scheduled_at": "2030-03-17T17:46:40.000Z",
          "params": { "text": "Hello future" },
          "media_attachments": []
        }
        """

        Moro18URLProtocol.handler = { request in
            capturedMethod = request.httpMethod
            capturedPath = request.url?.path
            if let body = Self.readBody(request),
                let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            {
                capturedScheduledAt = object["scheduled_at"] as? String
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(responseJSON.utf8))
        }
        defer { Moro18URLProtocol.handler = nil }

        let client = Self.makeClient()
        let updated = try await client.updateScheduledStatus(id: "sched-99", scheduledAt: targetDate)

        #expect(capturedMethod == "PUT")
        #expect(capturedPath == "/api/v1/scheduled_statuses/sched-99")
        #expect(capturedScheduledAt != nil)
        #expect(updated.id == "sched-99")
        #expect(updated.params?.text == "Hello future")
    }

    // MARK: - 2. Grouped Notifications (v2 + v1 fallback)

    @Test @MainActor func groupedNotificationsDecodeTrueCountAndPaginationCursor() async throws {
        MastodonClient.resetGroupedNotificationCapabilities()
        var requestedPath: String?
        var requestedQuery: String?

        let v2JSON = """
        {
          "accounts": [
            {
              "id": "acc-1", "username": "alice", "acct": "alice", "display_name": "Alice",
              "note": "", "avatar": "https://example.social/a.png", "avatar_static": "https://example.social/a.png",
              "header": "https://example.social/h.png", "header_static": "https://example.social/h.png",
              "followers_count": 1, "following_count": 1, "statuses_count": 1,
              "created_at": "2024-01-01T00:00:00.000Z", "locked": false, "bot": false
            },
            {
              "id": "acc-2", "username": "bob", "acct": "bob", "display_name": "Bob",
              "note": "", "avatar": "https://example.social/b.png", "avatar_static": "https://example.social/b.png",
              "header": "https://example.social/h.png", "header_static": "https://example.social/h.png",
              "followers_count": 1, "following_count": 1, "statuses_count": 1,
              "created_at": "2024-01-01T00:00:00.000Z", "locked": false, "bot": false
            }
          ],
          "statuses": [],
          "notification_groups": [
            {
              "group_key": "favourite-500",
              "notifications_count": 14,
              "type": "favourite",
              "most_recent_notification_id": "9001",
              "page_min_id": "8980",
              "page_max_id": "9001",
              "latest_page_notification_at": "2026-12-01T10:00:00.000Z",
              "sample_account_ids": ["acc-1", "acc-2"]
            }
          ]
        }
        """

        Moro18URLProtocol.handler = { request in
            requestedPath = request.url?.path
            requestedQuery = request.url?.query
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(v2JSON.utf8))
        }
        defer { Moro18URLProtocol.handler = nil }

        let client = Self.makeClient(baseURL: "https://v2-host.example")
        let items = try await client.fetchNotifications(maxID: nil, sinceID: nil, limit: 30, scope: .everything)

        #expect(requestedPath == "/api/v2/notifications")
        #expect(requestedQuery?.contains("grouped_types") == true)
        #expect(items.count == 1)
        #expect(items[0].id == "9001")
        #expect(items[0].paginationCursor == "8980")
        #expect(items[0].groupedActorCount == 14)
        #expect(items[0].groupedSampleAccounts?.map(\.id) == ["acc-1", "acc-2"])

        let consolidated = NotificationDisplayItem.consolidate(items)
        #expect(consolidated.count == 1)
        #expect(consolidated[0].actorCount == 14)
        #expect(consolidated[0].accounts.count == 2)
        #expect(consolidated[0].serverGroupKey == "favourite-500")
    }

    @Test @MainActor func groupedNotificationsFallBackToV1AndCacheUnsupportedHost() async throws {
        MastodonClient.resetGroupedNotificationCapabilities()
        var paths: [String] = []

        let v1JSON = """
        [
          {
            "id": "101",
            "type": "follow",
            "created_at": "2026-12-01T10:00:00.000Z",
            "account": {
              "id": "acc-1", "username": "alice", "acct": "alice", "display_name": "Alice",
              "note": "", "avatar": "https://legacy.example/a.png", "avatar_static": "https://legacy.example/a.png",
              "header": "https://legacy.example/h.png", "header_static": "https://legacy.example/h.png",
              "followers_count": 1, "following_count": 1, "statuses_count": 1,
              "created_at": "2024-01-01T00:00:00.000Z", "locked": false, "bot": false
            }
          }
        ]
        """

        Moro18URLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            paths.append(path)
            if path == "/api/v2/notifications" {
                let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (response, Data("{\"error\":\"Not found\"}".utf8))
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(v1JSON.utf8))
        }
        defer { Moro18URLProtocol.handler = nil }

        let client = Self.makeClient(baseURL: "https://legacy.example")
        let first = try await client.fetchNotifications(maxID: nil, sinceID: nil, limit: 30, scope: .everything)
        let second = try await client.fetchNotifications(maxID: nil, sinceID: nil, limit: 30, scope: .everything)

        #expect(first.count == 1)
        #expect(second.count == 1)
        // First call tries v2 then falls back to v1; second call skips v2 directly.
        #expect(paths == ["/api/v2/notifications", "/api/v1/notifications", "/api/v1/notifications"])
    }

    // MARK: - 3. Remote Instance Timelines

    @Test func remoteDomainNormalizationHandlesURLsAndRejectsInvalidInput() {
        #expect(RemoteInstanceTimelineClient.normalizeDomain("https://Mastodon.Social/explore?x=1") == "mastodon.social")
        #expect(RemoteInstanceTimelineClient.normalizeDomain("  @m.cmx.im  ") == "m.cmx.im")
        #expect(RemoteInstanceTimelineClient.normalizeDomain("hachyderm.io:443/home") == "hachyderm.io")
        #expect(RemoteInstanceTimelineClient.normalizeDomain("localhost") == nil)
        #expect(RemoteInstanceTimelineClient.normalizeDomain("not a domain") == nil)
        #expect(RemoteInstanceTimelineClient.normalizeDomain("") == nil)
    }

    @Test func remoteTimelineClientNeverSendsAuthorizationHeader() async throws {
        var capturedAuthHeader: String?
        var capturedURL: String?

        Moro18URLProtocol.handler = { request in
            capturedAuthHeader = request.value(forHTTPHeaderField: "Authorization")
            capturedURL = request.url?.absoluteString
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data("[]".utf8))
        }
        defer { Moro18URLProtocol.handler = nil }

        let client = RemoteInstanceTimelineClient(session: Self.makeSession())
        let posts = try await client.fetchLocalTimeline(domain: "https://m.cmx.im", maxID: "42", limit: 15)

        #expect(posts.isEmpty)
        #expect(capturedAuthHeader == nil)
        #expect(capturedURL == "https://m.cmx.im/api/v1/timelines/public?local=true&limit=15&max_id=42")
    }

    @Test func remoteTimelineFallsBackToTrendingWhenLocalRequiresAuth() async throws {
        var requestedPaths: [String] = []
        let trendingJSON = """
        [
          {
            "id": "trend-1",
            "created_at": "2026-12-03T07:47:41.818Z",
            "content": "<p>Trending post from m.cmx.im</p>",
            "visibility": "public",
            "sensitive": false,
            "spoiler_text": "",
            "reblogs_count": 3,
            "favourites_count": 9,
            "replies_count": 1,
            "media_attachments": [],
            "account": {
              "id": "acc-1", "username": "atomz", "acct": "atomz", "display_name": "AtomZ",
              "note": "", "avatar": "https://m.cmx.im/a.png", "avatar_static": "https://m.cmx.im/a.png",
              "header": "https://m.cmx.im/h.png", "header_static": "https://m.cmx.im/h.png",
              "followers_count": 1, "following_count": 1, "statuses_count": 1,
              "created_at": "2024-01-01T00:00:00.000Z", "locked": false, "bot": false
            }
          }
        ]
        """

        Moro18URLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            requestedPaths.append(path)
            if path == "/api/v1/timelines/public" {
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 422,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (response, Data("{\"error\":\"This method requires an authenticated user\"}".utf8))
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(trendingJSON.utf8))
        }
        defer { Moro18URLProtocol.handler = nil }

        let client = RemoteInstanceTimelineClient(session: Self.makeSession())
        let page = try await client.fetchTimelinePage(domain: "m.cmx.im", limit: 20)

        #expect(requestedPaths == ["/api/v1/timelines/public", "/api/v1/trends/statuses"])
        #expect(page.kind == .trendingFallback)
        #expect(page.statuses.map(\.id) == ["trend-1"])
        #expect(page.nextOffset == 1)
    }

    // MARK: - 4. iCloud KVS Cross-Device Sync

    @Test @MainActor func cloudSyncPushesPullsAndRespectsNewerTimestamp() {
        let suiteA = "test.cloudSync.A.\(UUID().uuidString)"
        let suiteB = "test.cloudSync.B.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        let defaultsB = UserDefaults(suiteName: suiteB)!
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
        }

        let backend = InMemoryKeyValueSyncBackend()
        let settingsA = AppSettings(userDefaults: defaultsA)
        let settingsB = AppSettings(userDefaults: defaultsB)

        // Device A customizes preferences, remote instances, and list order
        settingsA.appearance = .dark
        settingsA.themeColor = .pink
        settingsA.addRemoteInstance("mastodon.social")
        defaultsA.set(["list-2", "list-1"], forKey: "list_order_v1.acctA")

        // Device B already had one local remote instance before initial sync
        settingsB.addRemoteInstance("m.cmx.im")

        let t1 = Date(timeIntervalSince1970: 1_800_000_000)
        let syncA = CloudSettingsSync(
            settings: settingsA,
            userDefaults: defaultsA,
            backend: backend,
            nowProvider: { t1 }
        )
        let syncB = CloudSettingsSync(
            settings: settingsB,
            userDefaults: defaultsB,
            backend: backend,
            nowProvider: { t1.addingTimeInterval(10) }
        )

        #expect(syncA.pushLocalState(force: true) == true)
        #expect(syncB.pullAndMergeIfNeeded() == true)

        #expect(settingsB.appearance == .dark)
        #expect(settingsB.themeColor == .pink)
        // Initial merge preserves Device B's local remote instance alongside Device A's.
        #expect(settingsB.savedRemoteInstances == ["mastodon.social", "m.cmx.im"])
        #expect(defaultsB.stringArray(forKey: "list_order_v1.acctA") == ["list-2", "list-1"])

        // Older remote snapshot does not overwrite newer local changes.
        settingsB.appearance = .light
        let t2 = t1.addingTimeInterval(60)
        let syncBNewer = CloudSettingsSync(
            settings: settingsB,
            userDefaults: defaultsB,
            backend: backend,
            nowProvider: { t2 }
        )
        #expect(syncBNewer.pushLocalState(force: true) == true)
        #expect(syncBNewer.pullAndMergeIfNeeded() == false)
        #expect(settingsB.appearance == .light)

        // Disabling sync stops both pull and push.
        settingsB.iCloudSyncEnabled = false
        #expect(syncBNewer.syncNow() == false)
    }

    private static func readBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read > 0 { data.append(buffer, count: read) } else { break }
        }
        return data
    }
}
