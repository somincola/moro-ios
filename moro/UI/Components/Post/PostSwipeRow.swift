//
//  PostSwipeRow.swift
//  moro
//
//  Interactive horizontal swipe wrapper for post rows with progressive rounded card
//  elevation, adjacent-row corner morphing, divider fading, and native UIKit pan arbitration.
//

import Combine
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Wraps a timeline or comment post row (and its optional bottom divider) with customizable
/// left/right swipe actions, progressive card rounding, and adjacent-row corner linkage.
struct PostSwipeRow<Content: View, DividerContent: View>: View {
    let rowID: String
    let previousRowID: String?
    let nextRowID: String?
    let status: Status
    let actions: PostActions
    let coordinator: PostSwipeListCoordinator
    var reservesLeadingEdgeForSystemPop: Bool = true
    var isSwipeEnabled: Bool = true
    var leftActionOverride: PostSwipeAction? = nil
    var rightActionOverride: PostSwipeAction? = nil
    var onElevationChanged: ((Bool) -> Void)? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder let divider: () -> DividerContent

    @Environment(\.moroTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.postActionAnimationSchedule) private var animationSchedule
    @Environment(\.postSwipeDrawerGate) private var drawerGate

    @State private var engine = PostSwipeGestureEngine()
    @State private var visualOffset: CGFloat = 0
    @State private var morphProgress: CGFloat = 0
    @State private var activeDirection: PostSwipeDirection? = nil
    @State private var resolvedActiveAction: PostSwipeResolvedAction? = nil
    @State private var isArmed = false
    @State private var isDragging = false
    @State private var isElevated = false
    @State private var armedPulseToken = 0
    @State private var unavailableShakeProgress: CGFloat = 0
    @State private var armedEffect: PostSwipeArmedPlayback? = nil
    @State private var neighborMorph: PostSwipeListCoordinator.NeighborMorph = .zero
    @State private var neighborSubject = CurrentValueSubject<PostSwipeListCoordinator.NeighborMorphUpdate, Never>(.zero)
    @State private var settlementTask: Task<Void, Never>? = nil
    @State private var armedEffectTask: Task<Void, Never>? = nil

    private var effectiveLeftAction: PostSwipeAction {
        leftActionOverride ?? AppSettings.shared.postSwipeLeftAction
    }

    private var effectiveRightAction: PostSwipeAction {
        rightActionOverride ?? AppSettings.shared.postSwipeRightAction
    }

