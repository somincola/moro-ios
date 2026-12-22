#if DEBUG
import Combine
import SwiftUI

/// Production composer backed by two isolated in-process Mastodon servers to verify
/// temporary per-post account switching and multi-account drafts without network access.
struct ComposeAccountSwitchingHarnessView: View {
    @StateObject private var fixture = ComposeAccountSwitchFixtureState()
    @StateObject private var coordinator = RootTabCoordinator()
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 12) {
            Text("Global account: @\(fixture.appState.currentAccount?.username ?? "none")")
                .accessibilityIdentifier("accountSwitchFixture.globalAccount")
            Text("Alpha posts: \(fixture.alphaPostCount); Beta posts: \(fixture.betaPostCount)")
                .accessibilityIdentifier("accountSwitchFixture.postCounts")
            Text("Global feed updates: \(fixture.globalFeedUpdates)")
                .accessibilityIdentifier("accountSwitchFixture.feedUpdates")
            Text("Beta reply target: \(fixture.lastBetaReplyToID)")
                .accessibilityIdentifier("accountSwitchFixture.betaReplyTarget")
            Text("Alpha favs: \(fixture.alphaFavouriteCount); Beta favs: \(fixture.betaFavouriteCount)")
                .accessibilityIdentifier("accountSwitchFixture.favCounts")
            Text("Alpha bookmarks: \(fixture.alphaBookmarkCount); Beta bookmarks: \(fixture.betaBookmarkCount)")
                .accessibilityIdentifier("accountSwitchFixture.bookmarkCounts")

            HStack(spacing: 12) {
                Button("Compose") {
                    coordinator.composeContext = ComposeContextWrapper(context: .newPost)
                }
                .accessibilityIdentifier("accountSwitchFixture.open")

                Button("Reply") {
                    coordinator.composeContext = ComposeContextWrapper(context: .reply(to: fixture.sampleStatus))
                }
                .accessibilityIdentifier("accountSwitchFixture.openReply")

                Button(settings.postToolbarLongPressEnabled ? "Long-Press: On" : "Long-Press: Off") {
                    settings.postToolbarLongPressEnabled.toggle()
                }
                .accessibilityIdentifier("accountSwitchFixture.toggleLongPress")
            }

            PostToolbar(
                status: fixture.sampleStatus,
                onReply: {
                    coordinator.composeContext = ComposeContextWrapper(context: .reply(to: fixture.sampleStatus))
                },
                onLongPressReply: {
                    fixture.presentMultiAccountReply { account in
                        coordinator.composeContext = ComposeContextWrapper(
                            context: .reply(to: fixture.sampleStatus),
                            initialPostingSessionID: account.sessionID
                        )
                    }
                },
                onBoost: {},
                onLongPressBoost: {
                    fixture.presentMultiAccount(.boost)
                },
                onLike: {
                    fixture.alphaLocalTapCount += 1
                },
                onLongPressLike: {
                    fixture.presentMultiAccount(.favourite)
                },
                onBookmark: {},
                onLongPressBookmark: {
                    fixture.presentMultiAccount(.bookmark)
                },
                showCounts: true,
                showsMoreButton: false,
                accessibilityIDPrefix: "accountSwitchFixture",
                accessibilityIDSuffix: "post"
            )
            .padding(.horizontal, 16)
        }
        .padding()
        .multiAccountActionSheet(
            actionSurface: fixture.actionSurface,
            service: fixture.crossAccountService
        )
        .onReceive(fixture.actionSurface.$multiAccountActionRequest) { _ in
            fixture.refreshCounts()
        }
        .environment(\.settingsContext, fixture.settingsContext)
        .fullScreenCover(item: $coordinator.composeContext) { wrapper in
            ComposeView(
                context: wrapper.context,
                apiClient: fixture.alphaClient,
                currentUserID: fixture.alphaAccount.id,
                accountSwitching: fixture.accountSwitching,
                initialPostingSessionID: wrapper.initialPostingSessionID,
                draftStore: fixture.draftStore,
                initialDraft: wrapper.draft,
                onDismiss: {
                    fixture.refreshCounts()
                    coordinator.composeContext = nil
                }
            ) { _ in
                fixture.refreshCounts()
            }
            .environmentObject(fixture.appState)
        }
    }
}

