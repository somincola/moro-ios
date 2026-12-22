//
//  PostCard.swift
//  moro
//
//  Timeline post card following Moro's flat, reading-first design.
//  Uses modular components: PostHeader, PostAuthorInfo, PostContent, PostToolbar
//

import SwiftUI

struct PostCard: View {
    /// How to display thread-related UI elements
    enum ThreadDisplayMode {
        /// Normal display (show reply header if it's a reply)
        case normal
        /// Hide reply header (for contiguous self-replies with connection lines)
        case hideReplyHeader
        /// Show "上接嘟文串" link (for non-contiguous self-replies)
        case showThreadLink
    }
    
    /// Display mode for different contexts
    enum PostDisplayMode {
        /// Normal display (timeline, thread view)
        case normal
        /// Quoted/referenced post (in compose reply view)
        case quoted
    }

    let status: Status
    var translationAPIClient: MastodonAPI? = nil
    var actions: PostActions = .empty
    var threadDisplayMode: ThreadDisplayMode = .normal
    var displayMode: PostDisplayMode = .normal
    var hideAvatar: Bool = false
    var showToolbar: Bool = true
    var allowsTimelineAvatarAnimation = false
    var followedTags: [String] = []

    static func normalizedTopicName(_ tag: String) -> String {
        String(tag.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "#" }))
    }

    static func followedTopicURL(for tag: String) -> URL? {
        let name = normalizedTopicName(tag)
        guard !name.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "moro-topic"
        components.host = "tag"
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        return components.url
    }

    static func followedTopicName(from url: URL) -> String? {
        guard url.scheme == "moro-topic",
              url.host == "tag",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let name = components.queryItems?.first(where: { $0.name == "name" })?.value,
              !name.isEmpty
        else {
            return nil
        }
        return name
    }

    static func topicSummary(
        _ tags: [String],
        accessibility: Bool,
        separator: String = MoroL10n.Topics.tagSeparator
    ) -> (visible: String, remainder: String) {
        let displayed = tags.prefix(accessibility ? 1 : 2)
        let hidden = tags.count - displayed.count
        return (displayed.joined(separator: separator), hidden > 0 ? " +\(hidden)" : "")
    }

    static func topicHeaderText(
        _ tags: [String],
        accessibility: Bool,
        separator: String = MoroL10n.Topics.tagSeparator
    ) -> (display: String, accessibilityLabel: String) {
        let (visible, remainder) = topicSummary(tags, accessibility: accessibility, separator: separator)
        let display = MoroL10n.Topics.fromFollowedTopic(visible) + remainder
        let accessibilityLabel = MoroL10n.Topics.fromFollowedTopic(tags.joined(separator: separator))
        return (display, accessibilityLabel)
    }

    static func topicHeaderAttributedText(
        _ tags: [String],
        accessibility: Bool,
        separator: String = MoroL10n.Topics.tagSeparator,
        linkColor: Color? = nil,
        enablesLinks: Bool = true
    ) -> (attributed: AttributedString, hasOverflow: Bool, accessibilityLabel: String) {
        let displayed = Array(tags.prefix(accessibility ? 1 : 2))
        let hidden = tags.count - displayed.count
        let remainder = hidden > 0 ? " +\(hidden)" : ""
        let placeholder = "\u{FFFC}"
        let template = MoroL10n.Topics.fromFollowedTopic(placeholder) + remainder
        let accessibilityLabel = MoroL10n.Topics.fromFollowedTopic(tags.joined(separator: separator))

        var topicsRun = AttributedString()
        for (index, rawTag) in displayed.enumerated() {
            if index > 0 {
                topicsRun.append(AttributedString(separator))
            }
            var tagAttr = AttributedString(rawTag)
            if enablesLinks, let url = followedTopicURL(for: rawTag) {
                tagAttr.link = url
                if let linkColor {
                    tagAttr.foregroundColor = linkColor
                }
            }
            topicsRun.append(tagAttr)
        }

        var result = AttributedString(template)
        if let slot = result.range(of: placeholder) {
            result.replaceSubrange(slot, with: topicsRun)
        }
        return (result, hidden > 0, accessibilityLabel)
    }

    /// Optional account cache for looking up avatar URLs
    var accountCache: AccountCache? = nil

    private enum Metrics {
        static let actionTopSpacing: CGFloat = 2
    }

    /// Timeline density (comfortable/compact) drives row padding and body line spacing.
    /// Changing it re-renders rows through the normal
    /// settings → view rebuild path (never mid-scroll).
    private var density: AppSettings.TimelineDensity {
        settings.timelineDensity
    }

    private var readingMetrics: MoroPostReadingMetrics {
        theme.postReadingMetrics
    }

    /// Computed property: avatar size (scales proportionally with post reading size)
    private var avatarSize: CGFloat {
        readingMetrics.timelineAvatarSize
    }

    /// Computed property: whether this is in quoted mode
    private var isQuoted: Bool {
        displayMode == .quoted
    }

    @Environment(\.moroTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.appRouter) private var router
    @StateObject private var translationViewModel = StatusTranslationViewModel()
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if displayMode != .quoted, !followedTags.isEmpty {
                PostHeader(
                    type: .followedTopics(
                        tags: followedTags,
                        onTagTap: { openFollowedTopic($0) },
                        accessibilityIdentifier: "timeline.topics.\(status.id)"
                    )
                )
                .padding(.leading, hideAvatar ? 0 : readingMetrics.timelineContentLeadingInset)
                .padding(.bottom, readingMetrics.contextBottomSpacing)
            }
            if displayMode == .quoted {
                postContent(
                    status: status.displayStatus,
                    avatarAction: { actions.navigation?.onAvatarTap() },
                    usernameAction: { actions.navigation?.onUsernameTap() }
                )
            } else {
                if status.statusType == .reblog, let rebloggedStatus = status.reblog?.value {
                    PostHeader(
                        type: .boost(
                            account: status.account,
                            onTap: actions.navigation?.onBoostUserTap
                        )
                    )
                    .padding(.leading, hideAvatar ? 0 : readingMetrics.timelineContentLeadingInset)
                    .padding(.bottom, readingMetrics.contextBottomSpacing)

                    postContent(
                        status: rebloggedStatus,
                        avatarAction: { router.navigate(to: .userProfile(rebloggedStatus.account)) },
                        usernameAction: { router.navigate(to: .userProfile(rebloggedStatus.account)) }
                    )

                } else if status.statusType == .reply {
                    switch threadDisplayMode {
                    case .hideReplyHeader:
                        postContent(
                            status: status,
                            avatarAction: { actions.navigation?.onAvatarTap() },
                            usernameAction: { actions.navigation?.onUsernameTap() }
                        )

                    case .showThreadLink:
                        PostHeader(type: .threadLink)
                            .padding(.leading, hideAvatar ? 0 : readingMetrics.timelineContentLeadingInset)
                            .padding(.bottom, readingMetrics.contextBottomSpacing)
                        postContent(
                            status: status,
                            avatarAction: { actions.navigation?.onAvatarTap() },
                            usernameAction: { actions.navigation?.onUsernameTap() }
                        )

                    case .normal:
                        PostHeader(
                            type: .reply(
                                account: status.account,
                                inReplyToAccountID: status.inReplyToAccountID,
                                mentions: status.mentions,
                                accountCache: accountCache,
                                onUsernameTap: { actions.navigation?.onUsernameTap() },
                                onReplyToUserTap: actions.navigation?.onReplyToUserTap
                            )
                        )
                        .padding(.leading, hideAvatar ? 0 : readingMetrics.timelineContentLeadingInset)
                        .padding(.bottom, readingMetrics.contextBottomSpacing)
                        postContent(
                            status: status,
                            avatarAction: { actions.navigation?.onAvatarTap() },
                            usernameAction: { actions.navigation?.onUsernameTap() }
                        )
                    }

                } else {
                    postContent(
                        status: status,
                        avatarAction: { actions.navigation?.onAvatarTap() },
                        usernameAction: { actions.navigation?.onUsernameTap() }
                    )
                }
            }
        }
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
        .padding(.top, density.rowTopPadding)
        .padding(
            .bottom,
            showToolbar ? 0 : density.rowBottomPadding
        )
        .frame(maxWidth: .infinity)
        .background {
            if !isQuoted {
                PostTextCollapseRowAnchor(rowID: status.id)
            }
        }
    }
    
    // MARK: - Post Content

    private func openFollowedTopic(_ rawTagName: String) {
        let tagName = Self.normalizedTopicName(rawTagName)
        guard !tagName.isEmpty else { return }
        if let onHashtagTap = actions.navigation?.onHashtagTap {
            let key = tagName.lowercased()
            let matchedURL = (status.displayStatus.tags ?? status.tags)?.first(where: {
                Self.normalizedTopicName($0.name).lowercased() == key
            })?.url ?? Self.followedTopicURL(for: tagName) ?? URL(string: "moro-topic://tag")!
            onHashtagTap(tagName, matchedURL)
        } else {
            router.navigate(to: .hashtag(tagName))
        }
    }

    @ViewBuilder
    private func postContent(
        status: Status,
        avatarAction: @escaping () -> Void,
        usernameAction: @escaping () -> Void
    ) -> some View {
        let metrics = readingMetrics
        HStack(alignment: .top, spacing: metrics.timelineAvatarContentSpacing) {
            if !hideAvatar {
                Button(action: avatarAction) {
                    MoroAvatar(
                        imageURL: status.account.avatarAnimatedURL,
                        staticImageURL: status.account.avatarURL,
                        initials: status.account.displayNameInitials, seed: status.account.placeholderSeed,
                        size: avatarSize,
                    allowsAnimation: allowsTimelineAvatarAnimation && !isQuoted
                    )
                }
                .buttonStyle(.plain)
                .frame(width: avatarSize, height: avatarSize)
                .layoutPriority(1)
                .accessibilityLabel(
                    MoroL10n.Profile.openProfile(
                        status.account.acct.isEmpty ? status.account.username : status.account.acct
                    )
                )
            }

            VStack(alignment: .leading, spacing: metrics.authorToContentSpacing) {
                PostAuthorInfo(
                    account: status.account,
                    createdAt: status.createdAt,
                    layoutMode: .timeline,
                    onUsernameTap: usernameAction,
                    onStatusTap: actions.onTap,
                    isQuoted: isQuoted
                )

                VStack(alignment: .leading, spacing: 0) {
                    PostContent(
                        status: status,
                        filterStatus: self.status,
                        translationAPIClient: translationAPIClient,
                        translationViewModel: translationViewModel,
                        onMentionTap: actions.navigation?.onMentionTap,
                        onHashtagTap: actions.navigation?.onHashtagTap,
                        onLinkTap: actions.onLinkTap,
                        onPollVote: actions.onPollVote,
                        onQuotedStatusTap: actions.navigation?.onQuotedStatusTap,
                        onImageTap: actions.navigation?.onImageTap,
                        mediaActions: actions,
                        contentLineSpacing: density.contentLineSpacing,
                        isQuoted: isQuoted,
                        isAvatarHidden: hideAvatar
                    )

                    if showToolbar {
                        PostToolbar(
                            status: status,
                            isOwnPost: actions.isOwnPost,
                            isMutingUser: actions.menu?.isMutingUser,
                            isBlockingUser: actions.menu?.isBlockingUser,
                            onReply: actions.onReply,
                            onLongPressReply: actions.onLongPressReply,
                            onBoost: actions.onBoost,
                            onLongPressBoost: actions.onLongPressBoost,
                            onQuote: actions.onQuote,
                            onLike: actions.onLike,
                            onLongPressLike: actions.onLongPressLike,
                            onBookmark: actions.onBookmark,
                            onLongPressBookmark: actions.onLongPressBookmark,
                            onShare: actions.menu?.onShare,
                            onCopyLink: actions.menu?.onCopyLink,
                            onCopyText: actions.menu?.onCopyText,
                            onOpenInBrowser: actions.menu?.onOpenInBrowser,
                            onEdit: actions.onEdit,
                            onMuteUser: actions.menu?.onMuteUser,
                            onBlockUser: actions.menu?.onBlockUser,
                            onBlockAndReport: actions.menu?.onBlockAndReport,
                            onReport: actions.menu?.onReport,
                            onPin: actions.onPin,
                            onDeleteAndRedraft: actions.onDeleteAndRedraft,
                            onDelete: actions.onDelete,
                            showCounts: true
                        )
                        .padding(.top, Metrics.actionTopSpacing)
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }
}

#Preview {
    let sampleAccount = Account(
        id: "1",
        username: "moro",
        acct: "moro@mastodon.social",
        displayName: "Moro User",
        note: "Building a friendly Mastodon client",
        avatar: "",
        avatarStatic: "",
        header: "",
        headerStatic: "",
        followersCount: 100,
        followingCount: 50,
        statusesCount: 200
    )

    let sampleStatus = Status(
        id: "1",
        content: "This is a sample status with some content. #Moro #iOS #SwiftUI",
        createdAt: Date().addingTimeInterval(-3600),
        account: sampleAccount,
        mediaAttachments: [],
        favouritesCount: 12,
        reblogsCount: 3,
        repliesCount: 1,
        bookmarked: false,
        favourited: false,
        reblogged: false
    )

    ScrollView {
        PostCard(status: sampleStatus, actions: .empty)
    }
    .moroTheme(MoroTheme())
}
