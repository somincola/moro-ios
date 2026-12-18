import UIKit
import XCTest

extension XCUIApplication {
    // Stop once the full bottom edge clears the docked bar's 6 pt shadow.
    // Scrolling for extra space after the bar moves with the header overshoots the last field.
    func revealProfileBottom(of element: XCUIElement, above tabs: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        let origin = coordinate(withNormalizedOffset: .zero)
        for _ in 0..<12 {
            let gap = element.frame.maxY - tabs.frame.minY
            if gap <= -6 { break }
            let start = origin.withOffset(CGVector(dx: frame.midX, dy: frame.height * 0.6))
            let end = start.withOffset(CGVector(dx: 0, dy: -min(gap + 80, frame.height * 0.28)))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTAssertLessThanOrEqual(element.frame.maxY, tabs.frame.minY - 6)
        XCTAssertGreaterThan(element.frame.maxY, navigationBars.firstMatch.frame.maxY + 30)
    }
}

@MainActor
final class ProfileExperienceUITests: XCTestCase {
    private let rawLink = "https://example.com/a/long/path?first=1&second=2"

    func testAvatarOpensTheZoomableViewerAndReturnsToTheProfile() {
        let app = launch(extra: ["UITEST_PROFILE_ANIMATED_MEDIA": "1"], animations: true)
        defer { app.terminate() }
        let avatar = app.buttons["profile.avatar"]
        XCTAssertTrue(avatar.waitForExistence(timeout: 5))
        attach(app, "profile-animated-media")
        avatar.tap()
        let close = app.buttons["imagePreview.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let image = app.images["imagePreview.image"]
        XCTAssertTrue(image.waitForExistence(timeout: 5))
        let originalWidth = image.frame.width
        image.doubleTap()
        let zoomed = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in image.frame.width > originalWidth * 1.1 }, object: image)
        XCTAssertEqual(XCTWaiter.wait(for: [zoomed], timeout: 4), .completed)
        attach(app, "profile-avatar-zoomed")
        // Zooming hides the controls; a single tap makes Close available again.
        image.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        close.tap()
        XCTAssertTrue(avatar.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["profile.editButton"].exists)
    }

    func testPlaceholderAvatarDoesNotOfferAnEmptyImageViewer() {
        let app = launch()
        defer { app.terminate() }
        XCTAssertFalse(app.buttons["profile.avatar"].exists)
        XCTAssertFalse(app.buttons["imagePreview.close"].exists)
    }

    func testAnimatedAvatarAndCoverRespectAutoplay() {
        for autoplay in [true, false] {
            var environment = ["UITEST_PROFILE_ANIMATED_MEDIA": "1"]
            if !autoplay { environment["UITEST_PROFILE_AUTOPLAY_OFF"] = "1" }
            let app = launch(extra: environment, animations: true)
            let avatar = app.buttons["profile.avatar"]
            XCTAssertTrue(avatar.waitForExistence(timeout: 5))
            let avatarPoint = CGPoint(x: avatar.frame.minX + avatar.frame.width * 0.25,
                y: avatar.frame.midY)
            let coverPoint = CGPoint(x: app.frame.width * 0.8, y: avatar.frame.minY - 35)
            let first = mediaColors(app, at: [avatarPoint, coverPoint])
            var changed = [false, false]
            for _ in 0..<8 {
                Thread.sleep(forTimeInterval: 0.15)
                let next = mediaColors(app, at: [avatarPoint, coverPoint])
                for index in 0..<2 {
                    let difference = zip(first[index], next[index]).map { abs($0 - $1) }.max() ?? 0
                    changed[index] = changed[index] || difference > 25
                }
                if autoplay && changed.allSatisfy({ $0 }) { break }
            }
            XCTAssertEqual(changed, [autoplay, autoplay],
                "Both the visible avatar and the cover must follow the GIF autoplay preference")
            attach(app, autoplay ? "profile-playing-media" : "profile-static-media")
            app.terminate()
        }
    }

    private func mediaColors(_ app: XCUIApplication, at points: [CGPoint]) -> [[Int]] {
        guard let image = app.screenshot().image.cgImage,
              let data = image.dataProvider?.data, let pixels = CFDataGetBytePtr(data) else {
            XCTFail("Unable to inspect animated profile media")
            return points.map { _ in [] }
        }
        let scale = CGFloat(image.width) / app.frame.width
        let channels = image.bitsPerPixel / 8
        return points.map { point in
            let x = min(max(Int(point.x * scale), 0), image.width - 1)
            let y = min(max(Int(point.y * scale), 0), image.height - 1)
            let offset = y * image.bytesPerRow + x * channels
            return (0..<min(channels, 3)).map { Int(pixels[offset + $0]) }
        }
    }

