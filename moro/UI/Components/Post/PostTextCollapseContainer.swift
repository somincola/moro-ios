//
//  PostTextCollapseContainer.swift
//  moro
//
//  Collapsible post body text view, expanded-frame geometry tracker, and the
//  floating Liquid Glass bottom collapse pill for >1-screen expanded posts.
//

import Combine
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Collapsible Post Body Text

private enum PostTextCollapseActionURL {
    static func expand(rowID: String) -> URL {
        let encoded = rowID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "row"
        return URL(string: "moro-post-collapse://expand/\(encoded)") ?? URL(string: "moro-post-collapse://expand")!
    }

    static func collapse(rowID: String) -> URL {
        let encoded = rowID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "row"
        return URL(string: "moro-post-collapse://collapse/\(encoded)") ?? URL(string: "moro-post-collapse://collapse")!
    }
}

/// Renders a post's body text with automatic 5-line collapse for eligible timeline/comment posts.
/// - Collapsed (>5 lines): TextKit-measured 5-line prefix with inline `… Show more` right after
///   the ellipsis (colored with `theme.colors.themeTint`: default blue, dynamically tracking theme color).
/// - Expanded: full text with inline theme-tinted `Show less` at the end of the body text; when expanded
///   text exceeds ~1 viewport height, reports its text-only frame to `PostTextCollapseCoordinator`
///   so the container can present a floating bottom `Show less` capsule that hides on media entry
///   or reverse-scroll back near the top 5 lines.
struct CollapsiblePostBodyView: View {
    let rowID: String
    let html: String
    let mentions: [Status.Mention]?
    let tags: [Status.Tag]?
    let emojis: [Status.Emoji]?
    let emojiSize: CGFloat
    let lineSpacing: CGFloat
    let bodyFont: UIFont
    let textColor: Color
    let isEligibleForCollapse: Bool
    var isAvatarHidden: Bool = false
    var onMentionTap: ((String, URL) -> Bool)? = nil
    var onHashtagTap: ((String, URL) -> Void)? = nil
    var onLinkTap: ((URL) -> Void)? = nil

