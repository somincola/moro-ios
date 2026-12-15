//
//  Theme.swift
//  moro
//
//  Convenience accessors for Moro design system.
//

import SwiftUI
import UIKit

enum MoroAccentStyle: String {
    case monochrome
}

enum MoroThemeColor: String, CaseIterable {
    case blue, yellow, pink, purple, orange, green, custom

    static let defaultCustomRGB: UInt32 = 0x0052A3

    var title: String {
        switch self {
        case .blue: MoroL10n.Display.blue
        case .yellow: MoroL10n.Display.yellow
        case .pink: MoroL10n.Display.pink
        case .purple: MoroL10n.Display.purple
        case .orange: MoroL10n.Display.orange
        case .green: MoroL10n.Display.green
        case .custom: MoroL10n.Display.customColor
        }
    }
}

enum MoroPostFontSize: Int, CaseIterable, Comparable, Sendable {
    case extraSmall = 12
    case small = 14
    case standard = 16
    case large = 18
    case extraLarge = 20
    case huge = 22
    case maximum = 24

    static func < (lhs: MoroPostFontSize, rhs: MoroPostFontSize) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    static let standardIndex: Int = allCases.firstIndex(of: .standard) ?? 2

    var stepIndex: Int {
        Self.allCases.firstIndex(of: self) ?? Self.standardIndex
    }

    /// Upper Dynamic Type ceiling per detent so Accessibility sizes (AX3–AX5) stay strictly
    /// monotonic across all 7 stops without exploding past usable iPhone line widths.
    var maximumDynamicTypePointSize: CGFloat {
        CGFloat(44 + stepIndex * 3)
    }

    var title: String {
        switch self {
        case .extraSmall: MoroL10n.Display.fontExtraSmall
        case .small: MoroL10n.Display.fontSmall
        case .standard: MoroL10n.Display.fontStandard
        case .large: MoroL10n.Display.fontLarge
        case .extraLarge: MoroL10n.Display.fontExtraLarge
        case .huge: MoroL10n.Display.fontHuge
        case .maximum: MoroL10n.Display.fontMaximum
        }
    }
}

struct MoroTheme {
    let colorScheme: ColorScheme
    let colorSchemeContrast: ColorSchemeContrast
    let accent: MoroAccentStyle
    let themeColor: MoroThemeColor
    let customThemeColor: UInt32
    let postFontSize: MoroPostFontSize
    let colors: MoroColors
    let spacing = MoroSpacing()
    let typography = MoroTypography()
    let icons: any MoroIconPack
    let surfaces: MoroSurfaceTokens
    let dynamicTypeSize: DynamicTypeSize

    init(
        colorScheme: ColorScheme = .light,
        accent: MoroAccentStyle = .monochrome,
        themeColor: MoroThemeColor = .blue,
        customThemeColor: UInt32 = MoroThemeColor.defaultCustomRGB,
        postFontSize: MoroPostFontSize = .standard,
        colorSchemeContrast: ColorSchemeContrast = .standard,
        dynamicTypeSize: DynamicTypeSize = .large,
        icons: any MoroIconPack = MoroSystemIconPack.shared,
        surfaces: MoroSurfaceTokens = .editorial
    ) {
        self.colorScheme = colorScheme
        self.colorSchemeContrast = colorSchemeContrast
        self.accent = accent
        self.themeColor = themeColor
        self.customThemeColor = customThemeColor
        self.postFontSize = postFontSize
        self.colors = MoroColors(
            colorScheme: colorScheme, accent: accent,
            themeColor: themeColor, customThemeColor: customThemeColor,
            colorSchemeContrast: colorSchemeContrast
        )
        self.icons = icons
        self.surfaces = surfaces
        self.dynamicTypeSize = dynamicTypeSize
    }

    /// Minimum legible point size for post text and subordinate post typography (polls, quotes, CW)
    /// even when the smallest post size is combined with small system Dynamic Type.
    static let minimumPostPointSize: CGFloat = 11

