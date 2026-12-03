import Foundation
import Testing
@testable import moro

@Suite(.serialized) @MainActor
struct Moro17ExtensionsTests {
    private func makeAccount(id: String = "u1") -> Account {
        Account(
            id: id,
            username: "alice",
            acct: "alice@example.social",
            displayName: "Alice",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 10,
            followingCount: 5,
            statusesCount: 20
        )
    }

    private func makeRelationship(
        id: String = "u1",
        muting: Bool = false,
        mutingNotifications: Bool = false,
        note: String? = nil
    ) -> Relationship {
        Relationship(
            id: id,
            following: true,
            showingReblogs: true,
            followedBy: false,
            blocking: false,
            blockedBy: false,
            muting: muting,
            mutingNotifications: mutingNotifications,
            requested: false,
            domainBlocking: false,
            endorsed: false,
            notifying: false,
            note: note
        )
    }

    // MARK: - Exclusive Lists

    @Test func createAndUpdateListForwardExclusiveFlag() async {
        let api = MockMastodonAPI()
        var capturedCreate: (String, MastodonList.RepliesPolicy?, Bool?)?
        var capturedUpdate: (String, String, MastodonList.RepliesPolicy?, Bool?)?

        api.fetchListsHandler = { [] }
        api.createListExclusiveHandler = { title, policy, exclusive in
            capturedCreate = (title, policy, exclusive)
            return MastodonList(id: "ex-1", title: title, repliesPolicy: policy, exclusive: exclusive)
        }
        api.updateListHandler = { id, title, policy, exclusive in
            capturedUpdate = (id, title, policy, exclusive)
            return MastodonList(id: id, title: title, repliesPolicy: policy, exclusive: exclusive)
        }

        let model = ListsViewModel(apiClient: api)
        await model.loadInitial()

        let created = await model.createList(title: "News", repliesPolicy: .none, exclusive: true)
        #expect(created?.exclusive == true)
        #expect(capturedCreate?.0 == "News")
        #expect(capturedCreate?.1 == .none)
        #expect(capturedCreate?.2 == true)

        let updated = await model.updateList(created!, title: "News Daily", repliesPolicy: .list, exclusive: false)
        #expect(updated)
        #expect(capturedUpdate?.0 == "ex-1")
        #expect(capturedUpdate?.1 == "News Daily")
        #expect(capturedUpdate?.2 == .list)
        #expect(capturedUpdate?.3 == false)
        #expect(model.lists.first?.exclusive == false)
    }

    // MARK: - Account Note

    @Test func profileViewModelSavesAndClearsPersonalNote() async {
        let api = MockMastodonAPI()
        let account = makeAccount(id: "u42")
        var sentComments: [String] = []

        api.setAccountNoteHandler = { id, comment in
            #expect(id == "u42")
            sentComments.append(comment)
            return self.makeRelationship(id: id, note: comment)
        }

        let viewModel = ProfileViewModel(apiClient: api, accountID: "u42")
        viewModel.account = account

        let saved = await viewModel.saveNote("  Met at FOSDEM  ")
        #expect(saved)
        #expect(sentComments == ["Met at FOSDEM"])
        #expect(viewModel.relationship?.note == "Met at FOSDEM")

        let cleared = await viewModel.saveNote("   ")
        #expect(cleared)
        #expect(sentComments == ["Met at FOSDEM", ""])
        #expect(viewModel.relationship?.note == "")
    }

    @Test func profileViewModelNoteFailureReturnsFalseAndPreservesPreviousNote() async {
        let api = MockMastodonAPI()
        let account = makeAccount(id: "u42")
        api.setAccountNoteHandler = { _, _ in throw MockMastodonAPI.MockError.forcedFailure }

        let viewModel = ProfileViewModel(apiClient: api, accountID: "u42")
        viewModel.account = account
        viewModel.relationship = makeRelationship(id: "u42", note: "Existing note")

        let saved = await viewModel.saveNote("New note")
        #expect(!saved)
        #expect(viewModel.relationship?.note == "Existing note")
    }

    // MARK: - Timed Mute

