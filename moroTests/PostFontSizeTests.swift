import SwiftUI
import UIKit
import XCTest

@testable import moro

@MainActor
final class PostFontSizeTests: XCTestCase {
    func testTitleDoesNotScaleTheAlreadyScaledBodyFloorAgain() {
        let metrics = MoroTheme(postFontSize: .maximum, dynamicTypeSize: .xxLarge).postReadingMetrics
        let traits = UITraitCollection(preferredContentSizeCategory: .extraExtraLarge)
        let title = UIFontMetrics(forTextStyle: .title3).scaledValue(
            for: metrics.displayNameBasePointSize + 5, compatibleWith: traits)
        let expected = max((title * 2).rounded() / 2, metrics.profileBodyUIFont.pointSize + 2)
        XCTAssertEqual(metrics.profileTitleUIFont.pointSize, expected)
    }

    func testNotificationProfileAndTabFontsRespectBothScales() {
        for typeSize in [DynamicTypeSize.large, .accessibility5] {
            var previous = Array(repeating: CGFloat.zero, count: 4)
            for size in MoroPostFontSize.allCases {
                let reading = MoroTheme(postFontSize: size, dynamicTypeSize: typeSize).postReadingMetrics
                let points = [reading.previewBodyUIFont, reading.profileBodyUIFont,
                              reading.profileTitleUIFont, reading.sectionTabUIFont].map(\.pointSize)
                for (value, last) in zip(points, previous) { XCTAssertGreaterThan(value, last) }
                XCTAssertLessThanOrEqual(reading.sectionTabUIFont.pointSize, 30)
                if typeSize == .large, size == .standard { XCTAssertEqual(points, [14, 15, 20, 15]) }
                if typeSize == .accessibility5 { XCTAssertGreaterThan(reading.profileBodyUIFont.pointSize, 23) }
                XCTAssertGreaterThanOrEqual(reading.profileTitleUIFont.pointSize, reading.profileBodyUIFont.pointSize + 2)
                XCTAssertLessThanOrEqual(reading.profileActionUIFont.pointSize, 26)
                if typeSize == .accessibility5 {
                    XCTAssertGreaterThan(reading.profileTitleUIFont.pointSize, reading.profileActionUIFont.pointSize)
                }
                previous = points
            }
        }
    }

    func testRetiredGlobalPreferenceIsRemovedWithoutChangingPostPreference() throws {
        let suite = "PostFontSizeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        for legacyValue in ["extraSmall", "small", "standard", "large", "extraLarge"] {
            defaults.set(legacyValue, forKey: "typographyFontScale")
            XCTAssertEqual(AppSettings(userDefaults: defaults).postFontSize, .standard)
            XCTAssertNil(defaults.object(forKey: "typographyFontScale"))
        }

