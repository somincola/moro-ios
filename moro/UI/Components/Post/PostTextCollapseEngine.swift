//
//  PostTextCollapseEngine.swift
//  moro
//
//  Pure line-count measurement, code-block-aware collapsed preview preparation,
//  and floating collapse-pill viewport visibility policy for long posts.
//

import CoreGraphics
import Foundation
import UIKit

/// Tuned thresholds for long-post text collapse and the hybrid floating collapse pill.
nonisolated enum PostTextCollapseMetrics {
    /// Maximum visible text lines when a long post is collapsed.
    static let collapsedLineLimit: Int = 5
    /// Minimum expanded text height as a fraction of usable viewport height before
    /// upgrading to the floating bottom collapse pill (posts > ~1 screen).
    static let floatingMinHeightRatio: CGFloat = 0.92
    /// Buffer above the top ~5 lines when reverse-scrolling: once only the first ~5 lines
    /// of an expanded post remain peeking above the bottom bar, hide the floating pill.
    static let floatingTopRevealBuffer: CGFloat = 24
    /// Clearance from the bottom viewport edge: once the end of the body text (where
    /// media attachments and the inline collapse button begin) enters the viewport, hide
    /// the floating pill so it hands off cleanly without covering media.
    static let floatingBottomClearance: CGFloat = 16
    /// Distance past `visibleTop` beyond which collapsing scrolls the post's top back into view.
    static let scrollBackTopTolerance: CGFloat = 8
    /// Fallback text column width used before the enclosing container reports its first geometry.
    static let fallbackTextColumnWidth: CGFloat = 310
}

/// Pure, unit-testable policy governing collapse eligibility, floating pill selection,
/// and scroll-back-to-top anchor behavior.
nonisolated enum PostTextCollapsePolicy {
    struct ViewportMetrics: Equatable, Sendable {
        let visibleTop: CGFloat
        let visibleBottom: CGFloat

        var usableHeight: CGFloat {
            max(0, visibleBottom - visibleTop)
        }
    }

    struct ExpandedTextEntry: Equatable, Sendable {
        let rowID: String
        let textMinY: CGFloat
        let textMaxY: CGFloat
        let fiveLinesHeight: CGFloat

        var textHeight: CGFloat {
            max(0, textMaxY - textMinY)
        }
    }

    /// Posts in focused detail view, quoted compose context, or with an explicit Content Warning
    /// (which already provides its own collapsible card) never double-collapse body text.
    static func isEligible(
        isFocused: Bool,
        isQuoted: Bool,
        hasContentWarning: Bool
    ) -> Bool {
        !isFocused && !isQuoted && !hasContentWarning
    }

    /// Approximate height of `collapsedLineLimit` lines for a given font and line spacing.
    static func fiveLinesHeight(lineHeight: CGFloat, lineSpacing: CGFloat) -> CGFloat {
        let lines = CGFloat(PostTextCollapseMetrics.collapsedLineLimit)
        return max(0, lines * lineHeight + max(0, lines - 1) * lineSpacing)
    }

    /// Returns whether the floating bottom collapse pill should appear for `entry` in `viewport`.
    static func shouldShowFloatingCollapse(
        for entry: ExpandedTextEntry,
        in viewport: ViewportMetrics
    ) -> Bool {
        let usableHeight = viewport.usableHeight
        guard usableHeight > 120 else { return false }

        // Only posts whose expanded text exceeds roughly one screen get the floating pill;
        // shorter expanded posts rely cleanly on the inline collapse button at the end of text.
        guard entry.textHeight > usableHeight * PostTextCollapseMetrics.floatingMinHeightRatio else {
            return false
        }

        // Must intersect the visible scroll viewport.
        guard entry.textMinY < viewport.visibleBottom, entry.textMaxY > viewport.visibleTop else {
            return false
        }

        // Hide when reverse-scrolled so only roughly the top 5 lines peek above the bottom bar.
        let visibleDistanceFromTextTop = viewport.visibleBottom - entry.textMinY
        guard visibleDistanceFromTextTop > entry.fiveLinesHeight + PostTextCollapseMetrics.floatingTopRevealBuffer else {
            return false
        }

        // Hide once the end of body text (media area & inline collapse button) enters the viewport.
        guard entry.textMaxY > viewport.visibleBottom - PostTextCollapseMetrics.floatingBottomClearance else {
            return false
        }

        return true
    }

    /// Picks the best qualifying expanded post to bind to the floating collapse pill
    /// (the one occupying the largest vertical slice of the visible viewport).
    static func selectFloatingTarget(
        entries: [ExpandedTextEntry],
        viewport: ViewportMetrics
    ) -> String? {
        var bestID: String?
        var bestIntersection: CGFloat = -1
        var bestMinY: CGFloat = .greatestFiniteMagnitude

        for entry in entries {
            guard shouldShowFloatingCollapse(for: entry, in: viewport) else { continue }
            let intersection = min(entry.textMaxY, viewport.visibleBottom)
                - max(entry.textMinY, viewport.visibleTop)
            let isBetter: Bool
            if abs(intersection - bestIntersection) > 1 {
                isBetter = intersection > bestIntersection
            } else if abs(entry.textMinY - bestMinY) > 1 {
                isBetter = entry.textMinY < bestMinY
            } else {
                isBetter = bestID.map { entry.rowID < $0 } ?? true
            }
            if isBetter {
                bestID = entry.rowID
                bestIntersection = intersection
                bestMinY = entry.textMinY
            }
        }

        return bestID
    }

    /// When collapsing a post whose top (either its outer author header or its body text)
    /// has already scrolled above or behind the visible top chrome, scroll the row back
    /// cleanly below the chrome so the reader never loses context.
    static func shouldScrollRowBackToTop(
        entry: ExpandedTextEntry?,
        viewport: ViewportMetrics,
        rowGlobalMinY: CGFloat? = nil
    ) -> Bool {
        let effectiveMinY: CGFloat
        switch (entry?.textMinY, rowGlobalMinY) {
        case (let textY?, let rowY?):
            effectiveMinY = min(textY, rowY)
        case (let textY?, nil):
            effectiveMinY = textY
        case (nil, let rowY?):
            effectiveMinY = rowY
        case (nil, nil):
            return false
        }
        return effectiveMinY < viewport.visibleTop - PostTextCollapseMetrics.scrollBackTopTolerance
    }

    /// Computes the exact target `UIScrollView.contentOffset.y` that aligns a post row's top
    /// (`rowGlobalMinY` in window coordinates) flush with `visibleTop` (window Y directly below
    /// any floating Home header or Profile nav bar + sticky tab bar + optional featured tags).
    static func targetScrollOffsetY(
        currentOffsetY: CGFloat,
        rowGlobalMinY: CGFloat,
        visibleTop: CGFloat,
        minOffsetY: CGFloat,
        maxOffsetY: CGFloat
    ) -> CGFloat {
        let deltaY = rowGlobalMinY - visibleTop
        let rawTarget = currentOffsetY + deltaY
        let clampedMax = max(minOffsetY, maxOffsetY)
        return min(max(rawTarget, minOffsetY), clampedMax)
    }
}

