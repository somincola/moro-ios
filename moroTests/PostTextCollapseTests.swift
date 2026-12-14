//
//  PostTextCollapseTests.swift
//  moroTests
//
//  Unit tests for 5-line post collapse measurement, code-block clamping,
//  floating collapse-pill visibility rules, scroll-back anchoring, and coordinator lifecycle.
//

import Combine
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import moro

@MainActor
struct PostTextCollapseTests {
    private let bodyFont = UIFont.systemFont(ofSize: 16, weight: .regular)

    // MARK: - Eligibility

    @Test func eligibilitySkipsFocusedDetailQuotedAndContentWarningPosts() {
        #expect(PostTextCollapsePolicy.isEligible(isFocused: false, isQuoted: false, hasContentWarning: false) == true)
        #expect(PostTextCollapsePolicy.isEligible(isFocused: true, isQuoted: false, hasContentWarning: false) == false)
        #expect(PostTextCollapsePolicy.isEligible(isFocused: false, isQuoted: true, hasContentWarning: false) == false)
        #expect(PostTextCollapsePolicy.isEligible(isFocused: false, isQuoted: false, hasContentWarning: true) == false)
    }

    // MARK: - Measurement & Code-Block Handling

    @Test func measurerDoesNotCollapseFiveLinesOrFewer() {
        let shortElements: [ContentElement] = [.text("Just a short timeline post.")]
        let shortResult = PostTextCollapseMeasurer.shared.measure(
            elements: shortElements,
            contentKey: "test-short",
            width: 320,
            font: bodyFont,
            lineSpacing: 4,
            emojiSize: 20
        )
        #expect(shortResult.needsCollapse == false)

        let fiveLineElements: [ContentElement] = [
            .text("Line 1"), .lineBreak,
            .text("Line 2"), .lineBreak,
            .text("Line 3"), .lineBreak,
            .text("Line 4"), .lineBreak,
            .text("Line 5"),
        ]
        let fiveLineResult = PostTextCollapseMeasurer.shared.measure(
            elements: fiveLineElements,
            contentKey: "test-five-lines",
            width: 320,
            font: bodyFont,
            lineSpacing: 4,
            emojiSize: 20
        )
        #expect(fiveLineResult.needsCollapse == false)
    }

    @Test func measurerCollapsesSixExplicitLinesAndLongWrappedParagraphs() {
        let sixLineElements: [ContentElement] = [
            .text("Line 1"), .lineBreak,
            .text("Line 2"), .lineBreak,
            .text("Line 3"), .lineBreak,
            .text("Line 4"), .lineBreak,
            .text("Line 5"), .lineBreak,
            .text("Line 6"),
        ]
        let sixLineResult = PostTextCollapseMeasurer.shared.measure(
            elements: sixLineElements,
            contentKey: "test-six-lines",
            width: 320,
            font: bodyFont,
            lineSpacing: 4,
            emojiSize: 20
        )
        #expect(sixLineResult.needsCollapse == true)
        #expect(sixLineResult.collapsedLineLimit == 5)

        let longCJK = String(repeating: "这是一段用来测试五行自动折叠的中文长文本内容，需要确保在常见屏幕宽度下超过五行。", count: 5)
        let wrappedResult = PostTextCollapseMeasurer.shared.measure(
            elements: [.text(longCJK)],
            contentKey: "test-long-cjk",
            width: 310,
            font: bodyFont,
            lineSpacing: 4,
            emojiSize: 20,
            showMoreLabel: "显示更多"
        )
        #expect(wrappedResult.needsCollapse == true)
        #expect(wrappedResult.placesToggleInline == true)
        if case .text(let truncatedText) = wrappedResult.collapsedElements.first {
            #expect(truncatedText.count < longCJK.count)
            #expect(!truncatedText.isEmpty)
        } else {
            Issue.record("Expected truncated inline text element for long CJK post")
        }
    }

