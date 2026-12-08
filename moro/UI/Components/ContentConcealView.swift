//
//  ContentConcealView.swift
//  moro
//
//  Content warning and concealment overlay.
//  Supports two-layer concealment: filter warnings and content warnings (CW).
//

import SwiftUI
import Combine

private struct MoroFilterContextKey: EnvironmentKey {
    static let defaultValue: ServerFilter.Context? = nil
}

extension EnvironmentValues {
    var moroFilterContext: ServerFilter.Context? {
        get { self[MoroFilterContextKey.self] }
        set { self[MoroFilterContextKey.self] = newValue }
    }
}

fileprivate enum ContentConcealMetrics {
    static let sectionSpacing: CGFloat = 10
    static let headerCornerRadius: CGFloat = 12
    static let headerHorizontalPadding: CGFloat = 12
    static let headerVerticalPadding: CGFloat = 10
    static let headerMinHeight: CGFloat = 44
    static let headerContentSpacing: CGFloat = 10
    static let capsuleHorizontalPadding: CGFloat = 12
    static let capsuleVerticalPadding: CGFloat = 6
    static let capsuleTextSize: CGFloat = 13.5
    static let capsuleInlineSpacing: CGFloat = 4
    static let filterIconSize: CGFloat = 14
    static let chevronSize: CGFloat = 11
}

final class ContentConcealViewModel: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    @Published private(set) var statusID: String
    @Published private(set) var hasContentWarning: Bool
    @Published private(set) var hasFilterWarning: Bool
    @Published private(set) var spoilerText: String?
    @Published private(set) var filterWarningText: String?
    @Published private(set) var isFilterRevealed: Bool
    /// The reader's explicit choice for the content warning; nil follows the
    /// "always expand content warnings" preference.
    @Published private(set) var contentRevealChoice: Bool?

    /// Revealed state with auto-expand off (the default reading behaviour).
    var isContentRevealed: Bool { isContentRevealed(autoExpand: false) }

    /// Content is visible once any filter warning is passed and the CW is open,
    /// either by choice or because the reader expands content warnings by default.
    /// Auto-expand never bypasses a server filter warning.
    func isContentRevealed(autoExpand: Bool) -> Bool {
        guard isFilterRevealed else { return false }
        guard hasContentWarning else { return true }
        return contentRevealChoice ?? autoExpand
    }

    init(
        statusID: String,
        hasContentWarning: Bool,
        hasFilterWarning: Bool = false,
        spoilerText: String?,
        filterWarningText: String? = nil
    ) {
        self.statusID = statusID
        self.hasContentWarning = hasContentWarning
        self.hasFilterWarning = hasFilterWarning
        self.spoilerText = spoilerText
        self.filterWarningText = filterWarningText
        self.isFilterRevealed = !hasFilterWarning
        self.contentRevealChoice = nil
    }

    func sync(
        statusID: String,
        hasContentWarning: Bool,
        hasFilterWarning: Bool,
        spoilerText: String?,
        filterWarningText: String?
    ) {
        // Different status means a new post cell context: reset conceal state.
        if self.statusID != statusID {
            self.statusID = statusID
            self.hasContentWarning = hasContentWarning
            self.hasFilterWarning = hasFilterWarning
            self.spoilerText = spoilerText
            self.filterWarningText = filterWarningText
            self.isFilterRevealed = !hasFilterWarning
            self.contentRevealChoice = nil
            return
        }

        let previousHasContentWarning = self.hasContentWarning
        let previousHasFilterWarning = self.hasFilterWarning

        self.hasContentWarning = hasContentWarning
        self.hasFilterWarning = hasFilterWarning
        self.spoilerText = spoilerText
        self.filterWarningText = filterWarningText

        // If warnings are removed, reveal content by default.
        if !hasFilterWarning {
            isFilterRevealed = true
        } else if !previousHasFilterWarning {
            // Newly applied filter warning starts concealed.
            isFilterRevealed = false
        }

        if hasContentWarning && !previousHasContentWarning {
            // Newly applied CW starts from the reader's default again.
            contentRevealChoice = nil
        }
    }

    func revealFilteredContent() {
        isFilterRevealed = true
    }

    func hideFilteredContent() {
        isFilterRevealed = false
    }

    func toggleFilterWarning() {
        isFilterRevealed.toggle()
    }

    func toggleContentWarning(autoExpand: Bool = false) {
        contentRevealChoice = !isContentRevealed(autoExpand: autoExpand)
    }
}

