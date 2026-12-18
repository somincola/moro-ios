import Combine
import Foundation
import Testing
@testable import moro

@MainActor
struct HomeTopicIndexTests {
    private let url = URL(string: "https://fixture.invalid/tags/swift")!

    @Test func visualTopicSummaryKeepsTheFirstTagsAndCountsAllOthers() {
        let tags = ["#Swift", "#读书"] + (1...6).map { "#Topic\($0)" }
        let normal = PostCard.topicSummary(tags, accessibility: false, separator: "、")
        #expect(normal.visible == "#Swift、#读书" && normal.remainder == " +6")
        let large = PostCard.topicSummary(tags, accessibility: true, separator: "、")
        #expect(large.visible == "#Swift" && large.remainder == " +7")
        #expect(PostCard.topicSummary(["#Swift"], accessibility: true, separator: "、").remainder.isEmpty)

        let header = PostCard.topicHeaderText(tags, accessibility: false, separator: "、")
        #expect(header.display == MoroL10n.Topics.fromFollowedTopic("#Swift、#读书") + " +6")
        #expect(header.accessibilityLabel == MoroL10n.Topics.fromFollowedTopic(tags.joined(separator: "、")))
    }

    @Test func followedTopicHeaderLinksEachVisibleTagIndependently() throws {
        let tags = ["#Swift", "#读书", "#摄影"]
        let rich = PostCard.topicHeaderAttributedText(tags, accessibility: false, separator: "、")
        #expect(rich.hasOverflow)
        #expect(String(rich.attributed.characters) == MoroL10n.Topics.fromFollowedTopic("#Swift、#读书") + " +1")

        let linkedRuns: [(text: String, topic: String)] = rich.attributed.runs.compactMap { run in
            guard let link = run.link, let name = PostCard.followedTopicName(from: link) else { return nil }
            return (String(rich.attributed[run.range].characters), name)
        }
        #expect(linkedRuns.count == 2)
        #expect(linkedRuns[0].text == "#Swift" && linkedRuns[0].topic == "Swift")
        #expect(linkedRuns[1].text == "#读书" && linkedRuns[1].topic == "读书")

        let single = PostCard.topicHeaderAttributedText(["#Swift", "#读书"], accessibility: false, separator: "、")
        #expect(!single.hasOverflow)
        let disabled = PostCard.topicHeaderAttributedText(["#Swift"], accessibility: false, separator: "、", enablesLinks: false)
        #expect(disabled.attributed.runs.allSatisfy { $0.link == nil })
    }

    private func status(_ id: String = "1", author: Account? = nil,
                        tags: [String]? = ["Swift", "swift", "读书", "unrelated"],
                        reply: Bool = false, boost: Status? = nil, visibility: String? = "public",
                        warning: String? = nil) -> Status {
        Status(id: id, content: "<p>text</p>", createdAt: Date(), account: author ?? ThreadReadingFixtures.other, mediaAttachments: [],
               favouritesCount: 0, reblogsCount: 0, repliesCount: 0, bookmarked: false,
               favourited: false, reblogged: false, reblog: boost.map(Indirect.init),
               inReplyToID: reply ? "parent" : nil, spoilerText: warning, visibility: visibility,
               tags: tags?.map { Status.Tag(name: $0, url: url) })
    }

    private func relationship(id: String = "other", following: Bool) -> Relationship {
        Relationship(id: id, following: following, followedBy: false, blocking: false, blockedBy: false,
                     muting: false, mutingNotifications: false, requested: false, domainBlocking: false,
                     endorsed: false, notifying: false, note: nil)
    }

