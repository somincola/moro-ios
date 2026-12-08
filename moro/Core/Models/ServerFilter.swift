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
        case blur
        case hide
        case unknown

        public static let configurableCases: [Action] = [.warn, .blur, .hide]

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            self = Action(rawValue: value) ?? .unknown
        }

        public var localizedTitle: String {
            switch self {
            case .warn:
                return MoroL10n.ServerFilter.actionWarn
            case .blur:
                return MoroL10n.ServerFilter.actionBlur
            case .hide:
                return MoroL10n.ServerFilter.actionHide
            case .unknown:
                return MoroL10n.ServerFilter.actionUnknown
            }
        }

        public var localizedDescription: String {
            switch self {
            case .warn:
                return MoroL10n.ServerFilter.actionWarnDescription
            case .blur:
                return MoroL10n.ServerFilter.actionBlurDescription
            case .hide:
                return MoroL10n.ServerFilter.actionHideDescription
            case .unknown:
                return ""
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

    /// Atomic create/update/destroy instruction for Mastodon v2 `keywords_attributes`.
    public struct KeywordMutation: Hashable, Sendable, Encodable {
        public let id: String?
        public let keyword: String?
        public let wholeWord: Bool?
        public let destroy: Bool

        public init(
            id: String? = nil,
            keyword: String? = nil,
            wholeWord: Bool? = nil,
            destroy: Bool = false
        ) {
            self.id = id
            self.keyword = keyword
            self.wholeWord = wholeWord
            self.destroy = destroy
        }

        public static func create(keyword: String, wholeWord: Bool) -> KeywordMutation {
            KeywordMutation(id: nil, keyword: keyword, wholeWord: wholeWord, destroy: false)
        }

        public static func update(id: String, keyword: String, wholeWord: Bool) -> KeywordMutation {
            KeywordMutation(id: id, keyword: keyword, wholeWord: wholeWord, destroy: false)
        }

        public static func delete(id: String) -> KeywordMutation {
            KeywordMutation(id: id, keyword: nil, wholeWord: nil, destroy: true)
        }

        enum CodingKeys: String, CodingKey {
            case id
            case keyword
            case wholeWord = "whole_word"
            case destroy = "_destroy"
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(id, forKey: .id)
            if destroy {
                try container.encode(true, forKey: .destroy)
            } else {
                try container.encodeIfPresent(keyword, forKey: .keyword)
                try container.encodeIfPresent(wholeWord, forKey: .wholeWord)
            }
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
