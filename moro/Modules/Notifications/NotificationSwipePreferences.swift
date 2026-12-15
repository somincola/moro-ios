import Foundation

enum NotificationSwipeAction: String, CaseIterable {
    case none, viewPost, reply, favourite, boost, people

    var postAction: NotificationPostAction? {
        switch self {
        case .reply: .reply
        case .favourite: .favourite
        case .boost: .boost
        case .none, .people, .viewPost: nil
        }
    }

    var title: String {
        switch self {
        case .none: MoroL10n.PostSwipe.actionNone
        case .viewPost: MoroL10n.NotificationSwipe.viewPost
        case .reply: MoroL10n.StatusAction.reply
        case .favourite: "\(MoroL10n.StatusAction.favourite) / \(MoroL10n.StatusAction.unfavourite)"
        case .boost: "\(MoroL10n.StatusAction.boost) / \(MoroL10n.StatusAction.unboost)"
        case .people: MoroL10n.NotificationSwipe.people
        }
    }
}

enum NotificationSwipeCategory: String, CaseIterable {
    case reply, mention, status, favourite, reblog, follow, quote, quotedUpdate, update, poll

    init?(_ item: NotificationDisplayItem) {
        switch item.kind {
        case .mention: self = item.effectiveStatusTarget?.inReplyToID == nil ? .mention : .reply
        case .status: self = .status
        case .favourite: self = .favourite
        case .reblog: self = .reblog
        case .follow: self = .follow
        case .quote: self = .quote
        case .quotedUpdate: self = .quotedUpdate
        case .update: self = .update
        case .poll: self = .poll
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .reply: MoroL10n.StatusAction.reply
        case .mention: MoroL10n.Notifications.badgeMention
        case .status: MoroL10n.Notifications.badgeNewStatus
        case .favourite: MoroL10n.Notifications.badgeFavourite
        case .reblog: MoroL10n.Notifications.badgeReblog
        case .follow: MoroL10n.Notifications.badgeFollow
        case .quote: MoroL10n.Notifications.badgeQuote
        case .quotedUpdate: MoroL10n.Notifications.badgeQuotedUpdate
        case .update: MoroL10n.Notifications.badgeEdit
        case .poll: MoroL10n.Notifications.badgePoll
        }
    }

    var options: [NotificationSwipeAction] {
        switch self {
        case .reply, .mention, .status: [.none, .viewPost, .reply, .favourite, .boost]
        case .favourite, .reblog: [.none, .viewPost, .people]
        case .follow: [.none, .people]
        case .quote, .quotedUpdate, .update, .poll: [.none, .viewPost]
        }
    }
}

/// Local to this device. Timeline preferences and push authorization never participate.
struct NotificationSwipePreferences: Codable, Equatable {
    var enabled = false
    private var choices: [String: String] = [:]

    private func key(_ category: NotificationSwipeCategory, _ direction: PostSwipeDirection) -> String {
        category.rawValue + (direction == .left ? ".left" : ".right")
    }

    subscript(category: NotificationSwipeCategory, direction: PostSwipeDirection) -> NotificationSwipeAction {
        get {
            if let raw = choices[key(category, direction)] {
                guard let action = NotificationSwipeAction(rawValue: raw),
                      category.options.contains(action) else { return .none }
                return action
            }
            switch category {
            case .reply, .mention, .status: return direction == .left ? .favourite : .reply
            default: return .none
            }
        }
        set {
            choices[key(category, direction)] = (category.options.contains(newValue) ? newValue : .none).rawValue
        }
    }

    func action(for item: NotificationDisplayItem, direction: PostSwipeDirection) -> NotificationSwipeAction {
        guard enabled, let category = NotificationSwipeCategory(item) else { return .none }
        let action = self[category, direction]
        switch action {
        case .none: return .none
        case .viewPost: return item.effectiveStatusTarget?.id.isEmpty == false ? action : .none
        case .people: return item.presentationAccount?.id.isEmpty == false ? action : .none
        case .reply, .boost, .favourite:
            guard let target = item.interactiveStatus, action.postAction?.isAvailable(for: target) == true
            else { return .none }
            return action
        }
    }
}