@MainActor
private final class ComposeAccountSwitchFixtureState: ObservableObject {
    nonisolated deinit {}

    let appState = AppState()
    let actionSurface = PostActionSurfaceCenter()
    let alphaAccount: Account
    let betaAccount: Account
    let alphaClient: MastodonClient
    let betaClient: MastodonClient
    let draftStore: ComposeDraftStore
    let accountSwitching: ComposeAccountSwitching
    let settingsContext: SettingsContext
    let crossAccountService: CrossAccountPostInteractionService
    let sampleStatus: Status
    private var feedSubscription: AnyCancellable?

    @Published var alphaPostCount = 0
    @Published var betaPostCount = 0
    @Published var alphaFavouriteCount = 0
    @Published var betaFavouriteCount = 0
    @Published var alphaBookmarkCount = 0
    @Published var betaBookmarkCount = 0
    @Published var alphaLocalTapCount = 0
    @Published var lastBetaReplyToID = "none"
    @Published var globalFeedUpdates = 0

    init() {
        let runID = UUID().uuidString.lowercased()
        let alphaHost = "alpha-\(runID).compose-switch.invalid"
        let betaHost = "beta-\(runID).compose-switch.invalid"

        let alpha = Account(
            id: "1",
            username: "alice",
            acct: "alice@\(alphaHost)",
            displayName: "Alice Main",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 10,
            followingCount: 5,
            statusesCount: 20,
            url: "https://\(alphaHost)/@alice",
            source: Account.Source(language: "en", privacy: "public")
        )
        let beta = Account(
            id: "1",
            username: "bob",
            acct: "bob@\(betaHost)",
            displayName: "Bob Alt",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 3,
            followingCount: 2,
            statusesCount: 8,
            url: "https://\(betaHost)/@bob",
            source: Account.Source(language: "ja", privacy: "private")
        )
        self.alphaAccount = alpha
        self.betaAccount = beta
        appState.currentAccount = alpha

        let charlie = Account(
            id: "42",
            username: "charlie",
            acct: "charlie",
            displayName: "Charlie",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 1,
            followingCount: 1,
            statusesCount: 1,
            url: "https://\(alphaHost)/@charlie"
        )
        self.sampleStatus = Status(
            id: "alpha-post-100",
            content: "<p>Hello from Alpha instance</p>",
            createdAt: Date(),
            account: charlie,
            mediaAttachments: [],
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            visibility: "public",
            uri: "https://\(alphaHost)/statuses/alpha-post-100",
            url: URL(string: "https://\(alphaHost)/@charlie/alpha-post-100")
        )

        let alphaClient = ComposeAccountSwitchFixtureProtocol.makeClient(
            host: alphaHost,
            maxCharacters: 2000,
            authorUsername: "alice"
        )
        let betaClient = ComposeAccountSwitchFixtureProtocol.makeClient(
            host: betaHost,
            maxCharacters: 500,
            authorUsername: "bob"
        )
        self.alphaClient = alphaClient
        self.betaClient = betaClient

        let suite = UserDefaults(suiteName: "ui-compose-account-switch-\(runID)")!
        let draftStore = ComposeDraftStore(userDefaults: suite)
        let now = Date()
        _ = draftStore.save(ComposeDraft(
            id: "draft-alpha",
            accountID: alpha.id,
            sessionID: "sess-alpha",
            category: .manual,
            target: ComposeDraftTarget(kind: .newPost),
            payload: ComposeDraftPayload(
                content: "Draft on Alpha",
                contentWarning: "",
                isContentWarningActive: false,
                visibility: .public,
                mediaAttachments: [],
                isPollActive: false,
                pollOptions: ["", ""],
                pollMultiple: false,
                pollExpiresIn: 86_400,
                isSchedulingEnabled: false,
                scheduledAt: nil,
                selectedLanguageCode: "",
                quotePolicyRawValue: ComposeViewModel.QuotePolicy.anyone.rawValue
            ),
            createdAt: now.addingTimeInterval(-120),
            updatedAt: now.addingTimeInterval(-120)
        ))
        _ = draftStore.save(ComposeDraft(
            id: "draft-beta",
            accountID: beta.id,
            sessionID: "sess-beta",
            category: .manual,
            target: ComposeDraftTarget(kind: .newPost),
            payload: ComposeDraftPayload(
                content: "Draft on Beta",
                contentWarning: "",
                isContentWarningActive: false,
                visibility: .followers,
                mediaAttachments: [],
                isPollActive: false,
                pollOptions: ["", ""],
                pollMultiple: false,
                pollExpiresIn: 86_400,
                isSchedulingEnabled: false,
                scheduledAt: nil,
                selectedLanguageCode: "",
                quotePolicyRawValue: ComposeViewModel.QuotePolicy.anyone.rawValue
            ),
            createdAt: now.addingTimeInterval(-60),
            updatedAt: now.addingTimeInterval(-60)
        ))
        self.draftStore = draftStore

        let accounts = [
            ComposePostingAccount(
                sessionID: "sess-alpha",
                account: alpha,
                instanceHost: alphaHost,
                instanceURL: URL(string: "https://\(alphaHost)")
            ),
            ComposePostingAccount(
                sessionID: "sess-beta",
                account: beta,
                instanceHost: betaHost,
                instanceURL: URL(string: "https://\(betaHost)")
            ),
        ]
        self.accountSwitching = ComposeAccountSwitching(
            accounts: accounts,
            globalSessionID: "sess-alpha",
            makeClient: { sessionID in
                switch sessionID {
                case "sess-alpha": return alphaClient
                case "sess-beta": return betaClient
                default: return nil
                }
            },
            onAccountMetadataRefreshed: nil
        )

        let storedSessions = [
            StoredAccountSession(
                id: "sess-alpha",
                account: alpha,
                instanceURLString: "https://\(alphaHost)",
                tokenStorageKey: "fixture-alpha",
                lastUsedAt: now
            ),
            StoredAccountSession(
                id: "sess-beta",
                account: beta,
                instanceURLString: "https://\(betaHost)",
                tokenStorageKey: "fixture-beta",
                lastUsedAt: now.addingTimeInterval(-30)
            ),
        ]
        self.settingsContext = SettingsContext(
            accountSessions: storedSessions,
            activeSessionID: "sess-alpha"
        )
        self.crossAccountService = CrossAccountPostInteractionService(
            makeClient: { session in
                switch session.id {
                case "sess-alpha": return alphaClient
                case "sess-beta": return betaClient
                default: return nil
                }
            },
            notificationSnapshots: nil
        )

        self.feedSubscription = FeedCoordinator.shared.updates.sink { [weak self] update in
            if case .createdPost = update {
                self?.globalFeedUpdates += 1
            }
        }
    }

