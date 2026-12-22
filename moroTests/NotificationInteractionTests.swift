import Combine
import Foundation
import Testing
@testable import moro

@MainActor
struct NotificationInteractionTests {
    private func item(_ id: String = "900", type: String = "mention", status: Status?) -> NotificationItem {
        NotificationItem(id: id, type: type, groupKey: "group-\(id)", createdAt: .now,
            account: ThreadReadingFixtures.other, status: status, groupedActorCount: 3,
            groupedSampleAccounts: [ThreadReadingFixtures.other], groupPaginationCursor: "cursor-\(id)")
    }

    private func post(visibility: String? = "public", spoiler: String? = nil,
                      filter: ServerFilter.Action? = nil) -> Status {
        Status(id: "target", content: "<p>Example</p>", createdAt: .now, account: ThreadReadingFixtures.author,
               mediaAttachments: [], favouritesCount: 2, reblogsCount: 1, repliesCount: 4, bookmarked: false,
               favourited: false, reblogged: false, spoilerText: spoiler, visibility: visibility,
               filtered: filter.map { [.init(filter: .init(title: "Muted", context: [.notifications], filterAction: $0))] })
    }

    @Test func onlyEligibleContentEventsAllowActionsAndNewBoostsRequireKnownVisibility() {
        for type in ["mention", "status"] {
            #expect(NotificationDisplayItem(from: item(type: type, status: post())).interactiveStatus != nil)
            for target in [nil, post(spoiler: "warning"), post(filter: .warn), post(filter: .hide), post(filter: .blur)] {
                #expect(NotificationDisplayItem(from: item(type: type, status: target)).interactiveStatus == nil)
            }
        }
        for type in ["follow", "follow_request", "reblog", "favourite", "quote", "quoted_update", "update", "poll", "other"] {
            #expect(NotificationDisplayItem(from: item(type: type, status: post())).interactiveStatus == nil)
        }
        for visibility in ["direct", "private", nil, "future"] {
            let status = post(visibility: visibility)
            #expect(!NotificationPostAction.boost.isAvailable(for: status))
            #expect(NotificationPostAction.boost.isAvailable(for: status.updating(reblogged: true)))
            #expect(NotificationPostAction.favourite.isAvailable(for: status))
            #expect(NotificationPostAction.bookmark.isAvailable(for: status))
        }
        #expect(NotificationPostAction.boost.isAvailable(for: post(visibility: "unlisted")))
    }

    private func legacyLikes(on post: Status) -> [NotificationItem] {
        let date = Date()
        return [ThreadReadingFixtures.author, ThreadReadingFixtures.other].enumerated().map { index, actor in
            NotificationItem(id: String(900 - index), type: "favourite", createdAt: date, account: actor, status: post)
        }
    }

