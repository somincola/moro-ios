//
//  PostSwipeGesturesUITests.swift
//  moroUITests
//
//  End-to-end UI tests covering Post Swipe Gestures settings, live timeline swipes,
//  drag-back cancel, direct boost confirmation bypass, thread reply swiping,
//  and Home navigation drawer gesture arbitration.
//

import XCTest

final class PostSwipeGesturesUITests: XCTestCase {
    private var defaultsSession = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        defaultsSession = "post-swipe-\(UUID().uuidString)"
    }

    private func launchHarness(mode: String = "timeline", colorScheme: String = "light") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_POST_SWIPE"]
        app.launchEnvironment["UITEST_DEFAULTS_SESSION"] = defaultsSession
        app.launchEnvironment["UITEST_ISOLATED_DEFAULTS"] = "1"
        app.launchEnvironment["UITEST_POST_SWIPE_MODE"] = mode
        app.launchEnvironment["UITEST_COLOR_SCHEME"] = colorScheme
        app.launch()
        return app
    }

    private func dragAcrossRow(
        in app: XCUIApplication,
        yOf element: XCUIElement,
        fromNormalizedX startX: CGFloat,
        toNormalizedX endX: CGFloat,
        duration: TimeInterval = 0.05
    ) {
        let window = app.windows.firstMatch
        let windowFrame = window.frame
        let rowFrame = element.frame
        let normalizedY = min(max((rowFrame.midY - windowFrame.minY) / max(windowFrame.height, 1), 0.1), 0.9)
        let startCoord = window.coordinate(withNormalizedOffset: CGVector(dx: startX, dy: normalizedY))
        let endCoord = window.coordinate(withNormalizedOffset: CGVector(dx: endX, dy: normalizedY))
        startCoord.press(forDuration: duration, thenDragTo: endCoord)
    }

    private func waitForStateSummary(
        in app: XCUIApplication,
        containing substring: String,
        timeout: TimeInterval = 5
    ) -> Bool {
        let summary = app.staticTexts["swipeHarness.stateSummary"]
        let predicate = NSPredicate(format: "label CONTAINS %@", substring)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: summary)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    func testSettingsPickerAndLiveSwipeActionsIncludingDirectBoostAndMutualToggle() {
        let app = launchHarness(mode: "timeline")

        let row1 = app.staticTexts["First timeline post ready for swipe gestures."].firstMatch
        XCTAssertTrue(row1.waitForExistence(timeout: 8))

        // 1) Default left = Like, right = None:
        //    Swiping right does nothing (state stays L0B0K0).
        dragAcrossRow(in: app, yOf: row1, fromNormalizedX: 0.25, toNormalizedX: 0.78)
        XCTAssertTrue(waitForStateSummary(in: app, containing: "post-1:L0B0K0"))

        //    Swiping left across threshold likes post-1 (L1).
        dragAcrossRow(in: app, yOf: row1, fromNormalizedX: 0.82, toNormalizedX: 0.22)
        XCTAssertTrue(waitForStateSummary(in: app, containing: "post-1:L1B0K0"))

        //    Swiping left again unlikes post-1 (L0).
        dragAcrossRow(in: app, yOf: row1, fromNormalizedX: 0.82, toNormalizedX: 0.22)
        XCTAssertTrue(waitForStateSummary(in: app, containing: "post-1:L0B0K0"))

        // 2) Open Settings -> Post Swipe Gestures, configure Right = Like (mutual toggle test!)
        //    and Left = Boost (direct boost skipping confirmation dialog).
        app.buttons["swipeHarness.openSettings"].tap()
        let rightRow = app.buttons["settings.postSwipe.rightRow"]
        let leftRow = app.buttons["settings.postSwipe.leftRow"]
        XCTAssertTrue(rightRow.waitForExistence(timeout: 5))
        XCTAssertTrue(leftRow.exists)

        let settingsShot = XCTAttachment(screenshot: app.screenshot())
        settingsShot.name = "post-swipe-settings-page"
        settingsShot.lifetime = .keepAlways
        add(settingsShot)

        // Pick Right = Like (while Left is still Like!) to verify mutual-exclusion toggle
        rightRow.tap()
        let pickerDone = app.buttons["settings.postSwipe.pickerDone"]
        XCTAssertTrue(pickerDone.waitForExistence(timeout: 5))

        let pickerShot = XCTAttachment(screenshot: app.screenshot())
        pickerShot.name = "post-swipe-picker-sheet"
        pickerShot.lifetime = .keepAlways
        add(pickerShot)

        app.buttons["settings.postSwipe.option.like"].tap()
        pickerDone.tap()
        XCTAssertTrue(pickerDone.waitForNonExistence(timeout: 3))

        // Navigate back to timeline harness -> test mutual toggle (both Left and Right = Like)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row1.waitForExistence(timeout: 5))

        // Swipe left likes post-1 (L1); swipe right then UNLIKES post-1 (L0)!
        dragAcrossRow(in: app, yOf: row1, fromNormalizedX: 0.82, toNormalizedX: 0.22)
        XCTAssertTrue(waitForStateSummary(in: app, containing: "post-1:L1B0K0"))
        dragAcrossRow(in: app, yOf: row1, fromNormalizedX: 0.22, toNormalizedX: 0.82)
        XCTAssertTrue(waitForStateSummary(in: app, containing: "post-1:L0B0K0"))

        // Re-open Settings and pick Left = Boost (testing direct boost skipping confirmation dialog)
        app.buttons["swipeHarness.openSettings"].tap()
        XCTAssertTrue(leftRow.waitForExistence(timeout: 5))
        leftRow.tap()
        XCTAssertTrue(pickerDone.waitForExistence(timeout: 5))
        app.buttons["settings.postSwipe.option.boost"].tap()
        pickerDone.tap()
        XCTAssertTrue(pickerDone.waitForNonExistence(timeout: 3))

        // Navigate back to timeline harness
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row1.waitForExistence(timeout: 5))

        // 3) Swipe right on post-1 -> likes (L1); swipe left -> directly boosts (B1) with NO confirmation dialog!
        dragAcrossRow(in: app, yOf: row1, fromNormalizedX: 0.22, toNormalizedX: 0.82)
        XCTAssertTrue(waitForStateSummary(in: app, containing: "post-1:L1B0K0"))

        dragAcrossRow(in: app, yOf: row1, fromNormalizedX: 0.82, toNormalizedX: 0.22)
        XCTAssertTrue(waitForStateSummary(in: app, containing: "post-1:L1B1K0"))
        XCTAssertFalse(app.otherElements["swipeHarness.boostDialog"].exists)

        // 4) Swipe left on private post-3 -> unavailable boost is rejected cleanly (stays B0).
        let row3 = app.staticTexts["Followers-only private post that cannot be boosted or quoted."].firstMatch
        XCTAssertTrue(row3.waitForExistence(timeout: 5))
        dragAcrossRow(in: app, yOf: row3, fromNormalizedX: 0.82, toNormalizedX: 0.22)
        XCTAssertTrue(waitForStateSummary(in: app, containing: "post-3:L0B0K0"))

        // 5) Open Thread detail (pushed page with Left = Boost, Right = Like):
        //    - Left swipe on reply-1 boosts it.
        //    - Mid-screen right swipe (> 32pt from leading edge) likes reply-1 WITHOUT being
        //      hijacked by iOS 26+'s full-screen `interactiveContentPopGestureRecognizer`.
        //    - Leading-edge right swipe (<= 32pt) pops back to the timeline harness cleanly.
        app.buttons["swipeHarness.openThread"].tap()
        let reply1 = app.staticTexts["First comment reply supporting swipe actions."].firstMatch
        XCTAssertTrue(reply1.waitForExistence(timeout: 6))

        dragAcrossRow(in: app, yOf: reply1, fromNormalizedX: 0.82, toNormalizedX: 0.22)
        XCTAssertTrue(reply1.exists)

        // Mid-screen right swipe (x ≈ 120pt > 32pt): must stay on Thread and like reply-1.
        dragAcrossRow(in: app, yOf: reply1, fromNormalizedX: 0.30, toNormalizedX: 0.86)
        XCTAssertTrue(reply1.waitForExistence(timeout: 2), "Mid-screen right swipe on a comment row must trigger the post action, not pop the screen")

        let replyRow = app.descendants(matching: .any)["thread.row.reply-1"].firstMatch
        let selectedButtonsExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "count >= 2"),
            object: replyRow.buttons.matching(NSPredicate(format: "isSelected == true"))
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [selectedButtonsExpectation], timeout: 5),
            .completed,
            "Both left-swipe Boost and mid-screen right-swipe Like should be active on reply-1"
        )

        let threadShot = XCTAttachment(screenshot: app.screenshot())
        threadShot.name = "post-swipe-thread-comments"
        threadShot.lifetime = .keepAlways
        add(threadShot)

        // Leading-edge right swipe (x ≈ 12pt <= 32pt): must still pop back to the previous page.
        dragAcrossRow(in: app, yOf: reply1, fromNormalizedX: 0.03, toNormalizedX: 0.78)
        XCTAssertTrue(
            row1.waitForExistence(timeout: 5),
            "Leading-edge right swipe on a pushed page must still trigger system interactive pop"
        )
    }

    func testHomeDrawerArbitrationWithRightSwipeNoneVsConfigured() {
        let app = launchHarness(mode: "shell")

        let row1 = app.staticTexts["First timeline post ready for swipe gestures."].firstMatch
        let post1State = app.staticTexts["swipeShell.post1State"]
        XCTAssertTrue(row1.waitForExistence(timeout: 8))
        XCTAssertTrue(post1State.waitForExistence(timeout: 5))
        XCTAssertEqual(post1State.label, "post-1:L0K0")

        // 1) Default Right = None on Home root: swiping right across a post opens the side drawer.
        dragAcrossRow(in: app, yOf: row1, fromNormalizedX: 0.20, toNormalizedX: 0.82)
        let drawerSettings = app.buttons["drawer.settings"]
        XCTAssertTrue(drawerSettings.waitForExistence(timeout: 5))

        // 2) While drawer is open, swiping left closes the drawer WITHOUT liking post-1 underneath.
        let drawerLists = app.buttons["drawer.tab.lists"]
        XCTAssertTrue(drawerLists.waitForExistence(timeout: 3))
        drawerLists.swipeLeft()
        XCTAssertTrue(drawerSettings.waitForNonExistence(timeout: 4))
        XCTAssertEqual(post1State.label, "post-1:L0K0")

        // 3) Once drawer is closed, swiping left on post-1 works normally (likes post-1 -> L1K0).
        dragAcrossRow(in: app, yOf: row1, fromNormalizedX: 0.82, toNormalizedX: 0.22)
        let likedExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == 'post-1:L1K0'"),
            object: post1State
        )
        XCTAssertEqual(XCTWaiter.wait(for: [likedExpectation], timeout: 5), .completed)

        // 4) Configure Right = Bookmark via harness toggle -> swiping right bookmarks post-1 and does NOT open drawer.
        let toggleButton = app.buttons["swipeShell.toggleRightAction"]
        XCTAssertTrue(toggleButton.waitForExistence(timeout: 5))
        toggleButton.tap()

        dragAcrossRow(in: app, yOf: row1, fromNormalizedX: 0.22, toNormalizedX: 0.82)
        let bookmarkedExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == 'post-1:L1K1'"),
            object: post1State
        )
        XCTAssertEqual(XCTWaiter.wait(for: [bookmarkedExpectation], timeout: 5), .completed)
        XCTAssertFalse(drawerSettings.exists)

        // 5) Tapping top-left avatar still opens the drawer even when Right != None.
        let drawerButton = app.buttons["home.drawerButton"]
        XCTAssertTrue(drawerButton.waitForExistence(timeout: 5))
        drawerButton.tap()
        XCTAssertTrue(drawerSettings.waitForExistence(timeout: 5))
    }
}
