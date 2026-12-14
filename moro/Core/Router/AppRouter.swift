//
//  AppRouter.swift
//  moro
//
//  Central navigation router managing all app navigation (Coordinator Pattern)
//

import Combine
import SwiftUI
import WebKit

/// Central navigation coordinator managing app-wide navigation
/// Inject via @EnvironmentObject to access from any view
@MainActor
protocol AppRouterNavigator: AnyObject {
    func navigate(to route: Route)
    func pop()
    func popToRoot()
    func replace(with route: Route)
    func replaceTop(with route: Route)
}

@MainActor
final class AppRouter: ObservableObject {
    /// Navigation path for the current stack
    @Published var path = NavigationPath()
    weak var navigator: AppRouterNavigator?
    /// Lets a split layout take a route in place (Home's thread column on iPhone Duo).
    /// Returns true when it handled the route; otherwise navigation proceeds as usual.
    var inPlaceRouteHandler: ((Route) -> Bool)?

    private var lastResolvingNavigation: (route: Route, date: Date)?
    private static let resolvingDuplicateWindow: TimeInterval = 0.8

    // Avoid the isolated-deinit back-deployment crash on iOS 26.2 and earlier.
    nonisolated deinit {}

    /// Navigate to a specific route by pushing it onto the navigation stack
    /// - Parameter route: The route to navigate to
    func navigate(to route: Route) {
        if case .mediaPreview(let url) = route, let video = RouteMediaPreviewView.videoAttachment(for: url),
           NativeVideoPlayer.present(attachment: video) { return }
        if isRapidDuplicateResolvingRoute(route) { return }
        if let inPlaceRouteHandler, inPlaceRouteHandler(route) { return }
        if let navigator {
            navigator.navigate(to: route)
            return
        }
        path.append(route)
    }

    private func isRapidDuplicateResolvingRoute(_ route: Route) -> Bool {
        switch route {
        case .accountLookup, .statusLink:
            let now = Date()
            if let last = lastResolvingNavigation,
               last.route == route,
               now.timeIntervalSince(last.date) < Self.resolvingDuplicateWindow {
                return true
            }
            lastResolvingNavigation = (route, now)
            return false
        default:
            return false
        }
    }

    /// Pop the current view from the navigation stack
    func pop() {
        if let navigator {
            navigator.pop()
            return
        }
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    /// Pop to the root view (clear entire navigation stack)
    func popToRoot() {
        if let navigator {
            navigator.popToRoot()
            return
        }
        path.removeLast(path.count)
    }

    /// Swap the top page for another route in place (no animation, back stack kept).
    /// Used when a placeholder page resolves into its real destination, so the
    /// destination gets its own scene (e.g. a hero profile instead of a lookup page).
    func replaceTop(with route: Route) {
        if let navigator {
            navigator.replaceTop(with: route)
            return
        }
        if !path.isEmpty { path.removeLast() }
        path.append(route)
    }

    /// Replace the current navigation stack with a new route
    /// - Parameter route: The route to replace the stack with
    func replace(with route: Route) {
        if let navigator {
            navigator.replace(with: route)
            return
        }
        path.removeLast(path.count)
        path.append(route)
    }
}

@MainActor
struct AppRouteViewFactory {
    let apiClient: MastodonAPI
    let appState: AppState
    let cacheManager: CacheManager

