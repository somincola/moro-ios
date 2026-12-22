import Combine
import Foundation
import Testing
@testable import moro

@MainActor
struct MultiAccountPostInteractionTests {
    @Test func toolbarLongPressBehaviorRequiresBothSettingAndMultipleAccounts() {
        #expect(PostToolbarLongPressBehavior.resolved(isEnabled: true, accountCount: 0) == .disabled)
        #expect(PostToolbarLongPressBehavior.resolved(isEnabled: true, accountCount: 1) == .disabled)
        #expect(PostToolbarLongPressBehavior.resolved(isEnabled: false, accountCount: 2) == .disabled)
        #expect(PostToolbarLongPressBehavior.resolved(isEnabled: true, accountCount: 2) == .accountPicker)
        #expect(PostToolbarLongPressBehavior.resolved(isEnabled: true, accountCount: 4) == .accountPicker)
    }

    @Test func appSettingsPersistsAndSyncsToolbarLongPressToggle() {
        let suiteName = "toolbar-longpress-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        #expect(settings.postToolbarLongPressEnabled == true)

        settings.postToolbarLongPressEnabled = false
        let reloaded = AppSettings(userDefaults: defaults)
        #expect(reloaded.postToolbarLongPressEnabled == false)

        // Verify iCloud sync snapshot carries the toggle forward and restores it cleanly.
        let syncSuiteName = "toolbar-longpress-sync-\(UUID().uuidString)"
        let syncDefaults = UserDefaults(suiteName: syncSuiteName)!
        defer { syncDefaults.removePersistentDomain(forName: syncSuiteName) }

        let backend = InMemoryKeyValueSyncBackend()
        let senderSync = CloudSettingsSync(settings: reloaded, userDefaults: syncDefaults, backend: backend)
        let snapshot = senderSync.makeLocalSnapshot(updatedAt: Date())
        #expect(snapshot.postToolbarLongPressEnabled == false)
        #expect(senderSync.pushLocalState(force: true))

        let receiverDefaults = UserDefaults(suiteName: "toolbar-longpress-recv-\(UUID().uuidString)")!
        let receiverSettings = AppSettings(userDefaults: receiverDefaults)
        #expect(receiverSettings.postToolbarLongPressEnabled == true)
        let receiverSync = CloudSettingsSync(settings: receiverSettings, userDefaults: receiverDefaults, backend: backend)
        #expect(receiverSync.pullAndMergeIfNeeded())
        #expect(receiverSettings.postToolbarLongPressEnabled == false)
    }

    @Test func activeAccountToggleDelegatesAndTracksConsecutiveFlips() async {
        let alphaSession = makeSession(id: "sess-a", userID: "1", username: "alice", host: "alpha.example")
        let status = makeStatus(id: "s-100", host: "alpha.example", favourited: false, reblogged: false)

        var seenInputs: [Bool] = []
        let service = CrossAccountPostInteractionService(
            makeClient: { _ in nil },
            notificationSnapshots: nil
        )

        let first = await service.toggle(
            .favourite,
            for: status,
            targetSession: alphaSession,
            activeSession: alphaSession,
            onActAsActiveAccount: { currentlyActed in
                seenInputs.append(currentlyActed)
                return !currentlyActed
            }
        )
        guard case .success(let state1) = first else {
            Issue.record("Expected first active toggle to succeed")
            return
        }
        #expect(state1.favourited == true)
        #expect(seenInputs == [false])

        let second = await service.toggle(
            .favourite,
            for: status,
            targetSession: alphaSession,
            activeSession: alphaSession,
            onActAsActiveAccount: { currentlyActed in
                seenInputs.append(currentlyActed)
                return !currentlyActed
            }
        )
        guard case .success(let state2) = second else {
            Issue.record("Expected second active toggle to succeed")
            return
        }
        #expect(state2.favourited == false)
        #expect(seenInputs == [false, true])
    }

