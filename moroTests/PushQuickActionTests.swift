import Combine
import Foundation
import Testing
import UserNotifications
@testable import moro

@MainActor
struct PushQuickActionTests {
    @Test func configDefaultsNormalizeOrderMoveAndPersist() throws {
        let suite = "push.quickActions.config.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var config = PushQuickActionConfig.load(from: defaults)
        #expect(config.orderedActions == [.favourite, .boost, .bookmark, .reply])
        #expect(config.enabledActions == [.favourite])
        #expect(config.activeOrderedActions == [.favourite])
        #expect(config.boostRequiresAuthentication == true)
        #expect(config.categoryIdentifier(for: "mention") == PushQuickActionConfig.categoryIdentifier)
        #expect(config.categoryIdentifier(for: "STATUS") == PushQuickActionConfig.categoryIdentifier)
        #expect(config.categoryIdentifier(for: "quote") == PushQuickActionConfig.categoryIdentifier)
        #expect(config.categoryIdentifier(for: "follow") == nil)
        #expect(config.categoryIdentifier(for: "favourite") == nil)

        config.setEnabled(.reply, true)
        config.setEnabled(.boost, true)
        config.boostRequiresAuthentication = false
        config.move(fromOffsets: IndexSet(integer: 3), toOffset: 0) // move reply to front
        #expect(config.orderedActions == [.reply, .favourite, .boost, .bookmark])
        #expect(config.activeOrderedActions == [.reply, .favourite, .boost])

        config.save(to: defaults)
        let reloaded = PushQuickActionConfig.load(from: defaults)
        #expect(reloaded == config)

        // Duplicate / partial order in persisted JSON normalizes safely.
        let partialJSON = Data(#"{"orderedActions":["bookmark","bookmark"],"enabledActions":["bookmark","reply"]}"#.utf8)
        let normalized = PushQuickActionConfig.decode(partialJSON)
        #expect(normalized.orderedActions == [.bookmark, .favourite, .boost, .reply])
        #expect(normalized.activeOrderedActions == [.bookmark, .reply])
        #expect(normalized.boostRequiresAuthentication == true)

        // Corrupt JSON falls back to defaults.
        #expect(PushQuickActionConfig.decode(Data("not-json".utf8)) == PushQuickActionConfig())

        // Empty enabled set suppresses category identifier.
        #expect(PushQuickActionConfig(enabledActions: []).categoryIdentifier(for: "mention") == nil)
    }

    @Test func storedSessionSummaryAndSubtitleModeResolveHandlesSafely() throws {
        let json = """
        [
          {"id":"a","account":{"username":"alice","acct":"alice"},"instanceURLString":"https://alpha.example"},
          {"id":"b","account":{"username":"bob","acct":"bob@beta.example"},"instanceURLString":"https://beta.example"},
          {"id":"c","account":{"username":"carol"},"instanceURLString":"https://gamma.example"},
          {"id":"d"}
        ]
        """
        let decoded = try JSONDecoder().decode([PushStoredSessionSummary].self, from: Data(json.utf8))
        #expect(decoded.map(\.fullHandle) == ["@alice@alpha.example", "@bob@beta.example", "@carol@gamma.example", nil])

        var layout = PushNotificationLayout()
        #expect(layout.accountSubtitleMode == .multiAccountOnly)
        #expect(layout.resolvedSubtitle(accountHandle: "@alice@alpha.example", accountCount: 1) == "")
        #expect(layout.resolvedSubtitle(accountHandle: "@alice@alpha.example", accountCount: 2) == "@alice@alpha.example")

        layout.accountSubtitleMode = .always
        #expect(layout.resolvedSubtitle(accountHandle: "@alice@alpha.example", accountCount: 1) == "@alice@alpha.example")

        layout.accountSubtitleMode = .off
        #expect(layout.resolvedSubtitle(accountHandle: "@alice@alpha.example", accountCount: 3) == "")
    }

    @Test func notificationCategoriesRespectOrderAuthAndForegroundOptions() throws {
        let empty = PushRegistrationCenter.makeNotificationCategories(for: moro.PushQuickActionConfig(enabledActions: []))
        #expect(empty.isEmpty)

        var config = moro.PushQuickActionConfig(
            orderedActions: [.boost, .reply, .favourite, .bookmark],
            enabledActions: [.boost, .reply, .favourite],
            boostRequiresAuthentication: true
        )
        let category = try #require(PushRegistrationCenter.makeNotificationCategories(for: config).first)
        #expect(category.identifier == moro.PushQuickActionConfig.categoryIdentifier)
        #expect(category.actions.map(\.identifier) == [
            moro.PushQuickAction.boost.actionIdentifier,
            moro.PushQuickAction.reply.actionIdentifier,
            moro.PushQuickAction.favourite.actionIdentifier,
        ])
        #expect(category.actions[0].options.contains(.authenticationRequired))
        #expect(!category.actions[0].options.contains(.foreground))
        #expect(category.actions[1].options.contains(.foreground))
        #expect(category.actions[2].options.isEmpty)

