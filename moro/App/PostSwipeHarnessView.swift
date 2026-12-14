//
//  PostSwipeHarnessView.swift
//  moro
//
//  Deterministic UI-test harness for post swipe gestures, settings picker,
//  thread reply swiping, and Home drawer gesture conflict arbitration.
//

#if DEBUG
import Combine
import SwiftUI

struct PostSwipeHarnessView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var settings = AppSettings.shared

    private var mode: String {
        ProcessInfo.processInfo.environment["UITEST_POST_SWIPE_MODE"] ?? "timeline"
    }

    var body: some View {
        Group {
            if mode == "shell" {
                PostSwipeShellHarnessView()
            } else {
                PostSwipeTimelineHarnessView()
            }
        }
        .moroTheme(
            MoroTheme(
                colorScheme: colorScheme,
                postFontSize: settings.postFontSize,
                dynamicTypeSize: dynamicTypeSize
            )
        )
    }
}

@MainActor
private final class PostSwipeHarnessClientStore: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    @Published var statuses: [Status]
    let apiClient: MastodonClient
    let interactionService: PostInteractionService
    let postMenuActionCenter: PostMenuActionCenter

    init() {
        let seeded = PostSwipeFixtures.timelineStatuses()
        let client = PostSwipeFixtureProtocol.makeClient(statuses: seeded)
        self.statuses = seeded
        self.apiClient = client
        self.interactionService = PostInteractionService(apiClient: client)
        self.postMenuActionCenter = PostMenuActionCenter(apiClient: client)
    }

    func applyUpdate(_ updated: Status) {
        guard let idx = statuses.firstIndex(where: { $0.id == updated.id }) else { return }
        statuses[idx] = statuses[idx].incorporatingDisplayStatusUpdate(updated)
    }
}

// MARK: - Timeline + Settings + Thread Harness

private struct PostSwipeTimelineHarnessView: View {
    @Environment(\.moroTheme) private var theme
    @StateObject private var store = PostSwipeHarnessClientStore()
    @StateObject private var router = AppRouter()
    @StateObject private var appState = AppState()
    @StateObject private var actionSurface = PostActionSurfaceCenter()
    @StateObject private var swipeCoordinator = PostSwipeListCoordinator()
    @State private var showingSettings = false
    @State private var showingThread = false
    @State private var lastActionSummary = "none"

    private var statuses: [Status] { store.statuses }
    private var apiClient: MastodonClient { store.apiClient }
    private var interactionService: PostInteractionService { store.interactionService }
    private var postMenuActionCenter: PostMenuActionCenter { store.postMenuActionCenter }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                stateBar

