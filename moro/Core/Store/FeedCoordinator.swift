//
//  FeedCoordinator.swift
//  moro
//
//  Central coordinator for publishing status updates across the app.
//  All ViewModels listen to updates and incorporate them into their local state.
//

import Foundation
import Combine
import SwiftUI

/// Types of updates that can be published
enum UpdatedElement {
    case deletedPost(String)  // Status ID
    case createdPost(Status)
    case post(Status)
    case interaction(NotificationInteractionUpdate)
    case hashtag(Status.Tag)
    case relationship(Relationship)
}

/// Central coordinator for feed updates
@MainActor
final class FeedCoordinator: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    /// Published property that ViewModels can observe
    @Published var mostRecentUpdate: UpdatedElement?
    let updates = PassthroughSubject<UpdatedElement, Never>()
    let topicListRefreshes = PassthroughSubject<String, Never>()
    let topicChanges = PassthroughSubject<(scope: String, name: String, following: Bool), Never>()
    
    /// Shared singleton instance
    static let shared = FeedCoordinator(notificationSnapshots: .shared)
    
    // Persistence consumers must not see optimistic frames or rollback snapshots.
    let committedPosts = PassthroughSubject<(session: String, event: UpdatedElement), Never>()
    private let session: () -> String
    var currentSession: String { session() }

    let notificationSnapshots: NotificationSnapshotStore?

    init(sessionID: String? = nil, notificationSnapshots: NotificationSnapshotStore? = nil) {
        self.notificationSnapshots = notificationSnapshots
        session = { sessionID ?? RelationshipStore.shared.activeScope }
    }

    init(session: @escaping () -> String) {
        self.session = session
        self.notificationSnapshots = nil
    }

    /// Retained screens belong to the account they were created for. A new
    /// subscriber must not replay a previous account's last whole-post event.
    func sessionUpdates(for sessionID: String? = nil) -> AnyPublisher<UpdatedElement, Never> {
        let captured = currentSession
        let owner = captured.isEmpty ? captured : (sessionID ?? captured)
        return updates.filter { [weak self] _ in self?.currentSession == owner }.eraseToAnyPublisher()
    }

    /// Publish an update to all listening ViewModels
    func publishUpdate(_ update: UpdatedElement, transient: Bool = false,
                       interaction: NotificationInteractionUpdate? = nil) {
        let session = currentSession
        mostRecentUpdate = update
        updates.send(update)
        if case .interaction = update {
            // A delta is meaningful only for live readers of the same session.
            mostRecentUpdate = nil
        }
        guard !transient, session == currentSession else { return }
        switch update {
        case .post:
            // Only confirmed interaction deltas update notification rows and snapshots.
            guard let interaction else { return }
            if !session.isEmpty, let notificationSnapshots {
                notificationSnapshots.applyInteraction(interaction, for: notificationSnapshots.session(for: session))
            }
            committedPosts.send((session, .interaction(interaction)))
        case .deletedPost(let id):
            if !session.isEmpty, let notificationSnapshots {
                notificationSnapshots.erasePost(id, for: notificationSnapshots.session(for: session))
            }
            committedPosts.send((session, update))
        default: break
        }
    }
}

/// Protocol for ViewModels that can incorporate updates
protocol FeedCoordinatorUpdatable {
    func incorporateUpdate(_ update: UpdatedElement)
}
