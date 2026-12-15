//
//  FavouritesViewModel.swift
//  moro
//
//  ViewModel for favourites timeline page.
//

import Combine
import Foundation
import SwiftUI
import UIKit

@MainActor
final class FavouritesViewModel: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    enum LoadingState {
        case idle
        case loading
        case loadingMore
        case loaded
        case error(Error)
    }

    @Published private(set) var statuses: [Status] = []
    @Published private(set) var loadingState: LoadingState = .idle
    @Published private(set) var transientErrorMessage: String?
    @Published private(set) var removingIDs: Set<String> = []
    /// True when the most recent load-more page failed; drives the inline retry footer.
    @Published private(set) var loadMoreFailed = false
    @Published private(set) var hasMore = false

    private let apiClient: MastodonAPI
    private let coordinator: FeedCoordinator
    private let pageSize = 20
    private var currentMaxID: String?
    private var visitedCursors: Set<String> = []
    // A later page can overlap an earlier one; keep confirmed removals out of that page.
    private var removedDuringPaging: Set<String> = []
    private var isRequestInFlight = false
    private var didLoadInitial = false
    private var updates: AnyCancellable?

    init(apiClient: MastodonAPI, feedCoordinator: FeedCoordinator? = nil) {
        self.apiClient = apiClient
        coordinator = feedCoordinator ?? .shared
        updates = coordinator.sessionUpdates().sink { [weak self] in self?.incorporate($0) }
    }

    var isLoading: Bool {
        switch loadingState {
        case .loading, .loadingMore: return true
        default: return false
        }
    }

    var isLoadingMore: Bool {
        if case .loadingMore = loadingState { return true }
        return false
    }

    func loadInitial() async {
        guard !didLoadInitial else { return }
        didLoadInitial = true
        await fetch(reset: true)
    }

    func refresh() async {
        await fetch(reset: true)
    }

    func loadMore() async {
        guard hasMore, currentMaxID != nil else { return }
        await fetch(reset: false)
    }

    private func fetch(reset: Bool) async {
        guard !isRequestInFlight, removingIDs.isEmpty else { return }
        isRequestInFlight = true
        loadingState = reset ? .loading : .loadingMore
        loadMoreFailed = false
        if reset { removedDuringPaging = [] }
        let cursor = reset ? nil : currentMaxID
        defer { isRequestInFlight = false }

        do {
            let page = try await apiClient.fetchFavouritedPage(maxID: cursor, limit: pageSize)
            try Task.checkCancellation()
            if reset {
                statuses = []
                visitedCursors = []
            }
            var seen = Set(statuses.map(\.id))
            statuses.append(contentsOf: page.statuses.filter {
                !removedDuringPaging.contains($0.displayStatus.id) && seen.insert($0.id).inserted
            })
            if let cursor { visitedCursors.insert(cursor) }
            currentMaxID = page.nextMaxID.flatMap { visitedCursors.contains($0) ? nil : $0 }
            hasMore = currentMaxID != nil
            loadingState = .loaded
            transientErrorMessage = nil
        } catch is CancellationError {
            didLoadInitial = false
            loadingState = statuses.isEmpty ? .idle : .loaded
        } catch {
            if reset {
                loadingState = .error(error)
                transientErrorMessage = MoroL10n.FavouritesVM.loadFailed
            } else {
                loadingState = .loaded
                loadMoreFailed = true
            }
        }
    }

    func removeFavourite(_ status: Status) async {
        let target = status.displayStatus
        let targetID = target.id
        guard !removingIDs.contains(targetID) else { return }
        guard let originalIndex = statuses.firstIndex(where: { $0.id == status.id || $0.displayStatus.id == targetID }) else { return }
        let removedStatus = statuses[originalIndex]
        let expectedCount = max(0, target.favouritesCount - 1)

        let removalAnimation: Animation? = UIAccessibility.isReduceMotionEnabled
            ? nil
            : AnimationTokens.easing.easeOutMD

        removingIDs.insert(targetID)
        removedDuringPaging.insert(targetID)
        withAnimation(removalAnimation) {
            _ = statuses.remove(at: originalIndex)
        }
        AppFeedbackCenter.shared.showSuccess(MoroL10n.FavouritesVM.unfavourited, autoDismissAfter: 3.0)
        defer { removingIDs.remove(targetID) }

        let session = coordinator.currentSession
        do {
            let result = try await apiClient.unfavouriteStatus(id: targetID)
            try Task.checkCancellation()
            let normalized = result.displayStatus.updating(
                favouritesCount: result.displayStatus.favouritesCount == target.favouritesCount
                    ? expectedCount
                    : result.displayStatus.favouritesCount,
                favourited: false
            )
            guard session == coordinator.currentSession, normalized.id == targetID else { return }
            coordinator.publishUpdate(.post(normalized), interaction: .init(normalized, action: .favourite))
            transientErrorMessage = nil
        } catch {
            removedDuringPaging.remove(targetID)
            if !statuses.contains(where: { $0.id == removedStatus.id || $0.displayStatus.id == targetID }) {
                withAnimation(removalAnimation) {
                    statuses.insert(removedStatus, at: min(originalIndex, statuses.count))
                }
            }
            transientErrorMessage = MoroL10n.FavouritesVM.unfavouriteFailedDetail
            AppFeedbackCenter.shared.showError(MoroL10n.FavouritesVM.unfavouriteFailed)
        }
    }

    func removeStatus(id: String) {
        removeLocal(id: id)
    }

    func votePoll(pollID: String, choices: [Int]) async -> Bool {
        do {
            let updatedPoll = try await apiClient.votePoll(pollID: pollID, choices: choices)
            guard let owner = statuses.first(where: { $0.displayStatus.poll?.id == pollID }) else {
                return false
            }
            let updated = owner.updating(poll: updatedPoll)
            coordinator.publishUpdate(.post(updated))
            return true
        } catch {
            return false
        }
    }

    private func removeLocal(id: String) {
        removedDuringPaging.insert(id)
        statuses.removeAll { $0.id == id || $0.displayStatus.id == id }
    }

    private func incorporate(_ update: UpdatedElement) {
        switch update {
        case .deletedPost(let id):
            removeLocal(id: id)
        case .interaction(let change):
            guard let current = statuses.first(where: { $0.displayStatus.id == change.id }) else { return }
            incorporate(.post(change.applying(to: current.displayStatus)))
        case .post(let post):
            if post.favourited { removedDuringPaging.remove(post.id) }
            guard statuses.contains(where: { $0.displayStatus.id == post.id }) else { return }
            if !post.favourited {
                removeLocal(id: post.id)
            } else {
                statuses = statuses.map { $0.incorporatingDisplayStatusUpdate(post) }
            }
        default:
            break
        }
    }
}
