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
    let topicChanges = PassthroughSubject<(scope: String, name: String, following: Bool), Never>()
    
    /// Shared singleton instance
    static let shared = FeedCoordinator()
    
    // Persistence consumers must not see optimistic frames or rollback snapshots.
    let committedPosts = PassthroughSubject<(session: String, event: UpdatedElement), Never>()
    private let sessionID: String?
    var currentSession: String { sessionID ?? RelationshipStore.shared.activeScope }

    init(sessionID: String? = nil) { self.sessionID = sessionID }
    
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
        guard !transient else { return }
        switch update {
        case .post, .deletedPost:
            committedPosts.send((session, interaction.map(UpdatedElement.interaction) ?? update))
        default: break
        }
    }
}

/// Protocol for ViewModels that can incorporate updates
protocol FeedCoordinatorUpdatable {
    func incorporateUpdate(_ update: UpdatedElement)
}