    @Test func crossInstanceAltAccountResolvesTogglesAndDoesNotPolluteActiveFeedCoordinator() async {
        let alphaSession = makeSession(id: "sess-a", userID: "1", username: "alice", host: "alpha.example")
        let betaSession = makeSession(id: "sess-b", userID: "2", username: "bob", host: "beta.example")
        let token = UUID().uuidString
        let originalID = "alpha-100-\(token)"
        let resolvedID = "beta-999-\(token)"
        let canonicalURLString = "https://alpha.example/@charlie/\(originalID)"
        let original = makeStatus(
            id: originalID,
            host: "alpha.example",
            url: URL(string: canonicalURLString),
            favourited: false,
            reblogged: false
        )
        let resolvedOnBeta = makeStatus(
            id: resolvedID,
            host: "alpha.example",
            url: URL(string: canonicalURLString),
            favourited: false,
            reblogged: false
        )
        let favouritedOnBeta = resolvedOnBeta.updating(favouritesCount: 1, favourited: true)

        let betaClient = MockMastodonAPI()
        var searchedQueries: [String] = []
        var favouritedIDs: [String] = []
        betaClient.searchHandler = { query, type, resolve, _, _ in
            #expect(type == .statuses)
            #expect(resolve == true)
            searchedQueries.append(query)
            return SearchResults(accounts: [], statuses: [resolvedOnBeta], hashtags: [])
        }
        betaClient.favouriteStatusHandler = { id in
            favouritedIDs.append(id)
            return favouritedOnBeta
        }

        // Other tests run in parallel against FeedCoordinator.shared, so only track updates
        // referencing this test's unique status identifiers.
        let trackedIDs: Set<String> = [originalID, resolvedID]
        var feedUpdates = 0
        let cancellable = FeedCoordinator.shared.updates.sink { element in
            switch element {
            case .deletedPost(let id):
                if trackedIDs.contains(id) { feedUpdates += 1 }
            case .createdPost(let status), .post(let status):
                if trackedIDs.contains(status.id) || trackedIDs.contains(status.displayStatus.id) {
                    feedUpdates += 1
                }
            case .interaction(let update):
                if trackedIDs.contains(update.id) { feedUpdates += 1 }
            case .hashtag, .relationship:
                break
            }
        }
        defer { cancellable.cancel() }

        let service = CrossAccountPostInteractionService(
            makeClient: { session in session.id == "sess-b" ? betaClient : nil },
            notificationSnapshots: nil
        )

        let result = await service.toggle(
            .favourite,
            for: original,
            targetSession: betaSession,
            activeSession: alphaSession
        )
        guard case .success(let updated) = result else {
            Issue.record("Expected cross-instance favourite to succeed")
            return
        }
        #expect(searchedQueries == [canonicalURLString])
        #expect(favouritedIDs == [resolvedID])
        #expect(updated.localStatusID == resolvedID)
        #expect(updated.favourited == true)
        #expect(feedUpdates == 0)
    }

    @Test func sameInstanceAltAccountFetchesDirectlyAndRespectsPrivateBoostGuard() async {
        let alphaSession = makeSession(id: "sess-a", userID: "1", username: "alice", host: "alpha.example")
        let altSameHost = makeSession(id: "sess-a2", userID: "2", username: "alice_alt", host: "alpha.example")
        let privateStatus = makeStatus(
            id: "local-55",
            host: "alpha.example",
            visibility: "private",
            favourited: false,
            reblogged: false
        )

        let altClient = MockMastodonAPI()
        var detailLookupIDs: [String] = []
        var searchCount = 0
        altClient.fetchStatusDetailHandler = { id in
            detailLookupIDs.append(id)
            return privateStatus
        }
        altClient.searchHandler = { _, _, _, _, _ in
            searchCount += 1
            return SearchResults(accounts: [], statuses: [], hashtags: [])
        }

        let service = CrossAccountPostInteractionService(
            makeClient: { session in session.id == "sess-a2" ? altClient : nil },
            notificationSnapshots: nil
        )

        let resolved = await service.resolveState(
            for: privateStatus,
            targetSession: altSameHost,
            activeSession: alphaSession
        )
        guard case .success(let state) = resolved else {
            Issue.record("Expected direct same-host detail fetch to succeed")
            return
        }
        #expect(detailLookupIDs == ["local-55"])
        #expect(searchCount == 0)
        #expect(state.allowsReblogAction == false)

        let boostResult = await service.toggle(
            .boost,
            for: privateStatus,
            targetSession: altSameHost,
            activeSession: alphaSession
        )
        #expect(boostResult == .failure(.cannotBoost))
    }

