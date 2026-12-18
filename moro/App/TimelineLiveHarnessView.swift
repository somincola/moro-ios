#if DEBUG
import SwiftUI

/// Uses the production pager, rows and native scroll bridge with an offline transport.
struct TimelineLiveHarnessView: View {
    @StateObject private var appState = makeViewer()

    private static func makeViewer() -> AppState {
        let viewer = AppState()
        if ProcessInfo.processInfo.arguments.contains("UITEST_HOME_TOPICS") {
            viewer.currentAccount = ThreadReadingFixtures.author
        }
        return viewer
    }
    @StateObject private var router = AppRouter()
    @StateObject private var model: TimelineViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selected: TimelineType = .home
    @State private var nextID = 101
    @State private var covered = false
    private let client: MastodonClient
    private let key: String
    private let testsGaps: Bool

    init() {
        let testsTopics = ProcessInfo.processInfo.arguments.contains("UITEST_HOME_TOPICS")
        let key = testsTopics ? "timeline-topic-ui" : "timeline-live-ui-\(UUID().uuidString)"
        let testsGaps = ProcessInfo.processInfo.arguments.contains("UITEST_TIMELINE_GAPS")
        TimelineScrollBridge.probeEnabled = true
        let client = TimelineLiveFixtureProtocol.makeClient(testsGaps: testsGaps)
        if testsTopics { RelationshipStore.shared.activeScope = key }
        self.testsGaps = testsGaps
        self.key = key
        self.client = client
        _model = StateObject(wrappedValue: TimelineViewModel(apiClient: client,
            accountCache: AccountCache(), feedCoordinator: FeedCoordinator(),
            timelineCache: TimelineCache(), cacheClientID: key, defersLivePresentation: true))
    }

    var body: some View {
        NavigationStack(path: $router.path) {
            TimelineHomeView(apiClient: client, cacheClientID: key, selectedTimeline: $selected,
                isActive: !covered, bottomContentInset: 80, homeViewModel: model)
                .navigationDestination(for: Route.self) { route in
                    AppRouteViewFactory(apiClient: client, appState: appState, cacheManager: .shared)
                        .view(for: route)
                }
                .overlay(alignment: .bottom) {
                    HStack {
                        if testsGaps {
                            Button("完整更新") { insertHead(hasGap: false) }
                                .accessibilityIdentifier("timeline.fixture.complete")
                            Button("缺口") { insertHead(hasGap: true) }
                                .accessibilityIdentifier("timeline.fixture.gap")
                            Button("失败") {
                                TimelineLiveFixtureProtocol.failNextGapRequest = true
                                insertHead(hasGap: true)
                            }
                            .accessibilityIdentifier("timeline.fixture.gapFailure")
                        } else {
                            Button("+20") {
                                TimelineScrollBridge.resetCommitProbe()
                                insert(20)
                            }.accessibilityIdentifier("timeline.fixture.insert")
                            // Largest reading-position displacement ever shown on screen
                            // during the last insertion (0 = no visible jump).
                            SwiftUI.TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                                Text("jump:\(Int(TimelineScrollBridge.maxCommittedAnchorDisplacement.rounded()))")
                                    .font(.caption2)
                                    .accessibilityIdentifier("timeline.fixture.jump")
                            }
                            Button("观察") { TimelineScrollBridge.beginWatch() }
                                .accessibilityIdentifier("timeline.fixture.watch")
                            SwiftUI.TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                                Text("watch:\(Int(TimelineScrollBridge.maxWatchedDeviation.rounded()))")
                                    .font(.caption2)
                                    .accessibilityIdentifier("timeline.fixture.watchResult")
                                    .accessibilityValue("frames:\(TimelineScrollBridge.watchedFrames)")
                            }
                            Button("覆盖") { covered.toggle() }.accessibilityIdentifier("timeline.fixture.cover")
                        }
                        Text("\(model.statuses.count)/\(model.newPostCount)")
                            .accessibilityIdentifier("timeline.fixture.count")
                            .accessibilityValue(testsGaps
                                ? "gaps:\(model.gaps.count);failed:\(model.failedGapIDs.count)"
                                : model.lastLatestCheckAt.map { String($0.timeIntervalSince1970) } ?? "no-refresh")
                    }
                    .buttonStyle(.bordered)
                    .padding(8)
                    .background(.regularMaterial)
                }
        }
        .environment(\.appRouter, router)
        .environmentObject(appState)
        .moroTheme(MoroTheme(colorScheme: colorScheme, postFontSize: AppSettings.shared.postFontSize,
                             dynamicTypeSize: dynamicTypeSize))
    }

    private func insert(_ count: Int) {
        for _ in 0..<count {
            model.receiveLiveStatus(ThreadReadingFixtures.status("\(nextID)", own: false,
                content: "<p>Timeline fixture \(nextID)</p><p>New post body available immediately.</p>"))
            nextID += 1
        }
    }

    private func insertHead(hasGap: Bool) {
        let latest = nextID + (hasGap ? 7 : 1)
        let ids = hasGap ? [latest] : [latest, latest - 1]
        model.receiveDetectedPage(TimelinePage(statuses: ids.map { TimelineLiveFixtureProtocol.post($0) }),
            sinceID: model.detectionBaselineID)
        nextID = latest + 1
    }
}

