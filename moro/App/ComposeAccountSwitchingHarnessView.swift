#if DEBUG
import Combine
import SwiftUI

/// Production composer backed by two isolated in-process Mastodon servers to verify
/// temporary per-post account switching and multi-account drafts without network access.
struct ComposeAccountSwitchingHarnessView: View {
    @StateObject private var fixture = ComposeAccountSwitchFixtureState()
    @StateObject private var coordinator = RootTabCoordinator()

    var body: some View {
        VStack(spacing: 12) {
            Text("Global account: @\(fixture.appState.currentAccount?.username ?? "none")")
                .accessibilityIdentifier("accountSwitchFixture.globalAccount")
            Text("Alpha posts: \(fixture.alphaPostCount); Beta posts: \(fixture.betaPostCount)")
                .accessibilityIdentifier("accountSwitchFixture.postCounts")
            Text("Global feed updates: \(fixture.globalFeedUpdates)")
                .accessibilityIdentifier("accountSwitchFixture.feedUpdates")
            Button("Compose") {
                coordinator.composeContext = ComposeContextWrapper(context: .newPost)
            }
            .accessibilityIdentifier("accountSwitchFixture.open")
        }
        .padding()
        .fullScreenCover(item: $coordinator.composeContext) { wrapper in
            ComposeView(
                context: wrapper.context,
                apiClient: fixture.alphaClient,
                currentUserID: fixture.alphaAccount.id,
                accountSwitching: fixture.accountSwitching,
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
    let alphaAccount: Account
    let betaAccount: Account
    let alphaClient: MastodonClient
    let betaClient: MastodonClient
    let draftStore: ComposeDraftStore
    let accountSwitching: ComposeAccountSwitching
    private var feedSubscription: AnyCancellable?

    @Published var alphaPostCount = 0
    @Published var betaPostCount = 0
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

        self.feedSubscription = FeedCoordinator.shared.updates.sink { [weak self] update in
            if case .createdPost = update {
                self?.globalFeedUpdates += 1
            }
        }
    }

    func refreshCounts() {
        alphaPostCount = ComposeAccountSwitchFixtureProtocol.postCount(for: alphaClient)
        betaPostCount = ComposeAccountSwitchFixtureProtocol.postCount(for: betaClient)
    }
}

private final class ComposeAccountSwitchFixtureProtocol: URLProtocol, @unchecked Sendable {
    private struct HostConfig {
        let maxCharacters: Int
        let authorUsername: String
        var postCount: Int = 0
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
                Self.lock.withLock {
                    Self.hosts[host]?.postCount += 1
                }
                let status = DirectMessagesFixtureProtocol.status(
                    "posted-\(author)-\(UUID().uuidString)",
                    author: author,
                    content: "<p>Posted</p>"
                )
                payload = try JSONSerialization.data(withJSONObject: status)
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
