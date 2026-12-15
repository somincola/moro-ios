import XCTest

@MainActor
final class HomeTopicUITests: XCTestCase {
    func testOnlyMatchedHomeRowNamesEachFollowedTagOnce() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_TIMELINE_LIVE", "UITEST_HOME_TOPICS", "UITEST_DISABLE_ANIMATIONS",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-postFontSize", "24"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_COLOR_SCHEME": "dark"]
        app.launch(isolatedFor: self)
        defer { app.terminate() }
        let label = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "#Swift")).firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        XCTAssertEqual(label.label.components(separatedBy: "#").count, 3)
        XCTAssertTrue(label.label.contains("#读书"))
        XCTAssertLessThanOrEqual(label.frame.maxX, app.frame.maxX)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "#Swift")).count, 1)
        attach(app, "home-followed-topics")
    }

    func testManyMatchesUseTwoLinesAtMostAndRemainAccessible() {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_TIMELINE_LIVE", "UITEST_HOME_TOPICS", "UITEST_MANY_TOPICS",
                               "-AppleLanguages", "(en)", "-postFontSize", "24",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_DYNAMIC_TYPE_SIZE": "accessibilityXXXL"]
        app.launch(isolatedFor: self)
        defer { app.terminate() }
        let label = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "#Topic6")).firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        XCTAssertTrue(label.label.contains("#Topic6"))
        XCTAssertLessThanOrEqual(label.frame.height, 110)
        attach(app, "home-many-topics-ax5")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
