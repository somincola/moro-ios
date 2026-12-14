//
//  InteractionEffect.swift
//  moro
//
//  Deterministic, locally rendered effects for post actions.
//

import SwiftUI

enum PostActionRole: String, Codable, CaseIterable, Hashable {
    case reply
    case boost
    case like
    case bookmark
}

struct HeartBloomPreset {
    let duration: TimeInterval
    let ringColor: Color
    let particleColors: [Color]
    let particleCount: Int

    static let standard = HeartBloomPreset(
        duration: 0.42,
        ringColor: Color(red: 0.78, green: 0.25, blue: 0.88),
        particleColors: [
            Color(red: 0.98, green: 0.24, blue: 0.55),
            Color(red: 0.62, green: 0.37, blue: 0.92),
            Color(red: 0.20, green: 0.72, blue: 0.82),
        ],
        particleCount: 7
    )

    var effectiveDuration: TimeInterval {
        min(max(duration, 0.1), 2)
    }

    var effectiveParticleCount: Int {
        min(max(particleCount, 1), 14)
    }
}

enum PostActionEffect {
    case symbolBounce
    case boostSpin
    case bookmarkDrop
    case heartBloom(HeartBloomPreset)

    var duration: TimeInterval {
        switch self {
        case .symbolBounce, .boostSpin, .bookmarkDrop:
            return AnimationTokens.duration.md
        case .heartBloom(let preset):
            return preset.effectiveDuration
        }
    }
}

struct PostActionAnimationPreset {
    let id: String
    let effect: PostActionEffect
}

struct PostActionAnimationCampaign {
    let id: String
    let interval: DateInterval
    let priority: Int
    let presets: [PostActionRole: PostActionAnimationPreset]
}

/// Resolves an action's animation at tap time. Future remote configuration can
/// replace this environment value after validating and caching its campaign data.
struct PostActionAnimationSchedule {
    let defaultPresets: [PostActionRole: PostActionAnimationPreset]
    let campaigns: [PostActionAnimationCampaign]

    static let standard = PostActionAnimationSchedule(
        defaultPresets: [
            .reply: .init(id: "standard-reply", effect: .symbolBounce),
            .boost: .init(id: "standard-boost-spin", effect: .boostSpin),
            .like: .init(id: "standard-heart-bloom", effect: .heartBloom(.standard)),
            .bookmark: .init(id: "standard-bookmark-drop", effect: .bookmarkDrop),
        ],
        campaigns: []
    )

    func preset(for role: PostActionRole, at date: Date = Date()) -> PostActionAnimationPreset {
        var selected: (priority: Int, id: String, preset: PostActionAnimationPreset)?

        for campaign in campaigns {
            guard campaign.interval.contains(date), let preset = campaign.presets[role] else { continue }
            if let current = selected {
                if campaign.priority > current.priority
                    || (campaign.priority == current.priority && campaign.id < current.id) {
                    selected = (campaign.priority, campaign.id, preset)
                }
            } else {
                selected = (campaign.priority, campaign.id, preset)
            }
        }

        return selected?.preset
            ?? defaultPresets[role]
            ?? PostActionAnimationPreset(id: "fallback", effect: .symbolBounce)
    }
}

private struct PostActionAnimationScheduleKey: EnvironmentKey {
    static let defaultValue = PostActionAnimationSchedule.standard
}

extension EnvironmentValues {
    var postActionAnimationSchedule: PostActionAnimationSchedule {
        get { self[PostActionAnimationScheduleKey.self] }
        set { self[PostActionAnimationScheduleKey.self] = newValue }
    }
}

struct PostActionEffectPlayback: Identifiable {
    let id = UUID()
    let preset: PostActionAnimationPreset
    let startedAt = Date()
}

struct HeartBloomFrame {
    let outerRadius: CGFloat
    let holeRadius: CGFloat
    let ringOpacity: Double
    let outlineScale: CGFloat
    let outlineOpacity: Double
    let heartScale: CGFloat
    let heartOpacity: Double
    let particleProgress: CGFloat
    let particleSplit: CGFloat
    let particleOpacity: Double
}

