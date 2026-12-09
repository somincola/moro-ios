//
//  ComposePollEditorView.swift
//  moro
//
//  Compact, high-contrast poll editor card for ComposeView.
//

import SwiftUI
import UIKit

struct ComposePollEditorView: View {
    @Binding var options: [String]
    @Binding var allowsMultipleChoices: Bool
    @Binding var expiresIn: Int

    let maxOptions: Int
    let maxCharactersPerOption: Int
    let canAddOption: Bool
    let canRemoveOption: Bool
    let hasTooManyOptions: Bool
    let availableExpirationOptions: [PollExpirationOption]
    let onAddOption: () -> Void
    let onRemoveOption: (Int) -> Void
    let onClose: () -> Void

    @Environment(\.moroTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption) private var closeBadgeSize: CGFloat = 24
    @FocusState private var focusedOptionIndex: Int?

    private enum Metrics {
        static let cardCornerRadius: CGFloat = 14
        static let fieldCornerRadius: CGFloat = 10
        static let cardPadding: CGFloat = 12
        static let sectionSpacing: CGFloat = 10
        static let optionRowSpacing: CGFloat = 8
        static let fieldMinHeight: CGFloat = 42
        static let addButtonMinHeight: CGFloat = 36
        static let controlPillMinHeight: CGFloat = 34
        static let deleteButtonWidth: CGFloat = 32
    }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: Metrics.cardCornerRadius, style: .continuous)

        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
            headerRow
            optionRows

            if canAddOption {
                addOptionButton
            }

            Rectangle()
                .fill(theme.colors.divider)
                .frame(height: 1 / max(displayScale, 1))

            settingsBar
        }
        .padding(Metrics.cardPadding)
        .background(theme.colors.surfaceBase, in: cardShape)
        .overlay {
            cardShape.strokeBorder(cardBorderColor, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("compose.poll.card")
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "chart.bar.fill")
                .moroScaledFont(size: 12, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityHidden(true)

            Text(MoroL10n.Compose.pollTitle)
                .font(theme.typography.caption)
                .fontWeight(.semibold)
                .foregroundStyle(theme.colors.textSecondary)

            Text(verbatim: "\(options.count)/\(maxOptions)")
                .moroScaledFont(size: 11, weight: .semibold)
                .monospacedDigit()
                .foregroundStyle(hasTooManyOptions ? theme.colors.error : theme.colors.textSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(hasTooManyOptions ? theme.colors.error.opacity(0.12) : controlPillBackground)
                )
                .accessibilityIdentifier("compose.poll.optionCount")

            Spacer(minLength: 8)

            Button(action: handleClose) {
                Image(systemName: "xmark")
                    .moroScaledFont(size: 10, weight: .bold)
                    .foregroundStyle(theme.colors.textSecondary)
                    .frame(width: closeBadgeSize, height: closeBadgeSize)
                    .background(Circle().fill(controlPillBackground))
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(MoroL10n.Common.close)
            .accessibilityIdentifier("compose.poll.close")
        }
    }

    // MARK: - Option Rows

    private var optionRows: some View {
        VStack(spacing: Metrics.optionRowSpacing) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, _ in
                optionRow(at: index)
            }
        }
    }

    private func optionRow(at index: Int) -> some View {
        let trimmedCount = options.indices.contains(index)
            ? options[index].trimmingCharacters(in: .whitespacesAndNewlines).count
            : 0
        let remaining = maxCharactersPerOption - trimmedCount
        let isOverLimit = remaining < 0
        let isFocused = focusedOptionIndex == index
        let isLastOption = index >= options.count - 1
        let fieldShape = RoundedRectangle(cornerRadius: Metrics.fieldCornerRadius, style: .continuous)

        return HStack(spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: allowsMultipleChoices ? "square" : "circle")
                    .moroScaledFont(size: 14, weight: .medium)
                    .foregroundStyle(
                        isOverLimit
                            ? theme.colors.error
                            : (isFocused ? theme.colors.primary500 : theme.colors.textTertiary)
                    )
                    .accessibilityHidden(true)

                TextField(
                    "",
                    text: optionBinding(at: index),
                    prompt: Text(MoroL10n.Compose.pollOptionPlaceholder(index + 1))
                        .foregroundStyle(theme.colors.textTertiary)
                )
                .textFieldStyle(.plain)
                .font(theme.typography.body)
                .foregroundStyle(theme.colors.textPrimary)
                .tint(theme.colors.primary500)
                .focused($focusedOptionIndex, equals: index)
                .submitLabel(isLastOption ? .done : .next)
                .onSubmit {
                    if !isLastOption {
                        focusedOptionIndex = index + 1
                    } else {
                        focusedOptionIndex = nil
                    }
                }
                .accessibilityIdentifier("compose.poll.option.\(index)")

                if remaining <= 10 {
                    Text(verbatim: "\(remaining)")
                        .moroScaledFont(size: 11, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(isOverLimit ? theme.colors.error : theme.colors.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isOverLimit ? theme.colors.error.opacity(0.12) : theme.colors.surfaceBase.opacity(0.85))
                        )
                        .fixedSize()
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(minHeight: Metrics.fieldMinHeight)
            .background(fieldBackgroundColor(isFocused: isFocused), in: fieldShape)
            .overlay {
                fieldShape.strokeBorder(
                    fieldBorderColor(isFocused: isFocused, isOverLimit: isOverLimit),
                    lineWidth: (isFocused || isOverLimit) ? 1.5 : 1
                )
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)

            if canRemoveOption {
                Button {
                    handleRemoveOption(at: index)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .moroScaledFont(size: 20, weight: .regular)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, theme.colors.error)
                        .frame(width: Metrics.deleteButtonWidth, height: Metrics.fieldMinHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(MoroL10n.Common.delete)
                .accessibilityIdentifier("compose.poll.removeOption.\(index)")
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
    }

    // MARK: - Add Option

    private var addOptionButton: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.fieldCornerRadius, style: .continuous)
        return Button(action: handleAddOption) {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .moroScaledFont(size: 12, weight: .semibold)
                Text(MoroL10n.Compose.pollAddOption)
                    .font(theme.typography.caption)
                    .fontWeight(.semibold)
            }
            .foregroundStyle(theme.colors.primary500)
            .frame(maxWidth: .infinity, minHeight: Metrics.addButtonMinHeight)
            .background {
                shape.strokeBorder(
                    dashedAddBorderColor,
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("compose.poll.addOption")
    }

    // MARK: - Compact Settings Bar

    private var settingsBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                durationMenuControl(singleLine: true)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                multipleChoiceControl(singleLine: true)
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 8) {
                durationMenuControl(singleLine: false)
                multipleChoiceControl(singleLine: false)
            }
        }
    }

    private func durationMenuControl(singleLine: Bool) -> some View {
        let durationLabel = PollExpirationOption.formattedDuration(seconds: expiresIn)
        return Menu {
            Section(MoroL10n.Compose.pollDuration) {
                ForEach(availableExpirationOptions, id: \.self) { option in
                    Button {
                        expiresIn = option.seconds
                    } label: {
                        if expiresIn == option.seconds {
                            Label(option.displayName, systemImage: "checkmark")
                        } else {
                            Text(option.displayName)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .moroScaledFont(size: 12, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)

                Text(durationLabel)
                    .font(theme.typography.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(singleLine ? 1 : 2)

                Image(systemName: "chevron.up.chevron.down")
                    .moroScaledFont(size: 9, weight: .semibold)
                    .foregroundStyle(theme.colors.textTertiary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .frame(minHeight: Metrics.controlPillMinHeight)
            .background(Capsule(style: .continuous).fill(controlPillBackground))
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(controlPillBorderColor, lineWidth: 1)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .disabled(availableExpirationOptions.isEmpty)
        .accessibilityLabel("\(MoroL10n.Compose.pollDuration), \(durationLabel)")
        .accessibilityIdentifier("compose.poll.duration")
    }

    private func multipleChoiceControl(singleLine: Bool) -> some View {
        let isSelected = allowsMultipleChoices
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(reduceMotion ? nil : AnimationTokens.easing.springSoft) {
                allowsMultipleChoices.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .moroScaledFont(size: 13, weight: .semibold)
                    .foregroundStyle(isSelected ? theme.colors.themeTint : theme.colors.textSecondary)

                Text(MoroL10n.Compose.pollAllowMultiple)
                    .font(theme.typography.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(isSelected ? theme.colors.themeTint : theme.colors.textPrimary)
                    .lineLimit(singleLine ? 1 : 2)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .frame(minHeight: Metrics.controlPillMinHeight)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? theme.colors.themeTint.opacity(0.12) : controlPillBackground)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isSelected ? theme.colors.themeTint.opacity(0.32) : controlPillBorderColor,
                        lineWidth: 1
                    )
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("compose.poll.allowMultiple")
    }

    // MARK: - Actions & Bindings

    private func optionBinding(at index: Int) -> Binding<String> {
        Binding(
            get: {
                options.indices.contains(index) ? options[index] : ""
            },
            set: { newValue in
                guard options.indices.contains(index) else { return }
                options[index] = newValue
            }
        )
    }

    private func handleAddOption() {
        guard canAddOption else { return }
        let newIndex = options.count
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(reduceMotion ? nil : AnimationTokens.easing.springSoft) {
            onAddOption()
        }
        DispatchQueue.main.async {
            focusedOptionIndex = newIndex
        }
    }

    private func handleRemoveOption(at index: Int) {
        if let focused = focusedOptionIndex {
            if focused == index {
                focusedOptionIndex = nil
            } else if focused > index {
                focusedOptionIndex = focused - 1
            }
        }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(reduceMotion ? nil : AnimationTokens.easing.springSoft) {
            onRemoveOption(index)
        }
    }

    private func handleClose() {
        focusedOptionIndex = nil
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(reduceMotion ? nil : AnimationTokens.easing.springSoft) {
            onClose()
        }
    }

    // MARK: - Colors

    private var cardBorderColor: Color {
        if colorSchemeContrast == .increased {
            return theme.colors.textPrimary.opacity(0.32)
        }
        return colorScheme == .dark
            ? theme.colors.borderSubtle
            : theme.colors.textPrimary.opacity(0.09)
    }

    private func fieldBackgroundColor(isFocused: Bool) -> Color {
        if colorScheme == .dark {
            return isFocused ? theme.colors.surfaceBase : Color.white.opacity(0.065)
        }
        return isFocused ? theme.colors.surfaceBase : theme.colors.groupedBackground
    }

    private func fieldBorderColor(isFocused: Bool, isOverLimit: Bool) -> Color {
        if isOverLimit {
            return theme.colors.error
        }
        if isFocused {
            return theme.colors.primary500
        }
        if colorSchemeContrast == .increased {
            return theme.colors.textPrimary.opacity(0.38)
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.14)
            : theme.colors.textPrimary.opacity(0.14)
    }

    private var dashedAddBorderColor: Color {
        if colorSchemeContrast == .increased {
            return theme.colors.textPrimary.opacity(0.45)
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.20)
            : theme.colors.textPrimary.opacity(0.20)
    }

    private var controlPillBackground: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.07)
            : theme.colors.groupedBackground
    }

    private var controlPillBorderColor: Color {
        if colorSchemeContrast == .increased {
            return theme.colors.textPrimary.opacity(0.32)
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.12)
            : theme.colors.textPrimary.opacity(0.09)
    }
}