    func testHiddenConnectionsRemainAccessibleToTheAccountOwner() {
        let app = launch(extra: ["UITEST_PROFILE_HIDE_COLLECTIONS": "1"])
        defer { app.terminate() }
        for (kind, title) in [("following", "Following (5)"), ("followers", "Followers (10)")] {
            let stat = app.buttons["profile.stat.\(kind)"]
            reveal(stat, in: app)
            XCTAssertNotEqual(stat.value as? String, "List hidden")
            stat.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["profile.connections.total"].exists)
            XCTAssertTrue(app.buttons["profile.connection.fixture-connection"].waitForExistence(timeout: 5))
            attach(app, "profile-owner-hidden-\(kind)")
            back(app)
        }
    }

    func testHiddenConnectionsStayPrivateToOtherViewers() {
        let app = launch(extra: ["UITEST_PROFILE_HIDE_COLLECTIONS": "1", "UITEST_OTHER_PROFILE": "1"])
        defer { app.terminate() }
        for (kind, title) in [("following", "Following"), ("followers", "Followers")] {
            let stat = app.buttons["profile.stat.\(kind)"]
            reveal(stat, in: app)
            XCTAssertEqual(stat.value as? String, "List hidden")
            stat.tap()
            XCTAssertTrue(app.buttons["profile.moreButton"].isReachable(in: app))
            XCTAssertFalse(app.navigationBars[title].exists)
            XCTAssertFalse(app.staticTexts["profile.connections.total"].exists)
        }
        attach(app, "profile-visitor-hidden-connections")
    }

    func testConnectionListsShowTotalsInTheTitleAndCompactFollowersOnAnotherProfile() {
        let app = launch(extra: ["UITEST_PROFILE_CONNECTION_COUNTS": "1", "UITEST_OTHER_PROFILE": "1"])
        defer { app.terminate() }

        for (kind, title) in [("followers", "Followers (12.5k)"), ("following", "Following (6,789)")] {
            let stat = app.buttons["profile.stat.\(kind)"]
            reveal(stat, in: app)
            stat.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["profile.connections.total"].exists)

            let row = app.buttons["profile.connection.fixture-connection"]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertEqual(row.label, "Con :badge:, @connection@example.social")
            XCTAssertEqual(row.value as? String, "18,500 followers, Following 2,345")
            attach(app, "profile-connection-count-\(kind)")
            back(app)
        }
    }

    func testVisitorCanFollowFromTheProfileHeader() {
        let app = launch(extra: ["UITEST_OTHER_PROFILE": "1", "UITEST_PROFILE_RELATIONSHIP": "notFollowing"])
        defer { app.terminate() }
        let follow = app.buttons["profile.follow"]
        XCTAssertTrue(follow.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["profile.editButton"].exists)
        XCTAssertEqual(follow.label, "Follow")
        follow.tap()
        XCTAssertTrue(follow.wait(for: \.label, toEqual: "Following", timeout: 5))
        XCTAssertTrue(app.buttons["profile.notificationToggle"].isHittable)
    }

    func testFollowStateWaitsForTheServerAndBellShowsSubscriptionState() {
        for scheme in ["light", "dark"] {
            let app = launch(extra: ["UITEST_OTHER_PROFILE": "1", "UITEST_PROFILE_RELATIONSHIP": "following",
                                     "UITEST_PROFILE_RELATIONSHIP_DELAY": "8"], scheme: scheme, animations: true)
            // Unknown state is a neutral capsule, never a guessed "Follow".
            let placeholder = app.descendants(matching: .any)["profile.follow.placeholder"]
            XCTAssertTrue(placeholder.waitForExistence(timeout: 3))
            XCTAssertEqual(placeholder.label, "Checking follow status")
            XCTAssertFalse(app.buttons["profile.follow"].exists)
            attach(app, "profile-follow-checking-\(scheme)")

            let follow = app.buttons["profile.follow"]
            XCTAssertTrue(follow.waitForExistence(timeout: 12))
            XCTAssertEqual(follow.label, "Following")
            XCTAssertFalse(placeholder.exists)

            let bell = app.buttons["profile.notificationToggle"]
            XCTAssertTrue(bell.waitForExistence(timeout: 3))
            XCTAssertEqual(bell.label, "Turn on post notifications")
            attach(app, "profile-bell-off-\(scheme)")
            bell.tap()
            waitLabel(bell, contains: "Turn off")
            Thread.sleep(forTimeInterval: 1.2)  // let the replace + wiggle finish for the screenshot
            attach(app, "profile-bell-on-\(scheme)")

            let reblog = app.buttons["profile.reblogToggle"]
            XCTAssertTrue(reblog.waitForExistence(timeout: 3))
            XCTAssertGreaterThan(reblog.frame.minX, bell.frame.maxX - 1)
            XCTAssertEqual(reblog.label, "Hide boosts from timeline")
            attach(app, "profile-reblog-shown-\(scheme)")
            let notice = app.descendants(matching: .any).matching(identifier: "app.feedbackNotice").firstMatch
            reblog.tap()
            XCTAssertTrue(notice.exists || notice.waitForExistence(timeout: 3))
            XCTAssertEqual(notice.label, "Boosts hidden from timeline")
            attach(app, "profile-reblog-hidden-\(scheme)")
            waitLabel(reblog, contains: "Show boosts")
            reblog.tap()
            XCTAssertTrue(notice.exists || notice.waitForExistence(timeout: 3))
            XCTAssertEqual(notice.label, "Boosts shown in timeline")
            attach(app, "profile-reblog-shown-toast-\(scheme)")
            waitLabel(reblog, contains: "Hide boosts")
            app.terminate()
        }
    }

    func testCompactProfileInfoInLightAndDarkAtDefaultAndAccessibilitySizes() {
        for scheme in ["light", "dark"] {
            for large in [false, true] {
                var environment = ["UITEST_PROFILE_COMPACT_INFO": "1"]
                if large { environment["UITEST_DYNAMIC_TYPE_SIZE"] = "accessibilityXXXL" }
                let app = launch(extra: environment, scheme: scheme)
                let bio = app.descendants(matching: .any).matching(identifier: "profile.bio").firstMatch
                XCTAssertTrue(bio.waitForExistence(timeout: 8))
                XCTAssertTrue((bio.value as? String ?? "").contains("Happy to be here—nice to meet you all! 👋"))
                XCTAssertEqual(bio.frame.minX, 16, accuracy: 1)
                XCTAssertEqual(bio.frame.maxX, app.frame.width - 16, accuracy: 1)
                if large {
                    XCTAssertGreaterThan(bio.frame.height, 200)
                    for _ in 0..<6 {
                        if bio.frame.minY < 180 { break }
                        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                            .press(forDuration: 0.1,
                                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)),
                                withVelocity: .slow, thenHoldForDuration: 0.2)
                    }
                    XCTAssertLessThan(bio.frame.minY, 180, "Long bio must scroll with the profile")
                } else {
                    XCTAssertLessThan(bio.frame.height, 135, "Bio must not use full blank lines between paragraphs")
                }
                let suffix = "\(scheme)-\(large ? "accessibilityXXXL" : "default")"
                attach(app, "profile-compact-info-\(suffix)")
                let posts = app.buttons["profile.tab.posts"].firstMatch
                if large {
                    let blog = app.staticTexts["somlar.com"].firstMatch
                    app.revealProfileBottom(of: blog, above: posts)
                    XCTAssertTrue(blog.isHittable, "Fields below a long bio must remain reachable")
                    let frame = blog.frame
                    XCTAssertGreaterThan(frame.minY, app.navigationBars.firstMatch.frame.maxY)
                    XCTAssertLessThan(frame.midY, posts.frame.minY - 24)
                    attach(app, "profile-compact-fields-\(suffix)")
                    // An element tap can auto-scroll the field. Hit the visible link directly.
                    app.coordinate(withNormalizedOffset: .zero)
                        .withOffset(CGVector(dx: frame.minX + 12, dy: frame.midY)).tap()
                    let target = app.staticTexts["profile.linkTarget"]
                    XCTAssertTrue(target.waitForExistence(timeout: 5))
                    XCTAssertEqual(target.label, "https://somlar.com")
                    back(app)
                    XCTAssertTrue(blog.wait(for: \.isHittable, toEqual: true, timeout: 5))
                    XCTAssertEqual(blog.frame.minY, frame.minY, accuracy: 2)
                }
                reveal(posts, in: app)
                XCTAssertTrue(posts.isHittable)
                app.terminate()
            }
        }
    }

    func testProfileChromeMatchesNativeNavigationBarAfterScrollingAndReturning() {
        let app = launch(animations: true)
        defer { app.terminate() }
        scrollToCollapsedHeader(app)
        attach(app, "profile-header-partially-scrolled-light")
        assertNavigationBackgroundIsOpaque(app)
        assertTabsMeetNavigationBar(app)
        attach(app, "profile-header-pinned-light")

        // Edit Profile lives in the header, which is scrolled away by now.
        for _ in 0..<3 { app.swipeDown() }
        openOverview(app)
        back(app)
        XCTAssertTrue(app.buttons["profile.moreButton"].waitForExistence(timeout: 5))
        assertTabsMeetNavigationBar(app)
        attach(app, "profile-header-after-return")
    }

    func testProfileChromeMatchesNativeNavigationBarInDarkMode() {
        let app = launch(scheme: "dark", animations: true)
        defer { app.terminate() }
        scrollToCollapsedHeader(app)
        attach(app, "profile-header-partially-scrolled-dark")
        assertNavigationBackgroundIsOpaque(app)
        assertTabsMeetNavigationBar(app)
        attach(app, "profile-header-pinned-dark")
    }

    private func scrollToCollapsedHeader(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            .press(forDuration: 0.1,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.39)),
                withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(app.navigationBars.staticTexts["Moro Tester"].waitForExistence(timeout: 5))
    }

    private func assertTabsMeetNavigationBar(_ app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<3 { app.swipeUp() }
        let posts = app.buttons["profile.tab.posts"].firstMatch
        XCTAssertTrue(posts.waitForExistence(timeout: 5), file: file, line: line)
        let navigationBar = app.navigationBars.firstMatch
        // The shared section tab exposes the entire touch target, including its padding.
        XCTAssertGreaterThanOrEqual(posts.frame.height, 44, file: file, line: line)
        XCTAssertLessThanOrEqual(posts.frame.height, 46,
            "Pinned tabs should keep compact top spacing at standard size.", file: file, line: line)
        XCTAssertEqual(posts.frame.minY, navigationBar.frame.maxY, accuracy: 1,
            "Pinned tabs must meet the native navigation bar without overlap or a gap.", file: file, line: line)
        XCTAssertTrue(app.buttons["profile.moreButton"].isReachable(in: app), file: file, line: line)
    }

    private func assertNavigationBackgroundIsOpaque(_ app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars.firstMatch.frame
        guard let image = app.screenshot().image.cgImage,
            let data = image.dataProvider?.data, let pixels = CFDataGetBytePtr(data) else {
            XCTFail("Unable to inspect the navigation bar screenshot", file: file, line: line)
            return
        }
        let scale = CGFloat(image.width) / app.frame.width
        let channels = image.bitsPerPixel / 8
        let referenceY = Int((bar.minY + 2) * scale)
        let bottomY = Int((bar.maxY - 3) * scale)
        var largestDifference = 0
        // Both rows are clear of the title and trailing button. A transparent
        // strip exposes the scrolling username or its blur in the bottom row.
        for x in Int(16 * scale)..<Int(app.frame.width * 0.6 * scale) {
            for channel in 0..<channels {
                let reference = Int(pixels[referenceY * image.bytesPerRow + x * channels + channel])
                let bottom = Int(pixels[bottomY * image.bytesPerRow + x * channels + channel])
                largestDifference = max(largestDifference, abs(reference - bottom))
            }
        }
        XCTAssertLessThanOrEqual(largestDifference, 6,
            "The native navigation bar must remain opaque to its bottom edge.", file: file, line: line)
    }

    func testRenamingFieldPreservesExistingValueAboveLoweredLimit() {
        let app = launch(extra: ["UITEST_PROFILE_LOWER_FIELD_LIMIT": "1"])
        defer { app.terminate() }
        openOverview(app)
        let name = input(app, "profile.field.0.name")
        reveal(name, in: app)
        XCTAssertEqual(input(app, "profile.field.0.value").value as? String, rawLink)
        name.tap()
        name.typeText(" Link")
        // An untouched existing value above the lowered limit must not block saving.
        XCTAssertFalse(app.staticTexts[limitsExceeded].exists)
        save(app)
        openOverview(app)
        reveal(name, in: app)
        XCTAssertEqual(name.value as? String, "Website Link")
        let value = input(app, "profile.field.0.value")
        XCTAssertEqual(value.value as? String, rawLink)
        // Once the value itself is edited, the current server limit applies.
        value.tap()
        value.typeText("x")
        XCTAssertTrue(app.staticTexts[limitsExceeded].waitForExistence(timeout: 3))
    }

    func testFieldsEditInPlaceAndSaveInTheirNewOrder() {
        let app = launch()
        defer { app.terminate() }
        openOverview(app)
        let menu = app.buttons["profile.field.0.menu"]
        reveal(menu, in: app)
        menu.tap()
        app.buttons["Move down"].firstMatch.tap()
        XCTAssertEqual(input(app, "profile.field.0.name").value as? String, "About")
        XCTAssertEqual(input(app, "profile.field.1.value").value as? String, rawLink)
        let moved = input(app, "profile.field.1.name")
        // The menu is still closing and the rows reordering; a tap then can land without
        // focusing the field, so make sure it has the keyboard before typing.
        focus(moved)
        moved.typeText(" Link")
        attach(app, "profile-fields-reordered")
        save(app)
        openOverview(app)
        reveal(moved, in: app)
        XCTAssertEqual(input(app, "profile.field.0.name").value as? String, "About")
        XCTAssertEqual(moved.value as? String, "Website Link")
        XCTAssertEqual(input(app, "profile.field.1.value").value as? String, rawLink)
    }

    func testDeletingAFieldCanBeDiscarded() {
        let app = launch()
        defer { app.terminate() }
        openOverview(app)
        let menu = app.buttons["profile.field.0.menu"]
        reveal(menu, in: app)
        menu.tap()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertEqual(input(app, "profile.field.0.name").value as? String, "About")
        XCTAssertTrue(app.buttons["profile.edit.save"].isEnabled)
        app.buttons["profile.editor.back"].tap()
        let discard = app.buttons["profile.editor.discard"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 3))
        discard.tap()
        openOverview(app)
        let name = input(app, "profile.field.0.name")
        reveal(name, in: app)
        XCTAssertEqual(name.value as? String, "Website")
        XCTAssertTrue(input(app, "profile.field.2.name").exists)
    }

    func testDeletingAFieldPersistsAndPreservesOtherValues() {
        let app = launch()
        defer { app.terminate() }
        openOverview(app)
        let menu = app.buttons["profile.field.1.menu"]
        reveal(menu, in: app)
        menu.tap()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertEqual(input(app, "profile.field.1.name").value as? String, "Garden")
        XCTAssertFalse(input(app, "profile.field.2.name").exists)
        save(app)
        openOverview(app)
        let name = input(app, "profile.field.1.name")
        reveal(name, in: app)
        XCTAssertEqual(name.value as? String, "Garden")
        XCTAssertEqual(input(app, "profile.field.0.value").value as? String, rawLink)
        XCTAssertFalse(input(app, "profile.field.2.name").exists)
    }

    func testAddingFieldPersistsAndALeftoverBlankRowIsIgnored() {
        let app = launch()
        defer { app.terminate() }
        openOverview(app)
        let add = app.buttons["profile.field.add"]
        reveal(add, in: app)
        add.tap()
        // An empty new row is not a change on its own.
        XCTAssertFalse(app.buttons["profile.edit.save"].isEnabled)
        let name = input(app, "profile.field.3.name")
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        name.typeText("Docs")
        let value = input(app, "profile.field.3.value")
        value.tap()
        value.typeText("https://example.com/docs")
        XCTAssertTrue(app.buttons["profile.edit.save"].isEnabled)
        XCTAssertFalse(add.exists, "The fixture server allows four fields")
        // Free a slot and leave the new row blank: saving drops it.
        let menu = app.buttons["profile.field.1.menu"]
        menu.tap()
        app.buttons["Delete"].firstMatch.tap()
        reveal(add, in: app)
        add.tap()
        save(app)
        openOverview(app)
        let last = input(app, "profile.field.2.name")
        reveal(last, in: app)
        XCTAssertEqual(last.value as? String, "Docs")
        XCTAssertEqual(input(app, "profile.field.2.value").value as? String, "https://example.com/docs")
        XCTAssertFalse(input(app, "profile.field.3.name").exists)
        XCTAssertEqual(input(app, "profile.field.0.value").value as? String, rawLink)
    }

    func testHalfFilledFieldBlocksSavingAndSaysWhy() {
        let app = launch()
        defer { app.terminate() }
        openOverview(app)
        let add = app.buttons["profile.field.add"]
        reveal(add, in: app)
        add.tap()
        let name = input(app, "profile.field.3.name")
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        name.typeText("Blog")
        app.buttons["profile.edit.save"].tap()
        XCTAssertTrue(app.staticTexts["Complete both fields."].waitForExistence(timeout: 3))
        XCTAssertTrue(name.exists, "The editor stays open so the field can be finished")
        attach(app, "profile-field-incomplete")
    }

    func testDiscardingFieldDraftLeavesStoredValueUnchanged() {
        let app = launch()
        defer { app.terminate() }
        openOverview(app)
        let name = input(app, "profile.field.0.name")
        reveal(name, in: app)
        name.tap()
        name.typeText(" changed")
        app.buttons["profile.editor.back"].tap()
        let discard = app.buttons["profile.editor.discard"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 3))
        discard.tap()
        openOverview(app)
        reveal(name, in: app)
        XCTAssertEqual(name.value as? String, "Website")
        XCTAssertFalse(app.buttons["profile.edit.save"].isEnabled)
    }

    func testBasicNameSavePreservesRawBiography() {
        let app = launch()
        defer { app.terminate() }
        openOverview(app)
        let name = app.textFields["profile.basic.name"]
        let bio = input(app, "profile.basic.bio")
        XCTAssertTrue((bio.value as? String)?.contains(rawLink) == true)
        name.tap()
        name.typeText(" Updated")
        save(app)
        openOverview(app)
        XCTAssertEqual(name.value as? String, "Moro Tester Updated")
        XCTAssertTrue((bio.value as? String)?.contains(rawLink) == true)
    }

    func testImageMenusStageRemovalAndUndo() {
        let app = launch(extra: ["UITEST_PROFILE_MEDIA": "1"])
        defer { app.terminate() }
        openOverview(app)
        let save = app.buttons["profile.edit.save"]
        for (id, remove) in [("avatar", "Remove Avatar"), ("header", "Remove Cover")] {
            let image = app.buttons["profile.edit.\(id)"]
            XCTAssertTrue(image.waitForExistence(timeout: 5))
            image.tap()
            let removeButton = app.buttons[remove].firstMatch
            XCTAssertTrue(removeButton.waitForExistence(timeout: 3))
            attach(app, "profile-\(id)-menu")
            removeButton.tap()
            XCTAssertTrue(save.isEnabled, "Removal is staged until Save")
            image.tap()
            let undo = app.buttons["Undo Change"].firstMatch
            XCTAssertTrue(undo.waitForExistence(timeout: 3))
            XCTAssertFalse(app.buttons[remove].exists, "Nothing left to remove once it is staged")
            undo.tap()
            XCTAssertFalse(save.isEnabled)
        }
    }

    func testFeaturedTagSuggestionsAddAndDeletePersist() {
        let app = launch()
        defer { app.terminate() }
        openOverview(app)
        openEditorLink(app, "featuredTags")
        let suggestion = app.buttons["#swift"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 8))
        suggestion.tap()
        let remove = app.buttons["profile.featuredTags.remove.swift"]
        reveal(remove, in: app)
        XCTAssertTrue(remove.exists)
        back(app)
        openEditorLink(app, "featuredTags")
        reveal(remove, in: app)
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        back(app)
        openEditorLink(app, "featuredTags")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 8))
        XCTAssertFalse(remove.exists)
    }

    func testFailedTagDeletionKeepsTheTagVisible() {
        let app = launch(extra: ["UITEST_PROFILE_DELETE_FAILS": "1"])
        defer { app.terminate() }
        openOverview(app)
        openEditorLink(app, "featuredTags")
        let remove = app.buttons["profile.featuredTags.remove.app"]
        reveal(remove, in: app)
        remove.tap()
        XCTAssertTrue(app.staticTexts["profile.featuredTags.error"].waitForExistence(timeout: 5))
        XCTAssertTrue(remove.exists)
    }

    func testDisplaySwitchesAndFeaturedTagFilterRoundTrip() {
        let app = launch()
        defer { app.terminate() }
        let appTag = app.buttons["profile.featuredTag.app"].firstMatch
        reveal(appTag, in: app)
        appTag.tap()
        XCTAssertTrue(appTag.isSelected)
        let pinned = app.staticTexts["Pinned app post"].firstMatch
        reveal(pinned, in: app)
        XCTAssertTrue(pinned.exists)
        XCTAssertFalse(app.staticTexts["Daily garden post"].exists)
        pinned.tap()
        back(app)
        XCTAssertTrue(appTag.waitForExistence(timeout: 5))
        XCTAssertTrue(appTag.isSelected)
        appTag.tap()
        XCTAssertFalse(appTag.isSelected)
        for _ in 0..<3 { app.swipeDown() }
        openOverview(app)
        openEditorLink(app, "localDisplay")
        let local = app.switches["profile.display.featuredTags"]
        XCTAssertTrue(local.waitForExistence(timeout: 8))
        local.tap()
        XCTAssertTrue(["0", "Off"].contains(local.value as? String ?? ""))
        XCTAssertFalse(app.switches["profile.display.media"].exists)
        app.buttons["profile.display.save"].tap()
        XCTAssertTrue(app.buttons["profile.edit.display"].waitForExistence(timeout: 8))
        openEditorLink(app, "display")
        let media = app.switches["profile.display.media"]
        XCTAssertTrue(media.waitForExistence(timeout: 5))
        media.tap()
        XCTAssertTrue(["0", "Off"].contains(media.value as? String ?? ""))
        app.buttons["profile.display.save"].tap()
        XCTAssertTrue(app.buttons["profile.edit.display"].waitForExistence(timeout: 8))
        back(app)
        XCTAssertTrue(app.buttons["profile.moreButton"].waitForExistence(timeout: 5))
        XCTAssertFalse(appTag.exists)
        XCTAssertFalse(app.buttons["profile.tab.media"].exists)
        openOverview(app)
        openEditorLink(app, "localDisplay")
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        XCTAssertTrue(["0", "Off"].contains(local.value as? String ?? ""))
        local.tap()
        app.buttons["profile.display.save"].tap()
        XCTAssertTrue(app.buttons["profile.edit.display"].waitForExistence(timeout: 5))
        back(app)
        reveal(appTag, in: app)
        XCTAssertTrue(appTag.exists)
    }

    func testEmptyOrDisabledFeaturedTagsDoNotShowFilterBar() {
        for environment in [["UITEST_PROFILE_EMPTY_TAGS": "1"], ["UITEST_PROFILE_TAGS_DISABLED": "1"]] {
            let app = launch(extra: environment)
            XCTAssertTrue(app.buttons["profile.tab.posts"].waitForExistence(timeout: 8))
            app.swipeUp()
            XCTAssertFalse(app.buttons["profile.featuredTag.app"].exists)
            XCTAssertFalse(app.scrollViews["profile.featuredTags.filters"].exists)
            app.terminate()
        }
    }

    func testOlderServerKeepsUnsupportedControlsDisabled() {
        let app = launch(extra: ["UITEST_PROFILE_LEGACY": "1"])
        defer { app.terminate() }
        openOverview(app)
        openEditorLink(app, "display")
        let media = app.switches["profile.display.media"]
        XCTAssertTrue(media.waitForExistence(timeout: 8))
        XCTAssertFalse(media.isEnabled)
        XCTAssertFalse(app.switches["profile.display.featuredTags"].exists)
        XCTAssertTrue(app.switches["profile.display.connections"].isEnabled)
    }

    func testRepliesContinuePastAFullPageWithoutReplies() {
        let app = launch()
        defer { app.terminate() }
        let replies = app.buttons["profile.tab.replies"].firstMatch
        reveal(replies, in: app)
        replies.tap()
        let reply = app.staticTexts["Reply from the second page"].firstMatch
        reveal(reply, in: app)
        XCTAssertTrue(reply.exists)
    }

    func testReplyScanningOffersManualContinuationAfterThreeEmptyPages() {
        let app = launch(extra: ["UITEST_PROFILE_NO_REPLIES": "1"])
        defer { app.terminate() }
        let replies = app.buttons["profile.tab.replies"].firstMatch
        reveal(replies, in: app)
        replies.tap()
        let more = app.buttons["profile.loadMoreEmptyPage"]
        reveal(more, in: app)
        XCTAssertTrue(more.exists)
        more.tap()
        XCTAssertTrue(more.waitForExistence(timeout: 5))
    }

    func testPinnedPostKeepsInteractionCountsAndSelectionAfterAcknowledgement() {
        let app = launch(extra: ["UITEST_STALE_INTERACTION_RESPONSE": "1"], animations: true)
        defer { app.terminate() }
        let section = app.otherElements["profile.pinnedPosts"].firstMatch
        let like = section.buttons["Like"]
        reveal(like, in: app)
        like.tap()
        let unlike = section.buttons["Unlike"]
        XCTAssertTrue(unlike.waitForExistence(timeout: 4))
        XCTAssertEqual(unlike.value as? String, "1")
        section.buttons["Boost"].tap()
        app.buttons["boostDialog.boost"].tap()
        let unboost = section.buttons["Undo boost"]
        XCTAssertTrue(unboost.waitForExistence(timeout: 4))
        XCTAssertEqual(unboost.value as? String, "1")
        section.buttons["Bookmark"].tap()
        let unbookmark = section.buttons["Remove bookmark"]
        XCTAssertTrue(unbookmark.waitForExistence(timeout: 4))
        XCTAssertEqual(unlike.value as? String, "1")
        XCTAssertEqual(unboost.value as? String, "1")
        unbookmark.tap()
        XCTAssertTrue(section.buttons["Bookmark"].waitForExistence(timeout: 4))
        unlike.tap()
        XCTAssertTrue(like.waitForExistence(timeout: 4))
        XCTAssertEqual(like.value as? String ?? "", "")
    }

    func testMediaGalleryOpensPhotosAndKeepsWarningsConcealed() {
        let app = launch(extra: ["UITEST_PROFILE_GALLERY": "1", "UITEST_OTHER_PROFILE": "1"])
        defer { app.terminate() }
        let media = app.buttons["profile.tab.media"].firstMatch
        reveal(media, in: app)
        media.tap()

        let photo = app.buttons["profile.media.tile.320"]
        reveal(photo, in: app)
        XCTAssertEqual(photo.value as? String, "Contains 2 media attachments")
        XCTAssertEqual(app.buttons["profile.media.tile.319"].label, "Sensitive Content")
        let contentWarning = app.buttons["profile.media.tile.318"]
        XCTAssertEqual(contentWarning.label, "Content warning")
        XCTAssertEqual(app.buttons["profile.media.tile.317"].label, "GIF, Gallery media 317")
        XCTAssertEqual(app.buttons["profile.media.tile.316"].label, "Video, Gallery media 316")
        XCTAssertEqual(app.buttons["profile.media.tile.315"].label, "Filtered")
        attach(app, "profile-media-gallery")

        photo.tap()
        let close = app.buttons["imagePreview.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(app.pageIndicators["imagePreview.pages"].exists)
        XCTAssertTrue(app.buttons["mediaPreview.share"].exists)
        for action in ["Reply", "Boost", "Like", "Bookmark"] {
            XCTAssertTrue(app.buttons[action].exists, action)
        }
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        app.swipeLeft()
        let secondPhoto = app.images.matching(identifier: "imagePreview.image")
            .matching(NSPredicate(format: "label == 'Second gallery photo'")).firstMatch
        XCTAssertTrue(secondPhoto.waitForExistence(timeout: 4))
        XCTAssertFalse(close.exists)
        center.tap()
        app.buttons["Reply"].tap()
        XCTAssertTrue(app.textViews["compose.textInput"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["Cancel"].tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(secondPhoto.isHittable)
        let pages = app.pageIndicators["imagePreview.pages"]
        XCTAssertEqual((pages.value as? String)?.split { !$0.isNumber }.compactMap { Int($0) }, [2, 2])
        app.buttons["mediaPreview.more"].tap()
        XCTAssertTrue(app.buttons["mediaPreview.openPost"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["mediaPreview.report"].exists)
        XCTAssertTrue(app.buttons["Save to Photos"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.65)).tap()
        close.tap()

        contentWarning.tap()
        XCTAssertTrue(app.staticTexts["Gallery content warning"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Gallery post 318"].exists)
        app.buttons["Show more"].tap()
        XCTAssertTrue(app.staticTexts["Gallery post 318"].waitForExistence(timeout: 5))
    }

    func testVideoReplyReturnsToItsPlayheadAndPreviewActionsStaySelected() {
        let app = launch(extra: ["UITEST_PROFILE_GALLERY": "1"], animations: true)
        defer { app.terminate() }
        let media = app.buttons["profile.tab.media"].firstMatch
        reveal(media, in: app)
        media.tap()
        let tile = app.buttons["profile.media.tile.316"]
        reveal(tile, in: app)
        tile.tap()
        let play = app.buttons["videoPreview.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 6))
        if play.label == "Pause" { play.tap() }
        let scrubber = app.descendants(matching: .any)["videoPreview.scrubber"].firstMatch
        scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
        let rate = app.buttons["videoPreview.rate"]
        rate.tap()
        let time = scrubber.value as? String
        XCTAssertNotEqual(time, "0:00")
        app.buttons["Like"].tap()
        XCTAssertTrue(app.buttons["Unlike"].waitForExistence(timeout: 4))
        app.buttons["Bookmark"].tap()
        XCTAssertTrue(app.buttons["Remove bookmark"].waitForExistence(timeout: 4))
        app.buttons["Boost"].tap()
        app.buttons["boostDialog.boost"].tap()
        XCTAssertTrue(app.buttons["Undo boost"].waitForExistence(timeout: 4))
        app.buttons["Reply"].tap()
        let editor = app.textViews["compose.textInput"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Reply from the video preview")
        app.composePostButton.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertEqual(play.label, "Play")
        XCTAssertEqual(scrubber.value as? String, time)
        XCTAssertEqual(rate.value as? String, "1.25×")
        play.tap()
        app.buttons["Reply"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        app.navigationBars.buttons["Cancel"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        XCTAssertEqual(play.label, "Pause")
        XCTAssertTrue(app.buttons["Unlike"].exists)
    }

    func testMediaTabOpensGalleryAndPaginates() {
        let app = launch(extra: ["UITEST_PROFILE_GALLERY": "1"])
        defer { app.terminate() }
        let media = app.buttons["profile.tab.media"].firstMatch
        reveal(media, in: app)
        media.tap()

        let firstTile = app.buttons["profile.media.tile.320"]
        XCTAssertTrue(firstTile.waitForExistence(timeout: 5))
        let lastTile = app.buttons["profile.media.tile.300"]
        reveal(lastTile, in: app)
        XCTAssertTrue(lastTile.isHittable, "The second page should load in the gallery")
        attach(app, "profile-media-gallery-scrolled")
        media.tap()
        XCTAssertTrue(lastTile.isHittable)
        XCTAssertFalse(app.buttons["List"].exists)
    }

    func testSwitchingProfileTabsShowsNewContentAndRestoresEachReadingPosition() {
        let app = launch(extra: ["UITEST_PROFILE_LONG_TABS": "1", "UITEST_PROFILE_GALLERY": "1",
                                 "UITEST_PROFILE_GALLERY_LOADING": "1"], animations: true)
        defer { app.terminate() }
        let posts = app.buttons["profile.tab.posts"].firstMatch
        let replies = app.buttons["profile.tab.replies"].firstMatch
        let media = app.buttons["profile.tab.media"].firstMatch

        func scrollToItem(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) -> CGFloat {
            let window = app.frame
            for _ in 0..<16 {
                // On SE the docked section bar covers 78% of the way down the screen.
                // Start in the scroll view until the bar moves to the top.
                let tabY = posts.frame.minY
                var start = tabY > window.midY ? min(0.78, (tabY - 24) / window.height) : 0.78
                var end = start - 0.35
                if item.exists {
                    let frame = item.frame
                    if item.isHittable, (window.height * 0.23 ... window.height * 0.89).contains(frame.midY) {
                        return frame.minY
                    }
                    if !frame.isEmpty, frame.midY < window.height * 0.23 {
                        start = 0.42
                        end = 0.67
                    }
                }
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: start)).press(forDuration: 0.06,
                    thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: end)),
                    withVelocity: .fast, thenHoldForDuration: 0.15)
            }
            XCTFail("Could not reach \(item)", file: file, line: line)
            return 0
        }
        func assertRestored(_ item: XCUIElement, at y: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
            let restored = NSPredicate { _, _ in item.exists && item.isHittable && abs(item.frame.minY - y) < 8 }
            let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: nil)], timeout: 5)
            if result != .completed {
                XCTFail("Expected reading position at y=\(y), found \(item.exists ? String(describing: item.frame) : "no item")",
                        file: file, line: line)
            }
        }

        let post = app.staticTexts["Scroll post 485"].firstMatch
        let postY = scrollToItem(post)
        media.tap()
        let skeleton = app.descendants(matching: .any)["profile.media.loading"].firstMatch
        XCTAssertTrue(skeleton.waitForExistence(timeout: 4))
        XCTAssertGreaterThanOrEqual(skeleton.frame.minY, media.frame.maxY - 2)
        XCTAssertLessThan(skeleton.frame.minY, app.frame.midY)
        posts.tap()
        assertRestored(post, at: postY)
        media.tap()
        let firstTile = app.buttons["profile.media.tile.320"]
        XCTAssertTrue(firstTile.waitForExistence(timeout: 12))
        XCTAssertGreaterThanOrEqual(firstTile.frame.minY, media.frame.maxY - 2)
        XCTAssertLessThan(firstTile.frame.minY, app.frame.midY)

        let tile = app.buttons["profile.media.tile.289"]
        let tileY = scrollToItem(tile)
        replies.tap()
        XCTAssertTrue(app.staticTexts["Scroll reply 700"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Scroll reply 700"].firstMatch.isHittable)
        let reply = app.staticTexts["Scroll reply 690"].firstMatch
        let replyY = scrollToItem(reply)

        posts.tap()
        assertRestored(post, at: postY)
        media.tap()
        assertRestored(tile, at: tileY)
        replies.tap()
        assertRestored(reply, at: replyY)
    }

    func testReturningToPostsFromPinnedTabKeepsTabBarPinnedInsteadOfDroppingHeader() {
        let app = launch(extra: ["UITEST_PROFILE_LONG_TABS": "1", "UITEST_PROFILE_GALLERY": "1"], animations: true)
        defer { app.terminate() }
        let posts = app.buttons["profile.tab.posts"].firstMatch
        let replies = app.buttons["profile.tab.replies"].firstMatch
        let media = app.buttons["profile.tab.media"].firstMatch
        XCTAssertTrue(media.waitForExistence(timeout: 5))

        // Start at top of Posts (un-scrolled), then switch to Media and ensure the tab bar is pinned.
        media.tap()
        XCTAssertTrue(app.buttons["profile.media.tile.320"].waitForExistence(timeout: 5))
        for _ in 0..<4 where media.frame.minY > app.frame.height * 0.28 {
            app.swipeUp()
        }
        let pinnedTabY = media.frame.minY
        XCTAssertLessThan(pinnedTabY, app.frame.height * 0.28)

        // Switching Media -> Replies stays pinned.
        replies.tap()
        XCTAssertTrue(app.staticTexts["Scroll reply 700"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(replies.frame.minY, pinnedTabY, accuracy: 6)

        // Returning to Posts (which was never scrolled) must stay pinned instead of dropping the header back down.
        posts.tap()
        let firstPost = app.staticTexts["Scroll post 500"].firstMatch
        XCTAssertTrue(firstPost.waitForExistence(timeout: 5))
        let stayedPinned = NSPredicate { _, _ in
            abs(posts.frame.minY - pinnedTabY) < 6 && firstPost.isHittable
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: stayedPinned, object: nil)], timeout: 5),
            .completed,
            "Expected Posts tab bar to remain pinned at y=\(pinnedTabY), got \(posts.frame.minY)"
        )
    }

    func testMediaGalleryShowsGridSkeletonAndRetriesThumbnailInPlace() {
        let app = launch(extra: ["UITEST_PROFILE_GALLERY": "1", "UITEST_PROFILE_GALLERY_LOADING": "1"])
        defer { app.terminate() }
        let media = app.buttons["profile.tab.media"].firstMatch
        reveal(media, in: app)
        media.tap()

        let skeleton = app.descendants(matching: .any)["profile.media.loading"].firstMatch
        XCTAssertTrue(skeleton.waitForExistence(timeout: 5))
        attach(app, "profile-media-grid-skeleton")

        let retry = app.buttons["profile.media.retry.320"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        reveal(retry, in: app)
        XCTAssertTrue(retry.isHittable)
        XCTAssertFalse(skeleton.exists)

        let tile = app.buttons["profile.media.tile.320"]
        let frame = tile.frame
        let sample = CGPoint(x: frame.minX + frame.width * 0.2, y: frame.minY + frame.height * 0.2)
        let placeholder = mediaColors(app, at: [sample])[0]
        attach(app, "profile-media-thumbnail-retry")
        retry.tap()

        let imageLoaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard !retry.exists else { return false }
            let current = self.mediaColors(app, at: [sample])[0]
            return zip(placeholder, current).contains { abs($0 - $1) > 40 }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [imageLoaded], timeout: 8), .completed)
        XCTAssertTrue(tile.isHittable)
        attach(app, "profile-media-thumbnail-recovered")
    }

    func testEditorLayoutInLightAndDarkAtDefaultAndAccessibilitySizes() {
        for scheme in ["light", "dark"] {
            for large in [false, true] {
                let app = launch(extra: large ? ["UITEST_DYNAMIC_TYPE_SIZE": "accessibilityXXXL"] : [:], scheme: scheme)
                let suffix = "\(scheme)-\(large ? "accessibilityXXXL" : "default")"
                let window = app.windows.firstMatch.frame
                openOverview(app)
                attach(app, "profile-editor-\(suffix)")
                let name = app.textFields["profile.basic.name"]
                XCTAssertGreaterThanOrEqual(name.frame.minX, 0)
                XCTAssertLessThanOrEqual(name.frame.maxX, window.maxX)
                let value = input(app, "profile.field.0.value")
                reveal(value, in: app)
                XCTAssertGreaterThan(value.frame.width, window.width * 0.6)
                XCTAssertTrue(app.buttons["profile.field.0.menu"].isHittable)
                attach(app, "profile-editor-fields-\(suffix)")
                for destination in ["featuredTags", "display"] {
                    openEditorLink(app, destination)
                    let target = destination == "display"
                        ? app.switches["profile.display.media"] : app.textFields["profile.featuredTags.input"]
                    reveal(target, in: app)
                    XCTAssertTrue(target.exists)
                    XCTAssertGreaterThanOrEqual(target.frame.minX, 0)
                    XCTAssertLessThanOrEqual(target.frame.maxX, window.maxX)
                    attach(app, "profile-\(destination)-\(suffix)")
                    back(app)
                }
                app.terminate()
            }
        }
    }

    private func launch(extra: [String: String] = [:], scheme: String = "light",
        animations: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_PROFILE_EXPERIENCE", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = ["UITEST_USE_FULL_APP": "1", "UITEST_COLOR_SCHEME": scheme]
        if !animations {
            app.launchArguments.append("UITEST_DISABLE_ANIMATIONS")
            app.launchEnvironment["UITEST_DISABLE_ANIMATIONS"] = "1"
        }
        app.launchEnvironment.merge(extra) { _, new in new }
        app.launch(isolatedFor: self)
        XCTAssertTrue(app.buttons["profile.moreButton"].waitForExistence(timeout: 10))
        return app
    }

    private func openOverview(_ app: XCUIApplication) {
        let edit = app.buttons["profile.editButton"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertEqual(edit.label, "Edit Profile")
        edit.tap()
        // The editor is one page; it is ready once the loaded name is editable.
        let name = app.textFields["profile.basic.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: name)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
    }

    private var limitsExceeded: String { "Some text exceeds this server’s limit. Shorten it before saving." }

    /// Multi-line inputs surface as text views, single-line ones as text fields.
    private func input(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func focus(_ field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        func hasFocus() -> Bool { field.value(forKey: "hasKeyboardFocus") as? Bool == true }
        let focused = NSPredicate { _, _ in hasFocus() }
        for _ in 0..<3 where !hasFocus() {
            field.tap()
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: 2)
        }
        XCTAssertTrue(hasFocus(), "The field never took the keyboard", file: file, line: line)
    }

    private func save(_ app: XCUIApplication) {
        app.buttons["profile.edit.save"].tap()
        XCTAssertTrue(app.buttons["profile.editButton"].waitForExistence(timeout: 8))
    }

    private func openEditorLink(_ app: XCUIApplication, _ destination: String) {
        let link = app.buttons["profile.edit.\(destination)"]
        reveal(link, in: app)
        link.tap()
    }

    private func back(_ app: XCUIApplication) {
        let button = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        _ = element.waitForExistence(timeout: 5)
        for _ in 0..<6 {
            if element.isHittable { return }
            app.swipeUp()
        }
    }

    private func waitLabel(_ element: XCUIElement, contains text: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
