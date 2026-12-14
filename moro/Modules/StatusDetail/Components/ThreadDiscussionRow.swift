import SwiftUI

/// Determines which adjacent thread discussion rows directly touch one another for
/// synchronized rounded-corner morphing during horizontal post swipes.
@MainActor
enum ThreadSwipeNeighbors {
    struct Pair: Equatable, Sendable {
        let previousID: String?
        let nextID: String?
    }

    static func neighborIDs(
        at index: Int,
        in rows: [ThreadReadingRow],
        collapsedIDs: Set<String>
    ) -> Pair {
        guard rows.indices.contains(index) else {
            return Pair(previousID: nil, nextID: nil)
        }
        let row = rows[index]
        let rowShowsBranch = row.showsBranchControl(isCollapsed: collapsedIDs.contains(row.id))

        let previousID: String?
        if index > 0 {
            let previous = rows[index - 1]
            let sameGroup = previous.item.replyGroup == row.item.replyGroup
            let previousShowsBranch = previous.showsBranchControl(
                isCollapsed: collapsedIDs.contains(previous.id)
            )
            previousID = (sameGroup && !previousShowsBranch) ? previous.id : nil
        } else {
            previousID = nil
        }

        let nextID: String?
        if index + 1 < rows.count {
            let next = rows[index + 1]
            let sameGroup = next.item.replyGroup == row.item.replyGroup
            nextID = (sameGroup && !rowShowsBranch) ? next.id : nil
        } else {
            nextID = nil
        }

        return Pair(previousID: previousID, nextID: nextID)
    }
}

/// Replies keep their reading width; shared horizontal boundaries separate discussions.
struct ThreadDiscussionRow: View {
    @Environment(\.moroTheme) private var theme

    let row: ThreadReadingRow
    let endsGroup: Bool
    let isCollapsed: Bool
    let apiClient: MastodonAPI
    let accountCache: AccountCache
    let actions: PostActions
    let onToggleBranch: () -> Void
    var isHighlighted: Bool = false
    var swipeCoordinator: PostSwipeListCoordinator? = nil
    var previousRowID: String? = nil
    var nextRowID: String? = nil

    @State private var isRowElevated = false

    private var showsBranchControl: Bool { row.showsBranchControl(isCollapsed: isCollapsed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            postSection

            if showsBranchControl {
                Button {
                    // Content below this control changes; keep its current reading position.
                    var transaction = Transaction()
                    transaction.scrollContentOffsetAdjustmentBehavior = .disabled
                    withTransaction(transaction) { onToggleBranch() }
                } label: {
                    HStack(spacing: theme.spacing.s) {
                        Text(isCollapsed ? MoroL10n.ThreadReading.expand(row.replyCount) : MoroL10n.ThreadReading.collapse(row.replyCount))
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: theme.spacing.s)
                        Image(systemName: isCollapsed ? "chevron.down" : "chevron.up")
                            .fontWeight(.medium)
                            .accessibilityHidden(true)
                    }
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.textSecondary)
                    .padding(.horizontal, theme.spacing.contentHorizontalInset)
                    .padding(.vertical, theme.spacing.s)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ThreadBranchButtonStyle(pressedBackground: theme.colors.surfaceSubtle))
                .accessibilityIdentifier("thread.branch.\(row.id)")
            }

            if endsGroup {
                ThreadGroupDivider()
                    .padding(.vertical, theme.spacing.s)
            } else if showsBranchControl || swipeCoordinator == nil {
                MoroDivider(
                    leadingInset: showsBranchControl
                        ? theme.spacing.contentHorizontalInset
                        : theme.postReadingMetrics.timelineDividerInset,
                    trailingInset: theme.spacing.contentHorizontalInset
                )
            }
        }
        .zIndex(isRowElevated ? 10 : 0)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread.row.\(row.id)")
    }

    @ViewBuilder
    private var postSection: some View {
        if let swipeCoordinator {
            PostSwipeRow(
                rowID: row.id,
                previousRowID: previousRowID,
                nextRowID: nextRowID,
                status: row.item.status,
                actions: actions,
                coordinator: swipeCoordinator,
                reservesLeadingEdgeForSystemPop: true,
                onElevationChanged: { elevated in
                    isRowElevated = elevated
                }
            ) {
                ThreadPostRow(
                    status: row.item.status,
                    translationAPIClient: apiClient,
                    accountCache: accountCache,
                    actions: actions
                )
                .background(isHighlighted ? theme.colors.surfaceSubtle : Color.clear)
            } divider: {
                if showsBranchControl {
                    MoroDivider(
                        leadingInset: theme.spacing.contentHorizontalInset,
                        trailingInset: theme.spacing.contentHorizontalInset
                    )
                } else if !endsGroup {
                    MoroDivider(
                        leadingInset: theme.postReadingMetrics.timelineDividerInset,
                        trailingInset: theme.spacing.contentHorizontalInset
                    )
                }
            }
        } else {
            ThreadPostRow(
                status: row.item.status,
                translationAPIClient: apiClient,
                accountCache: accountCache,
                actions: actions
            )
            .background(isHighlighted ? theme.colors.surfaceSubtle : Color.clear)

            if showsBranchControl {
                MoroDivider(
                    leadingInset: theme.spacing.contentHorizontalInset,
                    trailingInset: theme.spacing.contentHorizontalInset
                )
            }
        }
    }
}

private struct ThreadBranchButtonStyle: ButtonStyle {
    let pressedBackground: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? pressedBackground : Color.clear)
    }
}

struct ThreadGroupDivider: View {
    @Environment(\.moroTheme) private var theme

    var body: some View {
        Rectangle()
            .fill(theme.colors.textSecondary.opacity(0.24))
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}
