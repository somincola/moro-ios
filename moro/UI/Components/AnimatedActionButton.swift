//
//  AnimatedActionButton.swift
//  moro
//
//  Shared interaction and transition handling for post actions.
//

import SwiftUI

struct AnimatedActionButton: View {
    let role: PostActionRole
    let activeIcon: String
    let inactiveIcon: String
    let isActive: Bool
    let activeColor: Color
    let inactiveColor: Color
    let count: Int
    let isDisabled: Bool
    let action: () -> Void
    var onLongPress: (() -> Void)? = nil
    var longPressAccessibilityLabel: String? = nil
    var accessibilityLabel: String = ""
    var iconSize: CGFloat = 21
    /// Minimum hit-target height. The toolbar passes its bar height so the tappable
    /// area fills the row without enlarging the visible icon or changing layout.
    var minHitHeight: CGFloat = 0
    var fillsLane = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.postActionAnimationSchedule) private var animationSchedule

    @State private var playback: PostActionEffectPlayback?
    @State private var symbolTrigger = 0
    @State private var suppressNextTap = false
    @State private var suppressResetTask: Task<Void, Never>?

    private var compactCountText: String? {
        guard count > 0 else { return nil }
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        }
        return "\(count)"
    }

    var body: some View {
        Button(action: handleTap) {
            HStack(spacing: 5) {
                ZStack {
                    actionIcon
                        .opacity(playback == nil ? 1 : 0)

                    if let playback {
                        PostActionEffectHost(
                            playback: playback,
                            activeIcon: activeIcon,
                            inactiveIcon: inactiveIcon,
                            activeColor: activeColor
                        )
                    }
                }
                .frame(width: 22, height: 22)

                if let compactCountText {
                    Text(compactCountText)
                        .moroScaledFont(size: 13)
                        .foregroundStyle(isActive ? activeColor : inactiveColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .allowsTightening(true)
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: !isActive))
                        .animation(reduceMotion ? nil : .default, value: count)
                }
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .frame(maxWidth: fillsLane ? .infinity : nil, minHeight: minHitHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(PostActionPressStyle(reduceMotion: reduceMotion))
        .modifier(
            PostActionLongPressModifier(
                isEnabled: !isDisabled && onLongPress != nil,
                accessibilityLabel: longPressAccessibilityLabel,
                onTrigger: handleLongPress
            )
        )
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.72 : 1)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityValue(count > 0 ? Text("\(count)") : Text(""))
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .onDisappear {
            suppressResetTask?.cancel()
            suppressResetTask = nil
            suppressNextTap = false
        }
        .task(id: playback?.id) {
            guard let currentPlayback = playback else { return }
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(currentPlayback.preset.effect.duration * 1_000_000_000)
                )
            } catch {
                return
            }
            guard playback?.id == currentPlayback.id else { return }
            playback = nil
        }
        .onChange(of: isActive) { previousValue, newValue in
            if previousValue && !newValue {
                playback = nil
            }
        }
    }

    nonisolated enum TriggerBehavior: Equatable, Sendable {
        case playEffectOverlay
        case triggerSymbolEffect
        case none
    }

    nonisolated static func triggerBehavior(
        for effect: PostActionEffect,
        isActivating: Bool
    ) -> TriggerBehavior {
        switch effect {
        case .heartBloom:
            return isActivating ? .playEffectOverlay : .triggerSymbolEffect
        case .bookmarkDrop, .boostSpin:
            return isActivating ? .triggerSymbolEffect : .none
        case .symbolBounce:
            return .triggerSymbolEffect
        }
    }

    @ViewBuilder
    private var actionIcon: some View {
        let icon = Image(systemName: isActive ? activeIcon : inactiveIcon)
            .moroScaledFont(size: iconSize, weight: .regular)
            .foregroundStyle(isActive ? activeColor : inactiveColor)
            .contentTransition(.symbolEffect(.replace))

        switch animationSchedule.preset(for: role).effect {
        case .bookmarkDrop:
            icon.symbolEffect(.bounce.down, value: symbolTrigger)
        case .boostSpin:
            icon.symbolEffect(.rotate, options: .nonRepeating, value: symbolTrigger)
        case .symbolBounce, .heartBloom:
            icon.symbolEffect(.bounce, value: symbolTrigger)
        }
    }

    private func triggerEffect(isActivating: Bool) {
        guard !reduceMotion else { return }
        let preset = animationSchedule.preset(for: role)
        switch Self.triggerBehavior(for: preset.effect, isActivating: isActivating) {
        case .playEffectOverlay:
            playback = PostActionEffectPlayback(preset: preset)
        case .triggerSymbolEffect:
            symbolTrigger += 1
        case .none:
            break
        }
    }

    private func handleTap() {
        if suppressNextTap {
            suppressNextTap = false
            suppressResetTask?.cancel()
            suppressResetTask = nil
            return
        }
        guard !isDisabled else { return }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        triggerEffect(isActivating: !isActive)

        action()
    }

    private func handleLongPress() {
        guard !isDisabled, let onLongPress else { return }
        suppressNextTap = true
        suppressResetTask?.cancel()
        suppressResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            suppressNextTap = false
            suppressResetTask = nil
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onLongPress()
    }
}

private struct PostActionLongPressModifier: ViewModifier {
    let isEnabled: Bool
    let accessibilityLabel: String?
    let onTrigger: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            let withGesture = content.simultaneousGesture(
                LongPressGesture(minimumDuration: 0.35, maximumDistance: 12)
                    .onEnded { _ in
                        onTrigger()
                    }
            )
            if let accessibilityLabel, !accessibilityLabel.isEmpty {
                withGesture.accessibilityAction(named: Text(accessibilityLabel)) {
                    onTrigger()
                }
            } else {
                withGesture
            }
        } else {
            content
        }
    }
}

private struct PostActionPressStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(
                reduceMotion ? nil : AnimationTokens.easing.springSoft,
                value: configuration.isPressed
            )
    }
}

#Preview {
    HStack(spacing: 20) {
        AnimatedActionButton(
            role: .like,
            activeIcon: "heart.fill",
            inactiveIcon: "heart",
            isActive: false,
            activeColor: .red,
            inactiveColor: .gray,
            count: 10,
            isDisabled: false,
            action: {}
        )

        AnimatedActionButton(
            role: .like,
            activeIcon: "heart.fill",
            inactiveIcon: "heart",
            isActive: true,
            activeColor: .red,
            inactiveColor: .gray,
            count: 11,
            isDisabled: false,
            action: {}
        )
    }
    .padding()
}
