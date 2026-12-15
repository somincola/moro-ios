//
//  PinnedStatusSection.swift
//  moro
//
//  Native timeline rows for a profile's pinned statuses.
//

import SwiftUI

struct PinnedStatusSection: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Status equality is ID-only. Observe the source here so an interaction on the same
    // pinned post invalidates its row without replacing the row or its animation state.
    @ObservedObject var viewModel: ProfileViewModel
    var translationAPIClient: MastodonAPI? = nil
    var accountCache: AccountCache? = nil
    var postActions: (Status) -> PostActions = { _ in .empty }

    @State private var showsAllPinnedStatuses: Bool
    @StateObject private var swipeCoordinator = PostSwipeListCoordinator()

    init(
        viewModel: ProfileViewModel,
        translationAPIClient: MastodonAPI? = nil,
        accountCache: AccountCache? = nil,
        postActions: @escaping (Status) -> PostActions = { _ in .empty },
        initiallyExpanded: Bool = false
    ) {
        self.viewModel = viewModel
        self.translationAPIClient = translationAPIClient
        self.accountCache = accountCache
        self.postActions = postActions
        _showsAllPinnedStatuses = State(initialValue: initiallyExpanded)
    }

    private var stablePinnedStatuses: [Status] {
        PinnedStatusSectionState.deduplicated(viewModel.pinnedStatuses, id: { $0.id })
    }

    private var visiblePinnedStatuses: [Status] {
        PinnedStatusSectionState.visibleStatuses(
            stablePinnedStatuses,
            showsAll: showsAllPinnedStatuses
        )
    }

    private var statusIDs: [String] {
        stablePinnedStatuses.map(\.id)
    }

    private var hiddenStatusCount: Int {
        PinnedStatusSectionState.hiddenCount(
            totalCount: stablePinnedStatuses.count,
            showsAll: showsAllPinnedStatuses
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader

            ForEach(Array(visiblePinnedStatuses.enumerated()), id: \.element.id) {
                index, status in
                let rowActions = postActions(status)
                PostSwipeRow(
                    rowID: status.id,
                    previousRowID: index > 0 ? visiblePinnedStatuses[index - 1].id : nil,
                    nextRowID: index + 1 < visiblePinnedStatuses.count ? visiblePinnedStatuses[index + 1].id : nil,
                    status: status,
                    actions: rowActions,
                    coordinator: swipeCoordinator
                ) {
                    TimelinePostRow(
                        status: status,
                        threadContext: .none,
                        translationAPIClient: translationAPIClient,
                        accountCache: accountCache,
                        actions: rowActions
                    )
                } divider: {
                    if index < visiblePinnedStatuses.count - 1 {
                        MoroDivider()
                    }
                }
                .id(status.id)
                .transition(.opacity)
            }

            if hiddenStatusCount > 0 {
                revealButton
            }
        }
        .background(theme.colors.surfaceBase)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("profile.pinnedPosts")
        .onChange(of: statusIDs) { previousIDs, newIDs in
            if previousIDs != newIDs {
                showsAllPinnedStatuses = false
            }
        }
    }

    private var sectionHeader: some View {
        HStack(spacing: theme.spacing.s) {
            Image(systemName: "pin.fill")
                .font(theme.postReadingMetrics.metadataMediumFont)
                .foregroundStyle(theme.colors.primary500)

            Text(MoroL10n.PinnedPosts.title)
                .font(theme.postReadingMetrics.displayNameFont)
                .fontWeight(.semibold)
                .foregroundStyle(theme.colors.textPrimary)

            Text("\(stablePinnedStatuses.count)")
                .font(theme.postReadingMetrics.metadataFont)
                .monospacedDigit()
                .foregroundStyle(theme.colors.textSecondary)
                .padding(.horizontal, theme.spacing.hairline)
                .padding(.vertical, theme.spacing.micro)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.colors.surfaceSubtle)
                )

            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.spacing.m)
        .padding(.top, theme.spacing.m)
        .padding(.bottom, theme.spacing.xs)
        .accessibilityElement(children: .combine)
    }

    private var revealButton: some View {
        VStack(spacing: 0) {
            MoroDivider(leadingInset: theme.postReadingMetrics.timelineDividerInset)

            Button {
                withAnimation(reduceMotion ? nil : AnimationTokens.easing.easeOutMD) {
                    showsAllPinnedStatuses = true
                }
            } label: {
                HStack(spacing: theme.spacing.s) {
                    Text(MoroL10n.PinnedPosts.viewAll)
                        .font(Font(theme.postReadingMetrics.sectionTabUIFont).weight(.semibold))

                    Image(systemName: "chevron.down")
                        .font(theme.postReadingMetrics.metadataMediumFont)
                }
                .foregroundStyle(theme.colors.primary500)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, theme.spacing.m)
                .padding(.vertical, theme.spacing.sm)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("profile.pinnedPosts.viewAll")
        }
    }
}

enum PinnedStatusSectionState {
    static func deduplicated<Element>(
        _ elements: [Element],
        id: (Element) -> String
    ) -> [Element] {
        var seenIDs = Set<String>()
        return elements.filter { seenIDs.insert(id($0)).inserted }
    }

    static func visibleStatuses<Element>(
        _ elements: [Element],
        showsAll: Bool
    ) -> [Element] {
        showsAll ? elements : Array(elements.prefix(1))
    }

    static func hiddenCount(totalCount: Int, showsAll: Bool) -> Int {
        showsAll ? 0 : max(totalCount - 1, 0)
    }
}

#Preview("Pinned statuses — collapsed") {
    ScrollView {
        PinnedStatusSection(viewModel: pinnedStatusPreviewModel())
    }
    .moroTheme(MoroTheme())
}

#Preview("Pinned statuses — expanded") {
    ScrollView {
        PinnedStatusSection(
            viewModel: pinnedStatusPreviewModel(),
            initiallyExpanded: true
        )
    }
    .moroTheme(MoroTheme())
}

private let pinnedStatusPreviewStatuses: [Status] = {
    let account = Account(
        id: "1",
        username: "testuser",
        acct: "testuser@mastodon.social",
        displayName: "Test User",
        note: "",
        avatar: "",
        avatarStatic: "",
        header: "",
        headerStatic: "",
        followersCount: 100,
        followingCount: 50,
        statusesCount: 200
    )

    return [
        Status(
            id: "1",
            content: "<p>First pinned status with important profile information.</p>",
            createdAt: Date(),
            account: account,
            mediaAttachments: [],
            favouritesCount: 42,
            reblogsCount: 12,
            repliesCount: 5,
            bookmarked: false,
            favourited: false,
            reblogged: false
        ),
        Status(
            id: "2",
            content: "<p>Second pinned status, revealed on demand.</p>",
            createdAt: Date().addingTimeInterval(-3600),
            account: account,
            mediaAttachments: [],
            favouritesCount: 28,
            reblogsCount: 8,
            repliesCount: 3,
            bookmarked: false,
            favourited: false,
            reblogged: false
        ),
    ]
}()

@MainActor private func pinnedStatusPreviewModel() -> ProfileViewModel {
    let client = MastodonClient(authInterceptor: AuthInterceptor(tokenProvider: AppState()))
    let model = ProfileViewModel(apiClient: client, accountID: "1")
    model.pinnedStatuses = pinnedStatusPreviewStatuses
    return model
}
