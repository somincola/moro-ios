//
//  ComposeLiveActivityController.swift
//  moro
//
//  Drives the compose media upload & publish Live Activity (Dynamic Island + Lock Screen).
//

import ActivityKit
import Foundation
import MoroLocalization

protocol ComposeLiveActivityBackend: AnyObject {
    var areActivitiesEnabled: Bool { get }
    func start(
        attributes: MoroUploadActivityAttributes,
        state: MoroUploadActivityAttributes.ContentState
    ) -> String?
    func update(
        id: String,
        state: MoroUploadActivityAttributes.ContentState
    ) async
    func end(
        id: String,
        finalState: MoroUploadActivityAttributes.ContentState,
        dismissalAfter seconds: TimeInterval?
    ) async
}

final class ActivityKitLiveActivityBackend: ComposeLiveActivityBackend {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private var activities: [String: Activity<MoroUploadActivityAttributes>] = [:]

    var areActivitiesEnabled: Bool {
        let processInfo = ProcessInfo.processInfo
        if processInfo.environment["XCTestConfigurationFilePath"] != nil
            || processInfo.environment["UITEST_ISOLATED_DEFAULTS"] == "1"
        {
            return false
        }
        return ActivityAuthorizationInfo().areActivitiesEnabled
    }

    func start(
        attributes: MoroUploadActivityAttributes,
        state: MoroUploadActivityAttributes.ContentState
    ) -> String? {
        guard areActivitiesEnabled else { return nil }
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(5 * 60))
        do {
            let activity = try Activity<MoroUploadActivityAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            activities[activity.id] = activity
            return activity.id
        } catch {
            AppLogger.debug("[LiveActivity] Failed to start compose upload activity: \(error)")
            return nil
        }
    }

    func update(
        id: String,
        state: MoroUploadActivityAttributes.ContentState
    ) async {
        guard let activity = activities[id] else { return }
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(5 * 60))
        await activity.update(content)
    }

    func end(
        id: String,
        finalState: MoroUploadActivityAttributes.ContentState,
        dismissalAfter seconds: TimeInterval?
    ) async {
        guard let activity = activities.removeValue(forKey: id) else { return }
        let content = ActivityContent(state: finalState, staleDate: nil)
        let policy: ActivityUIDismissalPolicy
        if let seconds, seconds > 0 {
            policy = .after(Date().addingTimeInterval(seconds))
        } else {
            policy = .immediate
        }
        await activity.end(content, dismissalPolicy: policy)
    }
}

enum ComposeLiveActivityStateBuilder {
    static func uploadingState(
        uploadedCount: Int,
        uploadingProgressSum: Double,
        totalCount: Int
    ) -> MoroUploadActivityAttributes.ContentState {
        let safeTotal = max(1, totalCount)
        let clampedUploaded = min(max(0, uploadedCount), safeTotal)
        let rawProgress = (Double(clampedUploaded) + max(0, uploadingProgressSum)) / Double(safeTotal)
        // Reserve 0.85–1.0 for the final status publish step.
        let scaledProgress = min(max(rawProgress * 0.82, 0.08), 0.82)
        let text: String
        if safeTotal <= 1 {
            text = MoroL10n.LiveActivity.uploadingSingle
        } else {
            text = MoroL10n.LiveActivity.uploadingProgress(min(clampedUploaded + 1, safeTotal), safeTotal)
        }
        return MoroUploadActivityAttributes.ContentState(
            phase: .uploading,
            completedCount: clampedUploaded,
            totalCount: safeTotal,
            progress: scaledProgress,
            statusText: text
        )
    }

    static func uploadFailedState(
        uploadedCount: Int,
        totalCount: Int
    ) -> MoroUploadActivityAttributes.ContentState {
        let safeTotal = max(1, totalCount)
        let clampedUploaded = min(max(0, uploadedCount), safeTotal)
        return MoroUploadActivityAttributes.ContentState(
            phase: .failed,
            completedCount: clampedUploaded,
            totalCount: safeTotal,
            progress: Double(clampedUploaded) / Double(safeTotal),
            statusText: MoroL10n.LiveActivity.uploadFailed
        )
    }

    static func publishingState(
        mediaCount: Int,
        isScheduled: Bool
    ) -> MoroUploadActivityAttributes.ContentState {
        MoroUploadActivityAttributes.ContentState(
            phase: .publishing,
            completedCount: mediaCount,
            totalCount: mediaCount,
            progress: 0.9,
            statusText: isScheduled ? MoroL10n.LiveActivity.scheduling : MoroL10n.LiveActivity.publishing
        )
    }