struct ContentConcealView<Content: View>: View {
    @ObservedObject var viewModel: ContentConcealViewModel
    var translatedSpoilerText: String? = nil
    let content: () -> Content

    @Environment(\.moroTheme) private var theme
    @Environment(\.moroMediaPrefs) private var mediaPrefs
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    private var isContentRevealed: Bool {
        viewModel.isContentRevealed(autoExpand: mediaPrefs.expandContentWarnings)
    }

    private var resolvedSpoilerTitle: String {
        if let translated = translatedSpoilerText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !translated.isEmpty {
            return translated
        }
        if let spoiler = viewModel.spoilerText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !spoiler.isEmpty {
            return spoiler
        }
        return MoroL10n.SensitiveMedia.contentWarning
    }

    var body: some View {
        Group {
            if viewModel.hasFilterWarning {
                filterWarningSection
            } else if viewModel.hasContentWarning {
                contentWarningSection
            } else {
                content()
            }
        }
    }

    @ViewBuilder
    private var filterWarningSection: some View {
        VStack(alignment: .leading, spacing: ContentConcealMetrics.sectionSpacing) {
            filterWarningBanner

            if viewModel.isFilterRevealed {
                Group {
                    if viewModel.hasContentWarning {
                        contentWarningSection
                    } else {
                        content()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .animation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.2), value: viewModel.isFilterRevealed)
    }

    @ViewBuilder
    private var filterWarningBanner: some View {
        let bannerShape = RoundedRectangle(
            cornerRadius: ContentConcealMetrics.headerCornerRadius,
            style: .continuous
        )
        let isRevealed = viewModel.isFilterRevealed
        let toggleLabel = isRevealed
            ? MoroL10n.SensitiveMedia.hideFilteredPost
            : MoroL10n.SensitiveMedia.showFilteredPost
        let titleView = HStack(spacing: 6) {
            Image(systemName: "eye.slash")
                .moroScaledFont(size: ContentConcealMetrics.filterIconSize, weight: .medium)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityHidden(true)
            Text(viewModel.filterWarningText ?? MoroL10n.SensitiveMedia.filtered)
                .font(theme.typography.caption)
                .fontWeight(.medium)
                .foregroundStyle(theme.colors.textSecondary)
                .multilineTextAlignment(.leading)
        }
        let actionButton = Button(action: toggleFilterWarning) {
            pillLabel(
                title: toggleLabel,
                chevron: nil,
                isProminent: !isRevealed
            )
        }
        .buttonStyle(MoroCapsulePressStyle())
        .accessibilityLabel(toggleLabel)
        .accessibilityValue(
            isRevealed
                ? MoroL10n.SensitiveMedia.valueRevealed
                : MoroL10n.SensitiveMedia.valueHidden
        )
        .accessibilityIdentifier("post.filterWarning.reveal")

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: ContentConcealMetrics.headerContentSpacing) {
                    titleView
                        .fixedSize(horizontal: false, vertical: true)
                    actionButton
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: ContentConcealMetrics.headerContentSpacing) {
                        titleView
                            .lineLimit(1)
                            .fixedSize()
                        Spacer(minLength: 4)
                        actionButton
                    }

                    VStack(alignment: .leading, spacing: ContentConcealMetrics.headerContentSpacing) {
                        titleView
                            .fixedSize(horizontal: false, vertical: true)
                        actionButton
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: ContentConcealMetrics.headerMinHeight, alignment: .leading)
        .padding(.horizontal, ContentConcealMetrics.headerHorizontalPadding)
        .padding(.vertical, ContentConcealMetrics.headerVerticalPadding)
        .background(bannerShape.fill(theme.colors.surfaceSubtle))
        .overlay {
            bannerShape.strokeBorder(theme.colors.borderSubtle, lineWidth: 1)
        }
        .contentShape(bannerShape)
        .onTapGesture(perform: toggleFilterWarning)
        .sensoryFeedback(.selection, trigger: isRevealed)
    }

    @ViewBuilder
    private var contentWarningSection: some View {
        let headerShape = RoundedRectangle(
            cornerRadius: ContentConcealMetrics.headerCornerRadius,
            style: .continuous
        )
        let toggleLabel = isContentRevealed ? MoroL10n.SensitiveMedia.showLess : MoroL10n.SensitiveMedia.showMore
        let toggleButton = Button(action: toggleContentWarning) {
            pillLabel(
                title: toggleLabel,
                chevron: "chevron.down",
                isRotated: isContentRevealed,
                isProminent: !isContentRevealed
            )
        }
        .buttonStyle(MoroCapsulePressStyle())
        .accessibilityLabel(toggleLabel)
        .accessibilityValue(
            isContentRevealed
                ? MoroL10n.SensitiveMedia.valueRevealed
                : MoroL10n.SensitiveMedia.valueHidden
        )
        .accessibilityIdentifier("post.contentWarning.toggle")

        VStack(alignment: .leading, spacing: ContentConcealMetrics.sectionSpacing) {
            // Whole-row interactive content-warning card: tapping either the warning title
            // or the capsule pill toggles reveal cleanly with a >= 44pt touch target, while
            // keeping the warning text and toggle button distinct for VoiceOver & UI tests.
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: ContentConcealMetrics.headerContentSpacing) {
                        spoilerTitleView
                            .fixedSize(horizontal: false, vertical: true)
                        toggleButton
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: ContentConcealMetrics.headerContentSpacing) {
                            spoilerTitleView
                                .lineLimit(1)
                                .fixedSize()
                            Spacer(minLength: 4)
                            toggleButton
                        }

                        VStack(alignment: .leading, spacing: ContentConcealMetrics.headerContentSpacing) {
                            spoilerTitleView
                                .fixedSize(horizontal: false, vertical: true)
                            toggleButton
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: ContentConcealMetrics.headerMinHeight, alignment: .leading)
            .padding(.horizontal, ContentConcealMetrics.headerHorizontalPadding)
            .padding(.vertical, ContentConcealMetrics.headerVerticalPadding)
            .background(headerShape.fill(theme.colors.surfaceSubtle))
            .overlay {
                headerShape.strokeBorder(theme.colors.borderSubtle, lineWidth: 1)
            }
            .contentShape(headerShape)
            .onTapGesture(perform: toggleContentWarning)
            .sensoryFeedback(.selection, trigger: isContentRevealed)

            // Content area - animated reveal/conceal
            if isContentRevealed {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .animation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.2), value: isContentRevealed)
    }

