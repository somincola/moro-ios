import XCTest

@MainActor
final class NotificationInteractionUITests: XCTestCase {
    private func launch(large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_PUSH_OPEN", "UITEST_DISABLE_ANIMATIONS", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US", "-askBeforeBoostingAPost", "YES"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_PUSH_SCENARIO": "inbox",
                                 "UITEST_NOTIFICATION_ACTIONS": "1"]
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

    func testButtonsToggleLikeRespectBoostConfirmationAndOpenReply() {
        let app = launch()
        defer { app.terminate() }
        let like = app.buttons["notifications.favourite.360"]
        let boost = app.buttons["notifications.boost.360"]
        let reply = app.buttons["notifications.reply.360"]
        XCTAssertTrue(like.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(reply.isHittable && boost.isHittable)
        XCTAssertTrue(app.buttons["notifications.reply.359"].exists)
        XCTAssertTrue(app.buttons["notifications.reply.358"].exists)
        XCTAssertFalse(app.buttons["notifications.reply.357"].exists)
        attach(app, "notification-actions")
        like.tap()
        XCTAssertTrue(like.wait(for: \.label, toEqual: "Unlike", timeout: 5))
        boost.tap()
        let alert = app.alerts["Confirm Boost"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(boost.label, "Boost")
        boost.tap()
        alert.buttons["Boost"].tap()
        XCTAssertTrue(boost.wait(for: \.label, toEqual: "Undo boost", timeout: 5))
        reply.tap()
        XCTAssertTrue(app.textViews["compose.textInput"].waitForExistence(timeout: 8))
        attach(app, "notification-reply")
    }

    func testAccessibilityLayoutKeepsEveryActionReachable() {
        let app = launch(large: true)
        defer { app.terminate() }
        var previous: CGFloat?
        for action in ["reply", "boost", "favourite"] {
            let button = app.buttons["notifications.\(action).360"]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            for _ in 0..<5 where !button.isHittable {
                app.swipeUp(velocity: .slow)
                previous = nil
            }
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.width)
            if let previous { XCTAssertGreaterThanOrEqual(button.frame.minY, previous - 1) }
            previous = button.frame.maxY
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
