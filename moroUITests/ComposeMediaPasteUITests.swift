import XCTest

@MainActor
final class ComposeMediaPasteUITests: XCTestCase {
    func testNewPostPastesGIFAndReturnsFromPreview() { exercisePaste(reply: false) }
    func testReplyPastesScreenshotAndReturnsFromPreview() { exercisePaste(reply: true) }

    func testTextPasteReplacesSelectionAndLeavesInsertionPointAfterText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_PUBLISHING", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_PUBLISH_SCENARIO": "paste-text"]
        app.launch(isolatedFor: self)
        defer { app.terminate() }
        let open = app.buttons["publishFixture.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let editor = app.textViews["compose.textInput"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.08)).doubleTap()
        tryPasteFromMenu(app)
        editor.typeText("!")
        XCTAssertEqual(editor.value as? String, "粘贴 text!")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'compose.media.preview.'")).firstMatch.exists)
    }

    private func tryPasteFromMenu(_ app: XCUIApplication) {
        let paste = app.menuItems["Paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 4), app.debugDescription)
        paste.tap()
    }

    private func exercisePaste(reply: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_PUBLISHING", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1",
                                 "UITEST_PUBLISH_SCENARIO": reply ? "paste-reply" : "paste"]
        app.launch(isolatedFor: self)
        defer { app.terminate() }
        let open = app.buttons["publishFixture.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let editor = app.textViews["compose.textInput"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        editor.typeText("A")
        let original = editor.value as! String
        if reply {
            // Paste from the selection menu. Attaching a screenshot must leave
            // the selected first word intact for the next character to replace.
            editor.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.08)).doubleTap()
            tryPasteFromMenu(app)
        } else {
            editor.typeKey("v", modifierFlags: .command)
        }
        let id = reply ? "fixture-photo" : "fixture-gif"
        let tile = app.buttons["compose.media.preview.\(id)"]
        XCTAssertTrue(tile.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(editor.value as? String, original)
        editor.typeText("B")
        let updated = reply ? original.replacingOccurrences(of: "Hello", with: "B")
                            : original.replacingOccurrences(of: "A", with: "AB")
        XCTAssertEqual(editor.value as? String, updated)
        for _ in 0..<3 where !tile.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(tile.isHittable)
        tile.tap()
        let close = app.buttons["imagePreview.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "compose-preview-\(id)"
        shot.lifetime = .keepAlways
        add(shot)
        close.tap()
        let remove = app.buttons["compose.media.remove.\(id)"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        XCTAssertFalse(tile.exists)
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, updated)
        editor.tap()
        editor.typeText("C")
        XCTAssertTrue((editor.value as? String ?? "").contains("C"))
    }
}
