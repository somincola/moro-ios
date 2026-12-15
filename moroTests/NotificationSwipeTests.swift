import CoreGraphics
import Foundation
import Testing
@testable import moro

@MainActor
struct NotificationSwipeTests {
    private func row(_ type: String, reply: Bool = false, visibility: String? = "public",
                     missing: Bool = false, warning: String? = nil) -> NotificationDisplayItem {
        let status = Status(id: "post", content: "", createdAt: .now, account: ThreadReadingFixtures.other,
                            mediaAttachments: [], favouritesCount: 0, reblogsCount: 0, repliesCount: 0,
                            bookmarked: false, favourited: false, reblogged: false,
                            inReplyToID: reply ? "parent" : nil, spoilerText: warning, visibility: visibility)
        return NotificationDisplayItem(from: NotificationItem(id: "notification", type: type,
            createdAt: .now, account: ThreadReadingFixtures.other, status: missing ? nil : status))
    }

    @Test func disabledByDefaultAndPersistsWithoutChangingTimelineSwipes() throws {
        let name = "notification-swipes-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(userDefaults: defaults)
        settings.postSwipeLeftAction = .copyText
        settings.postSwipeRightAction = .bookmark
        let reply = row("mention", reply: true)
        #expect(settings.notificationSwipes.action(for: reply, direction: .left) == .none)
        settings.notificationSwipes.enabled = true
        for item in [reply, row("mention"), row("status")] {
            #expect(settings.notificationSwipes.action(for: item, direction: .left) == .favourite)
            #expect(settings.notificationSwipes.action(for: item, direction: .right) == .reply)
        }
        settings.notificationSwipes[.reply, .left] = .boost
        settings.notificationSwipes[.status, .right] = .none
        let restored = AppSettings(userDefaults: defaults)
        #expect(restored.notificationSwipes.action(for: reply, direction: .left) == .boost)
        #expect(restored.notificationSwipes.action(for: row("mention"), direction: .left) == .favourite)
        #expect(restored.notificationSwipes.action(for: row("status"), direction: .right) == .none)
        #expect(restored.postSwipeLeftAction == .copyText)
        #expect(restored.postSwipeRightAction == .bookmark)
        restored.notificationSwipes.enabled = false
        #expect(restored.notificationSwipes.action(for: reply, direction: .left) == .none)
        #expect(restored.notificationSwipes[.reply, .left] == .boost)
    }

    @Test func passiveNotificationsOnlyOfferRelevantReadActions() throws {
        var prefs = NotificationSwipePreferences()
        prefs.enabled = true
        for type in ["favourite", "reblog", "follow", "quote", "quoted_update", "update", "poll"] {
            let item = row(type)
            let category = try #require(NotificationSwipeCategory(item))
            #expect(prefs.action(for: item, direction: .left) == .none)
            #expect(prefs.action(for: item, direction: .right) == .none)
            for write in [NotificationSwipeAction.favourite, .reply, .boost] {
                prefs[category, .left] = write
                #expect(prefs.action(for: item, direction: .left) == .none)
            }
            prefs[category, .left] = .people
            prefs[category, .right] = .viewPost
            let people: NotificationSwipeAction = ["favourite", "reblog", "follow"].contains(type) ? .people : .none
            #expect(prefs.action(for: item, direction: .left) == people)
            let post: NotificationSwipeAction = ["follow", "quoted_update"].contains(type) ? .none : .viewPost
            #expect(prefs.action(for: item, direction: .right) == post)
        }
        for type in ["follow_request", "admin.report", "moderation_warning", "other"] {
            #expect(NotificationSwipeCategory(row(type)) == nil)
        }
    }

    @Test func hiddenPostsMissingTargetsAndInvalidBindingsCannotMutate() throws {
        var prefs = NotificationSwipePreferences()
        prefs.enabled = true
        prefs[.mention, .left] = .boost
        for visibility in ["direct", "private", nil, "future"] {
            #expect(prefs.action(for: row("mention", visibility: visibility), direction: .left) == .none)
        }
        #expect(prefs.action(for: row("mention", visibility: "unlisted"), direction: .left) == .boost)
        for item in [row("mention", missing: true), row("mention", warning: "CW")] {
            #expect(prefs.action(for: item, direction: .left) == .none)
            #expect(prefs.action(for: item, direction: .right) == .none)
        }
        let raw = Data(#"{"enabled":true,"choices":{"follow.left":"boost","mention.right":"future"}}"#.utf8)
        let invalid = try JSONDecoder().decode(NotificationSwipePreferences.self, from: raw)
        #expect(invalid.action(for: row("follow"), direction: .left) == .none)
        #expect(invalid.action(for: row("mention"), direction: .right) == .none)
    }

    @Test func sharedGestureReservesScrollBackEdgeAndCancelsDragBackInEitherDirection() {
        func direction(_ dx: CGFloat, _ dy: CGFloat = 0, start: CGFloat = 150, rtl: Bool = false,
                       left: Bool = true) -> PostSwipeDirection? {
            PostSwipeGestureEngine.shouldBegin(translation: CGPoint(x: dx, y: dy), velocity: .zero,
                startLocationInWindow: CGPoint(x: start, y: 100), windowWidth: 320,
                isRTL: rtl, reservesLeadingEdgeForSystemPop: true, leftEnabled: left, rightEnabled: true)
        }
        #expect(direction(12, 80) == nil)
        #expect(direction(90, start: 10) == nil)
        #expect(direction(-90, start: 310, rtl: true) == nil)
        #expect(direction(-90, rtl: true) == .left)
        #expect(direction(90, rtl: true) == .right)
        #expect(direction(-90, left: false) == nil)
        for side in [PostSwipeDirection.left, .right] {
            var engine = PostSwipeGestureEngine()
            let dx: CGFloat = side == .left ? -100 : 100
            engine.begin(direction: side, isAvailable: true)
            #expect(engine.update(rawTranslationX: dx) == .armed)
            _ = engine.update(rawTranslationX: dx / 3)
            let cancelled = engine.end()
            #expect(!cancelled.shouldExecute)
            engine.begin(direction: side, isAvailable: true)
            _ = engine.update(rawTranslationX: dx)
            let completed = engine.end()
            #expect(completed.shouldExecute && completed.direction == side)
        }
    }
}