    @Test func measurerTrimsBlankFifthLineBeforeShowMore() {
        let elements: [ContentElement] = [
            .text("Line 1"), .lineBreak,
            .text("Line 2"), .lineBreak,
            .text("Line 3"), .lineBreak,
            .text("Line 4"), .lineBreak,
            .lineBreak, // Blank 5th visual line
            .text("Line 6 after blank line"),
        ]
        let result = PostTextCollapseMeasurer.shared.measure(
            elements: elements,
            contentKey: "test-blank-fifth-line",
            width: 320,
            font: bodyFont,
            lineSpacing: 4,
            emojiSize: 20,
            showMoreLabel: "Show more"
        )
        #expect(result.needsCollapse == true)
        #expect(result.placesToggleInline == true)
        #expect(result.collapsedElements.last == .text("Line 4"))
        #expect(!result.collapsedElements.contains(.text("Line 6 after blank line")))
    }

    @Test func measurerClampsOrOmitsTallCodeBlocksExceedingFiveLines() {
        let introPlusCode: [ContentElement] = [
            .text("Line 1"), .lineBreak,
            .text("Line 2"), .lineBreak,
            .text("Line 3"), .lineBreak,
            .text("Line 4"), .lineBreak,
            .codeBlock("let a = 1\nlet b = 2\nlet c = 3\nlet d = 4\nlet e = 5"),
        ]
        let omittedResult = PostTextCollapseMeasurer.shared.measure(
            elements: introPlusCode,
            contentKey: "test-code-after-four-lines",
            width: 320,
            font: bodyFont,
            lineSpacing: 4,
            emojiSize: 20
        )
        #expect(omittedResult.needsCollapse == true)
        let stillHasCodeBlock = omittedResult.collapsedElements.contains {
            if case .codeBlock = $0 { return true }
            return false
        }
        #expect(stillHasCodeBlock == false)

        let codeOnly: [ContentElement] = [
            .codeBlock("line 1\nline 2\nline 3\nline 4\nline 5\nline 6\nline 7")
        ]
        let clampedResult = PostTextCollapseMeasurer.shared.measure(
            elements: codeOnly,
            contentKey: "test-code-only",
            width: 320,
            font: bodyFont,
            lineSpacing: 4,
            emojiSize: 20,
            showMoreLabel: "Show more"
        )
        #expect(clampedResult.needsCollapse == true)
        #expect(clampedResult.collapsedCodeBlockLineLimit == 4)
        #expect(clampedResult.placesToggleInline == false)
    }

    // MARK: - Floating Collapse Pill Policy

    @Test func floatingPolicyHidesForPostsFittingWithinOneScreen() {
        let viewport = PostTextCollapsePolicy.ViewportMetrics(visibleTop: 100, visibleBottom: 780) // 680pt usable
        let mediumPost = PostTextCollapsePolicy.ExpandedTextEntry(
            rowID: "medium",
            textMinY: 140,
            textMaxY: 600, // 460pt < 0.92 * 680
            fiveLinesHeight: 112
        )
        #expect(PostTextCollapsePolicy.shouldShowFloatingCollapse(for: mediumPost, in: viewport) == false)
    }

    @Test func floatingPolicyMatchesMidReadMediaEntryAndReverseScrollFiveLineRules() {
        let viewport = PostTextCollapsePolicy.ViewportMetrics(visibleTop: 100, visibleBottom: 780) // 680pt usable
        let fiveLines: CGFloat = 112

        // 1. Just expanded at mid-screen, extending far below viewport -> SHOW floating pill.
        let justExpanded = PostTextCollapsePolicy.ExpandedTextEntry(
            rowID: "long",
            textMinY: 420,
            textMaxY: 1520, // 1100pt tall (> 1 screen); 360pt visible from text top (> 112 + 24)
            fiveLinesHeight: fiveLines
        )
        #expect(PostTextCollapsePolicy.shouldShowFloatingCollapse(for: justExpanded, in: viewport) == true)

        // 2. Scrolled deep into middle of text -> SHOW floating pill.
        let midRead = PostTextCollapsePolicy.ExpandedTextEntry(
            rowID: "long",
            textMinY: -240,
            textMaxY: 860, // textMaxY > 780 - 16
            fiveLinesHeight: fiveLines
        )
        #expect(PostTextCollapsePolicy.shouldShowFloatingCollapse(for: midRead, in: viewport) == true)

        // 3. Scrolled down into the media area (end of body text rose above visibleBottom - 16) -> HIDE.
        let mediaEntered = PostTextCollapsePolicy.ExpandedTextEntry(
            rowID: "long",
            textMinY: -360,
            textMaxY: 740, // <= 780 - 16 -> media/inline collapse now visible
            fiveLinesHeight: fiveLines
        )
        #expect(PostTextCollapsePolicy.shouldShowFloatingCollapse(for: mediaEntered, in: viewport) == false)

        // 4. Reverse-scrolled up so only ~5 lines remain peeking above the bottom bar -> HIDE.
        let onlyTopFiveLinesVisible = PostTextCollapsePolicy.ExpandedTextEntry(
            rowID: "long",
            textMinY: 660, // visibleBottom - textMinY = 120 <= 112 + 24 (136)
            textMaxY: 1760,
            fiveLinesHeight: fiveLines
        )
        #expect(PostTextCollapsePolicy.shouldShowFloatingCollapse(for: onlyTopFiveLinesVisible, in: viewport) == false)
    }

