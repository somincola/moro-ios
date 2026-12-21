import XCTest

@MainActor
final class SettingsHierarchyUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testContentControlsSwipeActionsInLightMode() { checkContentControlsSwipeActions(dark: false) }
    func testContentControlsSwipeActionsInDarkMode() { checkContentControlsSwipeActions(dark: true) }

    private func checkContentControlsSwipeActions(dark: Bool) {
        let app = launch(chinese: true, dark: dark)
        defer { app.terminate() }
        tap("settings.contentSafety", in: app)
        XCTAssertTrue(app.navigationBars["内容控制"].waitForExistence(timeout: 5))

        for (entry, row, action) in [
            ("settings.muted", app.buttons["governance.account.fixture-governance"],
             app.buttons["governance.release.fixture-governance"]),
            ("settings.blocked", app.buttons["governance.account.fixture-governance"],
             app.buttons["governance.release.fixture-governance"]),
            ("settings.filters", app.buttons["filters.rule.fixture-filter"],
             app.buttons["filters.delete.fixture-filter"]),
            ("settings.filters", app.staticTexts["filters.domain.blocked.example.invalid"],
             app.buttons["filters.unblock.blocked.example.invalid"]),
        ] {
            tap(entry, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 5), entry)
            let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -130, dy: 0)))
            XCTAssertTrue(action.waitForExistence(timeout: 5), entry)
            XCTAssertTrue(action.isHittable, entry)
            attach(app, "content-controls-\(entry)-\(dark ? "dark" : "light")-\(row.identifier)")
            action.tap()
            XCTAssertTrue(row.waitForNonExistence(timeout: 5), entry)
            back(app)
        }
    }

    func testPostingCopyAndSwitchesWithPinkTheme() {
        let app = launch(dark: true)
        defer { app.terminate() }
        tap("settings.posting", in: app)
        XCTAssertTrue(app.staticTexts["Default Post Language"].exists)
        let altText = app.switches["settings.confirm.altText"]
        XCTAssertEqual(altText.label, "Ask before posting media without alt text")
        let original = altText.value as? String
        altText.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        XCTAssertNotEqual(altText.value as? String, original)
        altText.tap()
        XCTAssertEqual(altText.value as? String, original)
        attach(app, "settings-posting-english-dark-pink-theme")
    }

    func testPushChangeSyncsAfterImmediatelyReturning() {
        let app = launch(pushSync: true)
        defer { app.terminate() }
        tap("settings.notifications", in: app)
        let mentions = readyPushMentionsSwitch(in: app)
        let original = mentions.value as? String
        let expected = ["1", "On"].contains(original ?? "") ? "off" : "on"
        mentions.tap()
        back(app)
        closeSettingsSheet(app)
        let check = app.buttons["settings.harness.checkPush"]
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        check.tap()
        let result = app.staticTexts["settings.harness.serverMentions"]
        XCTAssertTrue(result.wait(for: \.label, toEqual: expected, timeout: 8), result.label)
        app.buttons["settings.sheet.open"].tap()
        tap("settings.notifications", in: app)
        XCTAssertNotEqual(mentions.value as? String, original)
        mentions.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "notificationSettings.push.saving").firstMatch.waitForNonExistence(timeout: 8))
        back(app)
    }

    func testPushLayoutDefaultsAndChoicesPersistAcrossRelaunch() {
        let app = launch()
        defer { app.terminate() }
        func openLayout() {
            tap("settings.notifications", in: app)
            tap("notificationSettings.push.layout", in: app)
        }
        func pick(_ identifier: String, _ label: String) {
            tap(identifier, in: app)
            let choice = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5), label)
            choice.tap()
        }
        openLayout()
        let title = app.staticTexts["pushLayout.preview.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Alice in Wonderland favorited your post")
        XCTAssertTrue(app.images["pushLayout.preview.avatar"].exists)
        XCTAssertFalse(app.buttons["pushLayout.reset"].exists)
        attach(app, "push-layout-default")

        pick("pushLayout.symbol.favourite", "⭐️")
        XCTAssertTrue(title.label.hasPrefix("⭐️ · "), title.label)
        pick("pushLayout.symbol.reblog", "🔁")
        XCTAssertTrue(title.label.hasPrefix("🔁 · "), title.label)
        tap("pushLayout.showAvatar", in: app)
        XCTAssertFalse(app.images["pushLayout.preview.avatar"].exists)
        attach(app, "push-layout-configured")

        app.terminate()
        app.launch(isolatedFor: self)
        openLayout()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.hasPrefix("⭐️ · "), title.label)
        XCTAssertFalse(app.images["pushLayout.preview.avatar"].exists)

        pick("pushLayout.symbol.favourite", "None")
        XCTAssertEqual(title.label, "Alice in Wonderland favorited your post")
    }

    func testChinesePushLayoutSupportsFrequentMoreTypesCustomSymbolAndReset() {
        let app = launch(chinese: true)
        defer { app.terminate() }
        tap("settings.notifications", in: app)
        tap("notificationSettings.push.layout", in: app)

        let title = app.staticTexts["pushLayout.preview.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "漫游仙境的 Alice 喜欢了你的嘟文")
        attach(app, "push-layout-chinese-default")

        // Change Boost symbol directly from the list; preview updates to Boost.
        tap("pushLayout.symbol.reblog", in: app)
        let boostChoice = app.buttons.matching(NSPredicate(format: "label == %@", "🔁")).firstMatch
        XCTAssertTrue(boostChoice.waitForExistence(timeout: 5))
        boostChoice.tap()
        XCTAssertTrue(title.label.hasPrefix("🔁 · "), title.label)

        // Follow has no body; picking a symbol switches preview cleanly without blank body text.
        tap("pushLayout.symbol.follow", in: app)
        let followChoice = app.buttons.matching(NSPredicate(format: "label == %@", "👋")).firstMatch
        XCTAssertTrue(followChoice.waitForExistence(timeout: 5))
        followChoice.tap()
        XCTAssertTrue(title.label.hasPrefix("👋 · "), title.label)
        XCTAssertFalse(app.staticTexts["pushLayout.preview.body"].exists)
        attach(app, "push-layout-chinese-follow")

        // Custom symbol on Favourite.
        tap("pushLayout.symbol.favourite", in: app)
        app.buttons["自选符号"].tap()
        let input = app.alerts.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("Z")
        app.alerts.buttons["保存"].tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "Z · "), object: title)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)

        // Expand More notification types and verify an infrequent type is reachable.
        tap("pushLayout.moreTypes", in: app)
        let quoteRow = app.buttons["pushLayout.symbol.quote"]
        for _ in 0..<5 where !quoteRow.isHittable { app.swipeUp() }
        XCTAssertTrue(quoteRow.waitForExistence(timeout: 5))

        // Restore defaults returns Favourite preview to clean title with no prefix.
        tap("pushLayout.reset", in: app)
        let restored = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "漫游仙境的 Alice 喜欢了你的嘟文"),
            object: title
        )
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
        XCTAssertFalse(app.buttons["pushLayout.reset"].exists)
    }

    func testPushQuickActionsAndSubtitlePreviewSettings() {
        let app = launch(chinese: true, dark: false)
        defer { app.terminate() }

        // Open Quick Actions from Notification Settings.
        tap("settings.notifications", in: app)
        tap("notificationSettings.push.quickActions", in: app)

        let favourite = app.switches["pushQuickActions.toggle.favourite"]
        let boost = app.switches["pushQuickActions.toggle.boost"]
        let bookmark = app.switches["pushQuickActions.toggle.bookmark"]
        let reply = app.switches["pushQuickActions.toggle.reply"]
        XCTAssertTrue(favourite.waitForExistence(timeout: 5))
        XCTAssertEqual(favourite.value as? String, "1")
        XCTAssertEqual(boost.value as? String, "0")
        XCTAssertEqual(bookmark.value as? String, "0")
        XCTAssertEqual(reply.value as? String, "0")
        XCTAssertFalse(app.switches["pushQuickActions.boostRequireAuth"].exists)
        XCTAssertFalse(app.buttons["pushQuickActions.reset"].exists)

        // Enabling boost reveals the lock-screen authentication toggle (default ON) and reset button.
        tap("pushQuickActions.toggle.boost", in: app)
        let boostAuth = app.switches["pushQuickActions.boostRequireAuth"]
        XCTAssertTrue(boostAuth.waitForExistence(timeout: 5))
        XCTAssertEqual(boostAuth.value as? String, "1")
        XCTAssertTrue(app.buttons["pushQuickActions.reset"].exists)

        tap("pushQuickActions.toggle.bookmark", in: app)
        attach(app, "push-quick-actions-settings")

        // Toggle reorder edit mode on and off cleanly.
        tap("pushQuickActions.reorder", in: app)
        attach(app, "push-quick-actions-reorder")
        tap("pushQuickActions.reorder", in: app)

        // Also check subtitle mode preview in Push Layout settings.
        back(app)
        tap("notificationSettings.push.layout", in: app)
        XCTAssertFalse(app.staticTexts["pushLayout.preview.subtitle"].exists)
        tap("pushLayout.accountSubtitleMode", in: app)
        let always = app.buttons.matching(NSPredicate(format: "label == %@", "始终")).firstMatch
        XCTAssertTrue(always.waitForExistence(timeout: 5))
        always.tap()
        XCTAssertTrue(app.staticTexts["pushLayout.preview.subtitle"].waitForExistence(timeout: 5))
        attach(app, "push-layout-subtitle-preview")
        tap("pushLayout.reset", in: app)
        XCTAssertTrue(app.staticTexts["pushLayout.preview.subtitle"].waitForNonExistence(timeout: 5))

        // Verify Quick Actions is also linked from Interactions & Customization.
        back(app)
        back(app)
        tap("settings.interactions", in: app)
        tap("settings.interactions.pushQuickActions", in: app, activate: false)
        attach(app, "settings-interactions-push-quick-actions")
    }

    func testPushLayoutAtLargestTextRemainsUsable() {
        let app = launch(chinese: true, large: true)
        defer { app.terminate() }
        tap("settings.notifications", in: app)
        tap("notificationSettings.push.layout", in: app)
        app.swipeUp()
        let favouriteRow = app.buttons["pushLayout.symbol.favourite"]
        for _ in 0..<5 where !favouriteRow.isHittable { app.swipeUp() }
        XCTAssertTrue(favouriteRow.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(favouriteRow.frame.height, 44)
        favouriteRow.tap()
        let heart = app.buttons.matching(NSPredicate(format: "label == %@", "❤️")).firstMatch
        XCTAssertTrue(heart.waitForExistence(timeout: 5))
        heart.tap()
        for _ in 0..<5 where !app.staticTexts["pushLayout.preview.title"].isHittable { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["pushLayout.preview.title"].label.hasPrefix("❤️ · "))
        attach(app, "push-layout-chinese-large-text")
    }

    func testPushFailureKeepsChoiceAndOffersRetry() {
        let app = launch(pushSync: true, pushFailure: true)
        defer { app.terminate() }
        tap("settings.notifications", in: app)
        let mentions = readyPushMentionsSwitch(in: app)
        let original = mentions.value as? String
        mentions.tap()
        let changed = mentions.value as? String
        let retry = app.buttons["notificationSettings.push.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(retry.frame.height, 44)
        XCTAssertNotEqual(original, changed)
        XCTAssertEqual(mentions.value as? String, changed)
        attach(app, "push-save-failure-preserves-choice")
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 8))
        let saving = app.descendants(matching: .any).matching(identifier: "notificationSettings.push.saving").firstMatch
        XCTAssertTrue(saving.waitForNonExistence(timeout: 8))
        XCTAssertFalse(retry.exists)
        XCTAssertEqual(mentions.value as? String, changed)
        back(app)
        closeSettingsSheet(app)
        app.buttons["settings.harness.checkPush"].tap()
        let expected = ["1", "On"].contains(changed ?? "") ? "on" : "off"
        let result = app.staticTexts["settings.harness.serverMentions"]
        XCTAssertTrue(NSPredicate(format: "label == %@", expected).evaluate(with: result)
            || XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label == %@", expected), evaluatedWith: result)], timeout: 5) == .completed)
        app.buttons["settings.sheet.open"].tap()
        tap("settings.notifications", in: app)
        mentions.tap()
        XCTAssertTrue(saving.waitForNonExistence(timeout: 8))
    }

    func testPushFailureAfterReturningStillShowsNotice() {
        let app = launch(pushSync: true, pushFailure: true)
        defer { app.terminate() }
        tap("settings.notifications", in: app)
        let mentions = readyPushMentionsSwitch(in: app)
        mentions.tap()
        back(app)
        XCTAssertTrue(app.navigationBars["Settings"].exists)
        let notice = app.descendants(matching: .any).matching(identifier: "settings.saveErrorNotice").firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 6))
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.isHittable)
        attach(app, "push-save-failure-after-returning")
        tap("settings.notifications", in: app)
        let saving = app.descendants(matching: .any).matching(identifier: "notificationSettings.push.saving").firstMatch
        XCTAssertTrue(saving.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.buttons["notificationSettings.push.retry"].exists)
        mentions.tap()
        XCTAssertTrue(saving.waitForNonExistence(timeout: 8))
    }

    func testHomeScopesAndLocalPreferencePersistence() throws {
        let app = launch(dark: true)
        defer { app.terminate() }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["settings.preferences"].exists)
        XCTAssertTrue(app.buttons["settings.accounts"].exists)
        XCTAssertFalse(app.buttons["settings.profile"].exists)
        XCTAssertFalse(app.buttons["settings.accountActions"].exists)
        XCTAssertFalse(app.staticTexts["settings.currentAccount"].exists)
        attach(app, "settings-home-english-dark")
        tap("settings.display", in: app)
        tap("settings.appIcon", in: app, activate: false)
        let icon = app.buttons["settings.appIcon"]
        XCTAssertEqual(icon.label, "App Icon")
        let iconName = try XCTUnwrap(icon.value as? String)
        XCTAssertFalse(iconName.isEmpty)
        XCTAssertFalse(icon.staticTexts[iconName].exists)
        attach(app, "settings-current-app-icon-english-dark")
        tap("settings.appIcon", in: app)
        XCTAssertTrue(app.navigationBars["App Icon"].waitForExistence(timeout: 5))
        back(app)
        back(app)

        tap("settings.reading", in: app)
        XCTAssertEqual(app.switches["settings.reading.playAnimations"].label, "Emoji animations")
        let banner = app.switches["settings.reading.newPostBanner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        let original = banner.value as? String
        banner.tap()
        let changed = banner.value as? String
        XCTAssertNotEqual(original, changed)
        XCTAssertFalse(app.buttons["settings.postLanguage"].exists)
        attach(app, "settings-reading-english-dark")

        app.terminate()
        app.launch(isolatedFor: self)
        tap("settings.reading", in: app)
        XCTAssertEqual(banner.value as? String, changed)
        banner.tap()
        XCTAssertEqual(banner.value as? String, original)
        back(app)

        tap("settings.posting", in: app)
        XCTAssertTrue(app.buttons["settings.postLanguage"].exists)
        XCTAssertTrue(app.switches["settings.confirm.altText"].exists)
        tap("settings.defaultVisibility", in: app)
        XCTAssertTrue(app.buttons["settings.visibility.public"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.visibility.mentionedOnly"].exists)
        attach(app, "settings-default-visibility-english-dark")
        back(app)
        tap("settings.emoji", in: app)
        back(app)
        XCTAssertTrue(app.navigationBars["Posting"].exists)
        attach(app, "settings-posting-english-dark")
        back(app)

        tap("settings.privacy", in: app)
        XCTAssertTrue(app.switches["settings.privacy.approveFollows"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings.defaultVisibility"].exists)
        back(app)

        tap("settings.accounts", in: app)
        XCTAssertFalse(app.buttons["accountManagement.serverAccountSettings"].exists)
        tap("settings.logout", in: app)
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 3))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Account"].exists)
        tap("settings.profile", in: app, activate: false)
        tap("settings.server", in: app, activate: false)
        attach(app, "settings-account-english-dark")
        tap("settings.accountActions", in: app)
        let deletion = app.buttons["accountManagement.serverAccountSettings"]
        XCTAssertTrue(deletion.waitForExistence(timeout: 5))
        XCTAssertTrue(deletion.isHittable)
        XCTAssertEqual(deletion.label, "Delete Account")
        XCTAssertGreaterThanOrEqual(deletion.frame.height, 44)
        XCTAssertLessThanOrEqual(deletion.frame.height, 56)
        XCTAssertTrue(app.navigationBars["Delete Account"].exists)
        attach(app, "settings-delete-account-english-dark")
    }

    func testNotificationSwipeSettingsOfferPerDirectionChoicesOnlyWhenEnabled() {
        let app = launch()
        defer { app.terminate() }
        tap("settings.notifications", in: app)
        tap("notificationSettings.swipes", in: app)
        let toggle = app.switches["notificationSwipes.enabled"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        if toggle.value as? String == "1" { toggle.tap() }
        let left = app.buttons["notificationSwipes.reply.left"]
        XCTAssertFalse(left.exists)
        toggle.tap()
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["notificationSwipes.reply.right"].isHittable)
        attach(app, "notification-swipe-settings")
        left.tap()
        let view = app.buttons["View post"]
        XCTAssertTrue(view.waitForExistence(timeout: 5))
        view.tap()
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        XCTAssertTrue(left.label.contains("View post") || (left.value as? String)?.contains("View post") == true)
        toggle.tap()
        XCTAssertFalse(left.exists)
    }

    func testInteractionsCustomizationMenuHousesLongPressToggleAndGestures() {
        let app = launch(chinese: true)
        defer { app.terminate() }
        tap("settings.interactions", in: app)
        XCTAssertTrue(app.navigationBars["交互与自定义"].waitForExistence(timeout: 5))

        let longPressSwitch = app.switches["settings.interactions.toolbarLongPress"]
        XCTAssertTrue(longPressSwitch.waitForExistence(timeout: 5))
        XCTAssertEqual(longPressSwitch.value as? String, "1")
        XCTAssertTrue(app.buttons["settings.reading.postSwipeGestures"].exists)
        XCTAssertTrue(app.buttons["notificationSettings.swipes"].exists)
        attach(app, "settings-interactions-customization-zh")

        longPressSwitch.tap()
        XCTAssertEqual(longPressSwitch.value as? String, "0")
        longPressSwitch.tap()
        XCTAssertEqual(longPressSwitch.value as? String, "1")
    }

    func testProfileDisplayAndNotificationScopesAreSeparate() {
        let app = launch()
        defer { app.terminate() }
        tap("settings.reading", in: app)
        tap("settings.profileReading", in: app)
        let local = app.switches["profile.display.featuredTags"]
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["profile.display.media"].exists)
        let original = local.value as? String
        local.tap()
        let changed = local.value as? String
        app.buttons["profile.display.save"].tap()
        tap("settings.profileReading", in: app)
        XCTAssertEqual(local.value as? String, changed)
        local.tap()
        app.buttons["profile.display.save"].tap()
        back(app)

        tap("settings.accounts", in: app)
        tap("settings.profile", in: app)
        tap("profile.edit.display", in: app)
        XCTAssertTrue(app.switches["profile.display.media"].waitForExistence(timeout: 5))
        XCTAssertTrue(["1", "On"].contains(app.switches["profile.display.media"].value as? String ?? ""))
        XCTAssertFalse(local.exists)
        XCTAssertFalse(app.buttons["profile.display.save"].isEnabled)
        attach(app, "settings-public-profile-display")
        back(app)
        back(app)
        back(app)

        XCTAssertFalse(app.buttons["settings.notificationRules"].exists)
        tap("settings.notifications", in: app)
        XCTAssertTrue(app.navigationBars["Notifications"].exists)
        XCTAssertTrue(app.switches["notificationSettings.push.mentions"].waitForExistence(timeout: 5))
        attach(app, "settings-notifications-push")
        tap("notificationSettings.push.receiveFrom", in: app)
        XCTAssertTrue(app.buttons["notificationSettings.push.source.anyone"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["notificationSettings.push.source.noone"].exists)
        attach(app, "settings-notifications-receive-from")
        back(app)
        app.swipeUp()
        attach(app, "settings-notifications-rules")
    }

    func testChineseDarkModeAndLargestTextKeepMenusReachable() {
        let standard = launch(chinese: true)
        XCTAssertTrue(standard.navigationBars["设置"].waitForExistence(timeout: 8))
        attach(standard, "settings-home-chinese-dark")
        standard.terminate()

        let app = launch(chinese: true, large: true)
        defer { app.terminate() }
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 8))
        attach(app, "settings-home-chinese-dark-large")
        tap("settings.display", in: app)
        tap("settings.appIcon", in: app, activate: false)
        XCTAssertFalse(app.buttons["settings.appIcon"].label.contains("默认"))
        attach(app, "settings-current-app-icon-chinese-dark-large")
        back(app)
        tap("settings.reading", in: app)
        let banner = app.switches["settings.reading.newPostBanner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(banner.frame.height, 44)
        tap("settings.profileReading", in: app)
        XCTAssertTrue(app.switches["profile.display.featuredTags"].waitForExistence(timeout: 5))
        attach(app, "settings-local-profile-chinese-dark-large")
        back(app)
        back(app)
        tap("settings.posting", in: app)
        let altText = app.switches["settings.confirm.altText"]
        XCTAssertEqual(altText.label, "发布无替代文本的媒体时询问")
        XCTAssertGreaterThan(altText.frame.height, 44)
        attach(app, "settings-posting-chinese-dark-large")
        back(app)
        tap("settings.privacy", in: app)
        XCTAssertTrue(app.navigationBars["隐私"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["settings.privacy.approveFollows"].waitForExistence(timeout: 5))
        attach(app, "settings-privacy-chinese-dark-large")
        back(app)
        tap("settings.contentSafety", in: app)
        tap("settings.filters", in: app)
        back(app)
        back(app)
        XCTAssertFalse(app.staticTexts["settings.currentAccount"].exists)
        tap("settings.accounts", in: app)
        attach(app, "settings-account-chinese-dark-large")
        tap("settings.accountActions", in: app)
        let deletion = app.buttons["accountManagement.serverAccountSettings"]
        XCTAssertTrue(deletion.waitForExistence(timeout: 5))
        XCTAssertTrue(deletion.isHittable)
        XCTAssertGreaterThanOrEqual(deletion.frame.height, 44)
        XCTAssertGreaterThanOrEqual(deletion.frame.minX, 0)
        XCTAssertLessThanOrEqual(deletion.frame.maxX, app.windows.firstMatch.frame.maxX)
        attach(app, "settings-delete-account-chinese-dark-large")
    }

    func testSensitiveContentSettings() {
        let app = launch(dark: true)
        defer { app.terminate() }
        tap("settings.reading", in: app)
        tap("settings.sensitiveMedia", in: app)
        let warnAll = app.buttons["settings.sensitiveMedia.hideAll"]
        XCTAssertTrue(warnAll.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.sensitiveMedia.default"].isSelected)
        attach(app, "settings-sensitive-media-choice")
        warnAll.tap()
        XCTAssertTrue(warnAll.isSelected)
        back(app)
        let row = app.buttons["settings.sensitiveMedia"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Always Warn"))
        let expand = app.switches["settings.expandContentWarnings"]
        XCTAssertEqual(expand.label, "Always expand posts with content warnings")
        let original = expand.value as? String
        expand.tap()
        XCTAssertNotEqual(expand.value as? String, original)
        attach(app, "settings-sensitive-content-section")
        // Restore defaults for other tests.
        expand.tap()
        tap("settings.sensitiveMedia", in: app)
        app.buttons["settings.sensitiveMedia.default"].tap()
        back(app)
    }

    func testAccountPageAndReportStyleChoicePages() {
        let app = launch(dark: true)
        defer { app.terminate() }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["settings.notificationRules"].exists)

        tap("settings.about", in: app)
        let follow = app.buttons["about.followAuthor"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        XCTAssertTrue(follow.label.contains("Follow the Developer"))
        let followX = app.links["about.followX"].exists
            ? app.links["about.followX"]
            : app.buttons["about.followX"]
        XCTAssertTrue(followX.waitForExistence(timeout: 5))
        XCTAssertTrue(followX.label.contains("@Moro_App"))
        attach(app, "settings-about-follow-author")
        back(app)

        tap("settings.accounts", in: app)
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
        tap("settings.profile", in: app, activate: false)
        tap("settings.server", in: app, activate: false)
        tap("settings.accountActions", in: app, activate: false)
        attach(app, "settings-account-page")
        back(app)

        tap("settings.notifications", in: app)
        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["notificationSettings.push.mentions"].waitForExistence(timeout: 5))
        attach(app, "settings-notifications-page")
        tap("notificationSettings.push.receiveFrom", in: app)
        XCTAssertTrue(app.buttons["notificationSettings.push.source.anyone"].waitForExistence(timeout: 5))
        attach(app, "settings-notifications-receive-from")
        back(app)
        let rule = app.buttons["notificationSettings.rule.notFollowing"]
        XCTAssertTrue(rule.waitForExistence(timeout: 5))
        tap("notificationSettings.rule.notFollowing", in: app)
        XCTAssertTrue(app.buttons["notificationSettings.choice.filter"].waitForExistence(timeout: 5))
        attach(app, "settings-notifications-rule-choice")
        back(app)
        app.swipeUp()
        attach(app, "settings-notifications-rules")
        back(app)

        tap("settings.posting", in: app)
        tap("settings.defaultVisibility", in: app)
        XCTAssertTrue(app.buttons["settings.visibility.public"].waitForExistence(timeout: 5))
        attach(app, "settings-default-visibility")
    }

    func testFilterEditorShowsThreeActionsAndUpdatesToBlur() {
        let app = launch(dark: false)
        defer { app.terminate() }

        tap("settings.contentSafety", in: app)
        tap("settings.filters", in: app)

        let ruleRow = app.buttons["filters.rule.fixture-filter"]
        XCTAssertTrue(ruleRow.waitForExistence(timeout: 5))
        ruleRow.tap()

        XCTAssertTrue(app.textFields["filters.editor.title"].waitForExistence(timeout: 5))

        // With only 1 keyword row, the delete button must be disabled.
        let firstDelete = app.buttons["filters.editor.keyword.0.delete"]
        XCTAssertTrue(firstDelete.waitForExistence(timeout: 5))
        XCTAssertFalse(firstDelete.isEnabled)

        // Add a second keyword row, enter text, and toggle whole-word matching off.
        tap("filters.editor.addKeyword", in: app)
        let secondKeyword = app.textFields["filters.editor.keyword.1"]
        XCTAssertTrue(secondKeyword.waitForExistence(timeout: 5))
        XCTAssertTrue(firstDelete.isEnabled)
        secondKeyword.tap()
        secondKeyword.typeText("ads")

        let secondWholeWord = app.buttons["filters.editor.keyword.1.wholeWord"]
        XCTAssertTrue(secondWholeWord.waitForExistence(timeout: 5))
        XCTAssertTrue(secondWholeWord.isSelected)
        secondWholeWord.tap()
        XCTAssertFalse(secondWholeWord.isSelected)

        // Add a third keyword row and delete it explicitly.
        tap("filters.editor.addKeyword", in: app)
        let thirdKeyword = app.textFields["filters.editor.keyword.2"]
        XCTAssertTrue(thirdKeyword.waitForExistence(timeout: 5))
        tap("filters.editor.keyword.2.delete", in: app)
        XCTAssertTrue(thirdKeyword.waitForNonExistence(timeout: 5))
        attach(app, "filters-editor-multi-keywords")

        let warnRow = app.buttons["filters.editor.action.warn"]
        let blurRow = app.buttons["filters.editor.action.blur"]
        let hideRow = app.buttons["filters.editor.action.hide"]

        tap("filters.editor.action.warn", in: app, activate: false)
        XCTAssertTrue(warnRow.isSelected)
        tap("filters.editor.action.hide", in: app, activate: false)
        XCTAssertFalse(hideRow.isSelected)
        tap("filters.editor.action.blur", in: app, activate: true)
        XCTAssertTrue(blurRow.isSelected)
        attach(app, "filters-editor-blur-selected")

        let saveButton = app.buttons["filters.editor.save"].exists
            ? app.buttons["filters.editor.save"]
            : app.buttons["Save"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 5))
        saveButton.tap()

        XCTAssertTrue(ruleRow.waitForExistence(timeout: 5))
        XCTAssertTrue(ruleRow.label.contains("Hide media with a warning"))
        XCTAssertTrue(ruleRow.label.contains("ads"))
        attach(app, "filters-list-after-blur-update")
    }

    private func launch(chinese: Bool = false, large: Bool = false, dark: Bool? = nil, pushSync: Bool = false, pushFailure: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_SETTINGS_SHEET", "UITEST_DISABLE_ANIMATIONS",
            "-AppleLanguages", chinese ? "(zh-Hans)" : "(en)",
            "-AppleLocale", chinese ? "zh_CN" : "en_US",
            "-contentLinkColor", "pink",
        ]
        app.launchEnvironment["UITEST_SETTINGS_SHEET"] = "1"
        app.launchEnvironment["UITEST_SETTINGS_ACCOUNT"] = "1"
        app.launchEnvironment["UITEST_DISABLE_ANIMATIONS"] = "1"
        app.launchEnvironment["UITEST_USE_FULL_APP"] = "1"
        app.launchEnvironment["UITEST_COLOR_SCHEME"] = (dark ?? chinese) ? "dark" : "light"
        if pushSync { app.launchEnvironment["UITEST_SETTINGS_PUSH_SYNC"] = "1" }
        if pushFailure { app.launchEnvironment["UITEST_PUSH_SAVE_FAILS_ONCE"] = "1" }
        if large { app.launchEnvironment["UITEST_DYNAMIC_TYPE_SIZE"] = "accessibilityXXXL" }
        app.launch(isolatedFor: self)
        return app
    }

    private func readyPushMentionsSwitch(in app: XCUIApplication) -> XCUIElement {
        // The delayed initial GET shows a disabled placeholder before the server value arrives.
        let mentions = app.switches["notificationSettings.push.mentions"]
        XCTAssertTrue(mentions.waitForExistence(timeout: 5))
        XCTAssertTrue(mentions.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        return mentions
    }

    private func back(_ app: XCUIApplication) { app.navigationBars.buttons.firstMatch.tap() }

    private func closeSettingsSheet(_ app: XCUIApplication) {
        let close = app.buttons["settings.sheet.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
    }

    private func tap(_ identifier: String, in app: XCUIApplication, activate: Bool = true) {
        // Typed queries first: an `.any` query fetches attributes for every element,
        // and that logging volume can get the app's log client quarantined.
        var element = app.buttons[identifier]
        if !element.waitForExistence(timeout: 2) {
            let toggle = app.switches[identifier]
            element = toggle.exists
                ? toggle : app.descendants(matching: .any).matching(identifier: identifier).firstMatch
            _ = element.waitForExistence(timeout: 1)
        }
        var swiped = false
        for _ in 0..<10 where !element.exists || !element.isHittable { app.swipeUp(); swiped = true }
        for _ in 0..<10 where !element.exists || !element.isHittable { app.swipeDown(); swiped = true }
        // A tap while the list still glides after a swipe only stops the scroll.
        if swiped { waitUntilSettled(element) }
        XCTAssertTrue(element.exists, identifier)
        XCTAssertTrue(element.isHittable, identifier)
        XCTAssertGreaterThanOrEqual(element.frame.minX, 0)
        XCTAssertLessThanOrEqual(element.frame.maxX, app.windows.firstMatch.frame.maxX)
        if activate { element.tap() }
    }

    private func waitUntilSettled(_ element: XCUIElement) {
        var previous = element.frame.minY
        let settled = NSPredicate { _, _ in
            let current = element.frame.minY
            defer { previous = current }
            return abs(current - previous) < 0.5
        }
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 5)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
