//
//  PostSwipeAction.swift
//  moro
//
//  Configurable horizontal swipe actions for timeline and reply post rows.
//

import Foundation
import MoroLocalization

/// Configurable action bound to swiping a post row horizontally.
nonisolated enum PostSwipeAction: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case reply
    case like
    case boost
    case quote
    case bookmark
    case share
    case copyText = "copy_text"
    case none

    var id: String { rawValue }

    /// Whether the action can be performed (anything other than `.none`).
    var isEnabled: Bool {
        self != .none
    }

    /// Whether the action toggles persistent state on the post (`Like`, `Boost`, `Bookmark`).
    var isToggleAction: Bool {
        switch self {
        case .like, .boost, .bookmark:
            return true
        case .reply, .quote, .share, .copyText, .none:
            return false
        }
    }

    var title: String {
        switch self {
        case .reply:
            return MoroL10n.StatusAction.reply
        case .like:
            return MoroL10n.StatusAction.favourite
        case .boost:
            return MoroL10n.StatusAction.boost
        case .quote:
            return MoroL10n.BoostDialog.quote
        case .bookmark:
            return MoroL10n.StatusAction.bookmark
        case .share:
            return MoroL10n.Profile.share
        case .copyText:
            return MoroL10n.PostMenu.copyText
        case .none:
            return MoroL10n.PostSwipe.actionNone
        }
    }

    /// Representative SF Symbol used in settings rows and the action picker sheet.
    var settingsSystemImage: String {
        switch self {
        case .reply:
            return "arrowshape.turn.up.left"
        case .like:
            return "heart"
        case .boost:
            return "arrow.2.squarepath"
        case .quote:
            return "quote.bubble"
        case .bookmark:
            return "bookmark"
        case .share:
            return "square.and.arrow.up"
        case .copyText:
            return "doc.on.doc"
        case .none:
            return "nosign"
        }
    }
}
