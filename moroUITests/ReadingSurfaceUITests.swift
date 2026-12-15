import XCTest

@MainActor
final class ReadingSurfaceUITests: XCTestCase {
    private func launch(_ harness: String, size: Int, accessibility: Bool = false,
                        chinese: Bool = false, dark: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [harness, "UITEST_DISABLE_ANIMATIONS", "UITEST_LONG_NAME",
                               "-AppleLanguages", chinese ? "(zh-Hans)" : "(en)",
                               "-AppleLocale", chinese ? "zh_CN" : "en_US", "-postFontSize", "\(size)"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_COLOR_SCHEME": dark ? "dark" : "light",
                                 "UITEST_PROFILE_COMPACT_INFO": "1"]
        if accessibility { app.launchEnvironment["UITEST_DYNAMIC_TYPE_SIZE"] = "accessibilityXXXL" }
        app.launch(isolatedFor: self)
        return app
    }

    func testNotificationTextGrowsAndLongIdentitiesRemainReachable() {
        var previous: CGFloat = 0
        for (size, accessibility) in [(12, false), (16, false), (24, false), (24, true)] {
            let app = launch("UITEST_NOTIFICATION_ROW_TAPS", size: size, accessibility: accessibility,
                             chinese: size == 24, dark: accessibility)
            defer { app.terminate() }
            let excerpt = app.buttons["notification.mainStatusTap"]
            XCTAssertTrue(excerpt.waitForExistence(timeout: 10))
            XCTAssertGreaterThan(excerpt.frame.height, previous)
            previous = excerpt.frame.height
            XCTAssertLessThanOrEqual(excerpt.frame.maxX, app.frame.maxX - 15)
            attach(app, "notifications-\(size)-ax\(accessibility)")
            let actor = app.buttons["notifications.actor.reply-notification"]
            for _ in 0..<4 where !actor.isHittable { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(actor.isHittable)
            XCTAssertTrue(actor.label.contains("Albert"))
            let time = app.buttons["notifications.time.reply-notification"]
            if size == 24 {
                XCTAssertLessThanOrEqual(actor.frame.maxY, time.frame.minY + 1)
                XCTAssertGreaterThan(actor.frame.width, app.frame.width / 2)
            } else {
                XCTAssertLessThanOrEqual(actor.frame.maxX, time.frame.minX + 1)
            }
            attach(app, "notification-identity-\(size)-ax\(accessibility)")
            actor.tap()
            XCTAssertEqual(app.staticTexts["notification.tapResult"].label, "tap:profile:actor-2")
        }
    }

    func testMeasuredProfileTabsAndBiographyAtReadingSizes() {
        var previous: CGFloat = 0
        for (size, accessibility) in [(12, false), (16, false), (24, false), (24, true)] {
            let app = launch("UITEST_PROFILE_EXPERIENCE", size: size, accessibility: accessibility,
                             chinese: size == 24 && !accessibility, dark: size == 24)
            defer { app.terminate() }
            let bio = app.descendants(matching: .any).matching(identifier: "profile.bio").firstMatch
            XCTAssertTrue(bio.waitForExistence(timeout: 10))
            XCTAssertGreaterThan(bio.frame.height, previous)
            previous = bio.frame.height
            XCTAssertEqual(bio.frame.maxX, app.frame.width - 16, accuracy: 1)
            attach(app, "profile-header-\(size)-ax\(accessibility)")
            let tabs = ["posts", "replies", "media"].map { app.buttons["profile.tab.\($0)"].firstMatch }
            let bar = app.navigationBars.firstMatch
            for _ in 0..<10 {
                if tabs[0].exists, abs(tabs[0].frame.minY - bar.frame.maxY) < 1.5 { break }
                app.swipeUp()
            }
            for tab in tabs {
                XCTAssertTrue(tab.isHittable)
                XCTAssertGreaterThanOrEqual(tab.frame.height, 44)
                XCTAssertEqual(tab.frame.minY, bar.frame.maxY, accuracy: 1.5)
            }
            for (left, right) in zip(tabs, tabs.dropFirst()) {
                XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX + 1)
            }
            attach(app, "profile-tabs-\(size)-ax\(accessibility)")
            tabs[1].tap()
            XCTAssertTrue(tabs[1].isSelected)
        }
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
