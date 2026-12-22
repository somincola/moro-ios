//
//  PostInteractionHandlers.swift
//  moro
//
//  Shared post interaction handlers used across timeline, profile, detail, and other views.
//

import UIKit

@MainActor
struct PostInteractionHandlers {
    let interactionService: PostInteractionService
    let actionSurface: PostActionSurfaceCenter
    let postMenuActionCenter: PostMenuActionCenter
    let apiClient: MastodonAPI
    let appState: AppState
    var currentUserID: String? { appState.currentAccount?.id }
    let router: AppRouter
    let onRemoveStatus: ((String) -> Void)?

    /// The media viewer presents its own confirmation and compose sheets above the playing item.
    func forMediaPreview() -> Self {
        Self(interactionService: PostInteractionService(apiClient: apiClient), actionSurface: PostActionSurfaceCenter(),
             postMenuActionCenter: postMenuActionCenter, apiClient: apiClient, appState: appState,
             router: router, onRemoveStatus: onRemoveStatus)
    }

    func handleLike(_ status: Status) {
        _ = interactionService.beginToggleFavourite(status)
    }

    func handleLongPressLike(_ status: Status, sourceHost: String? = nil) {
        presentMultiAccountAction(.favourite, for: status, sourceHost: sourceHost)
    }

    func handleBoost(_ status: Status) {
        actionSurface.presentBoostOrToggle(
            for: status,
            currentUserID: currentUserID
        ) {
            _ = interactionService.beginToggleBoost(status)
        }
    }

    func handleLongPressBoost(_ status: Status, sourceHost: String? = nil) {
        presentMultiAccountAction(.boost, for: status, sourceHost: sourceHost)
    }

    func handleLongPressBookmark(_ status: Status, sourceHost: String? = nil) {
        presentMultiAccountAction(.bookmark, for: status, sourceHost: sourceHost)
    }

    func handleLongPressReply(_ status: Status) {
        let canonical = status.displayStatus
        actionSurface.presentMultiAccountReply(
            MultiAccountReplyRequest(status: canonical) { account in
                actionSurface.startReply(to: canonical, initialPostingSessionID: account.sessionID)
            }
        )
    }

    private func presentMultiAccountAction(
        _ action: MultiAccountPostAction,
        for status: Status,
        sourceHost: String?
    ) {
        let canonical = status.displayStatus
        let interactionService = self.interactionService
        actionSurface.presentMultiAccountAction(
            MultiAccountActionRequest(
                status: canonical,
                action: action,
                sourceHost: sourceHost
            ) { currentlyActed in
                let effectiveStatus: Status
                let notificationAction: NotificationPostAction
                switch action {
                case .favourite:
                    let delta = (currentlyActed ? 1 : 0) - (canonical.favourited ? 1 : 0)
                    effectiveStatus = canonical.updating(
                        favouritesCount: max(0, canonical.favouritesCount + delta), favourited: currentlyActed)
                    notificationAction = .favourite
                case .boost:
                    let delta = (currentlyActed ? 1 : 0) - (canonical.reblogged ? 1 : 0)
                    effectiveStatus = canonical.updating(
                        reblogsCount: max(0, canonical.reblogsCount + delta), reblogged: currentlyActed)
                    notificationAction = .boost
                case .bookmark:
                    effectiveStatus = canonical.updating(bookmarked: currentlyActed)
                    notificationAction = .bookmark
                }
                guard let confirmed = await interactionService.confirmedToggle(
                    notificationAction,
                    on: effectiveStatus
                ) else {
                    return nil
                }
                let updated = confirmed.displayStatus
                switch action {
                case .favourite: return updated.favourited
                case .boost: return updated.reblogged
                case .bookmark: return updated.bookmarked
                }
            }
        )
    }

    func handleDirectBoost(_ status: Status) {
        guard status.allowsReblogAction else { return }
        _ = interactionService.beginToggleBoost(status, askFirst: false)
    }

    func handleBookmark(_ status: Status) {
        _ = interactionService.beginToggleBookmark(status)
    }

    func handleReply(_ status: Status) {
        actionSurface.startReply(to: status)
    }

    func handleEdit(_ status: Status) {
        actionSurface.startEdit(status)
    }