    func presentMultiAccount(_ action: MultiAccountPostAction) {
        actionSurface.presentMultiAccountAction(
            MultiAccountActionRequest(
                status: sampleStatus,
                action: action
            ) { [weak self] currentlyActed in
                guard let self else { return nil }
                let updated: Status?
                switch action {
                case .favourite:
                    updated = try? await (
                        currentlyActed
                            ? self.alphaClient.unfavouriteStatus(id: self.sampleStatus.id)
                            : self.alphaClient.favouriteStatus(id: self.sampleStatus.id)
                    )
                    self.refreshCounts()
                    return updated?.displayStatus.favourited
                case .boost:
                    updated = try? await (
                        currentlyActed
                            ? self.alphaClient.unreblogStatus(id: self.sampleStatus.id)
                            : self.alphaClient.reblogStatus(id: self.sampleStatus.id)
                    )
                    self.refreshCounts()
                    return updated?.displayStatus.reblogged
                case .bookmark:
                    updated = try? await (
                        currentlyActed
                            ? self.alphaClient.unbookmarkStatus(id: self.sampleStatus.id)
                            : self.alphaClient.bookmarkStatus(id: self.sampleStatus.id)
                    )
                    self.refreshCounts()
                    return updated?.displayStatus.bookmarked
                }
            }
        )
    }