/// Measurement output deciding whether a post body needs 5-line collapse and providing
/// trimmed preview elements sized so an inline `… Show more` action sits cleanly on line 5.
nonisolated struct PostTextCollapseMeasurement: Equatable {
    let needsCollapse: Bool
    let collapsedElements: [ContentElement]
    /// Line limit applied to inline text blocks when collapsed (`PostTextCollapseMetrics.collapsedLineLimit`).
    let collapsedLineLimit: Int
    /// Optional line limit for a visible code block inside the collapsed preview.
    let collapsedCodeBlockLineLimit: Int?
    /// `true` when `… Show more` should render inline right after the truncated text;
    /// `false` when the collapsed preview ends with a `.codeBlock` (so the toggle sits below it).
    let placesToggleInline: Bool

    static func full(_ elements: [ContentElement]) -> PostTextCollapseMeasurement {
        PostTextCollapseMeasurement(
            needsCollapse: false,
            collapsedElements: elements,
            collapsedLineLimit: PostTextCollapseMetrics.collapsedLineLimit,
            collapsedCodeBlockLineLimit: nil,
            placesToggleInline: true
        )
    }
}

/// Fast, cached TextKit line-count evaluator for `ContentElement` arrays.
/// Keeps 120Hz timeline scrolling free of double SwiftUI text probes and 1-frame layout flashes.
final class PostTextCollapseMeasurer: @unchecked Sendable {
    static let shared = PostTextCollapseMeasurer()

    private nonisolated final class CacheEntry: NSObject {
        let measurement: PostTextCollapseMeasurement
        init(_ measurement: PostTextCollapseMeasurement) {
            self.measurement = measurement
        }
        deinit {}
    }

    private let cache: NSCache<NSString, CacheEntry> = {
        let cache = NSCache<NSString, CacheEntry>()
        cache.countLimit = 512
        return cache
    }()

    nonisolated deinit {}

    func clearCache() {
        cache.removeAllObjects()
    }

    /// Full-content cache fingerprint for post HTML: hashes the entire HTML string alongside
    /// `rowID` and UTF-16 length so equal-length edits anywhere in the body never collide.
    static func fastContentKey(rowID: String, html: String) -> String {
        let count = html.utf16.count
        guard count > 0 else { return "\(rowID):0" }
        var hasher = Hasher()
        hasher.combine(html)
        return "\(rowID):\(count):\(hasher.finalize())"
    }

