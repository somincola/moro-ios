//
//  PostInteractionService.swift
//  moro
//
//  Unified service for handling post interactions (like, boost, bookmark).
//  Implements optimistic updates and error rollback.
//

import Foundation
import Combine
import SwiftUI

/// Service for handling post interactions
@MainActor
final class PostInteractionService: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private struct InFlightEntry {
        let action: PostAction
        let token: UUID
    }

    /// Per-canonical-status-ID in-flight operations. Different posts execute concurrently while
    /// repeated taps/swipes on the same canonical post (or its reblog wrapper) stay serialized.
    private var inFlightActions: [String: InFlightEntry] = [:]

    /// Active alert to show
    @Published var activeAlert: InteractionAlert?
    
    /// Types of post actions
    enum PostAction: Equatable {
        case favourite
        case unfavourite
        case boost
        case unboost
        case bookmark
        case unbookmark
    }
    
    /// Types of alerts
    enum InteractionAlert: Identifiable {
        case confirmBoost(didConfirm: (Bool) -> Void)
        
        var id: String {
            switch self {
            case .confirmBoost:
                return "confirmBoost"
            }
        }
    }
    
    private let apiClient: MastodonAPI
    private let feedCoordinator: FeedCoordinator
    
    @MainActor
    init(apiClient: MastodonAPI, feedCoordinator: FeedCoordinator? = nil) {
        self.apiClient = apiClient
        self.feedCoordinator = feedCoordinator ?? FeedCoordinator.shared
    }

    /// Returns whether the canonical post (`status.displayStatus.id`) currently has an in-flight
    /// like/boost/bookmark mutation.
    func isPerformingAction(for statusID: String) -> Bool {
        inFlightActions[statusID] != nil
    }

    func inFlightAction(for statusID: String) -> PostAction? {
        inFlightActions[statusID]?.action
    }
    
    // MARK: - Synchronous Dispatch API (Immediate Acceptance Check)

    /// Synchronously claims the per-post lock, publishes the optimistic update, and schedules
    /// the network call. Returns `false` if this canonical post already has a mutation in flight.
    @discardableResult
    func beginToggleFavourite(_ status: Status) -> Bool {
        guard let claim = claimToggleFavourite(status) else { return false }
        Task { @MainActor [weak self] in
            await self?.executeToggleFavourite(claim)
        }
        return true
    }

    /// Synchronously validates and starts boost/unboost. Confirmation dialogs do not hold the
    /// per-post lock until the user confirms.
    @discardableResult
    func beginToggleBoost(_ status: Status, askFirst: Bool? = nil) -> Bool {
        let targetStatus = status.displayStatus
        let targetStatusID = targetStatus.id
        guard inFlightActions[targetStatusID] == nil else { return false }

        let shouldAskFirst = askFirst ?? AppSettings.shared.askBeforeBoostingAPost
        if shouldAskFirst && !targetStatus.reblogged {
            presentBoostConfirmation(for: status)
            return true
        }

        guard let claim = claimToggleBoost(status) else { return false }
        Task { @MainActor [weak self] in
            await self?.executeToggleBoost(claim)
        }
        return true
    }

    /// Synchronously claims the per-post lock, publishes the optimistic bookmark update, and
    /// schedules the network call.
    @discardableResult
    func beginToggleBookmark(_ status: Status) -> Bool {
        guard let claim = claimToggleBookmark(status) else { return false }
        Task { @MainActor [weak self] in
            await self?.executeToggleBookmark(claim)
        }
        return true
    }

    // MARK: - Async Public API
    
    /// Unlike the dispatch APIs below, this returns only a confirmed server write.
    /// The caller already owns confirmation and uses a private optimistic channel.
    func confirmedToggle(_ action: NotificationPostAction, on status: Status) async -> Status? {
        guard !Task.isCancelled else { return nil }
        switch action {
        case .favourite:
            guard let claim = claimToggleFavourite(status) else { return nil }
            return await executeToggleFavourite(claim)
        case .boost:
            guard let claim = claimToggleBoost(status) else { return nil }
            return await executeToggleBoost(claim)
        case .bookmark:
            guard let claim = claimToggleBookmark(status) else { return nil }
            return await executeToggleBookmark(claim)
        case .reply: return nil
        }
    }

    /// Handle favourite/unfavourite action
    @discardableResult
    func toggleFavourite(_ status: Status) async -> Bool {
        guard let claim = claimToggleFavourite(status) else { return false }
        await executeToggleFavourite(claim)
        return true
    }
    
    /// Handle boost/unboost action
    @discardableResult
    func toggleBoost(_ status: Status, askFirst: Bool? = nil) async -> Bool {
        let targetStatus = status.displayStatus
        let targetStatusID = targetStatus.id
        guard inFlightActions[targetStatusID] == nil else { return false }
        
        // Determine if we should ask first:
        // 1. If askFirst is explicitly provided, use it
        // 2. Otherwise, check AppSettings
        let shouldAskFirst = askFirst ?? AppSettings.shared.askBeforeBoostingAPost
        
        // If asking first and not currently boosted, show confirmation without holding the lock
        // until the user actually confirms.
        if shouldAskFirst && !targetStatus.reblogged {
            presentBoostConfirmation(for: status)
            return true
        }
        
        guard let claim = claimToggleBoost(status) else { return false }
        await executeToggleBoost(claim)
        return true
    }
    
    /// Handle bookmark/unbookmark action
    @discardableResult
    func toggleBookmark(_ status: Status) async -> Bool {
        guard let claim = claimToggleBookmark(status) else { return false }
        await executeToggleBookmark(claim)
        return true
    }
    
    /// Clear any pending actions (e.g., on view appear)
    func clearPendingActions() {
        inFlightActions.removeAll()
        activeAlert = nil
    }

    // MARK: - Claim & Execution Helpers

    private struct FavouriteClaim {
        let session: String
        let originalStatus: Status
        let targetStatusID: String
        let isCurrentlyFavourited: Bool
        let originalCount: Int
        let expectedCount: Int
        let token: UUID
    }

    private struct BoostClaim {
        let session: String
        let originalStatus: Status
        let targetStatusID: String
        let isCurrentlyBoosted: Bool
        let originalCount: Int
        let expectedCount: Int
        let token: UUID
    }

    private struct BookmarkClaim {
        let session: String
        let originalStatus: Status
        let targetStatusID: String
        let isCurrentlyBookmarked: Bool
        let token: UUID
    }

    private func claimToggleFavourite(_ status: Status) -> FavouriteClaim? {
        let session = feedCoordinator.currentSession
        let targetStatus = status.displayStatus
        let targetStatusID = targetStatus.id
        guard inFlightActions[targetStatusID] == nil else { return nil }

        let isCurrentlyFavourited = targetStatus.favourited
        let expectedCount = isCurrentlyFavourited
            ? max(0, targetStatus.favouritesCount - 1)
            : targetStatus.favouritesCount + 1
        let token = UUID()
        inFlightActions[targetStatusID] = InFlightEntry(
            action: isCurrentlyFavourited ? .unfavourite : .favourite,
            token: token
        )

        let optimisticStatus = status.updating(
            favouritesCount: expectedCount,
            favourited: !isCurrentlyFavourited
        )
        feedCoordinator.publishUpdate(.post(optimisticStatus), transient: true)

        return FavouriteClaim(
            session: session,
            originalStatus: status,
            targetStatusID: targetStatusID,
            isCurrentlyFavourited: isCurrentlyFavourited,
            originalCount: targetStatus.favouritesCount,
            expectedCount: expectedCount,
            token: token
        )
    }

    @discardableResult
    private func executeToggleFavourite(_ claim: FavouriteClaim) async -> Status? {
        let session = claim.session
        defer { releaseInFlight(statusID: claim.targetStatusID, token: claim.token) }
        guard session == feedCoordinator.currentSession else { return nil }

        do {
            let result = try await (claim.isCurrentlyFavourited
                ? apiClient.unfavouriteStatus(id: claim.targetStatusID)
                : apiClient.favouriteStatus(id: claim.targetStatusID))

            try Task.checkCancellation()
            guard result.displayStatus.id == claim.targetStatusID else { throw URLError(.cannotParseResponse) }
            guard session == feedCoordinator.currentSession else { return nil }
            let value = normalizedFavouriteResult(
                result.displayStatus, originalCount: claim.originalCount, expectedCount: claim.expectedCount,
                shouldBeFavourited: !claim.isCurrentlyFavourited)
            feedCoordinator.publishUpdate(.post(value), interaction: .init(value, action: .favourite))
            return value
        } catch {
            guard session == feedCoordinator.currentSession else { return nil }
            feedCoordinator.publishUpdate(.post(claim.originalStatus), transient: true)
            guard !Task.isCancelled, !(error is CancellationError) else { return nil }
            AppFeedbackCenter.shared.showError(MoroL10n.StatusAction.failureToastLike)
            AppLogger.error("Failed to toggle favourite: \(error)")
            return nil
        }
    }

    private func presentBoostConfirmation(for status: Status) {
        let session = feedCoordinator.currentSession
        activeAlert = .confirmBoost { [weak self] confirmed in
            guard confirmed else { return }
            Task { @MainActor in
                guard let self, self.feedCoordinator.currentSession == session else { return }
                await self.toggleBoost(status, askFirst: false)
            }
        }
    }

    private func claimToggleBoost(_ status: Status) -> BoostClaim? {
        let session = feedCoordinator.currentSession
        let targetStatus = status.displayStatus
        let targetStatusID = targetStatus.id
        guard inFlightActions[targetStatusID] == nil else { return nil }

        let isCurrentlyBoosted = targetStatus.reblogged
        let expectedCount = isCurrentlyBoosted
            ? max(0, targetStatus.reblogsCount - 1)
            : targetStatus.reblogsCount + 1
        let token = UUID()
        inFlightActions[targetStatusID] = InFlightEntry(
            action: isCurrentlyBoosted ? .unboost : .boost,
            token: token
        )

        let optimisticStatus = status.updating(
            reblogsCount: expectedCount,
            reblogged: !isCurrentlyBoosted
        )
        feedCoordinator.publishUpdate(.post(optimisticStatus), transient: true)

        return BoostClaim(
            session: session,
            originalStatus: status,
            targetStatusID: targetStatusID,
            isCurrentlyBoosted: isCurrentlyBoosted,
            originalCount: targetStatus.reblogsCount,
            expectedCount: expectedCount,
            token: token
        )
    }

    @discardableResult
    private func executeToggleBoost(_ claim: BoostClaim) async -> Status? {
        let session = claim.session
        defer { releaseInFlight(statusID: claim.targetStatusID, token: claim.token) }
        guard session == feedCoordinator.currentSession else { return nil }

        do {
            let result = try await (claim.isCurrentlyBoosted
                ? apiClient.unreblogStatus(id: claim.targetStatusID)
                : apiClient.reblogStatus(id: claim.targetStatusID))

            try Task.checkCancellation()
            guard result.displayStatus.id == claim.targetStatusID else { throw URLError(.cannotParseResponse) }
            guard session == feedCoordinator.currentSession else { return nil }
            let value = normalizedBoostResult(
                result.displayStatus, originalCount: claim.originalCount, expectedCount: claim.expectedCount,
                shouldBeReblogged: !claim.isCurrentlyBoosted)
            feedCoordinator.publishUpdate(.post(value), interaction: .init(value, action: .boost))
            return value
        } catch {
            guard session == feedCoordinator.currentSession else { return nil }
            feedCoordinator.publishUpdate(.post(claim.originalStatus), transient: true)
            guard !Task.isCancelled, !(error is CancellationError) else { return nil }
            AppFeedbackCenter.shared.showError(MoroL10n.StatusAction.failureToastRepost)
            AppLogger.error("Failed to toggle boost: \(error)")
            return nil
        }
    }

    private func claimToggleBookmark(_ status: Status) -> BookmarkClaim? {
        let session = feedCoordinator.currentSession
        let targetStatus = status.displayStatus
        let targetStatusID = targetStatus.id
        guard inFlightActions[targetStatusID] == nil else { return nil }

        let isCurrentlyBookmarked = targetStatus.bookmarked
        let token = UUID()
        inFlightActions[targetStatusID] = InFlightEntry(
            action: isCurrentlyBookmarked ? .unbookmark : .bookmark,
            token: token
        )

        let optimisticStatus = status.updating(bookmarked: !isCurrentlyBookmarked)
        feedCoordinator.publishUpdate(.post(optimisticStatus), transient: true)

        return BookmarkClaim(
            session: session,
            originalStatus: status,
            targetStatusID: targetStatusID,
            isCurrentlyBookmarked: isCurrentlyBookmarked,
            token: token
        )
    }

    @discardableResult
    private func executeToggleBookmark(_ claim: BookmarkClaim) async -> Status? {
        defer { releaseInFlight(statusID: claim.targetStatusID, token: claim.token) }

        guard claim.session == feedCoordinator.currentSession else { return nil }
        do {
            let result = try await (claim.isCurrentlyBookmarked
                ? apiClient.unbookmarkStatus(id: claim.targetStatusID)
                : apiClient.bookmarkStatus(id: claim.targetStatusID))

            try Task.checkCancellation()
            guard result.displayStatus.id == claim.targetStatusID else { throw URLError(.cannotParseResponse) }
            guard claim.session == feedCoordinator.currentSession else { return nil }
            let value = result.displayStatus.updating(bookmarked: !claim.isCurrentlyBookmarked)
            feedCoordinator.publishUpdate(
                .post(value),
                interaction: .init(value, action: .bookmark)
            )
            return value
        } catch {
            guard claim.session == feedCoordinator.currentSession else { return nil }
            feedCoordinator.publishUpdate(.post(claim.originalStatus), transient: true)
            guard !Task.isCancelled, !(error is CancellationError) else { return nil }
            AppFeedbackCenter.shared.showError(MoroL10n.StatusAction.failureToastBookmark)
            AppLogger.error("Failed to toggle bookmark: \(error)")
            return nil
        }
    }

    private func releaseInFlight(statusID: String, token: UUID) {
        if inFlightActions[statusID]?.token == token {
            inFlightActions.removeValue(forKey: statusID)
        }
    }

    private func normalizedFavouriteResult(
        _ result: Status,
        originalCount: Int,
        expectedCount: Int,
        shouldBeFavourited: Bool
    ) -> Status {
        // A successful write can still serialize the pre-write flag and aggregate count.
        // Keep its acknowledged delta unless the server supplies a different count.
        return result.updating(
            favouritesCount: result.favouritesCount == originalCount ? expectedCount : result.favouritesCount,
            favourited: shouldBeFavourited
        )
    }

    private func normalizedBoostResult(
        _ result: Status,
        originalCount: Int,
        expectedCount: Int,
        shouldBeReblogged: Bool
    ) -> Status {
        return result.updating(
            reblogsCount: result.reblogsCount == originalCount ? expectedCount : result.reblogsCount,
            reblogged: shouldBeReblogged
        )
    }
}