    // Post reading sizes use the body curve, including the focused post's +2pt, with readability
    // floor and accessibility ceiling guards so extreme sizes never break layouts.
    @MainActor
    func postUIFont(for size: MoroPostFontSize? = nil, sizeAdjustment: CGFloat = 0, weight: UIFont.Weight = .regular) -> UIFont {
        let resolvedSize = size ?? postFontSize
        let basePointSize = max(Self.minimumPostPointSize, CGFloat(resolvedSize.rawValue) + sizeAdjustment)
        let maxPointSize = resolvedSize.maximumDynamicTypePointSize + max(0, sizeAdjustment)
        let scaled = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: basePointSize, weight: weight),
            maximumPointSize: maxPointSize,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: dynamicTypeSize.uiContentSizeCategory)
        )
        if scaled.pointSize < Self.minimumPostPointSize {
            return .systemFont(ofSize: Self.minimumPostPointSize, weight: weight)
        }
        return scaled
    }

    /// Proportional line spacing for post text, bounded so giant Accessibility sizes never produce
    /// excessive vertical gaps while compact sizes stay cleanly legible.
    nonisolated func postLineSpacing(base: CGFloat, font: UIFont) -> CGFloat {
        let scaled = base * font.pointSize / 16
        return min(max(scaled, base * 0.72), base * 2.0)
    }

    /// Structured typographic and spatial proportions for post reading surfaces (author byline,
    /// context headers, quoted cards, detail post header, avatar/gutter rhythm, and previews).
    var postReadingMetrics: MoroPostReadingMetrics {
        postReadingMetrics(for: postFontSize)
    }

    func postReadingMetrics(for size: MoroPostFontSize) -> MoroPostReadingMetrics {
        MoroPostReadingMetrics(fontSize: size, dynamicTypeSize: dynamicTypeSize)
    }
}

/// Damped typographic and layout scale for post reading surfaces across all 7 `MoroPostFontSize`
/// stops (`12pt`–`24pt`).
///
/// Anchored to `.standard` (`16pt`) so the default appearance matches the baseline layout exactly,
/// while compact (`12pt`/`14pt`) and large (`18pt`–`24pt`) reading modes keep author display names,
/// handles, timestamps, boost/reply headers, avatars, and gutters in clean structural proportion.
/// Notifications, profile content and section selectors share these reading metrics.
/// Global navigation, settings and action controls continue to use system Dynamic Type.
struct MoroPostReadingMetrics: Equatable {
    let fontSize: MoroPostFontSize
    let dynamicTypeSize: DynamicTypeSize

    // MARK: - Base Typographic Points (at default Dynamic Type `.large`)

    var displayNameBasePointSize: CGFloat {
        switch fontSize {
        case .extraSmall: 13
        case .small: 14
        case .standard: 15
        case .large: 16
        case .extraLarge: 17
        case .huge: 18
        case .maximum: 19
        }
    }

    var handleBasePointSize: CGFloat {
        switch fontSize {
        case .extraSmall: 11.5
        case .small: 13
        case .standard: 14
        case .large: 15
        case .extraLarge: 15.5
        case .huge: 16.5
        case .maximum: 17
        }
    }

    var detailDisplayNameBasePointSize: CGFloat {
        displayNameBasePointSize + 1
    }

    var detailHandleBasePointSize: CGFloat {
        handleBasePointSize + 0.5
    }

    var contextHeaderBasePointSize: CGFloat {
        switch fontSize {
        case .extraSmall: 11
        case .small: 12
        case .standard: 13
        case .large: 13.5
        case .extraLarge: 14.5
        case .huge: 15
        case .maximum: 15.5
        }
    }

    var quoteDisplayNameBasePointSize: CGFloat {
        switch fontSize {
        case .extraSmall: 11.5
        case .small: 12.5
        case .standard: 13
        case .large: 14
        case .extraLarge: 14.5
        case .huge: 15.5
        case .maximum: 16
        }
    }