        defaults.set("extraLarge", forKey: "typographyFontScale")
        defaults.set(20, forKey: "postFontSize")
        XCTAssertEqual(AppSettings(userDefaults: defaults).postFontSize, .extraLarge)
        XCTAssertEqual(defaults.integer(forKey: "postFontSize"), 20)
        XCTAssertNil(defaults.object(forKey: "typographyFontScale"))
    }

    func testEachPostPreferenceSurvivesReloadAndInvalidValuesFallBack() throws {
        let suite = "PostFontSizeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults)
        XCTAssertEqual(MoroPostFontSize.allCases.map(\.rawValue), [12, 14, 16, 18, 20, 22, 24])
        for size in MoroPostFontSize.allCases {
            settings.postFontSize = size
            XCTAssertEqual(AppSettings(userDefaults: defaults).postFontSize, size)
        }
        for invalid in [-1, 0, 10, 11, 13, 17, 26, 100] {
            defaults.set(invalid, forKey: "postFontSize")
            XCTAssertEqual(AppSettings(userDefaults: defaults).postFontSize, .standard)
        }
        defaults.set("unknown", forKey: "postFontSize")
        XCTAssertEqual(AppSettings(userDefaults: defaults).postFontSize, .standard)
    }

    func testFocusedPostUsesTwoPointDifferenceBeforeDynamicTypeAndRespectsBounds() {
        var previousAccessibleSize: CGFloat = 0
        for size in MoroPostFontSize.allCases {
            let theme = MoroTheme(postFontSize: size)
            XCTAssertEqual(theme.postUIFont().pointSize, CGFloat(size.rawValue), accuracy: 0.01)
            XCTAssertEqual(theme.postUIFont(sizeAdjustment: 2).pointSize, CGFloat(size.rawValue + 2), accuracy: 0.01)

            let accessible = MoroTheme(postFontSize: size, dynamicTypeSize: .accessibility5)
            let expected = UIFontMetrics(forTextStyle: .body).scaledFont(
                for: .systemFont(ofSize: CGFloat(size.rawValue + 2)),
                maximumPointSize: size.maximumDynamicTypePointSize + 2,
                compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
            )
            XCTAssertEqual(accessible.postUIFont(sizeAdjustment: 2).pointSize, expected.pointSize, accuracy: 0.01)
            XCTAssertGreaterThan(accessible.postUIFont().pointSize, theme.postUIFont().pointSize)
            XCTAssertGreaterThan(accessible.postUIFont().pointSize, previousAccessibleSize)
            XCTAssertGreaterThan(accessible.postUIFont(sizeAdjustment: 2).pointSize, accessible.postUIFont().pointSize)
            previousAccessibleSize = accessible.postUIFont().pointSize
        }

        // Subordinate post text (polls -3pt, quotes -2pt) and smallest Dynamic Type never drop below 11pt.
        let tinyDynamic = MoroTheme(postFontSize: .extraSmall, dynamicTypeSize: .xSmall)
        XCTAssertGreaterThanOrEqual(tinyDynamic.postUIFont().pointSize, MoroTheme.minimumPostPointSize)
        XCTAssertGreaterThanOrEqual(tinyDynamic.postUIFont(sizeAdjustment: -3).pointSize, MoroTheme.minimumPostPointSize)
        XCTAssertGreaterThanOrEqual(tinyDynamic.postUIFont(sizeAdjustment: -2).pointSize, MoroTheme.minimumPostPointSize)

        // Line spacing remains bounded at both extremes.
        let standardTheme = MoroTheme(postFontSize: .standard)
        let tinySpacing = standardTheme.postLineSpacing(base: 4, font: tinyDynamic.postUIFont())
        let giantSpacing = standardTheme.postLineSpacing(
            base: 4,
            font: MoroTheme(postFontSize: .maximum, dynamicTypeSize: .accessibility5).postUIFont()
        )
        XCTAssertGreaterThanOrEqual(tinySpacing, 2.8)
        XCTAssertLessThanOrEqual(giantSpacing, 8.01)
    }

    func testReadingPreferenceDoesNotChangeInterfaceFontSizes() {
        let small = MoroTheme(postFontSize: .extraSmall).uiKitPalette
        let largeTheme = MoroTheme(postFontSize: .maximum)
        XCTAssertFalse(small.matches(largeTheme))
        for style in [UIFont.TextStyle.body, .headline, .caption1] {
            XCTAssertEqual(small.font(forTextStyle: style).pointSize, largeTheme.uiKitPalette.font(forTextStyle: style).pointSize)
        }
    }

    func testPreviewCanUseADraftSizeWithoutChangingTheTheme() {
        let theme = MoroTheme(postFontSize: .standard)
        XCTAssertEqual(theme.postUIFont(for: .extraSmall).pointSize, 12, accuracy: 0.01)
        XCTAssertEqual(theme.postUIFont(for: .maximum).pointSize, 24, accuracy: 0.01)
        XCTAssertEqual(theme.postUIFont().pointSize, 16, accuracy: 0.01)
        let accessible = MoroTheme(postFontSize: .standard, dynamicTypeSize: .accessibility5)
        XCTAssertEqual(
            accessible.postUIFont(for: .maximum).pointSize,
            MoroTheme(postFontSize: .maximum, dynamicTypeSize: .accessibility5).postUIFont().pointSize,
            accuracy: 0.01
        )
        XCTAssertEqual(
            theme.postReadingMetrics(for: .extraSmall).displayNameUIFont.pointSize,
            13,
            accuracy: 0.01
        )
        XCTAssertEqual(
            theme.postReadingMetrics(for: .maximum).displayNameUIFont.pointSize,
            19,
            accuracy: 0.01
        )
        XCTAssertEqual(theme.postReadingMetrics.displayNameUIFont.pointSize, 15, accuracy: 0.01)
    }

    func testStructuredPostReadingMetricsPreserveStandardBaselineAndScaleHarmoniously() {
        let standard = MoroTheme(postFontSize: .standard).postReadingMetrics
        XCTAssertEqual(standard.displayNameUIFont.pointSize, 15, accuracy: 0.01)
        XCTAssertEqual(standard.handleUIFont.pointSize, 14, accuracy: 0.01)
        XCTAssertEqual(standard.contextHeaderUIFont.pointSize, 13, accuracy: 0.01)
        XCTAssertEqual(standard.quoteDisplayNameUIFont.pointSize, 13, accuracy: 0.01)
        XCTAssertEqual(standard.quoteMetaUIFont.pointSize, 13, accuracy: 0.01)
        XCTAssertEqual(standard.metadataUIFont.pointSize, 13, accuracy: 0.01)
        XCTAssertEqual(standard.timelineAvatarSize, MoroLayoutMetrics.timelineAvatarSize, accuracy: 0.01)
        XCTAssertEqual(standard.timelineAvatarContentSpacing, MoroLayoutMetrics.timelineAvatarContentSpacing, accuracy: 0.01)
        XCTAssertEqual(standard.timelineDividerInset, MoroLayoutMetrics.timelineDividerInset, accuracy: 0.01)
        XCTAssertEqual(standard.detailAvatarSize, 48, accuracy: 0.01)
        XCTAssertEqual(standard.previewAvatarSize, 40, accuracy: 0.01)
        XCTAssertEqual(standard.contextAvatarSize, 16, accuracy: 0.01)
        XCTAssertEqual(standard.quoteAvatarSize, 20, accuracy: 0.01)

        var previousName: CGFloat = 0
        var previousHandle: CGFloat = 0
        var previousDetailName: CGFloat = 0
        var previousDetailHandle: CGFloat = 0
        var previousContext: CGFloat = 0
        var previousQuoteName: CGFloat = 0
        var previousAvatar: CGFloat = 0
        var previousDetailAvatar: CGFloat = 0
        var previousDividerInset: CGFloat = 0
        var previousAXName: CGFloat = 0
        var previousAXHandle: CGFloat = 0

        for size in MoroPostFontSize.allCases {
            let theme = MoroTheme(postFontSize: size)
            let metrics = theme.postReadingMetrics
            let bodySize = theme.postUIFont().pointSize

            XCTAssertGreaterThan(metrics.displayNameUIFont.pointSize, previousName)
            XCTAssertGreaterThan(metrics.handleUIFont.pointSize, previousHandle)
            XCTAssertGreaterThan(metrics.detailDisplayNameUIFont.pointSize, previousDetailName)
            XCTAssertGreaterThan(metrics.detailHandleUIFont.pointSize, previousDetailHandle)
            XCTAssertGreaterThan(metrics.contextHeaderUIFont.pointSize, previousContext)
            XCTAssertGreaterThan(metrics.quoteDisplayNameUIFont.pointSize, previousQuoteName)
            XCTAssertGreaterThan(metrics.timelineAvatarSize, previousAvatar)
            XCTAssertGreaterThan(metrics.detailAvatarSize, previousDetailAvatar)
            XCTAssertGreaterThan(metrics.timelineDividerInset, previousDividerInset)

            // Structural hierarchy invariants at default Dynamic Type:
            // display name leads handle, handle never outweighs body text, and detail leads timeline.
            XCTAssertGreaterThan(metrics.displayNameUIFont.pointSize, metrics.handleUIFont.pointSize)
            XCTAssertLessThanOrEqual(metrics.handleUIFont.pointSize, bodySize)
            XCTAssertGreaterThan(metrics.detailDisplayNameUIFont.pointSize, metrics.detailHandleUIFont.pointSize)
            XCTAssertGreaterThan(metrics.detailDisplayNameUIFont.pointSize, metrics.displayNameUIFont.pointSize)
            XCTAssertEqual(
                metrics.timelineDividerInset,
                MoroLayoutMetrics.contentHorizontalInset + metrics.timelineAvatarSize + metrics.timelineAvatarContentSpacing,
                accuracy: 0.01
            )

            // Accessibility Dynamic Type stays strictly monotonic and subordinate to body ceiling.
            let axTheme = MoroTheme(postFontSize: size, dynamicTypeSize: .accessibility5)
            let axMetrics = axTheme.postReadingMetrics
            XCTAssertGreaterThan(axMetrics.displayNameUIFont.pointSize, previousAXName)
            XCTAssertGreaterThan(axMetrics.handleUIFont.pointSize, previousAXHandle)
            XCTAssertGreaterThan(axMetrics.displayNameUIFont.pointSize, axMetrics.handleUIFont.pointSize)
            XCTAssertLessThan(axMetrics.displayNameUIFont.pointSize, axTheme.postUIFont().pointSize)

            previousName = metrics.displayNameUIFont.pointSize
            previousHandle = metrics.handleUIFont.pointSize
            previousDetailName = metrics.detailDisplayNameUIFont.pointSize
            previousDetailHandle = metrics.detailHandleUIFont.pointSize
            previousContext = metrics.contextHeaderUIFont.pointSize
            previousQuoteName = metrics.quoteDisplayNameUIFont.pointSize
            previousAvatar = metrics.timelineAvatarSize
            previousDetailAvatar = metrics.detailAvatarSize
            previousDividerInset = metrics.timelineDividerInset
            previousAXName = axMetrics.displayNameUIFont.pointSize
            previousAXHandle = axMetrics.handleUIFont.pointSize
        }

        // Damped scaling: author chrome grows more gently than body text across the full 12pt–24pt range.
        let xs = MoroTheme(postFontSize: .extraSmall)
        let maxTheme = MoroTheme(postFontSize: .maximum)
        let bodySpan = maxTheme.postUIFont().pointSize - xs.postUIFont().pointSize
        let nameSpan = maxTheme.postReadingMetrics.displayNameUIFont.pointSize - xs.postReadingMetrics.displayNameUIFont.pointSize
        let handleSpan = maxTheme.postReadingMetrics.handleUIFont.pointSize - xs.postReadingMetrics.handleUIFont.pointSize
        XCTAssertLessThan(nameSpan, bodySpan)
        XCTAssertLessThan(handleSpan, bodySpan)

        // Smallest post size + smallest Dynamic Type still respects the 11pt readability floor.
        let tinyMetrics = MoroTheme(postFontSize: .extraSmall, dynamicTypeSize: .xSmall).postReadingMetrics
        XCTAssertGreaterThanOrEqual(tinyMetrics.displayNameUIFont.pointSize, MoroTheme.minimumPostPointSize)
        XCTAssertGreaterThanOrEqual(tinyMetrics.handleUIFont.pointSize, MoroTheme.minimumPostPointSize)
        XCTAssertGreaterThanOrEqual(tinyMetrics.contextHeaderUIFont.pointSize, MoroTheme.minimumPostPointSize)
        XCTAssertGreaterThanOrEqual(tinyMetrics.quoteDisplayNameUIFont.pointSize, MoroTheme.minimumPostPointSize)
        XCTAssertGreaterThanOrEqual(tinyMetrics.quoteMetaUIFont.pointSize, MoroTheme.minimumPostPointSize)
        XCTAssertGreaterThanOrEqual(tinyMetrics.metadataUIFont.pointSize, MoroTheme.minimumPostPointSize)
    }
}
