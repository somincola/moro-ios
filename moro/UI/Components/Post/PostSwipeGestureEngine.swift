//
//  PostSwipeGestureEngine.swift
//  moro
//
//  Pure state machine, physics, and action resolution for horizontal post swipe gestures.
//

import CoreGraphics
import Foundation

/// Physical horizontal drag direction on a post row.
nonisolated enum PostSwipeDirection: Equatable, Hashable, Sendable {
    /// Dragging right-to-left (`dx < 0`), revealing the trailing/right slot.
    case left
    /// Dragging left-to-right (`dx > 0`), revealing the leading/left slot.
    case right
}

/// Tuned thresholds and damping metrics matching Moro's swipe gesture specification.
nonisolated enum PostSwipeGestureMetrics {
    /// Distance over which card corners, adjacent corners, shadows, and dividers morph `0 -> 1`.
    static let morphDistance: CGFloat = 36
    /// Maximum continuous corner radius applied to the active card and adjacent row edges.
    static let maxCornerRadius: CGFloat = 16
    /// Drag distance required to arm the swipe action.
    static let armThreshold: CGFloat = 68
    /// Drag-back hysteresis threshold below which an armed swipe disarms cleanly.
    static let disarmThreshold: CGFloat = 56
    /// Asymptotic visual displacement cap for available actions past `armThreshold`.
    static let maxOffset: CGFloat = 116
    /// Asymptotic visual displacement cap for unavailable actions (damped rejection).
    static let maxUnavailableOffset: CGFloat = 28
    /// Raw drag distance at which an unavailable action emits a single light reject haptic.
    static let unavailableHapticThreshold: CGFloat = 24
    /// Leading edge width reserved for UINavigationController interactive pop on pushed pages.
    /// Sized comfortably at 32pt to accommodate phone case bezels while keeping >90% of the row
    /// available for configured right-swipe actions.
    static let systemPopEdgeWidth: CGFloat = 32
    /// Minimum horizontal-to-vertical ratio required to lock horizontal swipe over vertical scroll.
    static let horizontalIntentRatio: CGFloat = 1.25
    /// Diameter of the revealed circular action badge.
    static let badgeSize: CGFloat = 44
}

