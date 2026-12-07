//
//  Marker.swift
//  MoroModels
//
//  Marker model for tracking reading position in timelines.
//

import Foundation

/// Marker content for a specific timeline
public struct MarkerContent: Codable, Equatable, Sendable {
    /// The ID of the most recently viewed entity
    public let lastReadId: String

    /// The timestamp of when the marker was set
    public let updatedAt: Date

    /// The version of the marker (used for optimistic concurrency)
    public let version: Int

    public init(lastReadId: String, updatedAt: Date, version: Int) {
        self.lastReadId = lastReadId
        self.updatedAt = updatedAt
        self.version = version
    }

    enum CodingKeys: String, CodingKey {
        case lastReadId = "last_read_id"
        case updatedAt = "updated_at"
        case version
    }
}

/// Container for all timeline markers
public struct Marker: Codable, Equatable, Sendable {
    /// Marker for the home timeline
    public let home: MarkerContent?

    /// Marker for notifications
    public let notifications: MarkerContent?

    enum CodingKeys: String, CodingKey {
        case home
        case notifications
    }

    public init(home: MarkerContent? = nil, notifications: MarkerContent? = nil) {
        self.home = home
        self.notifications = notifications
    }
}

// MARK: - Marker Timeline Types

public enum MarkerTimeline: String, Sendable {
    case home
    case notifications

    public var queryValue: String { rawValue }
}

// MARK: - Convenience Methods

public extension Marker {
    /// Get marker content for a specific timeline
    func content(for timeline: MarkerTimeline) -> MarkerContent? {
        switch timeline {
        case .home:
            return home
        case .notifications:
            return notifications
        }
    }
}
