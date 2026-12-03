//
//  ServerFilter.swift
//  MoroModels
//
//  Server-side content filter model (Mastodon v2 filters API).
//

import Foundation
import MoroLocalization

public struct ServerFilter: Identifiable, Codable, Hashable, Sendable {
    public enum Action: String, Codable, CaseIterable, Sendable {
        case warn
        case hide
        case unknown

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            self = Action(rawValue: value) ?? .unknown
        }

        public var localizedTitle: String {
            switch self {
            case .warn:
                return MoroL10n.ServerFilter.actionWarn
            case .hide:
                return MoroL10n.ServerFilter.actionHide
            case .unknown:
                return MoroL10n.ServerFilter.actionUnknown
            }
        }
    }

    public enum Context: String, Codable, CaseIterable, Hashable, Sendable {
        case home
        case notifications
        case `public` = "public"
        case thread
        case account
        case unknown

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            self = Context(rawValue: value) ?? .unknown
        }

        public var localizedTitle: String {
            switch self {
            case .home:
                return MoroL10n.ServerFilter.contextHome
            case .notifications:
                return MoroL10n.ServerFilter.contextNotifications
            case .public:
                return MoroL10n.ServerFilter.contextPublic
            case .thread:
                return MoroL10n.ServerFilter.contextThread
            case .account:
                return MoroL10n.ServerFilter.contextAccount
            case .unknown:
                return MoroL10n.ServerFilter.contextUnknown
            }
        }
    }

    public struct Keyword: Identifiable, Codable, Hashable, Sendable {
        public let id: String
        public let keyword: String
        public let wholeWord: Bool

        public init(id: String, keyword: String, wholeWord: Bool = false) {
            self.id = id
            self.keyword = keyword
            self.wholeWord = wholeWord
        }

        enum CodingKeys: String, CodingKey {
            case id
            case keyword
            case wholeWord = "whole_word"
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            keyword = try container.decode(String.self, forKey: .keyword)
            wholeWord = try container.decodeIfPresent(Bool.self, forKey: .wholeWord) ?? false
            id = try container.decodeIfPresent(String.self, forKey: .id) ?? keyword
        }
    }

    public let id: String
    public let title: String
    public let context: [Context]
    public let expiresAt: Date?
    public let filterAction: Action
    public let keywords: [Keyword]

    public init(
        id: String,
        title: String,
        context: [Context],
        expiresAt: Date? = nil,
        filterAction: Action,
        keywords: [Keyword]
    ) {
        self.id = id
        self.title = title
        self.context = context
        self.expiresAt = expiresAt
        self.filterAction = filterAction
        self.keywords = keywords
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case context
        case expiresAt = "expires_at"
        case filterAction = "filter_action"
        case keywords
    }
}
