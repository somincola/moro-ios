import XCTest

@MainActor
final class ListMemberManagementUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testListsTabDefaultsToFirstListAndManagesMembersInSheetWithSearchAndRowLevelRetry() {
        let app = openLists(simulateSlowAdd: true)
        defer { app.terminate() }

        // Opening Lists selects the first list tab directly.
        XCTAssertTrue(app.buttons["lists.tab.nav-list"].waitForExistence(timeout: 8), app.debugDescription)

        // Open Manage Lists sheet from top-right button, then open Members for nav-list.
        tap(app.buttons["lists.manage"])
        XCTAssertTrue(app.buttons["lists.row.nav-list"].waitForExistence(timeout: 5), app.debugDescription)
        tap(app.buttons["lists.more.nav-list"])
        tap(app.buttons["Members"])

        let title = "Members of Navigation list fixture"
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
        let search = app.textFields["listMembers.search"]
        tap(search)
        search.typeText("offline")
        let searchError = app.staticTexts["Search failed"]
        XCTAssertTrue(searchError.waitForExistence(timeout: 8))
        tap(app.buttons["listMembers.clear"])
        search.typeText("push")
        let add = app.buttons["listMembers.add.dm-push-author"]
        tap(add)
        let pending = app.descendants(matching: .any)["listMembers.pending.dm-push-author"].firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 4))
        XCTAssertFalse(searchError.exists)
        let rowError = app.descendants(matching: .any)["listMembers.error.dm-push-author"].firstMatch
        XCTAssertTrue(rowError.waitForExistence(timeout: 10))
        tap(add)
        let added = app.descendants(matching: .any)["listMembers.added.dm-push-author"].firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 10))
        XCTAssertFalse(rowError.exists)
        XCTAssertTrue(app.navigationBars[title].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "list-members-search"
        screenshot.lifetime = .keepAlways
        self.add(screenshot)

        tap(app.buttons["listMembers.clear"])
        tap(app.buttons["listMembers.remove.dm-push-author"])
        XCTAssertTrue(
            app.staticTexts["No members yet"].waitForExistence(timeout: 5),
            app.debugDescription
        )
        tap(app.navigationBars[title].buttons.firstMatch)
        XCTAssertTrue(app.navigationBars["Manage Lists"].waitForExistence(timeout: 5))
    }

    func testCreationAndListMenuInManagementSheetOpenTheSameMemberPageAndSyncTabs() {
        let app = openLists()
        defer { app.terminate() }

        tap(app.buttons["lists.manage"])
        tap(app.buttons["lists.new"])
        let name = app.textFields["lists.editor.name"]
        tap(name)
        name.typeText("Book club")
        tap(app.buttons["lists.editor.save"])
        XCTAssertTrue(app.navigationBars["Members of Book club"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.textFields["listMembers.search"].exists)
        tap(app.navigationBars["Members of Book club"].buttons.firstMatch)
        XCTAssertTrue(app.buttons["lists.row.created-list"].waitForExistence(timeout: 5))

        tap(app.buttons["lists.more.nav-list"])
        tap(app.buttons["Members"])
        XCTAssertTrue(app.navigationBars["Members of Navigation list fixture"].waitForExistence(timeout: 5))
        tap(app.navigationBars["Members of Navigation list fixture"].buttons.firstMatch)
        XCTAssertTrue(app.navigationBars["Manage Lists"].waitForExistence(timeout: 5))

        // Tapping a row in Manage Lists selects it and dismisses the sheet back to the tabbed Lists view.
        tap(app.buttons["lists.row.created-list"])
        XCTAssertTrue(app.buttons["lists.tab.created-list"].waitForExistence(timeout: 5))
    }

    private func openLists(simulateSlowAdd: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_PUSH_OPEN", "UITEST_DISABLE_ANIMATIONS", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["UITEST_PUSH_SCENARIO"] = "inbox"
        if simulateSlowAdd {
            app.launchEnvironment["UITEST_LIST_FAIL_ADD"] = "1"
            app.launchEnvironment["UITEST_LIST_ADD_DELAY"] = "3"
        }
        app.launch(isolatedFor: self)
        tap(app.buttons["mainTab.home"])
        tap(app.buttons["Timeline switcher"])
        tap(app.buttons["Lists"])
        return app
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), file: file, line: line)
        element.tap()
    }
}