    /// Strips trailing line breaks and whitespace-only text runs so an inline trailing action
    /// (`Show less`) stays attached to the final sentence rather than dropping onto a blank line.
    static func trimTrailingLineBreaks(_ elements: [ContentElement]) -> [ContentElement] {
        var result = elements
        while let last = result.last {
            switch last {
            case .lineBreak:
                result.removeLast()
            case .text(let s):
                let trimmed = trimTrailingNewlinesAndSpaces(s)
                if trimmed.isEmpty {
                    result.removeLast()
                } else {
                    if trimmed != s {
                        result[result.count - 1] = .text(trimmed)
                    }
                    return result
                }
            default:
                return result
            }
        }
        return result
    }

    private static func trimTrailingNewlinesAndSpaces(_ string: String) -> String {
        var end = string.endIndex
        while end > string.startIndex {
            let prev = string.index(before: end)
            let ch = string[prev]
            if ch == "\n" || ch == "\r" || ch == " " || ch == "\t" {
                end = prev
            } else {
                break
            }
        }
        return String(string[..<end])
    }

    func measure(
        elements: [ContentElement],
        contentKey: String,
        width: CGFloat,
        font: UIFont,
        lineSpacing: CGFloat,
        emojiSize: CGFloat,
        maxLines: Int = PostTextCollapseMetrics.collapsedLineLimit,
        showMoreLabel: String = ""
    ) -> PostTextCollapseMeasurement {
        guard !elements.isEmpty, width > 20, maxLines > 0 else {
            return .full(elements)
        }

        let hasCodeBlock = elements.contains {
            if case .codeBlock = $0 { return true }
            return false
        }

        // O(1) fast path for short single-paragraph posts that mathematically cannot exceed `maxLines`.
        if !hasCodeBlock {
            var lineBreaks = 0
            var utf16Count = 0
            for element in elements {
                switch element {
                case .lineBreak:
                    lineBreaks += 1
                case .text(let s), .link(let s, _), .mention(let s, _), .hashtag(let s, _), .inlineCode(let s):
                    utf16Count += s.utf16.count
                case .emoji:
                    utf16Count += 2
                case .codeBlock:
                    break
                }
            }
            let conservativeCharsPerLine = max(1, Int(floor(width / max(font.pointSize, 1))))
            if lineBreaks == 0 && utf16Count <= conservativeCharsPerLine * max(1, maxLines - 2) {
                return .full(elements)
            }
        }

        let quantizedWidth = Int((width / 4).rounded() * 4)
        let fontKey = Int((font.pointSize * 10).rounded())
        let spacingKey = Int((lineSpacing * 10).rounded())
        let cacheKey = "\(contentKey)|w\(quantizedWidth)|f\(fontKey)|s\(spacingKey)|l\(maxLines)|m\(showMoreLabel)" as NSString

        if let cached = cache.object(forKey: cacheKey) {
            return cached.measurement
        }

        let computed: PostTextCollapseMeasurement
        if hasCodeBlock {
            computed = measureWithCodeBlocks(
                elements: elements,
                width: width,
                font: font,
                lineSpacing: lineSpacing,
                emojiSize: emojiSize,
                maxLines: maxLines,
                showMoreLabel: showMoreLabel
            )
        } else {
            computed = measureInlineOnly(
                elements: elements,
                width: width,
                font: font,
                lineSpacing: lineSpacing,
                emojiSize: emojiSize,
                maxLines: maxLines,
                showMoreLabel: showMoreLabel
            )
        }

        cache.setObject(CacheEntry(computed), forKey: cacheKey)
        return computed
    }

    // MARK: - Inline-Only Measurement

    private func reservedSuffixWidth(font: UIFont, showMoreLabel: String) -> CGFloat {
        let mediumFont = UIFont.systemFont(ofSize: font.pointSize, weight: .medium)
        let suffixText = showMoreLabel.isEmpty ? "…" : "…\u{00A0}\(showMoreLabel)"
        let measuredSuffixWidth = ceil((suffixText as NSString).size(withAttributes: [.font: mediumFont]).width)
        // Extra safety buffer absorbs minor CoreText/SwiftUI vs UIKit TextKit tracking variance
        // so `… Show more` stays on the final line instead of wrapping onto line `maxLines + 1`.
        return measuredSuffixWidth + 16
    }