    private var spoilerTitleView: some View {
        Text(resolvedSpoilerTitle)
            .font(Font(theme.postUIFont(sizeAdjustment: -1, weight: .semibold)))
            .foregroundStyle(theme.colors.textPrimary)
            .multilineTextAlignment(.leading)
    }

    private func pillLabel(
        title: String,
        chevron: String?,
        isRotated: Bool = false,
        isProminent: Bool
    ) -> some View {
        HStack(spacing: ContentConcealMetrics.capsuleInlineSpacing) {
            Text(title)
                .moroScaledFont(size: ContentConcealMetrics.capsuleTextSize, weight: .semibold)
                .lineLimit(1)
                .fixedSize()
            if let chevron {
                Image(systemName: chevron)
                    .moroScaledFont(size: ContentConcealMetrics.chevronSize, weight: .semibold)
                    .rotationEffect(.degrees(isRotated ? 180 : 0))
            }
        }
        .foregroundStyle(isProminent ? theme.colors.primary500 : theme.colors.textSecondary)
        .padding(.horizontal, ContentConcealMetrics.capsuleHorizontalPadding)
        .padding(.vertical, ContentConcealMetrics.capsuleVerticalPadding)
        .background(
            Capsule()
                .fill(theme.colors.surfaceBase)
        )
        .overlay {
            Capsule()
                .strokeBorder(theme.colors.borderSubtle, lineWidth: 0.85)
        }
    }

    private func toggleFilterWarning() {
        if accessibilityReduceMotion {
            viewModel.toggleFilterWarning()
        } else {
            withAnimation(.easeInOut(duration: 0.22)) {
                viewModel.toggleFilterWarning()
            }
        }
    }

    private func toggleContentWarning() {
        if accessibilityReduceMotion {
            viewModel.toggleContentWarning(autoExpand: mediaPrefs.expandContentWarnings)
        } else {
            withAnimation(.easeInOut(duration: 0.22)) {
                viewModel.toggleContentWarning(autoExpand: mediaPrefs.expandContentWarnings)
            }
        }
    }
}
