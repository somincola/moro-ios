//
//  PostSwipeListCoordinator.swift
//  moro
//
//  Targeted per-row neighbor morph coordination and single-row lock for post swipe gestures.
//  Uses per-row Combine subjects so only the swiped row and its two immediate neighbors
//  update during a drag, keeping scrolling and idle rows free of invalidations.
//

import Combine
import SwiftUI

/// Per-window drawer activity gate checked synchronously by post swipe recognizers and floating
/// collapse pills. Each `RootTabCoordinator` owns its own instance so opening a drawer or creating
/// a new window on iPad never affects swipe/collapse behavior in other open windows.
@MainActor
final class PostSwipeDrawerGate {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    let drawerDidActivate = PassthroughSubject<Void, Never>()
    let isActiveSubject = CurrentValueSubject<Bool, Never>(false)

    private(set) var isDrawerActive: Bool = false

    func setDrawerActive(_ active: Bool) {
        guard isDrawerActive != active else { return }
        isDrawerActive = active
        isActiveSubject.send(active)
        if active {
            drawerDidActivate.send()
        }
    }
}

private struct PostSwipeDrawerGateKey: EnvironmentKey {
    static let defaultValue: PostSwipeDrawerGate? = nil
}

extension EnvironmentValues {
    var postSwipeDrawerGate: PostSwipeDrawerGate? {
        get { self[PostSwipeDrawerGateKey.self] }
        set { self[PostSwipeDrawerGateKey.self] = newValue }
    }
}

/// Coordinates single-row swipe exclusivity and adjacent-row corner/divider morphing within one list.
@MainActor
final class PostSwipeListCoordinator: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    struct NeighborMorph: Equatable {
        var topCornerProgress: CGFloat = 0
        var bottomCornerProgress: CGFloat = 0
        var bottomDividerFade: CGFloat = 0

        static let zero = NeighborMorph()

        var hasVisualEffect: Bool {
            topCornerProgress > 0.001 || bottomCornerProgress > 0.001 || bottomDividerFade > 0.001
        }
    }

    struct NeighborMorphUpdate {
        let morph: NeighborMorph
        let animation: Animation?

        static let zero = NeighborMorphUpdate(morph: .zero, animation: nil)
    }

    /// Row currently holding the active drag gesture (at most one per list).
    private(set) var activeRowID: String?

    /// Row currently visually elevated / animating back.
    private(set) var visualRowID: String?

    /// Notifies a previously settling row to reset immediately if a different row starts swiping.
    let cancelRowSubject = PassthroughSubject<String, Never>()

    private var subjects: [String: CurrentValueSubject<NeighborMorphUpdate, Never>] = [:]
    private var currentAboveID: String?
    private var currentBelowID: String?

    func register(
        subject: CurrentValueSubject<NeighborMorphUpdate, Never>,
        for rowID: String
    ) {
        subjects[rowID] = subject
        if rowID != currentAboveID && rowID != currentBelowID && subject.value.morph != .zero {
            subject.send(.zero)
        }
    }

    func subject(for rowID: String) -> CurrentValueSubject<NeighborMorphUpdate, Never> {
        if let existing = subjects[rowID] {
            return existing
        }
        let subject = CurrentValueSubject<NeighborMorphUpdate, Never>(.zero)
        subjects[rowID] = subject
        return subject
    }

    func unregister(
        rowID: String,
        subject: CurrentValueSubject<NeighborMorphUpdate, Never>? = nil
    ) {
        if activeRowID == rowID || visualRowID == rowID {
            endSwipe(for: rowID, animation: nil)
            finishVisualSettlement(for: rowID)
        }
        if subject == nil || subjects[rowID] === subject {
            subjects.removeValue(forKey: rowID)
        }
    }

    func canBeginSwipe(for rowID: String) -> Bool {
        activeRowID == nil || activeRowID == rowID
    }

    func beginSwipe(for rowID: String, aboveID: String?, belowID: String?) -> Bool {
        guard canBeginSwipe(for: rowID) else { return false }

        if let previousVisual = visualRowID, previousVisual != rowID {
            cancelRowSubject.send(previousVisual)
            clearNeighbors(animation: nil)
        }

        activeRowID = rowID
        visualRowID = rowID
        currentAboveID = aboveID
        currentBelowID = belowID
        return true
    }

    func updateSwipe(
        for rowID: String,
        aboveID: String?,
        belowID: String?,
        progress: CGFloat,
        animation: Animation? = nil
    ) {
        guard visualRowID == rowID else { return }

        let clamped = min(max(progress, 0), 1)

        // If the list reordered or collapsed mid-drag, clear stale neighbor IDs cleanly.
        if currentAboveID != aboveID {
            if let oldAbove = currentAboveID {
                send(.zero, to: oldAbove, animation: animation)
            }
            currentAboveID = aboveID
        }
        if currentBelowID != belowID {
            if let oldBelow = currentBelowID {
                send(.zero, to: oldBelow, animation: animation)
            }
            currentBelowID = belowID
        }

        if let aboveID {
            send(
                NeighborMorph(
                    topCornerProgress: 0,
                    bottomCornerProgress: clamped,
                    bottomDividerFade: clamped
                ),
                to: aboveID,
                animation: animation
            )
        }
        if let belowID {
            send(
                NeighborMorph(
                    topCornerProgress: clamped,
                    bottomCornerProgress: 0,
                    bottomDividerFade: 0
                ),
                to: belowID,
                animation: animation
            )
        }
    }

    func endSwipe(for rowID: String, animation: Animation?) {
        if activeRowID == rowID {
            activeRowID = nil
        }
        guard visualRowID == rowID else { return }
        clearNeighbors(animation: animation)
    }

    func finishVisualSettlement(for rowID: String) {
        if visualRowID == rowID && activeRowID != rowID {
            visualRowID = nil
        }
    }

    private func clearNeighbors(animation: Animation?) {
        if let aboveID = currentAboveID {
            send(.zero, to: aboveID, animation: animation)
        }
        if let belowID = currentBelowID {
            send(.zero, to: belowID, animation: animation)
        }
        currentAboveID = nil
        currentBelowID = nil
    }

    private func send(_ morph: NeighborMorph, to rowID: String, animation: Animation?) {
        guard let subject = subjects[rowID] else { return }
        if subject.value.morph == morph && animation == nil {
            return
        }
        subject.send(NeighborMorphUpdate(morph: morph, animation: animation))
    }
}

/// Retains one `PostSwipeListCoordinator` per timeline page inside `TimelineHomeView`.
@MainActor
final class PostSwipeListCoordinatorStore: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private var coordinators: [String: PostSwipeListCoordinator] = [:]

    func coordinator(for timeline: TimelineType) -> PostSwipeListCoordinator {
        if let existing = coordinators[timeline.id] {
            return existing
        }
        let created = PostSwipeListCoordinator()
        coordinators[timeline.id] = created
        return created
    }
}