    private var snapBackAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.20)
            : .spring(response: 0.34, dampingFraction: 0.84)
    }

    private var troughColor: Color {
        if colorScheme == .dark {
            return .black
        }
        return colorSchemeContrast == .increased
            ? Color(hex: 0xE5E8EC)
            : Color(hex: 0xEFF1F4)
    }

    private var cardBorderColor: Color {
        if colorScheme == .dark {
            return theme.colors.borderSubtle.opacity(0.75 * Double(morphProgress))
        }
        return theme.colors.borderSubtle.opacity(0.45 * Double(morphProgress))
    }

    private var isCardVisuallyActive: Bool {
        isElevated || morphProgress > 0.001 || abs(visualOffset) > 0.1
    }

    private var activeTopCornerRadius: CGFloat {
        let progress = max(morphProgress, neighborMorph.topCornerProgress)
        return PostSwipeGestureMetrics.maxCornerRadius * progress
    }

    private var activeBottomCornerRadius: CGFloat {
        let progress = max(morphProgress, neighborMorph.bottomCornerProgress)
        return PostSwipeGestureMetrics.maxCornerRadius * progress
    }

    private var dividerFadeProgress: CGFloat {
        max(morphProgress, neighborMorph.bottomDividerFade)
    }

    private var rowNeedsTroughBackdrop: Bool {
        isCardVisuallyActive || neighborMorph.hasVisualEffect
    }

    private var isPhysicalRTL: Bool {
        layoutDirection == .rightToLeft
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if rowNeedsTroughBackdrop {
                    PostSwipeTroughLayer(
                        troughColor: troughColor,
                        backdropOpacity: Double(
                            max(
                                morphProgress,
                                max(neighborMorph.topCornerProgress, neighborMorph.bottomCornerProgress)
                            )
                        ),
                        isCardVisuallyActive: isCardVisuallyActive,
                        visualOffset: visualOffset,
                        activeDirection: activeDirection,
                        resolvedAction: resolvedActiveAction,
                        isArmed: isArmed,
                        armedPulseToken: armedPulseToken,
                        unavailableShakeProgress: unavailableShakeProgress,
                        armedEffect: armedEffect,
                        isPhysicalRTL: isPhysicalRTL,
                        reduceMotion: reduceMotion
                    )
                }

                foregroundCard
            }

            dividerLayer
        }
        .zIndex(isElevated ? 10 : 0)
        #if os(iOS)
        .gesture(
            PostSwipePanGesture(
                rowID: rowID,
                coordinator: coordinator,
                drawerGate: drawerGate,
                isRTL: isPhysicalRTL,
                isEnabled: isSwipeEnabled,
                reservesLeadingEdgeForSystemPop: reservesLeadingEdgeForSystemPop,
                leftActionProvider: { effectiveLeftAction },
                rightActionProvider: { effectiveRightAction },
                onBegan: handleGestureBegan,
                onChanged: handleGestureChanged,
                onEnded: handleGestureEnded,
                onCancelled: handleGestureCancelled
            )
        )
        #endif
        .onAppear {
            coordinator.register(subject: neighborSubject, for: rowID)
        }
        .onChange(of: rowID) { oldID, newID in
            coordinator.unregister(rowID: oldID, subject: neighborSubject)
            coordinator.register(subject: neighborSubject, for: newID)
        }
        .onReceive(neighborSubject) { update in
            guard neighborMorph != update.morph else { return }
            if let animation = update.animation {
                withAnimation(animation) {
                    neighborMorph = update.morph
                }
            } else {
                neighborMorph = update.morph
            }
        }
        .onReceive(coordinator.cancelRowSubject) { cancelledID in
            guard cancelledID == rowID else { return }
            resetImmediately()
        }
        .onReceive(
            drawerGate?.drawerDidActivate.eraseToAnyPublisher()
                ?? Empty<Void, Never>().eraseToAnyPublisher()
        ) { _ in
            guard isDragging || isElevated else { return }
            handleGestureCancelled()
        }
        .onDisappear {
            coordinator.unregister(rowID: rowID, subject: neighborSubject)
            if isDragging || isElevated || morphProgress > 0.001 || abs(visualOffset) > 0.1 || armedEffect != nil {
                resetImmediately()
            } else {
                settlementTask?.cancel()
                settlementTask = nil
                armedEffectTask?.cancel()
                armedEffectTask = nil
            }
            if neighborMorph != .zero {
                neighborMorph = .zero
            }
        }
    }

    // MARK: - Layers

    @ViewBuilder
    private var foregroundCard: some View {
        let clipShape = PostSwipeCardClipShape(
            topRadius: activeTopCornerRadius,
            bottomRadius: activeBottomCornerRadius
        )

        content()
            .allowsHitTesting(!isDragging)
            .background(rowNeedsTroughBackdrop ? theme.colors.surfaceBase : Color.clear)
            .clipShape(clipShape)
            .overlay {
                if isCardVisuallyActive {
                    UnevenRoundedRectangle(
                        topLeadingRadius: activeTopCornerRadius,
                        bottomLeadingRadius: activeBottomCornerRadius,
                        bottomTrailingRadius: activeBottomCornerRadius,
                        topTrailingRadius: activeTopCornerRadius,
                        style: .continuous
                    )
                    .strokeBorder(cardBorderColor, lineWidth: 0.5)
                    .allowsHitTesting(false)
                }
            }
            .background {
                if isCardVisuallyActive {
                    let ambientShadowOpacity: Double =
                        (colorScheme == .dark ? 0.50 : 0.09) * Double(morphProgress)
                    let dropShadowOpacity: Double =
                        (colorScheme == .dark ? 0.35 : 0.08) * Double(morphProgress)
                    UnevenRoundedRectangle(
                        topLeadingRadius: activeTopCornerRadius,
                        bottomLeadingRadius: activeBottomCornerRadius,
                        bottomTrailingRadius: activeBottomCornerRadius,
                        topTrailingRadius: activeTopCornerRadius,
                        style: .continuous
                    )
                    .fill(theme.colors.surfaceBase)
                    .shadow(
                        color: Color.black.opacity(ambientShadowOpacity),
                        radius: 10 * morphProgress,
                        x: 0,
                        y: 0
                    )
                    .shadow(
                        color: Color.black.opacity(dropShadowOpacity),
                        radius: 5 * morphProgress,
                        x: 0,
                        y: 2.5 * morphProgress
                    )
                    .allowsHitTesting(false)
                }
            }
            .offset(x: visualOffset)
    }

    @ViewBuilder
    private var dividerLayer: some View {
        let fade = dividerFadeProgress
        divider()
            .opacity(Double(max(0, 1 - fade)))
            .background(fade > 0.001 ? troughColor.opacity(Double(fade)) : Color.clear)
    }

    // MARK: - Gesture Handlers

    private func handleGestureBegan(_ direction: PostSwipeDirection) {
        let action = direction == .left ? effectiveLeftAction : effectiveRightAction
        guard action.isEnabled else { return }

        guard coordinator.beginSwipe(for: rowID, aboveID: previousRowID, belowID: nextRowID) else {
            return
        }

        settlementTask?.cancel()
        settlementTask = nil
        cancelArmedEffect()

        let resolved = PostSwipeActionResolver.resolve(action, status: status, actions: actions)
        engine.begin(direction: direction, action: action, isAvailable: resolved.isAvailable)

        activeDirection = direction
        resolvedActiveAction = resolved
        isArmed = false
        unavailableShakeProgress = 0
        isDragging = true
        setElevated(true)
    }

    private func handleGestureChanged(_ rawTranslationX: CGFloat) {
        guard isDragging else { return }
        let feedback = engine.update(rawTranslationX: rawTranslationX)

        visualOffset = engine.state.visualOffset
        morphProgress = engine.state.morphProgress

        let newArmed = engine.state.isArmed
        if newArmed != isArmed {
            withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.76)) {
                isArmed = newArmed
            }
            if newArmed {
                if !reduceMotion, let resolved = resolvedActiveAction {
                    startArmedEffectIfApplicable(for: resolved)
                }
            } else {
                // Dragged back below disarm threshold -> cancel active burst and restore smoothly.
                cancelArmedEffect()
            }
        }

        if feedback == .unavailableRejected && !reduceMotion {
            unavailableShakeProgress = 0
            withAnimation(.easeOut(duration: 0.28)) {
                unavailableShakeProgress = 1
            }
        }

        coordinator.updateSwipe(
            for: rowID,
            aboveID: previousRowID,
            belowID: nextRowID,
            progress: morphProgress
        )

        emitHaptic(feedback)
    }

    private func handleGestureEnded() {
        guard isDragging else { return }
        let outcome = engine.end()
        let isToggleMutation = outcome.action == .like || outcome.action == .boost || outcome.action == .bookmark
        let isSameStatusBusy = outcome.shouldExecute
            && isToggleMutation
            && (actions.isStatusInteractionInFlight?() ?? false)
        let shouldCommit = outcome.shouldExecute && !isSameStatusBusy
        let actionCallback = shouldCommit ? resolvedActiveAction?.execute : nil
        isDragging = false

        if shouldCommit {
            // CopyText emits a native `.success` notification haptic in PostMenuActionCenter;
            // skip the generic soft impact to avoid a muddy double buzz.
            if outcome.action != .copyText {
                emitHaptic(outcome.feedback)
            }
        } else {
            cancelArmedEffect()
        }

        let animation = snapBackAnimation
        coordinator.endSwipe(for: rowID, animation: animation)
        withAnimation(animation) {
            visualOffset = 0
            morphProgress = 0
            if !shouldCommit {
                isArmed = false
            }
        }

        scheduleVisualSettlement()

        if let actionCallback {
            actionCallback()
        }
    }

    private func handleGestureCancelled() {
        guard isDragging || isElevated else { return }
        engine.cancel()
        isDragging = false
        cancelArmedEffect()

        let animation = snapBackAnimation
        coordinator.endSwipe(for: rowID, animation: animation)
        withAnimation(animation) {
            visualOffset = 0
            morphProgress = 0
            isArmed = false
        }

        scheduleVisualSettlement()
    }

    private func resetImmediately() {
        settlementTask?.cancel()
        settlementTask = nil
        cancelArmedEffect()
        engine.cancel()
        isDragging = false
        visualOffset = 0
        morphProgress = 0
        isArmed = false
        unavailableShakeProgress = 0
        activeDirection = nil
        resolvedActiveAction = nil
        setElevated(false)
        coordinator.finishVisualSettlement(for: rowID)
    }

    private func scheduleVisualSettlement() {
        settlementTask?.cancel()
        let durationNs: UInt64 = reduceMotion ? 220_000_000 : 360_000_000
        settlementTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled, !isDragging else { return }
            isArmed = false
            cancelArmedEffect()
            activeDirection = nil
            resolvedActiveAction = nil
            setElevated(false)
            coordinator.finishVisualSettlement(for: rowID)
        }
    }

    private func startArmedEffectIfApplicable(for resolved: PostSwipeResolvedAction) {
        cancelArmedEffect()
        guard resolved.isAvailable, !resolved.isActiveToggleState else { return }

        switch resolved.action {
        case .like:
            let heartPreset: HeartBloomPreset = {
                if case .heartBloom(let preset) = animationSchedule.preset(for: .like).effect {
                    return preset
                }
                return .standard
            }()
            let playback = PostSwipeArmedPlayback(
                action: .like,
                startedAt: Date(),
                duration: heartPreset.effectiveDuration,
                heartBloomPreset: heartPreset
            )
            armedEffect = playback
            scheduleArmedEffectCompletion(playback)

        case .boost:
            let playback = PostSwipeArmedPlayback(
                action: .boost,
                startedAt: Date(),
                duration: BoostOrbitTimeline.duration,
                heartBloomPreset: .standard
            )
            armedEffect = playback
            scheduleArmedEffectCompletion(playback)

        case .bookmark:
            let playback = PostSwipeArmedPlayback(
                action: .bookmark,
                startedAt: Date(),
                duration: BookmarkDropTimeline.duration,
                heartBloomPreset: .standard
            )
            armedEffect = playback
            scheduleArmedEffectCompletion(playback)

        case .reply, .quote, .share, .copyText:
            armedPulseToken += 1

        case .none:
            break
        }
    }

    private func scheduleArmedEffectCompletion(_ playback: PostSwipeArmedPlayback) {
        armedEffectTask?.cancel()
        let durationNs = UInt64((playback.duration + 0.04) * 1_000_000_000)
        armedEffectTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled, armedEffect?.id == playback.id else { return }
            // Seamless pixel-identical handoff to steady-state armed icon so TimelineView stops ticking.
            armedEffect = nil
        }
    }

    private func cancelArmedEffect() {
        armedEffectTask?.cancel()
        armedEffectTask = nil
        armedEffect = nil
    }

    private func setElevated(_ elevated: Bool) {
        guard isElevated != elevated else { return }
        isElevated = elevated
        onElevationChanged?(elevated)
    }

    private func emitHaptic(_ event: PostSwipeGestureEngine.FeedbackEvent) {
        #if os(iOS)
        switch event {
        case .none:
            break
        case .armed:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .unavailableRejected:
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.45)
        case .committed:
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.78)
        }
        #endif
    }
}

