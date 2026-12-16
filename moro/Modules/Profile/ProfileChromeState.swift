//
//  ProfileChromeState.swift
//  moro
//
//  Stable measurement and interaction state for the immersive profile chrome.
//

import SwiftUI

struct ProfileHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct ProfileTabBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

enum ProfileTabPlacement: Equatable {
    case natural
    case bottomDocked
    case topPinned
}

enum ProfileHeaderChromeLogic {
    static let transitionDistance: CGFloat = 32

    static func collapseOffset(
        bannerHeight: CGFloat,
        navigationBarHeight: CGFloat
    ) -> CGFloat {
        max(0, bannerHeight - navigationBarHeight)
    }

    static func progress(
        scrollOffset: CGFloat,
        bannerHeight: CGFloat,
        navigationBarHeight: CGFloat
    ) -> CGFloat {
        let end = collapseOffset(
            bannerHeight: bannerHeight,
            navigationBarHeight: navigationBarHeight
        )
        let start = max(0, end - transitionDistance)
        guard end > start else { return scrollOffset >= end ? 1 : 0 }
        return min(max((scrollOffset - start) / (end - start), 0), 1)
    }
}

enum ProfileStickyTabLogic {
    static let pinTolerance: CGFloat = 0.5

    /// Preserve depth relative to the tab bar. Once layout can reach the pin,
    /// a shorter list must settle at its new end instead of waiting forever.
    static func adjustedOffset(_ offset: CGFloat, from oldPin: CGFloat, to newPin: CGFloat) -> CGFloat {
        guard oldPin > 0, offset >= oldPin - pinTolerance else { return offset }
        return max(0, newPin + max(0, offset - oldPin))
    }

    static func reachableTarget(_ target: CGFloat, maximum: CGFloat, pin: CGFloat) -> CGFloat {
        guard maximum >= min(pin, target) - 1 else { return target }
        return max(0, min(target, maximum))
    }

    static func pinThreshold(
        headerHeight: CGFloat,
        topChromeHeight: CGFloat
    ) -> CGFloat {
        max(0, headerHeight - topChromeHeight)
    }

    static func placement(
        headerHeight: CGFloat,
        topChromeHeight: CGFloat,
        scrollOffset: CGFloat,
        viewportHeight: CGFloat,
        tabBarHeight: CGFloat
    ) -> ProfileTabPlacement {
        guard headerHeight > 1, tabBarHeight > 1 else { return .natural }

        let naturalTop = headerHeight - scrollOffset
        if naturalTop <= topChromeHeight + pinTolerance {
            return .topPinned
        }

        let bottomDockTop = max(topChromeHeight, viewportHeight - tabBarHeight)
        if naturalTop >= bottomDockTop - pinTolerance {
            return .bottomDocked
        }

        return .natural
    }

    static func overlayOffset(
        for placement: ProfileTabPlacement,
        topChromeHeight: CGFloat,
        viewportHeight: CGFloat,
        tabBarHeight: CGFloat
    ) -> CGFloat? {
        switch placement {
        case .natural:
            return nil
        case .bottomDocked:
            return max(topChromeHeight, viewportHeight - tabBarHeight)
        case .topPinned:
            return topChromeHeight
        }
    }

    /// Resolves the scroll offset a target profile tab should adopt upon becoming active.
    /// - When switching from a pinned or bottom-docked tab bar, preserves deep content scroll
    ///   positions (`>= pinThreshold`) and aligns un-scrolled tabs up to `pinThreshold` so the
    ///   header never slams back down unexpectedly.
    /// - When switching while the header is naturally visible (`< pinThreshold`), aligns the
    ///   target tab to the current header offset so the visible profile header stays steady.
    static func activatedTabOffset(
        savedOffset: CGFloat,
        currentScrollOffset: CGFloat,
        currentPlacement: ProfileTabPlacement,
        pinThreshold: CGFloat
    ) -> CGFloat {
        let clampedCurrent = max(0, currentScrollOffset)
        let clampedSaved = max(0, savedOffset)
        guard pinThreshold > 0 else { return clampedSaved }

        if currentPlacement == .bottomDocked || clampedCurrent >= pinThreshold - pinTolerance {
            return max(clampedSaved, pinThreshold)
        }

        return min(clampedCurrent, pinThreshold)
    }
}

