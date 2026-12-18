import UIKit
import XCTest

@MainActor
final class ReadingSurfaceUITests: XCTestCase {
    private func launch(_ harness: String, size: Int, accessibility: Bool = false,
                        language: String = "en", dark: Bool = false, linkedBio: Bool = false,
                        relationship: String? = nil, animations: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        let locale = ["zh-Hans": "zh_CN", "de": "de_DE"][language] ?? "en_US"
        app.launchArguments = [harness, "UITEST_DISABLE_ANIMATIONS", "UITEST_LONG_NAME",
                               "-AppleLanguages", "(\(language))", "-AppleLocale", locale, "-postFontSize", "\(size)"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_COLOR_SCHEME": dark ? "dark" : "light",
                                 "UITEST_PROFILE_COMPACT_INFO": "1"]
        if accessibility { app.launchEnvironment["UITEST_DYNAMIC_TYPE_SIZE"] = "accessibilityXXXL" }
        if let relationship {
            app.launchEnvironment["UITEST_OTHER_PROFILE"] = "1"
            app.launchEnvironment["UITEST_PROFILE_RELATIONSHIP"] = relationship
        }
        if animations { app.launchArguments.removeAll { $0 == "UITEST_DISABLE_ANIMATIONS" } }
        if linkedBio { app.launchArguments.append("UITEST_PROFILE_BIO_LINK") }
        app.launch(isolatedFor: self)
        return app
    }

