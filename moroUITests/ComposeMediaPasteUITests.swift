import XCTest

@MainActor
final class ComposeMediaPasteUITests: XCTestCase {
    func testNewPostPastesGIFAndReturnsFromPreview() { exercisePaste(reply: false) }
    func testHardwareKeyboardPasteGIFAndReturnsFromPreview() { exercisePaste(reply: false, keyboardShortcut: true) }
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

    func testSeparateTextAndImagePasteKeepsBothItems() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_PUBLISHING", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_PUBLISH_SCENARIO": "paste-reply-mixed"]
        app.launch(isolatedFor: self)
        defer { app.terminate() }
        let open = app.buttons["publishFixture.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let editor = app.textViews["compose.textInput"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.08)).doubleTap()
        tryPasteFromMenu(app)
        XCTAssertTrue(app.buttons["compose.media.preview.fixture-photo"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue((editor.value as? String ?? "").contains("Mixed text\n另一个文本"))
    }

    private func tryPasteFromMenu(_ app: XCUIApplication) {
        let paste = app.menuItems["Paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 4), app.debugDescription)
        paste.tap()
    }

    private func revealTile(_ tile: XCUIElement, in app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        let scroll = app.scrollViews["compose.contentScroll"].firstMatch
        XCTAssertTrue(scroll.exists)
        for _ in 0..<3 where tile.frame.maxY > scroll.frame.maxY - 3 {
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86))
            start.press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
        }
        XCTAssertTrue(tile.isHittable)
        if keyboard.exists { XCTAssertLessThan(tile.frame.midY, keyboard.frame.minY - 44) }
    }

    private func exercisePaste(reply: Bool, keyboardShortcut: Bool = false) {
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
        if !keyboardShortcut {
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
        let updated = !keyboardShortcut ? original.replacingOccurrences(of: "Hello", with: "B")
                            : original.replacingOccurrences(of: "A", with: "AB")
        XCTAssertEqual(editor.value as? String, updated)
        revealTile(tile, in: app)
        let alt = app.buttons["compose.media.alt.\(id)"]
        XCTAssertTrue(alt.isHittable, app.debugDescription)
        XCTAssertGreaterThanOrEqual(alt.frame.width, 44)
        XCTAssertGreaterThanOrEqual(alt.frame.height, 44)
        let grid = XCTAttachment(screenshot: app.screenshot())
        grid.name = "compose-grid-\(id)"
        grid.lifetime = .keepAlways
        add(grid)
        tile.tap()
        let close = app.buttons[reply ? "imagePreview.close" : "videoPreview.close"]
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