enum HeartBloomTimeline {
    static func frame(at rawProgress: Double) -> HeartBloomFrame {
        let progress = clamp(rawProgress)
        let outerExpansion = easeOutCubic(segment(progress, from: 0.03, to: 0.28))
        let outerDrift = smoothstep(segment(progress, from: 0.28, to: 0.74))
        let outerRadius = 11 * outerExpansion + 1.5 * outerDrift
        let holeProgress = smoothstep(segment(progress, from: 0.23, to: 0.76))
        let holeRadius = outerRadius * holeProgress
        let ringOpacity = segment(progress, from: 0.02, to: 0.10)
            * (1 - segment(progress, from: 0.68, to: 0.88))

        let outlineExit = easeOutCubic(segment(progress, from: 0, to: 0.16))
        let heartEntry = segment(progress, from: 0.22, to: 0.60)
        let heartScale: CGFloat
        if heartEntry < 0.72 {
            heartScale = lerp(0.15, 1.14, easeOutCubic(heartEntry / 0.72))
        } else {
            heartScale = lerp(1.14, 1, smoothstep((heartEntry - 0.72) / 0.28))
        }

        let particleProgress = easeOutCubic(segment(progress, from: 0.38, to: 0.90))
        let particleSplit = smoothstep(segment(progress, from: 0.44, to: 0.72))
        let particleOpacity = segment(progress, from: 0.34, to: 0.45)
            * (1 - segment(progress, from: 0.78, to: 0.98))

        return HeartBloomFrame(
            outerRadius: outerRadius,
            holeRadius: holeRadius,
            ringOpacity: ringOpacity,
            outlineScale: lerp(1, 0.22, outlineExit),
            outlineOpacity: 1 - segment(progress, from: 0.06, to: 0.18),
            heartScale: heartScale,
            heartOpacity: segment(progress, from: 0.22, to: 0.34),
            particleProgress: particleProgress,
            particleSplit: particleSplit,
            particleOpacity: particleOpacity
        )
    }

    private static func segment(_ value: Double, from start: Double, to end: Double) -> CGFloat {
        CGFloat(clamp((value - start) / (end - start)))
    }

    private static func clamp(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    private static func smoothstep(_ value: CGFloat) -> CGFloat {
        value * value * (3 - 2 * value)
    }

    private static func easeOutCubic(_ value: CGFloat) -> CGFloat {
        1 - pow(1 - value, 3)
    }

    private static func lerp(_ from: CGFloat, _ to: CGFloat, _ progress: CGFloat) -> CGFloat {
        from + (to - from) * progress
    }
}

struct PostActionEffectHost: View {
    let playback: PostActionEffectPlayback
    let activeIcon: String
    let inactiveIcon: String
    let activeColor: Color

    var body: some View {
        switch playback.preset.effect {
        case .symbolBounce, .boostSpin, .bookmarkDrop:
            EmptyView()
        case .heartBloom(let preset):
            HeartBloomEffect(
                preset: preset,
                startedAt: playback.startedAt,
                activeIcon: activeIcon,
                inactiveIcon: inactiveIcon,
                activeColor: activeColor
            )
        }
    }
}

private struct HeartBloomEffect: View {
    let preset: HeartBloomPreset
    let startedAt: Date
    let activeIcon: String
    let inactiveIcon: String
    let activeColor: Color

    @State private var isFinished = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: isFinished)) { timeline in
            let elapsed = isFinished ? preset.effectiveDuration : timeline.date.timeIntervalSince(startedAt)
            let progress = elapsed / preset.effectiveDuration
            let frame = HeartBloomTimeline.frame(at: progress)

            ZStack {
                HeartBloomCanvas(preset: preset, frame: frame, scale: 1.0)

                Image(systemName: inactiveIcon)
                    .moroScaledFont(size: 16, weight: .regular)
                    .foregroundStyle(activeColor)
                    .scaleEffect(frame.outlineScale)
                    .opacity(frame.outlineOpacity)

                Image(systemName: activeIcon)
                    .moroScaledFont(size: 16, weight: .regular)
                    .foregroundStyle(activeColor)
                    .scaleEffect(frame.heartScale)
                    .opacity(frame.heartOpacity)
            }
        }
        .frame(width: 40, height: 40)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: startedAt) {
            isFinished = false
            let remaining = max(0, preset.effectiveDuration - Date().timeIntervalSince(startedAt)) + 0.05
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled else { return }
            isFinished = true
        }
    }
}

/// Shared Canvas renderer for `HeartBloomTimeline` ring and 7-pair dot/capsule burst particles,
/// reused by both toolbar like taps (`HeartBloomEffect`) and swipe-to-like commits.
struct HeartBloomCanvas: View {
    let preset: HeartBloomPreset
    let frame: HeartBloomFrame
    var scale: CGFloat = 1.0

