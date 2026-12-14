//
//  PostTextCollapseHarnessView.swift
//  moro
//
//  Deterministic UI-test harness verifying 5-line collapse, inline Show more / Show less,
//  CW full-text bypass, floating >1-screen collapse pill (media disappearance & reverse-scroll),
//  and StatusDetailView focus-full / comment-collapsed behavior.
//

#if DEBUG
import SwiftUI

struct PostTextCollapseHarnessView: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var appState = AppState()
    @StateObject private var router = AppRouter()
    @StateObject private var textCollapseCoordinator = PostTextCollapseCoordinator()
    @State private var showingDetail = false

    private let statuses = PostTextCollapseFixtures.timelineStatuses()
    private let apiClient = PostTextCollapseFixtureProtocol.makeClient()

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(statuses) { status in
                            TimelinePostRow(
                                status: status,
                                threadContext: .none,
                                translationAPIClient: apiClient,
                                actions: .empty
                            )
                            .id(status.id)

                            MoroDivider()
                        }
                    }
                    .moroReadableColumn()
                    .padding(.bottom, 120)
                }
                .postTextCollapseContainer(
                    coordinator: textCollapseCoordinator,
                    bottomOverlayPadding: 14,
                    onScrollToRow: { rowID in
                        if reduceMotion {
                            proxy.scrollTo(rowID, anchor: .top)
                        } else {
                            withAnimation(.easeInOut(duration: 0.44)) {
                                proxy.scrollTo(rowID, anchor: .top)
                            }
                        }
                    }
                )
            }
            .background(theme.colors.surfaceBase)
            .navigationTitle("Collapse Harness")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Detail") {
                        showingDetail = true
                    }
                    .accessibilityIdentifier("collapseHarness.openDetail")
                }
            }
            .navigationDestination(isPresented: $showingDetail) {
                StatusDetailView(
                    status: PostTextCollapseFixtures.longFocusStatus,
                    apiClient: apiClient,
                    threadCache: ThreadCache()
                )
            }
        }
        .environment(\.appRouter, router)
        .environmentObject(appState)
        .task {
            appState.currentAccount = PostTextCollapseFixtures.author
            appState.authToken = "collapse-fixture-token"
            appState.isAuthenticated = true
        }
    }
}

@MainActor
private enum PostTextCollapseFixtures {
    static let author = Account(
        id: "collapse-author",
        username: "moro",
        acct: "moro@example.social",
        displayName: "Moro Tester",
        note: "",
        avatar: "",
        avatarStatic: "",
        header: "",
        headerStatic: "",
        followersCount: 10,
        followingCount: 5,
        statusesCount: 20
    )

    static let mediumHTML: String = (1...9)
        .map { "<p>Medium post line \($0): readable paragraph testing inline expand and collapse.</p>" }
        .joined()

    static let cwHTML: String = (1...10)
        .map { "<p>CW detail line \($0): expanding the content warning reveals full text directly.</p>" }
        .joined()

    static let superLongHTML: String = (1...32)
        .map { "<p>Long article paragraph \($0): exploring how Moro handles multi-screen Mastodon posts cleanly with a floating collapse pill.</p>" }
        .joined()

    static let longFocusStatus = Status(
        id: "detail-focus-long",
        content: (1...14).map { "<p>Focused detail line \($0) must never collapse.</p>" }.joined(),
        createdAt: Date(timeIntervalSince1970: 1_788_631_200),
        account: author,
        mediaAttachments: [],
        favouritesCount: 3,
        reblogsCount: 1,
        repliesCount: 1,
        bookmarked: false,
        favourited: false,
        reblogged: false
    )

    static let longReplyStatus = Status(
        id: "detail-reply-long",
        content: (1...10).map { "<p>Long reply comment line \($0) collapses at five lines in thread view.</p>" }.joined(),
        createdAt: Date(timeIntervalSince1970: 1_788_631_300),
        account: author,
        mediaAttachments: [],
        favouritesCount: 1,
        reblogsCount: 0,
        repliesCount: 0,
        bookmarked: false,
        favourited: false,
        reblogged: false,
        inReplyToID: "detail-focus-long"
    )