    var quoteMetaBasePointSize: CGFloat {
        switch fontSize {
        case .extraSmall: 11
        case .small: 12
        case .standard: 13
        case .large: 13.5
        case .extraLarge: 14
        case .huge: 15
        case .maximum: 15.5
        }
    }

    var metadataBasePointSize: CGFloat {
        switch fontSize {
        case .extraSmall: 11.5
        case .small: 12
        case .standard: 13
        case .large: 13.5
        case .extraLarge: 14
        case .huge: 14.5
        case .maximum: 15
        }
    }

    var secondaryActionBasePointSize: CGFloat {
        switch fontSize {
        case .extraSmall: 12
        case .small: 13
        case .standard: 14
        case .large: 14.5
        case .extraLarge: 15.5
        case .huge: 16
        case .maximum: 17
        }
    }

    // MARK: - Spatial & Avatar Proportions

    var timelineAvatarSize: CGFloat {
        switch fontSize {
        case .extraSmall: 38
        case .small: 41
        case .standard: MoroLayoutMetrics.timelineAvatarSize
        case .large: 45
        case .extraLarge: 46
        case .huge: 48
        case .maximum: 50
        }
    }

    var timelineAvatarContentSpacing: CGFloat {
        switch fontSize {
        case .extraSmall: 10
        case .small: 11
        case .standard: MoroLayoutMetrics.timelineAvatarContentSpacing
        case .large: 12
        case .extraLarge: 13
        case .huge: 13
        case .maximum: 14
        }
    }

    var timelineContentLeadingInset: CGFloat {
        timelineAvatarSize + timelineAvatarContentSpacing
    }

    var timelineDividerInset: CGFloat {
        MoroLayoutMetrics.contentHorizontalInset + timelineContentLeadingInset
    }

    var detailAvatarSize: CGFloat {
        switch fontSize {
        case .extraSmall: 42
        case .small: 45
        case .standard: 48
        case .large: 50
        case .extraLarge: 52
        case .huge: 54
        case .maximum: 56
        }
    }

    var detailAvatarContentSpacing: CGFloat {
        switch fontSize {
        case .extraSmall: 10
        case .small: 11
        case .standard: 12
        case .large: 12
        case .extraLarge: 13
        case .huge: 14
        case .maximum: 14
        }
    }

    var previewAvatarSize: CGFloat {
        switch fontSize {
        case .extraSmall: 34
        case .small: 37
        case .standard: 40
        case .large: 42
        case .extraLarge: 44
        case .huge: 46
        case .maximum: 48
        }
    }

    var contextAvatarSize: CGFloat {
        switch fontSize {
        case .extraSmall: 14
        case .small: 15
        case .standard: 16
        case .large: 17
        case .extraLarge: 18
        case .huge: 19
        case .maximum: 20
        }
    }

    var contextIconSize: CGFloat {
        switch fontSize {
        case .extraSmall: 10
        case .small: 10.5
        case .standard: 11
        case .large: 11.5
        case .extraLarge: 12
        case .huge: 12.5
        case .maximum: 13
        }
    }

    var quoteAvatarSize: CGFloat {
        switch fontSize {
        case .extraSmall: 16
        case .small: 18
        case .standard: 20
        case .large: 21
        case .extraLarge: 22
        case .huge: 23
        case .maximum: 24
        }
    }

    var bylineLineSpacing: CGFloat {
        switch fontSize {
        case .extraSmall: 1.5
        case .small, .standard, .large: 2
        case .extraLarge, .huge: 2.5
        case .maximum: 3
        }
    }

    var authorToContentSpacing: CGFloat {
        switch fontSize {
        case .extraSmall: 3
        case .small: 3.5
        case .standard: 4
        case .large: 4.5
        case .extraLarge: 5
        case .huge: 5.5
        case .maximum: 6
        }
    }

