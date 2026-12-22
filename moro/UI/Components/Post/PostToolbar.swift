//
//  PostToolbar.swift
//  moro
//
//  Post toolbar component with primary actions and compact utility actions.
//

import SwiftUI

private enum PostToolbarMetrics {
    static let minBarHeight: CGFloat = 44
    static let iconSize: CGFloat = 18
}

/// Post toolbar component with action buttons
struct PostToolbar: View {
    let status: Status
    var isOwnPost: Bool = false
    var isMutingUser: Bool? = nil
    var isBlockingUser: Bool? = nil
    var allowsBoostOverride: Bool? = nil
    var onReply: (() -> Void)? = nil
    var onLongPressReply: (() -> Void)? = nil
    var onBoost: (() -> Void)? = nil
    var onLongPressBoost: (() -> Void)? = nil
    var onQuote: (() -> Void)? = nil
    var onLike: (() -> Void)? = nil
    var onLongPressLike: (() -> Void)? = nil
    var onBookmark: (() -> Void)? = nil
    var onLongPressBookmark: (() -> Void)? = nil
    var onShare: (() -> Void)? = nil
    var onCopyLink: (() -> Void)? = nil
    var onCopyText: (() -> Void)? = nil
    var onOpenInBrowser: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    var onMuteUser: (() -> Void)? = nil
    var onBlockUser: (() -> Void)? = nil
    var onBlockAndReport: (() -> Void)? = nil
    var onReport: (() -> Void)? = nil
    var onPin: (() -> Void)? = nil
    var onDeleteAndRedraft: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var showCounts: Bool = true
    var showsMoreButton: Bool = true
    var accessibilityIDPrefix: String? = nil
    var accessibilityIDSuffix: String? = nil

    @Environment(\.moroTheme) private var theme
    @Environment(\.settingsContext) private var settingsContext
    @ObservedObject private var settings = AppSettings.shared

    private var enablesMultiAccountLongPress: Bool {
        PostToolbarLongPressBehavior.resolved(
            isEnabled: settings.postToolbarLongPressEnabled,
            accountCount: settingsContext.accountSessions.count
        ) == .accountPicker
    }

    var body: some View {
        // Equal-width lanes: each primary action button occupies a 1/4 share of
        // the bar (minus the trailing "more" button's intrinsic width) and is
        // pinned to its lane's leading edge. When a counter goes 0→1 or 9→10
        // the new digits push into the lane's trailing whitespace instead of
        // shifting neighbouring icons. The "more" button sits at the very
        // right edge so the row still reads as Twitter-style chrome.
        HStack(spacing: 0) {
            if showsMoreButton {
                replyButton.frame(maxWidth: .infinity, alignment: .leading)
                boostButton.frame(maxWidth: .infinity, alignment: .leading)
                likeButton.frame(maxWidth: .infinity, alignment: .leading)
                bookmarkButton.frame(maxWidth: .infinity, alignment: .leading)
                moreButton
            } else {
                replyButton
                Spacer(minLength: 0)
                boostButton
                Spacer(minLength: 0)
                likeButton
                Spacer(minLength: 0)
                bookmarkButton
            }
        }
        .frame(maxWidth: .infinity, minHeight: PostToolbarMetrics.minBarHeight)
        .contentShape(Rectangle())
        .onTapGesture {}
        // Post chrome should remain stable at accessibility sizes; the content
        // itself still receives the user's full Dynamic Type preference.
        .dynamicTypeSize(.xSmall ... .xxxLarge)
    }

    // MARK: - Actions

    private func accessibilityIdentifier(for action: String) -> String? {
        guard let prefix = accessibilityIDPrefix, let suffix = accessibilityIDSuffix else { return nil }
        return "\(prefix).\(action).\(suffix)"
    }

    private var replyButton: some View {
        AnimatedActionButton(
            role: .reply,
            activeIcon: theme.icons.systemName(for: .postReply, active: true),
            inactiveIcon: theme.icons.systemName(for: .postReply, active: false),
            isActive: false,
            activeColor: theme.colors.primary500,
            inactiveColor: theme.colors.textSecondary,
            count: showCounts ? status.repliesCount : 0,
            isDisabled: false,
            action: { onReply?() },
            onLongPress: enablesMultiAccountLongPress ? onLongPressReply : nil,
            longPressAccessibilityLabel: MoroL10n.MultiAccountAction.accessibilityReplyWithAccount,
            accessibilityLabel: MoroL10n.StatusAction.reply,
            iconSize: PostToolbarMetrics.iconSize,
            minHitHeight: PostToolbarMetrics.minBarHeight
        )
        .modifier(PostToolbarAccessibilityIdentifier(id: accessibilityIdentifier(for: "reply")))
    }