    @Test func profileWriteWinsOverInflightRelationshipAndRefreshesHomeInBothDirections() async {
        let feed = FeedCoordinator(), api = MockMastodonAPI()
        let store = RelationshipStore(updates: feed.updates)
        store.activeScope = "a"
        let index = HomeTopicIndex(scope: "a", api: api, feed: feed, relationships: store)
        let profile = ProfileViewModel(apiClient: api, accountID: "other", currentAccountID: "me",
                                       feedCoordinator: feed, relationshipStore: store)
        api.fetchFollowedTagsHandler = { _, _ in
            FollowedTagsPage(tags: [SearchTag(name: "swift", url: url, history: nil)], nextMaxID: nil)
        }
        api.followAccountHandler = { _, _, _ in relationship(following: true) }
        api.unfollowAccountHandler = { _ in relationship(following: false) }
        api.fetchRelationshipsHandler = { _ in
            await profile.toggleFollow()
            return [relationship(following: false)]
        }
        await index.refresh()
        await index.resolveAuthors(in: [status()], currentAccountID: "me")
        #expect(store.relationship(for: "other", scope: "a")?.following == true)
        #expect(index.tags(for: status(), currentAccountID: "me").isEmpty)
        await profile.toggleFollow()
        #expect(index.tags(for: status(), currentAccountID: "me") == ["#Swift"])
        await profile.toggleFollow()
        #expect(index.tags(for: status(), currentAccountID: "me").isEmpty)
        store.activeScope = "b"
        store.store(relationship(following: false), scope: "b")
        #expect(index.tags(for: status(), currentAccountID: "me").isEmpty)
        api.fetchRelationshipsHandler = nil
    }

    @Test func incompleteRefreshNeverPublishesAPartialIndexAndEmptyPagesStop() async {
        let api = MockMastodonAPI(), store = RelationshipStore()
        store.activeScope = "a"
        let index = HomeTopicIndex(scope: "a", api: api, feed: FeedCoordinator(), relationships: store)
        var calls = 0
        api.fetchFollowedTagsHandler = { cursor, _ in
            calls += 1
            if cursor != nil { throw URLError(.timedOut) }
            return FollowedTagsPage(tags: [SearchTag(name: "Swift", url: url, history: nil)], nextMaxID: "2")
        }
        await index.refresh()
        #expect(index.followed.isEmpty)
        #expect(calls == 2)
        calls = 0
        api.fetchFollowedTagsHandler = { _, _ in
            calls += 1
            return FollowedTagsPage(tags: [], nextMaxID: calls < 5 ? String(calls) : nil)
        }
        await index.refresh()
        #expect(calls == 1)
    }

    @Test func offlineRecoveryAndLatePageFailureKeepTheCompleteIndex() async {
        let api = MockMastodonAPI(), store = RelationshipStore()
        store.activeScope = "a"
        let index = HomeTopicIndex(scope: "a", api: api, feed: FeedCoordinator(), relationships: store)
        api.fetchFollowedTagsHandler = { _, _ in throw URLError(.notConnectedToInternet) }
        await index.refresh()
        #expect(index.needsRefresh && index.followed.isEmpty)
        api.fetchFollowedTagsHandler = { _, _ in
            .init(tags: [SearchTag(name: "Swift", url: url, history: nil)], nextMaxID: nil)
        }
        await index.refresh()
        #expect(!index.needsRefresh && index.followed == ["swift"])
        api.fetchFollowedTagsHandler = { cursor, _ in
            guard cursor == nil else { throw URLError(.timedOut) }
            return .init(tags: [SearchTag(name: "Other", url: url, history: nil)], nextMaxID: "page2")
        }
        await index.refresh()
        #expect(index.needsRefresh && index.followed == ["swift"])
        var pages = 0
        api.fetchFollowedTagsHandler = { _, _ in
            pages += 1
            return .init(tags: [SearchTag(name: String(pages), url: url, history: nil)], nextMaxID: String(pages))
        }
        await index.refresh()
        #expect(pages == 100 && index.needsRefresh && index.followed == ["swift"])
    }

