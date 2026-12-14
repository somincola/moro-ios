//
//  FavouritesView.swift
//  moro
//
//  Favourited statuses list page.
//

import SwiftUI

struct FavouritesRouteView: View {
    @Environment(\.activeAccountKey) private var accountKey
    let apiClient: MastodonAPI

    var body: some View {
        FavouritesView(apiClient: apiClient)
            .id(accountKey)
    }
}

struct FavouritesView: View {
    private let apiClient: MastodonAPI
    @StateObject private var viewModel: FavouritesViewModel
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

    init(apiClient: MastodonAPI) {
        self.apiClient = apiClient
        _viewModel = StateObject(wrappedValue: FavouritesViewModel(apiClient: apiClient))
        _interactionService = StateObject(wrappedValue: PostInteractionService(apiClient: apiClient))
        _postMenuActionCenter = StateObject(wrappedValue: PostMenuActionCenter(apiClient: apiClient))
    }

    var body: some View {
        ContentStateContainer(state: contentState) {
            contentList
        }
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
        .navigationTitle(MoroL10n.Favourites.navTitle)
        .navigationBarTitleDisplayMode(.inline)
        .background(theme.colors.surfaceBase)
        .task {
            await viewModel.loadInitial()
        }
    }

    private var contentState: ContentState {
        if viewModel.statuses.isEmpty, viewModel.isLoading {
            return .loading(.timeline)
        }
        if viewModel.statuses.isEmpty, case .error(let error) = viewModel.loadingState {
            return .error(
                ErrorStateSpec(
                    title: MoroL10n.Favourites.loadFailed,
                    message: MoroErrorCopy.message(for: error),
                    actionTitle: MoroL10n.Favourites.retry,
                    action: {
                        Task { await viewModel.refresh() }
                    }
                )
            )
        }
        if viewModel.statuses.isEmpty, !viewModel.hasMore {
            return .empty(
                EmptyStateSpec(
                    icon: "heart",
                    title: MoroL10n.Favourites.emptyTitle,
                    message: MoroL10n.Favourites.emptyMessage,
                    actionTitle: MoroL10n.Favourites.refresh,
                    action: {
                        Task { await viewModel.refresh() }
                    }
                )
            )
        }
        return .loaded
    }

    @ViewBuilder
    private var contentList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                if let transientErrorMessage = viewModel.transientErrorMessage {
                    MoroInlineNoticeBanner(
                        message: transientErrorMessage,
                        tone: .error,
                        actionTitle: MoroL10n.Favourites.retry,
                        action: { Task { await viewModel.refresh() } }
                    )
                    .padding(.horizontal, theme.spacing.m)
                    .padding(.vertical, theme.spacing.s)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }

                ForEach(viewModel.statuses.indexed(), id: \.element.id) { index, status in
                    let isNearBottom = viewModel.statuses.count - index <= 3
                    let rowActions = buildPostActions(for: status)
                    PostSwipeRow(
                        rowID: status.id,
                        previousRowID: index > 0 ? viewModel.statuses[index - 1].id : nil,
                        nextRowID: index + 1 < viewModel.statuses.count ? viewModel.statuses[index + 1].id : nil,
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

                if viewModel.hasMore || viewModel.isLoadingMore || viewModel.loadMoreFailed {
                    PaginationFooter(
                        isLoadingMore: viewModel.isLoadingMore,
                        didFail: viewModel.loadMoreFailed,
                        onRetry: { Task { await viewModel.loadMore() } }
                    )
                }
            }
            .animation(reduceMotion ? nil : AnimationTokens.easing.easeOutMD, value: viewModel.transientErrorMessage)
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
        .refreshable {
            await viewModel.refresh()
        }
        }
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
        actions.onLike = {
            if status.displayStatus.favourited {
                Task { await viewModel.removeFavourite(status) }
            } else {
                handlers.handleLike(status)
            }
        }
        return actions
    }
}

#Preview {
    let appState = AppState()
    let interceptor = AuthInterceptor(tokenProvider: appState)
    let client = MastodonClient(authInterceptor: interceptor)
    return NavigationStack {
        FavouritesView(apiClient: client)
    }
    .environmentObject(appState)
    .moroTheme(MoroTheme())
}