    func handleDelete(_ status: Status) {
        // Honor the "ask before deleting a post" setting: when off, delete
        // immediately; when on (default), show the confirm/redraft dialog.
        if AppSettings.shared.askBeforeDeletingAPost {
            actionSurface.requestDelete(status)
        } else {
            performDelete(status)
        }
    }

    func handlePin(_ status: Status) {
        Task {
            do {
                let isPinned = status.pinned == true
                let updatedStatus = try await (
                    isPinned
                    ? apiClient.unpinStatus(id: status.id)
                    : apiClient.pinStatus(id: status.id)
                )
                FeedCoordinator.shared.publishUpdate(.post(updatedStatus))
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                AppFeedbackCenter.shared.showSuccess(
                    isPinned ? MoroL10n.PostInteraction.unpinned : MoroL10n.PostInteraction.pinned
                )
            } catch {
                AppFeedbackCenter.shared.showError(MoroL10n.PostInteraction.pinFailed)
                AppLogger.error("Failed to pin/unpin status: \(error)")
            }
        }
    }

    func performDelete(_ status: Status, redraft: Bool = false) {
        let owner = FeedCoordinator.shared.currentSession
        let client = (apiClient as? MastodonClient)?.sessionSnapshot() ?? apiClient
        Task {
            do {
                try await client.deleteStatus(id: status.id)
                guard owner == FeedCoordinator.shared.currentSession else { return }
                onRemoveStatus?(status.id)
                FeedCoordinator.shared.publishUpdate(.deletedPost(status.id))
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                if redraft {
                    await actionSurface.startRedraft(from: status, accountID: currentUserID, sessionID: owner, using: client)
                    if !status.displayStatus.mediaAttachments.isEmpty {
                        AppFeedbackCenter.shared.showInfo(MoroL10n.ComposeDrafts.redraftMediaOmitted)
                    }
                } else {
                    AppFeedbackCenter.shared.showSuccess(MoroL10n.PostInteraction.deleted)
                }
            } catch {
                AppFeedbackCenter.shared.showError(MoroL10n.PostInteraction.deleteFailed)
                AppLogger.error("Failed to delete status: \(error)")
            }
        }
    }

    func moreMenuHandlers(
        for status: Status,
        prefetchRelationship: Bool = true
    ) -> PostMenuActionCenter.Handlers {
        postMenuActionCenter.handlers(
            for: status,
            prefetchRelationship: prefetchRelationship
        ) { reportStatus in
            actionSurface.presentReport(for: reportStatus)
        }
    }

    func buildPostActions(
        for status: Status,
        onPollVote: ((String, [Int]) async -> Bool)? = nil,
        prefetchRelationship: Bool = true
    ) -> PostActions {
        let menuHandlers = moreMenuHandlers(for: status, prefetchRelationship: prefetchRelationship)
        let navHandlers = PostNavigationActionCenter.handlers(for: status, router: router)
        return PostActions(
            navigation: navHandlers,
            menu: menuHandlers,
            onLike: { handleLike(status) },
            onLongPressLike: { handleLongPressLike(status) },
            onBoost: { handleBoost(status) },
            onLongPressBoost: { handleLongPressBoost(status) },
            onDirectBoost: { handleDirectBoost(status) },
            onQuote: QuoteButtonInfo.forStatus(status, currentUserID: currentUserID).isEnabled
                ? { actionSurface.startQuote(from: status) } : nil,
            onBookmark: { handleBookmark(status) },
            onLongPressBookmark: { handleLongPressBookmark(status) },
            onReply: { handleReply(status) },
            onLongPressReply: { handleLongPressReply(status) },
            onPollVote: onPollVote,
            onEdit: PostMoreMenuPolicy.canEditPost(
                status, currentUserID: currentUserID
            ) ? { handleEdit(status) } : nil,
            onPin: { handlePin(status) },
            onDeleteAndRedraft: { actionSurface.requestDeleteAndRedraft(status) },
            onDelete: { handleDelete(status) },
            onTap: navHandlers.onTapDetail,
            isStatusInteractionInFlight: {
                interactionService.isPerformingAction(for: status.displayStatus.id)
            },
            isOwnPost: PostMoreMenuPolicy.isOwnPost(
                status, currentUserID: currentUserID
            ),
            mediaHandlers: self
        )
    }
}
