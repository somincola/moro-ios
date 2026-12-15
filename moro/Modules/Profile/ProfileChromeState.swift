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
    }

    @State private var position = ScrollPosition(edge: .top)
    @State private var pendingScrollTarget: CGFloat?
    @State private var pendingScrollAttempts = 0
    @State private var offset: CGFloat
    @State private var reachableOffset: CGFloat = 0
    let isActive: Bool
    let currentScrollOffset: CGFloat
    let currentPlacement: ProfileTabPlacement
    let pinThreshold: CGFloat
    let viewportHeight: CGFloat
    let scrollToTopRequest: Int
    let reportOffset: (CGFloat) -> Void

    init(
        initialOffset: CGFloat,
        isActive: Bool,
        currentScrollOffset: CGFloat,
        currentPlacement: ProfileTabPlacement,
        pinThreshold: CGFloat,
        viewportHeight: CGFloat,
        scrollToTopRequest: Int,
        reportOffset: @escaping (CGFloat) -> Void
    ) {
        _pendingScrollTarget = State(initialValue: initialOffset > 0 ? initialOffset : nil)
        _offset = State(initialValue: initialOffset)
        self.isActive = isActive
        self.currentScrollOffset = currentScrollOffset
        self.currentPlacement = currentPlacement
        self.pinThreshold = pinThreshold
        self.viewportHeight = viewportHeight
        self.scrollToTopRequest = scrollToTopRequest
        self.reportOffset = reportOffset
    }

    func body(content: Content) -> some View {
        content.scrollPosition($position)
            .onScrollGeometryChange(for: Measurement.self) { geometry in
                Measurement(offset: geometry.contentOffset.y + geometry.contentInsets.top,
                            reachableOffset: geometry.contentSize.height + geometry.contentInsets.top
                                + geometry.contentInsets.bottom - geometry.containerSize.height)
            } action: { _, geometry in
                reachableOffset = geometry.reachableOffset
                guard isActive else { return }
                // iOS 18 can lay out a new or reactivated scroll view before scrollTo settles.
                if let target = pendingScrollTarget {
                    guard geometry.reachableOffset >= target - 1 else { return }
                    if abs(geometry.offset - target) <= 1 {
                        pendingScrollTarget = nil
                        pendingScrollAttempts = 0
                    } else if pendingScrollAttempts < 3 {
                        pendingScrollAttempts += 1
                        position.scrollTo(y: target)
                        return
                    } else {
                        pendingScrollTarget = nil
                        pendingScrollAttempts = 0
                    }
                }
                offset = geometry.offset
                reportOffset(geometry.offset)
            }
            .onChange(of: isActive, initial: true) { wasActive, active in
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
                    savedOffset: offset,
                    currentScrollOffset: currentScrollOffset,
                    currentPlacement: currentPlacement,
                    pinThreshold: pinThreshold
                )
                if abs(offset - target) > 1 {
                    pendingScrollTarget = target
                    pendingScrollAttempts = 0
                    offset = target
                    reportOffset(target)
                    if reachableOffset >= target - 1 {
                        position.scrollTo(y: target)
                    }
                } else {
                    pendingScrollTarget = nil
                    pendingScrollAttempts = 0
                    reportOffset(max(0, offset))
                }
            }
            .onChange(of: viewportHeight) { previous, current in
                // Returning from a detail restores the system tab bar. The shorter
                // filler can otherwise pull a short, pinned page below the nav bar.
                guard isActive, current < previous, currentPlacement == .topPinned,
                      abs(currentScrollOffset - pinThreshold) <= 1 else { return }
                position.scrollTo(y: pinThreshold)
            }
            .onChange(of: scrollToTopRequest) { _, _ in
                if isActive {
                    pendingScrollTarget = nil
                    pendingScrollAttempts = 0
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
