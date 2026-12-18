import XCTest

@MainActor
final class NotificationInteractionUITests: XCTestCase {
    private func launch(large: Bool = false, swipes: String = "off", reports: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_PUSH_OPEN", "UITEST_DISABLE_ANIMATIONS", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US", "-askBeforeBoostingAPost", "YES"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_PUSH_SCENARIO": "inbox",
                                 "UITEST_NOTIFICATION_ACTIONS": "1", "UITEST_NOTIFICATION_SWIPES": swipes]
        if reports {
            app.launchEnvironment["UITEST_NOTIFICATIONS_REPORTS"] = "1"
            app.launchEnvironment["UITEST_INTERCEPT_REPORT"] = "1"
        }
        if large {
            app.launchArguments += ["-postFontSize", "24"]
            app.launchEnvironment["UITEST_DYNAMIC_TYPE_SIZE"] = "accessibilityXXXL"
        }
        app.launch(isolatedFor: self)
        let inbox = app.buttons["mainTab.inbox"]
        XCTAssertTrue(inbox.waitForExistence(timeout: 12))
        inbox.tap()
        return app
    }

    func testReportDragCancelsNavigationAndFlagTapOpensOnlyThatReport() {
        let app = launch(reports: true)
        defer { app.terminate() }
        let row = app.descendants(matching: .any)["notifications.report.334"].firstMatch
        let destination = app.staticTexts["pushFixture.reportURL"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        drag(app, left: true, across: row)
        drag(app, left: false, across: row)
        attach(app, "report-drag")
        XCTAssertFalse(destination.exists)
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.4)).tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        XCTAssertEqual(destination.label, "https://push-a.push-fixture.invalid/admin/reports/10")
        attach(app, "report-tap")
    }

    func testButtonsToggleLikeRespectBoostConfirmationAndOpenReply() {
        let app = launch()
        defer { app.terminate() }
        let like = app.buttons["notifications.favourite.360"]
        let boost = app.buttons["notifications.boost.360"]
        let reply = app.buttons["notifications.reply.360"]
        let bookmark = app.buttons["notifications.bookmark.360"]
        let more = app.buttons["notifications.more.360"]
        XCTAssertTrue(like.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(reply.isHittable && boost.isHittable && bookmark.isHittable && more.isHittable)
        XCTAssertTrue(app.buttons["notifications.reply.359"].exists)
        XCTAssertFalse(app.buttons["notifications.boost.359"].isEnabled)
        XCTAssertTrue(app.buttons["notifications.bookmark.359"].exists)
        XCTAssertTrue(app.buttons["notifications.more.359"].exists)
        XCTAssertTrue(app.buttons["notifications.reply.358"].exists)
        XCTAssertFalse(app.buttons["notifications.reply.357"].exists)
        XCTAssertFalse(app.buttons["notifications.bookmark.357"].exists)
        XCTAssertFalse(app.buttons["notifications.more.357"].exists)
        attach(app, "notification-actions")

        like.tap()
        XCTAssertTrue(like.wait(for: \.label, toEqual: "Unlike", timeout: 5))

        bookmark.tap()
        XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Remove bookmark", timeout: 5))
        bookmark.tap()
        XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Bookmark", timeout: 5))

        boost.tap()
        let dialogBoost = app.buttons["boostDialog.boost"]
        let dialogQuote = app.buttons["boostDialog.quote"]
        XCTAssertTrue(dialogBoost.waitForExistence(timeout: 5))
        XCTAssertTrue(dialogQuote.exists)
        // Dismiss without boosting leaves the boost button inactive.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        XCTAssertTrue(boost.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(boost.label, "Boost")

        boost.tap()
        XCTAssertTrue(dialogBoost.waitForExistence(timeout: 5))
        dialogBoost.tap()
        XCTAssertTrue(boost.wait(for: \.label, toEqual: "Undo boost", timeout: 5))

        more.tap()
        let copyText = app.buttons["Copy text"]
        XCTAssertTrue(copyText.waitForExistence(timeout: 5))
        copyText.tap()

        reply.tap()
        XCTAssertTrue(app.textViews["compose.textInput"].waitForExistence(timeout: 8))
        attach(app, "notification-reply")
    }

    func testDisabledSwipesCancelDragsOnReplyTextButNotTaps() {
        let app = launch()
        defer { app.terminate() }
        let body = app.buttons["Reply to you"]
        drag(app, left: true, across: body)
        assertStillInInbox(app, on: body)
        body.swipeRight(velocity: .fast)
        assertStillInInbox(app, on: body)
        XCTAssertEqual(app.buttons["notifications.favourite.360"].label, "Like")
        body.tap()
        XCTAssertTrue(app.buttons["statusDetail.quickReplyBar"].waitForExistence(timeout: 5))
    }

    func testUnassignedSwipesDoNotOpenLikedPostOrFollower() {
        let app = launch(swipes: "on")
        defer { app.terminate() }
        let targets = [("An incoming like", "statusDetail.quickReplyBar"),
                       ("notifications.action.356", "profile.moreButton")]
        XCTAssertTrue(app.buttons["Reply to you"].waitForExistence(timeout: 8))
        for (source, destination) in targets {
            let item = app.buttons[source]
            for _ in 0..<3 where !item.exists || !item.isHittable { app.swipeUp(velocity: .slow) }
            drag(app, left: true, across: item)
            assertStillInInbox(app, on: item)
            item.swipeRight(velocity: .fast)
            assertStillInInbox(app, on: item)
            item.tap()
            XCTAssertTrue(app.buttons[destination].waitForExistence(timeout: 5))
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    func testOnlyAssignedDirectionActsOnReplyText() {
        let app = launch(swipes: "on")
        defer { app.terminate() }
        app.buttons["inbox.notificationSettings"].tap()
        app.buttons["notificationSettings.swipes"].tap()
        app.buttons["notificationSwipes.reply.left"].tap()
        app.buttons["None"].firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()

        let body = app.buttons["Reply to you"]
        drag(app, left: true, across: body)
        assertStillInInbox(app, on: body)
        XCTAssertEqual(app.buttons["notifications.favourite.360"].label, "Like")
        drag(app, left: false, across: body)
        XCTAssertTrue(app.textViews["compose.textInput"].waitForExistence(timeout: 8))
    }

    private func assertStillInInbox(_ app: XCUIApplication, on item: XCUIElement) {
        XCTAssertTrue(app.buttons["inbox.filter.all"].isHittable)
        XCTAssertTrue(item.isHittable)
        XCTAssertFalse(app.textViews["compose.textInput"].exists)
    }

    private func drag(_ app: XCUIApplication, left: Bool, across target: XCUIElement? = nil) {
        let button = target ?? app.buttons["notifications.favourite.360"]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        XCTAssertTrue(button.isHittable)
        let window = app.windows.firstMatch
        let y = button.frame.midY / window.frame.height
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.78 : 0.25, dy: y))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.25 : 0.78, dy: y))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    func testNotificationSwipesToggleLikeAndReplyWithoutBlockingVerticalScroll() {
        let app = launch(swipes: "on")
        defer { app.terminate() }
        let like = app.buttons["notifications.favourite.360"]
        drag(app, left: true)
        XCTAssertTrue(like.wait(for: \.label, toEqual: "Unlike", timeout: 5))
        drag(app, left: true)
        XCTAssertTrue(like.wait(for: \.label, toEqual: "Like", timeout: 5))
        app.swipeUp()
        XCTAssertTrue(like.wait(for: \.isHittable, toEqual: false, timeout: 5))
        for _ in 0..<5 where !like.isHittable { app.swipeDown() }
        XCTAssertTrue(like.isHittable)
        drag(app, left: false)
        XCTAssertTrue(app.textViews["compose.textInput"].waitForExistence(timeout: 8))
    }

    func testNotificationSwipeDoesNotBypassBoostConfirmation() {
        let app = launch(swipes: "boost")
        defer { app.terminate() }
        drag(app, left: true)
        let alert = app.alerts["Confirm Boost"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        attach(app, "notification-swipe-confirm")
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(app.buttons["notifications.boost.360"].label, "Boost")
    }

    func testAccessibilityLayoutKeepsEveryActionReachable() {
        let app = launch(large: true)
        defer { app.terminate() }
        var previousMaxX: CGFloat?
        for action in ["reply", "boost", "favourite", "bookmark", "more"] {
            let button = app.buttons["notifications.\(action).360"]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            for _ in 0..<5 where !button.isHittable {
                app.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.9)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.width)
            if let previousMaxX { XCTAssertGreaterThanOrEqual(button.frame.minX, previousMaxX - 1) }
            previousMaxX = button.frame.maxX
        }
        attach(app, "notification-actions-accessibility")
    }

    private func attach(_ app: XCUIApplication, _ title: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = title
        shot.lifetime = .keepAlways
        add(shot)
    }
}