extension PostSwipeRow where DividerContent == EmptyView {
    init(
        rowID: String,
        previousRowID: String?,
        nextRowID: String?,
        status: Status,
        actions: PostActions,
        coordinator: PostSwipeListCoordinator,
        reservesLeadingEdgeForSystemPop: Bool = true,
        isSwipeEnabled: Bool = true,
        leftActionOverride: PostSwipeAction? = nil,
        rightActionOverride: PostSwipeAction? = nil,
        onElevationChanged: ((Bool) -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            rowID: rowID,
            previousRowID: previousRowID,
            nextRowID: nextRowID,
            status: status,
            actions: actions,
            coordinator: coordinator,
            reservesLeadingEdgeForSystemPop: reservesLeadingEdgeForSystemPop,
            isSwipeEnabled: isSwipeEnabled,
            leftActionOverride: leftActionOverride,
            rightActionOverride: rightActionOverride,
            onElevationChanged: onElevationChanged,
            content: content,
            divider: { EmptyView() }
        )
    }
}

// MARK: - Trough & Action Badge

private struct PostSwipeArmedPlayback: Identifiable {
    let id = UUID()
    let action: PostSwipeAction
    let startedAt: Date
    let duration: TimeInterval
    let heartBloomPreset: HeartBloomPreset
}