    @Test func coldFeedCommitsUpdateBothScopesBeforeInboxExistsAndKeepLegacyIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let bus = FeedCoordinator(sessionID: "a", notificationSnapshots: disk)
        let a = disk.session(for: "a"), b = disk.session(for: "b"), original = post()
        let likes = legacyLikes(on: original)
        let originalGroup = try #require(NotificationDisplayItem.consolidate(likes).first)
        let snapshot = NotificationSnapshotStore.Snapshot(notifications: likes, newestID: "900",
            olderCursor: "899", hasMore: true, relationships: [:], savedAt: .now)
        for owner in [a, b] {
            for scope in MastodonNotificationScope.allCases { disk.save(snapshot, for: owner, scope: scope) }
        }
        let confirmed = original.updating(favouritesCount: 3, favourited: true)
        let mutation = NotificationInteractionUpdate(confirmed, action: .favourite)
        bus.publishUpdate(.post(confirmed), transient: true, interaction: mutation)
        let transient = await disk.load(for: a, scope: .everything)
        #expect(transient?.notifications.first?.status?.favourited == false)
        bus.publishUpdate(.post(confirmed), interaction: mutation)
        for scope in MastodonNotificationScope.allCases {
            let saved = await disk.load(for: a, scope: scope)
            #expect(saved?.notifications.first?.status?.favourited == true)
            #expect(saved?.olderCursor == "899")
        }
        bus.publishUpdate(.deletedPost(original.id))
        let feed = NotificationFeedStore(apiClient: MockMastodonAPI(), sessionID: "a", snapshotStore: disk,
                                         feedCoordinator: bus, isOffline: { true })
        let model = feed.model(for: .everything)
        _ = await model.activate()
        #expect(model.notifications.count == 1)
        let row = try #require(model.notifications.first)
        #expect(row.id == originalGroup.id && row.actorCount == 2 && row.status == nil)
        #expect(row.serverGroupKey == nil && row.sourceNotificationIDs == originalGroup.sourceNotificationIDs)
        for scope in MastodonNotificationScope.allCases {
            let other = await disk.load(for: b, scope: scope)
            #expect(other?.notifications.first?.status?.favourited == false)
            let saved = await disk.load(for: a, scope: scope)
            #expect(saved?.notifications.count == 2 && saved?.notifications.first?.status == nil)
        }
    }

    @Test func deletingALegacyGroupPreservesTheSingleVisibleRow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let api = MockMastodonAPI(), bus = FeedCoordinator(sessionID: "a")
        let original = post(), likes = legacyLikes(on: original)
        api.fetchNotificationsHandler = { _, _, _, _ in likes }
        let feed = NotificationFeedStore(apiClient: api, sessionID: "a", snapshotStore: disk, feedCoordinator: bus)
        let model = feed.model(for: .everything)
        _ = await model.loadInitial()
        let before = try #require(model.notifications.first)
        #expect(model.notifications.count == 1 && before.actorCount == 2)
        bus.publishUpdate(.deletedPost(original.id))
        #expect(model.notifications.count == 1 && model.notifications.first?.id == before.id)
        #expect(model.notifications.first?.status == nil && model.notifications.first?.actorCount == 2)
        await disk.flushPendingWrites()
    }

    @Test func oneMutationUpdatesBothScopesAndDiskWithoutMovingNotificationBoundaries() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let api = MockMastodonAPI()
        let status = post()
        let mention = item(status: status), grouped = item("899", type: "favourite", status: status)
        api.fetchNotificationsHandler = { _, _, _, scope in scope == .mentions ? [mention] : [mention, grouped] }
        var calls: [String] = []
        api.favouriteStatusHandler = { id in
            calls.append(id)
            return status.updating(favouritesCount: 3, favourited: true)
        }
        let store = NotificationFeedStore(apiClient: api, sessionID: "a", snapshotStore: disk)
        let all = store.model(for: .everything), mentions = store.model(for: .mentions)
        _ = await all.loadInitial()
        _ = await mentions.loadInitial()
        let row = try #require(mentions.notifications.first)
        let groupID = all.notifications.last?.id
        #expect(await store.perform(.favourite, on: row, scope: .mentions))
        #expect(calls == ["target"])
        #expect(all.notifications.last?.id == groupID)
        #expect(all.notifications.last?.actorCount == 3)
        #expect(all.notifications.last?.sourceNotificationIDs == ["899"])
        #expect(all.notifications.allSatisfy { $0.status?.favourited == true })
        #expect(mentions.notifications.first?.status?.favouritesCount == 3)
        let stale = await store.perform(.favourite, on: row, scope: .mentions)
        #expect(!stale)
        for scope in MastodonNotificationScope.allCases {
            let saved = try #require(await disk.load(for: disk.session(for: "a"), scope: scope))
            #expect(saved.newestID == "900")
            #expect(saved.olderCursor == (scope == .mentions ? "cursor-900" : "cursor-899"))
            #expect(saved.notifications.allSatisfy { $0.status?.favourited == true })
            #expect(saved.notifications.first?.status?.repliesCount == 4)
        }
        let updated = try #require(all.notifications.first)
        api.unfavouriteStatusHandler = { _ in
            Status(id: "other", content: "", createdAt: .now, account: ThreadReadingFixtures.other,
                   mediaAttachments: [], favouritesCount: 0, reblogsCount: 0, repliesCount: 0,
                   bookmarked: false, favourited: false, reblogged: false)
        }
        let mismatched = await store.perform(.favourite, on: updated, scope: .everything)
        #expect(!mismatched)
        #expect(mentions.notifications.first?.status?.favourited == true)
        api.unfavouriteStatusHandler = { _ in throw URLError(.timedOut) }
        #expect(await !store.perform(.favourite, on: updated, scope: .everything))
        #expect(mentions.notifications.first?.status?.favourited == true)
        #expect(await store.perform(.reply, on: updated, scope: .everything))
        #expect(store.reply?.id == "target")
        await disk.flushPendingWrites()
    }

    @Test func inFlightMutationCannotWriteThroughAnAccountSwitch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let api = MockMastodonAPI()
        let status = post()
        let mention = item(status: status)
        api.fetchNotificationsHandler = { _, _, _, _ in [mention] }
        let store = NotificationFeedStore(apiClient: api, sessionID: "old", snapshotStore: disk)
        let model = store.model(for: .everything)
        _ = await model.loadInitial()
        let row = try #require(model.notifications.first)
        var calls = 0
        api.favouriteStatusHandler = { _ in
            calls += 1
            let optimistic = try #require(model.notifications.first)
            #expect(optimistic.status?.favourited == true)
            let duplicate = await store.perform(.favourite, on: optimistic, scope: .everything)
            #expect(!duplicate)
            disk.invalidateSession("old")
            return status.updating(favourited: true)
        }
        let accepted = await store.perform(.favourite, on: row, scope: .everything)
        #expect(!accepted)
        #expect(calls == 1)
        let previous = await disk.load(for: disk.session(for: "old"), scope: .everything)
        #expect(previous?.notifications.first?.status?.favourited == false)
        #expect(await disk.load(for: disk.session(for: "new"), scope: .everything) == nil)
    }

    @Test func failedActionCannotReplaceNewerRefreshOrCommitToDisk() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let api = MockMastodonAPI()
        let status = post()
        var fresh = false
        api.fetchNotificationsHandler = { _, _, _, _ in
            [item(fresh ? "901" : "900", status: fresh ? status.updating(favouritesCount: 19, favourited: true) : status)]
        }
        let store = NotificationFeedStore(apiClient: api, sessionID: "failure", snapshotStore: disk)
        let model = store.model(for: .everything)
        _ = await model.loadInitial()
        let row = try #require(model.notifications.first)
        api.favouriteStatusHandler = { _ in
            fresh = true
            _ = await model.refresh()
            throw URLError(.timedOut)
        }
        #expect(await !store.perform(.favourite, on: row, scope: .everything))
        #expect(model.notifications.first?.status?.favouritesCount == 19)
        let saved = await disk.load(for: disk.session(for: "failure"), scope: .everything)
        #expect(saved?.notifications.first?.status?.favouritesCount == 19)
        api.favouriteStatusHandler = nil
    }

    @Test func serviceAndNotificationMutationsReachHomeDetailBothTabsAndDiskWithoutReplayingSnapshots() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let api = MockMastodonAPI(), bus = FeedCoordinator(sessionID: "a")
        let status = post(), current = status.updating(bookmarked: true, reblogged: true)
        let home = TimelineViewModel(apiClient: api, feedCoordinator: bus, cacheClientID: "a")
        home.statuses = [current]
        let foreignHome = TimelineViewModel(apiClient: api, feedCoordinator: bus, cacheClientID: "b")
        foreignHome.statuses = [status]
        let detail = StatusDetailViewModel(status: current, apiClient: api, feedCoordinator: bus)
        let store = NotificationFeedStore(apiClient: api, sessionID: "a", snapshotStore: disk, feedCoordinator: bus)
        let other = NotificationFeedStore(apiClient: api, sessionID: "b", snapshotStore: disk, feedCoordinator: bus)
        let all = store.model(for: .everything), mentions = store.model(for: .mentions)
        let b = other.model(for: .everything)
        api.fetchNotificationsHandler = { _, _, _, _ in [item(status: status)] }
        for model in [all, mentions, b] { _ = await model.loadInitial() }
        api.favouriteStatusHandler = { _ in status.updating(favouritesCount: 3, favourited: true) }
        let first = try #require(all.notifications.first)
        #expect(await store.perform(.favourite, on: first, scope: .everything))
        for value in [try #require(home.statuses.first), detail.focusedStatus] {
            #expect(value.favourited && value.bookmarked && value.reblogged)
        }
        #expect(foreignHome.statuses.first?.favourited == false)
        let interactions = PostInteractionService(apiClient: api, feedCoordinator: bus)
        api.unfavouriteStatusHandler = { _ in current }
        await interactions.toggleFavourite(detail.focusedStatus)
        api.reblogStatusHandler = { _ in current }
        await interactions.toggleBoost(status, askFirst: false)
        for model in [all, mentions] {
            let value = try #require(model.notifications.first?.status)
            #expect(!value.favourited && value.reblogged)
        }
        // A subsequent vote or bookmark can carry an older boost bit.
        bus.publishUpdate(.post(status.updating(bookmarked: true)))
        for model in [all, mentions] {
            #expect(model.notifications.first?.status?.reblogged == true)
            let snapshot = await disk.load(for: disk.session(for: "a"), scope: model.scope)
            #expect(snapshot?.notifications.first?.status?.reblogged == true)
        }
        #expect(b.notifications.first?.status?.reblogged == false)
        bus.publishUpdate(.deletedPost(status.id))
        for model in [all, mentions] {
            #expect(model.notifications.first?.status == nil)
            let snapshot = await disk.load(for: disk.session(for: "a"), scope: model.scope)
            #expect(snapshot?.notifications.first?.status == nil)
        }
        #expect(b.notifications.first?.status != nil)
        #expect(foreignHome.statuses.first?.id == status.id)
        #expect(await !store.perform(.favourite, on: first, scope: .everything))
    }

    @Test func switchAfterDispatchCannotUseNewCredentialsOrUpdateARetainedDetail() async {
        let accounts = RelationshipStore()
        accounts.activeScope = "a"
        let bus = FeedCoordinator(session: { accounts.activeScope })
        let api = MockMastodonAPI(), status = post()
        let detail = StatusDetailViewModel(status: status, apiClient: api, feedCoordinator: bus)
        let service = PostInteractionService(apiClient: api, feedCoordinator: bus)
        var calls = 0
        api.favouriteStatusHandler = { _ in calls += 1; return status.updating(favourited: true) }
        #expect(service.beginToggleFavourite(status))
        accounts.activeScope = "b"
        for _ in 0..<100 where service.isPerformingAction(for: status.id) { await Task.yield() }
        #expect(!service.isPerformingAction(for: status.id))
        #expect(calls == 0)
        let update = NotificationInteractionUpdate(status.updating(reblogged: true), action: .boost)
        bus.publishUpdate(.interaction(update))
        #expect(!detail.focusedStatus.reblogged)
        let current = StatusDetailViewModel(status: status, apiClient: api, feedCoordinator: bus)
        bus.publishUpdate(.interaction(update))
        #expect(current.focusedStatus.reblogged)
    }

    @Test func cancelledOrFailedBoostDoesNotCommitOrEmitOldValues() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let api = MockMastodonAPI(), bus = FeedCoordinator(sessionID: "a")
        api.fetchNotificationsHandler = { _, _, _, _ in [item(status: post())] }
        let store = NotificationFeedStore(apiClient: api, sessionID: "a", snapshotStore: disk, feedCoordinator: bus)
        let model = store.model(for: .everything)
        _ = await model.loadInitial()
        let row = try #require(model.notifications.first)
        var changes = 0
        let observation = bus.updates.sink { _ in changes += 1 }
        defer { observation.cancel() }
        for error in [CancellationError() as Error, URLError(.timedOut)] {
            api.reblogStatusHandler = { _ in throw error }
            #expect(await !store.perform(.boost, on: row, scope: .everything, confirmed: true))
            #expect(model.notifications.first?.status?.reblogged == false)
        }
        #expect(changes == 0)
        let saved = await disk.load(for: disk.session(for: "a"), scope: .everything)
        #expect(saved?.notifications.first?.status?.reblogsCount == 1)
    }

    @Test func lateRefreshAndUnopenedSnapshotKeepConfirmedChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let api = MockMastodonAPI()
        let status = post()
        let mention = item(status: status)
        let session = disk.session(for: "a")
        await disk.save(.init(notifications: [mention], newestID: "900", olderCursor: "cursor",
                              hasMore: true, relationships: [:], savedAt: .now), for: session, scope: .mentions)?.value
        api.fetchNotificationsHandler = { _, _, _, _ in [mention] }
        let store = NotificationFeedStore(apiClient: api, sessionID: "a", snapshotStore: disk)
        let model = store.model(for: .everything)
        _ = await model.loadInitial()
        let initial = try #require(model.notifications.first)
        api.reblogStatusHandler = { id in
            #expect(id == "target")
            return status.updating(reblogsCount: 2, reblogged: true)
        }
        api.fetchNotificationsHandler = { _, _, _, _ in
            #expect(await store.perform(.boost, on: initial, scope: .everything, confirmed: true))
            return [mention]
        }
        _ = await model.refresh()
        #expect(model.notifications.first?.status?.reblogged == true)
        let unopened = await disk.load(for: session, scope: .mentions)
        #expect(unopened?.notifications.first?.status?.reblogged == true)
        #expect(unopened?.olderCursor == "cursor")
    }

    @Test func bookmarkSyncsAcrossNotificationScopesTimelineBookmarksAndDiskWithoutClobberingOtherFlags() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let api = MockMastodonAPI(), bus = FeedCoordinator(sessionID: "a")
        let status = post().updating(favouritesCount: 5, reblogsCount: 3, favourited: true, reblogged: true)
        api.fetchNotificationsHandler = { _, _, _, _ in [item(status: status)] }
        api.bookmarkStatusHandler = { id in
            #expect(id == "target")
            // Even if server echoes stale favourited/reblogged bits, bookmark delta must not clobber them.
            return self.post().updating(bookmarked: true)
        }
        api.unbookmarkStatusHandler = { id in
            #expect(id == "target")
            return self.post().updating(bookmarked: false)
        }

        let home = TimelineViewModel(apiClient: api, feedCoordinator: bus, cacheClientID: "a")
        home.statuses = [status]
        let detail = StatusDetailViewModel(status: status, apiClient: api, feedCoordinator: bus)
        let store = NotificationFeedStore(apiClient: api, sessionID: "a", snapshotStore: disk, feedCoordinator: bus)
        let all = store.model(for: .everything), mentions = store.model(for: .mentions)
        for model in [all, mentions] { _ = await model.loadInitial() }

        let row = try #require(all.notifications.first)
        #expect(await store.perform(.bookmark, on: row, scope: .everything))
        for model in [all, mentions] {
            let value = try #require(model.notifications.first?.status)
            #expect(value.bookmarked && value.favourited && value.reblogged)
            let saved = await disk.load(for: disk.session(for: "a"), scope: model.scope)
            #expect(saved?.notifications.first?.status?.bookmarked == true)
            #expect(saved?.notifications.first?.status?.reblogged == true)
        }
        #expect(home.statuses.first?.bookmarked == true && home.statuses.first?.reblogged == true)
        #expect(detail.focusedStatus.bookmarked == true && detail.focusedStatus.favourited == true)

        // Reverse direction: unbookmarking via PostInteractionService updates notifications & snapshot.
        let interactions = PostInteractionService(apiClient: api, feedCoordinator: bus)
        await interactions.toggleBookmark(detail.focusedStatus)
        for model in [all, mentions] {
            let value = try #require(model.notifications.first?.status)
            #expect(!value.bookmarked && value.favourited && value.reblogged)
            let saved = await disk.load(for: disk.session(for: "a"), scope: model.scope)
            #expect(saved?.notifications.first?.status?.bookmarked == false)
            #expect(saved?.notifications.first?.status?.favourited == true)
        }
        await disk.flushPendingWrites()
    }

    @Test func boostDialogRequestRespectsSettingsAndClearsWhenStatusIsDeleted() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let api = MockMastodonAPI(), bus = FeedCoordinator(sessionID: "a")
        let status = post()
        api.fetchNotificationsHandler = { _, _, _, _ in [item(status: status)] }
        api.deleteStatusHandler = { id in #expect(id == "target") }

        let suiteName = "notification-boost-dialog-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(userDefaults: defaults)
        settings.askBeforeBoostingAPost = true

        let store = NotificationFeedStore(apiClient: api, sessionID: "a", snapshotStore: disk, feedCoordinator: bus, settings: settings)
        let all = store.model(for: .everything)
        _ = await all.loadInitial()
        let row = try #require(all.notifications.first)

        #expect(await store.requestBoost(on: row, scope: .everything, currentUserID: "me"))
        #expect(store.boostDialogTarget?.status.id == "target")
        #expect(store.pendingBoost == nil)

        #expect(await store.deleteStatus(status))
        #expect(store.boostDialogTarget == nil)
        #expect(all.notifications.first?.status == nil)
        await disk.flushPendingWrites()
    }
}
