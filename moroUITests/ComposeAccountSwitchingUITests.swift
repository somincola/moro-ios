import XCTest

@MainActor
final class ComposeAccountSwitchingUITests: XCTestCase {
    func testTapAvatarSwitchesPostingAccountPublishesToAltWithoutChangingGlobalAccount() {
        let app = launch()
        defer { app.terminate() }

        let avatarButton = app.buttons["compose.accountAvatarButton"]
        XCTAssertTrue(avatarButton.waitForExistence(timeout: 8))
        XCTAssertTrue(avatarButton.label.contains("Alice Main"))

        let counter = app.staticTexts["compose.characterCounter"]
        XCTAssertTrue(counter.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "value CONTAINS '2,000' OR value CONTAINS '2000'"), evaluatedWith: counter)
        waitForExpectations(timeout: 5)

        // Tap avatar -> compact bottom account picker sheet opens.
        avatarButton.tap()
        let betaRow = app.buttons["compose.accountPicker.row.sess-beta"]
        XCTAssertTrue(betaRow.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["compose.accountPicker.row.sess-alpha"].exists)
        XCTAssertTrue(betaRow.label.contains("Bob Alt"))
        XCTAssertTrue(betaRow.label.contains("@bob@beta-"))
        attach(app, "compose-account-picker-sheet")

        // Select Bob Alt -> sheet closes, avatar updates, defaults & limits update.
        betaRow.tap()
        XCTAssertTrue(betaRow.waitForNonExistence(timeout: 5))
        XCTAssertTrue(avatarButton.label.contains("Bob Alt"))

        expectation(for: NSPredicate(format: "value == '0/500'"), evaluatedWith: counter)
        waitForExpectations(timeout: 5)
        attach(app, "compose-switched-to-alt-account")

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Hello from alt account")

        let post = app.composePostButton
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        post.tap()