    var body: some View {
        Canvas { context, size in
            drawRing(context: &context, size: size)
            drawParticles(context: &context, size: size)
        }
    }

    private func drawRing(context: inout GraphicsContext, size: CGSize) {
        guard frame.outerRadius > 0, frame.ringOpacity > 0 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let outerRadius = frame.outerRadius * scale
        let holeRadius = frame.holeRadius * scale
        var path = Path()
        path.addEllipse(in: CGRect(
            x: center.x - outerRadius,
            y: center.y - outerRadius,
            width: outerRadius * 2,
            height: outerRadius * 2
        ))
        if holeRadius > 0 {
            path.addEllipse(in: CGRect(
                x: center.x - holeRadius,
                y: center.y - holeRadius,
                width: holeRadius * 2,
                height: holeRadius * 2
            ))
        }
        context.fill(
            path,
            with: .color(preset.ringColor.opacity(frame.ringOpacity)),
            style: FillStyle(eoFill: true)
        )
    }

    private func drawParticles(context: inout GraphicsContext, size: CGSize) {
        guard frame.particleOpacity > 0, !preset.particleColors.isEmpty else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let count = preset.effectiveParticleCount
        let rotation = Double(frame.particleProgress) * 4 * .pi / 180

        for index in 0..<count {
            let angle = -.pi / 2 + Double(index) * 2 * .pi / Double(count) + rotation
            let radial = CGVector(dx: cos(angle), dy: sin(angle))
            let tangent = CGVector(dx: -sin(angle), dy: cos(angle))
            let radius = (11 + 9 * frame.particleProgress) * scale
            let split = 2.6 * frame.particleSplit * scale
            let first = CGPoint(
                x: center.x + radial.dx * radius + tangent.dx * split,
                y: center.y + radial.dy * radius + tangent.dy * split
            )
            let second = CGPoint(
                x: center.x + radial.dx * (radius + 1.5 * scale) - tangent.dx * split,
                y: center.y + radial.dy * (radius + 1.5 * scale) - tangent.dy * split
            )
            let firstColor = preset.particleColors[index % preset.particleColors.count]
            let secondColor = preset.particleColors[(index + 1) % preset.particleColors.count]

            let dotRadius = 1.3 * scale
            context.fill(
                Path(ellipseIn: CGRect(
                    x: first.x - dotRadius,
                    y: first.y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )),
                with: .color(firstColor.opacity(frame.particleOpacity))
            )

            let capsuleHalfW = 2.2 * scale
            let capsuleHalfH = 0.9 * scale
            var capsuleContext = context
            capsuleContext.translateBy(x: second.x, y: second.y)
            capsuleContext.rotate(by: .radians(angle))
            capsuleContext.fill(
                Path(
                    roundedRect: CGRect(
                        x: -capsuleHalfW,
                        y: -capsuleHalfH,
                        width: capsuleHalfW * 2,
                        height: capsuleHalfH * 2
                    ),
                    cornerRadius: capsuleHalfH
                ),
                with: .color(secondColor.opacity(frame.particleOpacity))
            )
        }
    }
}

// MARK: - Swipe Threshold Armed Effect Timelines