    @Test func staleProfileReadCannotReplaceAnotherProfilesFollow() async {
        let api = MockMastodonAPI(), store = RelationshipStore()
        store.activeScope = "a"
        let reader = ProfileViewModel(apiClient: api, accountID: "other", currentAccountID: "me", relationshipStore: store)
        let writer = ProfileViewModel(apiClient: api, accountID: "other", currentAccountID: "me", relationshipStore: store)
        api.followAccountHandler = { _, _, _ in relationship(following: true) }
        api.fetchRelationshipsHandler = { _ in
            await writer.toggleFollow()
            return [relationship(following: false)]
        }
        await reader.loadRelationship()
        #expect(reader.relationship?.following == true)
        #expect(store.relationship(for: "other", scope: "a")?.following == true)
        api.fetchRelationshipsHandler = nil
    }

    @Test func followsRelationshipCursorsBatchesAuthorsAndObservesSessionChanges() async {
        let feed = FeedCoordinator()
        let api = MockMastodonAPI()
        let store = RelationshipStore(updates: feed.updates)
        store.activeScope = "a"
        let index = HomeTopicIndex(scope: "a", api: api, feed: feed, relationships: store)
        var cursors: [String?] = []
        api.fetchFollowedTagsHandler = { cursor, _ in
            cursors.append(cursor)
            let name = cursor == nil ? "SWIFT" : "读书"
            return FollowedTagsPage(tags: [SearchTag(name: name, url: url, history: nil)], nextMaxID: "next")
        }
        var batches: [[String]] = []
        api.fetchRelationshipsHandler = { ids in
            batches.append(ids)
            return ids.map { relationship(id: $0, following: $0 == "author") }
        }
        await index.refresh()
        #expect(cursors == [nil, "next"])
        let posts = [status(), status("2"), status("3", author: ThreadReadingFixtures.author)]
        await index.resolveAuthors(in: posts, currentAccountID: "self")
        await index.resolveAuthors(in: posts + [status("4")], currentAccountID: "self")
        #expect(batches == [["author", "other"]])
        #expect(index.tags(for: posts[0], currentAccountID: "self") == ["#Swift", "#读书"])
        #expect(index.tags(for: posts[2], currentAccountID: "self").isEmpty)
        #expect(index.tags(for: status("4"), currentAccountID: "other").isEmpty)
        for excluded in [status(tags: nil), status(tags: []), status(reply: true), status(boost: posts[0]),
                         status(visibility: nil), status(visibility: "direct"), status(warning: "CW")] {
            #expect(index.tags(for: excluded, currentAccountID: "self").isEmpty)
        }
        #expect(index.tags(for: posts[0], currentAccountID: nil).isEmpty)
        store.activeScope = "b"
        #expect(index.tags(for: posts[0], currentAccountID: "self").isEmpty)
        store.activeScope = "a"
        feed.topicChanges.send(("b", "swift", false))
        #expect(index.tags(for: posts[0], currentAccountID: "self").count == 2)
        feed.topicChanges.send(("a", "swift", false))
        #expect(index.tags(for: posts[0], currentAccountID: "self") == ["#读书"])
        index.updateRelationship(relationship(following: true))
        #expect(index.tags(for: posts[0], currentAccountID: "self").isEmpty)
        let second = HomeTopicIndex(scope: "b", api: api, feed: feed, relationships: store)
        #expect(second.tags(for: posts[0], currentAccountID: "self").isEmpty)
    }