    @Test func floatingPolicySelectsDominantExpandedPostAndComputesScrollBack() {
        let viewport = PostTextCollapsePolicy.ViewportMetrics(visibleTop: 100, visibleBottom: 780)
        let entryA = PostTextCollapsePolicy.ExpandedTextEntry(
            rowID: "post-a",
            textMinY: 500,
            textMaxY: 1600, // 280pt visible intersection
            fiveLinesHeight: 112
        )
        let entryB = PostTextCollapsePolicy.ExpandedTextEntry(
            rowID: "post-b",
            textMinY: 120,
            textMaxY: 1220, // 660pt visible intersection
            fiveLinesHeight: 112
        )
        #expect(PostTextCollapsePolicy.selectFloatingTarget(entries: [entryA, entryB], viewport: viewport) == "post-b")

        // Scroll-back triggers only when textMinY is above visibleTop - 8.
        let topVisible = PostTextCollapsePolicy.ExpandedTextEntry(
            rowID: "post-b",
            textMinY: 120,
            textMaxY: 1220,
            fiveLinesHeight: 112
        )
        let topOffscreen = PostTextCollapsePolicy.ExpandedTextEntry(
            rowID: "post-b",
            textMinY: -180,
            textMaxY: 920,
            fiveLinesHeight: 112
        )
        #expect(PostTextCollapsePolicy.shouldScrollRowBackToTop(entry: topVisible, viewport: viewport) == false)
        #expect(PostTextCollapsePolicy.shouldScrollRowBackToTop(entry: topOffscreen, viewport: viewport) == true)

        // When body text is barely below visibleTop, but the outer row's author header is tucked
        // behind the Home/Profile top chrome (`rowGlobalMinY < visibleTop - 8`), still scroll back.
        #expect(
            PostTextCollapsePolicy.shouldScrollRowBackToTop(
                entry: topVisible,
                viewport: viewport,
                rowGlobalMinY: 52
            ) == true
        )
    }

    @Test func targetScrollOffsetAlignsRowTopFlushBelowHomeAndProfileTopChrome() {
        // Home timeline: status bar (59) + floating header (48) = visibleTop 107.
        // Row top is currently scrolled 450pt above screen top (-450) at offset 1400 ->
        // target offset = 1400 + (-450 - 107) = 843, landing row top at exact y = 107.
        let homeTarget = PostTextCollapsePolicy.targetScrollOffsetY(
            currentOffsetY: 1400,
            rowGlobalMinY: -450,
            visibleTop: 107,
            minOffsetY: 0,
            maxOffsetY: 5000
        )
        #expect(homeTarget == 843)

        // Profile with nav bar (103) + sticky tab bar (44) + featured tags bar (44) = visibleTop 191.
        // Row top at -600 while offset is 1500 -> target offset = 1500 + (-600 - 191) = 709.
        let profileFeaturedTarget = PostTextCollapsePolicy.targetScrollOffsetY(
            currentOffsetY: 1500,
            rowGlobalMinY: -600,
            visibleTop: 191,
            minOffsetY: 0,
            maxOffsetY: 5000
        )
        #expect(profileFeaturedTarget == 709)

        // Clamps safely to minOffsetY near the top of the feed.
        let clampedTop = PostTextCollapsePolicy.targetScrollOffsetY(
            currentOffsetY: 80,
            rowGlobalMinY: -20,
            visibleTop: 107,
            minOffsetY: 0,
            maxOffsetY: 5000
        )
        #expect(clampedTop == 0)
    }

    // MARK: - Coordinator Lifecycle

    @Test func coordinatorPersistsExpansionAcrossRecycleAndClearsFloatingTargetOnOffscreen() async {
        let coordinator = PostTextCollapseCoordinator()
        coordinator.updateViewport(visibleTop: 100, visibleBottom: 780)

        let subject = CurrentValueSubject<Bool, Never>(false)
        coordinator.register(subject: subject, for: "post-long")

        coordinator.expand(rowID: "post-long")
        #expect(coordinator.isExpanded("post-long") == true)
        #expect(subject.value == true)

        coordinator.updateExpandedFrame(
            for: "post-long",
            frame: CGRect(x: 0, y: -150, width: 320, height: 1100),
            fiveLinesHeight: 112
        )
        #expect(coordinator.currentFloatingTargetID == "post-long")

        // Stale row's late unregister does NOT evict the active subject.
        let staleSubject = CurrentValueSubject<Bool, Never>(false)
        coordinator.unregister(rowID: "post-long", subject: staleSubject)
        #expect(coordinator.isExpanded("post-long") == true)

        // Scrolling offscreen removes visible frame (hiding floating pill) while preserving expanded state.
        coordinator.removeExpandedFrame(for: "post-long")
        #expect(coordinator.currentFloatingTargetID == nil)
        #expect(coordinator.isExpanded("post-long") == true)

        // Re-entering viewport restores floating pill; collapsing when top is offscreen
        // glides back to top first, immediately hides the floating pill, ignores duplicate taps,
        // and folds the row closed after the overlap window.
        coordinator.scrollBackCollapseDelayNanoseconds = 40_000_000
        coordinator.updateExpandedFrame(
            for: "post-long",
            frame: CGRect(x: 0, y: -220, width: 320, height: 1100),
            fiveLinesHeight: 112
        )
        #expect(coordinator.currentFloatingTargetID == "post-long")

        var scrolledIDs: [String] = []
        coordinator.collapse(rowID: "post-long", reduceMotion: false) { scrolledIDs.append($0) }
        coordinator.collapse(rowID: "post-long", reduceMotion: false) { scrolledIDs.append($0) }
        #expect(coordinator.currentFloatingTargetID == nil)
        #expect(scrolledIDs == ["post-long"])

        await coordinator.waitForPendingCollapses()
        #expect(coordinator.isExpanded("post-long") == false)
        #expect(subject.value == false)
    }

    // MARK: - Cross-Instance Account Lookup & Deduplication

    @Test func accountLookupQueryHandlesHandlesAndProfileURLsWithoutBrokenPrefix() {
        let handleQuery = AccountLookupQuery(rawInput: "@alice@mastodon.social")
        #expect(handleQuery.lookupAcct == "alice@mastodon.social")
        #expect(handleQuery.searchQuery == "@alice@mastodon.social")
        #expect(handleQuery.displayLabel == "@alice@mastodon.social")

        let atURLQuery = AccountLookupQuery(rawInput: "https://mastodon.social/@alice")
        #expect(atURLQuery.lookupAcct == "alice@mastodon.social")
        #expect(atURLQuery.searchQuery == "https://mastodon.social/@alice")
        #expect(atURLQuery.displayLabel == "@alice@mastodon.social")

        let usersURLQuery = AccountLookupQuery(rawInput: "https://m.cmx.im/users/bob")
        #expect(usersURLQuery.lookupAcct == "bob@m.cmx.im")
        #expect(usersURLQuery.searchQuery == "https://m.cmx.im/users/bob")
        #expect(usersURLQuery.displayLabel == "@bob@m.cmx.im")

        let resolved = Account(
            id: "42",
            username: "alice",
            acct: "alice@mastodon.social",
            displayName: "Alice",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 0,
            followingCount: 0,
            statusesCount: 0,
            url: "https://mastodon.social/@alice"
        )
        #expect(atURLQuery.matches(resolved) == true)
    }

    @Test func appRouterDeduplicatesRapidDuplicateAccountLookupPushes() {
        let router = AppRouter()
        router.navigate(to: .accountLookup("alice@mastodon.social"))
        router.navigate(to: .accountLookup("alice@mastodon.social"))
        router.navigate(to: .accountLookup("alice@mastodon.social"))
        #expect(router.path.count == 1)

        // Navigating to a different account still pushes normally.
        router.navigate(to: .accountLookup("bob@mastodon.social"))
        #expect(router.path.count == 2)
    }

    @Test func remoteTimelineViewModelDeduplicatesConcurrentAccountResolvesAndCachesResult() async {
        let remoteAccount = Account(
            id: "remote-99",
            username: "carol",
            acct: "carol",
            displayName: "Carol",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 0,
            followingCount: 0,
            statusesCount: 0,
            url: "https://remote.example/@carol"
        )
        let localResolved = Account(
            id: "local-777",
            username: "carol",
            acct: "carol@remote.example",
            displayName: "Carol",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 0,
            followingCount: 0,
            statusesCount: 0,
            url: "https://remote.example/@carol"
        )

        let api = MockMastodonAPI()
        var resolveCalls = 0
        api.searchHandler = { _, type, resolve, _, _ in
            resolveCalls += 1
            #expect(type == .accounts)
            #expect(resolve == true)
            try? await Task.sleep(for: .milliseconds(40))
            return SearchResults(accounts: [localResolved], statuses: [], hashtags: [])
        }

        let viewModel = RemoteInstanceTimelineViewModel(domain: "remote.example", apiClient: api)
        #expect(viewModel.cachedResolvedAccount(for: remoteAccount) == nil)

        async let first = viewModel.resolveAccount(remoteAccount)
        async let second = viewModel.resolveAccount(remoteAccount)
        async let third = viewModel.resolveAccount(remoteAccount)
        let results = await [first, second, third]

        #expect(resolveCalls == 1)
        #expect(results.allSatisfy { $0?.id == "local-777" })
        #expect(viewModel.cachedResolvedAccount(for: remoteAccount)?.id == "local-777")
    }

    @Test func fastContentKeyDetectsEditsAndBoundedTextKitHandlesVeryLongEssays() {
        let keyA = PostTextCollapseMeasurer.fastContentKey(rowID: "row-1", html: "<p>Hello Mastodon world</p>")
        let keySameLenEdit = PostTextCollapseMeasurer.fastContentKey(rowID: "row-1", html: "<p>Hello Mastodon EARTH</p>")
        let keyDifferentLen = PostTextCollapseMeasurer.fastContentKey(rowID: "row-1", html: "<p>Hello Mastodon world!!!</p>")
        #expect(keyA != keySameLenEdit)
        #expect(keyA != keyDifferentLen)

        var longElements: [ContentElement] = []
        for idx in 1...200 {
            longElements.append(.text("Paragraph \(idx): Mastodon federated timeline long essay line."))
            if idx < 200 {
                longElements.append(.lineBreak)
            }
        }
        let measurer = PostTextCollapseMeasurer()
        let result = measurer.measure(
            elements: longElements,
            contentKey: "essay-200",
            width: 320,
            font: UIFont.systemFont(ofSize: 16),
            lineSpacing: 4,
            emojiSize: 20,
            showMoreLabel: "Show more"
        )
        #expect(result.needsCollapse == true)
        #expect(result.placesToggleInline == true)
        #expect(result.collapsedElements.count < 12)
        measurer.clearCache()
    }

    @Test func giantAccessibilityFontFallsBackToDedicatedShowMoreToggleWithoutWipingFinalLine() {
        let measurer = PostTextCollapseMeasurer()
        let elements: [ContentElement] = [
            .text("Mastodon decentralized microblogging across instances with giant accessibility text that spans many visual lines cleanly.")
        ]
        let giantFont = MoroTheme(postFontSize: .maximum, dynamicTypeSize: .accessibility5).postUIFont()
        let measurement = measurer.measure(
            elements: elements,
            contentKey: "giant-ax5-post",
            width: 300,
            font: giantFont,
            lineSpacing: 8,
            emojiSize: InlineEmojiRendering.size(for: giantFont),
            showMoreLabel: "Show more"
        )
        #expect(measurement.needsCollapse == true)
        #expect(measurement.placesToggleInline == false)
        #expect(measurement.collapsedLineLimit == PostTextCollapseMetrics.collapsedLineLimit)
        #expect(!measurement.collapsedElements.isEmpty)
    }
}