/// Deterministic state machine driving displacement, arming hysteresis, and haptic events.
nonisolated struct PostSwipeGestureEngine: Equatable, Sendable {
    enum FeedbackEvent: Equatable, Sendable {
        case none
        case armed
        case unavailableRejected
        case committed
    }

    struct State: Equatable, Sendable {
        var direction: PostSwipeDirection? = nil
        var action: PostSwipeAction = .none
        var isAvailable: Bool = false
        var visualOffset: CGFloat = 0
        var morphProgress: CGFloat = 0
        var isArmed: Bool = false
        var didEmitUnavailableHaptic: Bool = false

        static let idle = State()
    }

    struct EndOutcome: Equatable, Sendable {
        let shouldExecute: Bool
        let direction: PostSwipeDirection?
        let action: PostSwipeAction
        let feedback: FeedbackEvent
    }

    private(set) var state: State = .idle

    /// Decides whether a horizontal pan gesture should begin on a post row and in which direction.
    /// Returns `nil` when the drag is vertical, reserved for system back-swipe, or bound to `.none`.
    static func shouldBegin(
        translation: CGPoint,
        velocity: CGPoint,
        startLocationInWindow: CGPoint,
        windowWidth: CGFloat,
        isRTL: Bool,
        reservesLeadingEdgeForSystemPop: Bool,
        leftAction: PostSwipeAction,
        rightAction: PostSwipeAction
    ) -> PostSwipeDirection? {
        shouldBegin(
            translation: translation, velocity: velocity, startLocationInWindow: startLocationInWindow,
            windowWidth: windowWidth, isRTL: isRTL, reservesLeadingEdgeForSystemPop: reservesLeadingEdgeForSystemPop,
            leftEnabled: leftAction.isEnabled, rightEnabled: rightAction.isEnabled
        )
    }

    /// Other surfaces have different actions but use exactly the same direction and edge rules.
    static func shouldBegin(
        translation: CGPoint, velocity: CGPoint, startLocationInWindow: CGPoint, windowWidth: CGFloat,
        isRTL: Bool, reservesLeadingEdgeForSystemPop: Bool, leftEnabled: Bool, rightEnabled: Bool
    ) -> PostSwipeDirection? {
        let absTX = abs(translation.x)
        let absTY = abs(translation.y)
        let absVX = abs(velocity.x)
        let absVY = abs(velocity.y)

        let usesTranslation = hypot(absTX, absTY) >= 4
        let primaryDX = usesTranslation ? translation.x : velocity.x
        let primaryAbsX = usesTranslation ? absTX : absVX
        let primaryAbsY = usesTranslation ? absTY : absVY

        guard primaryAbsX > 0, primaryAbsX > primaryAbsY * PostSwipeGestureMetrics.horizontalIntentRatio else {
            return nil
        }

        let direction: PostSwipeDirection = primaryDX < 0 ? .left : .right
        guard (direction == .left ? leftEnabled : rightEnabled) else {
            return nil
        }

        if reservesLeadingEdgeForSystemPop {
            let popDirection: PostSwipeDirection = isRTL ? .left : .right
            if direction == popDirection {
                let leadingDistance = isRTL
                    ? max(0, windowWidth - startLocationInWindow.x)
                    : max(0, startLocationInWindow.x)
                if leadingDistance <= PostSwipeGestureMetrics.systemPopEdgeWidth {
                    return nil
                }
            }
        }

        return direction
    }

    mutating func begin(
        direction: PostSwipeDirection,
        action: PostSwipeAction,
        isAvailable: Bool
    ) {
        guard action.isEnabled else {
            state = .idle
            return
        }
        begin(direction: direction, isAvailable: isAvailable)
        state.action = action
    }

    /// The caller has already resolved an enabled non-timeline action.
    mutating func begin(direction: PostSwipeDirection, isAvailable: Bool) {
        state = State(
            direction: direction,
            action: .none,
            isAvailable: isAvailable,
            visualOffset: 0,
            morphProgress: 0,
            isArmed: false,
            didEmitUnavailableHaptic: false
        )
    }

    /// Updates gesture physics from raw horizontal translation in the row's coordinate space.
    mutating func update(rawTranslationX: CGFloat) -> FeedbackEvent {
        guard let direction = state.direction else {
            return .none
        }

        // Lock to the initial swipe direction so dragging back past zero cancels cleanly
        // without accidentally triggering the opposite direction's action.
        let directedMagnitude: CGFloat = switch direction {
        case .left:
            max(0, -rawTranslationX)
        case .right:
            max(0, rawTranslationX)
        }

        var feedback: FeedbackEvent = .none
        let visualMagnitude: CGFloat

        if state.isAvailable {
            visualMagnitude = Self.availableVisualMagnitude(for: directedMagnitude)
            if !state.isArmed && directedMagnitude >= PostSwipeGestureMetrics.armThreshold {
                state.isArmed = true
                feedback = .armed
            } else if state.isArmed && directedMagnitude < PostSwipeGestureMetrics.disarmThreshold {
                state.isArmed = false
            }
        } else {
            visualMagnitude = Self.unavailableVisualMagnitude(for: directedMagnitude)
            state.isArmed = false
            if !state.didEmitUnavailableHaptic
                && directedMagnitude >= PostSwipeGestureMetrics.unavailableHapticThreshold
            {
                state.didEmitUnavailableHaptic = true
                feedback = .unavailableRejected
            }
        }

        state.visualOffset = direction == .left ? -visualMagnitude : visualMagnitude
        state.morphProgress = min(max(visualMagnitude / PostSwipeGestureMetrics.morphDistance, 0), 1)
        return feedback
    }

    /// Ends the gesture on finger lift and determines whether the action should commit.
    mutating func end() -> EndOutcome {
        let shouldExecute = state.direction != nil
            && state.isAvailable
            && state.isArmed
        let outcome = EndOutcome(
            shouldExecute: shouldExecute,
            direction: state.direction,
            action: state.action,
            feedback: shouldExecute ? .committed : .none
        )
        state = .idle
        return outcome
    }

    mutating func cancel() {
        state = .idle
    }

    static func availableVisualMagnitude(for rawMagnitude: CGFloat) -> CGFloat {
        let clamped = max(0, rawMagnitude)
        let threshold = PostSwipeGestureMetrics.armThreshold
        if clamped <= threshold {
            return clamped
        }
        let extra = clamped - threshold
        let maxExtra = PostSwipeGestureMetrics.maxOffset - threshold
        return threshold + maxExtra * (1 - exp(-extra / (maxExtra * 1.4)))
    }

    static func unavailableVisualMagnitude(for rawMagnitude: CGFloat) -> CGFloat {
        let clamped = max(0, rawMagnitude)
        guard clamped > 0 else { return 0 }
        let cap = PostSwipeGestureMetrics.maxUnavailableOffset
        return cap * (1 - exp(-clamped / 42))
    }
}