                MoroDivider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(statuses.indexed(), id: \.element.id) { index, status in
                            let rowActions = buildActions(for: status)
                            PostSwipeRow(
                                rowID: status.id,
                                previousRowID: index > 0 ? statuses[index - 1].id : nil,
                                nextRowID: index + 1 < statuses.count ? statuses[index + 1].id : nil,
                                status: status,
                                actions: rowActions,
                                coordinator: swipeCoordinator,
                                reservesLeadingEdgeForSystemPop: false
                            ) {
                                TimelinePostRow(
                                    status: status,
                                    threadContext: .none,
                                    translationAPIClient: apiClient,
                                    actions: rowActions
                                )
                            } divider: {
                                MoroDivider(leadingInset: theme.postReadingMetrics.timelineDividerInset, height: 0.5)
                            }
                            .accessibilityIdentifier("swipeHarness.row.\(status.id)")
                        }
                    }
                }
            }
            .background(theme.colors.surfaceBase)
            .navigationTitle("Swipe Harness")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Thread") {
                        showingThread = true
                    }
                    .accessibilityIdentifier("swipeHarness.openThread")

                    Button("Settings") {
                        showingSettings = true
                    }
                    .accessibilityIdentifier("swipeHarness.openSettings")
                }
            }
            .navigationDestination(isPresented: $showingSettings) {
                PostSwipeGesturesSettingsView()
            }
            .navigationDestination(isPresented: $showingThread) {
                StatusDetailView(
                    status: PostSwipeFixtures.threadFocus,
                    apiClient: apiClient,
                    threadCache: ThreadCache()
                )
            }
            .sheet(item: $actionSurface.boostDialogStatus) { status in
                BoostOrQuoteDialog(
                    status: status,
                    isBoosted: status.reblogged,
                    canQuote: true,
                    quoteButtonTitle: MoroL10n.BoostDialog.quote,
                    quoteButtonSubtitle: nil,
                    onBoost: {},
                    onUnboost: {},
                    onQuote: {},
                    onDismiss: { actionSurface.dismissBoostDialog() }
                )
                .accessibilityIdentifier("swipeHarness.boostDialog")
            }
            .fullScreenCover(item: $actionSurface.composeContext) { wrapper in
                NavigationStack {
                    VStack(spacing: 16) {
                        Text(wrapper.context.modeSummary)
                            .accessibilityIdentifier("swipeHarness.composeMode")
                        Button("Close") {
                            actionSurface.composeContext = nil
                        }
                        .accessibilityIdentifier("swipeHarness.closeCompose")
                    }
                }
            }
        }
        .environment(\.appRouter, router)
        .environmentObject(appState)
        .onReceive(FeedCoordinator.shared.updates) { update in
            guard case .post(let updated) = update else { return }
            store.applyUpdate(updated)
        }
        .task {
            appState.currentAccount = PostSwipeFixtures.author
            appState.authToken = "swipe-fixture-token"
            appState.isAuthenticated = true
        }
    }

    private var stateBar: some View {
        let summary = statuses.map { status in
            let d = status.displayStatus
            return "\(d.id):L\(d.favourited ? 1 : 0)B\(d.reblogged ? 1 : 0)K\(d.bookmarked ? 1 : 0)"
        }.joined(separator: " ")

        return HStack(spacing: 8) {
            Text(summary)
                .font(.caption2.monospaced())
                .foregroundStyle(theme.colors.textSecondary)
                .lineLimit(1)
                .accessibilityIdentifier("swipeHarness.stateSummary")

            Spacer(minLength: 4)

            Text(lastActionSummary)
                .font(.caption2.monospaced())
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityIdentifier("swipeHarness.lastAction")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(theme.colors.surfaceSubtle)
    }

    private var handlers: PostInteractionHandlers {
        PostInteractionHandlers(
            interactionService: interactionService,
            actionSurface: actionSurface,
            postMenuActionCenter: postMenuActionCenter,
            apiClient: apiClient,
            appState: appState,
            router: router,
            onRemoveStatus: nil
        )
    }

    private func buildActions(for status: Status) -> PostActions {
        var actions = handlers.buildPostActions(for: status)
        let originalLike = actions.onLike
        actions.onLike = {
            lastActionSummary = "\(status.displayStatus.favourited ? "unlike" : "like"):\(status.id)"
            originalLike?()
        }
        let originalDirectBoost = actions.onDirectBoost
        actions.onDirectBoost = {
            lastActionSummary = "directBoost:\(status.id)"
            originalDirectBoost?()
        }
        let originalBookmark = actions.onBookmark
        actions.onBookmark = {
            lastActionSummary = "bookmark:\(status.id)"
            originalBookmark?()
        }
        actions.onTap = {
            lastActionSummary = "tap:\(status.id)"
        }
        return actions
    }
}

private extension ComposeViewModel.ComposeContext {
    var modeSummary: String {
        switch self {
        case .newPost: return "newPost"
        case .reply: return "reply"
        case .quote: return "quote"
        case .edit: return "edit"
        }
    }
}

// MARK: - Full Shell + Drawer Arbitration Harness

private struct PostSwipeShellHarnessView: View {
    @Environment(\.moroTheme) private var theme
    @StateObject private var store = PostSwipeHarnessClientStore()
    @StateObject private var coordinator = RootTabCoordinator(selectedTab: .home)
    @StateObject private var appState = AppState()
    @ObservedObject private var settings = AppSettings.shared

    @State private var post1Liked = false
    @State private var post1Bookmarked = false

    private var apiClient: MastodonClient { store.apiClient }
    private let account = PostSwipeFixtures.author

