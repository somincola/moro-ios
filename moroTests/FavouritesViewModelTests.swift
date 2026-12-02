import Foundation
import Testing
@testable import moro

@Suite(.serialized) @MainActor
struct FavouritesViewModelTests {
    @Test func pagesUseLinkHeaderCursorDeduplicateAndStopOnRepeatedLink() async {
        let api = MockMastodonAPI()
        let f1 = ThreadReadingFixtures.status("f1").updating(favouritesCount: 2, favourited: true)
        let f2 = ThreadReadingFixtures.status("f2").updating(favouritesCount: 5, favourited: true)
        let f3 = ThreadReadingFixtures.status("f3").updating(favouritesCount: 1, favourited: true)
        var requestedCursors: [String?] = []
        api.fetchFavouritedPageHandler = { maxID, _ in
            requestedCursors.append(maxID)
            if maxID == nil {
                return FavouritedStatusesPage(statuses: [f1, f2], nextMaxID: "fav:cursor")
            }
            return FavouritedStatusesPage(statuses: [f2, f3, f3], nextMaxID: "fav:cursor")
        }

        let model = FavouritesViewModel(apiClient: api, feedCoordinator: FeedCoordinator())
        await model.loadInitial()
        #expect(model.statuses.map(\.id) == ["f1", "f2"])
        #expect(model.hasMore)

        await model.loadMore()
        #expect(model.statuses.map(\.id) == ["f1", "f2", "f3"])
        #expect(!model.hasMore)

        await model.loadInitial()
        await model.loadMore()
        #expect(requestedCursors == [nil, "fav:cursor"])
    }

    @Test func failedLoadMoreRetriesSameCursor() async {
        let api = MockMastodonAPI()
        let f1 = ThreadReadingFixtures.status("f1").updating(favourited: true)
        let f2 = ThreadReadingFixtures.status("f2").updating(favourited: true)
        var shouldFail = false
        var cursors: [String?] = []
        api.fetchFavouritedPageHandler = { maxID, _ in
            cursors.append(maxID)
            if maxID == nil {
                return FavouritedStatusesPage(statuses: [f1], nextMaxID: "fav:page2")
            }
            if shouldFail { throw MockMastodonAPI.MockError.forcedFailure }
            return FavouritedStatusesPage(statuses: [f2], nextMaxID: nil)
        }

        let model = FavouritesViewModel(apiClient: api, feedCoordinator: FeedCoordinator())
        await model.loadInitial()
        shouldFail = true
        await model.loadMore()
        #expect(model.loadMoreFailed && model.hasMore)
        #expect(model.statuses.map(\.id) == ["f1"])

        shouldFail = false
        await model.loadMore()
        #expect(!model.loadMoreFailed && !model.hasMore)
        #expect(model.statuses.map(\.id) == ["f1", "f2"])
        #expect(cursors == [nil, "fav:page2", "fav:page2"])
    }

    @Test func failedRemovalRollsBackAndConfirmedRemovalSyncsAndPreventsPagingResurrection() async {
        let api = MockMastodonAPI()
        let f1 = ThreadReadingFixtures.status("f1").updating(favouritesCount: 3, favourited: true)
        let f2 = ThreadReadingFixtures.status("f2").updating(favouritesCount: 4, favourited: true)
        let f3 = ThreadReadingFixtures.status("f3").updating(favouritesCount: 1, favourited: true)
        api.fetchFavouritedPageHandler = { maxID, _ in
            if maxID == nil {
                return FavouritedStatusesPage(statuses: [f1, f2], nextMaxID: "fav:next")
            }
            return FavouritedStatusesPage(statuses: [f2, f3], nextMaxID: nil)
        }

        var failOnce = true
        api.unfavouriteStatusHandler = { id in
            if failOnce {
                failOnce = false
                throw MockMastodonAPI.MockError.forcedFailure
            }
            let base = id == "f1" ? f1 : f2
            return base.updating(favouritesCount: max(0, base.favouritesCount - 1), favourited: false)
        }

        let feed = FeedCoordinator()
        let model = FavouritesViewModel(apiClient: api, feedCoordinator: feed)
        let other = FavouritesViewModel(apiClient: api, feedCoordinator: feed)
        await model.loadInitial()
        await other.loadInitial()

        // First attempt fails -> rolls back to original position.
        await model.removeFavourite(f1)
        #expect(model.statuses.map(\.id) == ["f1", "f2"])
        #expect(model.transientErrorMessage != nil && model.removingIDs.isEmpty)

        // Second attempt succeeds -> removed locally and synced to other reader.
        await model.removeFavourite(f1)
        #expect(model.statuses.map(\.id) == ["f2"])
        #expect(other.statuses.map(\.id) == ["f2"])
        #expect(model.transientErrorMessage == nil)

        // Removing f2 before loading overlapping next page keeps f2 excluded.
        await model.removeFavourite(f2)
        await model.loadMore()
        #expect(model.statuses.map(\.id) == ["f3"])
    }

    @Test func coordinatorUpdatesBoostBookmarkAndDeletesInPlace() async {
        let api = MockMastodonAPI()
        let f1 = ThreadReadingFixtures.status("f1").updating(favourited: true)
        api.fetchFavouritedPageHandler = { _, _ in
            FavouritedStatusesPage(statuses: [f1], nextMaxID: nil)
        }
        let feed = FeedCoordinator()
        let model = FavouritesViewModel(apiClient: api, feedCoordinator: feed)
        await model.loadInitial()

        feed.publishUpdate(.post(f1.updating(bookmarked: true, reblogged: true)))
        #expect(model.statuses.first?.bookmarked == true)
        #expect(model.statuses.first?.reblogged == true)

        feed.publishUpdate(.deletedPost("f1"))
        #expect(model.statuses.isEmpty)
    }
}
