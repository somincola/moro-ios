import XCTest

@MainActor
final class ComposeMinimizeUITests: XCTestCase {
    func testFullSheetMinimizeRestoreSwipeDownAndEmptyClose() {
        let app = launch()
        defer { app.terminate() }

        let newPost = app.buttons["minimizeFixture.newPost"]
        XCTAssertTrue(newPost.waitForExistence(timeout: 8))

        // 1. Empty composer closes instead of leaving an empty pill.
        newPost.tap()
        let minimizeButton = app.buttons["compose.minimizeButton"]
        XCTAssertTrue(minimizeButton.waitForExistence(timeout: 5))
        minimizeButton.tap()
        XCTAssertTrue(minimizeButton.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["compose.minimizedPill.restore"].exists)

        // 2. Non-empty composer minimizes to pill above tab bar and restores text.
        newPost.tap()
        XCTAssertTrue(minimizeButton.waitForExistence(timeout: 5))
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Keep editing after browsing")
        attach(app, "compose-full-sheet-with-minimize")

        minimizeButton.tap()
        XCTAssertTrue(minimizeButton.waitForNonExistence(timeout: 5))
        let restorePill = app.buttons["compose.minimizedPill.restore"]
        XCTAssertTrue(restorePill.waitForExistence(timeout: 5))
        XCTAssertTrue(restorePill.label.contains("Keep editing after browsing"))
        attach(app, "compose-minimized-pill-above-tabbar")

        restorePill.tap()
        XCTAssertTrue(minimizeButton.waitForExistence(timeout: 5))
        let restoredValue = (app.textViews.firstMatch.value as? String) ?? ""
        XCTAssertTrue(restoredValue.contains("Keep editing after browsing"))

        // 3. Swipe down on the full sheet minimizes without discarding.
        let navBar = app.navigationBars.firstMatch
        XCTAssertTrue(navBar.waitForExistence(timeout: 5))
        let start = navBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(restorePill.waitForExistence(timeout: 5))

        // 4. Close button on pill prompts before discarding.
        let closePill = app.buttons["compose.minimizedPill.close"]
        XCTAssertTrue(closePill.exists)
        closePill.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let discardButton = alert.buttons.element(matching: NSPredicate(format: "label CONTAINS '放弃' OR label CONTAINS 'Discard'"))
        XCTAssertTrue(discardButton.exists)
        discardButton.tap()
        XCTAssertTrue(restorePill.waitForNonExistence(timeout: 5))
    }

    func testStatusDetailQuickReplyInlineDockAndBidirectionalFullSheet() {
        let app = launch()
        defer { app.terminate() }

        let openDetail = app.buttons["minimizeFixture.openDetail"]
        XCTAssertTrue(openDetail.waitForExistence(timeout: 8))
        openDetail.tap()

        let quickReplyBar = app.buttons["statusDetail.quickReplyBar"]
        let quickReplyAvatar = app.buttons["statusDetail.quickReplyAvatar"]
        XCTAssertTrue(quickReplyBar.waitForExistence(timeout: 8))
        XCTAssertTrue(quickReplyAvatar.waitForExistence(timeout: 5))
        attach(app, "status-detail-quick-reply-bar")

        // Pre-pick alternate posting account from the avatar button.
        quickReplyAvatar.tap()
        let betaRow = app.buttons["compose.accountPicker.row.sess-beta"]
        XCTAssertTrue(betaRow.waitForExistence(timeout: 5))
        betaRow.tap()
        XCTAssertTrue(betaRow.waitForNonExistence(timeout: 5))

        // Tap quick reply bar -> launches inline dock, hides quick reply bar (no double pill).
        quickReplyBar.tap()
        let inlineExpand = app.buttons["compose.inline.expand"]
        XCTAssertTrue(inlineExpand.waitForExistence(timeout: 5))
        XCTAssertFalse(quickReplyBar.exists)

        let inlineAccount = app.buttons["compose.inline.accountButton"]
        XCTAssertTrue(inlineAccount.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "label CONTAINS 'Bob Alt'"), evaluatedWith: inlineAccount)
        waitForExpectations(timeout: 5)

        let inlineInput = inlineTextInput(in: app)
        XCTAssertTrue(inlineInput.waitForExistence(timeout: 5))
        inlineInput.tap()
        inlineInput.typeText("Inline reply from Bob")
        attach(app, "compose-inline-dock")

        // Expand from inline dock -> full sheet preserving text.
        inlineExpand.tap()
        let minimizeButton = app.buttons["compose.minimizeButton"]
        XCTAssertTrue(minimizeButton.waitForExistence(timeout: 5))
        let fullText = (app.textViews.firstMatch.value as? String) ?? ""
        XCTAssertTrue(fullText.contains("Inline reply from Bob"))

        // Dock back from full sheet -> inline dock (bidirectional).
        let optionsButton = app.buttons["compose.editorOptions"]
        XCTAssertTrue(optionsButton.waitForExistence(timeout: 5))
        optionsButton.tap()
        let dockInlineButton = app.buttons["compose.dockInline"]
        XCTAssertTrue(dockInlineButton.waitForExistence(timeout: 5))
        dockInlineButton.tap()
        XCTAssertTrue(inlineExpand.waitForExistence(timeout: 5))

        // Minimize from inline dock -> pill appears cleanly with no quick reply bar behind it.
        app.buttons["compose.inline.minimize"].tap()
        let restorePill = app.buttons["compose.minimizedPill.restore"]
        XCTAssertTrue(restorePill.waitForExistence(timeout: 5))
        XCTAssertFalse(quickReplyBar.exists)
        attach(app, "compose-minimized-pill-in-detail")

        // Restoring returns to inline dock (lastExpandedMode).
        restorePill.tap()
        XCTAssertTrue(inlineExpand.waitForExistence(timeout: 5))

        // Publish directly from inline dock as Bob Alt.
        let postButton = app.buttons["compose.inline.postButton"]
        XCTAssertTrue(postButton.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: postButton)
        waitForExpectations(timeout: 5)
        postButton.tap()
        XCTAssertTrue(inlineExpand.waitForNonExistence(timeout: 8))
        XCTAssertTrue(quickReplyBar.waitForExistence(timeout: 5))
    }

    func testConflictAlertOnDifferentTargetWhileMinimized() {
        let app = launch()
        defer { app.terminate() }

        app.buttons["minimizeFixture.replyA"].tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Draft for Charlie")

        app.buttons["compose.minimizeButton"].tap()
        XCTAssertTrue(app.buttons["compose.minimizedPill.restore"].waitForExistence(timeout: 5))

        app.buttons["minimizeFixture.replyB"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        attach(app, "compose-conflict-alert")

        let resumeButton = alert.buttons.element(matching: NSPredicate(format: "label CONTAINS '恢复当前编辑' OR label CONTAINS 'Resume'"))
        XCTAssertTrue(resumeButton.exists)
        resumeButton.tap()

        XCTAssertTrue(app.buttons["compose.minimizeButton"].waitForExistence(timeout: 5))
        let restoredText = (app.textViews.firstMatch.value as? String) ?? ""
        XCTAssertTrue(restoredText.contains("Draft for Charlie"))
    }

    // MARK: - Helpers

    private func inlineTextInput(in app: XCUIApplication) -> XCUIElement {
        let textView = app.textViews["compose.inline.textInput"]
        if textView.exists { return textView }
        return app.textFields["compose.inline.textInput"]
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_COMPOSE_MINIMIZE",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN",
        ]
        app.launch()
        return app
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