    @Environment(\.moroTheme) private var theme
    @Environment(\.openURL) private var systemOpenURL
    @Environment(\.appRouter) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.postTextCollapseCoordinator) private var coordinator
    @Environment(\.postTextCollapseContainerWidth) private var containerWidth
    @Environment(\.postTextCollapseScrollToRow) private var scrollToRow

    @State private var isExpanded = false
    @State private var expansionSubject = CurrentValueSubject<Bool, Never>(false)

    private var parsedContent: ParsedContentElements {
        ContentParser.parseToElementsWithFingerprint(
            html: html,
            mentions: mentions,
            tags: tags,
            emojis: emojis,
            options: .statusBody
        )
    }

    private var estimatedTextWidth: CGFloat {
        let readingMetrics = theme.postReadingMetrics
        let avatarDeduction: CGFloat = isAvatarHidden
            ? 0
            : readingMetrics.timelineContentLeadingInset
        let baseWidth: CGFloat
        if let containerWidth, containerWidth > 0 {
            baseWidth = min(containerWidth, MoroLayoutMetrics.readableColumnWidth)
        } else {
            baseWidth = PostTextCollapseMetrics.fallbackTextColumnWidth
                + 2 * theme.spacing.contentHorizontalInset
                + avatarDeduction
        }
        return max(140, baseWidth - 2 * theme.spacing.contentHorizontalInset - avatarDeduction)
    }

    private var effectiveIsExpanded: Bool {
        if let coordinator {
            return isExpanded || coordinator.isExpanded(rowID)
        }
        return isExpanded
    }

    private var fiveLinesHeight: CGFloat {
        PostTextCollapsePolicy.fiveLinesHeight(
            lineHeight: bodyFont.lineHeight,
            lineSpacing: lineSpacing
        )
    }

    private var toggleFont: Font {
        Font(UIFont.systemFont(ofSize: bodyFont.pointSize, weight: .medium))
    }

    var body: some View {
        let parsed = parsedContent
        let elements = parsed.elements
        let canCollapse = isEligibleForCollapse && !elements.isEmpty

        if !canCollapse {
            richText(
                elements: elements,
                lineLimit: nil,
                codeBlockLineLimit: nil,
                inlineTrailingAction: nil,
                onInlineActionTap: nil
            )
        } else {
            let showMoreLabel = MoroL10n.Post.showMore
            let measurement = PostTextCollapseMeasurer.shared.measure(
                elements: elements,
                contentKey: parsed.fingerprint,
                width: estimatedTextWidth,
                font: bodyFont,
                lineSpacing: lineSpacing,
                emojiSize: emojiSize,
                showMoreLabel: showMoreLabel
            )

            if !measurement.needsCollapse {
                richText(
                    elements: elements,
                    lineLimit: nil,
                    codeBlockLineLimit: nil,
                    inlineTrailingAction: nil,
                    onInlineActionTap: nil
                )
            } else {
                collapsibleContent(elements: elements, measurement: measurement)
            }
        }
    }

    @ViewBuilder
    private func collapsibleContent(
        elements: [ContentElement],
        measurement: PostTextCollapseMeasurement
    ) -> some View {
        let expanded = effectiveIsExpanded
        let displayElements = expanded
            ? PostTextCollapseMeasurer.trimTrailingLineBreaks(elements)
            : measurement.collapsedElements
        let inlineAction = makeInlineAction(
            expanded: expanded,
            displayElements: displayElements,
            measurement: measurement
        )

        let endsWithCodeBlock: Bool = {
            if case .codeBlock = displayElements.last {
                return true
            }
            return false
        }()
        let usesStandaloneBelowToggle = !expanded && !measurement.placesToggleInline && !endsWithCodeBlock

        VStack(alignment: .leading, spacing: 4) {
            richText(
                elements: displayElements,
                lineLimit: usesStandaloneBelowToggle ? measurement.collapsedLineLimit : nil,
                codeBlockLineLimit: expanded ? nil : measurement.collapsedCodeBlockLineLimit,
                inlineTrailingAction: usesStandaloneBelowToggle ? nil : inlineAction,
                onInlineActionTap: usesStandaloneBelowToggle ? nil : { handleToggle(expanded: expanded) }
            )

            if usesStandaloneBelowToggle {
                Button {
                    handleToggle(expanded: false)
                } label: {
                    Text(inlineAction.title)
                        .font(inlineAction.font)
                        .foregroundStyle(inlineAction.color)
                        .padding(.top, 2)
                        .padding(.bottom, 4)
                        .padding(.trailing, 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(inlineAction.title)
                .accessibilityIdentifier(inlineAction.accessibilityIdentifier ?? "")
            }
        }
        .background {
            if expanded, let coordinator {
                ExpandedPostTextFrameTracker(
                    rowID: rowID,
                    fiveLinesHeight: fiveLinesHeight,
                    coordinator: coordinator
                )
            }
        }
        .accessibilityAction(named: Text(inlineAction.title)) {
            handleToggle(expanded: expanded)
        }
        .onAppear {
            if let coordinator {
                coordinator.register(subject: expansionSubject, for: rowID)
                let current = coordinator.isExpanded(rowID)
                if isExpanded != current {
                    isExpanded = current
                }
            }
        }
        .onChange(of: rowID) { oldID, newID in
            if let coordinator {
                coordinator.unregister(rowID: oldID, subject: expansionSubject)
                coordinator.register(subject: expansionSubject, for: newID)
                isExpanded = coordinator.isExpanded(newID)
            } else {
                isExpanded = false
            }
        }
        .onReceive(expansionSubject) { nextExpanded in
            guard isExpanded != nextExpanded else { return }
            if reduceMotion {
                isExpanded = nextExpanded
            } else {
                let animation: Animation = nextExpanded
                    ? .smooth(duration: 0.26)
                    : .smooth(duration: 0.24)
                withAnimation(animation) {
                    isExpanded = nextExpanded
                }
            }
        }
        .onDisappear {
            coordinator?.unregister(rowID: rowID, subject: expansionSubject)
        }
    }

    private func makeInlineAction(
        expanded: Bool,
        displayElements: [ContentElement],
        measurement: PostTextCollapseMeasurement
    ) -> RichTextInlineAction {
        let label = expanded ? MoroL10n.Post.showLess : MoroL10n.Post.showMore
        let identifier = expanded
            ? "post.textCollapse.collapse.\(rowID)"
            : "post.textCollapse.expand.\(rowID)"

        let prefix: String
        if expanded {
            switch displayElements.last {
            case .link, .mention, .hashtag:
                prefix = "  "
            case .codeBlock, nil:
                prefix = ""
            default:
                prefix = " "
            }
        } else {
            prefix = measurement.placesToggleInline
                ? (displayElements.isEmpty ? "" : "…\u{00A0}")
                : ""
        }

        return RichTextInlineAction(
            prefix: prefix,
            title: label,
            url: expanded
                ? PostTextCollapseActionURL.collapse(rowID: rowID)
                : PostTextCollapseActionURL.expand(rowID: rowID),
            color: theme.colors.themeTint,
            font: toggleFont,
            accessibilityIdentifier: identifier
        )
    }

    private func handleToggle(expanded: Bool) {
        if expanded {
            if let coordinator {
                coordinator.collapse(
                    rowID: rowID,
                    reduceMotion: reduceMotion,
                    scrollToRow: scrollToRow
                )
            } else if reduceMotion {
                isExpanded = false
            } else {
                withAnimation(.smooth(duration: 0.24)) {
                    isExpanded = false
                }
            }
        } else {
            if let coordinator {
                coordinator.expand(rowID: rowID)
            } else if reduceMotion {
                isExpanded = true
            } else {
                withAnimation(.smooth(duration: 0.26)) {
                    isExpanded = true
                }
            }
        }
    }

    private func richText(
        elements: [ContentElement],
        lineLimit: Int?,
        codeBlockLineLimit: Int?,
        inlineTrailingAction: RichTextInlineAction?,
        onInlineActionTap: (() -> Void)?
    ) -> some View {
        RichTextContentView(
            elements: elements,
            emojiSize: emojiSize,
            isSelectable: false,
            fontOverride: Font(bodyFont),
            uiFontOverride: bodyFont,
            textColorOverride: textColor,
            lineSpacing: lineSpacing,
            lineLimit: lineLimit,
            codeBlockLineLimit: codeBlockLineLimit,
            inlineTrailingAction: inlineTrailingAction,
            onInlineActionTap: onInlineActionTap
        ) { action in
            if !handleCustomLinkAction(action) {
                URLHandler.shared.handleLinkAction(action, router: router, systemOpenURL: systemOpenURL)
            }
        }
        .environment(\.animatesPostEmoji, true)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func handleCustomLinkAction(_ action: LinkAction) -> Bool {
        switch action {
        case .mention(let username, let url):
            return onMentionTap?(username, url) ?? false
        case .hashtag(let tag, let url):
            guard let onHashtagTap else { return false }
            onHashtagTap(tag, url)
        case .link(let url):
            guard let onLinkTap else { return false }
            onLinkTap(url)
        }
        return true
    }
}

private nonisolated struct QuantizedVerticalSpan: Equatable, Sendable {
    let minYBucket: Int
    let maxYBucket: Int

    var frame: CGRect {
        CGRect(
            x: 0,
            y: CGFloat(minYBucket) * 4,
            width: 0,
            height: CGFloat(max(0, maxYBucket - minYBucket)) * 4
        )
    }
}

/// Mounted ONLY while a specific post is expanded; reports the body text's global vertical span
/// quantized to 4pt buckets so 120Hz scrolling drops sub-pixel jitter before hitting the coordinator.
private struct ExpandedPostTextFrameTracker: View {
    let rowID: String
    let fiveLinesHeight: CGFloat
    let coordinator: PostTextCollapseCoordinator

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onGeometryChange(for: QuantizedVerticalSpan.self) { proxy in
                let frame = proxy.frame(in: .global)
                return QuantizedVerticalSpan(
                    minYBucket: Int((frame.minY / 4).rounded()),
                    maxYBucket: Int((frame.maxY / 4).rounded())
                )
            } action: { _, span in
                coordinator.updateExpandedFrame(
                    for: rowID,
                    frame: span.frame,
                    fiveLinesHeight: fiveLinesHeight
                )
            }
            .onDisappear {
                coordinator.removeExpandedFrame(for: rowID)
            }
    }
}

// MARK: - Floating Liquid Glass Collapse Pill

private struct PostFloatingCollapsePill: View {
    let coordinator: PostTextCollapseCoordinator
    let isActive: Bool
    let bottomPadding: CGFloat
    let onCollapse: (String) -> Void

    @Environment(\.moroTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.postSwipeDrawerGate) private var drawerGate
    @Environment(\.composeSessionCoordinator) private var composeCoordinator

    @State private var targetRowID: String? = nil
    @State private var isDrawerActive = false
    @State private var composeClearance: CGFloat = 0
    @State private var isComposeInlineDockVisible = false

    private var visibleTargetID: String? {
        guard isActive, !isDrawerActive, !isComposeInlineDockVisible else { return nil }
        return targetRowID
    }

    var body: some View {
        Group {
            if let rowID = visibleTargetID {
                Button {
                    onCollapse(rowID)
                } label: {
                    pillSurface
                }
                .buttonStyle(.plain)
                .padding(.bottom, bottomPadding + composeClearance)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .move(edge: .bottom).combined(with: .opacity)
                )
                .accessibilityLabel(MoroL10n.Post.showLess)
                .accessibilityIdentifier("post.textCollapse.floatingPill")
            }
        }
        .animation(
            reduceMotion ? nil : .smooth(duration: 0.20),
            value: visibleTargetID
        )
        .onAppear {
            isDrawerActive = drawerGate?.isDrawerActive ?? false
            composeClearance = composeCoordinator?.minimizedOverlayClearance ?? 0
            isComposeInlineDockVisible = composeCoordinator?.isInlineDockVisible ?? false
        }
        .onReceive(coordinator.floatingTargetSubject) { nextTarget in
            guard targetRowID != nextTarget else { return }
            targetRowID = nextTarget
        }
        .onReceive(
            drawerGate?.isActiveSubject.eraseToAnyPublisher()
                ?? Empty<Bool, Never>().eraseToAnyPublisher()
        ) { active in
            guard isDrawerActive != active else { return }
            isDrawerActive = active
        }
        .onReceive(
            composeCoordinator.map { compose in
                Publishers.CombineLatest(
                    compose.$activeSession.map { $0 != nil },
                    compose.$mode
                )
                .map { hasSession, mode -> (CGFloat, Bool) in
                    guard hasSession else { return (0, false) }
                    return (mode == .minimizedPill ? 62 : 0, mode == .inlineDock)
                }
                .eraseToAnyPublisher()
            } ?? Empty<(CGFloat, Bool), Never>().eraseToAnyPublisher()
        ) { clearance, inlineVisible in
            if composeClearance != clearance { composeClearance = clearance }
            if isComposeInlineDockVisible != inlineVisible { isComposeInlineDockVisible = inlineVisible }
        }
    }

    @ViewBuilder
    private var pillSurface: some View {
        let label = HStack(spacing: 5) {
            Image(systemName: "chevron.up")
                .moroScaledFont(size: 12, weight: .semibold)
                .accessibilityHidden(true)

            Text(MoroL10n.Post.showLess)
                .moroScaledFont(size: 14, weight: .semibold)
                .lineLimit(1)
        }
        .foregroundStyle(theme.colors.textPrimary)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 38)
        .contentShape(Capsule())

        if #available(iOS 26, *), !reduceTransparency, contrast != .increased {
            label
                .glassEffect(.regular.interactive(), in: .capsule)
                .frame(minHeight: 44)
                .contentShape(Capsule())
        } else {
            label
                .background(theme.colors.surfaceElevated, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(theme.colors.borderSubtle, lineWidth: 0.75)
                }
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.12),
                    radius: 10,
                    x: 0,
                    y: 3
                )
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
    }
}