    @Test func unfollowWinsOverLatePageAndMissingRelationshipsFailClosed() async {
        let feed = FeedCoordinator()
        let api = MockMastodonAPI()
        let store = RelationshipStore()
        store.activeScope = "a"
        let index = HomeTopicIndex(scope: "a", api: api, feed: feed, relationships: store)
        api.fetchFollowedTagsHandler = { _, _ in
            feed.topicChanges.send(("a", "Swift", false))
            return FollowedTagsPage(tags: ["swift", "读书"].map { SearchTag(name: $0, url: url, history: nil) },
                                    nextMaxID: nil)
        }
        await index.refresh()
        #expect(index.followed == ["读书"])
        api.fetchRelationshipsHandler = { _ in throw URLError(.notConnectedToInternet) }
        await index.resolveAuthors(in: [status()], currentAccountID: "self")
        #expect(index.tags(for: status(), currentAccountID: "self").isEmpty)
        api.fetchFollowedTagsHandler = { _, _ in throw URLError(.notConnectedToInternet) }
        await index.refresh()
        #expect(index.needsRefresh && index.followed == ["读书"])
    }

    @Test func repeatedOfflineFirstPagesKeepLastCompleteSetUntilAnEmptySuccess() async {
        let store = RelationshipStore(), api = MockMastodonAPI(), feed = FeedCoordinator()
        store.activeScope = "a"
        let index = HomeTopicIndex(scope: "a", api: api, feed: feed, relationships: store)
        api.fetchFollowedTagsHandler = { _, _ in
            .init(tags: [SearchTag(name: "Swift", url: url, history: nil)], nextMaxID: nil)
        }
        await index.refresh()
        api.fetchFollowedTagsHandler = { _, _ in throw URLError(.timedOut) }
        await index.refresh()
        #expect(index.followed == ["swift"] && index.needsRefresh)
        store.activeScope = "b"
        let other = HomeTopicIndex(scope: "b", api: api, feed: feed, relationships: store)
        await other.refresh()
        #expect(other.followed.isEmpty && other.needsRefresh)
        store.activeScope = "a"
        await index.refresh()
        #expect(index.followed == ["swift"] && index.needsRefresh)
        api.fetchFollowedTagsHandler = { _, _ in .init(tags: [], nextMaxID: nil) }
        await index.refresh()
        #expect(index.followed.isEmpty && !index.needsRefresh)
    }

    @Test func managementRefreshReloadsOnlyItsHomeAndNeverPublishesAPartialPage() async throws {
        let store = RelationshipStore(), api = MockMastodonAPI(), feed = FeedCoordinator(sessionID: "a")
        store.activeScope = "a"
        let index = HomeTopicIndex(scope: "a", api: api, feed: feed, relationships: store)
        let manager = FollowedTopicsViewModel(apiClient: api, feed: feed)
        var calls = 0
        api.fetchFollowedTagsHandler = { cursor, _ in
            calls += 1
            let tag = SearchTag(name: cursor == nil ? "Swift" : "读书", url: url, history: nil)
            return .init(tags: [tag], nextMaxID: cursor == nil ? "two" : nil)
        }
        await manager.load(refresh: true)
        #expect(calls == 1 && index.followed.isEmpty)
        await manager.load(refresh: true)
        for _ in 0..<100 where index.needsRefresh { try await Task.sleep(for: .milliseconds(10)) }
        #expect(index.followed == ["swift", "读书"] && calls == 4)
        store.activeScope = "b"
        await manager.load(refresh: true)
        await Task.yield()
        #expect(calls == 5 && index.followed == ["swift", "读书"])
    }

    @Test func confirmedRelationshipDuringFailedFirstLookupStillUpdatesHome() async {
        let store = RelationshipStore(), api = MockMastodonAPI()
        store.activeScope = "a"
        let index = HomeTopicIndex(scope: "a", api: api, feed: FeedCoordinator(), relationships: store)
        api.fetchFollowedTagsHandler = { _, _ in
            .init(tags: [SearchTag(name: "Swift", url: url, history: nil)], nextMaxID: nil)
        }
        await index.refresh()
        api.fetchRelationshipsHandler = { _ in
            store.store(relationship(following: false), scope: "a")
            throw URLError(.notConnectedToInternet)
        }
        await index.resolveAuthors(in: [status()], currentAccountID: "me")
        #expect(index.tags(for: status(), currentAccountID: "me") == ["#Swift"])
    }
}