    func presentMultiAccountReply(onSelect: @escaping @MainActor (ComposePostingAccount) -> Void) {
        actionSurface.presentMultiAccountReply(
            MultiAccountReplyRequest(status: sampleStatus, onSelectAccount: onSelect)
        )
    }

    func refreshCounts() {
        alphaPostCount = ComposeAccountSwitchFixtureProtocol.postCount(for: alphaClient)
        betaPostCount = ComposeAccountSwitchFixtureProtocol.postCount(for: betaClient)
        alphaFavouriteCount = ComposeAccountSwitchFixtureProtocol.favouriteCount(for: alphaClient)
        betaFavouriteCount = ComposeAccountSwitchFixtureProtocol.favouriteCount(for: betaClient)
        alphaBookmarkCount = ComposeAccountSwitchFixtureProtocol.bookmarkCount(for: alphaClient)
        betaBookmarkCount = ComposeAccountSwitchFixtureProtocol.bookmarkCount(for: betaClient)
        lastBetaReplyToID = ComposeAccountSwitchFixtureProtocol.lastReplyToID(for: betaClient) ?? "none"
    }
}

private final class ComposeAccountSwitchFixtureProtocol: URLProtocol, @unchecked Sendable {
    private struct HostConfig {
        let maxCharacters: Int
        let authorUsername: String
        var postCount: Int = 0
        var favouriteCount: Int = 0
        var bookmarkCount: Int = 0
        var lastReplyToID: String? = nil
    }

    private static let lock = NSLock()
    private static var hosts: [String: HostConfig] = [:]

    @MainActor static func makeClient(
        host: String,
        maxCharacters: Int,
        authorUsername: String
    ) -> MastodonClient {
        lock.withLock {
            hosts[host] = HostConfig(maxCharacters: maxCharacters, authorUsername: authorUsername)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Self.self]
        return MastodonClient(
            baseURL: URL(string: "https://\(host)")!,
            session: URLSession(configuration: configuration),
            authInterceptor: .staticToken("fixture-token-\(authorUsername)")
        )
    }

    @MainActor static func postCount(for client: MastodonClient) -> Int {
        guard let host = client.instanceURL?.host else { return 0 }
        return lock.withLock { hosts[host]?.postCount ?? 0 }
    }

    @MainActor static func favouriteCount(for client: MastodonClient) -> Int {
        guard let host = client.instanceURL?.host else { return 0 }
        return lock.withLock { hosts[host]?.favouriteCount ?? 0 }
    }

    @MainActor static func bookmarkCount(for client: MastodonClient) -> Int {
        guard let host = client.instanceURL?.host else { return 0 }
        return lock.withLock { hosts[host]?.bookmarkCount ?? 0 }
    }