// MARK: - Zero-Cost Outer Row Anchor

#if os(iOS)
private final class PostTextCollapseRowAnchorView: UIView {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    weak var coordinator: PostTextCollapseCoordinator?
    var rowID: String = ""

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let coordinator, !rowID.isEmpty else { return }
        if window != nil {
            coordinator.registerRowView(self, for: rowID)
        } else {
            coordinator.unregisterRowView(self, for: rowID)
        }
    }
}

private struct PostTextCollapseRowAnchorRepresentable: UIViewRepresentable {
    let rowID: String
    let coordinator: PostTextCollapseCoordinator

    func makeUIView(context: Context) -> PostTextCollapseRowAnchorView {
        let view = PostTextCollapseRowAnchorView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.backgroundColor = .clear
        view.rowID = rowID
        view.coordinator = coordinator
        return view
    }

    func updateUIView(_ uiView: PostTextCollapseRowAnchorView, context: Context) {
        if uiView.rowID != rowID || uiView.coordinator !== coordinator {
            if !uiView.rowID.isEmpty {
                uiView.coordinator?.unregisterRowView(uiView, for: uiView.rowID)
            }
            uiView.rowID = rowID
            uiView.coordinator = coordinator
        }
        if uiView.window != nil, !rowID.isEmpty {
            coordinator.registerRowView(uiView, for: rowID)
        }
    }
}
#endif