    private var boostButton: some View {
        let canBoost = allowsBoostOverride ?? status.allowsReblogAction
        return AnimatedActionButton(
            role: .boost,
            activeIcon: theme.icons.systemName(for: .postBoost, active: true),
            inactiveIcon: theme.icons.systemName(for: .postBoost, active: false),
            isActive: status.reblogged,
            activeColor: theme.colors.boostActive,
            inactiveColor: canBoost ? theme.colors.textSecondary : theme.colors.textTertiary,
            count: showCounts ? status.reblogsCount : 0,
            isDisabled: !canBoost,
            action: { onBoost?() },
            onLongPress: enablesMultiAccountLongPress ? onLongPressBoost : nil,
            longPressAccessibilityLabel: MultiAccountPostAction.boost.accessibilityActionTitle,
            accessibilityLabel: status.reblogged ? MoroL10n.StatusAction.unboost : MoroL10n.StatusAction.boost,
            iconSize: PostToolbarMetrics.iconSize,
            minHitHeight: PostToolbarMetrics.minBarHeight
        )
        .modifier(PostToolbarAccessibilityIdentifier(id: accessibilityIdentifier(for: "boost")))
    }

    private var likeButton: some View {
        AnimatedActionButton(
            role: .like,
            activeIcon: theme.icons.systemName(for: .postLike, active: true),
            inactiveIcon: theme.icons.systemName(for: .postLike, active: false),
            isActive: status.favourited,
            activeColor: theme.colors.error,
            inactiveColor: theme.colors.textSecondary,
            count: showCounts ? status.favouritesCount : 0,
            isDisabled: false,
            action: { onLike?() },
            onLongPress: enablesMultiAccountLongPress ? onLongPressLike : nil,
            longPressAccessibilityLabel: MultiAccountPostAction.favourite.accessibilityActionTitle,
            accessibilityLabel: status.favourited ? MoroL10n.StatusAction.unfavourite : MoroL10n.StatusAction.favourite,
            iconSize: PostToolbarMetrics.iconSize,
            minHitHeight: PostToolbarMetrics.minBarHeight
        )
        .modifier(PostToolbarAccessibilityIdentifier(id: accessibilityIdentifier(for: "favourite")))
    }

    private var bookmarkButton: some View {
        AnimatedActionButton(
            role: .bookmark,
            activeIcon: theme.icons.systemName(for: .postBookmark, active: true),
            inactiveIcon: theme.icons.systemName(for: .postBookmark, active: false),
            isActive: status.bookmarked,
            activeColor: theme.colors.bookmarkActive,
            inactiveColor: theme.colors.textSecondary,
            count: 0,
            isDisabled: false,
            action: { onBookmark?() },
            onLongPress: enablesMultiAccountLongPress ? onLongPressBookmark : nil,
            longPressAccessibilityLabel: MultiAccountPostAction.bookmark.accessibilityActionTitle,
            accessibilityLabel: status.bookmarked ? MoroL10n.StatusAction.unbookmark : MoroL10n.StatusAction.bookmark,
            iconSize: PostToolbarMetrics.iconSize,
            minHitHeight: PostToolbarMetrics.minBarHeight
        )
        .modifier(PostToolbarAccessibilityIdentifier(id: accessibilityIdentifier(for: "bookmark")))
    }

    private var moreButton: some View {
        StatusMoreButton(
            status: status,
            isOwnPost: isOwnPost,
            isMutingUser: isMutingUser,
            isBlockingUser: isBlockingUser,
            onShare: onShare,
            onCopyLink: onCopyLink,
            onCopyText: onCopyText,
            onOpenInBrowser: onOpenInBrowser,
            onQuote: onQuote,
            onEdit: onEdit,
            onMuteUser: onMuteUser,
            onBlockUser: onBlockUser,
            onBlockAndReport: onBlockAndReport,
            onReport: onReport,
            onPin: onPin,
            onDeleteAndRedraft: onDeleteAndRedraft,
            onDelete: onDelete,
            iconSize: PostToolbarMetrics.iconSize,
            accessibilityIdentifier: accessibilityIdentifier(for: "more")
        )
        .accessibilityLabel(Text(MoroL10n.StatusAction.more))
    }
}

private struct PostToolbarAccessibilityIdentifier: ViewModifier {
    let id: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}