    var body: some View {
        ZStack(alignment: .topLeading) {
            MainShellContainerRepresentable(
                coordinator: coordinator,
                theme: theme,
                unreadInboxCount: 0,
                currentUserAvatarURL: nil,
                contentVersion: "post-swipe-shell",
                homeView: AnyView(
                    TimelineHomeView(
                        apiClient: apiClient,
                        cacheClientID: "swipe-shell",
                        selectedTimeline: $coordinator.timelineSelection,
                        onAvatarTap: { coordinator.openDrawer() },
                        isActive: coordinator.selectedTab == .home
                            && coordinator.isAtRoot(.home)
                            && !coordinator.isDrawerPresented
                    )
                    .environmentObject(appState)
                ),
                exploreView: AnyView(Color.clear),
                inboxView: AnyView(Color.clear),
                meView: AnyView(Color.clear),
                routeView: { _, _ in AnyView(Color.clear) }
            )
            .ignoresSafeArea()

            MoroNavigationDrawerHost(
                coordinator: coordinator,
                currentAccount: account,
                accountSessions: [],
                activeSessionID: nil,
                onSwitchAccount: { _ in },
                onAddAccount: {}
            )
            .environmentObject(appState)
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 8) {
                Button("Toggle Right Action") {
                    settings.postSwipeRightAction = settings.postSwipeRightAction == .none ? .bookmark : .none
                }
                .font(.caption2)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(theme.colors.surfaceElevated, in: Capsule())
                .accessibilityIdentifier("swipeShell.toggleRightAction")

                Text("post-1:L\(post1Liked ? 1 : 0)K\(post1Bookmarked ? 1 : 0)")
                    .font(.caption2.monospaced())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(theme.colors.surfaceElevated, in: Capsule())
                    .accessibilityIdentifier("swipeShell.post1State")
            }
            .padding(.leading, 12)
            .padding(.bottom, 92)
        }
        .onReceive(FeedCoordinator.shared.updates) { update in
            guard case .post(let updated) = update, updated.displayStatus.id == "post-1" else { return }
            post1Liked = updated.displayStatus.favourited
            post1Bookmarked = updated.displayStatus.bookmarked
        }
        .task {
            appState.currentAccount = account
            appState.authToken = "swipe-fixture-token"
            appState.isAuthenticated = true
        }
    }
}

// MARK: - Fixtures & URLProtocol

@MainActor
private enum PostSwipeFixtures {
    static let author = Account(
        id: "swipe-author",
        username: "moro",
        acct: "moro@example.social",
        displayName: "Moro Tester",
        note: "",
        avatar: "",
        avatarStatic: "",
        header: "",
        headerStatic: "",
        followersCount: 42,
        followingCount: 18,
        statusesCount: 120
    )

    static let peer = Account(
        id: "swipe-peer",
        username: "akira",
        acct: "akira@example.social",
        displayName: "Akira",
        note: "",
        avatar: "",
        avatarStatic: "",
        header: "",
        headerStatic: "",
        followersCount: 20,
        followingCount: 15,
        statusesCount: 30
    )

    static func makeStatus(
        id: String,
        content: String,
        account: Account? = nil,
        visibility: String = "public",
        inReplyToID: String? = nil
    ) -> Status {
        let resolvedAccount = account ?? peer
        return Status(
            id: id,
            content: content,
            createdAt: Date(timeIntervalSince1970: 1_788_631_200),
            account: resolvedAccount,
            mediaAttachments: [],
            favouritesCount: 4,
            reblogsCount: 2,
            repliesCount: 1,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            inReplyToID: inReplyToID,
            visibility: visibility,
            url: URL(string: "https://example.social/@\(resolvedAccount.username)/\(id)")
        )
    }

    static func timelineStatuses() -> [Status] {
        [
            makeStatus(id: "post-1", content: "<p>First timeline post ready for swipe gestures.</p>"),
            makeStatus(id: "post-2", content: "<p>Second timeline post between two neighbors so rounded cards stand out clearly.</p>"),
            makeStatus(id: "post-3", content: "<p>Followers-only private post that cannot be boosted or quoted.</p>", visibility: "private"),
            makeStatus(id: "post-4", content: "<p>Fourth timeline post at the bottom of the sample feed.</p>"),
        ]
    }