        config.boostRequiresAuthentication = false
        let unlockedCategory = try #require(PushRegistrationCenter.makeNotificationCategories(for: config).first)
        #expect(!unlockedCategory.actions[0].options.contains(.authenticationRequired))
    }

    @Test func missingOrRemovedSessionAbortsWithoutTouchingActiveAccount() async {
        var loadedIDs: [String] = []
        var failures: [(title: String, body: String, payload: PushNotificationPayload)] = []
        let activeFeed = FeedCoordinator(sessionID: "sess-a")
        var published = false
        let cancellable = activeFeed.updates.sink { _ in published = true }
        defer { cancellable.cancel() }

        let executor = PushQuickActionExecutor(
            loadSession: { id in
                loadedIDs.append(id)
                return nil
            },
            activeFeedCoordinator: activeFeed,
            postFailureNotification: { title, body, _, payload in
                failures.append((title, body, payload))
            }
        )

        let missingPayload = PushNotificationPayload(userInfo: ["notification_id": "10"])
        let missingOutcome = await executor.execute(.favourite, payload: missingPayload)
        #expect(missingOutcome == .failed(.missingSession))
        #expect(loadedIDs.isEmpty)

        let removedPayload = PushNotificationPayload(userInfo: ["x": "sess-removed", "notification_id": "11"])
        let removedOutcome = await executor.execute(.boost, payload: removedPayload)
        #expect(removedOutcome == .failed(.credentialsUnavailable))
        #expect(loadedIDs == ["sess-removed"])
        #expect(!published)
        #expect(failures.count == 2)
        #expect(failures[1].payload == removedPayload)
    }

    @Test func nonActiveReceivingAccountExecutesIsolatedAndFlushesOnlyOwnSnapshot() async throws {
        let snapshotDir = FileManager.default.temporaryDirectory.appendingPathComponent("push-qa-snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: snapshotDir) }
        let snapshots = NotificationSnapshotStore(directory: snapshotDir)

        let targetStatus = makeStatus(id: "post-b", favourited: false, reblogged: false)
        let notifB = NotificationItem(id: "notif-b", type: "mention", createdAt: Date(), account: makeAccount("charlie"), status: targetStatus)
        let sessionRefB = snapshots.session(for: "sess-b")
        await snapshots.save(
            .init(notifications: [notifB], newestID: "notif-b", olderCursor: nil, hasMore: false, relationships: [:], savedAt: Date()),
            for: sessionRefB,
            scope: .everything
        )?.value

        let clientA = MockMastodonAPI()
        clientA.favouriteStatusHandler = { _ in
            Issue.record("Must never invoke active account A's client for account B's push")
            throw MockMastodonAPI.MockError.forcedFailure
        }
        let clientB = MockMastodonAPI()
        clientB.fetchNotificationHandler = { id in
            #expect(id == "notif-b")
            return notifB
        }
        var favouritedIDs: [String] = []
        clientB.favouriteStatusHandler = { id in
            favouritedIDs.append(id)
            return self.makeStatus(id: id, favourited: true, reblogged: false, favouritesCount: 4)
        }

        let activeFeedA = FeedCoordinator(sessionID: "sess-a", notificationSnapshots: snapshots)
        var publishedToA = false
        let cancellable = activeFeedA.updates.sink { _ in publishedToA = true }
        defer { cancellable.cancel() }
        var flushedTimelineCache = false
        var postedFailure = false

        let executor = PushQuickActionExecutor(
            loadSession: { id in
                #expect(id == "sess-b")
                return PushQuickActionSession(sessionID: "sess-b", accountHandle: "@bob@beta.example", client: clientB)
            },
            activeFeedCoordinator: activeFeedA,
            notificationSnapshots: snapshots,
            flushTimelineCache: { flushedTimelineCache = true },
            postFailureNotification: { _, _, _, _ in postedFailure = true }
        )

        let payload = PushNotificationPayload(userInfo: ["x": "sess-b", "notification_id": "notif-b", "notification_type": "mention"])
        let outcome = await executor.execute(.favourite, payload: payload)
        #expect(outcome == .succeeded(statusID: "post-b", alreadyActed: false))
        #expect(favouritedIDs == ["post-b"])
        #expect(!publishedToA)
        #expect(!flushedTimelineCache)
        #expect(!postedFailure)

        let reloaded = try #require(await snapshots.load(for: snapshots.session(for: "sess-b"), scope: .everything))
        #expect(reloaded.notifications.first?.status?.favourited == true)
        #expect(reloaded.notifications.first?.status?.favouritesCount == 4)
    }

    @Test func activeAccountActionPublishesToFeedCoordinatorAndFlushesTimelineCache() async {
        let snapshotDir = FileManager.default.temporaryDirectory.appendingPathComponent("push-qa-active-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: snapshotDir) }
        let snapshots = NotificationSnapshotStore(directory: snapshotDir)

        let status = makeStatus(id: "post-a", bookmarked: false)
        let clientA = MockMastodonAPI()
        clientA.fetchNotificationHandler = { _ in
            NotificationItem(id: "n-a", type: "mention", createdAt: Date(), account: self.makeAccount("dana"), status: status)
        }
        clientA.bookmarkStatusHandler = { id in
            self.makeStatus(id: id, bookmarked: true)
        }

        let feedA = FeedCoordinator(sessionID: "sess-a", notificationSnapshots: snapshots)
        var publishedPostID: String?
        let cancellable = feedA.updates.sink { update in
            if case .post(let updated) = update { publishedPostID = updated.id }
        }
        defer { cancellable.cancel() }
        var flushedTimeline = false

        let executor = PushQuickActionExecutor(
            loadSession: { _ in PushQuickActionSession(sessionID: "sess-a", accountHandle: "@alice@alpha.example", client: clientA) },
            activeFeedCoordinator: feedA,
            notificationSnapshots: snapshots,
            flushTimelineCache: { flushedTimeline = true }
        )

        let outcome = await executor.execute(.bookmark, payload: PushNotificationPayload(userInfo: ["x": "sess-a", "notification_id": "n-a"]))
        #expect(outcome == .succeeded(statusID: "post-a", alreadyActed: false))
        #expect(publishedPostID == "post-a")
        #expect(flushedTimeline)
    }

    @Test func coldWakeWithEmptyActiveSessionDoesNotPublishToFeedCoordinator() async {
        let clientB = MockMastodonAPI()
        let status = makeStatus(id: "post-cold", favourited: false)
        clientB.fetchNotificationHandler = { _ in
            NotificationItem(id: "n-cold", type: "status", createdAt: Date(), account: self.makeAccount("eve"), status: status)
        }
        clientB.favouriteStatusHandler = { id in
            self.makeStatus(id: id, favourited: true)
        }

        let coldFeed = FeedCoordinator(sessionID: "")
        var published = false
        let cancellable = coldFeed.updates.sink { _ in published = true }
        defer { cancellable.cancel() }

        let snapshotDir = FileManager.default.temporaryDirectory.appendingPathComponent("push-qa-cold-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: snapshotDir) }
        let executor = PushQuickActionExecutor(
            loadSession: { _ in PushQuickActionSession(sessionID: "sess-b", accountHandle: "@bob@beta.example", client: clientB) },
            activeFeedCoordinator: coldFeed,
            notificationSnapshots: NotificationSnapshotStore(directory: snapshotDir)
        )

        let outcome = await executor.execute(.favourite, payload: PushNotificationPayload(userInfo: ["x": "sess-b", "notification_id": "n-cold"]))
        #expect(outcome == .succeeded(statusID: "post-cold", alreadyActed: false))
        #expect(!published)
    }

    @Test func alreadyActedIsIdempotentAndNeverTogglesOff() async {
        let snapshotDir = FileManager.default.temporaryDirectory.appendingPathComponent("push-qa-idem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: snapshotDir) }
        let client = MockMastodonAPI()
        let acted = makeStatus(id: "post-done", favourited: true, reblogged: true, bookmarked: true)
        client.fetchNotificationHandler = { _ in
            NotificationItem(id: "n-done", type: "mention", createdAt: Date(), account: self.makeAccount("charlie"), status: acted)
        }
        client.favouriteStatusHandler = { _ in Issue.record("Should not re-POST favourite"); throw MockMastodonAPI.MockError.forcedFailure }
        client.unfavouriteStatusHandler = { _ in Issue.record("Should never unfavourite"); throw MockMastodonAPI.MockError.forcedFailure }
        client.reblogStatusHandler = { _ in Issue.record("Should not re-POST reblog"); throw MockMastodonAPI.MockError.forcedFailure }
        client.unreblogStatusHandler = { _ in Issue.record("Should never unreblog"); throw MockMastodonAPI.MockError.forcedFailure }
        client.bookmarkStatusHandler = { _ in Issue.record("Should not re-POST bookmark"); throw MockMastodonAPI.MockError.forcedFailure }
        client.unbookmarkStatusHandler = { _ in Issue.record("Should never unbookmark"); throw MockMastodonAPI.MockError.forcedFailure }

        let executor = PushQuickActionExecutor(
            loadSession: { _ in PushQuickActionSession(sessionID: "sess-a", accountHandle: "@alice@alpha.example", client: client) },
            activeFeedCoordinator: FeedCoordinator(sessionID: "other"),
            notificationSnapshots: NotificationSnapshotStore(directory: snapshotDir)
        )

        for action in [moro.PushQuickAction.favourite, .boost, .bookmark] {
            let outcome = await executor.execute(action, payload: PushNotificationPayload(userInfo: ["x": "sess-a", "notification_id": "n-done"]))
            #expect(outcome == .succeeded(statusID: "post-done", alreadyActed: true))
        }
    }

    @Test func privateAndDirectPostsCannotBeBoostedAndEmitFallbackNotification() async {
        for visibility in ["private", "direct"] {
            let client = MockMastodonAPI()
            client.fetchNotificationHandler = { _ in
                NotificationItem(
                    id: "n-\(visibility)",
                    type: "mention",
                    createdAt: Date(),
                    account: self.makeAccount("charlie"),
                    status: self.makeStatus(id: "post-\(visibility)", visibility: visibility)
                )
            }
            client.reblogStatusHandler = { _ in
                Issue.record("Must never boost \(visibility) status")
                throw MockMastodonAPI.MockError.forcedFailure
            }

            var captured: (title: String, subtitle: String, userInfo: [AnyHashable: Any])?
            let executor = PushQuickActionExecutor(
                loadSession: { _ in PushQuickActionSession(sessionID: "sess-b", accountHandle: "@bob@beta.example", client: client) },
                postFailureNotification: { title, _, subtitle, payload in
                    captured = (title, subtitle, payload.fallbackUserInfo)
                }
            )
            let payload = PushNotificationPayload(userInfo: [
                "x": "sess-b",
                "notification_id": "n-\(visibility)",
                "notification_type": "mention",
                "status_url": "https://beta.example/@charlie/1",
            ])
            let outcome = await executor.execute(.boost, payload: payload)
            #expect(outcome == .failed(.cannotBoostPrivateOrDirect))
            #expect(captured?.title.contains("@bob@beta.example") == true)
            #expect(captured?.subtitle == "@bob@beta.example")
            #expect(captured?.userInfo["x"] as? String == "sess-b")
            #expect(captured?.userInfo["notification_id"] as? String == "n-\(visibility)")
        }
    }

    @Test func fallsBackToStatusURLWhenNotificationLookupReturns404AndRespectsTimeout() async {
        let client = MockMastodonAPI()
        client.fetchNotificationHandler = { _ in throw APIError.http(statusCode: 404, data: nil) }
        client.favouriteStatusHandler = { id in self.makeStatus(id: id, favourited: true) }

        let fallbackExecutor = PushQuickActionExecutor(
            loadSession: { _ in PushQuickActionSession(sessionID: "sess-a", accountHandle: "@alice@alpha.example", client: client) },
            resolveStatusURL: { url, _ in
                #expect(url.absoluteString == "https://alpha.example/@charlie/99")
                return self.makeStatus(id: "resolved-99")
            },
            activeFeedCoordinator: FeedCoordinator(sessionID: "other")
        )
        let payload = PushNotificationPayload(userInfo: [
            "x": "sess-a",
            "notification_id": "gone",
            "status_url": "https://alpha.example/@charlie/99",
        ])
        #expect(await fallbackExecutor.execute(.favourite, payload: payload) == .succeeded(statusID: "resolved-99", alreadyActed: false))

        let slowClient = MockMastodonAPI()
        slowClient.fetchNotificationHandler = { _ in
            try await Task.sleep(for: .seconds(5))
            return NotificationItem(id: "slow", type: "mention", createdAt: Date(), account: self.makeAccount("charlie"), status: self.makeStatus(id: "s"))
        }
        var timeoutNotice: (title: String, body: String)?
        let timeoutExecutor = PushQuickActionExecutor(
            loadSession: { _ in PushQuickActionSession(sessionID: "sess-a", accountHandle: "@alice@alpha.example", client: slowClient) },
            postFailureNotification: { title, body, _, _ in timeoutNotice = (title, body) },
            deadline: .milliseconds(80)
        )
        let timeoutOutcome = await timeoutExecutor.execute(.favourite, payload: PushNotificationPayload(userInfo: ["x": "sess-a", "notification_id": "slow"]))
        #expect(timeoutOutcome == .failed(.timeout))
        #expect(timeoutNotice?.title == MoroL10n.StatusAction.favourite)
        #expect(timeoutNotice?.body == MoroL10n.PushQuickActions.failureTimeout)
    }

    @Test func pushRegistrationCenterRoutesQuickActionsAndReplyOnMainThread() async throws {
        let suite = "push.center.qa.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NotificationUnreadStore(
            userDefaults: defaults,
            streamEvents: Empty<StreamEvent, Never>().eraseToAnyPublisher(),
            badgeSetter: { _ in }
        )

        var executedSession: String?
        let clientB = MockMastodonAPI()
        clientB.fetchNotificationHandler = { _ in
            NotificationItem(id: "n-1", type: "mention", createdAt: Date(), account: self.makeAccount("charlie"), status: self.makeStatus(id: "p-1"))
        }
        clientB.favouriteStatusHandler = { id in self.makeStatus(id: id, favourited: true) }

        let executor = PushQuickActionExecutor(
            loadSession: { id in
                executedSession = id
                return PushQuickActionSession(sessionID: id, accountHandle: "@bob@beta.example", client: clientB)
            },
            activeFeedCoordinator: FeedCoordinator(sessionID: "sess-a")
        )
        var registeredCount = 0
        let center = PushRegistrationCenter(
            notificationStore: store,
            quickActionExecutor: executor,
            categoryRegistrar: { categories in registeredCount = categories.count }
        )
        center.refreshNotificationCategories(config: moro.PushQuickActionConfig())
        #expect(registeredCount == 1)

        let payload = PushNotificationPayload(userInfo: ["x": "sess-b", "notification_id": "n-1"])
        let favCompletedOnMain = await awaitCompletion { done in
            center.handleResponse(payload, actionIdentifier: PushQuickAction.favourite.actionIdentifier, completionHandler: done)
        }
        #expect(favCompletedOnMain)
        #expect(executedSession == "sess-b")
        #expect(store.pendingOpenRequest == nil)

        let replyCompletedOnMain = await awaitCompletion { done in
            center.handleResponse(payload, actionIdentifier: PushQuickAction.reply.actionIdentifier, completionHandler: done)
        }
        #expect(replyCompletedOnMain)
        #expect(store.pendingOpenRequest?.sessionID == "sess-b")
        #expect(store.pendingOpenRequest?.opensReplyComposer == true)

        let noSessionPayload = PushNotificationPayload(userInfo: ["notification_id": "n-2"])
        _ = await awaitCompletion { done in
            center.handleResponse(noSessionPayload, actionIdentifier: PushQuickAction.reply.actionIdentifier, completionHandler: done)
        }
        #expect(store.pendingOpenRequest?.opensReplyComposer == false)
        #expect(store.pendingOpenRequest?.sessionID == nil)
        #expect(store.pendingOpenRequest?.payload.notificationID == nil)
    }

    // MARK: - Helpers

    private func awaitCompletion(_ invoke: (@escaping () -> Void) -> Void) async -> Bool {
        await withCheckedContinuation { continuation in
            invoke {
                continuation.resume(returning: Thread.isMainThread)
            }
        }
    }

    private func makeAccount(_ username: String) -> Account {
        Account(
            id: "acc-\(username)",
            username: username,
            acct: username,
            displayName: username.capitalized,
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 1,
            followingCount: 1,
            statusesCount: 1
        )
    }

    private func makeStatus(
        id: String,
        visibility: String = "public",
        favourited: Bool = false,
        reblogged: Bool = false,
        bookmarked: Bool = false,
        favouritesCount: Int = 0
    ) -> Status {
        Status(
            id: id,
            content: "<p>Post \(id)</p>",
            createdAt: Date(),
            account: makeAccount("charlie"),
            mediaAttachments: [],
            favouritesCount: favouritesCount,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: bookmarked,
            favourited: favourited,
            reblogged: reblogged,
            visibility: visibility
        )
    }
}
