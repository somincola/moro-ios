#if DEBUG
import Combine
import SwiftUI

/// Hosts the production `ComposeSessionCoordinator`, `ComposeOverlayHost`, `ComposeView`,
/// `ComposeInlineDockView`, `ComposeMinimizedPillView`, and `StatusDetailView` with two
/// in-process Mastodon accounts so UI tests can verify the 3-state continuous composer
/// (`minimizedPill` <-> `inlineDock` <-> `fullSheet`) without network access.
struct ComposeMinimizeHarnessView: View {
    @StateObject private var fixture = ComposeMinimizeFixtureState()
    @StateObject private var tabCoordinator = RootTabCoordinator()
    @StateObject private var composeCoordinator = ComposeSessionCoordinator()
    @State private var path: [String] = []
    @Environment(\.moroTheme) private var theme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isShowingDetail: Bool {
        path.last == "detail"
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            NavigationStack(path: $path) {
                hubView
                    .navigationDestination(for: String.self) { dest in
                        if dest == "detail" {
                            StatusDetailView(
                                status: fixture.statusA,
                                apiClient: fixture.alphaClient
                            )
                            .onAppear { tabCoordinator.setIsAtRoot(false, for: .home) }
                            .onDisappear { tabCoordinator.setIsAtRoot(true, for: .home) }
                        }
                    }
            }

            if !isShowingDetail {
                mockTabBar
            }

            ComposeOverlayHost(
                composeCoordinator: composeCoordinator,
                tabCoordinator: tabCoordinator,
                fallbackAccount: fixture.alphaAccount,
                onAfterSheetDismiss: {}
            )
            .zIndex(40)
        }
        .ignoresSafeArea(.container)
        .environmentObject(fixture.appState)
        .environment(\.settingsContext, fixture.settingsContext(tab: tabCoordinator, compose: composeCoordinator))
        .environment(\.composeSessionCoordinator, composeCoordinator)
        .background {
            Color.clear
                .sheet(
                    item: $composeCoordinator.presentedSheetSession,
                    onDismiss: { composeCoordinator.handleSheetDismissed() }
                ) { session in
                    ComposeView(
                        session: session,
                        onMinimize: { composeCoordinator.minimize() },
                        onSwitchToInline: ComposeInlineLayoutPolicy.supportsInlineDock(
                            verticalSizeClass: verticalSizeClass,
                            dynamicTypeSize: dynamicTypeSize
                        ) ? { composeCoordinator.switchToInlineDock() } : nil,
                        onFinishDismiss: { finished, discardDraft in
                            composeCoordinator.finishSession(finished, discardDraft: discardDraft)
                            fixture.refreshCounts()
                        }
                    )
                    .environmentObject(fixture.appState)
                    .moroNavigationSheetSurface(detents: [.large])
                    .onAppear { composeCoordinator.sheetDidAppear(session) }
                }
        }
        .onChange(of: composeCoordinator.presentedSheetSession?.id) { previous, current in
            guard previous != nil, current == nil, !composeCoordinator.hasActiveSession,
                  ProcessInfo.processInfo.arguments.contains("UITEST_COMPOSE_REPLY_DURING_DISMISSAL")
            else { return }
            composeCoordinator.open(.init(wrapper: .init(context: .reply(to: fixture.statusB))))
        }
        .onChange(of: verticalSizeClass) { _, _ in configureCoordinator() }
        .onChange(of: dynamicTypeSize) { _, _ in configureCoordinator() }
        .task {
            // Setting the active user also publishes account preferences to AppSettings.
            fixture.appState.currentAccount = fixture.alphaAccount
            tabCoordinator.tabBarHeight = 74
            tabCoordinator.tabBarTopFromBottomEdge = 82
            configureCoordinator()
            if ProcessInfo.processInfo.arguments.contains("UITEST_COMPOSE_MINIMIZE_START_DETAIL") {
                path = ["detail"]
                tabCoordinator.setIsAtRoot(false, for: .home)
            }
        }
    }

    private var hubView: some View {
        VStack(spacing: 16) {
            Text("Alpha posts: \(fixture.alphaPostCount); Beta posts: \(fixture.betaPostCount)")
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityIdentifier("minimizeFixture.postCounts")

            Button("New Post") {
                configureCoordinator()
                composeCoordinator.open(
                    ComposeLaunchRequest(
                        wrapper: ComposeContextWrapper(context: .newPost),
                        onPublish: { _ in fixture.refreshCounts() }
                    )
                )
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("minimizeFixture.newPost")

            Button("Reply A") {
                configureCoordinator()
                composeCoordinator.open(
                    ComposeLaunchRequest(
                        wrapper: ComposeContextWrapper(context: .reply(to: fixture.statusA)),
                        onPublish: { _ in fixture.refreshCounts() }
                    )
                )
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("minimizeFixture.replyA")

            Button("Reply B") {
                configureCoordinator()
                composeCoordinator.open(
                    ComposeLaunchRequest(
                        wrapper: ComposeContextWrapper(context: .reply(to: fixture.statusB)),
                        onPublish: { _ in fixture.refreshCounts() }
                    )
                )
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("minimizeFixture.replyB")

            if ProcessInfo.processInfo.arguments.contains("UITEST_COMPOSE_SWITCH_WHILE_EDITING") {
                Button("Change Account") {
                    if !composeCoordinator.hasActiveSession {
                        composeCoordinator.open(.init(
                            wrapper: .init(context: .edit(status: fixture.statusA)),
                            preferredMode: .inlineDock
                        ))
                        composeCoordinator.minimize()
                    }
                    composeCoordinator.confirmBeforeAccountChange {}
                }
                .accessibilityIdentifier("minimizeFixture.changeAccount")
            }

            Button("Open Detail") {
                path = ["detail"]
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("minimizeFixture.openDetail")

            Spacer()
        }
        .padding(.top, 24)
        .padding(.horizontal, 20)
        .navigationTitle("Compose Harness")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var mockTabBar: some View {
        HStack {
            Spacer()
            Image(systemName: "house.fill")
            Spacer()
            Image(systemName: "magnifyingglass")
            Spacer()
            Image(systemName: "bell")
            Spacer()
            Image(systemName: "person")
            Spacer()
        }
        .foregroundStyle(theme.colors.textSecondary)
        .frame(height: 52)
        .frame(maxWidth: .infinity)
        .background(theme.colors.surfaceElevated, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.colors.borderSubtle, lineWidth: 0.5))
        .padding(.horizontal, 24)
        .padding(.bottom, 22)
        .allowsHitTesting(false)
    }

    private func configureCoordinator() {
        tabCoordinator.composeSessionCoordinator = composeCoordinator
        let allowInline = ComposeInlineLayoutPolicy.supportsInlineDock(
            verticalSizeClass: verticalSizeClass,
            dynamicTypeSize: dynamicTypeSize
        )
        let state = fixture
        composeCoordinator.configure(
            dismissOverlyingRootSheet: { $0() },
            inlineDockAllowed: { allowInline },
            sessionFactory: { request in
                ComposeLiveSession(
                    context: request.wrapper.context,
                    apiClient: state.alphaClient,
                    currentUserID: state.alphaAccount.id,
                    accountSwitching: state.accountSwitching,
                    draftStore: state.draftStore,
                    initialDraft: request.wrapper.draft,
                    sharedImport: request.wrapper.sharedImport,
                    onPublish: { status in
                        request.onPublish?(status)
                        state.refreshCounts()
                    }
                )
            }
        )
    }
}

@MainActor
private final class ComposeMinimizeFixtureState: ObservableObject {
    nonisolated deinit {}

    let appState = AppState()
    let alphaAccount: Account
    let betaAccount: Account
    let alphaClient: MastodonClient
    let betaClient: MastodonClient
    let draftStore: ComposeDraftStore
    let sessions: [StoredAccountSession]
    let accountSwitching: ComposeAccountSwitching
    let statusA: Status
    let statusB: Status

    @Published var alphaPostCount = 0
    @Published var betaPostCount = 0

    init() {
        let runID = UUID().uuidString.lowercased()
        let alphaHost = "alpha-\(runID).minimize.invalid"
        let betaHost = "beta-\(runID).minimize.invalid"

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
            followersCount: 12,
            followingCount: 8,
            statusesCount: 40,
            url: "https://\(alphaHost)/@alice",
            source: Account.Source(language: "zh", privacy: "public")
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
            followersCount: 4,
            followingCount: 3,
            statusesCount: 9,
            url: "https://\(betaHost)/@bob",
            source: Account.Source(language: "en", privacy: "public")
        )
        self.alphaAccount = alpha
        self.betaAccount = beta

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
            followersCount: 100,
            followingCount: 50,
            statusesCount: 300,
            url: "https://\(alphaHost)/@charlie"
        )
        self.statusA = Status(
            id: "status-a",
            content: "<p>Long post about designing a three-state continuous composer that stays out of your way while reading replies in a thread. You can minimize it into a floating pill, dock it right above the keyboard, or expand it to a full sheet whenever you need polls or alt text.</p>",
            createdAt: Date().addingTimeInterval(-3600),
            account: charlie,
            mediaAttachments: [],
            favouritesCount: 18,
            reblogsCount: 5,
            repliesCount: 3,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            visibility: "public",
            uri: "https://\(alphaHost)/statuses/status-a",
            url: URL(string: "https://\(alphaHost)/@charlie/status-a")
        )
        let dana = Account(
            id: "43",
            username: "dana",
            acct: "dana",
            displayName: "Dana",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 10,
            followingCount: 10,
            statusesCount: 10,
            url: "https://\(alphaHost)/@dana"
        )
        self.statusB = Status(
            id: "status-b",
            content: "<p>Another post worth replying to.</p>",
            createdAt: Date().addingTimeInterval(-1800),
            account: dana,
            mediaAttachments: [],
            favouritesCount: 2,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            visibility: "public",
            uri: "https://\(alphaHost)/statuses/status-b",
            url: URL(string: "https://\(alphaHost)/@dana/status-b")
        )

        let aClient = ComposeMinimizeFixtureProtocol.makeClient(host: alphaHost, authorUsername: "alice")
        let bClient = ComposeMinimizeFixtureProtocol.makeClient(host: betaHost, authorUsername: "bob")
        self.alphaClient = aClient
        self.betaClient = bClient

        let defaults = UserDefaults(suiteName: "ui-compose-minimize-\(runID)")!
        self.draftStore = ComposeDraftStore(userDefaults: defaults)

        let now = Date()
        let alphaSession = StoredAccountSession(
            id: "sess-alpha",
            account: alpha,
            instanceURLString: "https://\(alphaHost)",
            tokenStorageKey: "tok-alpha",
            lastUsedAt: now
        )
        let betaSession = StoredAccountSession(
            id: "sess-beta",
            account: beta,
            instanceURLString: "https://\(betaHost)",
            tokenStorageKey: "tok-beta",
            lastUsedAt: now.addingTimeInterval(-60)
        )
        self.sessions = [alphaSession, betaSession]
        self.accountSwitching = ComposeAccountSwitching(
            accounts: ComposeAccountSwitching.orderedAccounts(from: sessions, activeSessionID: "sess-alpha"),
            globalSessionID: "sess-alpha",
            makeClient: { id in
                switch id {
                case "sess-alpha": return aClient
                case "sess-beta": return bClient
                default: return nil
                }
            },
            onAccountMetadataRefreshed: nil
        )
    }

    func settingsContext(tab: RootTabCoordinator, compose: ComposeSessionCoordinator) -> SettingsContext {
        SettingsContext(
            accountSessions: sessions,
            activeSessionID: "sess-alpha",
            tabCoordinator: tab,
            composeCoordinator: compose
        )
    }

    func refreshCounts() {
        alphaPostCount = ComposeMinimizeFixtureProtocol.postCount(for: alphaClient)
        betaPostCount = ComposeMinimizeFixtureProtocol.postCount(for: betaClient)
    }
}

private final class ComposeMinimizeFixtureProtocol: URLProtocol, @unchecked Sendable {
    private struct HostConfig {
        let authorUsername: String
        var postCount = 0
    }

    private static let lock = NSLock()
    private static var hosts: [String: HostConfig] = [:]

    @MainActor static func makeClient(host: String, authorUsername: String) -> MastodonClient {
        lock.withLock { hosts[host] = HostConfig(authorUsername: authorUsername) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Self.self]
        return MastodonClient(
            baseURL: URL(string: "https://\(host)")!,
            session: URLSession(configuration: config),
            authInterceptor: .staticToken("minimize-token-\(authorUsername)")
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
        let author = Self.lock.withLock { Self.hosts[host]?.authorUsername } ?? "user"
        do {
            let payload: Data
            if url.path == "/api/v1/statuses", request.httpMethod == "POST" {
                Self.lock.withLock { Self.hosts[host]?.postCount += 1 }
                var status = DirectMessagesFixtureProtocol.status(
                    "posted-\(UUID().uuidString)",
                    author: author,
                    content: "<p>Posted</p>"
                )
                status["visibility"] = "public"
                payload = try JSONSerialization.data(withJSONObject: status)
            } else if url.path.hasSuffix("/context") {
                var reply = DirectMessagesFixtureProtocol.status(
                    "reply-1",
                    author: "dana",
                    content: "<p>Totally agree! Keeping the thread visible while typing a reply is so helpful.</p>"
                )
                reply["in_reply_to_id"] = "status-a"
                reply["visibility"] = "public"
                payload = try JSONSerialization.data(withJSONObject: [
                    "ancestors": [],
                    "descendants": [reply],
                ])
            } else if url.path == "/api/v1/statuses/status-a" {
                var focused = DirectMessagesFixtureProtocol.status(
                    "status-a",
                    author: "charlie",
                    content: "<p>Long post about designing a three-state continuous composer that stays out of your way while reading replies in a thread. You can minimize it into a floating pill, dock it right above the keyboard, or expand it to a full sheet whenever you need polls or alt text.</p>"
                )
                focused["favourites_count"] = 18
                focused["reblogs_count"] = 5
                focused["replies_count"] = 3
                focused["visibility"] = "public"
                payload = try JSONSerialization.data(withJSONObject: focused)
            } else if url.path == "/api/v2/search" {
                var resolved = DirectMessagesFixtureProtocol.status(
                    "beta-status-a",
                    author: "charlie",
                    content: "<p>Resolved status A</p>"
                )
                resolved["visibility"] = "public"
                resolved["url"] = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "q" })?.value
                payload = try JSONSerialization.data(withJSONObject: [
                    "accounts": [],
                    "statuses": [resolved],
                    "hashtags": [],
                ])
            } else if url.path.contains("/instance") {
                payload = try JSONSerialization.data(withJSONObject: [
                    "uri": host,
                    "domain": host,
                    "title": host,
                    "description": "",
                    "version": "4.5.0",
                    "configuration": ["statuses": ["max_characters": 500, "max_media_attachments": 4]],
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
                    "followers_count": 4,
                    "following_count": 3,
                    "statuses_count": 9,
                    "locked": false,
                    "bot": false,
                    "fields": [],
                    "emojis": [],
                    "source": ["privacy": "public", "language": "zh"],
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