    var contextBottomSpacing: CGFloat {
        switch fontSize {
        case .extraSmall: 4
        case .small: 4.5
        case .standard: 5
        case .large: 5.5
        case .extraLarge: 6
        case .huge: 6.5
        case .maximum: 7
        }
    }

    var detailSectionSpacing: CGFloat {
        switch fontSize {
        case .extraSmall: 6
        case .small: 7
        case .standard: 8
        case .large: 9
        case .extraLarge: 10
        case .huge: 10
        case .maximum: 11
        }
    }

    var previewHeaderSpacing: CGFloat {
        switch fontSize {
        case .extraSmall: 8
        case .small: 9
        case .standard: 10
        case .large: 10.5
        case .extraLarge: 11
        case .huge: 12
        case .maximum: 12
        }
    }

    // MARK: - Scaled UIFonts (Dynamic Type aware with legibility floor & AX ceiling)

    /// Excerpts follow the reading size more closely than metadata or controls.
    var previewBodyUIFont: UIFont {
        scaledFont(baseSize: CGFloat(fontSize.rawValue) - 2, weight: .regular, textStyle: .body,
                   maximumPointSize: CGFloat(32 + fontSize.stepIndex * 3))
    }

    var profileActionUIFont: UIFont {
        scaledFont(baseSize: 15, weight: .semibold, textStyle: .subheadline, maximumPointSize: 26)
    }

    var profileTitleUIFont: UIFont {
        let title = scaledFont(baseSize: displayNameBasePointSize + 5, weight: .semibold, textStyle: .title3,
                               maximumPointSize: CGFloat(36 + fontSize.stepIndex * 2))
        return title.withSize(max(title.pointSize, profileBodyUIFont.pointSize + 2))
    }

    var profileBodyUIFont: UIFont {
        scaledFont(baseSize: CGFloat(fontSize.rawValue) - 1, weight: .regular, textStyle: .subheadline,
                   maximumPointSize: CGFloat(34 + fontSize.stepIndex * 2))
    }

    /// Leave room for three localized titles on narrow screens. The row can
    /// still wrap and the profile measures its actual height for every pinned state.
    var sectionTabUIFont: UIFont {
        scaledFont(baseSize: secondaryActionBasePointSize + 1, weight: .regular, textStyle: .subheadline,
                   maximumPointSize: CGFloat(24 + fontSize.stepIndex))
    }

    var displayNameUIFont: UIFont {
        scaledFont(
            baseSize: displayNameBasePointSize,
            weight: .semibold,
            textStyle: .subheadline,
            maximumPointSize: CGFloat(32 + fontSize.stepIndex * 2)
        )
    }

    var handleUIFont: UIFont {
        scaledFont(
            baseSize: handleBasePointSize,
            weight: .regular,
            textStyle: .subheadline,
            maximumPointSize: CGFloat(28 + fontSize.stepIndex * 2)
        )
    }

    var detailDisplayNameUIFont: UIFont {
        scaledFont(
            baseSize: detailDisplayNameBasePointSize,
            weight: .semibold,
            textStyle: .subheadline,
            maximumPointSize: CGFloat(34 + fontSize.stepIndex * 2)
        )
    }

    var detailHandleUIFont: UIFont {
        scaledFont(
            baseSize: detailHandleBasePointSize,
            weight: .regular,
            textStyle: .subheadline,
            maximumPointSize: CGFloat(29 + fontSize.stepIndex * 2)
        )
    }

    var contextHeaderUIFont: UIFont {
        scaledFont(
            baseSize: contextHeaderBasePointSize,
            weight: .regular,
            textStyle: .footnote,
            maximumPointSize: CGFloat(26 + fontSize.stepIndex * 2)
        )
    }

    var contextIconUIFont: UIFont {
        scaledFont(
            baseSize: contextIconSize,
            weight: .medium,
            textStyle: .footnote,
            minimumPointSize: 9.5,
            maximumPointSize: CGFloat(20 + fontSize.stepIndex * 2)
        )
    }

