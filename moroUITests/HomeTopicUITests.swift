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
        XCTAssertTrue(label.label.contains("来自于关注的话题"))
        XCTAssertEqual(label.label.components(separatedBy: "#").count, 3)
        XCTAssertTrue(label.label.contains("#读书"))
        XCTAssertLessThanOrEqual(label.frame.maxX, app.frame.maxX)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "#Swift")).count, 1)
        attach(app, "home-followed-topics")
    }

    func testTappingEachFollowedTopicInHeaderOpensThatHashtagTimeline() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_TIMELINE_LIVE", "UITEST_HOME_TOPICS", "UITEST_DISABLE_ANIMATIONS",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-postFontSize", "16"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_COLOR_SCHEME": "dark"]
        app.launch(isolatedFor: self)
        defer { app.terminate() }

        let header = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "来自于关注的话题")
        ).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10), app.debugDescription)

        for tag in ["Swift", "读书"] {
            let link = header.links["#\(tag)"].firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 5), "Expected link #\(tag) in \(app.debugDescription)")
            link.tap()

            XCTAssertTrue(app.navigationBars["#\(tag)"].waitForExistence(timeout: 8), app.debugDescription)
            let feedPost = app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "Topic timeline for #\(tag)")
            ).firstMatch
            XCTAssertTrue(feedPost.waitForExistence(timeout: 8), app.debugDescription)
            attach(app, "home-topic-opened-\(tag)")

            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(header.waitForExistence(timeout: 8))
        }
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
        XCTAssertTrue(label.label.contains("From followed topic"))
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
