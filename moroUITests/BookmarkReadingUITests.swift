import XCTest

final class BookmarkReadingUITests: XCTestCase {
    @MainActor func testBookmarkReadingInLightMode() { verifyFlow(scheme: "light") }
    @MainActor func testBookmarkReadingInDarkMode() { verifyFlow(scheme: "dark") }

    @MainActor private func verifyFlow(scheme: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_BOOKMARK_READING", "UITEST_DISABLE_ANIMATIONS", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["UITEST_USE_FULL_APP"] = "1"
        app.launchEnvironment["UITEST_COLOR_SCHEME"] = scheme
        app.launchEnvironment["UITEST_BOOKMARK_RESET"] = "1"
        app.launch(isolatedFor: self)
        defer { app.terminate() }

        let firstRow = app.descendants(matching: .any)["timeline.status.b1"].firstMatch
        let secondRow = app.descendants(matching: .any)["timeline.status.b2"].firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(secondRow.waitForExistence(timeout: 5), app.debugDescription)

        // No reading-status filter button remains in the navigation bar.
        XCTAssertFalse(app.buttons["bookmarks.filter"].exists)

        // Reveal the pull-down search bar and search by hidden link target.
        revealSearchBar(in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
        search.tap()
        search.typeText("secret=1")
        XCTAssertTrue(firstRow.waitForExistence(timeout: 5))
        XCTAssertFalse(secondRow.exists)
        attach(app, "bookmarks-search-\(scheme)")
        app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "关闭", "Cancel", "Close"])).firstMatch.tap()

        // First unbookmark attempt on b2 fails (503) -> rolls back with inline error notice.
        XCTAssertTrue(secondRow.waitForExistence(timeout: 5))
        let secondBookmarkButton = app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND label == %@", "timeline.status.b2", "取消书签")
        ).firstMatch
        XCTAssertTrue(secondBookmarkButton.waitForExistence(timeout: 5), app.debugDescription)
        secondBookmarkButton.tap()
        XCTAssertTrue(app.staticTexts["bookmarks.error"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(secondRow.waitForExistence(timeout: 5))

        // Second unbookmark attempt succeeds -> removes b2 immediately and shows top toast.
        secondBookmarkButton.tap()
        XCTAssertTrue(app.staticTexts["此嘟文已从你的书签中移除"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(secondRow.waitForNonExistence(timeout: 5))

        // Auto-pagination loads b3 without resurrecting b2.
        let thirdRow = app.descendants(matching: .any)["timeline.status.b3"].firstMatch
        for _ in 0..<4 where !thirdRow.exists {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(thirdRow.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(secondRow.exists)

        // Offline restart displays cached bodies with retry button.
        app.terminate()
        app.launchEnvironment["UITEST_BOOKMARK_RESET"] = "0"
        app.launchEnvironment["UITEST_BOOKMARK_OFFLINE"] = "1"
        app.launch(isolatedFor: self)
        XCTAssertTrue(app.buttons["bookmarks.retry"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["timeline.status.b1"].firstMatch.waitForExistence(timeout: 5))
        attach(app, "bookmarks-offline-\(scheme)")
    }

    @MainActor private func revealSearchBar(in app: XCUIApplication) {
        if app.searchFields.firstMatch.exists && app.searchFields.firstMatch.isHittable { return }
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<3 where !app.searchFields.firstMatch.exists {
            scroll.swipeDown()
        }
    }

    @MainActor private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