/// Pure, finger-scrubbed micro-motion values for the revealed swipe action badge.
/// Keeps both the 44pt pill and the icon at constant natural size (scale 1.0),
/// differentiating actions solely through motion (rotation, directional anticipation, and lift).
nonisolated struct PostSwipeBadgeMotion: Equatable, Sendable {
    let armProgress: CGFloat
    let revealOpacity: Double
    let iconRotationDegrees: Double
    let iconOffsetX: CGFloat
    let iconOffsetY: CGFloat

    static func compute(
        slotWidth: CGFloat,
        direction: PostSwipeDirection,
        action: PostSwipeAction,
        isAvailable: Bool,
        isActiveToggleState: Bool,
        isArmed: Bool,
        reduceMotion: Bool
    ) -> PostSwipeBadgeMotion {
        let clampedSlot = max(0, slotWidth)
        let armProgress = min(max(clampedSlot / PostSwipeGestureMetrics.armThreshold, 0), 1)
        let revealOpacity = min(max(Double((clampedSlot - 8) / 24), 0), 1)

        if reduceMotion || !isAvailable {
            return PostSwipeBadgeMotion(
                armProgress: armProgress,
                revealOpacity: revealOpacity,
                iconRotationDegrees: 0,
                iconOffsetX: 0,
                iconOffsetY: 0
            )
        }

        var iconRotationDegrees: Double = 0
        var iconOffsetX: CGFloat = 0
        var iconOffsetY: CGFloat = 0

        switch action {
        case .like:
            break
        case .boost:
            if isActiveToggleState {
                iconRotationDegrees = isArmed ? -180.0 : -45.0 * Double(armProgress)
            } else {
                iconRotationDegrees = isArmed ? 360.0 : 180.0 * Double(armProgress)
            }
        case .bookmark:
            if isActiveToggleState {
                iconOffsetY = isArmed ? 0.0 : 1.5 * armProgress
            } else {
                iconOffsetY = isArmed ? 0.0 : -3.5 * armProgress
            }
        case .reply:
            let dirSign: CGFloat = direction == .left ? -1 : 1
            iconOffsetX = dirSign * 2.5 * armProgress
            iconRotationDegrees = Double(dirSign) * 5.0 * Double(armProgress)
        case .quote:
            iconOffsetY = -2.0 * armProgress
        case .share:
            iconOffsetY = -2.8 * armProgress
        case .copyText, .none:
            break
        }

        return PostSwipeBadgeMotion(
            armProgress: armProgress,
            revealOpacity: revealOpacity,
            iconRotationDegrees: iconRotationDegrees,
            iconOffsetX: iconOffsetX,
            iconOffsetY: iconOffsetY
        )
    }
}

/// Live availability and toggle-state snapshot resolved for a specific post and action.
@MainActor
struct PostSwipeResolvedAction {
    let action: PostSwipeAction
    let isAvailable: Bool
    /// True when a toggle action (`like`, `boost`, `bookmark`) is already active on the post,
    /// meaning committing this swipe will cancel/undo that state.
    let isActiveToggleState: Bool
    let execute: (() -> Void)?
}

@MainActor
enum PostSwipeActionResolver {
    static func resolve(
        _ action: PostSwipeAction,
        status: Status,
        actions: PostActions
    ) -> PostSwipeResolvedAction {
        let target = status.displayStatus
        switch action {
        case .none:
            return PostSwipeResolvedAction(
                action: .none,
                isAvailable: false,
                isActiveToggleState: false,
                execute: nil
            )

        case .reply:
            return PostSwipeResolvedAction(
                action: .reply,
                isAvailable: actions.onReply != nil,
                isActiveToggleState: false,
                execute: actions.onReply
            )

        case .like:
            return PostSwipeResolvedAction(
                action: .like,
                isAvailable: actions.onLike != nil,
                isActiveToggleState: target.favourited,
                execute: actions.onLike
            )

        case .boost:
            let callback = actions.onDirectBoost ?? actions.onBoost
            let canBoost = target.allowsReblogAction && callback != nil
            return PostSwipeResolvedAction(
                action: .boost,
                isAvailable: canBoost,
                isActiveToggleState: target.reblogged,
                execute: canBoost ? callback : nil
            )

        case .quote:
            return PostSwipeResolvedAction(
                action: .quote,
                isAvailable: actions.onQuote != nil,
                isActiveToggleState: false,
                execute: actions.onQuote
            )

        case .bookmark:
            return PostSwipeResolvedAction(
                action: .bookmark,
                isAvailable: actions.onBookmark != nil,
                isActiveToggleState: target.bookmarked,
                execute: actions.onBookmark
            )

        case .share:
            let canShare = actions.menu?.onShare != nil && target.url != nil
            return PostSwipeResolvedAction(
                action: .share,
                isAvailable: canShare,
                isActiveToggleState: false,
                execute: canShare ? actions.menu?.onShare : nil
            )

        case .copyText:
            let plainText = HTMLParser.stripHTML(target.content)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let canCopy = actions.menu?.onCopyText != nil && !plainText.isEmpty
            return PostSwipeResolvedAction(
                action: .copyText,
                isAvailable: canCopy,
                isActiveToggleState: false,
                execute: canCopy ? actions.menu?.onCopyText : nil
            )
        }
    }
}
