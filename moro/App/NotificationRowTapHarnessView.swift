//
//  NotificationRowTapHarnessView.swift
//  moro
//
//  Dedicated UI test harness for effective notification status routing.
//

#if DEBUG
import SwiftUI

struct NotificationRowTapHarnessView: View {
    @State private var lastTap: String = "none"

    private let notifications = Self.makeNotifications()

    init() { ProfileMediaFixture.prepare() }

    var body: some View {
        VStack(spacing: 0) {
            Text("tap:\(lastTap)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, MoroLayoutMetrics.contentHorizontalInset)
                .padding(.vertical, 8)
                .accessibilityIdentifier("notification.tapResult")

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(notifications) { notification in
                        // Only the grouped likes and the quoted update carry the routing ids.
                        let accessibilityIdentifier: String? =
                            notification.id.hasPrefix("favourite-group-") ? "notification.mainStatusTap"
                            : notification.type == "quoted_update" ? "notification.quotedStatusTap"
                            : nil

                        NotificationRow(
                            notification: notification,
                            onAvatarTap: { lastTap = "profile:\(notification.presentationAccount?.id ?? "")" },
                            onStatusTap: { status in
                                lastTap = status.id
                            },
                            onAccountTap: { lastTap = "profile:\(notification.presentationAccount?.id ?? "")" },
                            onActorsTap: { lastTap = "actors" },
                            statusTapAccessibilityIdentifier: accessibilityIdentifier
                        )

                        if notification.id != notifications.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
        .background(Color(.systemBackground))
    }

    private static func makeNotifications() -> [NotificationDisplayItem] {
        let actors = [
            makeAccount(id: "actor-1", name: "Hanna"),
            makeAccount(id: "actor-2", name: ProcessInfo.processInfo.arguments.contains("UITEST_LONG_NAME")
                ? "爱读书的 Albert With A Very Long Display Name" : "Albert"),
            makeAccount(id: "actor-3", name: "Noah"),
            makeAccount(id: "actor-4", name: "Mina"),
        ]
        let quotedAuthor = makeAccount(id: "quoted-author", name: "Quoted Author")
        let quotedStatus = makeStatus(
            id: "quoted-status",
            content: "<p>The original quoted status provides context.</p>",
            account: quotedAuthor
        )
        let actionStatus = makeStatus(
            id: "action-status",
            content: "<p>A status with media should keep the content readable beside its preview.</p>",
            account: actors[0],
            attachments: [
                Status.Attachment(
                    id: "media-1",
                    type: "image",
                    url: ProfileMediaFixture.staticAvatarURL
                )
            ]
        )
        let actionNotifications = actors.enumerated().map { index, account in
            NotificationItem(
                id: "like-\(index)",
                type: "favourite",
                groupKey: "favourite:action-status",
                createdAt: Date().addingTimeInterval(TimeInterval(-index)),
                account: account,
                status: actionStatus
            )
        }

        let replyStatus = makeStatus(
            id: "reply-status",
            content: "<p>This is a reply shown as a single-person event.</p>",
            account: actors[1],
            inReplyToID: "parent-status"
        )
        let reply = NotificationItem(
            id: "reply-notification",
            type: "mention",
            createdAt: Date().addingTimeInterval(-90),
            account: actors[1],
            status: replyStatus
        )

        let quotedUpdateStatus = makeStatus(
            id: "quoted-update-status",
            content: "<p>Your quote post was updated.</p>",
            account: actors[2],
            quote: Status.Quote(state: .accepted, quotedStatus: quotedStatus)
        )
        let quotedUpdate = NotificationItem(
            id: "quoted-update-notification",
            type: "quoted_update",
            createdAt: Date().addingTimeInterval(-180),
            account: quotedAuthor,
            status: quotedUpdateStatus
        )

        let likedStatus = makeStatus(
            id: "liked-status",
            content: "<p>A single like points at this post.</p>",
            account: quotedAuthor
        )
        let singleLike = NotificationItem(
            id: "single-like-notification",
            type: "favourite",
            createdAt: Date().addingTimeInterval(-240),
            account: actors[3],
            status: likedStatus
        )
        let follow = NotificationItem(
            id: "follow-notification",
            type: "follow",
            createdAt: Date().addingTimeInterval(-300),
            account: actors[2],
            status: nil
        )
        let multilineStatus = makeStatus(
            id: "multiline-status",
            content: "<p>第一段内容</p><p><br></p><p>第二段内容，检验通知预览折叠多余换行后的紧凑阅读体验。</p>",
            account: actors[0]
        )
        let multilineLike = NotificationItem(
            id: "multiline-like-notification",
            type: "favourite",
            createdAt: Date().addingTimeInterval(-360),
            account: actors[0],
            status: multilineStatus
        )
        let quoteNotificationStatus = makeStatus(
            id: "quote-notif-status",
            content: "<p>补充一下我的看法，这个设计思路确实更清爽。</p>",
            account: actors[1],
            quote: Status.Quote(state: .accepted, quotedStatus: actionStatus)
        )
        let quoteNotification = NotificationItem(
            id: "quote-notification",
            type: "quote",
            createdAt: Date().addingTimeInterval(-420),
            account: actors[1],
            status: quoteNotificationStatus
        )
        let likedMediaAndQuoteStatus = makeStatus(
            id: "liked-media-quote-status",
            content: "<p>测试优化引用帖子样式👍</p>",
            account: actors[0],
            attachments: [
                Status.Attachment(
                    id: "media-liked-1",
                    type: "image",
                    url: ProfileMediaFixture.staticHeaderURL
                )
            ],
            quote: Status.Quote(state: .accepted, quotedStatus: actionStatus)
        )
        let likedMediaAndQuote = NotificationItem(
            id: "liked-media-quote-notification",
            type: "favourite",
            createdAt: Date().addingTimeInterval(-480),
            account: actors[0],
            status: likedMediaAndQuoteStatus
        )

        return NotificationDisplayItem.consolidate(actionNotifications)
            + [NotificationDisplayItem(from: reply), NotificationDisplayItem(from: quotedUpdate),
               NotificationDisplayItem(from: singleLike), NotificationDisplayItem(from: follow),
               NotificationDisplayItem(from: multilineLike), NotificationDisplayItem(from: likedMediaAndQuote),
               NotificationDisplayItem(from: quoteNotification)]
    }

    private static func makeAccount(id: String, name: String) -> Account {
        Account(
            id: id,
            username: name.lowercased().replacingOccurrences(of: " ", with: ""),
            acct: "\(name.lowercased().replacingOccurrences(of: " ", with: ""))@example.social",
            displayName: name,
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 1,
            followingCount: 1,
            statusesCount: 1
        )
    }

    private static func makeStatus(
        id: String,
        content: String,
        account: Account,
        attachments: [Status.Attachment] = [],
        quote: Status.Quote? = nil,
        inReplyToID: String? = nil
    ) -> Status {
        Status(
            id: id,
            content: content,
            createdAt: Date(),
            account: account,
            mediaAttachments: attachments,
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            quote: quote,
            inReplyToID: inReplyToID
        )
    }
}
#endif