    var quoteDisplayNameUIFont: UIFont {
        scaledFont(
            baseSize: quoteDisplayNameBasePointSize,
            weight: .semibold,
            textStyle: .footnote,
            maximumPointSize: CGFloat(28 + fontSize.stepIndex * 2)
        )
    }

    var quoteMetaUIFont: UIFont {
        scaledFont(
            baseSize: quoteMetaBasePointSize,
            weight: .regular,
            textStyle: .footnote,
            maximumPointSize: CGFloat(26 + fontSize.stepIndex * 2)
        )
    }

    var metadataUIFont: UIFont {
        scaledFont(
            baseSize: metadataBasePointSize,
            weight: .regular,
            textStyle: .footnote,
            maximumPointSize: CGFloat(26 + fontSize.stepIndex * 2)
        )
    }

    var metadataMediumUIFont: UIFont {
        scaledFont(
            baseSize: metadataBasePointSize,
            weight: .medium,
            textStyle: .footnote,
            maximumPointSize: CGFloat(26 + fontSize.stepIndex * 2)
        )
    }

    var metadataSemiboldUIFont: UIFont {
        scaledFont(
            baseSize: metadataBasePointSize,
            weight: .semibold,
            textStyle: .footnote,
            maximumPointSize: CGFloat(26 + fontSize.stepIndex * 2)
        )
    }

    var secondaryActionUIFont: UIFont {
        scaledFont(
            baseSize: secondaryActionBasePointSize,
            weight: .semibold,
            textStyle: .subheadline,
            maximumPointSize: CGFloat(28 + fontSize.stepIndex * 2)
        )
    }

    // MARK: - Convenience SwiftUI Fonts

    var displayNameFont: Font { Font(displayNameUIFont) }
    var handleFont: Font { Font(handleUIFont) }
    var detailDisplayNameFont: Font { Font(detailDisplayNameUIFont) }
    var detailHandleFont: Font { Font(detailHandleUIFont) }
    var contextHeaderFont: Font { Font(contextHeaderUIFont) }
    var contextIconFont: Font { Font(contextIconUIFont) }
    var quoteDisplayNameFont: Font { Font(quoteDisplayNameUIFont) }
    var quoteMetaFont: Font { Font(quoteMetaUIFont) }
    var metadataFont: Font { Font(metadataUIFont) }
    var metadataMediumFont: Font { Font(metadataMediumUIFont) }
    var metadataSemiboldFont: Font { Font(metadataSemiboldUIFont) }
    var secondaryActionFont: Font { Font(secondaryActionUIFont) }

    private func scaledFont(
        baseSize: CGFloat,
        weight: UIFont.Weight,
        textStyle: UIFont.TextStyle,
        minimumPointSize: CGFloat = MoroTheme.minimumPostPointSize,
        maximumPointSize: CGFloat
    ) -> UIFont {
        let clampedBase = max(minimumPointSize, baseSize)
        let rawScaled: CGFloat
        if dynamicTypeSize == .large {
            rawScaled = clampedBase
        } else {
            let traits = UITraitCollection(preferredContentSizeCategory: dynamicTypeSize.uiContentSizeCategory)
            rawScaled = UIFontMetrics(forTextStyle: textStyle).scaledValue(for: clampedBase, compatibleWith: traits)
        }
        let quantized = (rawScaled * 2).rounded() / 2
        let finalSize = min(max(quantized, minimumPointSize), maximumPointSize)
        return .systemFont(ofSize: finalSize, weight: weight)
    }
}

private struct MoroThemeKey: EnvironmentKey {
    static let defaultValue = MoroTheme()
}

extension EnvironmentValues {
    var moroTheme: MoroTheme {
        get { self[MoroThemeKey.self] }
        set { self[MoroThemeKey.self] = newValue }
    }
}

extension View {
    func moroTheme(_ theme: MoroTheme) -> some View {
        environment(\.moroTheme, theme)
    }
}