struct ProfileChromeLayout: Equatable {
    let tabBarHeight: CGFloat
    let pinnedContentHeight: CGFloat
    let tabPlacement: ProfileTabPlacement
    let tabOverlayOffset: CGFloat?

    var hidesNaturalTab: Bool {
        tabPlacement != .natural
    }
}

/// Each visited tab keeps its native scroll position and the measured heights of its lazy rows.
struct ProfileTabScrollPosition: ViewModifier {
    private struct Measurement: Equatable {
        let offset: CGFloat
        let reachableOffset: CGFloat
        let viewport: CGFloat
    }

    @State private var position = ScrollPosition(edge: .top)
    @State private var pendingScrollTarget: CGFloat?
    @State private var pendingScrollAttempts = 0
    @State private var userScrolling = false
    @State private var measuredOffset: CGFloat = 0
    // A resize can clamp the UIKit offset before the new header measurement arrives.
    // Keep the last pinned reading depth until the reader actually unpins the bar.
    @State private var pinnedDepth: CGFloat?
    @State private var trackingCollapse = false
    @State private var offset: CGFloat
    @State private var reachableOffset: CGFloat = 0
    let isActive: Bool
    let currentScrollOffset: CGFloat
    let currentPlacement: ProfileTabPlacement
    let pinThreshold: CGFloat
    let viewportHeight: CGFloat
    let scrollToTopRequest: Int
    let collapseScrollRequest: Int
    let reportOffset: (CGFloat) -> Void
    let phaseChanged: (ScrollPhase, ScrollPhase) -> Void

    init(
        initialOffset: CGFloat,
        isActive: Bool,
        currentScrollOffset: CGFloat,
        currentPlacement: ProfileTabPlacement,
        pinThreshold: CGFloat,
        viewportHeight: CGFloat,
        scrollToTopRequest: Int,
        collapseScrollRequest: Int,
        phaseChanged: @escaping (ScrollPhase, ScrollPhase) -> Void,
        reportOffset: @escaping (CGFloat) -> Void
    ) {
        _pendingScrollTarget = State(initialValue: initialOffset > 0 ? initialOffset : nil)
        _offset = State(initialValue: initialOffset)
        // A newly visited tab may start pinned without ever receiving a drag.
        _pinnedDepth = State(initialValue: pinThreshold > 0 && initialOffset >= pinThreshold
            ? initialOffset - pinThreshold : nil)
        self.isActive = isActive
        self.currentScrollOffset = currentScrollOffset
        self.currentPlacement = currentPlacement
        self.pinThreshold = pinThreshold
        self.viewportHeight = viewportHeight
        self.scrollToTopRequest = scrollToTopRequest
        self.collapseScrollRequest = collapseScrollRequest
        self.reportOffset = reportOffset
        self.phaseChanged = phaseChanged
    }

    private func restore(_ target: CGFloat) {
        guard isActive, !userScrolling else { return }
        pendingScrollTarget = target
        pendingScrollAttempts = 0
        if reachableOffset >= target - 1 { position.scrollTo(y: target) }
    }

    private func settle(_ actual: CGFloat) {
        pendingScrollTarget = nil
        pendingScrollAttempts = 0
        offset = actual
        // The native offset may be temporarily clamped while the new header
        // and viewport arrive separately. Only the reader can change the
        // desired depth. Always report the actual position to the chrome.
        if userScrolling { rememberReadingDepth(at: actual) }
        reportOffset(actual)
    }

    private func rememberReadingDepth(at actual: CGFloat) {
        pinnedDepth = pinThreshold > 0 && actual >= pinThreshold - ProfileStickyTabLogic.pinTolerance
            ? max(0, actual - pinThreshold) : nil
    }