    func testVisitorActionsHaveFullHitAreasAtAX5() {
        for state in ["following", "notFollowing", "requested"] {
            let app = launch("UITEST_PROFILE_EXPERIENCE", size: 24, accessibility: true,
                             language: "de", relationship: state, animations: true)
            defer { app.terminate() }
            let controls = (state == "following" ? ["notificationToggle", "reblogToggle", "follow"] : ["follow"])
                .map { app.buttons["profile.\($0)"] }
            XCTAssertTrue(controls.last!.wait(for: \.isHittable, toEqual: true, timeout: 10))
            attach(app, "visitor-ax5-\(state)")
            for button in controls {
                XCTAssertTrue(button.isHittable)
                XCTAssertGreaterThanOrEqual(button.frame.height, 44)
                XCTAssertGreaterThanOrEqual(button.frame.width, 44)
                XCTAssertGreaterThanOrEqual(button.frame.minX, 15)
                XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX - 15)
            }
            for pair in zip(controls, controls.dropFirst()) {
                XCTAssertFalse(pair.0.frame.insetBy(dx: 1, dy: 1).intersects(pair.1.frame))
            }
            if state == "notFollowing" {
                controls[0].tap()
                XCTAssertTrue(app.buttons["profile.notificationToggle"].waitForExistence(timeout: 6))
            }
        }
    }

    func testNotificationTextGrowsAndLongIdentitiesRemainReachable() {
        var previous: CGFloat = 0
        for (size, accessibility) in [(12, false), (16, false), (24, false), (24, true)] {
            let app = launch("UITEST_NOTIFICATION_ROW_TAPS", size: size, accessibility: accessibility,
                             language: size == 24 ? "zh-Hans" : "en", dark: accessibility)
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
                             language: size == 24 && !accessibility ? "zh-Hans" : "en", dark: size == 24)
            defer { app.terminate() }
            let bio = app.descendants(matching: .any).matching(identifier: "profile.bio").firstMatch
            XCTAssertTrue(bio.waitForExistence(timeout: 10))
            XCTAssertGreaterThan(bio.frame.height, previous)
            previous = bio.frame.height
            XCTAssertEqual(bio.frame.maxX, app.frame.width - 16, accuracy: 1)
            if !accessibility {
                let edit = app.buttons["profile.editButton"]
                XCTAssertTrue(edit.isHittable)
                XCTAssertEqual(edit.frame.height, 44, accuracy: 1)
                XCTAssertEqual(edit.frame.maxX, app.frame.maxX - 16, accuracy: 1)
            }
            attach(app, "profile-header-\(size)-ax\(accessibility)")
            let tabs = ["posts", "replies", "media"].map { app.buttons["profile.tab.\($0)"].firstMatch }
            let bar = app.navigationBars.firstMatch
            if size == 24 {
                app.revealProfileBottom(of: bio, above: tabs[0])
                XCTAssertTrue((bio.value as? String ?? "").contains("nice to meet you all! 👋"))
                attach(app, "profile-plain-bio-ax\(accessibility)")
            }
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

    func testRotationBeforePinningPreservesTheLastProfileField() {
        checkCollapseAndRotation(post: 500, readDeeply: false)
    }

    func testRotationAfterCollapsingLaterPostPreservesTheReadingPosition() {
        checkCollapseAndRotation(post: 496, readDeeply: true)
    }

    private func checkCollapseAndRotation(post: Int, readDeeply: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_PROFILE_EXPERIENCE", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-postFontSize", "16"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_PROFILE_COMPACT_INFO": "1",
                                 "UITEST_PROFILE_LONG_TABS": "1", "UITEST_COLLAPSIBLE_POST": String(post)]
        app.launch(isolatedFor: self)
        defer { XCUIDevice.shared.orientation = .portrait; app.terminate() }
        // iOS 18 exposes the inline link as part of the text, iOS 26 as a separate link.
        let expand: XCUIElement
        if #available(iOS 26, *) {
            expand = app.links["moro-post-collapse://expand/\(post)"].firstMatch
        } else {
            expand = app.staticTexts.matching(NSPredicate(
                format: "identifier == %@ AND label ENDSWITH 'Show more'", "timeline.status.\(post)"
            )).firstMatch
        }
        XCTAssertTrue(app.buttons["profile.editButton"].waitForExistence(timeout: 12))
        // Keep the collapsed link well clear of the bottom tab bar so expanding it reveals
        // enough body height above the bar for the floating collapse pill.
        let maxExpandBottom = app.frame.maxY - 140
        for _ in 0..<12 where !expand.exists || !expand.isHittable ||
            expand.frame.maxY > maxExpandBottom {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.73))
            start.press(forDuration: 0.07, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)),
                        withVelocity: .slow, thenHoldForDuration: 0.18)
        }
        XCTAssertTrue(expand.isHittable)
        if #available(iOS 26, *) {
            expand.tap()
        } else {
            expand.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.91)).tap()
        }
        if readDeeply {
            for _ in 0..<2 { app.swipeUp(velocity: .slow) }
            XCTAssertFalse(app.staticTexts["timeline.status.100"].firstMatch.isHittable)
        }
        let pill = app.buttons["post.textCollapse.floatingPill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        attach(app, "profile-expanded")
        pill.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertTrue(expand.isHittable)
        let y = expand.frame.midY
        let lastField = app.staticTexts["somlar.com"].firstMatch
        if !readDeeply { XCTAssertTrue(lastField.isHittable) }
        attach(app, "profile-folded")
        rotateAndReturn(app)
        attach(app, "profile-refolded")
        XCTAssertTrue(expand.waitForExistence(timeout: 4))
        XCTAssertTrue(expand.isHittable)
        print("PROFILE post=\(post) before=\(y) after=\(expand.frame.midY)")
        XCTAssertEqual(expand.frame.midY, y, accuracy: 8)
        if !readDeeply { XCTAssertTrue(lastField.isHittable) }
    }

    func testStatusBarReturnToTopSurvivesRotationAfterReadingPinnedPosts() {
        let app = launch("UITEST_PROFILE_EXPERIENCE", size: 16, animations: true)
        addTeardownBlock { @MainActor in
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
        let edit = app.buttons["profile.editButton"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        let y = edit.frame.minY
        let tab = app.buttons["profile.tab.posts"].firstMatch
        for _ in 0..<5 where !tab.exists || tab.frame.minY > app.navigationBars.firstMatch.frame.maxY + 2 {
            app.swipeUp()
        }
        XCTAssertFalse(edit.isHittable)
        app.swipeUp(velocity: .slow)
        attach(app, "profile-reading-pinned")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.013)).tap()
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(edit.frame.minY, y, accuracy: 2)
        attach(app, "profile-statusbar-top")
        rotateAndReturn(app)
        attach(app, "profile-statusbar-return")
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(edit.frame.minY, y, accuracy: 2)
    }

    private func rotateAndReturn(_ app: XCUIApplication) {
        // The rotation notification arrives before the final window frame on iOS 18.
        let portrait = app.frame.size
        func rotate(to orientation: UIDeviceOrientation, expected: CGSize) {
            XCUIDevice.shared.orientation = orientation
            let sized = NSPredicate { _, _ in app.frame.size == expected }
            let wait = XCTNSPredicateExpectation(predicate: sized, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 5), .completed)
            XCTAssertEqual(app.frame.size, expected)
        }
        rotate(to: .landscapeLeft, expected: CGSize(width: portrait.height, height: portrait.width))
        attach(app, "profile-landscape")
        rotate(to: .portrait, expected: portrait)
    }

    func testGermanAX5TabsFitWholeWordsAcrossRotationAndRetainedPages() {
        let app = launch("UITEST_PROFILE_EXPERIENCE", size: 24, accessibility: true,
                         language: "de", animations: true)
        addTeardownBlock { @MainActor in
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
        let tabs = ["posts", "replies", "media"].map { app.buttons["profile.tab.\($0)"].firstMatch }
        let bar = app.navigationBars.firstMatch
        func checkPinned(_ name: String) {
            let aligned = NSPredicate { _, _ in
                abs(tabs[0].frame.minY - app.navigationBars.firstMatch.frame.maxY) <= 2
            }
            let result = XCTWaiter.wait(for: [expectation(for: aligned, evaluatedWith: app)], timeout: 5)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertEqual(tabs[0].frame.minY, app.navigationBars.firstMatch.frame.maxY, accuracy: 2, name)
            XCTAssertEqual(result, .completed, name)
            let controls = app.buttons.matching(identifier: "profile.tab.posts")
            let active = controls.firstMatch
            if !active.wait(for: \.isHittable, toEqual: true, timeout: 3) {
                let debug = XCTAttachment(string: app.debugDescription)
                debug.name = "accessibility-\(name)"
                debug.lifetime = .keepAlways
                add(debug)
                XCTFail("\(name) \(controls.count) \(active.frame) in \(app.frame) selected=\(active.isSelected)")
            }
        }
        XCTAssertTrue(tabs[0].waitForExistence(timeout: 10))
        for _ in 0..<10 where tabs[0].frame.minY > bar.frame.maxY + 2 { app.swipeUp() }
        for button in tabs {
            XCTAssertTrue(button.isHittable)
            let font = UIFont.systemFont(ofSize: 30 * 0.78, weight: .semibold)
            let width = (button.label as NSString).size(withAttributes: [.font: font]).width
            XCTAssertGreaterThanOrEqual(button.frame.width + 1, width)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX - 15)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            XCTAssertLessThan(button.frame.height, 80)
        }
        checkPinned("profile-german-ax5-tabs")
        let posts = [100, 99, 98].map { app.staticTexts["timeline.status.\($0)"].firstMatch }
        guard let marker = posts.first(where: { $0.exists && $0.isHittable && $0.frame.midY > tabs[0].frame.maxY }) else {
            return XCTFail("No visible post to verify after rotation")
        }
        let originalY = marker.frame.minY
        tabs[1].tap()
        XCTAssertTrue(tabs[1].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertTrue(tabs[0].wait(for: \.isHittable, toEqual: true, timeout: 5))
        tabs[0].tap()
        XCTAssertTrue(tabs[0].wait(for: \.isSelected, toEqual: true, timeout: 5))
        checkPinned("profile-german-ax5-landscape")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertLessThan(app.frame.width, app.frame.height)
        checkPinned("profile-german-ax5-return")
        let restored = NSPredicate { _, _ in
            marker.exists && marker.isHittable && abs(marker.frame.minY - originalY) < 8
        }
        let result = XCTWaiter.wait(for: [expectation(for: restored, evaluatedWith: app)], timeout: 5)
        attach(app, "profile-german-ax5-depth")
        XCTAssertEqual(result, .completed, "\(marker.identifier) expected y=\(originalY), got \(marker.frame.minY)")
    }

    func testEditProfileFitsAndOpensAtAccessibilityXXXL() {
        checkEditProfile(language: "en", title: "Edit Profile")
        checkEditProfile(language: "de", title: "Profil bearbeiten")
    }

    private func checkEditProfile(language: String, title: String) {
        let app = launch("UITEST_PROFILE_EXPERIENCE", size: 24, accessibility: true,
                         language: language, dark: language == "en")
        defer { app.terminate() }
        let edit = app.buttons["profile.editButton"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertEqual(edit.label, title)
        let frame = edit.frame
        attach(app, "profile-edit-ax-\(language)")
        XCTAssertGreaterThanOrEqual(frame.height, 44)
        XCTAssertGreaterThanOrEqual(frame.minX, 15)
        XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX - 15)
        // The accessibility label is complete even if SwiftUI draws an ellipsis.
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let size = min(26, UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).pointSize)
        let font = UIFont.systemFont(ofSize: size, weight: .semibold)
        let required = (title as NSString).boundingRect(
            with: CGSize(width: frame.width - 40 + 2, height: .greatestFiniteMagnitude),
            options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil)
        XCTAssertGreaterThanOrEqual(frame.height + 2, required.height, "Truncated \(title) in \(frame)")
        edit.tap()
        XCTAssertTrue(app.textFields["profile.basic.name"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(edit.frame.minY, frame.minY, accuracy: 1)
    }

    func testProfileHeaderLinksAndTabsAtLargeReadingSize() {
        checkProfileHeader(accessibility: false)
    }

    func testProfileHeaderLinksAndTabsAtAccessibilityXXXL() {
        checkProfileHeader(accessibility: true)
    }

    private func checkProfileHeader(accessibility: Bool) {
        let app = launch("UITEST_PROFILE_EXPERIENCE", size: 24, accessibility: accessibility,
                         language: accessibility ? "en" : "zh-Hans", dark: true, linkedBio: true, animations: true)
        defer { app.terminate() }
        let posts = app.buttons["profile.tab.posts"].firstMatch
        let replies = app.buttons["profile.tab.replies"].firstMatch
        let bar = app.navigationBars.firstMatch
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let suffix = accessibility ? "ax" : "standard"
        XCTAssertTrue(app.buttons["profile.featuredTag.app"].firstMatch.waitForExistence(timeout: 10))

        func back(to element: XCUIElement, at y: CGFloat) {
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(posts.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(element.frame.minY, y, accuracy: 2)
        }

        let following = app.buttons["profile.stat.following"]
        let followers = app.buttons["profile.stat.followers"]
        app.revealProfileBottom(of: followers, above: posts)
        let count = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '598'")).firstMatch
        XCTAssertTrue(count.isHittable)
        XCTAssertGreaterThan(count.frame.minY, bar.frame.maxY)
        attach(app, "profile-stats-\(suffix)")
        for (stat, title) in [(following, accessibility ? "Following (86)" : "关注（86）"),
                              (followers, accessibility ? "Followers (70)" : "粉丝（70）")] {
            let frame = stat.frame
            XCTAssertTrue(stat.isHittable)
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            XCTAssertGreaterThan(frame.minY, bar.frame.maxY)
            XCTAssertLessThan(frame.maxY, posts.frame.minY)
            origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["profile.connection.fixture-connection"].waitForExistence(timeout: 5))
            back(to: stat, at: frame.minY)
        }

        let bio = app.descendants(matching: .any).matching(identifier: "profile.bio").firstMatch
        let first = app.staticTexts["x.com/hey_akie"].firstMatch
        let last = app.staticTexts["somlar.com"].firstMatch
        for (element, url, name) in [(bio, "https://profile-fixture.invalid/bio", "bio"),
                                     (first, "https://x.com/hey_akie", "first-field"),
                                     (last, "https://somlar.com", "last-field")] {
            app.revealProfileBottom(of: element, above: posts)
            let frame = element.frame
            if name != "bio" {
                XCTAssertTrue(element.isHittable)
                XCTAssertGreaterThan(frame.minY, bar.frame.maxY)
            }
            attach(app, "profile-\(name)-\(suffix)")
            let y = name == "bio" ? frame.maxY - (accessibility ? 26 : 12) : frame.minY + 14
            origin.withOffset(CGVector(dx: frame.minX + 12, dy: y)).tap()
            let target = app.staticTexts["profile.linkTarget"]
            XCTAssertTrue(target.waitForExistence(timeout: 5))
            XCTAssertEqual(target.label, url)
            back(to: element, at: frame.minY)
        }

        let naturalY = posts.frame.minY
        XCTAssertGreaterThan(naturalY, bar.frame.maxY + 10)
        for tab in [replies, posts] {
            tab.tap()
            XCTAssertTrue(tab.wait(for: \.isSelected, toEqual: true, timeout: 5))
            XCTAssertEqual(tab.frame.minY, naturalY, accuracy: 2)
        }
        for _ in 0..<5 where posts.frame.minY > bar.frame.maxY + 2 {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertEqual(posts.frame.minY, bar.frame.maxY, accuracy: 2)
        let post = app.staticTexts["Pinned app post"].firstMatch
        XCTAssertTrue(post.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let postY = post.frame.minY
        attach(app, "profile-before-pinned-switch-\(suffix)")
        for (tab, name) in [(replies, "replies"), (posts, "posts")] {
            tab.tap()
            XCTAssertTrue(tab.wait(for: \.isSelected, toEqual: true, timeout: 5))
            attach(app, "profile-after-switch-\(name)-\(suffix)")
            XCTAssertEqual(tab.frame.minY, bar.frame.maxY, accuracy: 2)
        }
        XCTAssertTrue(post.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(post.frame.minY, postY, accuracy: 2)
        post.tap()
        XCTAssertTrue(posts.waitForNonExistence(timeout: 5))
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        back(to: post, at: postY)
        XCTAssertTrue(posts.isSelected)
        XCTAssertEqual(posts.frame.minY, bar.frame.maxY, accuracy: 2)
        attach(app, "profile-pinned-return-\(suffix)")
        post.tap()
        XCTAssertTrue(posts.waitForNonExistence(timeout: 5))
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(posts.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(posts.frame.minY, bar.frame.maxY, accuracy: 2)
        XCTAssertEqual(post.frame.minY, postY, accuracy: 2)
        attach(app, "profile-pinned-edge-return-\(suffix)")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