/// Lightweight UIKit row anchor attached to `PostCard` so collapsing a long post can
/// align the row's exact outer top flush below any floating/sticky header chrome.
struct PostTextCollapseRowAnchor: View {
    let rowID: String
    @Environment(\.postTextCollapseCoordinator) private var coordinator

    var body: some View {
        #if os(iOS)
        if let coordinator {
            PostTextCollapseRowAnchorRepresentable(rowID: rowID, coordinator: coordinator)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        #endif
    }
}

// MARK: - Container ViewModifier

private struct PostTextCollapseContainerModifier: ViewModifier {
    let coordinator: PostTextCollapseCoordinator
    let isActive: Bool
    let topExtraInset: CGFloat
    let bottomExtraInset: CGFloat
    let bottomOverlayPadding: CGFloat
    let onPrepareScrollBack: ((String) -> Void)?
    let onScrollToRow: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var containerWidth: CGFloat? = nil
    @State private var measuredGlobalFrame: CGRect = .zero

    private func syncViewport(with frame: CGRect) {
        guard frame.width > 0 else { return }
        if abs((containerWidth ?? 0) - frame.width) > 1 {
            containerWidth = frame.width
        }
        coordinator.updateViewport(
            visibleTop: frame.minY + topExtraInset,
            visibleBottom: frame.maxY - bottomExtraInset
        )
    }

