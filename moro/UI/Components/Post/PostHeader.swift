//
//  PostHeader.swift
//  moro
//
//  Post header component for Boost/Reply/Mention context
//

import SwiftUI

/// Header component for Boost/Reply/Mention context
struct PostHeader: View {
    enum HeaderType {
        case boost(account: Account, onTap: (() -> Void)?)
        case reply(account: Account, inReplyToAccountID: String?, mentions: [Status.Mention]?, accountCache: AccountCache?, onUsernameTap: (() -> Void)?, onReplyToUserTap: ((Status.Mention) -> Void)?)
        case threadLink
        case followedTopics(tags: [String], onTagTap: ((String) -> Void)? = nil, accessibilityIdentifier: String? = nil)
    }
    
    let type: HeaderType
    
    @Environment(\.moroTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var readingMetrics: MoroPostReadingMetrics {
        theme.postReadingMetrics
    }
    
    var body: some View {
        switch type {
        case .boost(let account, let onTap):
            boostHeader(account: account, onTap: onTap)
        case .reply(let account, let inReplyToAccountID, let mentions, let accountCache, let onUsernameTap, let onReplyToUserTap):
            replyHeader(account: account, inReplyToAccountID: inReplyToAccountID, mentions: mentions, accountCache: accountCache, onUsernameTap: onUsernameTap, onReplyToUserTap: onReplyToUserTap)
        case .threadLink:
            threadLinkHeader
        case .followedTopics(let tags, let onTagTap, let accessibilityIdentifier):
            followedTopicsHeader(tags: tags, onTagTap: onTagTap, accessibilityIdentifier: accessibilityIdentifier)
        }
    }
    
    // MARK: - Boost Header
    
    @ViewBuilder
    private func boostHeader(account: Account, onTap: (() -> Void)?) -> some View {
        let metrics = readingMetrics
        if dynamicTypeSize.isAccessibilitySize {
            Button(action: { onTap?() }) {
                Label {
                    Text("\(account.displayNameFormatted) \(MoroL10n.Post.boosted)")
                        .font(metrics.contextHeaderFont)
                        .multilineTextAlignment(.leading)
                } icon: {
                    Image(systemName: "arrow.2.squarepath")
                        .font(metrics.contextIconFont)
                }
                .foregroundStyle(theme.colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(MoroL10n.Profile.openProfile(account.acct))
        } else {
            HStack(spacing: theme.spacing.hairline) {
                Image(systemName: "arrow.2.squarepath")
                    .font(metrics.contextIconFont)
                    .accessibilityHidden(true)

                Button(action: { onTap?() }) {
                    HStack(spacing: theme.spacing.hairline) {
                        MoroAvatar(
                            imageURL: account.avatarAnimatedURL,
                            staticImageURL: account.avatarURL,
                            initials: account.displayNameInitials, seed: account.placeholderSeed,
                            size: metrics.contextAvatarSize
                        )

                        AccountDisplayNameView(
                            account: account,
                            typography: .caption,
                            textColor: theme.colors.textSecondary,
                            lineLimit: 1,
                            fitsInlineWidth: true,
                            truncationMode: .tail,
                            minimumScaleFactor: 0.86,
                            allowsTightening: true,
                            fontOverride: metrics.contextHeaderFont,
                            uiFontOverride: metrics.contextHeaderUIFont
                        )
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(MoroL10n.Profile.openProfile(account.acct))

                Text(MoroL10n.Post.boosted)
                    .font(metrics.contextHeaderFont)

                Spacer()
            }
            .foregroundStyle(theme.colors.textSecondary)
        }
    }
    
    // MARK: - Reply Header
    
    @ViewBuilder
    private func replyHeader(account: Account, inReplyToAccountID: String?, mentions: [Status.Mention]?, accountCache: AccountCache?, onUsernameTap: (() -> Void)?, onReplyToUserTap: ((Status.Mention) -> Void)?) -> some View {
        let metrics = readingMetrics
        if dynamicTypeSize.isAccessibilitySize,
           let context = replyContext(
               account: account,
               inReplyToAccountID: inReplyToAccountID,
               mentions: mentions,
               accountCache: accountCache,
               onUsernameTap: onUsernameTap,
               onReplyToUserTap: onReplyToUserTap
           ) {
            Button(action: context.action) {
                Label {
                    Text("\(MoroL10n.Post.replyingTo) \(context.name)")
                        .font(metrics.contextHeaderFont)
                        .multilineTextAlignment(.leading)
                } icon: {
                    Image(systemName: "arrowshape.turn.up.left")
                        .font(metrics.contextIconFont)
                }
                .foregroundStyle(theme.colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        } else {
            regularReplyHeader(
                account: account,
                inReplyToAccountID: inReplyToAccountID,
                mentions: mentions,
                accountCache: accountCache,
                onUsernameTap: onUsernameTap,
                onReplyToUserTap: onReplyToUserTap,
                metrics: metrics
            )
        }
    }

    private func regularReplyHeader(account: Account, inReplyToAccountID: String?, mentions: [Status.Mention]?, accountCache: AccountCache?, onUsernameTap: (() -> Void)?, onReplyToUserTap: ((Status.Mention) -> Void)?, metrics: MoroPostReadingMetrics) -> some View {
        HStack(spacing: theme.spacing.hairline) {
            Image(systemName: "arrowshape.turn.up.left")
                .font(metrics.contextIconFont)
                .accessibilityHidden(true)

            Text(MoroL10n.Post.replyingTo)
                .font(metrics.contextHeaderFont)

            // Check if replying to self
            if let replyToAccountID = inReplyToAccountID,
               replyToAccountID == account.id {
                // Self-reply: show own avatar and display name (clickable)
                Button(action: { onUsernameTap?() }) {
                    HStack(spacing: theme.spacing.xs) {
                        MoroAvatar(
                            imageURL: account.avatarAnimatedURL,
                            staticImageURL: account.avatarURL,
                            initials: account.displayNameInitials, seed: account.placeholderSeed,
                            size: metrics.contextAvatarSize
                        )

                        AccountDisplayNameView(
                            account: account,
                            typography: .caption,
                            textColor: theme.colors.textSecondary,
                            lineLimit: 1,
                            fitsInlineWidth: true,
                            truncationMode: .tail,
                            minimumScaleFactor: 0.86,
                            allowsTightening: true,
                            fontOverride: metrics.contextHeaderFont,
                            uiFontOverride: metrics.contextHeaderUIFont
                        )
                    }
                }
                .buttonStyle(.plain)
            } else if let replyToAccountID = inReplyToAccountID,
                      let mention = mentions?.first(where: { $0.id == replyToAccountID }) {
                // Replying to someone else: try to get account info from cache (clickable)
                let cachedAccount = accountCache?.get(id: replyToAccountID)
                let avatarURL = cachedAccount?.avatarURL
                let displayName = cachedAccount?.displayNameFormatted
                    ?? formatMentionDisplayName(mention.username)

                Button(action: { onReplyToUserTap?(mention) }) {
                    HStack(spacing: theme.spacing.xs) {
                        MoroAvatar(
                            imageURL: cachedAccount?.avatarAnimatedURL,
                            staticImageURL: avatarURL,
                            initials: String(mention.username.prefix(2).uppercased()),
                            size: metrics.contextAvatarSize
                        )

                        if let cachedAccount {
                            AccountDisplayNameView(
                                account: cachedAccount,
                                typography: .caption,
                                textColor: theme.colors.textSecondary,
                                lineLimit: 1,
                                fitsInlineWidth: true,
                                truncationMode: .tail,
                                minimumScaleFactor: 0.86,
                                allowsTightening: true,
                                fontOverride: metrics.contextHeaderFont,
                                uiFontOverride: metrics.contextHeaderUIFont
                            )
                        } else {
                            Text(displayName)
                                .moroIdentityPrimaryLine()
                                .font(metrics.contextHeaderFont)
                                .foregroundStyle(theme.colors.textSecondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            } else if let firstMention = mentions?.first {
                // Fallback to first mention - try cache lookup (clickable)
                let cachedAccount = accountCache?.get(id: firstMention.id)
                let avatarURL = cachedAccount?.avatarURL
                let displayName = cachedAccount?.displayNameFormatted
                    ?? formatMentionDisplayName(firstMention.username)

                Button(action: { onReplyToUserTap?(firstMention) }) {
                    HStack(spacing: theme.spacing.xs) {
                        MoroAvatar(
                            imageURL: avatarURL,
                            initials: String(firstMention.username.prefix(2).uppercased()),
                            size: metrics.contextAvatarSize
                        )

                        if let cachedAccount {
                            AccountDisplayNameView(
                                account: cachedAccount,
                                typography: .caption,
                                textColor: theme.colors.textSecondary,
                                lineLimit: 1,
                                fitsInlineWidth: true,
                                truncationMode: .tail,
                                minimumScaleFactor: 0.86,
                                allowsTightening: true,
                                fontOverride: metrics.contextHeaderFont,
                                uiFontOverride: metrics.contextHeaderUIFont
                            )
                        } else {
                            Text(displayName)
                                .moroIdentityPrimaryLine()
                                .font(metrics.contextHeaderFont)
                                .foregroundStyle(theme.colors.textSecondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            Spacer()
        }
        .foregroundStyle(theme.colors.textSecondary)
    }
    
    // MARK: - Thread Link Header
    
    @ViewBuilder
    private var threadLinkHeader: some View {
        let metrics = readingMetrics
        HStack(spacing: theme.spacing.hairline) {
            Image(systemName: "arrow.up.left")
                .font(metrics.contextIconFont)
                .accessibilityHidden(true)
            
            Text(MoroL10n.PostHeader.threadContext)
                .font(metrics.contextHeaderFont)
            
            Spacer()
        }
        .foregroundStyle(theme.colors.textSecondary)
    }

    // MARK: - Followed Topics Header

    @ViewBuilder
    private func followedTopicsHeader(
        tags: [String],
        onTagTap: ((String) -> Void)?,
        accessibilityIdentifier: String?
    ) -> some View {
        let metrics = readingMetrics
        let isAccessibility = theme.dynamicTypeSize.isAccessibilitySize || dynamicTypeSize.isAccessibilitySize
        let header = PostCard.topicHeaderAttributedText(
            tags,
            accessibility: isAccessibility,
            linkColor: theme.colors.textSecondary,
            enablesLinks: onTagTap != nil
        )
        HStack(alignment: .firstTextBaseline, spacing: theme.spacing.hairline) {
            Image(systemName: "number")
                .font(metrics.contextIconFont)
                .accessibilityHidden(true)

            followedTopicsText(
                header: header,
                tags: tags,
                onTagTap: onTagTap,
                isAccessibility: isAccessibility,
                metrics: metrics,
                accessibilityIdentifier: accessibilityIdentifier
            )

            Spacer(minLength: 0)
        }
        .foregroundStyle(theme.colors.textSecondary)
    }

    @ViewBuilder
    private func followedTopicsText(
        header: (attributed: AttributedString, hasOverflow: Bool, accessibilityLabel: String),
        tags: [String],
        onTagTap: ((String) -> Void)?,
        isAccessibility: Bool,
        metrics: MoroPostReadingMetrics,
        accessibilityIdentifier: String?
    ) -> some View {
        let base = Text(header.attributed)
            .font(metrics.contextHeaderFont)
            .tint(theme.colors.textSecondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .lineLimit(2)
            .minimumScaleFactor(isAccessibility ? 0.85 : 1)
            .environment(
                \.openURL,
                OpenURLAction { url in
                    guard let name = PostCard.followedTopicName(from: url), let onTagTap else {
                        return .discarded
                    }
                    onTagTap(name)
                    return .handled
                }
            )
            .modifier(OptionalAccessibilityIdentifier(id: accessibilityIdentifier))

        if header.hasOverflow {
            base.accessibilityLabel(Text(verbatim: header.accessibilityLabel))
        } else {
            base
        }
    }
    
    // MARK: - Helpers
    
    /// Format username to look like a display name (capitalize first letter)
    private func formatMentionDisplayName(_ username: String) -> String {
        guard !username.isEmpty else { return username }
        return username.prefix(1).uppercased() + username.dropFirst()
    }

    private func replyContext(
        account: Account,
        inReplyToAccountID: String?,
        mentions: [Status.Mention]?,
        accountCache: AccountCache?,
        onUsernameTap: (() -> Void)?,
        onReplyToUserTap: ((Status.Mention) -> Void)?
    ) -> (name: String, action: () -> Void)? {
        if inReplyToAccountID == account.id {
            return (account.displayNameFormatted, { onUsernameTap?() })
        }

        let mention = inReplyToAccountID.flatMap { replyID in
            mentions?.first(where: { $0.id == replyID })
        } ?? mentions?.first

        guard let mention else { return nil }
        let cachedAccount = accountCache?.get(id: mention.id)
        let name = cachedAccount?.displayNameFormatted
            ?? formatMentionDisplayName(mention.username)
        return (name, { onReplyToUserTap?(mention) })
    }
}

private struct OptionalAccessibilityIdentifier: ViewModifier {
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