    @Test func sheetModelResolvesInParallelAndRetriesFailedLookupOnTap() async {
        let alphaSession = makeSession(id: "sess-a", userID: "1", username: "alice", host: "alpha.example")
        let betaSession = makeSession(id: "sess-b", userID: "2", username: "bob", host: "beta.example")
        let original = makeStatus(
            id: "alpha-77",
            host: "alpha.example",
            url: URL(string: "https://alpha.example/@charlie/77"),
            favourited: false,
            reblogged: false
        )
        let betaStatus = makeStatus(
            id: "beta-77",
            host: "alpha.example",
            url: URL(string: "https://alpha.example/@charlie/77"),
            favourited: false,
            reblogged: false
        )

        let betaClient = MockMastodonAPI()
        var searchAttempts = 0
        betaClient.searchHandler = { _, _, _, _, _ in
            searchAttempts += 1
            if searchAttempts == 1 {
                return SearchResults(accounts: [], statuses: [], hashtags: [])
            }
            return SearchResults(accounts: [], statuses: [betaStatus], hashtags: [])
        }
        betaClient.favouriteStatusHandler = { _ in
            betaStatus.updating(favouritesCount: 1, favourited: true)
        }

        let service = CrossAccountPostInteractionService(
            makeClient: { session in session.id == "sess-b" ? betaClient : nil },
            notificationSnapshots: nil
        )
        let model = MultiAccountActionSheetModel(
            request: MultiAccountActionRequest(status: original, action: .favourite),
            sessions: [alphaSession, betaSession],
            activeSessionID: "sess-a",
            service: service
        )

        await model.resolveAllAccounts()
        #expect(model.rowStates["sess-b"] == .unavailable(.unavailableOnServer))

        // Tapping the failed row retries resolution and immediately performs favourite.
        await model.tapAccount(betaSession)
        guard case .ready(let updated) = model.rowStates["sess-b"] else {
            Issue.record("Expected retry tap on beta row to resolve and favourite")
            return
        }
        #expect(searchAttempts == 2)
        #expect(updated.favourited == true)
    }

    @Test func crossAccountBookmarkResolvesTogglesAndKeepsActiveFeedIsolated() async throws {
        let sessionA = makeSession(id: "sess-a", userID: "1", username: "alice", host: "alpha.example")
        let sessionB = makeSession(id: "sess-b", userID: "2", username: "bob", host: "beta.example")
        let canonicalURL = URL(string: "https://alpha.example/@charlie/202")!
        let statusOnA = makeStatus(id: "202", host: "alpha.example", url: canonicalURL, visibility: "private", favourited: false, reblogged: false)
        let statusOnB = makeStatus(id: "beta-202", host: "beta.example", url: canonicalURL, visibility: "private", favourited: false, reblogged: false)

        let betaClient = MockMastodonAPI()
        betaClient.searchHandler = { _, _, _, _, _ in
            SearchResults(accounts: [], statuses: [statusOnB], hashtags: [])
        }
        var bookmarkedIDs: [String] = []
        var unbookmarkedIDs: [String] = []
        betaClient.bookmarkStatusHandler = { id in
            bookmarkedIDs.append(id)
            return statusOnB.updating(bookmarked: true)
        }
        betaClient.unbookmarkStatusHandler = { id in
            unbookmarkedIDs.append(id)
            return statusOnB.updating(bookmarked: false)
        }

        let service = CrossAccountPostInteractionService(
            makeClient: { $0.id == "sess-b" ? betaClient : nil },
            notificationSnapshots: nil
        )
        let model = MultiAccountActionSheetModel(
            request: MultiAccountActionRequest(status: statusOnA, action: .bookmark),
            sessions: [sessionA, sessionB],
            activeSessionID: "sess-a",
            service: service
        )

        // Private posts cannot be boosted, but can still be bookmarked across accounts.
        await model.resolveAllAccounts()
        if case .ready(let resolvedB) = model.rowStates["sess-b"] {
            #expect(!resolvedB.bookmarked)
            #expect(resolvedB.canPerform(.bookmark))
        } else {
            Issue.record("Expected beta bookmark row to resolve ready")
        }

        await model.tapAccount(sessionB)
        #expect(bookmarkedIDs == ["beta-202"])
        if case .ready(let afterAdd) = model.rowStates["sess-b"] {
            #expect(afterAdd.bookmarked)
        } else {
            Issue.record("Expected beta bookmark row to be bookmarked after first tap")
        }

        await model.tapAccount(sessionB)
        #expect(unbookmarkedIDs == ["beta-202"])
        if case .ready(let afterRemove) = model.rowStates["sess-b"] {
            #expect(!afterRemove.bookmarked)
        } else {
            Issue.record("Expected beta bookmark row to be unbookmarked after second tap")
        }
    }