    private func measureInlineOnly(
        elements: [ContentElement],
        width: CGFloat,
        font: UIFont,
        lineSpacing: CGFloat,
        emojiSize: CGFloat,
        maxLines: Int,
        showMoreLabel: String
    ) -> PostTextCollapseMeasurement {
        // Under giant Accessibility font sizes or very narrow columns, `… Show more` alone can
        // consume >= 72% of the line width; fall back to a dedicated toggle below the 5-line clamp
        // instead of wiping out the final line's text.
        if reservedSuffixWidth(font: font, showMoreLabel: showMoreLabel) >= width * 0.72 {
            let built = buildAttributedMeasurement(
                elements: elements,
                font: font,
                lineSpacing: lineSpacing,
                emojiSize: emojiSize
            )
            let inspection = inspectLines(
                attributedString: built.attributed,
                width: width,
                stopAfterLines: maxLines + 1
            )
            guard inspection.lineCount > maxLines else {
                return .full(elements)
            }
            return PostTextCollapseMeasurement(
                needsCollapse: true,
                collapsedElements: elements,
                collapsedLineLimit: maxLines,
                collapsedCodeBlockLineLimit: nil,
                placesToggleInline: false
            )
        }

        guard let truncated = truncateInlineElementsToFit(
            elements: elements,
            width: width,
            font: font,
            lineSpacing: lineSpacing,
            emojiSize: emojiSize,
            maxLines: maxLines,
            showMoreLabel: showMoreLabel,
            forceTruncate: false
        ) else {
            return .full(elements)
        }

        // If rolling back an indivisible leading hashtag/mention/emoji left no inline preview,
        // keep the original elements with a strict line clamp and a standalone toggle below so
        // the user still sees content, keeps full tap targets, and can expand.
        if truncated.isEmpty {
            return PostTextCollapseMeasurement(
                needsCollapse: true,
                collapsedElements: elements,
                collapsedLineLimit: maxLines,
                collapsedCodeBlockLineLimit: nil,
                placesToggleInline: false
            )
        }

        return PostTextCollapseMeasurement(
            needsCollapse: true,
            collapsedElements: truncated,
            collapsedLineLimit: maxLines,
            collapsedCodeBlockLineLimit: nil,
            placesToggleInline: true
        )
    }