        // Composer dismisses, post went strictly to Beta, global account & feed remain Alice.
        XCTAssertTrue(post.waitForNonExistence(timeout: 10))
        let globalAccount = app.staticTexts["accountSwitchFixture.globalAccount"]
        XCTAssertTrue(globalAccount.waitForExistence(timeout: 5))
        XCTAssertEqual(globalAccount.label, "Global account: @alice")
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.postCounts"].label, "Alpha posts: 0; Beta posts: 1")
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.feedUpdates"].label, "Global feed updates: 0")
    }

    func testMultiAccountDraftsSheetSwitchesScopeAndRestoresAltDraftIntoAltAccount() {
        let app = launch()
        defer { app.terminate() }

        let draftsButton = app.buttons["compose.destination.drafts"]
        XCTAssertTrue(draftsButton.waitForExistence(timeout: 8))
        draftsButton.tap()

        let currentTab = app.buttons["compose.drafts.tab.current"]
        let allTab = app.buttons["compose.drafts.tab.all"]
        XCTAssertTrue(currentTab.waitForExistence(timeout: 5))
        XCTAssertTrue(allTab.exists)

        // Current account scope only shows Alpha's draft.
        XCTAssertTrue(app.staticTexts["Draft on Alpha"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Draft on Beta"].exists)
        attach(app, "compose-drafts-current-account")

        // All accounts scope shows both drafts with owner indicator on Beta.
        allTab.tap()
        let betaDraft = app.staticTexts["Draft on Beta"]
        XCTAssertTrue(betaDraft.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["@bob"].exists)
        attach(app, "compose-drafts-all-accounts")

        // Tapping Beta's draft restores it and automatically switches composer to Bob Alt.
        betaDraft.tap()
        XCTAssertTrue(allTab.waitForNonExistence(timeout: 5))

        let avatarButton = app.buttons["compose.accountAvatarButton"]
        XCTAssertTrue(avatarButton.waitForExistence(timeout: 5))
        XCTAssertTrue(avatarButton.label.contains("Bob Alt"))

        let post = app.composePostButton
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        post.tap()

        XCTAssertTrue(post.waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.globalAccount"].label, "Global account: @alice")
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.postCounts"].label, "Alpha posts: 0; Beta posts: 1")
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.feedUpdates"].label, "Global feed updates: 0")
    }

    func testReplyAccountSwitchResolvesRemotePostRewritesMentionsAndPublishesToAlt() {
        let app = launch(openCompose: false)
        defer { app.terminate() }

        let openReply = app.buttons["accountSwitchFixture.openReply"]
        XCTAssertTrue(openReply.waitForExistence(timeout: 10))
        openReply.tap()

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, "@charlie ")

        let avatarButton = app.buttons["compose.accountAvatarButton"]
        XCTAssertTrue(avatarButton.waitForExistence(timeout: 5))
        avatarButton.tap()

        let betaRow = app.buttons["compose.accountPicker.row.sess-beta"]
        XCTAssertTrue(betaRow.waitForExistence(timeout: 5))
        betaRow.tap()
        XCTAssertTrue(betaRow.waitForNonExistence(timeout: 5))

        // Local @charlie must qualify with Alpha host once switched to Beta.
        let editorText = (editor.value as? String) ?? ""
        XCTAssertTrue(editorText.contains("@charlie@alpha-"), "Unexpected reply mention text: \(editorText)")
        attach(app, "compose-reply-switched-to-alt")

        editor.tap()
        editor.typeText("Checking in from Beta")

        let post = app.composePostButton
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: post)
        waitForExpectations(timeout: 6)
        post.tap()

        XCTAssertTrue(post.waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.postCounts"].label, "Alpha posts: 0; Beta posts: 1")
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.betaReplyTarget"].label, "Beta reply target: beta-resolved-101")
    }

    func testLongPressLikeOpensMultiAccountSheetAndRespectsSettingsToggle() {
        let app = launch(openCompose: false)
        defer { app.terminate() }

        let likeButton = app.buttons["accountSwitchFixture.favourite.post"]
        XCTAssertTrue(likeButton.waitForExistence(timeout: 10))

        // Long press Like with setting enabled -> opens MultiAccountActionSheet.
        likeButton.press(forDuration: 0.6)
        let betaRow = app.buttons["multiAccountAction.row.sess-beta"]
        XCTAssertTrue(betaRow.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["multiAccountAction.row.sess-alpha"].exists)
        attach(app, "multi-account-like-sheet-before")

        betaRow.tap()
        expectation(
            for: NSPredicate(format: "value CONTAINS 'Favourited'"),
            evaluatedWith: betaRow
        )
        waitForExpectations(timeout: 6)
        attach(app, "multi-account-like-sheet-after")

        // Dismiss Tier 1 floating sheet by tapping backdrop above it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        XCTAssertTrue(betaRow.waitForNonExistence(timeout: 5))

        // Disable toolbar long-press via toggle and confirm long-press no longer opens the sheet.
        let toggle = app.buttons["accountSwitchFixture.toggleLongPress"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        XCTAssertEqual(toggle.label, "Long-Press: Off")

        likeButton.press(forDuration: 0.6)
        XCTAssertFalse(betaRow.waitForExistence(timeout: 1.5))
    }

    func testLongPressBookmarkAndReplyOpenMultiAccountSheetsAndActAsAlt() {
        let app = launch(openCompose: false)
        defer { app.terminate() }

        // 1. Long press Bookmark -> opens MultiAccountActionSheet and bookmarks strictly on Beta.
        let bookmarkButton = app.buttons["accountSwitchFixture.bookmark.post"]
        XCTAssertTrue(bookmarkButton.waitForExistence(timeout: 10))
        bookmarkButton.press(forDuration: 0.6)

        let betaBookmarkRow = app.buttons["multiAccountAction.row.sess-beta"]
        XCTAssertTrue(betaBookmarkRow.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["multiAccountAction.row.sess-alpha"].exists)
        betaBookmarkRow.tap()
        expectation(
            for: NSPredicate(format: "value CONTAINS 'Bookmarked'"),
            evaluatedWith: betaBookmarkRow
        )
        waitForExpectations(timeout: 6)
        attach(app, "multi-account-bookmark-sheet")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        XCTAssertTrue(betaBookmarkRow.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.bookmarkCounts"].label, "Alpha bookmarks: 0; Beta bookmarks: 1")

        // 2. Long press Reply -> opens ComposeAccountPickerSheet with reply header and opens composer directly as Beta.
        let replyButton = app.buttons["accountSwitchFixture.reply.post"]
        XCTAssertTrue(replyButton.waitForExistence(timeout: 5))
        replyButton.press(forDuration: 0.6)

        let betaReplyRow = app.buttons["compose.accountPicker.row.sess-beta"]
        XCTAssertTrue(betaReplyRow.waitForExistence(timeout: 6))
        attach(app, "multi-account-reply-picker-sheet")
        betaReplyRow.tap()
        XCTAssertTrue(betaReplyRow.waitForNonExistence(timeout: 5))

        let avatarButton = app.buttons["compose.accountAvatarButton"]
        XCTAssertTrue(avatarButton.waitForExistence(timeout: 8))
        XCTAssertTrue(avatarButton.label.contains("Bob Alt"))

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        expectation(
            for: NSPredicate(format: "value CONTAINS '@charlie@alpha-'"),
            evaluatedWith: editor
        )
        waitForExpectations(timeout: 6)
        attach(app, "compose-long-press-reply-as-alt")

        editor.tap()
        editor.typeText("Long press reply from Beta")

        let post = app.composePostButton
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: post)
        waitForExpectations(timeout: 6)
        post.tap()

        XCTAssertTrue(post.waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.globalAccount"].label, "Global account: @alice")
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.postCounts"].label, "Alpha posts: 0; Beta posts: 1")
        XCTAssertEqual(app.staticTexts["accountSwitchFixture.betaReplyTarget"].label, "Beta reply target: beta-resolved-101")
    }

    private func launch(openCompose: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_COMPOSE_ACCOUNT_SWITCH",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1"]
        app.launch(isolatedFor: self)

        if openCompose {
            let open = app.buttons["accountSwitchFixture.open"]
            XCTAssertTrue(open.waitForExistence(timeout: 10))
            open.tap()
        }
        return app
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
