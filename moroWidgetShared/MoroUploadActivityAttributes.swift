//
//  MoroUploadActivityAttributes.swift
//  moroWidgetShared
//
//  Shared ActivityKit attributes for Moro's compose upload & publish Live Activity.
//

import ActivityKit
import Foundation

nonisolated struct MoroUploadActivityAttributes: ActivityAttributes {
    enum Phase: String, Codable, Hashable, Sendable {
        case uploading
        case publishing
        case completed
        case failed
    }

    struct ContentState: Codable, Hashable, Sendable {
        let phase: Phase
        let completedCount: Int
        let totalCount: Int
        let progress: Double
        let statusText: String

        init(
            phase: Phase,
            completedCount: Int,
            totalCount: Int,
            progress: Double,
            statusText: String
        ) {
            self.phase = phase
            self.completedCount = max(0, completedCount)
            self.totalCount = max(0, totalCount)
            self.progress = min(max(progress, 0.0), 1.0)
            self.statusText = statusText
        }

        var progressPercentage: Int {
            Int((progress * 100.0).rounded())
        }

        var showsCountSummary: Bool {
            totalCount > 1 && (phase == .uploading || phase == .failed)
        }

        var countSummary: String {
            "\(min(completedCount, totalCount))/\(totalCount)"
        }

        var tapDestination: MoroWidgetDestination {
            switch phase {
            case .completed:
                return .home
            case .uploading, .publishing, .failed:
                return .compose
            }
        }
    }

    let activityID: String
    let accountHandle: String
    let accent: MoroWidgetAccent
    let isScheduled: Bool

    init(
        activityID: String = UUID().uuidString,
        accountHandle: String,
        accent: MoroWidgetAccent = .default,
        isScheduled: Bool = false
    ) {
        self.activityID = activityID
        self.accountHandle = accountHandle
        self.accent = accent
        self.isScheduled = isScheduled
    }
}