    private func performScrollBack(to rowID: String) {
        onPrepareScrollBack?(rowID)
        #if os(iOS)
        if coordinator.scrollRowToVisibleTop(rowID, animated: !reduceMotion) {
            return
        }
        #endif
        onScrollToRow(rowID)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.postTextCollapseCoordinator, coordinator)
            .environment(\.postTextCollapseContainerWidth, containerWidth)
            .environment(\.postTextCollapseScrollToRow, performScrollBack)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { _, frame in
                measuredGlobalFrame = frame
                syncViewport(with: frame)
            }
            .onChange(of: topExtraInset) { _, _ in
                syncViewport(with: measuredGlobalFrame)
            }
            .onChange(of: bottomExtraInset) { _, _ in
                syncViewport(with: measuredGlobalFrame)
            }
            .overlay(alignment: .bottom) {
                PostFloatingCollapsePill(
                    coordinator: coordinator,
                    isActive: isActive,
                    bottomPadding: bottomOverlayPadding
                ) { rowID in
                    coordinator.collapse(
                        rowID: rowID,
                        reduceMotion: reduceMotion,
                        scrollToRow: performScrollBack
                    )
                }
            }
    }
}

extension View {
    /// Enables 5-line long-post collapse and the hybrid floating bottom collapse pill
    /// for all eligible `PostContent` rows inside this scrollable feed container.
    func postTextCollapseContainer(
        coordinator: PostTextCollapseCoordinator,
        isActive: Bool = true,
        topExtraInset: CGFloat = 0,
        bottomExtraInset: CGFloat = 0,
        bottomOverlayPadding: CGFloat = 10,
        onPrepareScrollBack: ((String) -> Void)? = nil,
        onScrollToRow: @escaping (String) -> Void
    ) -> some View {
        modifier(
            PostTextCollapseContainerModifier(
                coordinator: coordinator,
                isActive: isActive,
                topExtraInset: topExtraInset,
                bottomExtraInset: bottomExtraInset,
                bottomOverlayPadding: bottomOverlayPadding,
                onPrepareScrollBack: onPrepareScrollBack,
                onScrollToRow: onScrollToRow
            )
        )
    }
}
