//
//  NotificationRow.swift
//  moro
//
//  Data-driven notification row layouts.
//

import SwiftUI
import UIKit

nonisolated enum NotificationQuotePresentation: Equatable {
    /// No quote preview shown (no quote, or `quotedUpdate` whose main target IS already the quoted post).
    case none
    /// Full-width lightweight quoted card below the main row (for `kind == .quote`).
    /// Never renders a second thumbnail when the quoting post already displays a trailing media thumbnail.
    case fullWidthCard(showsQuotedThumbnail: Bool)
    /// Single-line left-bar quote hint inside the summary for interaction notifications (like/boost/mention)
    /// so the row stays compact and never stacks two thumbnails side by side.
    case inlineHint
    /// Pending or unavailable quote placeholder.
    case placeholder(Status.QuoteState)

    static func resolve(kind: NotificationKind, status: Status) -> Self {
        guard kind != .quotedUpdate, let quote = status.quote else {
            return .none
        }
        guard let quoted = quote.displayableStatus?.displayStatus else {
            return .placeholder(quote.state)
        }
        if kind == .quote {
            let mainHasMedia = !status.mediaAttachments.isEmpty
            let quotedHasMedia = !quoted.mediaAttachments.isEmpty
            return .fullWidthCard(showsQuotedThumbnail: !mainHasMedia && quotedHasMedia)
        }
        return .inlineHint
    }
}

/// A wide, plain SwiftUI button can still fire on release after a horizontal drag
/// when no swipe action owns that direction. Require a tap for row navigation.
private struct NotificationNavigationStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onTapGesture { configuration.trigger() }
            .accessibilityRepresentation { Button(configuration).buttonStyle(.plain) }
    }
}

extension EnvironmentValues {
    /// Reports always go to the system browser, independent of the in-app link handler.
    @Entry var openNotificationReport = OpenURLAction { _ in .systemAction }
}

struct NotificationRow: View {
    @Environment(\.openNotificationReport) private var openReport
    let notification: NotificationDisplayItem
    var reportURL: URL? = nil
    var onAvatarTap: (() -> Void)? = nil
    var onStatusTap: ((Status) -> Void)? = nil
    var onAccountTap: (() -> Void)? = nil
    var onActorsTap: (() -> Void)? = nil
    var onAcceptFollowRequest: (() -> Void)? = nil
    var onRejectFollowRequest: (() -> Void)? = nil
    var isAcceptingFollowRequest: Bool = false
    var isRejectingFollowRequest: Bool = false
    var statusTapAccessibilityIdentifier: String? = nil
    var postActions: PostActions? = nil

