//
//  MastodonList.swift
//  MoroModels
//
//  Mastodon list model for list management and list timelines.
//

import Foundation

public struct MastodonList: Identifiable, Codable, Hashable, Sendable {
    public enum RepliesPolicy: String, Codable, CaseIterable, Hashable, Sendable {
        case followed = "followed"
        case list = "list"
        case none = "none"
    }

    public let id: String
    public let title: String
    public let repliesPolicy: RepliesPolicy?
    public let exclusive: Bool?

    public init(
        id: String,
        title: String,
        repliesPolicy: RepliesPolicy? = nil,
        exclusive: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.repliesPolicy = repliesPolicy
        self.exclusive = exclusive
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case repliesPolicy = "replies_policy"
        case exclusive
    }
}
