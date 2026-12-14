//
//  PostTextCollapseCoordinator.swift
//  moro
//
//  Targeted per-list expansion state and floating collapse-pill coordination for long posts.
//  Uses per-row Combine subjects and a single floating-target subject so scrolling and
//  toggling one post never invalidate sibling rows.
//

import Combine
import SwiftUI
#if os(iOS)
import UIKit
#endif

@MainActor
final class PostTextCollapseCoordinator: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    /// Row ID currently eligible for the floating bottom collapse pill (`nil` when hidden).
    let floatingTargetSubject = CurrentValueSubject<String?, Never>(nil)

    private(set) var expandedIDs: Set<String> = []
    private(set) var viewport = PostTextCollapsePolicy.ViewportMetrics(visibleTop: 0, visibleBottom: 0)

    private final class WeakRowView {
        // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
        nonisolated deinit {}

        weak var value: UIView?

        init(_ value: UIView) {
            self.value = value
        }
    }

    private var rowSubjects: [String: CurrentValueSubject<Bool, Never>] = [:]
    private var expandedFrames: [String: PostTextCollapsePolicy.ExpandedTextEntry] = [:]
    private var rowViews: [String: WeakRowView] = [:]
    /// Rows currently gliding back to top before folding closed, so the floating pill hides
    /// immediately and duplicate collapse taps are ignored.
    private var collapsingIDs: Set<String> = []
    private var pendingCollapseTasks: [String: Task<Void, Never>] = [:]

    /// Short head-start between starting the scroll-back glide and folding the post back to 5 lines.
    /// Keeps tap response feeling immediate while still letting the card top begin entering view.
    var scrollBackCollapseDelayNanoseconds: UInt64 = 60_000_000

    var currentFloatingTargetID: String? {
        floatingTargetSubject.value
    }

    func isExpanded(_ rowID: String) -> Bool {
        expandedIDs.contains(rowID)
    }

    func register(
        subject: CurrentValueSubject<Bool, Never>,
        for rowID: String
    ) {
        rowSubjects[rowID] = subject
        let expected = expandedIDs.contains(rowID)
        if subject.value != expected {
            subject.send(expected)
        }
    }

    func unregister(
        rowID: String,
        subject: CurrentValueSubject<Bool, Never>? = nil
    ) {
        if subject == nil || rowSubjects[rowID] === subject {
            rowSubjects.removeValue(forKey: rowID)
        }
        removeExpandedFrame(for: rowID)
    }

    #if os(iOS)
    func registerRowView(_ view: UIView, for rowID: String) {
        if rowViews.count > 64 {
            rowViews = rowViews.filter { $0.value.value != nil }
        }
        rowViews[rowID] = WeakRowView(view)
    }

    func unregisterRowView(_ view: UIView, for rowID: String) {
        if rowViews[rowID]?.value === view {
            rowViews.removeValue(forKey: rowID)
        }
    }

    /// Scrolls the enclosing `UIScrollView` directly in window coordinates so the post row's top
    /// lands flush right below `viewport.visibleTop` (clearing floating headers, Profile sticky tabs,
    /// and optional featured tag bars without over-scrolling or clipping).
    @discardableResult
    func scrollRowToVisibleTop(_ rowID: String, animated: Bool) -> Bool {
        guard let rowView = rowViews[rowID]?.value,
              let window = rowView.window,
              let scrollView = enclosingScrollView(for: rowView)
        else { return false }

        let rowGlobalMinY = rowView.convert(rowView.bounds, to: window).minY
        let minOffsetY = -scrollView.adjustedContentInset.top
        let maxOffsetY = max(
            minOffsetY,
            scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        )
        let clampedY = PostTextCollapsePolicy.targetScrollOffsetY(
            currentOffsetY: scrollView.contentOffset.y,
            rowGlobalMinY: rowGlobalMinY,
            visibleTop: viewport.visibleTop,
            minOffsetY: minOffsetY,
            maxOffsetY: maxOffsetY
        )

        let targetOffset = CGPoint(x: scrollView.contentOffset.x, y: clampedY)
        guard abs(clampedY - scrollView.contentOffset.y) > 0.5 else { return true }

        guard animated else {
            scrollView.setContentOffset(targetOffset, animated: false)
            return true
        }

        let distance = abs(clampedY - scrollView.contentOffset.y)
        let duration = min(0.30, max(0.20, 0.18 + Double(distance) / 6500.0))
        // Stop residual deceleration cleanly and start moving immediately with ease-out.
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        UIView.animate(
            withDuration: duration,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
        ) {
            scrollView.contentOffset = targetOffset
        }
        return true
    }

    private func liveRowGlobalMinY(for rowID: String) -> CGFloat? {
        guard let rowView = rowViews[rowID]?.value, let window = rowView.window else { return nil }
        return rowView.convert(rowView.bounds, to: window).minY
    }

    private func enclosingScrollView(for view: UIView) -> UIScrollView? {
        var ancestor = view.superview
        while let current = ancestor {
            if let scrollView = current as? UIScrollView,
               scrollView.isScrollEnabled,
               scrollView.alwaysBounceVertical || scrollView.contentSize.height > scrollView.bounds.height + 1 {
                return scrollView
            }
            ancestor = current.superview
        }
        return nil
    }
    #endif

    func updateViewport(visibleTop: CGFloat, visibleBottom: CGFloat) {
        let next = PostTextCollapsePolicy.ViewportMetrics(
            visibleTop: visibleTop,
            visibleBottom: visibleBottom
        )
        guard abs(viewport.visibleTop - next.visibleTop) > 0.5
            || abs(viewport.visibleBottom - next.visibleBottom) > 0.5
        else { return }
        viewport = next
        if !expandedFrames.isEmpty {
            recomputeFloatingTarget()
        }
    }

    func expand(rowID: String) {
        pendingCollapseTasks.removeValue(forKey: rowID)?.cancel()
        collapsingIDs.remove(rowID)
        guard expandedIDs.insert(rowID).inserted else { return }
        if let subject = rowSubjects[rowID], subject.value != true {
            subject.send(true)
        }
    }

    func collapse(
        rowID: String,
        reduceMotion: Bool = false,
        scrollToRow: ((String) -> Void)? = nil
    ) {
        guard !collapsingIDs.contains(rowID) else { return }

        let trackedEntry = expandedFrames[rowID]
        #if os(iOS)
        let liveRowMinY = liveRowGlobalMinY(for: rowID)
        #else
        let liveRowMinY: CGFloat? = nil
        #endif
        let shouldScrollBack = PostTextCollapsePolicy.shouldScrollRowBackToTop(
            entry: trackedEntry,
            viewport: viewport,
            rowGlobalMinY: liveRowMinY
        )

        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif

        // When the post's top has already scrolled off screen, glide back to its top first
        // and overlap the 5-line fold as the header arrives so the reader never sees a jarring jump.
        if shouldScrollBack, !reduceMotion, let scrollToRow, scrollBackCollapseDelayNanoseconds > 0 {
            collapsingIDs.insert(rowID)
            recomputeFloatingTarget()
            scrollToRow(rowID)

            pendingCollapseTasks.removeValue(forKey: rowID)?.cancel()
            let delay = scrollBackCollapseDelayNanoseconds
            pendingCollapseTasks[rowID] = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled, let self else { return }
                self.pendingCollapseTasks.removeValue(forKey: rowID)
                self.finalizeCollapse(rowID: rowID)
            }
            return
        }

        finalizeCollapse(rowID: rowID)

        if shouldScrollBack, let scrollToRow {
            DispatchQueue.main.async {
                scrollToRow(rowID)
            }
        }
    }

    private func finalizeCollapse(rowID: String) {
        collapsingIDs.remove(rowID)
        expandedIDs.remove(rowID)
        expandedFrames.removeValue(forKey: rowID)

        if let subject = rowSubjects[rowID], subject.value != false {
            subject.send(false)
        }

        recomputeFloatingTarget()
    }

    func updateExpandedFrame(
        for rowID: String,
        frame: CGRect,
        fiveLinesHeight: CGFloat
    ) {
        guard expandedIDs.contains(rowID) else { return }
        let entry = PostTextCollapsePolicy.ExpandedTextEntry(
            rowID: rowID,
            textMinY: frame.minY,
            textMaxY: frame.maxY,
            fiveLinesHeight: fiveLinesHeight
        )
        if let existing = expandedFrames[rowID],
           abs(existing.textMinY - entry.textMinY) < 0.5,
           abs(existing.textMaxY - entry.textMaxY) < 0.5,
           abs(existing.fiveLinesHeight - entry.fiveLinesHeight) < 0.5 {
            return
        }
        expandedFrames[rowID] = entry
        recomputeFloatingTarget()
    }

    func removeExpandedFrame(for rowID: String) {
        guard expandedFrames.removeValue(forKey: rowID) != nil else { return }
        recomputeFloatingTarget()
    }

    func resetAll() {
        for task in pendingCollapseTasks.values {
            task.cancel()
        }
        pendingCollapseTasks.removeAll()
        collapsingIDs.removeAll()
        let previousExpanded = expandedIDs
        expandedIDs.removeAll()
        expandedFrames.removeAll()
        #if os(iOS)
        rowViews = rowViews.filter { $0.value.value != nil }
        #endif
        for rowID in previousExpanded {
            if let subject = rowSubjects[rowID], subject.value != false {
                subject.send(false)
            }
        }
        if floatingTargetSubject.value != nil {
            floatingTargetSubject.send(nil)
        }
    }

    func waitForPendingCollapses() async {
        let tasks = Array(pendingCollapseTasks.values)
        for task in tasks {
            await task.value
        }
    }

    private func recomputeFloatingTarget() {
        let activeEntries = expandedFrames.values.filter { !collapsingIDs.contains($0.rowID) }
        let nextTarget = PostTextCollapsePolicy.selectFloatingTarget(
            entries: activeEntries,
            viewport: viewport
        )
        if floatingTargetSubject.value != nextTarget {
            floatingTargetSubject.send(nextTarget)
        }
    }
}

