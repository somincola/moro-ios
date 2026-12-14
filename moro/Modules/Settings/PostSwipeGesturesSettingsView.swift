//
//  PostSwipeGesturesSettingsView.swift
//  moro
//
//  Settings screen and Tier 1 bottom action picker for configuring horizontal post swipe gestures.
//

import SwiftUI
import UIKit

struct PostSwipeGesturesSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.moroTheme) private var theme
    @State private var editingDirection: EditingDirection? = nil

    private enum EditingDirection: String, Identifiable {
        case right
        case left

        var id: String { rawValue }

        var title: String {
            switch self {
            case .right: return MoroL10n.PostSwipe.swipeRight
            case .left: return MoroL10n.PostSwipe.swipeLeft
            }
        }
    }

    var body: some View {
        MoroSettingsList {
            Section {
                directionRow(
                    title: MoroL10n.PostSwipe.swipeRight,
                    action: settings.postSwipeRightAction,
                    identifier: "settings.postSwipe.rightRow"
                ) {
                    editingDirection = .right
                }

                directionRow(
                    title: MoroL10n.PostSwipe.swipeLeft,
                    action: settings.postSwipeLeftAction,
                    identifier: "settings.postSwipe.leftRow"
                ) {
                    editingDirection = .left
                }
            } footer: {
                let usesBoost = settings.postSwipeRightAction == .boost
                    || settings.postSwipeLeftAction == .boost
                Text(
                    usesBoost
                        ? "\(MoroL10n.PostSwipe.settingsFooter)\n\n\(MoroL10n.PostSwipe.boostDirectHint)"
                        : MoroL10n.PostSwipe.settingsFooter
                )
            }
        }
        .moroSettingsListChrome()
        .textCase(nil)
        .navigationTitle(MoroL10n.PostSwipe.settingsTitle)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingDirection) { direction in
            PostSwipeActionPickerSheet(
                title: direction.title,
                selection: binding(for: direction)
            )
            .moroTheme(theme)
        }
    }

    private func binding(for direction: EditingDirection) -> Binding<PostSwipeAction> {
        switch direction {
        case .right:
            return $settings.postSwipeRightAction
        case .left:
            return $settings.postSwipeLeftAction
        }
    }

    private func directionRow(
        title: String,
        action: PostSwipeAction,
        identifier: String,
        onTap: @escaping () -> Void
    ) -> some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(theme.colors.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Image(systemName: action.settingsSystemImage)
                        .moroScaledFont(size: 15, weight: .regular)
                        .foregroundStyle(theme.colors.textSecondary)
                        .accessibilityHidden(true)

                    Text(action.title)
                        .font(.body)
                        .foregroundStyle(theme.colors.textSecondary)

                    Image(systemName: "chevron.up.chevron.down")
                        .moroScaledFont(size: 11, weight: .semibold)
                        .foregroundStyle(theme.colors.textTertiary)
                        .padding(.leading, 2)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(title), \(action.title)"))
        .accessibilityIdentifier(identifier)
    }
}

/// Tier 1 bottom action picker sheet for a single swipe direction.
struct PostSwipeActionPickerSheet: View {
    let title: String
    @Binding var selection: PostSwipeAction

    @Environment(\.moroTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Metrics {
        static let horizontalPadding: CGFloat = 20
        static let preferredHeight: CGFloat = 556
    }

    private var sheetDetents: Set<PresentationDetent> {
        if dynamicTypeSize.isAccessibilitySize {
            return [.medium, .large]
        }
        return [.height(Metrics.preferredHeight)]
    }

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader

            MoroDivider(height: 0.5)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(PostSwipeAction.allCases) { action in
                        optionRow(action)
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)

            doneFooter
        }
        .background(theme.colors.surfaceBase)
        .moroSheetSurface(detents: sheetDetents, dragIndicator: .hidden, cornerRadius: 24)
        .presentationBackground(theme.colors.surfaceBase)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.postSwipe.pickerSheet")
    }

    private var sheetHeader: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundStyle(theme.colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .moroScaledFont(size: 15, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, -12)
            .accessibilityLabel(Text(MoroL10n.Common.close))
            .accessibilityIdentifier("settings.postSwipe.pickerClose")
        }
        .padding(.horizontal, Metrics.horizontalPadding)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func optionRow(_ action: PostSwipeAction) -> some View {
        let isSelected = selection == action

        return Button {
            if selection != action {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(reduceMotion ? nil : AnimationTokens.easing.springFirm) {
                    selection = action
                }
            }
        } label: {
            HStack(spacing: 16) {
                Image(systemName: action.settingsSystemImage)
                    .moroScaledFont(size: 19, weight: .regular)
                    .foregroundStyle(theme.colors.textPrimary)
                    .frame(width: 26, alignment: .center)
                    .accessibilityHidden(true)

                Text(action.title)
                    .font(.body)
                    .foregroundStyle(theme.colors.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                MoroSelectionIndicator(isSelected: isSelected)
                    .animation(reduceMotion ? nil : AnimationTokens.easing.springFirm, value: isSelected)
            }
            .padding(.horizontal, Metrics.horizontalPadding)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(SwipePickerRowButtonStyle(pressedBackground: theme.colors.surfaceSubtle))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(action.title))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("settings.postSwipe.option.\(action.rawValue)")
    }

    private var doneFooter: some View {
        Button {
            dismiss()
        } label: {
            Text(MoroL10n.Common.done)
                .font(.body.weight(.semibold))
                .foregroundStyle(theme.colors.primaryForeground)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Capsule().fill(theme.colors.primary500))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Metrics.horizontalPadding)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .accessibilityIdentifier("settings.postSwipe.pickerDone")
    }
}

private struct SwipePickerRowButtonStyle: ButtonStyle {
    let pressedBackground: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? pressedBackground : Color.clear)
    }
}