    /// Returns a trimmed prefix of `elements` sized so that appending `"…\u{00A0}\(showMoreLabel)"`
    /// lands inline on (or before) `maxLines`. Returns `nil` when `elements` already fit within
    /// `maxLines` and `forceTruncate == false`.
    private func truncateInlineElementsToFit(
        elements: [ContentElement],
        width: CGFloat,
        font: UIFont,
        lineSpacing: CGFloat,
        emojiSize: CGFloat,
        maxLines: Int,
        showMoreLabel: String,
        forceTruncate: Bool
    ) -> [ContentElement]? {
        let built = buildAttributedMeasurement(
            elements: elements,
            font: font,
            lineSpacing: lineSpacing,
            emojiSize: emojiSize
        )
        let layoutPass = inspectLinesWithLayout(
            attributedString: built.attributed,
            width: width,
            stopAfterLines: maxLines + 1
        )
        let inspection = layoutPass.inspection

        guard forceTruncate || inspection.lineCount > maxLines else {
            return nil
        }

        let fullString = built.attributed.string as NSString
        guard fullString.length > 0 else { return [] }

        let mediumFont = UIFont.systemFont(ofSize: font.pointSize, weight: .medium)
        let suffixText = showMoreLabel.isEmpty ? "…" : "…\u{00A0}\(showMoreLabel)"
        let measuredSuffixWidth = ceil((suffixText as NSString).size(withAttributes: [.font: mediumFont]).width)
        // Extra safety buffer absorbs minor CoreText/SwiftUI vs UIKit TextKit tracking variance
        // so `… Show more` stays on the final line instead of wrapping onto line `maxLines + 1`.
        let reservedSuffixWidth = measuredSuffixWidth + 16

        // Pick the last non-blank line among the kept lines (e.g. line 4 if line 5 is an empty paragraph gap).
        let targetLine = inspection.keptLines.reversed().first { line in
            guard NSMaxRange(line.charRange) <= fullString.length else { return false }
            let text = fullString.substring(with: line.charRange)
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        guard let targetLine else {
            return []
        }

        var cutUTF16: Int
        if targetLine.usedWidth + reservedSuffixWidth <= width {
            cutUTF16 = trimTrailingWhitespaceUTF16(
                in: fullString,
                end: NSMaxRange(targetLine.charRange),
                floor: targetLine.charRange.location
            )
        } else {
            let allowedWidth = max(0, width - reservedSuffixWidth)
            // Reuse the layout pass already computed by `inspectLinesWithLayout` instead of
            // building and laying out a second identical TextKit stack.
            let rawCut = characterCutOffset(
                in: fullString,
                layoutManager: layoutPass.layoutManager,
                container: layoutPass.container,
                targetLine: targetLine,
                maxX: allowedWidth
            )
            let wordSafeCut = snapBackMidASCIIWord(
                in: fullString,
                offset: rawCut,
                lineStart: targetLine.charRange.location
            )
            cutUTF16 = trimTrailingWhitespaceUTF16(
                in: fullString,
                end: wordSafeCut,
                floor: 0
            )
        }

        // Verify the trimmed elements + inline `… Show more` suffix fit within `maxLines`
        // under a slightly tighter width to guarantee SwiftUI `Text` never wraps the toggle onto line 6.
        let verifyWidth = max(80, width - 6)
        var candidate = trimElements(elements, upToUTF16: cutUTF16, elementRanges: built.elementRanges)

        // Reuse one TextKit stack across verification passes so retries allocate no extra layout managers.
        let verifyStorage = NSTextStorage()
        let verifyLayoutManager = NSLayoutManager()
        let verifyContainer = NSTextContainer(size: CGSize(width: verifyWidth, height: .greatestFiniteMagnitude))
        verifyContainer.lineFragmentPadding = 0
        verifyContainer.maximumNumberOfLines = maxLines + 1
        verifyLayoutManager.addTextContainer(verifyContainer)
        verifyStorage.addLayoutManager(verifyLayoutManager)

        for _ in 0..<10 {
            let checkAttributed = buildAttributedWithInlineSuffix(
                elements: candidate,
                font: font,
                mediumFont: mediumFont,
                lineSpacing: lineSpacing,
                emojiSize: emojiSize,
                showMoreLabel: showMoreLabel
            )
            verifyStorage.setAttributedString(checkAttributed)
            let checkLineCount = countLines(
                using: verifyLayoutManager,
                container: verifyContainer,
                stopAfterLines: maxLines + 1
            )
            if checkLineCount <= maxLines {
                return candidate
            }
            guard cutUTF16 > 0 else { break }
            let stepBackTarget = max(0, cutUTF16 - 3)
            cutUTF16 = safeComposedCutOffset(in: fullString, target: stepBackTarget)
            cutUTF16 = trimTrailingWhitespaceUTF16(in: fullString, end: cutUTF16, floor: 0)
            candidate = trimElements(elements, upToUTF16: cutUTF16, elementRanges: built.elementRanges)
        }

        return candidate
    }

    // MARK: - Mixed Text + CodeBlock Measurement

    private enum MixedBlock {
        case inline([ContentElement])
        case code(String)
    }

    private func measureWithCodeBlocks(
        elements: [ContentElement],
        width: CGFloat,
        font: UIFont,
        lineSpacing: CGFloat,
        emojiSize: CGFloat,
        maxLines: Int,
        showMoreLabel: String
    ) -> PostTextCollapseMeasurement {
        var blocks: [MixedBlock] = []
        var buffer: [ContentElement] = []
        for element in elements {
            if case .codeBlock(let code) = element {
                if !buffer.isEmpty {
                    blocks.append(.inline(buffer))
                    buffer.removeAll(keepingCapacity: true)
                }
                blocks.append(.code(code))
            } else {
                buffer.append(element)
            }
        }
        if !buffer.isEmpty {
            blocks.append(.inline(buffer))
        }

        var remainingLines = maxLines
        var keptElements: [ContentElement] = []
        var truncated = false
        var codeBlockLineLimit: Int? = nil

        for (index, block) in blocks.enumerated() {
            let hasMoreBlocks = index + 1 < blocks.count
            switch block {
            case .inline(let inlineElements):
                guard remainingLines > 0 else {
                    truncated = true
                    break
                }
                let built = buildAttributedMeasurement(
                    elements: inlineElements,
                    font: font,
                    lineSpacing: lineSpacing,
                    emojiSize: emojiSize
                )
                let layout = inspectLines(
                    attributedString: built.attributed,
                    width: width,
                    stopAfterLines: remainingLines + 1
                )
                if layout.lineCount > remainingLines {
                    if let trimmedInline = truncateInlineElementsToFit(
                        elements: inlineElements,
                        width: width,
                        font: font,
                        lineSpacing: lineSpacing,
                        emojiSize: emojiSize,
                        maxLines: remainingLines,
                        showMoreLabel: showMoreLabel,
                        forceTruncate: true
                    ) {
                        keptElements.append(contentsOf: trimmedInline)
                    }
                    truncated = true
                    remainingLines = 0
                } else if hasMoreBlocks && remainingLines - layout.lineCount == 0 {
                    if let trimmedInline = truncateInlineElementsToFit(
                        elements: inlineElements,
                        width: width,
                        font: font,
                        lineSpacing: lineSpacing,
                        emojiSize: emojiSize,
                        maxLines: remainingLines,
                        showMoreLabel: showMoreLabel,
                        forceTruncate: true
                    ) {
                        keptElements.append(contentsOf: trimmedInline)
                    }
                    truncated = true
                    remainingLines = 0
                } else {
                    keptElements.append(contentsOf: inlineElements)
                    remainingLines = max(0, remainingLines - layout.lineCount)
                }

            case .code(let code):
                // Code blocks have vertical padding + border (~1 visual line overhead).
                let rawCodeLines = max(1, code.split(separator: "\n", omittingEmptySubsequences: false).count)
                let codeVisualLines = rawCodeLines + 1
                if remainingLines <= 1 {
                    // Not enough room for a readable code box inside the remaining budget.
                    truncated = true
                    if !keptElements.isEmpty {
                        keptElements = Self.trimTrailingLineBreaks(keptElements)
                    }
                } else if codeVisualLines > remainingLines || (hasMoreBlocks && (remainingLines - codeVisualLines) == 0) {
                    let allowedCodeLines = max(1, remainingLines - 1)
                    let clampedCode = clampCodeLines(code, maxLines: allowedCodeLines)
                    keptElements.append(.codeBlock(clampedCode))
                    codeBlockLineLimit = allowedCodeLines
                    truncated = true
                    remainingLines = 0
                } else {
                    keptElements.append(.codeBlock(code))
                    remainingLines = max(0, remainingLines - codeVisualLines)
                }
            }

            if truncated {
                break
            }
        }

        guard truncated else {
            return .full(elements)
        }

        // If trimming left no kept preview (e.g. a leading code block or giant indivisible
        // hashtag/mention), fall back to a clamped standalone preview with a below-body toggle.
        if keptElements.isEmpty {
            if case .code(let firstCode) = blocks.first {
                let allowed = max(1, maxLines - 1)
                return PostTextCollapseMeasurement(
                    needsCollapse: true,
                    collapsedElements: [.codeBlock(clampCodeLines(firstCode, maxLines: allowed))],
                    collapsedLineLimit: maxLines,
                    collapsedCodeBlockLineLimit: allowed,
                    placesToggleInline: false
                )
            }
            return PostTextCollapseMeasurement(
                needsCollapse: true,
                collapsedElements: elements,
                collapsedLineLimit: maxLines,
                collapsedCodeBlockLineLimit: nil,
                placesToggleInline: false
            )
        }

        let endsWithCodeBlock: Bool
        if case .codeBlock = keptElements.last {
            endsWithCodeBlock = true
        } else {
            endsWithCodeBlock = false
        }

        return PostTextCollapseMeasurement(
            needsCollapse: true,
            collapsedElements: keptElements,
            collapsedLineLimit: maxLines,
            collapsedCodeBlockLineLimit: codeBlockLineLimit,
            placesToggleInline: !endsWithCodeBlock
        )
    }

    private func clampCodeLines(_ code: String, maxLines: Int) -> String {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > maxLines else { return code }
        return lines.prefix(maxLines).joined(separator: "\n")
    }

    // MARK: - TextKit Line Inspection

    private struct BuiltMeasurement {
        let attributed: NSAttributedString
        let elementRanges: [(index: Int, range: NSRange)]
    }

    private struct VisualLineInfo {
        let charRange: NSRange
        let glyphRange: NSRange
        let rect: CGRect
        let usedWidth: CGFloat
    }

    private struct LineInspection {
        let lineCount: Int
        let keptLines: [VisualLineInfo]
    }

    private func buildAttributedMeasurement(
        elements: [ContentElement],
        font: UIFont,
        lineSpacing: CGFloat,
        emojiSize: CGFloat
    ) -> BuiltMeasurement {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph,
        ]
        let codeFont = UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
        let codeAttributes: [NSAttributedString.Key: Any] = [
            .font: codeFont,
            .paragraphStyle: paragraph,
        ]

        let result = NSMutableAttributedString()
        var ranges: [(index: Int, range: NSRange)] = []
        ranges.reserveCapacity(elements.count)

        for (index, element) in elements.enumerated() {
            let start = result.length
            switch element {
            case .text(let s), .link(let s, _), .mention(let s, _), .hashtag(let s, _):
                result.append(NSAttributedString(string: s, attributes: baseAttributes))
            case .inlineCode(let code):
                result.append(NSAttributedString(string: code, attributes: codeAttributes))
            case .emoji:
                if elements.emojiNeedsSpace(before: index) {
                    result.append(NSAttributedString(string: " ", attributes: baseAttributes))
                }
                let attachment = NSTextAttachment()
                attachment.bounds = CGRect(x: 0, y: 0, width: emojiSize, height: emojiSize)
                let attachStr = NSMutableAttributedString(attachment: attachment)
                attachStr.addAttributes(baseAttributes, range: NSRange(location: 0, length: attachStr.length))
                result.append(attachStr)
                if elements.emojiNeedsSpace(after: index) {
                    result.append(NSAttributedString(string: " ", attributes: baseAttributes))
                }
            case .lineBreak:
                result.append(NSAttributedString(string: "\n", attributes: baseAttributes))
            case .codeBlock(let code):
                result.append(NSAttributedString(string: code, attributes: codeAttributes))
            }
            ranges.append((index: index, range: NSRange(location: start, length: result.length - start)))
        }

        return BuiltMeasurement(attributed: result, elementRanges: ranges)
    }