private func swipeBadgeEdgeAlignment(
    for direction: PostSwipeDirection?,
    isPhysicalRTL: Bool
) -> Alignment {
    guard let direction else { return .center }
    switch (direction, isPhysicalRTL) {
    case (.left, false), (.right, true):
        return .trailing
    case (.right, false), (.left, true):
        return .leading
    }
}

private func swipeActionAccentColor(
    action: PostSwipeAction,
    theme: MoroTheme
) -> Color {
    switch action {
    case .like:
        return theme.colors.error
    case .boost:
        return theme.colors.boostActive
    case .bookmark:
        return theme.colors.bookmarkActive
    case .reply, .quote, .share, .copyText, .none:
        return theme.colors.primary500
    }
}

private func swipeActionSymbolName(
    action: PostSwipeAction,
    isActiveToggleState: Bool,
    isArmed: Bool,
    theme: MoroTheme
) -> String {
    // Toggle undo states start from the currently active filled glyph (e.g. red heart.fill)
    // and smoothly transition to the inactive outline glyph when armed (gray heart).
    let showsActiveGlyph = isActiveToggleState ? !isArmed : isArmed
    switch action {
    case .reply:
        return theme.icons.systemName(for: .postReply, active: showsActiveGlyph)
    case .like:
        return theme.icons.systemName(for: .postLike, active: showsActiveGlyph)
    case .boost:
        return theme.icons.systemName(for: .postBoost, active: showsActiveGlyph)
    case .quote:
        return showsActiveGlyph ? "quote.bubble.fill" : theme.icons.systemName(for: .postQuote, active: false)
    case .bookmark:
        return theme.icons.systemName(for: .postBookmark, active: showsActiveGlyph)
    case .share:
        return showsActiveGlyph ? "square.and.arrow.up.fill" : "square.and.arrow.up"
    case .copyText:
        return showsActiveGlyph ? "doc.on.doc.fill" : "doc.on.doc"
    case .none:
        return "nosign"
    }
}