/// Retains one `PostTextCollapseCoordinator` per timeline page inside `TimelineHomeView`.
@MainActor
final class PostTextCollapseCoordinatorStore: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private var coordinators: [String: PostTextCollapseCoordinator] = [:]

    func coordinator(for timeline: TimelineType) -> PostTextCollapseCoordinator {
        coordinator(forKey: timeline.id)
    }

    func coordinator(forKey key: String) -> PostTextCollapseCoordinator {
        if let existing = coordinators[key] {
            return existing
        }
        let created = PostTextCollapseCoordinator()
        coordinators[key] = created
        return created
    }
}

// MARK: - Environment Keys

private struct PostTextCollapseCoordinatorKey: EnvironmentKey {
    static let defaultValue: PostTextCollapseCoordinator? = nil
}

private struct PostTextCollapseContainerWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

private struct PostTextCollapseScrollToRowKey: EnvironmentKey {
    static let defaultValue: ((String) -> Void)? = nil
}

extension EnvironmentValues {
    var postTextCollapseCoordinator: PostTextCollapseCoordinator? {
        get { self[PostTextCollapseCoordinatorKey.self] }
        set { self[PostTextCollapseCoordinatorKey.self] = newValue }
    }

    /// Width of the enclosing feed container measured once on mount/resize so post rows
    /// can compute exact text column widths synchronously without per-row GeometryReaders.
    var postTextCollapseContainerWidth: CGFloat? {
        get { self[PostTextCollapseContainerWidthKey.self] }
        set { self[PostTextCollapseContainerWidthKey.self] = newValue }
    }

    var postTextCollapseScrollToRow: ((String) -> Void)? {
        get { self[PostTextCollapseScrollToRowKey.self] }
        set { self[PostTextCollapseScrollToRowKey.self] = newValue }
    }
}
