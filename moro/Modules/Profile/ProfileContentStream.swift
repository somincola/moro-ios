//
//  ProfileContentStream.swift
//  moro
//
//  Isolated status stream for one profile tab.
//

import SwiftUI

/// Equatable on tab and view model: the profile re-renders on every scroll frame (header
/// stretch, sticky tabs), and without this the closure input made every row list re-diff
/// per frame. Content changes still arrive through `@ObservedObject` and the environment.
struct ProfileContentStream: View, Equatable {
    nonisolated static func == (lhs: ProfileContentStream, rhs: ProfileContentStream) -> Bool {
        MainActor.assumeIsolated { lhs.viewModel === rhs.viewModel && lhs.tab == rhs.tab }
    }

    @Environment(\.moroTheme) private var theme
    @Environment(\.cacheManager) private var cacheManager

    @ObservedObject var viewModel: ProfileViewModel
    let tab: ProfileViewModel.Tab

    let apiClient: MastodonAPI
    let postActions: (Status) -> PostActions

    @StateObject private var swipeCoordinator = PostSwipeListCoordinator()

    var body: some View {
        let statuses = viewModel.displayedStatuses(for: tab)
        let contentID = viewModel.contentID(for: tab)
        Group {
            if tab == .media {
                // The grid owns laziness for its tiles. An outer lazy stack would also
                // estimate the height of the entire grid while its pages are changing.
                VStack(spacing: 0) {
                    contentRows(statuses.filter { !$0.displayStatus.mediaAttachments.isEmpty }, for: contentID)
                }
            } else {
                LazyVStack(spacing: 0) {
                    if tab == .posts && !viewModel.pinnedStatuses.isEmpty {
                        PinnedStatusSection(viewModel: viewModel, translationAPIClient: apiClient,
                                            accountCache: cacheManager.accountCache, postActions: postActions)

                        pinnedSectionSeparator
                    }
                    contentRows(statuses, for: contentID)
                }
            }
        }
        .background(theme.colors.surfaceBase)
    }

