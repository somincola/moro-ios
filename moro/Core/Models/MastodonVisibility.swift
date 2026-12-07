//
//  MastodonVisibility.swift
//  MoroModels
//
//  Core Mastodon posting, search, and notification enum/payload contracts.
//

import Foundation

/// Post visibility. Wire values are public / unlisted / private / direct;
/// `.followers` keeps a clearer Swift name while mapping to the API's "private".
/// `_other` preserves any value the server introduces in future so decoding never
/// fails and the original value round-trips on edit.
public enum MastodonVisibility: RawRepresentable, Codable, Hashable, Sendable {
    case `public`
    case unlisted
    case followers
    case direct
    case _other(String)

    public init?(rawValue: String) {
        switch rawValue {
        case "public": self = .public
        case "unlisted": self = .unlisted
        case "private": self = .followers
        case "direct": self = .direct
        default: self = ._other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .public: return "public"
        case .unlisted: return "unlisted"
        case .followers: return "private"
        case .direct: return "direct"
        case ._other(let value): return value
        }
    }
}

public enum MastodonQuoteApprovalPolicy: String, Encodable, Hashable, Sendable {
    case anyone = "public"
    case followers
    case nobody
}

public enum MastodonSearchType: String, Codable, Hashable, Sendable {
    case accounts
    case statuses
    case hashtags
}

public enum MastodonDirectoryOrder: String, Codable, Hashable, Sendable {
    case active
    case new
}

public enum MastodonNotificationScope: String, CaseIterable, Hashable, Sendable {
    case everything
    case mentions

    public var types: [String] {
        switch self {
        case .everything:
            // Omitting types also allows the server's fallback for future notification kinds.
            return []
        case .mentions: return ["mention"]
        }
    }
}

public struct StatusPollPayload: Codable, Equatable, Sendable {
    public let options: [String]
    public let expiresIn: Int
    public let multiple: Bool
    public let hideTotals: Bool?

    public init(options: [String], expiresIn: Int, multiple: Bool, hideTotals: Bool?) {
        self.options = options
        self.expiresIn = expiresIn
        self.multiple = multiple
        self.hideTotals = hideTotals
    }

    enum CodingKeys: String, CodingKey {
        case options
        case expiresIn = "expires_in"
        case multiple
        case hideTotals = "hide_totals"
    }
}

/// The exact creation payload, shared by transport encoding and retry identity.
public struct StatusPublishPayload: Encodable, Sendable {
    public let status: String
    public let visibility: MastodonVisibility
    public let mediaIDs: [String]?
    public let inReplyToID: String?
    public let spoilerText: String?
    public let sensitive: Bool?
    public let quoteID: String?
    public let quoteApprovalPolicy: MastodonQuoteApprovalPolicy?
    public let language: String?
    public let scheduledAt: String?
    public let poll: StatusPollPayload?

    public init(
        status: String,
        visibility: MastodonVisibility,
        mediaIDs: [String]?,
        inReplyToID: String?,
        spoilerText: String?,
        sensitive: Bool?,
        quoteID: String?,
        quoteApprovalPolicy: MastodonQuoteApprovalPolicy?,
        language: String?,
        scheduledAt: String?,
        poll: StatusPollPayload?
    ) {
        self.status = status
        self.visibility = visibility
        self.mediaIDs = mediaIDs
        self.inReplyToID = inReplyToID
        self.spoilerText = spoilerText
        self.sensitive = sensitive
        self.quoteID = quoteID
        self.quoteApprovalPolicy = quoteApprovalPolicy
        self.language = language
        self.scheduledAt = scheduledAt
        self.poll = poll
    }

    enum CodingKeys: String, CodingKey {
        case status, visibility, sensitive, language, poll
        case mediaIDs = "media_ids"
        case inReplyToID = "in_reply_to_id"
        case spoilerText = "spoiler_text"
        case quoteID = "quoted_status_id"
        case quoteApprovalPolicy = "quote_approval_policy"
        case scheduledAt = "scheduled_at"
    }
}
