import Foundation
import Testing
@testable import moro

@MainActor
struct ProfilePresentationTests {
    @Test func shorterRetainedPageClampsAndHeaderResizePreservesDepth() {
        #expect(ProfileStickyTabLogic.reachableTarget(900, maximum: 420, pin: 400) == 420)
        #expect(ProfileStickyTabLogic.reachableTarget(410, maximum: 400, pin: 400) == 400)
        #expect(ProfileStickyTabLogic.reachableTarget(410, maximum: 350, pin: 400) == 410)
        #expect(ProfileStickyTabLogic.adjustedOffset(410, from: 400, to: 250) == 260)
        #expect(ProfileStickyTabLogic.adjustedOffset(1800, from: 400, to: 600) == 2000)
        #expect(ProfileStickyTabLogic.adjustedOffset(100, from: 400, to: 600) == 100)
        var state = ProfileChromeState()
        state.updateHeaderHeight(500)
        state.updateTabBarHeight(130, for: .posts)
        state.updateTabBarHeight(58, for: .replies)
        state.updateTabBarHeight(64, for: .posts)
        #expect(state.layout(for: .posts, viewportHeight: 700, topChromeHeight: 100).pinnedContentHeight == 536)
        #expect(state.layout(for: .replies, viewportHeight: 700, topChromeHeight: 100).tabBarHeight == 58)
    }

    @Test @MainActor func featuredTagsNeedBothVisibilityAndContent() {
        let tags = [FeaturedTag(id: "1", name: "moro")]
        #expect(ProfilePresentationPreferences.shouldShowTags(enabled: true, tags: tags))
        #expect(!ProfilePresentationPreferences.shouldShowTags(enabled: false, tags: tags))
        #expect(!ProfilePresentationPreferences.shouldShowTags(enabled: true, tags: []))
        #expect(!ProfilePresentationPreferences.shouldShowTags(enabled: false, tags: []))
    }

    @Test @MainActor func featuredTagVisibilityPersistsWithoutCrossingAccounts() throws {
        let suite = "profile-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = ProfilePresentationPreferences(defaults: defaults)
        first.setShowsFeaturedTags(false, accountKey: "A")
        let restored = ProfilePresentationPreferences(defaults: defaults)
        #expect(!restored.showsFeaturedTags(accountKey: "A"))
        #expect(restored.showsFeaturedTags(accountKey: "B"))
    }

    @Test func featuredTagsAcceptBothCountRepresentations() throws {
        for count in ["3", "\"3\""] {
            let data = Data("{\"id\":\"featured-id\",\"name\":\"日常\",\"statuses_count\":\(count)}".utf8)
            let tag = try JSONDecoder().decode(FeaturedTag.self, from: data)
            #expect(tag.statusesCount == 3)
            #expect(tag.id == "featured-id")
        }
    }

    @Test func taggedAccountQueriesIncludeTheTagForPinnedAndRegularPosts() throws {
        for pinned in [true, false] {
            let endpoint = MastodonEndpoint.accountStatuses(id: "author", maxID: nil, sinceID: nil,
                limit: 20, excludeReplies: true, excludeReblogs: false, onlyMedia: false,
                pinned: pinned, tagged: "日常")
            let items = try #require(endpoint.queryItems)
            #expect(items.first(where: { $0.name == "tagged" })?.value == "日常")
            #expect(!items.contains(where: { $0.name == "since_id" || $0.name == "max_id" }))
            #expect(items.contains(where: { $0.name == "pinned" }) == pinned)
        }
    }
}
