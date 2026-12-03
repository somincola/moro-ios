import Foundation
import Testing
@testable import moro

@Suite(.serialized) @MainActor
struct BookmarkReadingTests {
    private func storage() -> (BookmarkLibraryStore, URL) {
        let name = "bookmark-tests-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        return (BookmarkLibraryStore(accountKey: "a", directory: directory), directory)
    }

    @Test func pagesUseBookmarkRelationshipCursorDeduplicateAndStopOnRepeatedLink() async throws {
        BookmarkFixtureProtocol.reset(repeatsCursor: true)
        let model = BookmarksViewModel(apiClient: BookmarkFixtureProtocol.makeClient(), feedCoordinator: FeedCoordinator())
        await model.loadInitial()
        #expect(model.statuses.map(\.id) == ["b1", "b2"])
        #expect(model.hasMore)
        await model.loadMore()
        #expect(model.statuses.map(\.id) == ["b1", "b2", "b3"])
        #expect(!model.hasMore)
        let count = BookmarkFixtureProtocol.requests.count
        await model.loadInitial()
        await model.loadMore()
        #expect(BookmarkFixtureProtocol.requests.count == count)
        let url = try #require(BookmarkFixtureProtocol.requests.last?.url)
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "max_id" }?.value == "bookmark:cursor")
        #expect(BookmarkFixtureProtocol.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer bookmark-fixture" })
    }

    @Test func missingLinkEndsPagesAndFailedPageRetriesTheSameCursor() async {
        BookmarkFixtureProtocol.reset(sendsNextLink: false)
        let noLink = BookmarksViewModel(apiClient: BookmarkFixtureProtocol.makeClient(), feedCoordinator: FeedCoordinator())
        await noLink.loadInitial()
        #expect(!noLink.hasMore)
        BookmarkFixtureProtocol.reset()
        let model = BookmarksViewModel(apiClient: BookmarkFixtureProtocol.makeClient(), feedCoordinator: FeedCoordinator())
        await model.loadInitial()
        BookmarkFixtureProtocol.failNext("/api/v1/bookmarks")
        await model.loadMore()
        #expect(model.loadMoreFailed && model.hasMore)
        #expect(model.statuses.count == 2)
        await model.loadMore()
        #expect(!model.loadMoreFailed && model.statuses.count == 3)
        let requests = BookmarkFixtureProtocol.requests.suffix(2)
        #expect(Set(requests.compactMap(\.url)).count == 1)
    }

    @Test func searchIncludesFullLinkTargetsAuthorAndBody() async {
        BookmarkFixtureProtocol.reset()
        let model = BookmarksViewModel(apiClient: BookmarkFixtureProtocol.makeClient(), feedCoordinator: FeedCoordinator())
        await model.loadInitial()
        model.searchQuery = "secret=1"
        #expect(model.filteredStatuses.map(\.id) == ["b1"])
        model.searchQuery = "moro"
        #expect(model.filteredStatuses.count == 2)
        model.searchQuery = "旅行"
        #expect(model.filteredStatuses.map(\.id) == ["b2"])
        model.searchQuery = "不存在的关键词"
        #expect(model.filteredStatuses.isEmpty)
        model.searchQuery = "   "
        #expect(model.filteredStatuses.map(\.id) == ["b1", "b2"])
    }

    @Test func boundedCacheSurvivesRestartAndKeepsAccountsSeparate() throws {
        let (library, directory) = storage()
        defer { try? FileManager.default.removeItem(at: directory) }
        library.cache((0..<210).map { ThreadReadingFixtures.status("\($0)").updating(bookmarked: true) }, complete: true)
        #expect(library.cachedStatuses.count == 200)
        let restored = BookmarkLibraryStore(accountKey: "a", directory: directory)
        #expect(restored.cachedStatuses.map(\.id) == (0..<200).map(String.init))
        let other = BookmarkLibraryStore(accountKey: "b", directory: directory)
        #expect(other.cachedStatuses.isEmpty)
        library.cache([ThreadReadingFixtures.status("new")], complete: false)
        #expect(library.cachedStatuses.first?.id == "new" && library.cachedStatuses.count == 200)
        library.cache([], complete: true)
        #expect(BookmarkLibraryStore(accountKey: "a", directory: directory).cachedStatuses.isEmpty)
        let file = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        try Data("corrupt".utf8).write(to: file)
        #expect(BookmarkLibraryStore(accountKey: "a", directory: directory).cachedStatuses.isEmpty)
    }

    @Test func failedRemovalRollsBackAndPreservesCacheThenConfirmationUpdatesOtherReaders() async {
        let (library, directory) = storage()
        defer { try? FileManager.default.removeItem(at: directory) }
        BookmarkFixtureProtocol.reset(failures: ["/api/v1/statuses/b1/unbookmark": 1])
        let feed = FeedCoordinator()
        let client = BookmarkFixtureProtocol.makeClient()
        let model = BookmarksViewModel(apiClient: client, library: library, feedCoordinator: feed)
        let other = BookmarksViewModel(apiClient: client, feedCoordinator: feed)
        await model.loadInitial(); await other.loadInitial()
        let first = model.statuses[0]
        await model.removeBookmark(first)
        #expect(model.statuses.map(\.id) == ["b1", "b2"])
        #expect(library.cachedStatuses.count == 2)
        #expect(model.transientErrorMessage != nil && model.removingIDs.isEmpty)
        await model.removeBookmark(first)
        #expect(model.statuses.map(\.id) == ["b2"])
        #expect(other.statuses.map(\.id) == ["b2"])
        #expect(library.cachedStatuses.map(\.id) == ["b2"])
        await model.removeBookmark(model.statuses[0])
        await model.loadMore()
        #expect(model.statuses.map(\.id) == ["b3"])
    }

    @Test func offlineRestartShowsCachedBodiesAndCanRetryOnline() async {
        let (library, directory) = storage()
        defer { try? FileManager.default.removeItem(at: directory) }
        library.cache(BookmarkFixtureProtocol.statuses, complete: true)
        BookmarkFixtureProtocol.reset(offline: true)
        let restored = BookmarkLibraryStore(accountKey: "a", directory: directory)
        let model = BookmarksViewModel(apiClient: BookmarkFixtureProtocol.makeClient(), library: restored, feedCoordinator: FeedCoordinator())
        #expect(model.statuses.count == 3)
        await model.loadInitial()
        #expect(model.isOfflineSnapshot && model.statuses.count == 3)
        BookmarkFixtureProtocol.reset()
        await model.refresh()
        #expect(!model.isOfflineSnapshot && model.statuses.count == 2)
    }
}