final class TimelineLiveFixtureProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var failNextGapRequest = false

    @MainActor static func makeClient(testsGaps: Bool = false) -> MastodonClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Self.self]
        if testsGaps { config.httpAdditionalHeaders = ["X-Moro-Fixture-Gaps": "1"] }
        return MastodonClient(baseURL: URL(string: "https://timeline-live-fixture.invalid")!,
            session: URLSession(configuration: config),
            authInterceptor: AuthInterceptor(tokenProvider: TimelineLiveFixtureToken()))
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private static var topicNames: [String] {
        ["Swift", "读书"] + (ProcessInfo.processInfo.arguments.contains("UITEST_MANY_TOPICS")
            ? (1...6).map { "Topic\($0)" } : [])
    }

    override func startLoading() {
        Task { @MainActor in
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let isHomeInitial = request.url!.path == "/api/v1/timelines/home" && query.isEmpty == false
                && !query.contains { $0.name == "max_id" || $0.name == "since_id" }
            let isInitial = request.url!.path.contains("timelines") && query.isEmpty == false
                && !query.contains { $0.name == "max_id" || $0.name == "since_id" }
            let posts: [Status]
            let testsTopics = ProcessInfo.processInfo.arguments.contains("UITEST_HOME_TOPICS")
            if testsTopics, request.url!.path.hasPrefix("/api/v1/timelines/tag/") {
                let rawTag = String(request.url!.path.dropFirst("/api/v1/timelines/tag/".count))
                let decodedTag = rawTag.removingPercentEncoding ?? rawTag
                posts = [ThreadReadingFixtures.status(
                    "topic-\(decodedTag)",
                    own: false,
                    content: "<p>Topic timeline for #\(decodedTag)</p>"
                )]
            } else if isHomeInitial, testsTopics {
                let tags = Self.topicNames + ["swift"]
                posts = [Status(id: "100", content: "<p>A small collection of reading notes.</p>",
                    createdAt: Date(), account: ThreadReadingFixtures.other, mediaAttachments: [],
                    favouritesCount: 0, reblogsCount: 0, repliesCount: 0, bookmarked: false,
                    favourited: false, reblogged: false, visibility: "public",
                    tags: tags.map { Status.Tag(name: $0, url: URL(string: "https://example.invalid/tags/")!.appendingPathComponent($0)) }), Self.post(99)]
            } else if isInitial, ProcessInfo.processInfo.arguments.contains("UITEST_POST_EMOJI") {
                posts = [PostEmojiPlaybackFixture.post]
            } else if isInitial {
                posts = (41...100).reversed().map(Self.post)
            } else if request.value(forHTTPHeaderField: "X-Moro-Fixture-Gaps") == "1",
                let upper = query.first(where: { $0.name == "max_id" })?.value.flatMap(Int.init),
                let lower = query.first(where: { $0.name == "since_id" })?.value.flatMap(Int.init)
            {
                if Self.failNextGapRequest {
                    Self.failNextGapRequest = false
                    self.client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                    return
                }
                posts = upper > lower + 1 ? ((lower + 1)..<upper).reversed().prefix(2).map(Self.post) : []
            } else {
                posts = []
            }
            var data = (try? encoder.encode(posts)) ?? Data("[]".utf8)
            if testsTopics, request.url?.path == "/api/v1/followed_tags" {
                data = (try? JSONSerialization.data(withJSONObject: Self.topicNames.enumerated().map {
                    ["name": $0.element, "url": "https://example.invalid/tags/\($0.offset)"]
                })) ?? data
            } else if testsTopics, request.url?.path.hasPrefix("/api/v1/tags/") == true {
                let rawTag = String(request.url!.path.dropFirst("/api/v1/tags/".count))
                let decodedTag = rawTag.removingPercentEncoding ?? rawTag
                data = (try? JSONSerialization.data(withJSONObject: [
                    "name": decodedTag,
                    "url": "https://example.invalid/tags/\(rawTag)",
                    "following": true,
                ])) ?? data
            } else if testsTopics, request.url?.path == "/api/v1/accounts/relationships" {
                let relationship = Relationship(id: "other", following: false, followedBy: false,
                    blocking: false, blockedBy: false, muting: false, mutingNotifications: false,
                    requested: false, domainBlocking: false, endorsed: false, notifying: false, note: nil)
                data = (try? encoder.encode([relationship])) ?? Data("[]".utf8)
            }
            self.client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200,
                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}

    @MainActor static func post(_ id: Int) -> Status {
        ThreadReadingFixtures.status("\(id)", own: false, content:
            "<p>Timeline fixture \(id)</p>" + String(repeating: "<p>这是用于验证阅读位置的长正文。自动插入后，这一段应该保持在原来的位置。</p>", count: id % 3 + 1))
    }
}
private final class TimelineLiveFixtureToken: AuthTokenProvider { var authToken: String? { "timeline-fixture" } }
#endif