    private func buildAttributedWithInlineSuffix(
        elements: [ContentElement],
        font: UIFont,
        mediumFont: UIFont,
        lineSpacing: CGFloat,
        emojiSize: CGFloat,
        showMoreLabel: String
    ) -> NSAttributedString {
        let built = buildAttributedMeasurement(
            elements: elements,
            font: font,
            lineSpacing: lineSpacing,
            emojiSize: emojiSize
        )
        let mutable = NSMutableAttributedString(attributedString: built.attributed)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping

        mutable.append(NSAttributedString(
            string: showMoreLabel.isEmpty ? "…" : "…\u{00A0}",
            attributes: [.font: font, .paragraphStyle: paragraph]
        ))
        if !showMoreLabel.isEmpty {
            mutable.append(NSAttributedString(
                string: showMoreLabel,
                attributes: [.font: mediumFont, .paragraphStyle: paragraph]
            ))
        }
        return mutable
    }

    private struct LayoutPass {
        let inspection: LineInspection
        let storage: NSTextStorage
        let layoutManager: NSLayoutManager
        let container: NSTextContainer
    }

    private func inspectLines(
        attributedString: NSAttributedString,
        width: CGFloat,
        stopAfterLines: Int
    ) -> LineInspection {
        inspectLinesWithLayout(
            attributedString: attributedString,
            width: width,
            stopAfterLines: stopAfterLines
        ).inspection
    }

