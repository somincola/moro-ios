//
//  MoroUploadLiveActivity.swift
//  moroWidgets
//
//  Dynamic Island and Lock Screen Live Activity for media upload and post publishing progress.
//

import ActivityKit
import SwiftUI
import WidgetKit

struct MoroUploadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MoroUploadActivityAttributes.self) { context in
            MoroUploadLockScreenView(context: context)
                .widgetURL(context.state.tapDestination.deepLinkURL)
                .activityBackgroundTint(Color(moroHex: 0x141518).opacity(0.92))
                .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        MoroWidgetElephantMark(
                            size: 18,
                            primaryColor: .white,
                            secondaryColor: .white.opacity(0.55)
                        )
                        if !context.attributes.accountHandle.isEmpty {
                            Text(context.attributes.accountHandle)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    MoroUploadPhaseBadge(state: context.state, accent: context.attributes.accent)
                        .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: context.state.symbolName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(context.state.tintColor(accent: context.attributes.accent))
                            Text(context.state.statusText)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if context.state.showsCountSummary {
                                Text(context.state.countSummary)
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.72))
                            }
                        }

                        MoroUploadProgressTrack(
                            progress: context.state.progress,
                            tint: context.state.tintColor(accent: context.attributes.accent)
                        )
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                Image(systemName: context.state.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(context.state.tintColor(accent: context.attributes.accent))
            } compactTrailing: {
                switch context.state.phase {
                case .uploading, .publishing:
                    Text("\(context.state.progressPercentage)%")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                case .completed:
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(moroHex: 0x53D6A4))
                case .failed:
                    Image(systemName: "exclamationmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(moroHex: 0xFF6B6B))
                }
            } minimal: {
                Image(systemName: context.state.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(context.state.tintColor(accent: context.attributes.accent))
            }
            .widgetURL(context.state.tapDestination.deepLinkURL)
            .keylineTint(context.state.tintColor(accent: context.attributes.accent))
        }
    }
}

private struct MoroUploadLockScreenView: View {
    let context: ActivityViewContext<MoroUploadActivityAttributes>

    var body: some View {
        let accentTint = context.state.tintColor(accent: context.attributes.accent)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.10))
                    MoroWidgetElephantMark(
                        size: 20,
                        primaryColor: .white,
                        secondaryColor: .white.opacity(0.55)
                    )
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.statusText)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if !context.attributes.accountHandle.isEmpty {
                        Text(context.attributes.accountHandle)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.66))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                MoroUploadPhaseBadge(state: context.state, accent: context.attributes.accent)
            }

            MoroUploadProgressTrack(progress: context.state.progress, tint: accentTint)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

private struct MoroUploadPhaseBadge: View {
    let state: MoroUploadActivityAttributes.ContentState
    let accent: MoroWidgetAccent

    var body: some View {
        let tint = state.tintColor(accent: accent)

        HStack(spacing: 4) {
            Image(systemName: state.symbolName)
                .font(.system(size: 11, weight: .bold))
            if state.phase == .uploading || state.phase == .publishing {
                Text(state.showsCountSummary ? state.countSummary : "\(state.progressPercentage)%")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(0.16), in: Capsule())
    }
}

private struct MoroUploadProgressTrack: View {
    let progress: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            let clamped = min(max(progress, 0.04), 1.0)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.14))
                Capsule()
                    .fill(tint)
                    .frame(width: width * clamped)
            }
        }
        .frame(height: 5)
    }
}

private extension MoroUploadActivityAttributes.ContentState {
    var symbolName: String {
        switch phase {
        case .uploading:
            return "arrow.up.circle.fill"
        case .publishing:
            return "paperplane.fill"
        case .completed:
            return "checkmark.circle.fill"
        case .failed:
            return "exclamationmark.circle.fill"
        }
    }

    func tintColor(accent: MoroWidgetAccent) -> Color {
        switch phase {
        case .uploading, .publishing:
            return Color(moroHex: accent.resolvedHex(isDarkMode: true))
        case .completed:
            return Color(moroHex: 0x53D6A4)
        case .failed:
            return Color(moroHex: 0xFF6B6B)
        }
    }
}