    func view(for route: Route) -> AnyView {
        switch route {
        case .statusLink(let url):
            return AnyView(
                StatusLinkRouteView(url: url, factory: self)
                    .id(url)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .statusDetail(let status):
            return AnyView(
                StatusDetailRouteView(
                    status: status,
                    apiClient: apiClient,
                    threadCache: cacheManager.threadCache,
                    accountCache: cacheManager.accountCache,
                    prefetchCoordinator: .shared
                )
                .id(status.id)
                .toolbar(.hidden, for: .tabBar)
            )

        case .hashtag(let tag):
            return AnyView(
                HashtagRouteView(hashtag: tag, apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .search(let query, let scope):
            return AnyView(
                SearchView(apiClient: apiClient, initialQuery: query, initialScope: (SearchViewModel.Scope(rawValue: scope) ?? .accounts).exploreScope)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .inbox:
            return AnyView(InboxRouteView(apiClient: apiClient).toolbar(.hidden, for: .tabBar))

        case .followedTopics:
            return AnyView(FollowedTopicsRouteView(apiClient: apiClient).toolbar(.hidden, for: .tabBar))

        case .savedSearches:
            return AnyView(SavedSearchesRouteView().toolbar(.hidden, for: .tabBar))

        case .accountLookup(let acct):
            return AnyView(
                AccountLookupRouteView(acct: acct, apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .announcements:
            return AnyView(
                AnnouncementsView(apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .announcementDetail(let announcement):
            return AnyView(
                AnnouncementDetailView(announcement: announcement, apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .mentionUser(let mention):
            return AnyView(
                ProfileView(
                    account: nil,
                    accountID: mention.id,
                    onLogout: {},
                    apiClient: apiClient
                )
                .toolbar(.hidden, for: .tabBar)
            )

        case .userProfile(let account):
            return AnyView(
                ProfileView(
                    account: account,
                    accountID: account.id,
                    onLogout: {},
                    apiClient: apiClient
                )
                .toolbar(.hidden, for: .tabBar)
            )

        case .profileConnections(let accountID, let kind, let totalCount):
            return AnyView(
                ProfileConnectionsView(
                    accountID: accountID,
                    kind: kind,
                    totalCount: totalCount,
                    apiClient: apiClient
                )
                .toolbar(.hidden, for: .tabBar)
            )

        case .mediaPreview(let url):
            return AnyView(
                RouteMediaPreviewView(url: url)
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .webPreview(let url):
            return AnyView(
                RouteWebPreviewView(url: url)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .mediaGallery(let items, let initialIndex):
            return AnyView(
                RouteMediaGalleryView(items: items, initialIndex: initialIndex)
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .conversationDetail(let conversation):
            return AnyView(
                ConversationDetailView(
                    conversation: conversation,
                    apiClient: apiClient
                )
                .toolbar(.hidden, for: .tabBar)
            )

        case .bookmarks:
            return AnyView(
                BookmarksRouteView(apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .favourites:
            return AnyView(
                FavouritesRouteView(apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .lists:
            return AnyView(
                ListsRouteView(apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .listTimeline(let list, let accountKey):
            return AnyView(
                ListTimelineView(list: list, apiClient: apiClient, cacheClientID: accountKey)
                    .id(accountKey + ":" + list.id)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .listMembers(let list):
            return AnyView(
                ListMembersView(list: list, apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .scheduledStatuses:
            return AnyView(
                ScheduledStatusesView(apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .remoteInstances:
            return AnyView(
                RemoteInstanceManagerView(apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .remoteInstanceTimeline(let domain):
            return AnyView(
                RemoteInstanceTimelineView(domain: domain, apiClient: apiClient)
                    .id("remote:" + domain)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .instanceDetails:
            return AnyView(
                InstanceDetailsView(apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .notificationSettings:
            return AnyView(
                NotificationSettingsView(apiClient: apiClient)
                    .toolbar(.hidden, for: .tabBar)
            )

        case .editProfile:
            return AnyView(
                EditProfileView(apiClient: apiClient, currentAccount: appState.currentAccount)
                    .toolbar(.hidden, for: .tabBar)
            )
        }
    }
}

// MARK: - Environment Key

private struct AppRouterKey: EnvironmentKey {
    static let defaultValue = AppRouter()
}

extension EnvironmentValues {
    var appRouter: AppRouter {
        get { self[AppRouterKey.self] }
        set { self[AppRouterKey.self] = newValue }
    }
}

// MARK: - View Modifier

@MainActor
struct RouterModifier: ViewModifier {
    @StateObject private var router = AppRouter()

    let apiClient: MastodonAPI
    let isAtRoot: Binding<Bool>?

    func body(content: Content) -> some View {
        RouterNavigationContainer(
            router: router,
            apiClient: apiClient,
            isAtRoot: isAtRoot,
            content: content
        )
    }
}

@MainActor
struct InjectedRouterModifier: ViewModifier {
    @ObservedObject var router: AppRouter

    let apiClient: MastodonAPI
    let isAtRoot: Binding<Bool>?

    func body(content: Content) -> some View {
        RouterNavigationContainer(
            router: router,
            apiClient: apiClient,
            isAtRoot: isAtRoot,
            content: content
        )
    }
}

@MainActor
private struct RouterNavigationContainer<Content: View>: View {
    @ObservedObject var router: AppRouter
    @Environment(\.cacheManager) private var cacheManager
    @Environment(\.openURL) private var systemOpenURL
    @EnvironmentObject private var appState: AppState

    let apiClient: MastodonAPI
    let isAtRoot: Binding<Bool>?
    let content: Content

    var body: some View {
        NavigationStack(path: $router.path) {
            content
                .navigationDestination(for: Route.self) { route in
                    destinationView(for: route)
                }
        }
        .onAppear {
            isAtRoot?.wrappedValue = router.path.isEmpty
        }
        .onChange(of: router.path.count) { _, count in
            isAtRoot?.wrappedValue = count == 0
        }
        .moroInteractivePopGestureEnabled()
        .environmentObject(router)
        .environment(\.appRouter, router)
        .environment(
            \.openURL,
            OpenURLAction { url in
                URLHandler.shared.handleURL(
                    url,
                    router: router,
                    systemOpenURL: systemOpenURL
                )
                return .handled
            }
        )
    }

    @ViewBuilder
    private func destinationView(for route: Route) -> some View {
        AppRouteViewFactory(
            apiClient: apiClient,
            appState: appState,
            cacheManager: cacheManager
        )
        .view(for: route)
    }
}

extension View {
    /// Apply router navigation to this view
    /// Creates a NavigationStack and handles all route destinations
    func withRouter(apiClient: MastodonAPI, isAtRoot: Binding<Bool>? = nil) -> some View {
        modifier(RouterModifier(apiClient: apiClient, isAtRoot: isAtRoot))
    }

    /// Apply router navigation with an injected router instance.
    /// Useful when a parent view needs to trigger navigation directly.
    func withRouter(
        apiClient: MastodonAPI,
        router: AppRouter,
        isAtRoot: Binding<Bool>? = nil
    ) -> some View {
        modifier(InjectedRouterModifier(router: router, apiClient: apiClient, isAtRoot: isAtRoot))
    }
}

/// Parses either an `acct` (`@user@domain` / `user@domain`), a Mastodon profile URL
/// (`https://domain/@user` / `https://domain/users/user`), or a remote `Account` snapshot
/// into clean lookup, WebFinger search, and strict identity-verification inputs.
nonisolated struct AccountLookupQuery: Equatable, Sendable {
    let rawInput: String
    /// Normalized `user@domain` suitable for `GET /api/v1/accounts/lookup`, when extractable.
    let lookupAcct: String?
    /// Query string passed to `GET /api/v2/search?type=accounts&resolve=true`.
    let searchQuery: String
    /// Human-readable label displayed in the navigation bar and syncing overlay.
    let displayLabel: String
    let expectedURL: URL?

    init(rawInput: String) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rawInput = trimmed

        if let url = Self.validHTTPURL(from: trimmed),
           let host = url.host?.lowercased(),
           !host.isEmpty {
            self.expectedURL = url
            let acct = Self.extractAcct(from: url)
            self.lookupAcct = acct
            self.searchQuery = trimmed
            self.displayLabel = acct.map { "@\($0)" } ?? host
            return
        }

        self.expectedURL = nil
        let normalized = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        self.lookupAcct = normalized.isEmpty ? nil : normalized
        self.searchQuery = normalized.isEmpty ? trimmed : "@\(normalized)"
        self.displayLabel = normalized.isEmpty ? trimmed : "@\(normalized)"
    }

    /// Builds a strict matcher for a remote-instance account snapshot, preserving both its
    /// full federated `acct` (combining local short usernames with `remoteDomain`) and its
    /// original profile URL so custom-domain WebFinger hosts still verify cleanly.
    init(remoteAccount: Account, remoteDomain: String) {
        let trimmedAcct = remoteAccount.acct
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        let trimmedUsername = remoteAccount.username
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        let trimmedDomain = remoteDomain
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let parsedURL = remoteAccount.url.flatMap(Self.validHTTPURL(from:))

        let resolvedAcct: String?
        if trimmedAcct.contains("@") {
            resolvedAcct = trimmedAcct
        } else if !trimmedUsername.isEmpty, !trimmedDomain.isEmpty {
            resolvedAcct = "\(trimmedUsername)@\(trimmedDomain)"
        } else if !trimmedAcct.isEmpty, !trimmedDomain.isEmpty {
            resolvedAcct = "\(trimmedAcct)@\(trimmedDomain)"
        } else if let parsedURL {
            resolvedAcct = Self.extractAcct(from: parsedURL)
        } else {
            resolvedAcct = nil
        }

        self.expectedURL = parsedURL
        self.lookupAcct = resolvedAcct
        if let urlString = parsedURL?.absoluteString {
            self.rawInput = urlString
            self.searchQuery = urlString
        } else if let resolvedAcct {
            self.rawInput = "@\(resolvedAcct)"
            self.searchQuery = "@\(resolvedAcct)"
        } else {
            self.rawInput = remoteAccount.acct
            self.searchQuery = remoteAccount.acct
        }
        self.displayLabel = resolvedAcct.map { "@\($0)" }
            ?? parsedURL?.host
            ?? remoteAccount.acct
    }

    func matches(_ account: Account) -> Bool {
        if let lookupAcct {
            let target = lookupAcct.lowercased()
            let acct = account.acct
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
                .lowercased()
            if acct == target { return true }
            let parts = target.split(separator: "@")
            if let username = parts.first.map(String.init),
               parts.count == 2,
               !acct.contains("@"),
               acct == username,
               account.url.flatMap(Self.validHTTPURL(from:))?.host?.lowercased() == String(parts[1]) {
                return true
            }
        }
        if let expectedURL,
           let accountURLString = account.url,
           let accountURL = Self.validHTTPURL(from: accountURLString) {
            let lhsHost = expectedURL.host?.lowercased()
            let rhsHost = accountURL.host?.lowercased()
            if lhsHost == rhsHost,
               Self.canonicalProfilePath(for: expectedURL) == Self.canonicalProfilePath(for: accountURL) {
                return true
            }
        }
        return false
    }

    /// Selects the first account strictly matching this query's identity. Never falls back to an
    /// unmatched candidate so same-username accounts on other instances cannot be misopened.
    func selectMatch(from accounts: [Account]) -> Account? {
        accounts.first { matches($0) }
    }

    private static func validHTTPURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    private static func extractAcct(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        if components.count == 1, components[0].hasPrefix("@"), components[0].count > 1 {
            let rawHandle = String(components[0].dropFirst())
            return rawHandle.contains("@") ? rawHandle : "\(rawHandle)@\(host)"
        }
        if components.count == 2, components[0].lowercased() == "users", !components[1].isEmpty {
            return "\(components[1])@\(host)"
        }
        return nil
    }

    private static func canonicalProfilePath(for url: URL) -> String {
        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        if components.count == 1, components[0].hasPrefix("@"), components[0].count > 1 {
            return "@\(components[0].dropFirst().lowercased())"
        }
        if components.count == 2, components[0].lowercased() == "users", !components[1].isEmpty {
            return "@\(components[1].lowercased())"
        }
        return url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    }
}

/// Resolves an `AccountLookupQuery` against the home server with strict identity verification.
@MainActor
enum AccountLookupResolver {
    static func resolve(
        _ parsed: AccountLookupQuery,
        using apiClient: MastodonAPI
    ) async -> Account? {
        if let lookupAcct = parsed.lookupAcct,
           let lookedUp = try? await apiClient.lookupAccount(acct: lookupAcct),
           parsed.matches(lookedUp) {
            return lookedUp
        }
        guard !Task.isCancelled, !parsed.searchQuery.isEmpty else { return nil }
        // `lookup` only knows accounts this server has already seen; a resolving
        // search fetches a remote account over WebFinger on first contact.
        guard let results = try? await apiClient.search(
            query: parsed.searchQuery,
            type: .accounts,
            resolve: true,
            limit: 5,
            offset: nil
        ) else {
            return nil
        }
        return parsed.selectMatch(from: results.accounts)
    }
}

@MainActor
private struct AccountLookupRouteView: View {
    @Environment(\.appRouter) private var router
    let acct: String
    let apiClient: MastodonAPI

    @State private var resolvedAccount: Account?
    @State private var lookupFailed = false

    private var query: AccountLookupQuery {
        AccountLookupQuery(rawInput: acct)
    }

    var body: some View {
        Group {
            if let resolvedAccount {
                ProfileView(
                    account: resolvedAccount,
                    accountID: resolvedAccount.id,
                    onLogout: {},
                    apiClient: apiClient
                )
            } else if lookupFailed {
                SearchView(apiClient: apiClient, initialQuery: query.displayLabel)
            } else {
                RemoteSyncPageLoadingView(
                    title: MoroL10n.RemoteTimeline.syncingAccount,
                    target: query.displayLabel,
                    hint: MoroL10n.RemoteTimeline.syncingHint
                )
            }
        }
        .navigationTitle(query.displayLabel)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: acct) {
            guard resolvedAccount == nil, !lookupFailed else { return }
            let account = await AccountLookupResolver.resolve(query, using: apiClient)
            guard !Task.isCancelled else { return }
            guard let account else {
                lookupFailed = true
                return
            }
            if router.navigator != nil {
                // Become the regular profile route so the page gets the profile's hero
                // scene (transparent bar over the banner) rather than this lookup's.
                router.replaceTop(with: .userProfile(account))
            } else {
                resolvedAccount = account
            }
        }
    }
}

@MainActor
private struct StatusLinkRouteView: View {
    let url: URL
    let factory: AppRouteViewFactory
    @State private var resolvedRoute: Route?

    var body: some View {
        Group {
            if let resolvedRoute {
                factory.view(for: resolvedRoute)
            } else {
                RemoteSyncPageLoadingView(
                    title: MoroL10n.RemoteTimeline.syncingPost,
                    target: url.host,
                    hint: MoroL10n.RemoteTimeline.syncingHint
                )
            }
        }
        .task(id: url) {
            guard resolvedRoute == nil else { return }
            let route = await URLHandler.shared.resolveStatusLink(url, apiClient: factory.apiClient)
            guard !Task.isCancelled else { return }
            resolvedRoute = route
        }
    }
}

@MainActor
private struct StatusDetailRouteView: View {
    let status: Status
    let apiClient: MastodonAPI
    let threadCache: ThreadCache
    let accountCache: AccountCache
    let prefetchCoordinator: StatusDetailPrefetchCoordinator

    var body: some View {
        StatusDetailView(
            status: status,
            apiClient: apiClient,
            threadCache: threadCache,
            accountCache: accountCache
        )
        .id(status.id)
        .task(id: status.id) {
            await prefetchCoordinator.prefetchStatusAndQuoteIfNeeded(
                for: status.displayStatus,
                apiClient: apiClient,
                threadCache: threadCache,
                accountCache: accountCache
            )
        }
    }
}

private struct RouteMediaGalleryView: View {
    let items: [RouteMediaGalleryItem]
    let initialIndex: Int

    private var normalizedInitialIndex: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(initialIndex, 0), items.count - 1)
    }

    var body: some View {
        if items.isEmpty {
            Color.black.ignoresSafeArea()
        } else {
            ImagePreviewView(
                attachments: items.map {
                    Status.Attachment(
                        id: $0.id,
                        type: "image",
                        url: $0.url,
                        description: $0.altText
                    )
                },
                initialIndex: normalizedInitialIndex
            )
        }
    }
}

private struct RouteMediaPreviewView: View {
    let url: URL

    var body: some View {
        if let attachment = Self.videoAttachment(for: url) {
            RoutedVideoPreview(attachment: attachment)
        } else {
            ImagePreviewView(
                attachments: [
                    Status.Attachment(
                        id: url.absoluteString,
                        type: "image",
                        url: url
                    )
                ],
                initialIndex: 0
            )
        }
    }

    static func videoAttachment(for url: URL) -> Status.Attachment? {
        let ext = url.pathExtension.lowercased()
        guard ["mp4", "mov", "m4v", "webm", "mkv", "avi", "gifv", "m3u8"].contains(ext) else { return nil }
        return Status.Attachment(id: url.absoluteString, type: ext == "gifv" ? "gifv" : "video", url: url)
    }
}

private struct RoutedVideoPreview: View {
    let attachment: Status.Attachment
    @State private var session: NativeVideoSession?

    var body: some View {
        Group {
            if let session { VideoFullscreenView(session: session) }
            else { Color.black.ignoresSafeArea() }
        }
        .onAppear { if session == nil { session = NativeVideoSession(attachment: attachment) } }
    }
}

@MainActor
private struct RouteWebPreviewView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard webView.url != url else { return }
        webView.load(URLRequest(url: url))
    }
}
