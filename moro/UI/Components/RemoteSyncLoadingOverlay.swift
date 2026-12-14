//
//  RemoteSyncLoadingOverlay.swift
//  moro
//
//  Compact Liquid Glass / elevated loading popup and page placeholder shown while
//  the user's home Mastodon server fetches & resolves cross-instance account or status data.
//

import SwiftUI

/// Modal-style compact HUD overlay that informs the user their home server is syncing
/// remote data, absorbs accidental repeat taps, and provides an immediate Cancel escape hatch.
struct RemoteSyncLoadingOverlay: View {
    let title: String
    let target: String?
    let hint: String
    let onCancel: () -> Void

    @Environment(\.moroTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            // Absorb repeated taps on the underlying list so the user cannot queue
            // duplicate remote lookups or N-level navigation pushes.
            Color.black
                .opacity(colorScheme == .dark ? 0.36 : 0.18)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {}

            cardSurface
                .padding(.horizontal, 36)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remoteSync.loadingOverlay")
    }

    @ViewBuilder
    private var cardSurface: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let content = VStack(spacing: 0) {
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(theme.colors.themeTint)

                Text(title)
                    .font(theme.typography.bodyStrong)
                    .foregroundStyle(theme.colors.textPrimary)
                    .multilineTextAlignment(.center)

                if let target, !target.isEmpty {
                    Text(target)
                        .font(theme.typography.caption.weight(.medium))
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Text(hint)
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 16)

            Rectangle()
                .fill(theme.colors.borderSubtle)
                .frame(height: 0.5)

            Button(action: onCancel) {
                Text(MoroL10n.Common.cancel)
                    .font(theme.typography.body.weight(.medium))
                    .foregroundStyle(theme.colors.themeTint)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("remoteSync.cancel")
        }
        .frame(maxWidth: 280)

        if #available(iOS 26, *), !reduceTransparency, contrast != .increased {
            content
                .glassEffect(.regular, in: shape)
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.12),
                    radius: 18,
                    x: 0,
                    y: 8
                )
        } else {
            content
                .background(theme.colors.surfaceElevated, in: shape)
                .overlay {
                    shape.strokeBorder(theme.colors.borderSubtle, lineWidth: 0.75)
                }
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.40 : 0.14),
                    radius: 18,
                    x: 0,
                    y: 8
                )
        }
    }
}

/// Centered full-page syncing state for pushed lookup routes (`AccountLookupRouteView` / `StatusLinkRouteView`)
/// so cross-instance WebFinger/ActivityPub resolution explains what is happening instead of showing a bare spinner.
struct RemoteSyncPageLoadingView: View {
    let title: String
    let target: String?
    let hint: String

    @Environment(\.moroTheme) private var theme

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.regular)
                .tint(theme.colors.themeTint)

            Text(title)
                .font(theme.typography.bodyStrong)
                .foregroundStyle(theme.colors.textPrimary)
                .multilineTextAlignment(.center)

            if let target, !target.isEmpty {
                Text(target)
                    .font(theme.typography.caption.weight(.medium))
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Text(hint)
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.textTertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.colors.surfaceBase)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("remoteSync.pageLoading")
    }
}
