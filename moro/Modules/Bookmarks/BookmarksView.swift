import SwiftUI

struct BookmarksRouteView: View {
    @Environment(\.activeAccountKey) private var accountKey
    let apiClient: MastodonAPI
    var body: some View {
        BookmarksView(apiClient: apiClient, library: BookmarkLibraryStore(accountKey: accountKey))
            .id(accountKey)
    }
}

struct BookmarksView: View {
    private let apiClient: MastodonAPI
    @StateObject private var viewModel: BookmarksViewModel
    @StateObject private var interactionService: PostInteractionService
    @StateObject private var actionSurface = PostActionSurfaceCenter()
    @StateObject private var postMenuActionCenter: PostMenuActionCenter
    @StateObject private var swipeCoordinator = PostSwipeListCoordinator()
    @StateObject private var textCollapseCoordinator = PostTextCollapseCoordinator()
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cacheManager) private var cacheManager
    @Environment(\.appRouter) private var router
    @EnvironmentObject private var appState: AppState

    init(apiClient: MastodonAPI, library: BookmarkLibraryStore? = nil) {
        self.apiClient = apiClient
        _viewModel = StateObject(wrappedValue: BookmarksViewModel(apiClient: apiClient, library: library))
        _interactionService = StateObject(wrappedValue: PostInteractionService(apiClient: apiClient))
        _postMenuActionCenter = StateObject(wrappedValue: PostMenuActionCenter(apiClient: apiClient))
    }

    var body: some View {
        ContentStateContainer(state: contentState) { contentList }
            .environment(\.mediaPreviewHandlers, handlers)
            .modifier(
                PostInteractionSheets(
                    actionSurface: actionSurface,
                    interactionService: interactionService,
                    apiClient: apiClient,
                    onConfirmDelete: { status, redraft in
                        handlers.performDelete(status, redraft: redraft)
                    }
                )
            )
            .navigationTitle(MoroL10n.Bookmarks.navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $viewModel.searchQuery,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: MoroL10n.BookmarkReading.search
            )
            .background(theme.colors.surfaceBase)
            .task { await viewModel.loadInitial() }
    }

    private var contentState: ContentState {
        if viewModel.statuses.isEmpty, viewModel.isLoading { return .loading(.timeline) }
        if viewModel.statuses.isEmpty, case .error(let error) = viewModel.loadingState {
            return .error(ErrorStateSpec(
                title: MoroL10n.Bookmarks.loadFailed,
                message: MoroErrorCopy.message(for: error),
                actionTitle: MoroL10n.Bookmarks.retry,
                action: { Task { await viewModel.refresh() } }
            ))
        }
        if viewModel.statuses.isEmpty, !viewModel.hasMore {
            return .empty(EmptyStateSpec(
                icon: "bookmark",
                title: MoroL10n.Bookmarks.emptyTitle,
                message: MoroL10n.Bookmarks.emptyMessage,
                actionTitle: MoroL10n.Bookmarks.refresh,
                action: { Task { await viewModel.refresh() } }
            ))
        }
        return .loaded
    }

    private var contentList: some View {
        let items = viewModel.filteredStatuses
        let isSearching = !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                if let error = viewModel.transientErrorMessage {
                    MoroInlineNoticeBanner(
                        message: error,
                        tone: viewModel.isOfflineSnapshot ? .neutral : .error,
                        actionTitle: viewModel.isOfflineSnapshot ? MoroL10n.Bookmarks.retry : nil,
                        action: viewModel.isOfflineSnapshot ? { Task { await viewModel.refresh() } } : nil,
                        messageAccessibilityIdentifier: "bookmarks.error",
                        actionAccessibilityIdentifier: viewModel.isOfflineSnapshot ? "bookmarks.retry" : nil
                    )
                    .padding(.horizontal, theme.spacing.m)
                    .padding(.vertical, theme.spacing.s)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }

                if items.isEmpty && isSearching {
                    VStack(spacing: theme.spacing.m) {
                        EmptyStateView(
                            spec: EmptyStateSpec(
                                icon: "magnifyingglass",
                                title: MoroL10n.BookmarkReading.noMatches,
                                message: "",
                                mascot: .curious
                            )
                        )
                        .frame(minHeight: 220)
                        .accessibilityIdentifier("bookmarks.noMatches")

                        if viewModel.hasMore, !viewModel.isOfflineSnapshot {
                            loadMoreControl
                        }
                    }
                    .transition(.opacity)
                } else {
                    ForEach(items.indexed(), id: \.element.id) { index, status in
                        let isNearBottom = !isSearching && items.count - index <= 3
                        let rowActions = buildPostActions(for: status)
                        PostSwipeRow(
                            rowID: status.id,
                            previousRowID: index > 0 ? items[index - 1].id : nil,
                            nextRowID: index + 1 < items.count ? items[index + 1].id : nil,
                            status: status,
                            actions: rowActions,
                            coordinator: swipeCoordinator
                        ) {
                            TimelinePostRow(
                                status: status,
                                threadContext: .none,
                                translationAPIClient: apiClient,
                                accountCache: cacheManager.accountCache,
                                actions: rowActions
                            )
                        } divider: {
                            MoroDivider()
                        }
                        .id(status.id)
                        .transition(.opacity)
                        .onAppear {
                            if isNearBottom {
                                Task { await viewModel.loadMore() }
                            }
                        }
                    }

                    if isSearching, viewModel.hasMore, !viewModel.isOfflineSnapshot {
                        loadMoreControl
                    } else if viewModel.hasMore || viewModel.isLoadingMore || viewModel.loadMoreFailed {
                        PaginationFooter(
                            isLoadingMore: viewModel.isLoadingMore,
                            didFail: viewModel.loadMoreFailed,
                            onRetry: { Task { await viewModel.loadMore() } }
                        )
                    }
                }
            }
            .animation(reduceMotion ? nil : AnimationTokens.easing.easeOutMD, value: viewModel.transientErrorMessage)
            .animation(reduceMotion ? nil : AnimationTokens.easing.easeOutMD, value: items.isEmpty && isSearching)
            .moroReadableColumn()
        }
        .postTextCollapseContainer(
            coordinator: textCollapseCoordinator,
            bottomOverlayPadding: 12,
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
        .background(theme.colors.surfaceBase)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await viewModel.refresh() }
        }
    }

    private var loadMoreControl: some View {
        HStack {
            Spacer(minLength: 0)
            if viewModel.isLoadingMore {
                MoroMascotView(expression: .thinking, size: 32)
            } else {
                MoroStateActionButton(
                    title: viewModel.loadMoreFailed ? MoroL10n.Common.loadMoreRetry : MoroL10n.BookmarkReading.loadMore,
                    style: .subtle,
                    systemImage: viewModel.loadMoreFailed ? "arrow.clockwise" : nil,
                    accessibilityIdentifier: "bookmarks.loadMore"
                ) {
                    Task { await viewModel.loadMore() }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, theme.spacing.m)
    }

    private var handlers: PostInteractionHandlers {
        PostInteractionHandlers(
            interactionService: interactionService,
            actionSurface: actionSurface,
            postMenuActionCenter: postMenuActionCenter,
            apiClient: apiClient,
            appState: appState,
            router: router,
            onRemoveStatus: { id in viewModel.removeStatus(id: id) }
        )
    }

    private func buildPostActions(for status: Status) -> PostActions {
        var actions = handlers.buildPostActions(
            for: status,
            onPollVote: { pollID, choices in
                await viewModel.votePoll(pollID: pollID, choices: choices)
            }
        )
        actions.onBookmark = {
            if status.displayStatus.bookmarked {
                Task { await viewModel.removeBookmark(status) }
            } else {
                handlers.handleBookmark(status)
            }
        }
        return actions
    }
}

#Preview {
    let appState = AppState()
    return NavigationStack {
        BookmarksView(apiClient: MastodonClient(authInterceptor: AuthInterceptor(tokenProvider: appState)))
    }
    .environmentObject(appState)
    .moroTheme(MoroTheme())
}