    static func timelineStatuses() -> [Status] {
        let sampleAttachment = Status.Attachment(
            id: "media-1",
            type: "image",
            url: URL(string: "https://collapse-fixture.invalid/sample.png")!,
            previewURL: URL(string: "https://collapse-fixture.invalid/sample.png")!,
            description: "Sample attachment at bottom of long post",
            meta: Status.Attachment.AttachmentMeta(
                original: Status.Attachment.AttachmentMeta.MediaSize(
                    width: 1200,
                    height: 900,
                    aspect: 1.333
                ),
                small: nil
            )
        )

        return [
            Status(
                id: "short-post",
                content: "<p>Short three-line post.<br/>Second line.<br/>Third line.</p>",
                createdAt: Date(timeIntervalSince1970: 1_788_631_200),
                account: author,
                mediaAttachments: [],
                favouritesCount: 1,
                reblogsCount: 0,
                repliesCount: 0,
                bookmarked: false,
                favourited: false,
                reblogged: false
            ),
            Status(
                id: "medium-post",
                content: mediumHTML,
                createdAt: Date(timeIntervalSince1970: 1_788_631_100),
                account: author,
                mediaAttachments: [],
                favouritesCount: 2,
                reblogsCount: 1,
                repliesCount: 0,
                bookmarked: false,
                favourited: false,
                reblogged: false
            ),
            Status(
                id: "cw-post",
                content: cwHTML,
                createdAt: Date(timeIntervalSince1970: 1_788_631_050),
                account: author,
                mediaAttachments: [],
                favouritesCount: 0,
                reblogsCount: 0,
                repliesCount: 0,
                bookmarked: false,
                favourited: false,
                reblogged: false,
                spoilerText: "Spoiler summary"
            ),
            Status(
                id: "long-media-post",
                content: superLongHTML,
                createdAt: Date(timeIntervalSince1970: 1_788_631_000),
                account: author,
                mediaAttachments: [sampleAttachment],
                favouritesCount: 9,
                reblogsCount: 4,
                repliesCount: 2,
                bookmarked: false,
                favourited: false,
                reblogged: false
            ),
            Status(
                id: "tail-post",
                content: "<p>Bottom post below the long media post.</p>",
                createdAt: Date(timeIntervalSince1970: 1_788_630_900),
                account: author,
                mediaAttachments: [],
                favouritesCount: 0,
                reblogsCount: 0,
                repliesCount: 0,
                bookmarked: false,
                favourited: false,
                reblogged: false
            ),
        ]
    }
}

private final class PostTextCollapseFixtureToken: AuthTokenProvider {
    var authToken: String? { "collapse-fixture-token" }
}

final class PostTextCollapseFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var payloads: [String: (Data, String)] = [:]

    @MainActor
    static func makeClient() -> MastodonClient {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        let focus = PostTextCollapseFixtures.longFocusStatus
        let reply = PostTextCollapseFixtures.longReplyStatus
        let context = StatusContext(ancestors: [], descendants: [reply])

        var prepared: [String: (Data, String)] = [:]
        if let focusData = try? encoder.encode(focus) {
            prepared["/api/v1/statuses/\(focus.id)"] = (focusData, "application/json")
        }
        if let replyData = try? encoder.encode(reply) {
            prepared["/api/v1/statuses/\(reply.id)"] = (replyData, "application/json")
        }
        if let contextData = try? encoder.encode(context) {
            prepared["/api/v1/statuses/\(focus.id)/context"] = (contextData, "application/json")
        }

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 180))
        let img = renderer.image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 180))
        }
        prepared["/sample.png"] = (img.pngData() ?? Data(), "image/png")

        lock.withLock {
            payloads = prepared
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Self.self]
        return MastodonClient(
            baseURL: URL(string: "https://collapse-fixture.invalid")!,
            session: URLSession(configuration: config),
            authInterceptor: AuthInterceptor(tokenProvider: PostTextCollapseFixtureToken())
        )
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "collapse-fixture.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let match = Self.lock.withLock { Self.payloads[path] }
        let data = match?.0 ?? Data("{}".utf8)
        let contentType = match?.1 ?? "application/json"

        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://collapse-fixture.invalid")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": contentType]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
