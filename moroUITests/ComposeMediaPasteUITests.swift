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

    func testThreeTilesKeepFailureAndRetryVisibleInLightMode() {
        exerciseFailedTile(count: 3, style: "light", large: false)
    }

    func testFiveTilesKeepRetryAndPlaybackSeparateInDarkModeAtAX5() {
        exerciseFailedTile(count: 5, style: "dark", large: true)
    }

    func testRetryDoesNotCoverControlsInTwoAndFourTileGrids() {
        exerciseFailedTile(count: 2, style: "dark", large: false)
        exerciseFailedTile(count: 4, style: "light", large: false)
    }

    func testSixTilesKeepLongRetryAndPlaybackInSeparateColumns() {
        exerciseFailedTile(count: 6, style: "light", large: false)
    }

    private func exerciseFailedTile(count: Int, style: String, large: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_COMPOSE_MEDIA", "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_COMPOSE_MEDIA": "1", "UITEST_GRID_FAILURE": "1",
                                 "UITEST_COMPOSE_MEDIA_COUNT": String(count), "UITEST_COLOR_SCHEME": style]
        if large { app.launchEnvironment["UITEST_DYNAMIC_TYPE_SIZE"] = "accessibilityXXXL" }
        app.launch(isolatedFor: self)
        defer { app.terminate() }
        let retry = app.buttons["compose.media.retry.media-2"]
        let remove = app.buttons["compose.media.remove.media-2"]
        let message = app.staticTexts["Upload fehlgeschlagen"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        let neighbor = count == 2 ? "media-1" : "media-3"
        let alt = app.buttons["compose.media.alt.\(neighbor)"]
        let play = app.buttons["compose.media.preview.\(neighbor)"]
        let icon = CGRect(x: play.frame.midX - 23, y: play.frame.midY - 23, width: 46, height: 46)
        capture(app, "grid-\(count)-failure")
        print("GRID \(count) retry=\(retry.frame) remove=\(remove.frame) error=\(message.frame) alt=\(alt.frame) icon=\(icon)")
        // Compare physical pixels. XCUI reports some 44 pt edges as 43.999999999999986.
        let scale = app.screenshot().image.scale
        for control in [retry, remove, alt] {
            XCTAssertTrue(control.isHittable)
            XCTAssertGreaterThanOrEqual((control.frame.width * scale).rounded(), 44 * scale)
            XCTAssertGreaterThanOrEqual((control.frame.height * scale).rounded(), 44 * scale)
        }
        XCTAssertEqual(retry.label, "Erneut versuchen")
        XCTAssertTrue(message.exists)
        XCTAssertFalse(retry.frame.intersects(remove.frame))
        XCTAssertFalse(message.frame.intersects(remove.frame))
        XCTAssertFalse(message.frame.intersects(retry.frame))
        XCTAssertLessThanOrEqual(retry.frame.maxY, app.frame.maxY)
        if count > 3 {
            XCTAssertFalse(alt.frame.intersects(icon))
            XCTAssertFalse(app.buttons["compose.media.remove.media-3"].frame.intersects(icon))
        }
        XCTAssertFalse(app.buttons["compose.media.preview.media-2"].exists)
        retry.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
        XCTAssertTrue(app.buttons["compose.media.alt.media-2"].waitForExistence(timeout: 4))
        XCTAssertFalse(retry.exists)
        capture(app, "grid-\(count)-recovered")
        alt.tap()
        XCTAssertTrue(alt.wait(for: \.label, toEqual: "ALT", timeout: 3))
        play.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let close = app.buttons["imagePreview.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 4))
        close.tap()
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 3))
    }

    func testDarkUploadFailureShowsRetryInsteadOfAPreviewUntilSuccess() {
        continueAfterFailure = false
        let app = openComposer("paste-fail", style: "dark")
        defer { app.terminate() }
        pasteFromEditor(app)
        let remove = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'compose.media.remove.'")).firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        let tile = app.buttons["compose.media.preview.fixture-gif"]
        let retry = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'compose.media.retry.'")).firstMatch
        let scroll = app.scrollViews["compose.contentScroll"].firstMatch
        scroll.swipeUp()
        XCTAssertFalse(tile.exists || retry.exists)
        capture(app, "upload-progress")
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(retry.isHittable)
        XCTAssertFalse(tile.exists)
        capture(app, "upload-failure")
        XCTAssertGreaterThanOrEqual(retry.frame.width, 44)
        XCTAssertGreaterThanOrEqual(retry.frame.height, 44)
        // Sample only the inside of the capsule so the dark overlay cannot pass this check.
        if let image = retry.screenshot().image.cgImage {
            let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let core = rect.insetBy(dx: rect.width * 0.22, dy: rect.height * 0.28)
            let gray = CGContext(data: nil, width: 32, height: 12, bitsPerComponent: 8, bytesPerRow: 32,
                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            gray.draw(image.cropping(to: core)!, in: CGRect(x: 0, y: 0, width: 32, height: 12))
            let pixels = UnsafeBufferPointer(start: gray.data!.assumingMemoryBound(to: UInt8.self), count: 384)
            XCTAssertLessThan(pixels.min()!, 110)
            XCTAssertGreaterThan(pixels.max()!, 210)
        } else {
            XCTFail("Missing retry button screenshot")
        }
        retry.tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 8))
        XCTAssertFalse(retry.exists)
        capture(app, "upload-recovered")
    }

    private func openComposer(_ scenario: String, style: String, draftSuite: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_PUBLISHING", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_PUBLISH_SCENARIO": scenario,
                                 "UITEST_COLOR_SCHEME": style]
        app.launchEnvironment["UITEST_PUBLISH_DRAFT"] = draftSuite
        app.launch(isolatedFor: self)
        let open = app.buttons["publishFixture.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        XCTAssertTrue(app.textViews["compose.textInput"].waitForExistence(timeout: 8))
        return app
    }

    private func pasteFromEditor(_ app: XCUIApplication) {
        app.textViews["compose.textInput"].coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.08)).doubleTap()
        tryPasteFromMenu(app)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testReplyPlaysVideoChosenFromPhotoLibrary() {
        continueAfterFailure = false
        let app = openComposer("paste-reply-gallery", style: "dark")
        defer { app.terminate() }
        app.buttons["compose.mediaMenu"].tap()
        app.buttons["Photo Library"].tap()
        let video = app.images.matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@",
                                                   "Video,", "视频,")).firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 15), "Seed a local clip with bash scripts/seed-compose-video.sh <simulator-UDID>")
        // On iOS 26 the image describes the asset, while its enclosing cell handles taps.
        let center = CGVector(dx: video.frame.midX, dy: video.frame.midY)
        app.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
        let add = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                                                  "Add", "Add", "Add (", "添加")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8), app.debugDescription)
        add.tap()
        let tile = app.buttons["compose.media.preview.fixture-video"]
        XCTAssertTrue(tile.waitForExistence(timeout: 15), app.debugDescription)
        revealTile(tile, in: app)
        capture(app, "gallery-video-grid")
        let label = tile.label
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        assertVideoPlayback(app, name: "gallery-video")
        app.buttons["videoPreview.close"].tap()
        XCTAssertTrue(app.buttons["videoPreview.play"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews["compose.textInput"].value as? String, "Hello 👋")
        XCTAssertEqual(label, "Play video 1")
    }

    func testNativeGIFSavedDraftKeepsItsPlayActionAfterRelaunch() {
        continueAfterFailure = false
        let suite = UUID().uuidString
        let first = openComposer("paste-native", style: "light", draftSuite: suite)
        pasteFromEditor(first)
        let id = "compose.media.preview.fixture-gif"
        XCTAssertTrue(first.buttons[id].waitForExistence(timeout: 10))
        XCTAssertEqual(first.buttons[id].label, "Play GIF 1")
        first.navigationBars.buttons["Cancel"].tap()
        let save = first.alerts.buttons["Save Draft"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(first.textViews["compose.textInput"].waitForNonExistence(timeout: 8))
        first.terminate()

        let app = openComposer("paste-native", style: "light", draftSuite: suite)
        defer { app.terminate() }
        let tile = app.buttons[id]
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        revealTile(tile, in: app)
        capture(app, "reopened-gif")
        XCTAssertEqual(tile.label, "Play GIF 1")
        tile.tap()
        verifyNativePlayback(app)
    }

    func testNativeGIFChangesFramesAndReturnsToEditor() {
        continueAfterFailure = false
        let app = openComposer("paste-native", style: "dark")
        defer { app.terminate() }
        pasteFromEditor(app)
        let tile = app.buttons["compose.media.preview.fixture-gif"]
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        revealTile(tile, in: app)
        capture(app, "native-gif-grid")
        let label = tile.label
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        verifyNativePlayback(app)
        XCTAssertEqual(label, "Play GIF 1")
    }

    private func verifyNativePlayback(_ app: XCUIApplication) {
        let tile = app.buttons["compose.media.preview.fixture-gif"]
        let close = app.buttons["imagePreview.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        // The offline two-frame GIF alternates indigo and teal, outside its white center.
        var frames = Set<String>()
        for _ in 0..<12 where frames.count < 2 {
            let shot = app.screenshot()
            let image = shot.image.cgImage!
            let area = CGRect(x: image.width / 4, y: image.height / 2, width: 12, height: 12)
            let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            pixel.draw(image.cropping(to: area)!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let rgb = pixel.data!.assumingMemoryBound(to: UInt8.self)
            if rgb[2] > 150, rgb[0] < 155 {
                let frame = rgb[1] < 140 ? "indigo" : "teal"
                if frames.insert(frame).inserted {
                    let proof = XCTAttachment(screenshot: shot)
                    proof.name = "native-gif-\(frame)"
                    proof.lifetime = .keepAlways
                    add(proof)
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.14))
        }
        XCTAssertEqual(frames, ["indigo", "teal"])
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews["compose.textInput"].value as? String, "Hello 👋")
        capture(app, "native-gif-return")
    }

    private func assertVideoPlayback(_ app: XCUIApplication, name: String) {
        let play = app.buttons["videoPreview.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 6))
        let scrubber = app.descendants(matching: .any)["videoPreview.scrubber"].firstMatch
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5))
        let start = scrubber.value as? String
        XCTAssertNotNil(start)
        capture(app, "\(name)-start")
        let progressed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let current = scrubber.value as? String else { return false }
            return current != start && play.label == "Pause"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [progressed], timeout: 7), .completed)
        capture(app, "\(name)-playing")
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
        let label = tile.label
        tile.coordinate(withNormalizedOffset: CGVector(dx: keyboardShortcut ? 0.23 : 0.5, dy: 0.5)).tap()
        let close = app.buttons[reply ? "imagePreview.close" : "videoPreview.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "compose-preview-\(id)"
        shot.lifetime = .keepAlways
        add(shot)
        if !reply { assertVideoPlayback(app, name: "gifv") }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        let remove = app.buttons["compose.media.remove.\(id)"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        revealTile(tile, in: app)
        let editAlt = app.buttons["compose.media.alt.\(id)"]
        editAlt.tap()
        let altEditor = app.navigationBars["Edit Image Description"]
        XCTAssertTrue(altEditor.waitForExistence(timeout: 6), app.debugDescription)
        altEditor.buttons["Cancel"].tap()
        XCTAssertTrue(altEditor.waitForNonExistence(timeout: 5))
        remove.tap()
        XCTAssertFalse(tile.exists)
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, updated)
        editor.tap()
        editor.typeText("C")
        XCTAssertTrue((editor.value as? String ?? "").contains("C"))
        XCTAssertEqual(label, reply ? "Preview attachment 1" : "Play GIF 1")
    }
}