private nonisolated enum EffectCurve {
    static func clamp(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    static func segment(_ value: Double, from start: Double, to end: Double) -> CGFloat {
        guard end > start else { return value >= end ? 1 : 0 }
        return CGFloat(clamp((value - start) / (end - start)))
    }

    static func smoothstep(_ value: CGFloat) -> CGFloat {
        value * value * (3 - 2 * value)
    }

    static func easeOutCubic(_ value: CGFloat) -> CGFloat {
        1 - pow(1 - value, 3)
    }

    static func lerp(_ from: CGFloat, _ to: CGFloat, _ progress: CGFloat) -> CGFloat {
        from + (to - from) * progress
    }
}

/// Deterministic timeline played in-place on the swipe badge when Boost crosses the arm threshold.
/// Decorative ring & orbital arcs dissolve cleanly to 0 while the green icon rotates 180° -> 360°
/// at constant icon size (no scaling).
nonisolated struct BoostOrbitFrame: Equatable, Sendable {
    let ringRadius: CGFloat
    let ringStrokeWidth: CGFloat
    let ringOpacity: Double
    let arcRotationDegrees: Double
    let arcTrimStart: CGFloat
    let arcTrimEnd: CGFloat
    let arcOpacity: Double
    let iconRotationDegrees: Double
}

nonisolated enum BoostOrbitTimeline {
    static let duration: TimeInterval = 0.40

    static func frame(at rawProgress: Double) -> BoostOrbitFrame {
        let p = EffectCurve.clamp(rawProgress)
        let ringGrow = EffectCurve.easeOutCubic(EffectCurve.segment(p, from: 0.02, to: 0.84))
        let ringOpacity = Double(
            EffectCurve.segment(p, from: 0.02, to: 0.14)
                * (1 - EffectCurve.segment(p, from: 0.52, to: 0.90))
        )

        let arcPhase = EffectCurve.easeOutCubic(EffectCurve.segment(p, from: 0.04, to: 0.92))
        let arcTrimEnd = EffectCurve.easeOutCubic(EffectCurve.segment(p, from: 0.04, to: 0.44)) * 0.28
        let arcTrimStart = EffectCurve.smoothstep(EffectCurve.segment(p, from: 0.34, to: 0.92)) * 0.28
        let arcOpacity = Double(
            EffectCurve.segment(p, from: 0.04, to: 0.16)
                * (1 - EffectCurve.segment(p, from: 0.68, to: 0.96))
        )

        let spin = EffectCurve.easeOutCubic(EffectCurve.segment(p, from: 0.0, to: 0.68))

        return BoostOrbitFrame(
            ringRadius: EffectCurve.lerp(19, 32, ringGrow),
            ringStrokeWidth: EffectCurve.lerp(2.2, 0.6, ringGrow),
            ringOpacity: ringOpacity,
            arcRotationDegrees: Double(arcPhase) * 200,
            arcTrimStart: arcTrimStart,
            arcTrimEnd: max(arcTrimStart, arcTrimEnd),
            arcOpacity: arcOpacity,
            iconRotationDegrees: 180 + Double(spin) * 180
        )
    }
}

/// Deterministic timeline played in-place on the swipe badge when Bookmark crosses the arm threshold.
/// Pure vertical drop-in settle matching `.bookmarkDrop` at constant icon size (no particles or scaling).
nonisolated struct BookmarkDropFrame: Equatable, Sendable {
    let ringRadius: CGFloat
    let ringOpacity: Double
    let iconOffsetY: CGFloat
}

nonisolated enum BookmarkDropTimeline {
    static let duration: TimeInterval = 0.36

    static func frame(at rawProgress: Double) -> BookmarkDropFrame {
        let p = EffectCurve.clamp(rawProgress)
        let ringGrow = EffectCurve.easeOutCubic(EffectCurve.segment(p, from: 0.04, to: 0.80))
        let ringOpacity = Double(
            EffectCurve.segment(p, from: 0.04, to: 0.16)
                * (1 - EffectCurve.segment(p, from: 0.50, to: 0.86))
        )

        let iconOffsetY: CGFloat
        if p < 0.28 {
            let t = EffectCurve.easeOutCubic(EffectCurve.segment(p, from: 0.0, to: 0.28))
            iconOffsetY = EffectCurve.lerp(-3.5, 3.0, t)
        } else if p < 0.56 {
            let t = EffectCurve.smoothstep(EffectCurve.segment(p, from: 0.28, to: 0.56))
            iconOffsetY = EffectCurve.lerp(3.0, -0.8, t)
        } else {
            let t = EffectCurve.smoothstep(EffectCurve.segment(p, from: 0.56, to: 0.82))
            iconOffsetY = EffectCurve.lerp(-0.8, 0.0, t)
        }

        return BookmarkDropFrame(
            ringRadius: EffectCurve.lerp(19, 31, ringGrow),
            ringOpacity: ringOpacity,
            iconOffsetY: iconOffsetY
        )
    }
}

// MARK: - In-Place Swipe Threshold Effect Renderers

/// Renders the timeline's `HeartBloom` (ring + 7 dot/capsule bursts + filled crimson heart)
/// directly on the swipe badge the moment dragging crosses the arm threshold, settling cleanly
/// into the steady-state 19pt filled heart if the user keeps holding.
struct SwipeArmedHeartBloom: View {
    let preset: HeartBloomPreset
    let startedAt: Date
    let activeIcon: String
    let inactiveIcon: String
    let activeColor: Color

    @State private var isFinished = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: isFinished)) { timeline in
            let elapsed = isFinished ? preset.effectiveDuration : timeline.date.timeIntervalSince(startedAt)
            let p = EffectCurve.clamp(elapsed / preset.effectiveDuration)
            let frame = HeartBloomTimeline.frame(at: p)

            ZStack {
                HeartBloomCanvas(preset: preset, frame: frame, scale: 1.42)

                if frame.outlineOpacity > 0.001 {
                    Image(systemName: inactiveIcon)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(activeColor)
                        .scaleEffect(frame.outlineScale)
                        .opacity(frame.outlineOpacity)
                }

                Image(systemName: activeIcon)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(activeColor)
                    .scaleEffect(frame.heartScale)
                    .opacity(frame.heartOpacity)
            }
        }
        .frame(width: 72, height: 72)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: startedAt) {
            isFinished = false
            let remaining = max(0, preset.effectiveDuration - Date().timeIntervalSince(startedAt)) + 0.05
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled else { return }
            isFinished = true
        }
    }
}

