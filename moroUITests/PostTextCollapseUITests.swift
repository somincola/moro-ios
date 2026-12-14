//
//  PostTextCollapseUITests.swift
//  moroUITests
//
//  End-to-end UI tests for 5-line collapse, inline expand/collapse, CW bypass,
//  floating >1-screen collapse pill (media hide & tap-to-collapse scroll-back),
//  and StatusDetailView focus-full / comment-collapsed rules.
//

import XCTest

final class PostTextCollapseUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchHarness() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "UITEST_POST_TEXT_COLLAPSE",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        app.launchEnvironment["UITEST_ISOLATED_DEFAULTS"] = "1"
        app.launch()
        return app
    }

    private func timelineButton(
        in app: XCUIApplication,
        statusID: String,
        label: String
    ) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND label == %@", "timeline.status.\(statusID)", label)
        ).firstMatch
    }

    private func timelineInlineToggle(
        in app: XCUIApplication,
        statusID: String,
        expanded: Bool
    ) -> XCUIElement {
        let action = expanded ? "collapse" : "expand"
        return app.links["moro-post-collapse://\(action)/\(statusID)"].firstMatch
    }

    func testHybridCollapseInlineMediumCWLongFloatingPillAndDetailRules() {
        let app = launchHarness()

        // 1. Short post (<= 5 lines) never shows an inline Show more link.
        let shortText = app.staticTexts
            .containing(NSPredicate(format: "label CONTAINS 'Short three-line post.'"))
            .firstMatch
        XCTAssertTrue(shortText.waitForExistence(timeout: 8))
        XCTAssertFalse(timelineInlineToggle(in: app, statusID: "short-post", expanded: false).exists)

        // 2. Medium post (~9 lines) collapses to 5 lines with inline `… Show more`,
        // expands inline WITHOUT floating pill, and collapses back via inline `Show less`.
        let expandMedium = timelineInlineToggle(in: app, statusID: "medium-post", expanded: false)
        XCTAssertTrue(expandMedium.waitForExistence(timeout: 5))
        expandMedium.tap()

        let collapseMedium = timelineInlineToggle(in: app, statusID: "medium-post", expanded: true)
        XCTAssertTrue(collapseMedium.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["post.textCollapse.floatingPill"].exists)

        collapseMedium.tap()
        XCTAssertTrue(expandMedium.waitForExistence(timeout: 5))

        // 3. CW post opens directly to full text with no second 5-line Show more link.
        let cwToggle = timelineButton(in: app, statusID: "cw-post", label: "Show more")
        XCTAssertTrue(cwToggle.waitForExistence(timeout: 5))
        cwToggle.tap()
        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'CW detail line 10'")).firstMatch
                .waitForExistence(timeout: 5)
        )
        // Only the CW's own Show less button exists — no inline 5-line Show more link inside body.
        XCTAssertFalse(timelineInlineToggle(in: app, statusID: "cw-post", expanded: false).exists)
        // Re-collapse CW so long-media-post stays high in the viewport.
        let cwCollapse = timelineButton(in: app, statusID: "cw-post", label: "Show less")
        XCTAssertTrue(cwCollapse.waitForExistence(timeout: 5))
        cwCollapse.tap()

        // 4. Super-long (>1 screen) post with media:
        //    - Initially collapsed -> tap inline Show more -> scroll into mid-text -> floating pill appears!
        //    - Scroll down to media/end of text -> floating pill disappears & inline Show less is visible!
        //    - Scroll back up to mid-text -> floating pill reappears!
        //    - Reverse-scroll all the way back up so <=5 lines peek -> floating pill disappears!
        //    - Scroll back into mid-text & tap floating pill -> hides pill, smoothly glides to top & collapses!
        let expandLong = timelineInlineToggle(in: app, statusID: "long-media-post", expanded: false)
        for _ in 0..<4 where !expandLong.exists || !expandLong.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(expandLong.waitForExistence(timeout: 5))
        expandLong.tap()

        let floatingPill = app.buttons["post.textCollapse.floatingPill"]
        for _ in 0..<2 where !floatingPill.exists {
            app.swipeUp()
        }
        XCTAssertTrue(floatingPill.waitForExistence(timeout: 5))

        // Scroll down until the inline collapse link & media area enter the viewport.
        let inlineCollapseLong = timelineInlineToggle(in: app, statusID: "long-media-post", expanded: true)
        for _ in 0..<12 where !inlineCollapseLong.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(inlineCollapseLong.waitForExistence(timeout: 5))
        // Once text bottom / media area enters viewport, floating pill must hide.
        let disappearedAtMedia = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: floatingPill
        )
        XCTAssertEqual(XCTWaiter.wait(for: [disappearedAtMedia], timeout: 4), .completed)

        // Scroll back up into the middle of the long text -> floating pill reappears.
        for _ in 0..<4 where !floatingPill.exists {
            app.swipeDown()
        }
        XCTAssertTrue(floatingPill.waitForExistence(timeout: 5))

        // Reverse-scroll further back to top of feed -> when <=~5 lines remain visible, pill disappears.
        for _ in 0..<8 where floatingPill.exists {
            app.swipeDown()
        }
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: floatingPill)],
                timeout: 4
            ),
            .completed
        )

        // Scroll back down into mid-text -> pill reappears, then tap pill to collapse & return to post top.
        for _ in 0..<4 where !floatingPill.exists {
            app.swipeUp()
        }
        XCTAssertTrue(floatingPill.waitForExistence(timeout: 5))
        floatingPill.tap()
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: floatingPill)],
                timeout: 4
            ),
            .completed
        )
        XCTAssertTrue(expandLong.waitForExistence(timeout: 5))

        // 5. StatusDetailView: focused post never collapses; long reply comment DOES collapse & expand inline.
        let detailButton = app.buttons["collapseHarness.openDetail"]
        XCTAssertTrue(detailButton.waitForExistence(timeout: 5))
        detailButton.tap()

        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Focused detail line 14'")).firstMatch
                .waitForExistence(timeout: 6)
        )
        XCTAssertFalse(timelineInlineToggle(in: app, statusID: "detail-focus-long", expanded: false).exists)

        let expandReply = timelineInlineToggle(in: app, statusID: "detail-reply-long", expanded: false)
        for _ in 0..<4 where !expandReply.exists || !expandReply.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(expandReply.waitForExistence(timeout: 5))
        expandReply.tap()
        XCTAssertTrue(timelineInlineToggle(in: app, statusID: "detail-reply-long", expanded: true).waitForExistence(timeout: 5))
    }
}