    @Test func profileViewModelSendsMuteDurationAndNotificationsAndUnmutes() async {
        let api = MockMastodonAPI()
        let account = makeAccount(id: "u99")
        var capturedMute: (id: String, notifications: Bool, duration: Int)?
        var unmutedIDs: [String] = []

        api.muteAccountTimedHandler = { id, notifications, duration in
            capturedMute = (id, notifications, duration)
            return self.makeRelationship(id: id, muting: true, mutingNotifications: notifications)
        }
        api.unmuteAccountHandler = { id in
            unmutedIDs.append(id)
            return self.makeRelationship(id: id, muting: false, mutingNotifications: false)
        }

        let viewModel = ProfileViewModel(apiClient: api, accountID: "u99")
        viewModel.account = account

        let muted = await viewModel.mute(notifications: false, duration: MuteDuration.sixHours.rawValue)
        #expect(muted)
        #expect(capturedMute?.id == "u99")
        #expect(capturedMute?.notifications == false)
        #expect(capturedMute?.duration == 21_600)
        #expect(viewModel.relationship?.muting == true)
        #expect(viewModel.relationship?.mutingNotifications == false)

        let unmuted = await viewModel.unmute()
        #expect(unmuted)
        #expect(unmutedIDs == ["u99"])
        #expect(viewModel.relationship?.muting == false)
    }

    @Test func mastodonClientSerializesExclusiveNoteAndTimedMutePayloads() async throws {
        Moro17WireProtocol.reset()
        let client = Moro17WireProtocol.makeClient()

        _ = try await client.createList(title: "Tech", repliesPolicy: .list, exclusive: true)
        _ = try await client.setAccountNote(id: "7", comment: "Swift friend")
        _ = try await client.muteAccount(id: "7", notifications: false, duration: 86_400)

        let requests = Moro17WireProtocol.recordedRequests
        #expect(requests.count == 3)

        #expect(requests[0].url?.path == "/api/v1/lists")
        #expect(requests[0].httpMethod == "POST")
        let listBody = try #require(requests[0].bodyJSON)
        #expect(listBody["title"] as? String == "Tech")
        #expect(listBody["replies_policy"] as? String == "list")
        #expect(listBody["exclusive"] as? Bool == true)

        #expect(requests[1].url?.path == "/api/v1/accounts/7/note")
        #expect(requests[1].httpMethod == "POST")
        let noteBody = try #require(requests[1].bodyJSON)
        #expect(noteBody["comment"] as? String == "Swift friend")

        #expect(requests[2].url?.path == "/api/v1/accounts/7/mute")
        #expect(requests[2].httpMethod == "POST")
        let muteBody = try #require(requests[2].bodyJSON)
        #expect(muteBody["notifications"] as? Bool == false)
        #expect(muteBody["duration"] as? Int == 86_400)
    }
}

// MARK: - Wire Verification Protocol

private final class Moro17WireProtocol: URLProtocol, @unchecked Sendable {
    struct Recorded {
        let url: URL?
        let httpMethod: String?
        let bodyData: Data?

        var bodyJSON: [String: Any]? {
            guard let bodyData else { return nil }
            return (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any]
        }
    }

    private static let lock = NSLock()
    private static var recorded: [Recorded] = []
    static var recordedRequests: [Recorded] { lock.withLock { recorded } }

    static func reset() {
        lock.withLock { recorded = [] }
    }

    @MainActor static func makeClient() -> MastodonClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Self.self]
        return MastodonClient(
            baseURL: URL(string: "https://moro17-fixture.invalid")!,
            session: URLSession(configuration: config),
            authInterceptor: AuthInterceptor(tokenProvider: WireTokenProvider())
        )
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let bodyData = request.httpBody ?? request.httpBodyStream.flatMap(Self.readStream)
        Self.lock.withLock {
            Self.recorded.append(Recorded(url: request.url, httpMethod: request.httpMethod, bodyData: bodyData))
        }

        let payload: Data
        if request.url?.path == "/api/v1/lists" {
            payload = Data(#"{"id":"list-1","title":"Tech","replies_policy":"list","exclusive":true}"#.utf8)
        } else {
            payload = Data(
                #"{"id":"7","following":true,"showing_reblogs":true,"followed_by":false,"blocking":false,"blocked_by":false,"muting":true,"muting_notifications":false,"requested":false,"domain_blocking":false,"endorsed":false,"notifying":false,"note":"Swift friend"}"#
                    .utf8
            )
        }

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readStream(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 { data.append(buffer, count: count) } else { break }
        }
        return data
    }
}

private final class WireTokenProvider: AuthTokenProvider {
    var authToken: String? { "moro17-token" }
}