    private func inspectLinesWithLayout(
        attributedString: NSAttributedString,
        width: CGFloat,
        stopAfterLines: Int
    ) -> LayoutPass {
        let storage = NSTextStorage(attributedString: attributedString)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        // Cap TextKit layout to `stopAfterLines` so very long posts never lay out lines 7..N.
        container.maximumNumberOfLines = stopAfterLines
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)

        let laidOutRange = layoutManager.glyphRange(for: container)
        let laidOutEndGlyph = NSMaxRange(laidOutRange)

        var lineCount = 0
        var glyphIndex = laidOutRange.location
        let maxKeptLines = max(1, stopAfterLines - 1)
        var keptLines: [VisualLineInfo] = []
        keptLines.reserveCapacity(maxKeptLines)

        while glyphIndex < laidOutEndGlyph {
            var lineGlyphRange = NSRange(location: 0, length: 0)
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineGlyphRange)
            guard lineGlyphRange.length > 0 else { break }
            lineCount += 1
            if lineCount <= maxKeptLines {
                let usedRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let charRange = layoutManager.characterRange(forGlyphRange: lineGlyphRange, actualGlyphRange: nil)
                keptLines.append(VisualLineInfo(
                    charRange: charRange,
                    glyphRange: lineGlyphRange,
                    rect: lineRect,
                    usedWidth: usedRect.width
                ))
            }
            glyphIndex = NSMaxRange(lineGlyphRange)
            if lineCount >= stopAfterLines {
                break
            }
        }

        return LayoutPass(
            inspection: LineInspection(lineCount: lineCount, keptLines: keptLines),
            storage: storage,
            layoutManager: layoutManager,
            container: container
        )
    }

    private func countLines(
        using layoutManager: NSLayoutManager,
        container: NSTextContainer,
        stopAfterLines: Int
    ) -> Int {
        let laidOutRange = layoutManager.glyphRange(for: container)
        let laidOutEndGlyph = NSMaxRange(laidOutRange)
        var lineCount = 0
        var glyphIndex = laidOutRange.location

        while glyphIndex < laidOutEndGlyph {
            var lineGlyphRange = NSRange(location: 0, length: 0)
            _ = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineGlyphRange)
            guard lineGlyphRange.length > 0 else { break }
            lineCount += 1
            glyphIndex = NSMaxRange(lineGlyphRange)
            if lineCount >= stopAfterLines {
                break
            }
        }
        return lineCount
    }

    private func characterCutOffset(
        in fullString: NSString,
        layoutManager: NSLayoutManager,
        container: NSTextContainer,
        targetLine: VisualLineInfo,
        maxX: CGFloat
    ) -> Int {
        guard maxX > 0 else { return targetLine.charRange.location }

        var fraction: CGFloat = 0
        let hitGlyph = layoutManager.glyphIndex(
            for: CGPoint(x: maxX, y: targetLine.rect.midY),
            in: container,
            fractionOfDistanceThroughGlyph: &fraction
        )

        let lineStartGlyph = targetLine.glyphRange.location
        let lineEndGlyph = NSMaxRange(targetLine.glyphRange)
        let clampedGlyph = min(max(hitGlyph, lineStartGlyph), lineEndGlyph)

        if clampedGlyph >= lineEndGlyph {
            return NSMaxRange(targetLine.charRange)
        }
        let charIndex = layoutManager.characterIndexForGlyph(at: clampedGlyph)
        return safeComposedCutOffset(in: fullString, target: charIndex)
    }

    private func safeComposedCutOffset(in nsString: NSString, target: Int) -> Int {
        let clamped = min(max(target, 0), nsString.length)
        guard clamped > 0, clamped < nsString.length else { return clamped }
        let composedRange = nsString.rangeOfComposedCharacterSequence(at: clamped)
        return composedRange.location < clamped ? composedRange.location : clamped
    }

    /// Avoids leaving an awkward 1–2 letter broken Latin word stub (`exploring` -> `e…`)
    /// while keeping CJK text flush right up to the ellipsis (`一年差不多不…`).
    private func snapBackMidASCIIWord(in nsString: NSString, offset: Int, lineStart: Int) -> Int {
        guard offset > lineStart, offset < nsString.length else { return offset }
        let prev = nsString.character(at: offset - 1)
        let next = nsString.character(at: offset)
        guard isASCIIWordUnit(prev), isASCIIWordUnit(next) else { return offset }

        var cursor = offset - 1
        let searchFloor = max(lineStart, offset - 16)
        while cursor > searchFloor {
            let unit = nsString.character(at: cursor - 1)
            if !isASCIIWordUnit(unit) {
                return cursor
            }
            cursor -= 1
        }
        return offset
    }

    private func isASCIIWordUnit(_ unit: unichar) -> Bool {
        (unit >= 48 && unit <= 57) // 0-9
            || (unit >= 65 && unit <= 90) // A-Z
            || (unit >= 97 && unit <= 122) // a-z
    }

    private func trimTrailingWhitespaceUTF16(in nsString: NSString, end: Int, floor: Int) -> Int {
        var cursor = min(end, nsString.length)
        let lowerBound = max(0, min(floor, cursor))
        while cursor > lowerBound {
            let ch = nsString.character(at: cursor - 1)
            if ch == 10 || ch == 13 || ch == 32 || ch == 9 || ch == 0x00A0 {
                cursor -= 1
            } else {
                break
            }
        }
        return cursor
    }

    private func trimElements(
        _ elements: [ContentElement],
        upToUTF16 limit: Int,
        elementRanges: [(index: Int, range: NSRange)]
    ) -> [ContentElement] {
        var result: [ContentElement] = []
        for entry in elementRanges {
            let start = entry.range.location
            let end = NSMaxRange(entry.range)
            if start >= limit { break }
            let element = elements[entry.index]
            if end <= limit {
                result.append(element)
            } else {
                let allowedUTF16 = limit - start
                switch element {
                case .text(let s):
                    if let prefix = sliceString(s, maxUTF16: allowedUTF16) {
                        result.append(.text(prefix))
                    }
                case .link(let display, let url):
                    if let prefix = sliceString(display, maxUTF16: allowedUTF16) {
                        result.append(.link(text: prefix, url: url))
                    }
                case .inlineCode(let code):
                    if let prefix = sliceString(code, maxUTF16: allowedUTF16) {
                        result.append(.inlineCode(prefix))
                    }
                case .mention, .hashtag, .emoji, .lineBreak, .codeBlock:
                    // Never partially slice interactive mentions/hashtags (slicing alters their
                    // tap target name), custom emojis, or block elements; roll back cleanly to
                    // the start of the element instead.
                    break
                }
                break
            }
        }
        return Self.trimTrailingLineBreaks(result)
    }

    private func sliceString(_ string: String, maxUTF16: Int) -> String? {
        guard maxUTF16 > 0 else { return nil }
        let ns = string as NSString
        let safeLen = min(maxUTF16, ns.length)
        guard safeLen > 0 else { return nil }
        let range = ns.rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: safeLen))
        let cutLen = NSMaxRange(range) <= safeLen ? NSMaxRange(range) : range.location
        guard cutLen > 0 else { return nil }
        let prefix = Self.trimTrailingNewlinesAndSpaces(ns.substring(to: cutLen))
        return prefix.isEmpty ? nil : prefix
    }
}
