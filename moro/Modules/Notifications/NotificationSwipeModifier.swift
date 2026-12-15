import Combine
import SwiftUI

/// Share the timeline's physical direction lock, edge exclusion and arm/disarm
/// thresholds. Notification permissions and actions are resolved independently.
struct NotificationSwipeModifier: ViewModifier {
    let item: NotificationDisplayItem
    let preferences: NotificationSwipePreferences
    let isActive: Bool
    let coordinator: PostSwipeListCoordinator
    let perform: (NotificationSwipeAction, PostSwipeDirection) -> Void

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.postSwipeDrawerGate) private var drawerGate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.moroTheme) private var theme
    @State private var engine = PostSwipeGestureEngine()
    @State private var activeAction = NotificationSwipeAction.none
    @State private var committedBadge = false
    @State private var badgeDirection: PostSwipeDirection?
    @State private var originalTarget: String?

    private var isRTL: Bool { layoutDirection == .rightToLeft }

    @ViewBuilder
    func body(content: Content) -> some View {
        let left = preferences.action(for: item, direction: .left)
        let right = preferences.action(for: item, direction: .right)
        let enabled = isActive && !voiceOver && (left != .none || right != .none)
        content
            .background(theme.colors.surfaceBase)
            .offset(x: engine.state.visualOffset)
            .background(alignment: swipeBadgeEdgeAlignment(for: badgeDirection, isPhysicalRTL: isRTL)) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(engine.state.isArmed || committedBadge ? tint : theme.colors.textSecondary)
                    .frame(width: abs(engine.state.visualOffset))
                    .clipped()
                    .accessibilityHidden(true)
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(PostSwipePanGesture(
                rowID: item.id, coordinator: coordinator, drawerGate: drawerGate, isRTL: isRTL,
                isEnabled: enabled, reservesLeadingEdgeForSystemPop: true,
                leftActionProvider: { left != .none }, rightActionProvider: { right != .none },
                onBegan: begin, onChanged: change, onEnded: end, onCancelled: cancel
            ))
            .onReceive(coordinator.cancelRowSubject) { if $0 == item.id { cancel() } }
            .onReceive(drawerGate?.drawerDidActivate.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) {
                cancel()
            }
            .onChange(of: preferences) { cancel() }
            .onChange(of: enabled) { if !enabled { cancel() } }
            .onChange(of: item.effectiveStatusTarget?.id) { cancel() }
            .onDisappear(perform: cancel)
    }

    private var tint: Color {
        switch activeAction {
        case .favourite: Color(hex: 0xFF3B5C)
        case .boost: theme.colors.success
        default: theme.colors.themeTint
        }
    }

    private var icon: String {
        if let action = activeAction.postAction, let status = item.interactiveStatus {
            return action.icon(for: status)
        }
        return activeAction == .people ? (item.actorCount > 1 ? "person.2" : "person") : "text.bubble"
    }

    private func begin(_ direction: PostSwipeDirection) {
        let action = preferences.action(for: item, direction: direction)
        guard isActive, !voiceOver, action != .none, coordinator.beginSwipe(for: item.id, aboveID: nil, belowID: nil) else { return }
        committedBadge = false
        badgeDirection = direction
        activeAction = action
        originalTarget = item.effectiveStatusTarget?.id
        engine.begin(direction: direction, isAvailable: true)
    }

    private func change(_ translation: CGFloat) {
        if engine.update(rawTranslationX: translation) == .armed {
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }

    private func end() {
        guard let direction = engine.state.direction else { return }
        let action = activeAction
        // Keep the armed color until the badge has slid completely out of view.
        committedBadge = engine.state.isArmed
        let outcome = withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { engine.end() }
        let unchanged = originalTarget == item.effectiveStatusTarget?.id
        release()
        guard isActive, !voiceOver, outcome.shouldExecute, unchanged, preferences.action(for: item, direction: direction) == action else { return }
        perform(action, direction)
    }

    private func cancel() {
        guard engine.state.direction != nil else { return }
        engine.cancel()
        release()
    }

    private func release() {
        originalTarget = nil
        coordinator.endSwipe(for: item.id, animation: nil)
        coordinator.finishVisualSettlement(for: item.id)
    }
}