    func body(content: Content) -> some View {
        content.scrollPosition($position)
            .modifier(PostEmojiScrollPlayback(isActive: isActive) { old, new in
                if isActive, new == .idle, pendingScrollTarget == nil, userScrolling || old == .animating {
                    rememberReadingDepth(at: measuredOffset)
                }
                if new == .interacting { trackingCollapse = false }
                userScrolling = new == .interacting || new == .decelerating
                if isActive, new == .interacting, pendingScrollTarget != nil { settle(measuredOffset) }
                phaseChanged(old, new)
            })
            .onScrollGeometryChange(for: Measurement.self) { geometry in
                Measurement(offset: geometry.contentOffset.y + geometry.contentInsets.top,
                            reachableOffset: geometry.contentSize.height + geometry.contentInsets.top
                                + geometry.contentInsets.bottom - geometry.containerSize.height,
                            viewport: geometry.containerSize.height)
            } action: { old, geometry in
                reachableOffset = geometry.reachableOffset
                measuredOffset = geometry.offset
                guard isActive else { return }
                if old.viewport != geometry.viewport { trackingCollapse = false }
                if trackingCollapse, pendingScrollTarget == nil {
                    rememberReadingDepth(at: geometry.offset)
                }
                // A status-bar tap can move directly to the top without a SwiftUI
                // animation phase. Ignore temporary clamps during viewport changes.
                if pendingScrollTarget == nil, old.offset > 0, geometry.offset == 0,
                   old.viewport == geometry.viewport, geometry.reachableOffset >= pinThreshold {
                    pinnedDepth = nil
                }
                if !userScrolling, pendingScrollTarget == nil, old.viewport > 0,
                   old.viewport != geometry.viewport, pinThreshold > 0,
                   let pinnedDepth, geometry.offset < pinThreshold - 1 {
                    restore(pinThreshold + pinnedDepth)
                }
                if let goal = pendingScrollTarget, !userScrolling {
                    let target = ProfileStickyTabLogic.reachableTarget(goal, maximum: geometry.reachableOffset, pin: pinThreshold)
                    if abs(geometry.offset - target) > 1, pendingScrollAttempts < 3 {
                        pendingScrollAttempts += 1
                        if geometry.reachableOffset >= target - 1 { position.scrollTo(y: target) }
                        return
                    }
                }
                settle(geometry.offset)
            }
            .task(id: pendingScrollTarget) {
                // No geometry callback follows a request already clamped at the bottom.
                guard let goal = pendingScrollTarget else { return }
                for _ in 0..<3 {
                    do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
                    guard !userScrolling, isActive, pendingScrollTarget == goal else { return }
                    let target = ProfileStickyTabLogic.reachableTarget(goal, maximum: reachableOffset, pin: pinThreshold)
                    if abs(measuredOffset - target) <= 1 { break }
                    if reachableOffset >= target - 1 { position.scrollTo(y: target) }
                }
                if !Task.isCancelled, isActive, pendingScrollTarget == goal { settle(measuredOffset) }
            }
            .onChange(of: isActive, initial: true) { wasActive, active in
                trackingCollapse = false
                guard active else {
                    pendingScrollTarget = nil
                    pendingScrollAttempts = 0
                    return
                }
                if wasActive {
                    reportOffset(max(0, offset))
                    return
                }
                let target = ProfileStickyTabLogic.activatedTabOffset(
                    savedOffset: pinnedDepth.map { pinThreshold + $0 } ?? offset,
                    currentScrollOffset: currentScrollOffset,
                    currentPlacement: currentPlacement,
                    pinThreshold: pinThreshold
                )
                pinnedDepth = pinThreshold > 0 && target >= pinThreshold ? target - pinThreshold : nil
                if abs(measuredOffset - target) > 1 || abs(offset - target) > 1 {
                    offset = target
                    reportOffset(target)
                    restore(target)
                } else {
                    settle(max(0, measuredOffset))
                }
            }
            .onChange(of: pinThreshold) { old, new in
                trackingCollapse = false
                // A shorter landscape header can move past a stationary reader. Only
                // restore depth if the reader pinned the tab before the resize.
                guard !userScrolling, old > 0, new > 0, let pinnedDepth else { return }
                let saved = old + pinnedDepth
                let target = ProfileStickyTabLogic.adjustedOffset(saved, from: old, to: new)
                guard abs(target - offset) > 1 || (isActive && abs(measuredOffset - target) > 1) else { return }
                offset = target
                if isActive { restore(target) }
            }
            .onChange(of: viewportHeight) { previous, current in
                trackingCollapse = false
                guard isActive, previous > 0, current > 0, pinThreshold > 0, !userScrolling else { return }
                if let pinnedDepth { restore(pinThreshold + pinnedDepth) }
            }
            .onChange(of: collapseScrollRequest) { _, _ in
                // A collapse can set UIKit's offset directly, with no SwiftUI phase transition.
                // From here on the measured offset owns the position, not the old expanded row.
                if isActive, pendingScrollTarget == nil {
                    trackingCollapse = true
                    rememberReadingDepth(at: measuredOffset)
                }
            }
            .onChange(of: scrollToTopRequest) { _, _ in
                if isActive {
                    pendingScrollTarget = nil
                    pendingScrollAttempts = 0
                    pinnedDepth = nil
                    trackingCollapse = false
                    withAnimation(.snappy) { position.scrollTo(edge: .top) }
                }
            }
    }
}

