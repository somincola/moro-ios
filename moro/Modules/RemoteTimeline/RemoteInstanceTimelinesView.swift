//
//  RemoteInstanceTimelinesView.swift
//  moro
//
//  Manage saved remote Mastodon instances and browse their public local timelines
//  with automatic cross-instance resolution for interactions and profiles.
//

import SwiftUI
import UIKit

struct RemoteInstanceManagerView: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.appRouter) private var router
    @ObservedObject private var settings = AppSettings.shared

    let apiClient: MastodonAPI
    @State private var showAddSheet = false

    var body: some View {
        Group {
            if settings.savedRemoteInstances.isEmpty {
                EmptyStateView(
                    spec: EmptyStateSpec(
                        icon: "globe.americas",
                        title: MoroL10n.RemoteTimeline.emptyTitle,
                        message: MoroL10n.RemoteTimeline.emptyMessage,
                        actionTitle: MoroL10n.RemoteTimeline.addAction,
                        action: { showAddSheet = true },
                        actionProminent: true
                    )
                )
            } else {
                List {
                    ForEach(settings.savedRemoteInstances, id: \.self) { domain in
                        Button {
                            router.navigate(to: .remoteInstanceTimeline(domain: domain))
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "globe.americas")
                                    .moroScaledFont(size: 16, weight: .regular)
                                    .foregroundStyle(theme.colors.themeTint)
                                    .frame(width: 24)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(domain)
                                        .font(theme.typography.body.weight(.semibold))
                                        .foregroundStyle(theme.colors.textPrimary)
                                        .lineLimit(1)
                                    Text(MoroL10n.RemoteTimeline.localTimelineSubtitle)
                                        .font(theme.typography.caption)
                                        .foregroundStyle(theme.colors.textSecondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 0)

                                Image(systemName: "chevron.right")
                                    .moroScaledFont(size: 12, weight: .semibold)
                                    .foregroundStyle(theme.colors.textTertiary)
                            }
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(theme.colors.surfaceBase)
                        .listRowSeparatorTint(theme.colors.borderSubtle)
                        .accessibilityIdentifier("remoteInstances.row.\(domain)")
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                settings.removeRemoteInstance(domain)
                            } label: {
                                Label(MoroL10n.Common.delete, systemImage: "trash")
                            }
                        }
                    }
                    .onMove { source, destination in
                        settings.moveRemoteInstances(from: source, to: destination)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                }
                .listStyle(.plain)
                .moroReadableListMargins()
                .scrollContentBackground(.hidden)
                .background(theme.colors.surfaceBase)
            }
        }
        .background(theme.colors.surfaceBase)
        .navigationTitle(MoroL10n.RemoteTimeline.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddSheet = true
                } label: {
                    Label(MoroL10n.RemoteTimeline.addAction, systemImage: "plus")
                }
                .accessibilityIdentifier("remoteInstances.add")
            }
        }
        .sheet(isPresented: $showAddSheet) {
            AddRemoteInstanceSheet { addedDomain in
                showAddSheet = false
                router.navigate(to: .remoteInstanceTimeline(domain: addedDomain))
            }
            .moroNavigationSheetSurface(detents: [.large])
        }
    }
}

