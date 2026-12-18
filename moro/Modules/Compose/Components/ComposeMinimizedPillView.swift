//
//  ComposeMinimizedPillView.swift
//  moro
//
//  Compact Liquid Glass floating capsule anchored at the bottom while a compose session
//  is minimized so the user can freely browse timelines, threads, and tabs before resuming.
//

import SwiftUI

struct ComposeMinimizedPillView: View {
    @ObservedObject var session: ComposeLiveSession
    @ObservedObject var viewModel: ComposeViewModel
    let fallbackAccount: Account?
    let onRestore: () -> Void
    let onClose: () -> Void

    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var dragOffsetY: CGFloat = 0

    private var postingAccount: Account? {
        viewModel.selectedPostingAccount?.account ?? fallbackAccount
    }

    private var isUploading: Bool {
        viewModel.hasUploadingMedia
            || viewModel.hasPendingUploadMedia
            || !viewModel.pasteTasks.isEmpty
            || session.isImportingPhotos
    }

    private var hasFailure: Bool {
        viewModel.hasFailedMedia || viewModel.sharedStagingUnreadable
    }

    var body: some View {
        pillSurface
            .offset(y: min(dragOffsetY, 0))
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard value.translation.height < 0 else { return }
                        dragOffsetY = value.translation.height * 0.45
                    }
                    .onEnded { value in
                        if value.translation.height <= -24 || value.predictedEndTranslation.height <= -60 {
                            dragOffsetY = 0
                            onRestore()
                        } else {
                            withAnimation(reduceMotion ? nil : AnimationTokens.easing.springFirm) {
                                dragOffsetY = 0
                            }
                        }
                    }
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("compose.minimizedPill")
    }

    @ViewBuilder
    private var pillSurface: some View {
        let content = HStack(spacing: 10) {
            Button(action: onRestore) {
                HStack(spacing: 10) {
                    leadingAvatar
                    Text(session.pillSummaryText)
                        .font(theme.typography.bodyStrong)
                        .foregroundStyle(hasFailure ? theme.colors.error : theme.colors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 10)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(session.pillSummaryText))
            .accessibilityHint(Text(MoroL10n.Compose.minimizedRestoreHint))
            .accessibilityIdentifier("compose.minimizedPill.restore")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .moroScaledFont(size: 13, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)
                    .frame(width: 44, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 2)
            .accessibilityLabel(Text(MoroL10n.Compose.minimizedCloseAccessibility))
            .accessibilityIdentifier("compose.minimizedPill.close")
        }
        .frame(minHeight: 50)
        .contentShape(Capsule())

        if #available(iOS 26, *), !reduceTransparency, contrast != .increased {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
        } else {
            content
                .background(theme.colors.surfaceElevated, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(theme.colors.borderSubtle, lineWidth: 1)
                }
                .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 4)
        }
    }

    private var leadingAvatar: some View {
        ZStack(alignment: .bottomTrailing) {
            if let account = postingAccount {
                MoroAvatar(
                    imageURL: account.avatarAnimatedURL,
                    staticImageURL: account.avatarURL,
                    initials: account.displayNameInitials,
                    seed: account.placeholderSeed,
                    size: 30
                )
            } else {
                Circle()
                    .fill(theme.colors.surfaceSubtle)
                    .frame(width: 30, height: 30)
                    .overlay {
                        Image(systemName: session.modeIconName)
                            .moroScaledFont(size: 13, weight: .medium)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
            }

            if hasFailure {
                Circle()
                    .fill(theme.colors.error)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(theme.colors.surfaceBase, lineWidth: 1.5))
                    .offset(x: 2, y: 2)
            } else if isUploading {
                ProgressView()
                    .scaleEffect(0.55)
                    .frame(width: 14, height: 14)
                    .background(theme.colors.surfaceBase, in: Circle())
                    .offset(x: 3, y: 3)
            } else {
                Image(systemName: session.modeIconName)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(theme.colors.textPrimary)
                    .frame(width: 14, height: 14)
                    .background(theme.colors.surfaceBase, in: Circle())
                    .overlay(Circle().stroke(theme.colors.borderSubtle, lineWidth: 0.75))
                    .offset(x: 3, y: 3)
            }
        }
        .accessibilityHidden(true)
    }
}