struct ProfileChromeState: Equatable {
    var scrollOffset: CGFloat = 0
    var pullDistance: CGFloat = 0
    var isRefreshing = false
    var isPullRefreshArmed = false
    var headerHeight: CGFloat = 0
    // Only Posts has the featured-tag row. Resizing a retained page to another
    // tab's bar can clamp its scroll position before that page becomes active.
    private var tabBarHeights: [ProfileViewModel.Tab: CGFloat] = [:]

    mutating func updateHeaderHeight(_ height: CGFloat) {
        guard height > 1, abs(headerHeight - height) > 0.5 else { return }
        headerHeight = height
    }

    mutating func updateTabBarHeight(_ height: CGFloat, for tab: ProfileViewModel.Tab) {
        guard height > 1, abs((tabBarHeights[tab] ?? 0) - height) > 0.5 else { return }
        tabBarHeights[tab] = height
    }

    @discardableResult
    mutating func updateScroll(
        _ scrolled: CGFloat,
        pullRefreshThreshold: CGFloat
    ) -> Bool {
        if abs(scrollOffset - scrolled) > 0.5 {
            scrollOffset = scrolled
        }

        let nextPull = max(0, -scrolled)
        if abs(pullDistance - nextPull) > 0.5 {
            pullDistance = nextPull
        }

        let wasArmed = isPullRefreshArmed
        isPullRefreshArmed = !isRefreshing && nextPull >= pullRefreshThreshold
        return !wasArmed && isPullRefreshArmed
    }

    func didReleasePull(oldPhase: ScrollPhase, newPhase: ScrollPhase) -> Bool {
        ScrollPhase.releasedTouch(from: oldPhase, to: newPhase)
    }

    mutating func beginRefreshIfArmed() -> Bool {
        guard isPullRefreshArmed, !isRefreshing else {
            isPullRefreshArmed = false
            return false
        }

        isPullRefreshArmed = false
        isRefreshing = true
        return true
    }

    /// A refresh not started by pulling (tab re-tap). False while one is already running.
    mutating func beginRefresh() -> Bool {
        guard !isRefreshing else { return false }
        isPullRefreshArmed = false
        isRefreshing = true
        return true
    }

    mutating func finishRefresh() {
        isRefreshing = false
        pullDistance = 0
    }

    func headerProgress(
        bannerHeight: CGFloat,
        navigationBarHeight: CGFloat
    ) -> CGFloat {
        ProfileHeaderChromeLogic.progress(
            scrollOffset: scrollOffset,
            bannerHeight: bannerHeight,
            navigationBarHeight: navigationBarHeight
        )
    }

    func pullProgress(threshold: CGFloat) -> CGFloat {
        min(max(pullDistance / threshold, 0), 1)
    }

    func layout(
        for tab: ProfileViewModel.Tab,
        viewportHeight: CGFloat,
        topChromeHeight: CGFloat
    ) -> ProfileChromeLayout {
        // Use the initial page's measurement until the new tab reports its own.
        let tabBarHeight = tabBarHeights[tab] ?? tabBarHeights[.posts] ?? 0
        let placement = ProfileStickyTabLogic.placement(
            headerHeight: headerHeight,
            topChromeHeight: topChromeHeight,
            scrollOffset: scrollOffset,
            viewportHeight: viewportHeight,
            tabBarHeight: tabBarHeight
        )

        return ProfileChromeLayout(
            tabBarHeight: tabBarHeight,
            pinnedContentHeight: max(
                1,
                viewportHeight - topChromeHeight - tabBarHeight
            ),
            tabPlacement: placement,
            tabOverlayOffset: ProfileStickyTabLogic.overlayOffset(
                for: placement,
                topChromeHeight: topChromeHeight,
                viewportHeight: viewportHeight,
                tabBarHeight: tabBarHeight
            )
        )
    }
}
