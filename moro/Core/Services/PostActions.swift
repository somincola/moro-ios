//
//  PostActions.swift
//  moro
//
//  Aggregates all post action callbacks into a single value type.
//

import Foundation

struct PostActions {
    var navigation: PostNavigationActionCenter.Handlers?
    var menu: PostMenuActionCenter.Handlers?
    var onLike: (() -> Void)?
    var onLongPressLike: (() -> Void)? = nil
    var onBoost: (() -> Void)?
    var onLongPressBoost: (() -> Void)? = nil
    /// Direct boost/unboost callback used by swipe gestures to bypass pre-boost confirmation dialogs.
    var onDirectBoost: (() -> Void)?
    var onQuote: (() -> Void)?
    var onBookmark: (() -> Void)?
    var onLongPressBookmark: (() -> Void)? = nil
    var onReply: (() -> Void)?
    var onLongPressReply: (() -> Void)? = nil
    var onPollVote: ((String, [Int]) async -> Bool)?
    var onLinkTap: ((URL) -> Void)?
    var onEdit: (() -> Void)?
    var onPin: (() -> Void)?
    var onDeleteAndRedraft: (() -> Void)?
    var onDelete: (() -> Void)?
    var onTap: (() -> Void)?
    /// Returns whether this post's canonical status currently has a like/boost/bookmark mutation
    /// in flight, allowing gestures to withhold commit feedback if the same post is busy.
    var isStatusInteractionInFlight: (() -> Bool)? = nil
    var isOwnPost: Bool = false
    var mediaHandlers: PostInteractionHandlers?

    static let empty = PostActions()
}