    static func completedState(
        mediaCount: Int,
        isScheduled: Bool
    ) -> MoroUploadActivityAttributes.ContentState {
        MoroUploadActivityAttributes.ContentState(
            phase: .completed,
            completedCount: mediaCount,
            totalCount: mediaCount,
            progress: 1.0,
            statusText: isScheduled ? MoroL10n.LiveActivity.scheduled : MoroL10n.LiveActivity.published
        )
    }

    static func publishFailedState(
        mediaCount: Int
    ) -> MoroUploadActivityAttributes.ContentState {
        MoroUploadActivityAttributes.ContentState(
            phase: .failed,
            completedCount: mediaCount,
            totalCount: mediaCount,
            progress: 0.9,
            statusText: MoroL10n.LiveActivity.publishFailed
        )
    }
}

@MainActor
final class ComposeLiveActivityController {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private let backend: ComposeLiveActivityBackend
    private(set) var activeActivityID: String?
    private(set) var lastState: MoroUploadActivityAttributes.ContentState?

    init(backend: ComposeLiveActivityBackend? = nil) {
        self.backend = backend ?? ActivityKitLiveActivityBackend()
    }

    var isActive: Bool {
        activeActivityID != nil
    }

    func syncMediaUploadProgress(
        uploadingProgressSum: Double,
        uploadingCount: Int,
        uploadedCount: Int,
        failedCount: Int,
        totalCount: Int,
        accountHandle: String,
        accent: MoroWidgetAccent
    ) {
        guard totalCount > 0 else {
            cancelIfActive()
            return
        }

        if uploadingCount > 0 {
            let state = ComposeLiveActivityStateBuilder.uploadingState(
                uploadedCount: uploadedCount,
                uploadingProgressSum: uploadingProgressSum,
                totalCount: totalCount
            )
            startOrUpdate(
                state: state,
                accountHandle: accountHandle,
                accent: accent,
                isScheduled: false
            )
            return
        }

        if failedCount > 0, let id = activeActivityID {
            let state = ComposeLiveActivityStateBuilder.uploadFailedState(
                uploadedCount: uploadedCount,
                totalCount: totalCount
            )
            activeActivityID = nil
            lastState = state
            Task {
                await backend.end(id: id, finalState: state, dismissalAfter: 6)
            }
            return
        }

        // All media finished uploading while user is still editing text: keep quiet until publish.
        if activeActivityID != nil {
            cancelIfActive()
        }
    }

    func beginPublishing(
        mediaCount: Int,
        isScheduled: Bool,
        accountHandle: String,
        accent: MoroWidgetAccent
    ) {
        // Show Dynamic Island publishing progress when media is attached, scheduled, or already active.
        guard mediaCount > 0 || isScheduled || activeActivityID != nil else { return }
        let state = ComposeLiveActivityStateBuilder.publishingState(
            mediaCount: mediaCount,
            isScheduled: isScheduled
        )
        startOrUpdate(
            state: state,
            accountHandle: accountHandle,
            accent: accent,
            isScheduled: isScheduled
        )
    }

    func finishPublishing(
        succeeded: Bool,
        mediaCount: Int,
        isScheduled: Bool
    ) {
        guard let id = activeActivityID else { return }
        let state = succeeded
            ? ComposeLiveActivityStateBuilder.completedState(mediaCount: mediaCount, isScheduled: isScheduled)
            : ComposeLiveActivityStateBuilder.publishFailedState(mediaCount: mediaCount)
        activeActivityID = nil
        lastState = state
        let dismissalDelay: TimeInterval = succeeded ? 4 : 6
        Task {
            await backend.end(id: id, finalState: state, dismissalAfter: dismissalDelay)
        }
    }

    func cancelIfActive() {
        guard let id = activeActivityID else { return }
        let fallback = lastState ?? MoroUploadActivityAttributes.ContentState(
            phase: .uploading,
            completedCount: 0,
            totalCount: 0,
            progress: 0,
            statusText: ""
        )
        activeActivityID = nil
        lastState = nil
        Task {
            await backend.end(id: id, finalState: fallback, dismissalAfter: nil)
        }
    }

    private func startOrUpdate(
        state: MoroUploadActivityAttributes.ContentState,
        accountHandle: String,
        accent: MoroWidgetAccent,
        isScheduled: Bool
    ) {
        if let id = activeActivityID {
            guard state != lastState else { return }
            lastState = state
            Task {
                await backend.update(id: id, state: state)
            }
        } else {
            guard backend.areActivitiesEnabled else { return }
            let attributes = MoroUploadActivityAttributes(
                accountHandle: accountHandle,
                accent: accent,
                isScheduled: isScheduled
            )
            if let id = backend.start(attributes: attributes, state: state) {
                activeActivityID = id
                lastState = state
            }
        }
    }
}
