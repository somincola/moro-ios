//
//  ServerCapabilityProfile.swift
//  MoroModels
//
//  Cross-platform Fediverse server flavor & capability matrix inferred from instance metadata
//  and refined by runtime observations.
//

import Foundation

public enum ServerFlavor: String, Codable, Equatable, Hashable, Sendable {
    case mastodon
    case glitchSoc
    case hometown
    case pleroma
    case akkoma
    case gotosocial
    case sharkey
    case iceshrimp
    case unknown

    public static func detect(versionString: String) -> ServerFlavor {
        let lower = versionString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return .unknown }

        if lower.contains("akkoma") { return .akkoma }
        if lower.contains("pleroma") { return .pleroma }
        if lower.contains("gotosocial") { return .gotosocial }
        if lower.contains("sharkey") { return .sharkey }
        if lower.contains("iceshrimp") { return .iceshrimp }
        if lower.contains("glitch") { return .glitchSoc }
        if lower.contains("hometown") { return .hometown }
        if ServerSemanticVersion.parse(from: lower) != nil { return .mastodon }
        return .unknown
    }
}

public struct ServerSemanticVersion: Comparable, Codable, Equatable, Hashable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public static func < (lhs: ServerSemanticVersion, rhs: ServerSemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    /// Parses the leading `major.minor[.patch]` component from Mastodon/Fediverse version strings
    /// such as `"4.3.2"`, `"4.3.0+glitch"`, or `"2.7.2 (compatible; Akkoma 3.13.0)"`.
    public static func parse(from raw: String) -> ServerSemanticVersion? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let leadingToken = trimmed.split(whereSeparator: { $0 == " " || $0 == "+" || $0 == "-" || $0 == "(" }).first
        guard let leadingToken else { return nil }

        let parts = leadingToken.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        let patch = parts.count >= 3 ? parts[2] : 0
        return ServerSemanticVersion(major: parts[0], minor: parts[1], patch: patch)
    }
}

/// Declarative capability profile for a connected Fediverse server.
public struct ServerCapabilityProfile: Codable, Equatable, Hashable, Sendable {
    public let domain: String
    public let rawVersion: String
    public let flavor: ServerFlavor
    public let version: ServerSemanticVersion?

    public var supportsGroupedNotifications: Bool
    public var supportsNotificationPolicyV2: Bool
    public var supportsQuotePosts: Bool
    public var supportsServerTranslation: Bool
    public var supportsScheduledStatuses: Bool
    public var supportsPublicLocalTimeline: Bool
    public var supportsEditHistory: Bool

    public init(
        domain: String,
        rawVersion: String,
        flavor: ServerFlavor,
        version: ServerSemanticVersion?,
        supportsGroupedNotifications: Bool,
        supportsNotificationPolicyV2: Bool,
        supportsQuotePosts: Bool,
        supportsServerTranslation: Bool,
        supportsScheduledStatuses: Bool,
        supportsPublicLocalTimeline: Bool,
        supportsEditHistory: Bool
    ) {
        self.domain = domain
        self.rawVersion = rawVersion
        self.flavor = flavor
        self.version = version
        self.supportsGroupedNotifications = supportsGroupedNotifications
        self.supportsNotificationPolicyV2 = supportsNotificationPolicyV2
        self.supportsQuotePosts = supportsQuotePosts
        self.supportsServerTranslation = supportsServerTranslation
        self.supportsScheduledStatuses = supportsScheduledStatuses
        self.supportsPublicLocalTimeline = supportsPublicLocalTimeline
        self.supportsEditHistory = supportsEditHistory
    }

    public static func infer(
        domain: String,
        versionString: String,
        translationEnabled: Bool? = nil
    ) -> ServerCapabilityProfile {
        let normalizedDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let flavor = ServerFlavor.detect(versionString: versionString)
        let version = ServerSemanticVersion.parse(from: versionString)

        let isMastodonLineage = flavor == .mastodon || flavor == .glitchSoc || flavor == .hometown
        let groupedNotifications: Bool = {
            guard isMastodonLineage, let version else { return false }
            return version >= ServerSemanticVersion(major: 4, minor: 3, patch: 0)
        }()

        let notificationPolicyV2: Bool = {
            guard isMastodonLineage, let version else { return false }
            return version >= ServerSemanticVersion(major: 4, minor: 3, patch: 0)
        }()

        let quotePosts: Bool = {
            switch flavor {
            case .sharkey, .iceshrimp, .akkoma:
                return true
            case .mastodon, .glitchSoc, .hometown:
                if let version {
                    return version >= ServerSemanticVersion(major: 4, minor: 5, patch: 0)
                }
                return false
            default:
                return false
            }
        }()

        let serverTranslation: Bool = {
            if let translationEnabled { return translationEnabled }
            guard isMastodonLineage, let version else { return false }
            return version >= ServerSemanticVersion(major: 4, minor: 0, patch: 0)
        }()

        let scheduledStatuses: Bool = flavor != .gotosocial

        let editHistory: Bool = {
            switch flavor {
            case .mastodon, .glitchSoc, .hometown:
                guard let version else { return true }
                return version >= ServerSemanticVersion(major: 3, minor: 5, patch: 0)
            case .pleroma, .akkoma:
                return true
            case .gotosocial, .sharkey, .iceshrimp, .unknown:
                return false
            }
        }()

        return ServerCapabilityProfile(
            domain: normalizedDomain,
            rawVersion: versionString,
            flavor: flavor,
            version: version,
            supportsGroupedNotifications: groupedNotifications,
            supportsNotificationPolicyV2: notificationPolicyV2,
            supportsQuotePosts: quotePosts,
            supportsServerTranslation: serverTranslation,
            supportsScheduledStatuses: scheduledStatuses,
            supportsPublicLocalTimeline: true,
            supportsEditHistory: editHistory
        )
    }
}
