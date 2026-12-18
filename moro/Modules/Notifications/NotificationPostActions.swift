import Foundation
import SwiftUI

enum NotificationPostAction: String, CaseIterable {
    case reply, boost, favourite, bookmark

    func title(for status: Status) -> String {
        switch self {
        case .reply: MoroL10n.StatusAction.reply
        case .boost: status.reblogged ? MoroL10n.StatusAction.unboost : MoroL10n.StatusAction.boost
        case .favourite: status.favourited ? MoroL10n.StatusAction.unfavourite : MoroL10n.StatusAction.favourite
        case .bookmark: status.bookmarked ? MoroL10n.StatusAction.unbookmark : MoroL10n.StatusAction.bookmark
        }
    }

    func icon(for status: Status) -> String {
        switch self {
        case .reply: "arrowshape.turn.up.left"
        case .boost: "arrow.2.squarepath"
        case .favourite: status.favourited ? "heart.fill" : "heart"
        case .bookmark: status.bookmarked ? "bookmark.fill" : "bookmark"
        }
    }

    func isAvailable(for status: Status) -> Bool {
        self != .boost || status.reblogged || status.visibility == "public" || status.visibility == "unlisted"
    }
}

extension NotificationItem {
    func referencesAnyPost(in ids: Set<String>) -> Bool {
        guard let status else { return false }
        if ids.contains(status.id) || ids.contains(status.displayStatus.id) { return true }
        if type == "quoted_update", let target = status.quote?.displayableStatus {
            return ids.contains(target.displayStatus.id)
        }
        return false
    }
}

extension NotificationDisplayItem {
    /// A concealed post must be opened before interacting. Never infer a target
    /// from an actor, a group ID or the notification's own ID.
    var interactiveStatus: Status? {
        guard kind == .mention || kind == .status,
              let target = effectiveStatusTarget, !target.id.isEmpty,
              target.spoilerText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
              !target.shouldHideByFilter(in: .notifications), !target.hasFilterWarning(in: .notifications),
              !target.hasFilterMediaBlur(in: .notifications),
              status?.spoilerText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
              status?.hasFilterMediaBlur(in: .notifications) != true,
              status?.hasFilterWarning(in: .notifications) != true,
              status?.shouldHideByFilter(in: .notifications) != true else { return nil }
        return target
    }
}

/// Apply just the interaction fields. The wrapper, filters, actor samples, content,
/// notification/group IDs and paging cursors belong to each original notification.
struct NotificationInteractionUpdate {
    let id: String
    let action: NotificationPostAction
    let value: Bool
    let count: Int

    init(_ status: Status, action: NotificationPostAction) {
        let status = status.displayStatus
        id = status.id
        self.action = action
        switch action {
        case .boost:
            value = status.reblogged
            count = status.reblogsCount
        case .favourite:
            value = status.favourited
            count = status.favouritesCount
        case .bookmark:
            value = status.bookmarked
            count = 0
        case .reply:
            value = false
            count = status.repliesCount
        }
    }

    func applying(to status: Status) -> Status {
        guard status.displayStatus.id == id else { return status }
        switch action {
        case .favourite: return status.updating(favouritesCount: count, favourited: value)
        case .boost: return status.updating(reblogsCount: count, reblogged: value)
        case .bookmark: return status.updating(bookmarked: value)
        case .reply: return status
        }
    }

    func apply(to items: inout [NotificationItem]) {
        for index in items.indices {
            guard let status = items[index].status, status.displayStatus.id == id else { continue }
            items[index].status = applying(to: status)
        }
    }
}
