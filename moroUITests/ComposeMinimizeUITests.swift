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
        alert.buttons["取消"].tap()
        XCTAssertTrue(restorePill.waitForExistence(timeout: 5))
        closePill.tap()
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
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        // The incoming Dock must already own focus, without an extra tap.
        inlineInput.typeText("!")
        XCTAssertTrue((inlineInput.value as? String ?? "").contains("Inline reply from Bob!"))

        // Minimize from inline dock -> pill appears cleanly with no quick reply bar behind it.
        app.buttons["compose.inline.minimize"].tap()
        let restorePill = app.buttons["compose.minimizedPill.restore"]
        XCTAssertTrue(restorePill.waitForExistence(timeout: 5))
        XCTAssertFalse(quickReplyBar.exists)
        attach(app, "compose-minimized-pill-in-detail")

        // Restoring returns to inline dock (lastExpandedMode).
        restorePill.tap()
        XCTAssertTrue(inlineExpand.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue((inlineInput.value as? String ?? "").contains("Inline reply from Bob!"))

        // Publish directly from inline dock as Bob Alt.
        let postButton = app.buttons["compose.inline.postButton"]
        XCTAssertTrue(postButton.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: postButton)
        waitForExpectations(timeout: 5)
        postButton.tap()
        XCTAssertTrue(inlineExpand.waitForNonExistence(timeout: 8))
        XCTAssertTrue(quickReplyBar.waitForExistence(timeout: 5))
    }

    func testExpandingQuickReplyKeepsInsertionPointInsideText() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }
        let open = app.buttons["minimizeFixture.openDetail"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
        let bar = app.buttons["statusDetail.quickReplyBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 8))
        bar.tap()
        let expand = app.buttons["compose.inline.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 8))
        let inline = inlineTextInput(in: app)
        XCTAssertTrue(inline.waitForExistence(timeout: 5))
        inline.tap()
        inline.typeText("first second 1234")
        inline.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.5)).tap()
        inline.typeText("X")
        let before = try XCTUnwrap(inline.value as? String)
        XCTAssertTrue(before.contains("X") && !before.hasSuffix("X"))

        expand.tap()
        let full = app.textViews["compose.textInput"]
        XCTAssertTrue(full.waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(full.value as? String, before)
        full.typeText("Y")
        XCTAssertEqual(full.value as? String, before.replacingOccurrences(of: "X", with: "XY"))
    }

    func testExpandingDockKeepsSelectedWordForReplacement() {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }
        let open = app.buttons["minimizeFixture.newPost"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
        let full = app.textViews["compose.textInput"]
        XCTAssertTrue(full.waitForExistence(timeout: 8))
        full.tap()
        full.typeText("Hello world")
        app.buttons["compose.editorOptions"].tap()
        let dock = app.buttons["compose.dockInline"]
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        dock.tap()
        let expand = app.buttons["compose.inline.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 8))
        let inline = inlineTextInput(in: app)
        XCTAssertTrue(inline.waitForExistence(timeout: 5))
        inline.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.5)).doubleTap()
        expand.tap()
        XCTAssertTrue(full.waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        full.typeText("Goodbye")
        XCTAssertEqual(full.value as? String, "Goodbye world")
    }

    func testRotatingActiveDockPromotesSameDraftToFullEditor() {
        let app = launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let open = app.buttons["minimizeFixture.openDetail"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
        let bar = app.buttons["statusDetail.quickReplyBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 8))
        bar.tap()
        let input = inlineTextInput(in: app)
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText("Rotation draft")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["compose.minimizeButton"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS 'Rotation draft'"))
            .firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["compose.inline.expand"].exists)
        attach(app, "compose-landscape-promoted")
    }

    func testNewReplyDuringSheetDismissalOpensWithKeyboardFocus() {
        continueAfterFailure = false
        let app = launch(extraArguments: ["UITEST_COMPOSE_REPLY_DURING_DISMISSAL"])
        defer { app.terminate() }
        let open = app.buttons["minimizeFixture.newPost"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
        let minimize = app.buttons["compose.minimizeButton"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        minimize.tap()

        let editor = app.textViews["compose.textInput"]
        expectation(for: NSPredicate(format: "exists == true AND value CONTAINS '@dana'"), evaluatedWith: editor)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        editor.typeText("New reply")
        XCTAssertTrue((editor.value as? String ?? "").contains("@dana New reply"))
        XCTAssertFalse(app.buttons["compose.minimizedPill.restore"].exists)
    }

    func testAccountSwitchAlertCancelsThenDiscardsOnlyAfterConfirmation() {
        continueAfterFailure = false
        let app = launch(extraArguments: ["UITEST_COMPOSE_SWITCH_WHILE_EDITING"])
        defer { app.terminate() }
        let changeAccount = app.buttons["minimizeFixture.changeAccount"]
        XCTAssertTrue(changeAccount.waitForExistence(timeout: 8))
        changeAccount.tap()
        app.alerts.firstMatch.buttons["取消"].tap()
        let restore = app.buttons["compose.minimizedPill.restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        changeAccount.tap()
        app.alerts.firstMatch.buttons["放弃并切换"].tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))
    }

    func testConflictAlertOnDifferentTargetWhileMinimized() {
        checkConflict(action: "恢复当前编辑", keepsOriginal: true)
    }

    func testCancelConflictKeepsOriginalReplyMinimized() {
        checkConflict(action: "取消", keepsOriginal: true)
    }

    func testSaveAndStartNewOpensIncomingReply() {
        checkConflict(action: "保存草稿并新建", keepsOriginal: false)
    }

    func testDiscardAndStartNewOpensIncomingReply() {
        checkConflict(action: "放弃并新建", keepsOriginal: false)
    }

    // MARK: - Helpers

    private func checkConflict(action: String, keepsOriginal: Bool) {
        continueAfterFailure = false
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

        alert.buttons[action].tap()
        if action == "取消" {
            let restore = app.buttons["compose.minimizedPill.restore"]
            XCTAssertTrue(restore.waitForExistence(timeout: 5))
            restore.tap()
        }

        XCTAssertTrue(app.buttons["compose.minimizeButton"].waitForExistence(timeout: 5))
        let restoredText = (app.textViews.firstMatch.value as? String) ?? ""
        XCTAssertTrue(restoredText.contains(keepsOriginal ? "@charlie" : "@dana"))
        XCTAssertEqual(restoredText.contains("Draft for Charlie"), keepsOriginal)
    }

    private func inlineTextInput(in app: XCUIApplication) -> XCUIElement {
        let textView = app.textViews["compose.inline.textInput"]
        if textView.exists { return textView }
        return app.textFields["compose.inline.textInput"]
    }

    private func launch(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_COMPOSE_MINIMIZE",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN",
        ] + extraArguments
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