    private var pinnedSectionSeparator: some View {
        VStack(spacing: 0) {
            MoroDivider()
            theme.colors.surfaceSubtle
                .frame(height: theme.spacing.s)
            MoroDivider()
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func contentRows(_ statuses: [Status], for contentID: ProfileViewModel.TabContentID) -> some View {
        switch contentState(isEmpty: statuses.isEmpty) {
        case .loading(let skeletonStyle):
            if tab == .media {
                ProfileMediaGallery(content: .loading)
            } else {
                ContentSkeletonView(style: skeletonStyle)
            }
        case .empty(let spec):
            EmptyStateView(spec: spec)
                .frame(minHeight: 320)
        case .error(let spec):
            ErrorStateView(spec: spec)
                .frame(minHeight: 320)
        case .loaded:
            if tab == .media {
                if !statuses.isEmpty {
                    ProfileMediaGallery(content: .posts(statuses, actions: postActions))
                    if viewModel.selectedTab == tab, viewModel.hasMore(for: tab), !viewModel.didFailLoadMore(tab) {
                        Color.clear
                            .frame(height: 1)
                            .accessibilityHidden(true)
                            .id(viewModel.maxID(for: tab))
                            .onScrollVisibilityChange(threshold: 0.1) { visible in
                                if visible { Task { await viewModel.loadMore(ifCurrent: contentID) } }
                            }
                    }
                }
            } else {
                listRows(statuses, for: contentID)
            }
            paginationFooter(isEmpty: statuses.isEmpty, for: contentID)
        }
    }

    private func listRows(_ statuses: [Status], for contentID: ProfileViewModel.TabContentID) -> some View {
        ForEach(statuses.indexed(), id: \.element.id) {
            index, status in
            let prefetchWindowSize = 2
            let isNearBottom = statuses.count - index <= 3
            let rowActions = postActions(status)

            PostSwipeRow(
                rowID: status.id,
                previousRowID: index > 0 ? statuses[index - 1].id : nil,
                nextRowID: index + 1 < statuses.count ? statuses[index + 1].id : nil,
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
                .onChange(of: viewModel.selectedTab == tab, initial: true) { _, active in
                    if active {
                        loadVisibleStatus(status, index: index, prefetchWindowSize: prefetchWindowSize,
                                          isNearBottom: isNearBottom, contentID: contentID)
                    }
                }
            } divider: {
                MoroDivider()
            }
            .id(status.id)
        }
    }

    @ViewBuilder
    private func paginationFooter(isEmpty: Bool, for contentID: ProfileViewModel.TabContentID) -> some View {
        if isEmpty && viewModel.hasMore(for: tab) && !viewModel.didFailLoadMore(tab) {
            // Replies are filtered from server pages of posts. Keep paging when an
            // otherwise full page contains no replies, instead of showing a false end.
            let canContinue = viewModel.selectedTab == tab && viewModel.displayedStatuses(for: tab).isEmpty
                && viewModel.shouldAutomaticallyContinueEmptyPage(for: tab)
            if canContinue || viewModel.isLoadingMore(tab) {
                HStack {
                    Spacer(minLength: 0)
                    MoroMascotView(expression: .thinking, size: 32)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 64)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(MoroL10n.Search.loading))
                .task(id: viewModel.maxID(for: tab)) {
                    if canContinue { await viewModel.loadMore(ifCurrent: contentID) }
                }
            } else {
                HStack {
                    Spacer(minLength: 0)
                    MoroStateActionButton(
                        title: MoroL10n.Topics.loadMore,
                        style: .subtle,
                        accessibilityIdentifier: "profile.loadMoreEmptyPage"
                    ) {
                        requestMore(for: contentID)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, theme.spacing.m)
            }
        } else if viewModel.isLoadingMore(tab) || viewModel.didFailLoadMore(tab) {
            PaginationFooter(
                isLoadingMore: viewModel.isLoadingMore(tab),
                didFail: viewModel.didFailLoadMore(tab),
                onRetry: { requestMore(for: contentID) }
            )
        }
    }

    private func contentState(isEmpty: Bool) -> ContentState {
        switch viewModel.tabLoadState(for: tab) {
        case .notLoaded, .loading:
            return .loading(.timeline)
        case .error(let message):
            return .error(
                ErrorStateSpec(
                    title: MoroL10n.Timeline.loadFailed,
                    message: message,
                    actionTitle: MoroL10n.Timeline.retry,
                    action: retrySelectedTab
                )
            )
        case .loaded:
            if isEmpty && !viewModel.hasMore(for: tab) && !(tab == .posts && !viewModel.pinnedStatuses.isEmpty) {
                return .empty(emptyStateSpec)
            }
            return .loaded
        }
    }

    private var emptyStateSpec: EmptyStateSpec {
        if viewModel.selectedFeaturedTag != nil {
            return EmptyStateSpec(icon: "number", title: MoroL10n.ProfileEditing.filteredEmpty,
                message: "#\(viewModel.selectedFeaturedTag ?? "")", actionTitle: MoroL10n.ProfileEditing.clearFilter,
                action: { Task { await viewModel.selectFeaturedTag(nil) } })
        }
        switch tab {
        case .posts:
            return EmptyStateSpec(
                icon: "square.and.pencil",
                title: MoroL10n.Profile.emptyPostsTitle,
                message: MoroL10n.Profile.emptyPostsMessage
            )
        case .replies:
            return EmptyStateSpec(
                icon: "bubble.left.and.bubble.right",
                title: MoroL10n.Profile.emptyRepliesTitle,
                message: MoroL10n.Profile.emptyRepliesMessage
            )
        case .media:
            return EmptyStateSpec(
                icon: "photo.on.rectangle",
                title: MoroL10n.Profile.emptyMediaTitle,
                message: MoroL10n.Profile.emptyMediaMessage
            )
        }
    }

    private func loadVisibleStatus(
        _ status: Status,
        index: Int,
        prefetchWindowSize: Int,
        isNearBottom: Bool,
        contentID: ProfileViewModel.TabContentID
    ) {
        Task {
            guard contentID == viewModel.selectedContentID else { return }
            if index < prefetchWindowSize {
                await StatusDetailPrefetchCoordinator.shared.prefetchStatusAndQuoteIfNeeded(
                    for: status.displayStatus,
                    apiClient: apiClient,
                    threadCache: cacheManager.threadCache,
                    accountCache: cacheManager.accountCache
                )
            }
            if isNearBottom {
                await viewModel.loadMore(ifCurrent: contentID)
            }
        }
    }

    private func retrySelectedTab() {
        Task { await viewModel.retryTab(tab) }
    }

    private func requestMore(for contentID: ProfileViewModel.TabContentID) {
        Task { await viewModel.loadMore(ifCurrent: contentID) }
    }
}