    @MainActor static func lastReplyToID(for client: MastodonClient) -> String? {
        guard let host = client.instanceURL?.host else { return nil }
        return lock.withLock { hosts[host]?.lastReplyToID }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host else { return }
        let config = Self.lock.withLock { Self.hosts[host] }
        let maxCharacters = config?.maxCharacters ?? 500
        let author = config?.authorUsername ?? "user"

        do {
            let payload: Data
            if url.path == "/api/v1/statuses", request.httpMethod == "POST" {
                let bodyData = request.httpBody ?? request.httpBodyStream.flatMap { stream -> Data? in
                    stream.open()
                    defer { stream.close() }
                    var result = Data()
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let read = stream.read(&buffer, maxLength: buffer.count)
                        if read > 0 { result.append(buffer, count: read) } else { break }
                    }
                    return result
                }
                let postedReplyID = bodyData
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["in_reply_to_id"] as? String
                Self.lock.withLock {
                    Self.hosts[host]?.postCount += 1
                    Self.hosts[host]?.lastReplyToID = postedReplyID
                }
                let status = DirectMessagesFixtureProtocol.status(
                    "posted-\(author)-\(UUID().uuidString)",
                    author: author,
                    content: "<p>Posted</p>"
                )
                payload = try JSONSerialization.data(withJSONObject: status)
            } else if url.path == "/api/v2/search" {
                var resolved = DirectMessagesFixtureProtocol.status(
                    "beta-resolved-101",
                    author: "charlie",
                    content: "<p>Hello from Alpha instance</p>"
                )
                resolved["favourited"] = false
                resolved["reblogged"] = false
                resolved["bookmarked"] = false
                resolved["visibility"] = "public"
                resolved["url"] = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "q" })?.value
                payload = try JSONSerialization.data(withJSONObject: [
                    "accounts": [],
                    "statuses": [resolved],
                    "hashtags": [],
                ])
            } else if url.path.hasSuffix("/favourite"), request.httpMethod == "POST" {
                let statusID = url.pathComponents.dropLast().last ?? "beta-resolved-101"
                Self.lock.withLock {
                    Self.hosts[host]?.favouriteCount += 1
                }
                var updated = DirectMessagesFixtureProtocol.status(
                    statusID,
                    author: "charlie",
                    content: "<p>Hello from Alpha instance</p>"
                )
                updated["favourited"] = true
                updated["favourites_count"] = 1
                updated["visibility"] = "public"
                payload = try JSONSerialization.data(withJSONObject: updated)
            } else if url.path.hasSuffix("/unfavourite"), request.httpMethod == "POST" {
                let statusID = url.pathComponents.dropLast().last ?? "beta-resolved-101"
                var updated = DirectMessagesFixtureProtocol.status(
                    statusID,
                    author: "charlie",
                    content: "<p>Hello from Alpha instance</p>"
                )
                updated["favourited"] = false
                updated["favourites_count"] = 0
                updated["visibility"] = "public"
                payload = try JSONSerialization.data(withJSONObject: updated)
            } else if url.path.hasSuffix("/bookmark"), request.httpMethod == "POST" {
                let statusID = url.pathComponents.dropLast().last ?? "beta-resolved-101"
                Self.lock.withLock {
                    Self.hosts[host]?.bookmarkCount += 1
                }
                var updated = DirectMessagesFixtureProtocol.status(
                    statusID,
                    author: "charlie",
                    content: "<p>Hello from Alpha instance</p>"
                )
                updated["bookmarked"] = true
                updated["visibility"] = "public"
                payload = try JSONSerialization.data(withJSONObject: updated)
            } else if url.path.hasSuffix("/unbookmark"), request.httpMethod == "POST" {
                let statusID = url.pathComponents.dropLast().last ?? "beta-resolved-101"
                var updated = DirectMessagesFixtureProtocol.status(
                    statusID,
                    author: "charlie",
                    content: "<p>Hello from Alpha instance</p>"
                )
                updated["bookmarked"] = false
                updated["visibility"] = "public"
                payload = try JSONSerialization.data(withJSONObject: updated)
            } else if url.path.contains("/instance") {
                payload = try JSONSerialization.data(withJSONObject: [
                    "uri": host,
                    "domain": host,
                    "title": host,
                    "description": "",
                    "version": "4.5.0",
                    "configuration": ["statuses": ["max_characters": maxCharacters, "max_media_attachments": 4]],
                ])
            } else if url.path.contains("verify_credentials") {
                payload = try JSONSerialization.data(withJSONObject: [
                    "id": "1",
                    "username": author,
                    "acct": "\(author)@\(host)",
                    "display_name": author == "bob" ? "Bob Alt" : "Alice Main",
                    "note": "",
                    "avatar": "",
                    "avatar_static": "",
                    "header": "",
                    "header_static": "",
                    "followers_count": 3,
                    "following_count": 2,
                    "statuses_count": 8,
                    "locked": false,
                    "bot": false,
                    "fields": [],
                    "emojis": [],
                    "source": [
                        "privacy": author == "bob" ? "private" : "public",
                        "language": author == "bob" ? "ja" : "en",
                    ],
                ])
            } else {
                payload = Data("[]".utf8)
            }

            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: payload)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}
#endif