private struct PostSwipeTroughLayer: View {
    let troughColor: Color
    let backdropOpacity: Double
    let isCardVisuallyActive: Bool
    let visualOffset: CGFloat
    let activeDirection: PostSwipeDirection?
    let resolvedAction: PostSwipeResolvedAction?
    let isArmed: Bool
    let armedPulseToken: Int
    let unavailableShakeProgress: CGFloat
    let armedEffect: PostSwipeArmedPlayback?
    let isPhysicalRTL: Bool
    let reduceMotion: Bool

    var body: some View {
        ZStack(alignment: swipeBadgeEdgeAlignment(for: activeDirection, isPhysicalRTL: isPhysicalRTL)) {
            troughColor
                .opacity(backdropOpacity)

            if isCardVisuallyActive,
                let direction = activeDirection,
                let resolved = resolvedAction,
                abs(visualOffset) > 4
            {
                let slotWidth = abs(visualOffset)
                let motion = PostSwipeBadgeMotion.compute(
                    slotWidth: slotWidth,
                    direction: direction,
                    action: resolved.action,
                    isAvailable: resolved.isAvailable,
                    isActiveToggleState: resolved.isActiveToggleState,
                    isArmed: isArmed,
                    reduceMotion: reduceMotion
                )

                PostSwipeActionBadge(
                    resolved: resolved,
                    isArmed: isArmed,
                    motion: motion,
                    armedPulseToken: armedPulseToken,
                    armedEffect: armedEffect,
                    reduceMotion: reduceMotion
                )
                .modifier(SwipeRejectShakeEffect(progress: unavailableShakeProgress))
                .opacity(motion.revealOpacity)
                .frame(width: max(slotWidth, PostSwipeGestureMetrics.badgeSize + 12))
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PostSwipeActionBadge: View {
    let resolved: PostSwipeResolvedAction
    let isArmed: Bool
    let motion: PostSwipeBadgeMotion
    let armedPulseToken: Int
    let armedEffect: PostSwipeArmedPlayback?
    let reduceMotion: Bool

    @Environment(\.moroTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    private var pillFill: Color {
        guard resolved.isAvailable else {
            return colorScheme == .dark
                ? theme.colors.surfaceElevated.opacity(0.65)
                : theme.colors.surfaceBase.opacity(0.75)
        }
        return colorScheme == .dark
            ? theme.colors.surfaceElevated
            : theme.colors.surfaceBase
    }

    private var accentColor: Color {
        swipeActionAccentColor(action: resolved.action, theme: theme)
    }

    private var iconForeground: Color {
        guard resolved.isAvailable else {
            return theme.colors.textTertiary
        }
        if resolved.isActiveToggleState {
            // Undo toggle (e.g. unlike): starts colored active (red heart), transitions to gray when armed.
            return isArmed ? theme.colors.textSecondary : accentColor
        }
        return isArmed ? accentColor : theme.colors.textPrimary
    }

    private var symbolName: String {
        swipeActionSymbolName(
            action: resolved.action,
            isActiveToggleState: resolved.isActiveToggleState,
            isArmed: isArmed,
            theme: theme
        )
    }

    private var isPositiveArmed: Bool {
        isArmed && resolved.isAvailable && !resolved.isActiveToggleState
    }

    var body: some View {
        // Lock both the circular pill (44x44) and every icon (19pt, medium) to constant natural
        // size so actions differentiate purely through motion and color transitions.
        Circle()
            .fill(pillFill)
            .overlay {
                if resolved.isAvailable && !resolved.isActiveToggleState {
                    Circle()
                        .fill(accentColor.opacity(colorScheme == .dark ? 0.16 : 0.08))
                        .opacity(isArmed ? 1.0 : 0.0)
                        .animation(
                            reduceMotion ? nil : .easeOut(duration: 0.18),
                            value: isArmed
                        )
                }
            }
            .overlay {
                Circle()
                    .strokeBorder(
                        isPositiveArmed
                            ? accentColor.opacity(colorScheme == .dark ? 0.42 : 0.26)
                            : theme.colors.borderSubtle,
                        lineWidth: 0.75
                    )
            }
            .frame(width: PostSwipeGestureMetrics.badgeSize, height: PostSwipeGestureMetrics.badgeSize)
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.09),
                radius: 4,
                x: 0,
                y: 1.5
            )
            .background {
                if !reduceMotion && resolved.isAvailable && !resolved.isActiveToggleState {
                    ArmedHaloRing(
                        trigger: armedPulseToken,
                        color: accentColor
                    )
                }
            }
            .overlay {
                if let armedEffect, isPositiveArmed {
                    armedEffectView(for: armedEffect)
                } else {
                    badgeIcon
                        .rotationEffect(.degrees(motion.iconRotationDegrees))
                        .offset(x: motion.iconOffsetX, y: motion.iconOffsetY)
                        .animation(
                            reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.76),
                            value: isArmed
                        )
                }
            }
    }

    @ViewBuilder
    private func armedEffectView(for playback: PostSwipeArmedPlayback) -> some View {
        switch playback.action {
        case .like:
            SwipeArmedHeartBloom(
                preset: playback.heartBloomPreset,
                startedAt: playback.startedAt,
                activeIcon: theme.icons.systemName(for: .postLike, active: true),
                inactiveIcon: theme.icons.systemName(for: .postLike, active: false),
                activeColor: theme.colors.error
            )
            .id(playback.id)
        case .boost:
            SwipeArmedBoostOrbit(
                startedAt: playback.startedAt,
                iconName: theme.icons.systemName(for: .postBoost, active: true),
                activeColor: theme.colors.boostActive
            )
            .id(playback.id)
        case .bookmark:
            SwipeArmedBookmarkDrop(
                startedAt: playback.startedAt,
                iconName: theme.icons.systemName(for: .postBookmark, active: true),
                activeColor: theme.colors.bookmarkActive
            )
            .id(playback.id)
        default:
            badgeIcon
        }
    }

    @ViewBuilder
    private var badgeIcon: some View {
        if reduceMotion {
            Image(systemName: symbolName)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(iconForeground)
                .opacity(resolved.isAvailable ? 1 : 0.7)
        } else {
            Image(systemName: symbolName)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(iconForeground)
                .opacity(resolved.isAvailable ? 1 : 0.7)
                .contentTransition(.symbolEffect(.replace))
        }
    }
}

private struct ArmedHaloRing: View {
    let trigger: Int
    let color: Color

    @State private var ringProgress: CGFloat = 1
    @State private var isVisible = false

    var body: some View {
        Circle()
            .stroke(
                color.opacity(isVisible ? Double(max(0, 1 - ringProgress)) * 0.48 : 0),
                lineWidth: 2.0 * max(0, 1 - ringProgress) + 0.5
            )
            .frame(width: PostSwipeGestureMetrics.badgeSize, height: PostSwipeGestureMetrics.badgeSize)
            .scaleEffect(1.0 + 0.48 * ringProgress)
            .allowsHitTesting(false)
            .onChange(of: trigger) { _, newValue in
                guard newValue > 0 else { return }
                ringProgress = 0
                isVisible = true
                withAnimation(.easeOut(duration: 0.30)) {
                    ringProgress = 1
                }
            }
    }
}

/// Fast card clip shape that emits a simple bounding rect while idle (avoiding continuous-corner
/// bezier tessellation on every resting post row) and animates into continuous rounded corners
/// during swipe elevation and adjacent-row corner morphing without altering `content()` identity.
private struct PostSwipeCardClipShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        guard topRadius > 0.25 || bottomRadius > 0.25 else {
            return Path(rect)
        }
        return UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: topRadius,
            style: .continuous
        ).path(in: rect)
    }
}