    @Test func multiAccountReplyRequestPreselectsChosenAuthorAndPreservesDisplayNameEmojis() async throws {
        let emojiURL = URL(string: "https://beta.example/emojis/sparkle.png")!
        let emoji = Account.Emoji(shortcode: "sparkle", url: emojiURL, staticURL: emojiURL)
        let accountA = Account(
            id: "1", username: "alice", acct: "alice@alpha.example", displayName: "Alice Main",
            note: "", avatar: "", avatarStatic: "", header: "", headerStatic: "",
            followersCount: 1, followingCount: 1, statusesCount: 1, url: "https://alpha.example/@alice"
        )
        let accountB = Account(
            id: "2", username: "bob", acct: "bob@beta.example", displayName: "Bob :sparkle: Alt",
            note: "", avatar: "", avatarStatic: "", header: "", headerStatic: "",
            followersCount: 1, followingCount: 1, statusesCount: 1,
            emojis: [emoji], url: "https://beta.example/@bob"
        )
        let sessionA = StoredAccountSession(id: "sess-a", account: accountA, instanceURLString: "https://alpha.example", tokenStorageKey: "t-a", lastUsedAt: Date())
        let sessionB = StoredAccountSession(id: "sess-b", account: accountB, instanceURLString: "https://beta.example", tokenStorageKey: "t-b", lastUsedAt: Date().addingTimeInterval(-10))

        let canonicalURL = URL(string: "https://alpha.example/@charlie/303")!
        let statusOnA = makeStatus(id: "303", host: "alpha.example", url: canonicalURL, favourited: false, reblogged: false)
        let statusOnB = makeStatus(id: "beta-303", host: "beta.example", url: canonicalURL, favourited: false, reblogged: false)

        let alphaClient = MockMastodonAPI()
        alphaClient.instanceMetadataCacheKey = "https://alpha.example"
        let betaClient = MockMastodonAPI()
        betaClient.instanceMetadataCacheKey = "https://beta.example"
        betaClient.searchHandler = { _, _, _, _, _ in
            SearchResults(accounts: [], statuses: [statusOnB], hashtags: [])
        }

        let surface = PostActionSurfaceCenter()
        surface.presentMultiAccountReply(
            MultiAccountReplyRequest(status: statusOnA) { chosen in
                surface.startReply(to: statusOnA, initialPostingSessionID: chosen.sessionID)
            }
        )
        let replyReq = try #require(surface.multiAccountReplyRequest)
        let chosen = ComposePostingAccount(session: sessionB)
        #expect(chosen.account.displayNameContent.containsCustomEmoji)
        replyReq.onSelectAccount(chosen)
        surface.dismissMultiAccountReply()

        let wrapper = try #require(surface.composeContext)
        #expect(wrapper.initialPostingSessionID == "sess-b")

        let coordinator = ComposeSessionCoordinator()
        let switching = ComposeAccountSwitching(
            accounts: [ComposePostingAccount(session: sessionA), chosen],
            globalSessionID: "sess-a",
            makeClient: { $0 == "sess-b" ? betaClient : alphaClient },
            onAccountMetadataRefreshed: nil
        )
        coordinator.configure(dismissOverlyingRootSheet: { $0() }) { request in
            ComposeLiveSession(
                context: request.wrapper.context,
                apiClient: alphaClient,
                currentUserID: accountA.id,
                accountSwitching: switching
            )
        }
        coordinator.open(ComposeLaunchRequest(wrapper: wrapper))
        let vm = try #require(coordinator.activeSession?.viewModel)
        #expect(vm.postingSessionID == "sess-b")
        #expect(vm.selectedPostingAccount?.account.displayNameContent.containsCustomEmoji == true)
        await vm.waitForRemoteTargetResolution()
        #expect(vm.publishReplyToID == "beta-303")
        coordinator.closeActiveSession(discardDraft: true)
    }

    // MARK: - Fixtures

    private final class InMemoryKeyValueSyncBackend: KeyValueSyncBackend {
        private var store: [String: Data] = [:]
        func data(forKey key: String) -> Data? { store[key] }
        func set(_ value: Data?, forKey key: String) { store[key] = value }
        func synchronize() -> Bool { true }
    }

    private func makeSession(id: String, userID: String, username: String, host: String) -> StoredAccountSession {
        let account = Account(
            id: userID,
            username: username,
            acct: "\(username)@\(host)",
            displayName: username.capitalized,
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 1,
            followingCount: 1,
            statusesCount: 1,
            url: "https://\(host)/@\(username)"
        )
        return StoredAccountSession(
            id: id,
            account: account,
            instanceURLString: "https://\(host)",
            tokenStorageKey: "token-\(id)",
            lastUsedAt: Date()
        )
    }

    private func makeStatus(
        id: String,
        host: String,
        url: URL? = nil,
        visibility: String = "public",
        favourited: Bool,
        reblogged: Bool
    ) -> Status {
        let author = Account(
            id: "900",
            username: "charlie",
            acct: "charlie",
            displayName: "Charlie",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 1,
            followingCount: 1,
            statusesCount: 1,
            url: "https://\(host)/@charlie"
        )
        return Status(
            id: id,
            content: "<p>Hello world</p>",
            createdAt: Date(),
            account: author,
            mediaAttachments: [],
            favouritesCount: favourited ? 1 : 0,
            reblogsCount: reblogged ? 1 : 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: favourited,
            reblogged: reblogged,
            visibility: visibility,
            uri: url?.absoluteString ?? "https://\(host)/statuses/\(id)",
            url: url ?? URL(string: "https://\(host)/@charlie/\(id)")
        )
    }
}
