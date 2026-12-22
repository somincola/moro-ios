//
//  ComposeAccountPickerSheet.swift
//  moro
//
//  Compact bottom sheet for picking a temporary posting account inside the composer.
//

import SwiftUI
import UIKit

struct ComposeAccountPickerSheet: View {
    let accounts: [ComposePostingAccount]
    let selectedSessionID: String?
    var headerTitle: String? = nil
    var headerIcon: String? = nil
    var headerIconColor: Color? = nil
    let onSelect: (ComposePostingAccount) -> Void

    @Environment(\.moroTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum Metrics {
        static let avatarSize: CGFloat = 40
        static let rowSpacing: CGFloat = 12
        static let headerHeight: CGFloat = 52
        static let maxCompactSheetHeight: CGFloat = 440
        static let rowHeight: CGFloat = 66
        static let verticalChromeHeight: CGFloat = 44
    }

    private var sheetDetents: Set<PresentationDetent> {
        if dynamicTypeSize.isAccessibilitySize {
            return [.medium, .large]
        }
        let headerAllowance = headerTitle == nil ? 0 : Metrics.headerHeight
        let targetHeight = headerAllowance
            + CGFloat(max(accounts.count, 1)) * Metrics.rowHeight
            + Metrics.verticalChromeHeight
        if targetHeight >= Metrics.maxCompactSheetHeight {
            return [.medium, .large]
        }
        return [.height(max(targetHeight, headerTitle == nil ? 148 : 188))]
    }

    var body: some View {
        VStack(spacing: 0) {
            if let headerTitle {
                HStack(spacing: 10) {
                    if let headerIcon {
                        Image(systemName: headerIcon)
                            .moroScaledFont(size: 16, weight: .semibold)
                            .foregroundStyle(headerIconColor ?? theme.colors.textPrimary)
                            .accessibilityHidden(true)
                    }

                    Text(headerTitle)
                        .font(theme.typography.subtitle)
                        .foregroundStyle(theme.colors.textPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .accessibilityAddTraits(.isHeader)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, theme.spacing.contentHorizontalInset)
                .padding(.top, 20)
                .padding(.bottom, 12)

                MoroDivider(height: 0.5)
            }

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(Array(accounts.enumerated()), id: \.element.id) { index, item in
                        accountRow(item)
                        if index < accounts.count - 1 {
                            MoroDivider(
                                leadingInset: theme.spacing.contentHorizontalInset + Metrics.avatarSize + Metrics.rowSpacing,
                                height: 0.5
                            )
                        }
                    }
                }
                .padding(.top, headerTitle == nil ? 20 : 0)
                .padding(.bottom, theme.spacing.m)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(theme.colors.background)
        .environment(\.animatesPostEmoji, true)
        .moroSheetSurface(detents: sheetDetents, dragIndicator: .visible, cornerRadius: 24)
        .accessibilityIdentifier("compose.accountPickerSheet")
    }

    private func accountRow(_ item: ComposePostingAccount) -> some View {
        let isSelected = item.sessionID == selectedSessionID

        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onSelect(item)
        } label: {
            HStack(spacing: Metrics.rowSpacing) {
                MoroAvatar(
                    imageURL: item.account.avatarAnimatedURL,
                    staticImageURL: item.account.avatarURL,
                    initials: item.account.displayNameInitials,
                    seed: item.account.placeholderSeed,
                    size: Metrics.avatarSize
                )
                .overlay {
                    Circle()
                        .strokeBorder(theme.colors.textPrimary.opacity(0.08), lineWidth: 0.5)
                }

                VStack(alignment: .leading, spacing: 2) {
                    AccountDisplayNameView(
                        account: item.account,
                        typography: .subtitle,
                        textColor: theme.colors.textPrimary
                    )
                    Text(item.fullHandle)
                        .font(theme.typography.caption)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isSelected {
                    Image(systemName: "checkmark")
                        .moroScaledFont(size: 14, weight: .semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, theme.spacing.contentHorizontalInset)
            .padding(.vertical, 12)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(ComposeAccountPickerRowButtonStyle(pressedBackground: theme.colors.surfaceSubtle))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(item.displayTitle), \(item.fullHandle)"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("compose.accountPicker.row.\(item.sessionID)")
    }
}

private struct ComposeAccountPickerRowButtonStyle: ButtonStyle {
    let pressedBackground: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? pressedBackground : Color.clear)
    }
}