private struct AddRemoteInstanceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.moroTheme) private var theme
    @ObservedObject private var settings = AppSettings.shared

    let onAdded: (String) -> Void

    @State private var domainInput = ""
    @State private var isVerifying = false
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    private let remoteClient = RemoteInstanceTimelineClient()
    private let suggestedDomains = [
        "mastodon.social",
        "mas.to",
        "hachyderm.io",
        "mstdn.jp",
        "m.cmx.im",
    ]

    private var normalizedInput: String? {
        RemoteInstanceTimelineClient.normalizeDomain(domainInput)
    }

    var body: some View {
        NavigationStack {
            MoroSettingsList {
                Section {
                    TextField(MoroL10n.RemoteTimeline.domainPlaceholder, text: $domainInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.done)
                        .focused($isFocused)
                        .onSubmit { Task { await verifyAndAdd() } }
                        .accessibilityIdentifier("remoteInstances.add.input")

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.circle")
                            .font(theme.typography.caption)
                            .foregroundStyle(theme.colors.error)
                    }
                } header: {
                    MoroSettingsSectionHeader(title: MoroL10n.RemoteTimeline.domainSection)
                } footer: {
                    Text(MoroL10n.RemoteTimeline.domainHint)
                }

                let availableSuggestions = suggestedDomains.filter { !settings.savedRemoteInstances.contains($0) }
                if !availableSuggestions.isEmpty {
                    Section {
                        ForEach(availableSuggestions, id: \.self) { suggestion in
                            Button {
                                domainInput = suggestion
                                errorMessage = nil
                                Task { await verifyAndAdd() }
                            } label: {
                                HStack {
                                    Text(suggestion)
                                        .font(theme.typography.body)
                                        .foregroundStyle(theme.colors.textPrimary)
                                    Spacer()
                                    Image(systemName: "plus.circle")
                                        .foregroundStyle(theme.colors.themeTint)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(isVerifying)
                        }
                    } header: {
                        MoroSettingsSectionHeader(title: MoroL10n.RemoteTimeline.suggestedSection)
                    }
                }
            }
            .moroSettingsListChrome()
            .navigationTitle(MoroL10n.RemoteTimeline.addTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    MoroToolbarButton(MoroL10n.Common.cancel, kind: .close) {
                        dismiss()
                    }
                    .disabled(isVerifying)
                }
                ToolbarItem(placement: .confirmationAction) {
                    MoroToolbarButton(MoroL10n.RemoteTimeline.addAction, kind: .confirm) {
                        Task { await verifyAndAdd() }
                    }
                    .disabled(isVerifying || normalizedInput == nil)
                    .accessibilityIdentifier("remoteInstances.add.confirm")
                }
            }
            .overlay {
                if isVerifying {
                    ZStack {
                        theme.colors.textPrimary.opacity(0.12).ignoresSafeArea()
                        ProgressView()
                            .padding(20)
                            .background(.ultraThinMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
            .onAppear {
                isFocused = true
            }
        }
        .interactiveDismissDisabled(isVerifying)
    }

    private func verifyAndAdd() async {
        guard let domain = normalizedInput else {
            errorMessage = MoroL10n.RemoteTimeline.invalidDomain
            return
        }
        errorMessage = nil
        isVerifying = true
        defer { isVerifying = false }

        do {
            _ = try await remoteClient.fetchInstancePreview(domain: domain)
            if let saved = settings.addRemoteInstance(domain) {
                AppFeedbackCenter.shared.showSuccess(MoroL10n.RemoteTimeline.added(saved))
                onAdded(saved)
            }
        } catch {
            errorMessage = MoroL10n.RemoteTimeline.unreachableError
        }
    }
}

struct RemoteInstanceTimelineView: View {
    private let apiClient: MastodonAPI
    let domain: String

    @StateObject private var viewModel: RemoteInstanceTimelineViewModel
    @StateObject private var interactionService: PostInteractionService
    @StateObject private var actionSurface = PostActionSurfaceCenter()
    private struct RemoteSyncOverlayState: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let target: String?
    }

    @StateObject private var postMenuActionCenter: PostMenuActionCenter
    @StateObject private var swipeCoordinator = PostSwipeListCoordinator()
    @StateObject private var textCollapseCoordinator = PostTextCollapseCoordinator()
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cacheManager) private var cacheManager
    @Environment(\.appRouter) private var router
    @EnvironmentObject private var appState: AppState
    @State private var activeSyncOverlay: RemoteSyncOverlayState?
    @State private var activeNavigationTask: Task<Void, Never>?
    @State private var inFlightActionStatusIDs: Set<String> = []

    init(domain: String, apiClient: MastodonAPI) {
        self.domain = RemoteInstanceTimelineClient.normalizeDomain(domain) ?? domain
        self.apiClient = apiClient
        _viewModel = StateObject(
            wrappedValue: RemoteInstanceTimelineViewModel(domain: domain, apiClient: apiClient)
        )
        _interactionService = StateObject(wrappedValue: PostInteractionService(apiClient: apiClient))
        _postMenuActionCenter = StateObject(wrappedValue: PostMenuActionCenter(apiClient: apiClient))
    }

    private var isSaved: Bool {
        settings.savedRemoteInstances.contains(domain)
    }

    var body: some View {
        ContentStateContainer(state: contentState) {
            timelineList
        }
        .modifier(
            PostInteractionSheets(
                actionSurface: actionSurface,
                interactionService: interactionService,
                apiClient: apiClient,
                onConfirmDelete: { _, _ in }
            )
        )
        .background(theme.colors.surfaceBase)
        .navigationTitle(domain)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if isSaved {
                        Button(role: .destructive) {
                            settings.removeRemoteInstance(domain)
                            AppFeedbackCenter.shared.showInfo(MoroL10n.RemoteTimeline.removed(domain))
                        } label: {
                            Label(MoroL10n.RemoteTimeline.removeAction, systemImage: "bookmark.slash")
                        }
                    } else {
                        Button {
                            if let saved = settings.addRemoteInstance(domain) {
                                AppFeedbackCenter.shared.showSuccess(MoroL10n.RemoteTimeline.added(saved))
                            }
                        } label: {
                            Label(MoroL10n.RemoteTimeline.saveAction, systemImage: "bookmark")
                        }
                    }

                    if let url = URL(string: "https://\(domain)") {
                        Button {
                            router.navigate(to: .webPreview(url))
                        } label: {
                            Label(MoroL10n.RemoteTimeline.openInBrowser, systemImage: "safari")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel(MoroL10n.StatusAction.more)
            }
        }
        .task {
            await viewModel.loadInitial()
        }
        .overlay {
            if let overlay = activeSyncOverlay {
                RemoteSyncLoadingOverlay(
                    title: overlay.title,
                    target: overlay.target,
                    hint: MoroL10n.RemoteTimeline.syncingHint,
                    onCancel: cancelActiveNavigationSync
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(50)
            }
        }
        .animation(
            reduceMotion ? nil : .smooth(duration: 0.2),
            value: activeSyncOverlay?.id
        )
        .onDisappear {
            cancelActiveNavigationSync()
        }
    }

    private var isLoadingMore: Bool {
        if case .loadingMore = viewModel.loadingState { return true }
        return false
    }

    private var contentState: ContentState {
        if viewModel.statuses.isEmpty, case .loading = viewModel.loadingState {
            return .loading(.timeline)
        }
        if viewModel.statuses.isEmpty, case .error(let error) = viewModel.loadingState {
            return .error(
                ErrorStateSpec(
                    title: MoroL10n.RemoteTimeline.loadFailed,
                    message: MoroErrorCopy.message(for: error),
                    actionTitle: MoroL10n.Lists.retry,
                    action: { Task { await viewModel.loadInitial() } }
                )
            )
        }
        if viewModel.statuses.isEmpty {
            return .empty(
                EmptyStateSpec(
                    icon: "globe.americas",
                    title: MoroL10n.RemoteTimeline.timelineEmptyTitle,
                    message: MoroL10n.RemoteTimeline.timelineEmptyMessage,
                    actionTitle: MoroL10n.Timeline.refresh,
                    action: { Task { await viewModel.refresh() } }
                )
            )
        }
        return .loaded
    }

    @ViewBuilder
    private var timelineList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                if viewModel.feedKind == .trendingFallback {
                    HStack(spacing: 8) {
                        Image(systemName: "flame")
                            .moroScaledFont(size: 12, weight: .medium)
                            .foregroundStyle(theme.colors.textSecondary)
                        Text(MoroL10n.RemoteTimeline.trendingFallbackNotice)
                            .font(theme.typography.caption)
                            .foregroundStyle(theme.colors.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, theme.spacing.contentHorizontalInset)
                    .padding(.vertical, 10)
                    .background(theme.colors.surfaceBase)

                    MoroDivider()
                }

                if viewModel.refreshFailed {
                    TimelineCachedContentNotice { Task { await viewModel.refresh() } }
                }

                ForEach(viewModel.statuses.indexed(), id: \.element.id) { index, status in
                    let isNearBottom = viewModel.statuses.count - index <= 3
                    let rowActions = buildRemotePostActions(for: status)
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
                    .onAppear {
                        if isNearBottom {
                            Task { await viewModel.loadMore() }
                        }
                    }
                }

                PaginationFooter(
                    isLoadingMore: isLoadingMore,
                    didFail: viewModel.loadMoreFailed,
                    onRetry: { Task { await viewModel.loadMore() } }
                )
            }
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
        .refreshable {
            await viewModel.refresh()
        }
        }
    }

    private func buildRemotePostActions(for status: Status) -> PostActions {
        let remoteID = status.displayStatus.id
        let navHandlers = PostNavigationActionCenter.Handlers(
            onAvatarTap: { openRemoteAccount(status.displayStatus.account) },
            onUsernameTap: { openRemoteAccount(status.displayStatus.account) },
            onImageTap: { url in router.navigate(to: .mediaPreview(url: url)) },
            onMentionTap: { _, url in
                openRemoteAccountLookup(url)
                return true
            },
            onHashtagTap: { tag, _ in router.navigate(to: .hashtag(tag)) },
            onQuotedStatusTap: { quoted in openRemoteStatus(quoted) },
            onBoostUserTap: { openRemoteAccount(status.account) },
            onReplyToUserTap: { mention in openRemoteAccountLookup(mention.url) },
            onTapDetail: { openRemoteStatus(status) }
        )

        return PostActions(
            navigation: navHandlers,
            onLike: {
                performResolvedAction(for: status, showsBlockingOverlay: false) { resolved in
                    let session = FeedCoordinator.shared.currentSession
                    let updated: Status
                    if resolved.favourited {
                        updated = try await apiClient.unfavouriteStatus(id: resolved.id)
                    } else {
                        updated = try await apiClient.favouriteStatus(id: resolved.id)
                    }
                    guard session == FeedCoordinator.shared.currentSession,
                          updated.displayStatus.id == resolved.id else { return }
                    viewModel.applyUpdatedStatus(updated, forRemoteStatusID: remoteID)
                    FeedCoordinator.shared.publishUpdate(.post(updated), interaction: .init(updated.displayStatus, action: .favourite))
                }
            },
            onLongPressLike: {
                actionSurface.presentMultiAccountAction(
                    MultiAccountActionRequest(
                        status: status.displayStatus,
                        action: .favourite,
                        sourceHost: domain
                    ) { _ in
                        do {
                            guard let resolved = await RemoteStatusResolver.resolveStatus(status, using: apiClient) else {
                                return nil
                            }
                            let session = FeedCoordinator.shared.currentSession
                            let updated: Status
                            if resolved.favourited {
                                updated = try await apiClient.unfavouriteStatus(id: resolved.id)
                            } else {
                                updated = try await apiClient.favouriteStatus(id: resolved.id)
                            }
                            guard session == FeedCoordinator.shared.currentSession,
                                  updated.displayStatus.id == resolved.id else {
                                return updated.displayStatus.favourited
                            }
                            viewModel.applyUpdatedStatus(updated, forRemoteStatusID: remoteID)
                            FeedCoordinator.shared.publishUpdate(.post(updated), interaction: .init(updated.displayStatus, action: .favourite))
                            return updated.displayStatus.favourited
                        } catch {
                            return nil
                        }
                    }
                )
            },
            onBoost: {
                performResolvedAction(for: status, showsBlockingOverlay: false) { resolved in
                    let session = FeedCoordinator.shared.currentSession
                    let updated: Status
                    if resolved.reblogged {
                        updated = try await apiClient.unreblogStatus(id: resolved.id)
                    } else {
                        updated = try await apiClient.reblogStatus(id: resolved.id)
                    }
                    guard session == FeedCoordinator.shared.currentSession,
                          updated.displayStatus.id == resolved.id else { return }
                    viewModel.applyUpdatedStatus(updated, forRemoteStatusID: remoteID)
                    FeedCoordinator.shared.publishUpdate(.post(updated), interaction: .init(updated.displayStatus, action: .boost))
                }
            },
            onLongPressBoost: {
                actionSurface.presentMultiAccountAction(
                    MultiAccountActionRequest(
                        status: status.displayStatus,
                        action: .boost,
                        sourceHost: domain
                    ) { _ in
                        do {
                            guard let resolved = await RemoteStatusResolver.resolveStatus(status, using: apiClient) else {
                                return nil
                            }
                            let session = FeedCoordinator.shared.currentSession
                            let updated: Status
                            if resolved.reblogged {
                                updated = try await apiClient.unreblogStatus(id: resolved.id)
                            } else {
                                updated = try await apiClient.reblogStatus(id: resolved.id)
                            }
                            guard session == FeedCoordinator.shared.currentSession,
                                  updated.displayStatus.id == resolved.id else {
                                return updated.displayStatus.reblogged
                            }
                            viewModel.applyUpdatedStatus(updated, forRemoteStatusID: remoteID)
                            FeedCoordinator.shared.publishUpdate(.post(updated), interaction: .init(updated.displayStatus, action: .boost))
                            return updated.displayStatus.reblogged
                        } catch {
                            return nil
                        }
                    }
                )
            },
            onQuote: {
                performResolvedAction(for: status, showsBlockingOverlay: true) { resolved in
                    guard resolved.displayStatus.permitsQuoteSubmission else {
                        AppFeedbackCenter.shared.showError(MoroL10n.Compose.accountSwitchQuoteDisallowed)
                        return
                    }
                    actionSurface.startQuote(from: resolved)
                }
            },
            onBookmark: {
                performResolvedAction(for: status, showsBlockingOverlay: false) { resolved in
                    let session = FeedCoordinator.shared.currentSession
                    let updated: Status
                    if resolved.bookmarked {
                        updated = try await apiClient.unbookmarkStatus(id: resolved.id)
                    } else {
                        updated = try await apiClient.bookmarkStatus(id: resolved.id)
                    }
                    guard session == FeedCoordinator.shared.currentSession,
                          updated.displayStatus.id == resolved.id else { return }
                    viewModel.applyUpdatedStatus(updated, forRemoteStatusID: remoteID)
                    FeedCoordinator.shared.publishUpdate(.post(updated), interaction: .init(updated.displayStatus, action: .bookmark))
                }
            },
            onLongPressBookmark: {
                actionSurface.presentMultiAccountAction(
                    MultiAccountActionRequest(
                        status: status.displayStatus,
                        action: .bookmark,
                        sourceHost: domain
                    ) { _ in
                        do {
                            guard let resolved = await RemoteStatusResolver.resolveStatus(status, using: apiClient) else {
                                return nil
                            }
                            let session = FeedCoordinator.shared.currentSession
                            let updated: Status
                            if resolved.bookmarked {
                                updated = try await apiClient.unbookmarkStatus(id: resolved.id)
                            } else {
                                updated = try await apiClient.bookmarkStatus(id: resolved.id)
                            }
                            guard session == FeedCoordinator.shared.currentSession,
                                  updated.displayStatus.id == resolved.id else {
                                return updated.displayStatus.bookmarked
                            }
                            viewModel.applyUpdatedStatus(updated, forRemoteStatusID: remoteID)
                            FeedCoordinator.shared.publishUpdate(.post(updated), interaction: .init(updated.displayStatus, action: .bookmark))
                            return updated.displayStatus.bookmarked
                        } catch {
                            return nil
                        }
                    }
                )
            },
            onReply: {
                performResolvedAction(for: status, showsBlockingOverlay: true) { resolved in
                    actionSurface.startReply(to: resolved)
                }
            },
            onLongPressReply: {
                actionSurface.presentMultiAccountReply(
                    MultiAccountReplyRequest(status: status.displayStatus) { account in
                        performResolvedAction(for: status, showsBlockingOverlay: true) { resolved in
                            actionSurface.startReply(to: resolved, initialPostingSessionID: account.sessionID)
                        }
                    }
                )
            },
            onLinkTap: { url in router.navigate(to: .webPreview(url)) },
            onTap: { openRemoteStatus(status) },
            isOwnPost: false
        )
    }

    private func cancelActiveNavigationSync() {
        activeNavigationTask?.cancel()
        activeNavigationTask = nil
        activeSyncOverlay = nil
    }

    private func openRemoteAccountLookup(_ url: URL) {
        guard activeNavigationTask == nil else { return }
        router.navigate(to: .accountLookup(url.absoluteString))
    }

    private func remoteHandleLabel(for account: Account) -> String {
        if account.acct.contains("@") {
            return "@\(account.acct)"
        }
        return "@\(account.username)@\(domain)"
    }

    private func openRemoteStatus(_ status: Status) {
        guard activeNavigationTask == nil else { return }
        if let cached = viewModel.cachedResolvedStatus(for: status) {
            router.navigate(to: .statusDetail(cached))
            return
        }

        let overlay = RemoteSyncOverlayState(
            title: MoroL10n.RemoteTimeline.syncingPost,
            target: domain
        )
        activeSyncOverlay = overlay
        activeNavigationTask = Task { @MainActor in
            defer {
                if activeSyncOverlay?.id == overlay.id {
                    activeSyncOverlay = nil
                    activeNavigationTask = nil
                }
            }
            let resolved = await viewModel.resolveStatus(status)
            guard !Task.isCancelled, activeSyncOverlay?.id == overlay.id else { return }
            activeSyncOverlay = nil
            activeNavigationTask = nil
            if let resolved {
                router.navigate(to: .statusDetail(resolved))
            } else if let url = status.displayStatus.url {
                router.navigate(to: .webPreview(url))
            } else {
                AppFeedbackCenter.shared.showError(MoroL10n.RemoteTimeline.resolveFailed)
            }
        }
    }

    private func openRemoteAccount(_ account: Account) {
        guard activeNavigationTask == nil else { return }
        if let cached = viewModel.cachedResolvedAccount(for: account) {
            router.navigate(to: .userProfile(cached))
            return
        }

        let overlay = RemoteSyncOverlayState(
            title: MoroL10n.RemoteTimeline.syncingAccount,
            target: remoteHandleLabel(for: account)
        )
        activeSyncOverlay = overlay
        activeNavigationTask = Task { @MainActor in
            defer {
                if activeSyncOverlay?.id == overlay.id {
                    activeSyncOverlay = nil
                    activeNavigationTask = nil
                }
            }
            let resolved = await viewModel.resolveAccount(account)
            guard !Task.isCancelled, activeSyncOverlay?.id == overlay.id else { return }
            activeSyncOverlay = nil
            activeNavigationTask = nil
            if let resolved {
                router.navigate(to: .userProfile(resolved))
            } else if let urlString = account.url, let url = URL(string: urlString) {
                router.navigate(to: .webPreview(url))
            } else {
                AppFeedbackCenter.shared.showError(MoroL10n.RemoteTimeline.resolveFailed)
            }
        }
    }

    private func performResolvedAction(
        for status: Status,
        showsBlockingOverlay: Bool,
        action: @escaping @MainActor (Status) async throws -> Void
    ) {
        let remoteID = status.displayStatus.id
        if showsBlockingOverlay {
            guard activeNavigationTask == nil else { return }
            if let cached = viewModel.cachedResolvedStatus(for: status) {
                Task { @MainActor in
                    do {
                        try await action(cached)
                    } catch {
                        AppFeedbackCenter.shared.showError(MoroErrorCopy.message(for: error))
                    }
                }
                return
            }

            let overlay = RemoteSyncOverlayState(
                title: MoroL10n.RemoteTimeline.syncingPost,
                target: domain
            )
            activeSyncOverlay = overlay
            activeNavigationTask = Task { @MainActor in
                defer {
                    if activeSyncOverlay?.id == overlay.id {
                        activeSyncOverlay = nil
                        activeNavigationTask = nil
                    }
                }
                let resolved = await viewModel.resolveStatus(status)
                guard !Task.isCancelled, activeSyncOverlay?.id == overlay.id else { return }
                activeSyncOverlay = nil
                activeNavigationTask = nil
                guard let resolved else {
                    AppFeedbackCenter.shared.showError(MoroL10n.RemoteTimeline.resolveFailed)
                    return
                }
                do {
                    try await action(resolved)
                } catch {
                    AppFeedbackCenter.shared.showError(MoroErrorCopy.message(for: error))
                }
            }
            return
        }

        guard inFlightActionStatusIDs.insert(remoteID).inserted else { return }
        let isUncached = viewModel.cachedResolvedStatus(for: status) == nil
        if isUncached {
            AppFeedbackCenter.shared.showInfo(MoroL10n.RemoteTimeline.syncingPost)
        }
        Task { @MainActor in
            defer { inFlightActionStatusIDs.remove(remoteID) }
            guard let resolved = await viewModel.resolveStatus(status) else {
                AppFeedbackCenter.shared.showError(MoroL10n.RemoteTimeline.resolveFailed)
                return
            }
            do {
                try await action(resolved)
            } catch {
                AppFeedbackCenter.shared.showError(MoroErrorCopy.message(for: error))
            }
        }
    }
}