/// Renders the boost spin (180° -> 360°) with twin green orbital slipstream arcs directly on the
/// swipe badge when crossing the arm threshold, keeping icon size strictly constant.
struct SwipeArmedBoostOrbit: View {
    let startedAt: Date
    let iconName: String
    let activeColor: Color

    @State private var isFinished = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: isFinished)) { timeline in
            let elapsed = isFinished ? BoostOrbitTimeline.duration : timeline.date.timeIntervalSince(startedAt)
            let frame = BoostOrbitTimeline.frame(at: elapsed / BoostOrbitTimeline.duration)

            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)

                    if frame.ringOpacity > 0.001 {
                        let ringRect = CGRect(
                            x: center.x - frame.ringRadius,
                            y: center.y - frame.ringRadius,
                            width: frame.ringRadius * 2,
                            height: frame.ringRadius * 2
                        )
                        context.stroke(
                            Path(ellipseIn: ringRect),
                            with: .color(activeColor.opacity(frame.ringOpacity * 0.50)),
                            lineWidth: frame.ringStrokeWidth
                        )
                    }

                    if frame.arcOpacity > 0.001, frame.arcTrimEnd > frame.arcTrimStart {
                        let arcRadius: CGFloat = 26
                        let startRad = Angle.degrees(frame.arcRotationDegrees + Double(frame.arcTrimStart) * 360)
                        let endRad = Angle.degrees(frame.arcRotationDegrees + Double(frame.arcTrimEnd) * 360)
                        for offset in [0.0, 180.0] {
                            var arc = Path()
                            arc.addArc(
                                center: center,
                                radius: arcRadius,
                                startAngle: startRad + .degrees(offset),
                                endAngle: endRad + .degrees(offset),
                                clockwise: false
                            )
                            context.stroke(
                                arc,
                                with: .color(activeColor.opacity(frame.arcOpacity * 0.85)),
                                style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                            )
                        }
                    }
                }

                Image(systemName: iconName)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(activeColor)
                    .rotationEffect(.degrees(frame.iconRotationDegrees))
            }
        }
        .frame(width: 72, height: 72)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: startedAt) {
            isFinished = false
            let remaining = max(0, BoostOrbitTimeline.duration - Date().timeIntervalSince(startedAt)) + 0.05
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled else { return }
            isFinished = true
        }
    }
}

/// Renders the bookmark vertical drop-in settle with a soft accent halo directly on the swipe badge
/// when crossing the arm threshold, keeping icon size strictly constant.
struct SwipeArmedBookmarkDrop: View {
    let startedAt: Date
    let iconName: String
    let activeColor: Color

    @State private var isFinished = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: isFinished)) { timeline in
            let elapsed = isFinished ? BookmarkDropTimeline.duration : timeline.date.timeIntervalSince(startedAt)
            let frame = BookmarkDropTimeline.frame(at: elapsed / BookmarkDropTimeline.duration)

            ZStack {
                Canvas { context, size in
                    guard frame.ringOpacity > 0.001 else { return }
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let rect = CGRect(
                        x: center.x - frame.ringRadius,
                        y: center.y - frame.ringRadius,
                        width: frame.ringRadius * 2,
                        height: frame.ringRadius * 2
                    )
                    context.stroke(
                        Path(ellipseIn: rect),
                        with: .color(activeColor.opacity(frame.ringOpacity * 0.45)),
                        lineWidth: 1.8
                    )
                }

                Image(systemName: iconName)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(activeColor)
                    .offset(y: frame.iconOffsetY)
            }
        }
        .frame(width: 72, height: 72)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: startedAt) {
            isFinished = false
            let remaining = max(0, BookmarkDropTimeline.duration - Date().timeIntervalSince(startedAt)) + 0.05
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled else { return }
            isFinished = true
        }
    }
}