    static let threadFocus = makeStatus(
        id: "thread-focus",
        content: "<p>Main focused post in detail view (should stay stationary).</p>",
        account: author
    )

    static let threadContext = StatusContext(
        ancestors: [
            makeStatus(id: "thread-ancestor", content: "<p>Ancestor post above the focus.</p>", account: peer),
        ],
        descendants: [
            makeStatus(id: "reply-1", content: "<p>First comment reply supporting swipe actions.</p>", account: peer, inReplyToID: "thread-focus"),
            makeStatus(id: "reply-2", content: "<p>Second comment reply in the same discussion group.</p>", account: author, inReplyToID: "reply-1"),
        ]
    )
}

private final class PostSwipeFixtureToken: AuthTokenProvider {
    var authToken: String? { "swipe-fixture-token" }
}

final class PostSwipeFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var statusesByID: [String: Status] = [:]
    private static var timelineOrder: [String] = []
    private static var focusStatus: Status?
    private static var threadContext: StatusContext?

    @MainActor
    static func makeClient(statuses: [Status]) -> MastodonClient {
        lock.lock()
        statusesByID = [:]
        timelineOrder = statuses.map(\.id)
        for status in statuses {
            statusesByID[status.id] = status
        }
        focusStatus = PostSwipeFixtures.threadFocus
        threadContext = PostSwipeFixtures.threadContext
        statusesByID[PostSwipeFixtures.threadFocus.id] = PostSwipeFixtures.threadFocus
        for status in PostSwipeFixtures.threadContext.ancestors + PostSwipeFixtures.threadContext.descendants {
            statusesByID[status.id] = status
        }
        lock.unlock()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Self.self]
        let session = URLSession(configuration: configuration)
        return MastodonClient(
            baseURL: URL(string: "https://swipe-fixture.invalid")!,
            session: session,
            authInterceptor: AuthInterceptor(tokenProvider: PostSwipeFixtureToken())
        )
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "swipe-fixture.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let data = Self.responseData(for: path)
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://swipe-fixture.invalid")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func responseData(for path: String) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        lock.lock()
        defer { lock.unlock() }

        if path == "/api/v1/timelines/home" {
            let list = timelineOrder.compactMap { statusesByID[$0] }
            return (try? encoder.encode(list)) ?? Data("[]".utf8)
        }
        if path == "/api/v1/announcements" || path == "/api/v1/filters" {
            return Data("[]".utf8)
        }
        if path == "/api/v1/markers" {
            return Data("{}".utf8)
        }
        if path.hasSuffix("/context"), let context = threadContext {
            let updatedAncestors = context.ancestors.map { statusesByID[$0.id] ?? $0 }
            let updatedDescendants = context.descendants.map { statusesByID[$0.id] ?? $0 }
            let updated = StatusContext(ancestors: updatedAncestors, descendants: updatedDescendants)
            return (try? encoder.encode(updated)) ?? Data("{\"ancestors\":[],\"descendants\":[]}".utf8)
        }

        let components = path.split(separator: "/").map(String.init)
        if components.count >= 4, components[0] == "api", components[1] == "v1", components[2] == "statuses" {
            let statusID = components[3]
            if var current = statusesByID[statusID] {
                let action = components.count >= 5 ? components[4] : nil
                switch action {
                case "favourite":
                    current = current.updating(favouritesCount: current.favouritesCount + 1, favourited: true)
                case "unfavourite":
                    current = current.updating(favouritesCount: max(0, current.favouritesCount - 1), favourited: false)
                case "reblog":
                    current = current.updating(reblogsCount: current.reblogsCount + 1, reblogged: true)
                case "unreblog":
                    current = current.updating(reblogsCount: max(0, current.reblogsCount - 1), reblogged: false)
                case "bookmark":
                    current = current.updating(bookmarked: true)
                case "unbookmark":
                    current = current.updating(bookmarked: false)
                default:
                    break
                }
                statusesByID[statusID] = current
                return (try? encoder.encode(current)) ?? Data("{}".utf8)
            }
        }

        return Data("{}".utf8)
    }
}
#endif