    @Environment(\.moroTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    private var reading: MoroPostReadingMetrics { theme.postReadingMetrics }
    private var identityLineHeight: CGFloat { ceil(reading.displayNameUIFont.lineHeight) + 2 }
    private var needsWideTextColumn: Bool {
        theme.dynamicTypeSize.isAccessibilitySize || theme.postFontSize >= .extraLarge
    }

    private enum Metrics {
        static let leadingSize: CGFloat = 44
        static let actionIconSize: CGFloat = 22
        static let actorAvatarSize: CGFloat = 30
        static let thumbnailSize: CGFloat = 76
    }

    private var kind: NotificationKind { notification.kind }
    private var descriptor: NotificationPresentationDescriptor { kind.descriptor }
    private var primaryAccount: Account? { notification.presentationAccount }
    private var isMultiActorNotification: Bool { notification.actorCount > 1 }
    private var additionalActorCount: Int { max(notification.actorCount - 1, 0) }
    private var isReply: Bool { kind == .mention && notification.status?.inReplyToID != nil }
    private var actionText: String { kind.actionText(isReply: isReply) }
    private var effectiveStatusTarget: Status? { notification.effectiveStatusTarget }

    private var subtleMetaColor: Color {
        colorScheme == .dark ? theme.colors.textSecondary : theme.colors.textTertiary
    }

    private var resolvedIconName: String {
        if UIImage(systemName: descriptor.iconName) != nil {
            return descriptor.iconName
        }
        return UIImage(systemName: "bell.fill") != nil ? "bell.fill" : "bell"
    }

    private var iconColor: Color {
        switch descriptor.accent {
        case .favourite:
            return Color(hex: 0xFF3B5C)
        case .reblog:
            return theme.colors.success
        case .quote:
            return theme.colors.primary600
        case .warning:
            return theme.colors.error
        case .standard:
            return theme.colors.textSecondary
        }
    }

    var body: some View {
        if let reportURL {
            Link(destination: reportURL) {
                rowContent.contentShape(Rectangle())
            }
            .buttonStyle(NotificationNavigationStyle())
            .environment(\.openURL, openReport)
            .accessibilityIdentifier("notifications.report.\(notification.id)")
        } else {
            rowContent
        }
    }

    private var showsPostToolbar: Bool {
        descriptor.layoutFamily == .personEvent
            && postActions != nil
            && notification.interactiveStatus != nil
    }

    private var rowContent: some View {
        Group {
            switch descriptor.layoutFamily {
            case .postAction:
                postActionRow
            case .personEvent:
                VStack(alignment: .leading, spacing: showsPostToolbar ? 2 : reading.contextBottomSpacing) {
                    personEventRow
                    if let postActions, let status = notification.interactiveStatus {
                        PostToolbar(
                            status: status,
                            isOwnPost: postActions.isOwnPost,
                            isMutingUser: postActions.menu?.isMutingUser,
                            isBlockingUser: postActions.menu?.isBlockingUser,
                            allowsBoostOverride: NotificationPostAction.boost.isAvailable(for: status),
                            onReply: postActions.onReply,
                            onLongPressReply: postActions.onLongPressReply,
                            onBoost: postActions.onBoost,
                            onLongPressBoost: postActions.onLongPressBoost,
                            onQuote: postActions.onQuote,
                            onLike: postActions.onLike,
                            onLongPressLike: postActions.onLongPressLike,
                            onBookmark: postActions.onBookmark,
                            onLongPressBookmark: postActions.onLongPressBookmark,
                            onShare: postActions.menu?.onShare,
                            onCopyLink: postActions.menu?.onCopyLink,
                            onCopyText: postActions.menu?.onCopyText,
                            onOpenInBrowser: postActions.menu?.onOpenInBrowser,
                            onEdit: postActions.onEdit,
                            onMuteUser: postActions.menu?.onMuteUser,
                            onBlockUser: postActions.menu?.onBlockUser,
                            onBlockAndReport: postActions.menu?.onBlockAndReport,
                            onReport: postActions.menu?.onReport,
                            onPin: postActions.onPin,
                            onDeleteAndRedraft: postActions.onDeleteAndRedraft,
                            onDelete: postActions.onDelete,
                            showCounts: true,
                            accessibilityIDPrefix: "notifications",
                            accessibilityIDSuffix: notification.id
                        )
                        .padding(.leading, Metrics.leadingSize + 12)
                    }
                }
            case .contentEvent:
                contentEventRow
            case .systemEvent:
                systemEventRow
            }
        }
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
        .padding(.top, reading.detailSectionSpacing + 4)
        .padding(.bottom, showsPostToolbar ? 2 : reading.detailSectionSpacing + 4)
    }

    // MARK: - Layout families

    private var postActionRow: some View {
        HStack(alignment: .top, spacing: 12) {
            semanticIconColumn

            VStack(alignment: .leading, spacing: 8) {
                trailingMediaLayout(status: effectiveStatusTarget) {
                    VStack(alignment: .leading, spacing: reading.contextBottomSpacing + 2) {
                        actorAvatarStrip
                        postActionSummary

                        if descriptor.showsStatusPreview, let status = effectiveStatusTarget {
                            inlineStatusSummary(status: status)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if descriptor.showsStatusPreview,
                   let status = effectiveStatusTarget,
                   case .fullWidthCard(let showsQuotedThumbnail) = NotificationQuotePresentation.resolve(
                       kind: kind,
                       status: status
                   ),
                   let quotedStatus = status.quote?.displayableStatus?.displayStatus
                {
                    fullWidthQuotedCard(
                        quotedStatus,
                        parentStatus: status,
                        showsThumbnail: showsQuotedThumbnail
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var personEventRow: some View {
        HStack(alignment: .top, spacing: 12) {
            personLeadingView

            trailingMediaLayout(status: effectiveStatusTarget) {
                VStack(alignment: .leading, spacing: reading.contextBottomSpacing) {
                    personHeader
                    actionLabel

                    if descriptor.showsStatusPreview, let status = effectiveStatusTarget {
                        inlineStatusSummary(status: status)
                    } else if hasCollectionContent {
                        collectionSummary
                    } else if let fallback = notification.fallback {
                        fallbackSummary(fallback, includesTitle: false)
                    }

                    if shouldShowFollowRequestActions {
                        followRequestActionRow
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var contentEventRow: some View {
        HStack(alignment: .top, spacing: 12) {
            contentEventLeadingView

            trailingMediaLayout(status: effectiveStatusTarget) {
                VStack(alignment: .leading, spacing: reading.contextBottomSpacing) {
                    personHeader
                    actionLabel

                    if descriptor.showsStatusPreview, let status = effectiveStatusTarget {
                        inlineStatusSummary(status: status)
                    } else if hasCollectionContent {
                        collectionSummary
                    } else if let fallback = notification.fallback {
                        fallbackSummary(fallback, includesTitle: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var actionLabel: some View {
        eventButton(part: "action") {
            styledAction(Text(actionText))
                .lineLimit(needsWideTextColumn ? nil : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func styledAction(_ text: Text) -> some View {
        text
            .font(reading.handleFont.weight(.medium))
            .foregroundStyle(theme.colors.textSecondary)
            .lineSpacing(1)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var systemEventRow: some View {
        HStack(alignment: .top, spacing: 12) {
            semanticIconColumn

            VStack(alignment: .leading, spacing: reading.contextBottomSpacing) {
                if kind == .adminReport {
                    reportSummary
                } else if let fallback = notification.fallback {
                    fallbackSummary(fallback, includesTitle: true)
                } else {
                    Text(actionText)
                        .font(reading.displayNameFont)
                        .foregroundStyle(theme.colors.textPrimary)

                    if let account = primaryAccount {
                        let layout = needsWideTextColumn
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                            : AnyLayout(HStackLayout(spacing: 4))
                        layout {
                            Text("@\(account.acct)")
                                .font(reading.contextHeaderFont)
                                .lineLimit(needsWideTextColumn ? nil : 1)
                            metaTime
                        }
                        .foregroundStyle(subtleMetaColor)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var reportSummary: some View {
        VStack(alignment: .leading, spacing: reading.contextBottomSpacing) {
            styledAction(Text("\(reportTitle) \(timestampWithSeparator)"))
            if let reason = notification.report?.notificationReason {
                Text(verbatim: reason)
                    .font(Font(reading.previewBodyUIFont))
                    .foregroundStyle(theme.colors.textSecondary)
            } else if notification.report == nil, let fallback = notification.fallback {
                fallbackSummary(fallback, includesTitle: false)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var reportTitle: Text {
        if let report = notification.report {
            var usernameStyle = AttributeContainer()
            usernameStyle.foregroundColor = theme.colors.textPrimary
            usernameStyle.inlinePresentationIntent = .stronglyEmphasized
            return Text(report.notificationTitle(usernameAttributes: usernameStyle))
        }
        let title = notification.fallback.map { plainText(fromHTML: $0.title) } ?? MoroL10n.Notifications.badgeReport
        return Text(verbatim: title)
    }

    // MARK: - Leading content

    @ViewBuilder
    private var contentEventLeadingView: some View {
        if effectiveStatusTarget != nil, primaryAccount != nil {
            personLeadingView
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: resolvedIconName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .frame(width: 18, height: 18)
                        .background(theme.colors.surfaceSubtle, in: Circle())
                        .overlay(Circle().stroke(theme.colors.surfaceBase, lineWidth: 2))
                        .offset(x: 3, y: 3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        } else {
            semanticIconColumn
        }
    }

    private var semanticIconColumn: some View {
        Image(systemName: resolvedIconName)
            .font(.system(size: Metrics.actionIconSize, weight: .semibold))
            .foregroundStyle(iconColor)
            .frame(width: Metrics.leadingSize, height: Metrics.leadingSize, alignment: .top)
            .padding(.top, 2)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var personLeadingView: some View {
        if let account = primaryAccount {
            Button(action: { onAvatarTap?() }) {
                MoroAvatar(
                    imageURL: account.avatarAnimatedURL,
                    staticImageURL: account.avatarURL,
                    initials: account.displayNameInitials, seed: account.placeholderSeed,
                    size: Metrics.leadingSize,
                    allowsAnimation: true
                )
            }
            .buttonStyle(NotificationNavigationStyle())
            .accessibilityLabel(MoroL10n.Notifications.accessibilityOpenProfile)
        } else {
            semanticIconColumn
        }
    }

    private var actorAvatarStrip: some View {
        Button(action: actorTapAction) {
            HStack(spacing: -7) {
                ForEach(Array(notification.accounts.prefix(3)), id: \.id) { account in
                    MoroAvatar(
                        imageURL: account.avatarAnimatedURL,
                        staticImageURL: account.avatarURL,
                        initials: account.displayNameInitials, seed: account.placeholderSeed,
                        size: Metrics.actorAvatarSize,
                        allowsAnimation: true
                    )
                    .overlay(
                        Circle()
                            .stroke(theme.colors.surfaceBase, lineWidth: 2)
                    )
                }

                if notification.actorCount > 3 {
                    Text("+\(notification.actorCount - 3)")
                        .font(reading.metadataSemiboldFont)
                        .foregroundStyle(theme.colors.textSecondary)
                        .padding(.horizontal, 5)
                        .frame(minWidth: Metrics.actorAvatarSize, minHeight: Metrics.actorAvatarSize)
                        .background(Capsule().fill(theme.colors.surfaceSubtle))
                        .overlay(Capsule().stroke(theme.colors.surfaceBase, lineWidth: 2))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotificationNavigationStyle())
        .accessibilityIdentifier("notifications.actors.\(notification.id)")
        .accessibilityLabel(
            isMultiActorNotification
                ? MoroL10n.Notifications.accessibilityActorList
                : MoroL10n.Notifications.accessibilityOpenProfile
        )
    }

    // MARK: - Actor text

    @ViewBuilder
    private var personHeader: some View {
        if let account = primaryAccount {
            let layout = needsWideTextColumn
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: reading.bylineLineSpacing))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 4))
            layout {
                // Keep the entire identity a single profile target. Allow the
                // handle to move below a long name before truncating either.
                Button(action: { onAccountTap?() }) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            actorDisplayName(account, usesIntrinsicWidth: true)
                            accountHandle(account, usesIntrinsicWidth: true)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: reading.bylineLineSpacing) {
                            actorDisplayName(account)
                            accountHandle(account)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(NotificationNavigationStyle())
                .layoutPriority(1)
                .accessibilityIdentifier("notifications.actor.\(notification.id)")

                eventButton(part: "time") {
                    if needsWideTextColumn {
                        Text(DateFormatting.relativeString(for: notification.createdAt))
                            .font(reading.metadataFont)
                            .foregroundStyle(subtleMetaColor)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        metaTime
                    }
                }
            }
            .frame(minHeight: identityLineHeight, alignment: .center)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 4) {
                Text(MoroL10n.Notifications.unknownUser)
                    .font(reading.secondaryActionFont)
                metaTime
            }
        }
    }

    @ViewBuilder
    private var postActionSummary: some View {
        if let account = primaryAccount {
            // The name opens the person (or the list of people); "liked your post · 2h"
            // describes the post, so it opens the post like its preview does.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 4) {
                    actorNameButton { actorDisplayName(account, usesIntrinsicWidth: true) }

                    eventButton(part: "action") { postActionAndTimeText(usesIntrinsicWidth: true) }
                }
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: identityLineHeight, alignment: .center)

                VStack(alignment: .leading, spacing: 2) {
                    actorNameButton { actorDisplayName(account) }

                    eventButton(part: "action") {
                        postActionAndTimeText()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func actorNameButton<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Button(action: actorTapAction) {
            label().contentShape(Rectangle())
        }
        .buttonStyle(NotificationNavigationStyle())
        .accessibilityIdentifier("notifications.actor.\(notification.id)")
    }

    /// The action text and the time open the post the notification is about, like its
    /// preview and thumbnail. Without a post (a follow, say) they fall back to the person.
    private func eventButton<Label: View>(part: String, @ViewBuilder label: () -> Label) -> some View {
        Button(action: eventTapAction) {
            label().contentShape(Rectangle())
        }
        .buttonStyle(NotificationNavigationStyle())
        .accessibilityIdentifier("notifications.\(part).\(notification.id)")
    }

    private func eventTapAction() {
        if let status = effectiveStatusTarget, let onStatusTap {
            onStatusTap(status)
        } else {
            actorTapAction()
        }
    }

    @ViewBuilder
    private func actorDisplayName(
        _ account: Account,
        usesIntrinsicWidth: Bool = false
    ) -> some View {
        let name = AccountDisplayNameView(
            account: account,
            typography: .bodyStrong,
            textColor: theme.colors.textPrimary,
            lineLimit: needsWideTextColumn && !usesIntrinsicWidth ? 2 : 1,
            truncationMode: .tail,
            allowsTightening: true,
            fontOverride: reading.displayNameFont,
            uiFontOverride: reading.displayNameUIFont
        )
        .frame(minHeight: identityLineHeight, alignment: .center)

        if usesIntrinsicWidth {
            name.fixedSize(horizontal: true, vertical: false)
        } else {
            name
        }
    }

    @ViewBuilder
    private func accountHandle(
        _ account: Account,
        usesIntrinsicWidth: Bool = false
    ) -> some View {
        let handle = Text("@\(account.acct)")
            .font(reading.contextHeaderFont)
            .foregroundStyle(subtleMetaColor)
            .lineLimit(needsWideTextColumn && !usesIntrinsicWidth ? 2 : 1)
            .truncationMode(.middle)

        if usesIntrinsicWidth {
            handle.fixedSize(horizontal: true, vertical: false)
        } else {
            handle
        }
    }

    @ViewBuilder
    private func postActionAndTimeText(usesIntrinsicWidth: Bool = false) -> some View {
        let text = (
            Text(postActionSecondaryText)
                .foregroundColor(theme.colors.textSecondary)
                + Text(" · \(DateFormatting.relativeString(for: notification.createdAt))")
                .foregroundColor(subtleMetaColor)
        )
            .font(reading.handleFont)
            .lineLimit(needsWideTextColumn ? nil : 2)
            .lineSpacing(1)
            .multilineTextAlignment(.leading)

        if usesIntrinsicWidth {
            text.fixedSize(horizontal: true, vertical: false)
        } else {
            text.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var postActionSecondaryText: String {
        if isMultiActorNotification {
            return MoroL10n.Notifications.actionMultiActor(additionalActorCount, actionText)
        }
        return actionText
    }

    private var timestampWithSeparator: Text {
        Text(verbatim: "·\u{00a0}\(DateFormatting.relativeString(for: notification.createdAt))")
            .font(reading.metadataFont)
            .foregroundStyle(subtleMetaColor)
    }

    private var metaTime: some View {
        timestampWithSeparator.lineLimit(1).fixedSize()
    }

    private func actorTapAction() {
        if isMultiActorNotification {
            onActorsTap?()
        } else if onAccountTap != nil {
            onAccountTap?()
        } else {
            onAvatarTap?()
        }
    }

    // MARK: - Status content

    @ViewBuilder
    private func trailingMediaLayout<Content: View>(
        status: Status?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let layout = needsWideTextColumn
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: reading.contextBottomSpacing))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)

            if let status, !status.mediaAttachments.isEmpty {
                if let onStatusTap {
                    Button {
                        onStatusTap(status)
                    } label: {
                        statusThumbnail(status)
                    }
                    .buttonStyle(NotificationNavigationStyle())
                    .padding(.top, 2)
                    .accessibilityLabel(
                        statusPreviewText(for: status) ?? actionText
                    )
                } else {
                    statusThumbnail(status)
                        .padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func inlineStatusSummary(status: Status) -> some View {
        let previewElements = statusPreviewElements(for: status)
        let quotePresentation = NotificationQuotePresentation.resolve(kind: kind, status: status)
        let lineLimit = kind == .mention ? 3 : 2

        let content = VStack(alignment: .leading, spacing: reading.contextBottomSpacing) {
            if let previewElements {
                compactPreviewText(
                    elements: previewElements,
                    font: reading.previewBodyUIFont,
                    textColor: theme.colors.textSecondary,
                    lineLimit: lineLimit
                )
            }

            switch quotePresentation {
            case .inlineHint:
                if let quotedStatus = status.quote?.displayableStatus?.displayStatus {
                    inlineQuoteHintRow(quotedStatus)
                }
            case .placeholder(let state):
                compactQuotePlaceholderBadge(for: state)
            case .fullWidthCard, .none:
                EmptyView()
            }

            if let metadata = statusPreviewMetadata(for: status, includesQuoteFallback: quotePresentation == .none) {
                Text(metadata)
                    .font(reading.metadataFont)
                    .foregroundStyle(subtleMetaColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())

        if let onStatusTap {
            Button {
                onStatusTap(status)
            } label: {
                content
            }
            .buttonStyle(NotificationNavigationStyle())
            .applyAccessibilityIdentifier(statusTapAccessibilityIdentifier)
        } else {
            content
        }
    }

    @ViewBuilder
    private func compactPreviewText(
        elements: [ContentElement],
        font: UIFont,
        textColor: Color,
        lineLimit: Int
    ) -> some View {
        if elements.containsCustomEmoji {
            let style = InlineTextStyle(
                textColor: textColor,
                linkColor: textColor,
                codeBackgroundColor: theme.colors.surfaceSubtle,
                codeFontSize: max(12, font.pointSize - 1),
                underlinesLinks: false,
                linksAreInteractive: false
            )
            let runs = InlineTextRunBuilder.runs(for: elements, style: style)
            InlineEmojiText(runs: runs, emojiSize: font.pointSize + 2)
                .font(Font(font))
                .foregroundStyle(textColor)
                .lineLimit(lineLimit)
                .lineSpacing(theme.postLineSpacing(base: 2, font: font))
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .allowsHitTesting(false)
                .accessibilityLabel(elements.plainTextValue)
        } else {
            Text(elements.plainTextValue)
                .font(Font(font))
                .foregroundStyle(textColor)
                .lineLimit(lineLimit)
                .lineSpacing(theme.postLineSpacing(base: 2, font: font))
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Ultra-lightweight single-line left-bar quote hint for interaction notifications
    /// (likes, boosts, mentions) so the row stays uncluttered beside a trailing thumbnail.
    private func inlineQuoteHintRow(_ quotedStatus: Status) -> some View {
        let authorName = quotedStatus.account.displayNameFormatted
        let quoteElements = statusPreviewElements(for: quotedStatus, includeEmptyFallback: false)
        let fallbackSummary: String? = quoteElements == nil && !quotedStatus.mediaAttachments.isEmpty
            ? MoroL10n.Post.quoteMediaCount(quotedStatus.mediaAttachments.count)
            : nil
        let textColor = subtleMetaColor

        let style = InlineTextStyle(
            textColor: textColor,
            linkColor: textColor,
            codeBackgroundColor: theme.colors.surfaceSubtle,
            codeFontSize: max(11, reading.contextHeaderUIFont.pointSize - 1),
            underlinesLinks: false,
            linksAreInteractive: false
        )
        var authorPrefix = AttributedString("\(authorName)：")
        authorPrefix.foregroundColor = theme.colors.textSecondary
        authorPrefix.inlinePresentationIntent = .stronglyEmphasized

        var runs: [InlineTextRun] = [.text(authorPrefix)]
        if let quoteElements {
            runs.append(contentsOf: InlineTextRunBuilder.runs(for: quoteElements, style: style))
        } else if let fallbackSummary {
            runs.append(.text(AttributedString(fallbackSummary)))
        } else {
            runs.append(.text(AttributedString(MoroL10n.Notifications.containsQuote)))
        }

        let hasEmoji = quoteElements?.containsCustomEmoji == true
        let accessibilityText = "\(authorName)：\(quoteElements?.plainTextValue ?? fallbackSummary ?? MoroL10n.Notifications.containsQuote)"

        return HStack(alignment: .center, spacing: 6) {
            Capsule()
                .fill(theme.colors.textTertiary.opacity(colorScheme == .dark ? 0.50 : 0.35))
                .frame(width: 2, height: reading.contextHeaderUIFont.lineHeight)
                .accessibilityHidden(true)

            Group {
                if hasEmoji {
                    InlineEmojiText(runs: runs, emojiSize: reading.contextHeaderUIFont.pointSize + 2)
                        .allowsHitTesting(false)
                } else {
                    Text(InlineTextRunBuilder.flattened(runs))
                }
            }
            .font(reading.contextHeaderFont)
            .foregroundStyle(textColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("notifications.quoteHint.\(notification.id)")
    }

    /// Full-width lightweight quoted card reserved for `kind == .quote` notifications.
    /// Placed below `trailingMediaLayout` so it spans the full content width and never shows
    /// a second thumbnail alongside the quoting post's own media.
    @ViewBuilder
    private func fullWidthQuotedCard(
        _ quotedStatus: Status,
        parentStatus: Status,
        showsThumbnail: Bool
    ) -> some View {
        let quoteElements = statusPreviewElements(for: quotedStatus, includeEmptyFallback: false)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let borderColor = colorScheme == .dark
            ? theme.colors.borderSubtle
            : theme.colors.textPrimary.opacity(0.10)

        let card = HStack(alignment: .top, spacing: 10) {
            if showsThumbnail {
                NotificationMediaThumbnail(
                    attachments: quotedStatus.mediaAttachments,
                    isSensitive: quotedStatus.sensitive,
                    isForceConcealed: quotedStatus.hasFilterMediaBlur(in: .notifications)
                        || quotedStatus.hasFilterWarning(in: .notifications),
                    size: 46
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 5) {
                    MoroAvatar(
                        imageURL: quotedStatus.account.avatarAnimatedURL,
                        staticImageURL: quotedStatus.account.avatarURL,
                        initials: quotedStatus.account.displayNameInitials,
                        seed: quotedStatus.account.placeholderSeed,
                        size: reading.quoteAvatarSize,
                        allowsAnimation: false
                    )

                    AccountDisplayNameView(
                        account: quotedStatus.account,
                        typography: .captionStrong,
                        textColor: theme.colors.textPrimary,
                        lineLimit: 1,
                        fitsInlineWidth: true,
                        truncationMode: .tail,
                        fontOverride: reading.quoteDisplayNameFont,
                        uiFontOverride: reading.quoteDisplayNameUIFont
                    )
                }

                if let quoteElements {
                    compactPreviewText(
                        elements: quoteElements,
                        font: reading.quoteMetaUIFont,
                        textColor: theme.colors.textSecondary,
                        lineLimit: 2
                    )
                } else if !quotedStatus.mediaAttachments.isEmpty {
                    Text(MoroL10n.Post.quoteMediaCount(quotedStatus.mediaAttachments.count))
                        .font(reading.metadataFont)
                        .foregroundStyle(subtleMetaColor)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(shape.fill(theme.colors.surfaceSubtle))
        .overlay(shape.strokeBorder(borderColor, lineWidth: 0.75))
        .clipShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notifications.quoteCard.\(notification.id)")

        if let onStatusTap {
            Button {
                onStatusTap(parentStatus)
            } label: {
                card
            }
            .buttonStyle(NotificationNavigationStyle())
        } else {
            card
        }
    }

    private func compactQuotePlaceholderBadge(for state: Status.QuoteState) -> some View {
        let icon = state == .pending ? "clock" : "quote.bubble"
        let title = state == .pending
            ? MoroL10n.Post.quotePendingTitle
            : MoroL10n.Post.quoteUnavailableTitle
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return HStack(spacing: 5) {
            Image(systemName: icon)
                .moroScaledFont(size: 11, weight: .medium)
            Text(title)
                .font(reading.metadataFont)
                .lineLimit(1)
        }
        .foregroundStyle(subtleMetaColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(shape.fill(theme.colors.surfaceSubtle))
        .overlay(shape.strokeBorder(theme.colors.borderSubtle, lineWidth: 0.75))
        .clipShape(shape)
    }

    private func statusThumbnail(_ status: Status) -> some View {
        NotificationMediaThumbnail(
            attachments: status.mediaAttachments,
            isSensitive: status.sensitive,
            isForceConcealed: status.hasFilterMediaBlur(in: .notifications)
                || status.hasFilterWarning(in: .notifications),
            size: Metrics.thumbnailSize
        )
    }

    private func statusPreviewElements(
        for status: Status,
        includeEmptyFallback: Bool = true
    ) -> [ContentElement]? {
        if let filterWarning = status.filterWarningBannerText(in: .notifications) {
            return [.text(filterWarning)]
        }
        let spoiler = status.spoilerText?
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !spoiler.isEmpty {
            return [.text(spoiler)]
        }

        let compacted = ContentParser.parseToElements(
            html: status.content,
            mentions: status.mentions,
            tags: status.tags,
            emojis: status.emojis,
            options: .statusBody
        )
        .compactedForInlinePreview

        if !compacted.isEmpty {
            return compacted
        }
        if includeEmptyFallback, status.mediaAttachments.isEmpty, status.quote == nil {
            return [.text(MoroL10n.Notifications.noTextContent)]
        }
        return nil
    }

    private func statusPreviewText(for status: Status) -> String? {
        statusPreviewElements(for: status)?.plainTextValue
    }

    private func statusPreviewMetadata(
        for status: Status,
        includesQuoteFallback: Bool = true
    ) -> String? {
        var segments: [String] = []
        if status.poll != nil {
            segments.append(MoroL10n.Notifications.containsPoll)
        }
        if includesQuoteFallback, status.quote?.displayableStatus != nil {
            segments.append(MoroL10n.Notifications.containsQuote)
        }
        return segments.isEmpty ? nil : segments.joined(separator: " · ")
    }

    // MARK: - Collection and fallback content

    private var hasCollectionContent: Bool {
        let name = notification.collection?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = notification.collection?.description?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false || description?.isEmpty == false
    }

    private var collectionSummary: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let name = notification.collection?.name, !name.isEmpty {
                Text(name)
                    .font(reading.secondaryActionFont)
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(1)
            }

            if let description = notification.collection?.description {
                let plainDescription = plainText(fromHTML: description)
                if !plainDescription.isEmpty {
                    Text(plainDescription)
                        .font(Font(reading.previewBodyUIFont))
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(2)
                }
            }
        }
    }

    private func fallbackSummary(
        _ fallback: NotificationFallback,
        includesTitle: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if includesTitle {
                Text(plainText(fromHTML: fallback.title))
                    .font(reading.displayNameFont)
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(2)
            }

            if let summary = fallback.summary {
                let plainSummary = plainText(fromHTML: summary)
                if !plainSummary.isEmpty {
                    Text(plainSummary)
                        .font(Font(reading.previewBodyUIFont))
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(3)
                }
            }

            if let details = fallback.details {
                let plainDetails = plainText(fromHTML: details)
                if !plainDetails.isEmpty, plainDetails != plainText(fromHTML: fallback.summary ?? "") {
                    Text(plainDetails)
                        .font(reading.metadataFont)
                        .foregroundStyle(subtleMetaColor)
                        .lineLimit(2)
                }
            }
        }
    }

    private func plainText(fromHTML html: String) -> String {
        ContentParser.parseToElements(html: html)
            .normalizedInlinePlainText
    }

    // MARK: - Follow request

    private var shouldShowFollowRequestActions: Bool {
        kind == .followRequest
            && notification.actorCount == 1
            && onAcceptFollowRequest != nil
            && onRejectFollowRequest != nil
    }

    private var followRequestActionRow: some View {
        let layout = theme.dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: theme.spacing.xs))
            : AnyLayout(HStackLayout(spacing: theme.spacing.s))
        return layout {
            Button {
                onAcceptFollowRequest?()
            } label: {
                HStack(spacing: 4) {
                    if isAcceptingFollowRequest {
                        ProgressView().scaleEffect(0.7)
                    } else {
                        Image(systemName: "checkmark")
                            .moroScaledFont(size: 11, weight: .semibold)
                    }
                    Text(MoroL10n.Notifications.accept)
                        .font(theme.typography.caption)
                        .fontWeight(.semibold)
                }
                .foregroundStyle(theme.colors.primary600)
                .padding(.horizontal, theme.spacing.s)
                .padding(.vertical, 6)
                .background(theme.colors.primary50)
                .clipShape(Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isAcceptingFollowRequest || isRejectingFollowRequest)
            .accessibilityLabel(MoroL10n.Notifications.acceptAccessibility)

            Button {
                onRejectFollowRequest?()
            } label: {
                HStack(spacing: 4) {
                    if isRejectingFollowRequest {
                        ProgressView().scaleEffect(0.7)
                    } else {
                        Image(systemName: "xmark")
                            .moroScaledFont(size: 11, weight: .semibold)
                    }
                    Text(MoroL10n.Notifications.reject)
                        .font(theme.typography.caption)
                        .fontWeight(.semibold)
                }
                .foregroundStyle(theme.colors.error)
                .padding(.horizontal, theme.spacing.s)
                .padding(.vertical, 6)
                .background(theme.colors.error.opacity(0.12))
                .clipShape(Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isAcceptingFollowRequest || isRejectingFollowRequest)
            .accessibilityLabel(MoroL10n.Notifications.rejectAccessibility)

            if !theme.dynamicTypeSize.isAccessibilitySize { Spacer() }
        }
    }
}

private extension View {
    @ViewBuilder
    func applyAccessibilityIdentifier(_ identifier: String?) -> some View {
        if let identifier {
            accessibilityIdentifier(identifier)
        } else {
            self
        }
    }
}

#Preview {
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
        followersCount: 0,
        followingCount: 0,
        statusesCount: 0
    )
    let notification = NotificationItem(
        id: "1",
        type: "mention",
        createdAt: Date().addingTimeInterval(-3600),
        account: account,
        status: nil
    )

    ScrollView {
        NotificationRow(notification: NotificationDisplayItem(from: notification))
    }
    .moroTheme(MoroTheme())
}