/// Damped 2-cycle horizontal micro-shake signalling that a swipe action is unavailable on this post.
private struct SwipeRejectShakeEffect: GeometryEffect {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard progress > 0.001 && progress < 0.999 else {
            return ProjectionTransform(.identity)
        }
        let offset = sin(progress * .pi * 4) * 3.5 * (1 - progress)
        return ProjectionTransform(CGAffineTransform(translationX: offset, y: 0))
    }
}

// MARK: - Native UIKit Horizontal Pan Gesture Recognizer

#if os(iOS)
private final class PostSwipeUIPanGestureRecognizer: UIPanGestureRecognizer {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}
}

private struct PostSwipePanGesture: UIGestureRecognizerRepresentable {
    let rowID: String
    let coordinator: PostSwipeListCoordinator
    let drawerGate: PostSwipeDrawerGate?
    let isRTL: Bool
    let isEnabled: Bool
    let reservesLeadingEdgeForSystemPop: Bool
    let leftActionProvider: () -> PostSwipeAction
    let rightActionProvider: () -> PostSwipeAction
    let onBegan: (PostSwipeDirection) -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void
    let onCancelled: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(
            rowID: rowID,
            listCoordinator: coordinator,
            drawerGate: drawerGate,
            isRTL: isRTL,
            isEnabled: isEnabled,
            reservesLeadingEdgeForSystemPop: reservesLeadingEdgeForSystemPop,
            leftActionProvider: leftActionProvider,
            rightActionProvider: rightActionProvider
        )
    }

    func makeUIGestureRecognizer(context: Context) -> PostSwipeUIPanGestureRecognizer {
        let recognizer = PostSwipeUIPanGestureRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.cancelsTouchesInView = true
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.maximumNumberOfTouches = 1
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: PostSwipeUIPanGestureRecognizer, context: Context) {
        let coord = context.coordinator
        coord.rowID = rowID
        coord.listCoordinator = coordinator
        coord.drawerGate = drawerGate
        coord.isRTL = isRTL
        coord.isEnabled = isEnabled
        coord.reservesLeadingEdgeForSystemPop = reservesLeadingEdgeForSystemPop
        coord.leftActionProvider = leftActionProvider
        coord.rightActionProvider = rightActionProvider
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: PostSwipeUIPanGestureRecognizer, context: Context) {
        guard let view = recognizer.view else { return }
        let translationX = recognizer.translation(in: view).x

        switch recognizer.state {
        case .began:
            if let direction = context.coordinator.consumePendingDirection() {
                onBegan(direction)
                onChanged(translationX)
            }
        case .changed:
            onChanged(translationX)
        case .ended:
            onEnded()
        case .cancelled, .failed:
            onCancelled()
        default:
            break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
        nonisolated deinit {}

        var rowID: String
        var listCoordinator: PostSwipeListCoordinator
        var drawerGate: PostSwipeDrawerGate?
        var isRTL: Bool
        var isEnabled: Bool
        var reservesLeadingEdgeForSystemPop: Bool
        var leftActionProvider: () -> PostSwipeAction
        var rightActionProvider: () -> PostSwipeAction
        private var pendingDirection: PostSwipeDirection?
        private var touchStartInWindow: CGPoint?
        private var touchWindowWidth: CGFloat?

        init(
            rowID: String,
            listCoordinator: PostSwipeListCoordinator,
            drawerGate: PostSwipeDrawerGate?,
            isRTL: Bool,
            isEnabled: Bool,
            reservesLeadingEdgeForSystemPop: Bool,
            leftActionProvider: @escaping () -> PostSwipeAction,
            rightActionProvider: @escaping () -> PostSwipeAction
        ) {
            self.rowID = rowID
            self.listCoordinator = listCoordinator
            self.drawerGate = drawerGate
            self.isRTL = isRTL
            self.isEnabled = isEnabled
            self.reservesLeadingEdgeForSystemPop = reservesLeadingEdgeForSystemPop
            self.leftActionProvider = leftActionProvider
            self.rightActionProvider = rightActionProvider
            super.init()
        }

        func consumePendingDirection() -> PostSwipeDirection? {
            let direction = pendingDirection
            pendingDirection = nil
            touchStartInWindow = nil
            touchWindowWidth = nil
            return direction
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touchStartInWindow = nil
            touchWindowWidth = nil
            guard isEnabled, !(drawerGate?.isDrawerActive ?? false) else {
                return false
            }
            guard leftActionProvider().isEnabled || rightActionProvider().isEnabled else {
                return false
            }
            // Yield to nested horizontally scrollable views (e.g., tag strip or code blocks).
            if Self.touchStartsInsideHorizontalScrollView(touch, stoppingAt: gestureRecognizer.view) {
                return false
            }
            if let window = touch.window ?? gestureRecognizer.view?.window {
                touchStartInWindow = touch.location(in: window)
                touchWindowWidth = window.bounds.width
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled,
                !(drawerGate?.isDrawerActive ?? false),
                listCoordinator.canBeginSwipe(for: rowID),
                let pan = gestureRecognizer as? UIPanGestureRecognizer,
                let view = pan.view
            else {
                pendingDirection = nil
                touchStartInWindow = nil
                touchWindowWidth = nil
                return false
            }

            let translation = pan.translation(in: view)
            let velocity = pan.velocity(in: view)
            let startInWindow: CGPoint
            let windowWidth: CGFloat
            if let recordedStart = touchStartInWindow, let recordedWidth = touchWindowWidth {
                startInWindow = recordedStart
                windowWidth = recordedWidth
            } else {
                let location = pan.location(in: view)
                let startInView = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
                if let window = view.window {
                    startInWindow = view.convert(startInView, to: window)
                    windowWidth = window.bounds.width
                } else {
                    startInWindow = startInView
                    windowWidth = view.bounds.width
                }
            }

            guard let direction = PostSwipeGestureEngine.shouldBegin(
                translation: translation,
                velocity: velocity,
                startLocationInWindow: startInWindow,
                windowWidth: windowWidth,
                isRTL: isRTL,
                reservesLeadingEdgeForSystemPop: reservesLeadingEdgeForSystemPop,
                leftAction: leftActionProvider(),
                rightAction: rightActionProvider()
            ) else {
                pendingDirection = nil
                touchStartInWindow = nil
                touchWindowWidth = nil
                return false
            }

            pendingDirection = direction
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Never yield blindly to iOS 26+'s full-screen `interactiveContentPopGestureRecognizer`;
            // it waits for our edge-zone decision in `shouldBeRequiredToFailBy` instead.
            if Self.isInteractiveContentPopGesture(otherGestureRecognizer, enclosing: gestureRecognizer.view) {
                return false
            }
            guard otherGestureRecognizer is UIScreenEdgePanGestureRecognizer else {
                return false
            }
            if reservesLeadingEdgeForSystemPop {
                return true
            }
            // On Home root, let the drawer edge gesture win only when that direction is set to None.
            let drawerDirectionAction = isRTL ? leftActionProvider() : rightActionProvider()
            return !drawerDirectionAction.isEnabled
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Never require sibling post-swipe recognizers to wait on each other (would deadlock).
            if otherGestureRecognizer === gestureRecognizer
                || otherGestureRecognizer is PostSwipeUIPanGestureRecognizer
            {
                return false
            }
            // On iOS 26+, ask `UINavigationController.interactiveContentPopGestureRecognizer`
            // (full-screen right-swipe pop) to wait for our horizontal decision:
            // - Leading-edge swipes (<= 32pt) or `.none` immediately fail our recognizer -> pop wins.
            // - Mid-screen swipes (> 32pt) with an enabled action begin our recognizer -> post swipe wins.
            if Self.isInteractiveContentPopGesture(otherGestureRecognizer, enclosing: gestureRecognizer.view) {
                return true
            }
            if otherGestureRecognizer is UIScreenEdgePanGestureRecognizer {
                return false
            }
            // Ask vertical ScrollView pan gestures to wait for our horizontal intent decision.
            return otherGestureRecognizer is UIPanGestureRecognizer
                && otherGestureRecognizer.view is UIScrollView
        }

        private static func isInteractiveContentPopGesture(
            _ otherGestureRecognizer: UIGestureRecognizer,
            enclosing view: UIView?
        ) -> Bool {
            guard #available(iOS 26.0, *) else { return false }
            var responder: UIResponder? = view
            while let current = responder {
                if let nav = current as? UINavigationController,
                    nav.interactiveContentPopGestureRecognizer === otherGestureRecognizer
                {
                    return true
                }
                if let vc = current as? UIViewController,
                    let nav = vc.navigationController,
                    nav.interactiveContentPopGestureRecognizer === otherGestureRecognizer
                {
                    return true
                }
                responder = current.next
            }
            return false
        }

        private static func touchStartsInsideHorizontalScrollView(
            _ touch: UITouch,
            stoppingAt boundaryView: UIView?
        ) -> Bool {
            var current = touch.view
            while let view = current, view !== boundaryView {
                if let scrollView = view as? UIScrollView,
                    scrollView.isScrollEnabled,
                    !scrollView.alwaysBounceVertical,
                    scrollView.contentSize.width > scrollView.bounds.width + 4
                {
                    return true
                }
                current = view.superview
            }
            return false
        }
    }
}
#endif
