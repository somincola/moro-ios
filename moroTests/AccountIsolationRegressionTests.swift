import Combine
import Foundation
import Testing
@testable import moro

/// Exercises account boundaries using mocks and an in-memory URLProtocol.
@Suite(.serialized, .timeLimit(.minutes(1)))
@MainActor
struct AccountIsolationRegressionTests {
    private var a: StoredAccountSession {
        makeSession(id: "A", userID: "11", username: "alice", host: "a.example")
    }
    private var b: StoredAccountSession {
        makeSession(id: "B", userID: "22", username: "bob", host: "b.example")
    }
    private var post: Status {
        makeStatus(id: "100", host: "a.example", favourited: false, reblogged: false)
    }
    private var remote: Status {
        makeStatus(id: "900", host: "a.example", url: post.url, favourited: false, reblogged: false)
    }
    private func switching(_ beta: MockMastodonAPI?) -> ComposeAccountSwitching {
        ComposeAccountSwitching(accounts: [a, b].map(ComposePostingAccount.init(session:)),
            globalSessionID: "A", makeClient: { $0 == "B" ? beta : nil },
            onAccountMetadataRefreshed: nil)
    }
    private func model(_ context: ComposeViewModel.ComposeContext, beta: MockMastodonAPI) -> ComposeViewModel {
        ComposeViewModel(context: context, apiClient: makeClient(host: "a.example"),
            currentUserID: "11", accountSwitching: switching(beta),
            feedCoordinator: FeedCoordinator(sessionID: "A"), instanceMetadataStore: makeIsolatedMetadataStore())
    }
    private func unresolvedReply(_ beta: MockMastodonAPI) async -> ComposeViewModel {
        beta.searchHandler = { _,_,_,_,_ in SearchResults(accounts: [], statuses: [], hashtags: []) }
        let reply = model(.reply(to: post), beta: beta)
        reply.content += "My reply"
        _ = await reply.switchPostingAccount(to: "B")
        await reply.waitForRemoteTargetResolution()
        return reply
    }

    @Test func publishRejectsAnUnresolvedReplyEvenWhenCalledDirectly() async throws {
        let beta = makeClient(host: "b.example")
        let reply = await unresolvedReply(beta)
        try #require(reply.publishBlocker == .remoteTargetUnavailable)
        let result = remote
        var sent = [String]()
        beta.publishStatusResultHandler = { _,_,_,parent,_,_,_,_,_,_ in
            sent.append(parent ?? "nil")
            return .posted(result)
        }
        _ = try? await reply.publish()
        #expect(sent == [])
    }

    @Test func restoringAnUnresolvedReplyDoesNotEnableATopLevelPost() async throws {
        let beta = makeClient(host: "b.example")
        let reply = await unresolvedReply(beta)
        let draft = reply.makeDraft(category: .auto)
        try #require(draft.target.kind == .reply && draft.target.inReplyToID == nil)
        let restored = model(.newPost, beta: beta)
        _ = await restored.restoreDraft(draft)
        try #require(restored.postingSessionID == "B")
        #expect(!restored.canPublish)
        let result = remote
        var sent = [String]()
        beta.publishStatusResultHandler = { _,_,_,parent,_,_,_,_,_,_ in
            sent.append(parent ?? "nil")
            return .posted(result)
        }
        if restored.canPublish { _ = try await restored.publish() }
        #expect(sent == [])
    }

    @Test func restoringReplyInNewPostThenAutosavingRetainsTheParent() async throws {
        let beta = makeClient(host: "b.example")
        let reply = model(.reply(to: post), beta: beta)
        reply.content += "Reply"
        let draft = reply.makeDraft(category: .manual)
        let restored = model(.newPost, beta: beta)
        _ = await restored.restoreDraft(draft)
        try #require(restored.publishReplyToID == "100")
        let next = restored.makeDraft(category: .auto)
        #expect(next.target.kind == .reply)
        #expect(next.target.inReplyToID == "100")
    }

    @Test func switchingBackAfterRestoringBetaDraftUsesAlphasLocalID() async throws {
        let beta = makeClient(host: "b.example")
        let match = remote
        beta.searchHandler = { _,_,_,_,_ in SearchResults(accounts: [], statuses: [match], hashtags: []) }
        let reply = model(.reply(to: post), beta: beta)
        reply.content += "Hello"
        _ = await reply.switchPostingAccount(to: "B")
        await reply.waitForRemoteTargetResolution()
        let draft = reply.makeDraft(category: .manual)
        try #require(draft.target.inReplyToID == "900")
        let restored = model(.newPost, beta: beta)
        _ = await restored.restoreDraft(draft)
        await restored.switchBackToGlobalAccount()
        await restored.waitForRemoteTargetResolution()
        try #require(restored.postingSessionID == "A")
        #expect(!restored.canPublish || restored.publishReplyToID == "100")
        #expect(!restored.content.contains("@charlie @charlie@a.example"))
    }

    @Test func directReplyCannotBeWidenedThroughTheVisibilityMenu() {
        let direct = makeStatus(id: "200", host: "a.example", visibility: "direct", favourited: false, reblogged: false)
        let reply = model(.reply(to: direct), beta: makeClient(host: "b.example"))
        reply.content += "Hello"
        reply.selectVisibility(.public)
        #expect(!reply.canPublish || reply.visibility == .direct)
    }

    @Test func switchingAuthorsMustNotRestoreARemovedDirectRecipient() async throws {
        let direct = makeStatus(id: "200", host: "a.example", visibility: "direct", favourited: false, reblogged: false)
        let beta = makeClient(host: "b.example")
        let reply = model(.reply(to: direct), beta: beta)
        try #require(reply.content.contains("@charlie"))
        reply.content = "@diana@a.example Private message"
        let restored = model(.newPost, beta: beta)
        _ = await restored.restoreDraft(reply.makeDraft(category: .manual))
        try #require(!restored.content.contains("@charlie"))
        _ = await restored.switchPostingAccount(to: "B")
        await restored.waitForRemoteTargetResolution()
        #expect(!restored.content.contains("@charlie"))
    }

    @Test func sameInstanceQuotePermissionBelongsToTheSelectedAccount() async throws {
        let other = makeSession(id: "C", userID: "33", username: "carol", host: "a.example")
        let allowed = makeStatus(id: "100", host: "a.example", quoteApproval: .init(currentUser: "automatic"),
                                 favourited: false, reblogged: false)
        let denied = makeStatus(id: "100", host: "a.example", quoteApproval: .init(currentUser: "denied"),
                                favourited: false, reblogged: false)
        let otherClient = makeClient(host: "a.example")
        otherClient.fetchStatusDetailHandler = { _ in denied }
        otherClient.searchHandler = { _,_,_,_,_ in SearchResults(accounts: [], statuses: [denied], hashtags: []) }
        let accounts = ComposeAccountSwitching(accounts: [a, other].map(ComposePostingAccount.init(session:)),
            globalSessionID: "A", makeClient: { _ in otherClient }, onAccountMetadataRefreshed: nil)
        let vm = ComposeViewModel(context: .quote(original: allowed), apiClient: makeClient(host: "a.example"),
            currentUserID: "11", accountSwitching: accounts, feedCoordinator: FeedCoordinator(sessionID: "A"),
            instanceMetadataStore: makeIsolatedMetadataStore())
        vm.content = "Comment"
        _ = await vm.switchPostingAccount(to: "C")
        await vm.waitForRemoteTargetResolution()
        try #require(vm.postingSessionID == "C")
        #expect(!vm.canPublish)
    }

    private func legacyQuoteDraft() -> ComposeDraft {
        let editor = model(.newPost, beta: makeClient(host: "b.example"))
        editor.content = "My quote"
        return ComposeDraft(
            id: "legacy", accountID: a.account.id, category: .manual,
            target: .init(kind: .quote, quotingID: "100"),
            payload: editor.makeDraft(category: .manual).payload, createdAt: Date(), updatedAt: Date()
        )
    }

    @Test func idOnlyQuoteIsNotPublishableUntilAnAuthorCanCheckPermission() async {
        let client = makeClient(host: "a.example")
        let vm = ComposeViewModel(context: .newPost, apiClient: client, currentUserID: a.account.id,
            accountSwitching: .disabled, initialDraft: legacyQuoteDraft())
        #expect(vm.publishQuotingID == nil && vm.publishBlocker == .remoteTargetUnavailable)
        _ = try? await vm.publish()
        #expect(client.publishIdempotencyKeys.isEmpty)
        #expect(vm.makeDraft(category: .auto).target.quotingID == "100")
    }

    @Test func idOnlyQuoteRechecksEachLocalAuthorAndRejectsOtherInstances() async throws {
        let carol = makeSession(id: "C", userID: "33", username: "carol", host: "a.example")
        let otherPort = makeSession(id: "D", userID: "44", username: "dan", host: "a.example:8443")
        let primary = makeClient(host: "a.example")
        let alternate = makeClient(host: "a.example")
        let accounts = ComposeAccountSwitching(
            accounts: [a, b, carol, otherPort].map(ComposePostingAccount.init(session:)),
            globalSessionID: "A", makeClient: { _ in alternate }, onAccountMetadataRefreshed: nil
        )
        let allowed = makeStatus(id: "100", host: "a.example", quoteApproval: .init(currentUser: "manual"),
                                 favourited: false, reblogged: false)
        let unknown = makeStatus(id: "100", host: "a.example", quoteApproval: .init(currentUser: "unknown"),
                                 favourited: false, reblogged: false)
        var requests = [String]()
        primary.fetchStatusDetailHandler = { id in requests.append("A-" + id); return allowed }
        alternate.fetchStatusDetailHandler = { id in requests.append("C-" + id); return unknown }
        let vm = ComposeViewModel(context: .newPost, apiClient: primary, currentUserID: a.account.id,
            accountSwitching: accounts, instanceMetadataStore: makeIsolatedMetadataStore())
        _ = await vm.restoreDraft(legacyQuoteDraft())
        await vm.waitForRemoteTargetResolution()
        try #require(vm.canPublish && vm.publishQuotingID == "100")
        #expect(vm.postingAccountChoices.map(\.sessionID) == ["A", "C"])
        #expect(vm.beginPostingAccountSwitch(to: "B") == .unavailable)
        #expect(vm.beginPostingAccountSwitch(to: "D") == .unavailable)
        #expect(vm.postingSessionID == "A" && vm.activeDraftID == "legacy")

        _ = await vm.switchPostingAccount(to: "C")
        await vm.waitForRemoteTargetResolution()
        try #require(vm.postingSessionID == "C")
        #expect(vm.publishBlocker == .remoteQuoteDisallowed && vm.publishQuotingID == nil)
        #expect(vm.makeDraft(category: .manual).target.quotingID == "100")
        _ = try? await vm.publish()
        #expect(alternate.publishIdempotencyKeys.isEmpty)

        alternate.fetchStatusDetailHandler = { id in requests.append("C-" + id); return allowed }
        vm.retryRemoteTargetResolution()
        await vm.waitForRemoteTargetResolution()
        #expect(vm.canPublish && vm.publishQuotingID == "100")
        #expect(requests == ["A-100", "C-100", "C-100"])
    }

    @Test func idOnlyQuoteSurvivesAutosaveDuringLookupAndAfterMismatchedResponse() async throws {
        let suite = "legacy-quote-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ComposeDraftStore(userDefaults: defaults)
        let draft = legacyQuoteDraft()
        try #require(store.save(draft))
        let client = makeClient(host: "a.example")
        let wrongPost = remote
        client.fetchStatusDetailHandler = { _ in wrongPost }
        let session = ComposeLiveSession(context: .newPost, apiClient: client, currentUserID: a.account.id,
            accountSwitching: switching(nil), draftStore: store, initialDraft: draft)
        defer { session.teardown(discardDraft: false) }
        let vm = session.viewModel
        try #require(vm.publishBlocker == .resolvingRemoteTarget && vm.publishQuotingID == nil)
        vm.content += " changed"
        session.autosaveDraftIfNeeded()
        #expect(store.draft(id: draft.id)?.target.quotingID == "100")
        await vm.waitForRemoteTargetResolution()
        #expect(vm.publishBlocker == .remoteTargetUnavailable && vm.publishQuotingID == nil)
        vm.content += " again"
        session.autosaveDraftIfNeeded()
        let saved = try #require(store.draft(id: draft.id))
        #expect(saved.payload.content == "My quote changed again")
        #expect(saved.target.kind == .quote && saved.target.quotingID == "100")
        #expect(saved.target.referenceHost == "a.example" && saved.sessionID == "A")

        let correctPost = post
        client.fetchStatusDetailHandler = { id in
            #expect(id == "100")
            return correctPost
        }
        _ = await vm.restoreDraft(saved)
        await vm.waitForRemoteTargetResolution()
        #expect(vm.canPublish && vm.publishQuotingID == "100")
    }

    @Test func pushURLFallbackMustNotActOnAnUnrelatedFirstSearchHit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = makeClient(host: "b.example")
        let unrelated = makeStatus(id: "555", host: "another.example", favourited: false, reblogged: false)
        client.searchHandler = { _,_,_,_,_ in SearchResults(accounts: [], statuses: [unrelated], hashtags: []) }
        var actedOn = [String]()
        client.favouriteStatusHandler = { id in
            actedOn.append(id)
            return unrelated.updating(favouritesCount: 1, favourited: true)
        }
        let executor = PushQuickActionExecutor(
            loadSession: { _ in PushQuickActionSession(sessionID: "B", accountHandle: "@bob@b.example", client: client) },
            activeFeedCoordinator: FeedCoordinator(sessionID: "A"),
            notificationSnapshots: NotificationSnapshotStore(directory: directory),
            postFailureNotification: { _,_,_,_ in })
        _ = await executor.execute(.favourite, payload: PushNotificationPayload(userInfo: [
            "x": "B", "status_url": "https://a.example/@charlie/100", "notification_type": "mention"
        ]))
        #expect(actedOn.isEmpty)
        let payload = PushNotificationPayload(userInfo: ["x": "B", "status_url": "https://a.example/@charlie/100"])
        guard case .notifications = await PushNotificationResolver.resolve(payload, apiClient: client) else {
            Issue.record("A reply must not open the unrelated first search result")
            return
        }
    }

    @Test func pushURLAcceptsCanonicalAliasesAndRejectsLookalikePosts() {
        #expect(RemoteStatusResolver.matches(remote, urls: ["https://A.example:443/users/charlie/statuses/100/"]))
        #expect(!RemoteStatusResolver.matches(remote, urls: ["https://another.example/@charlie/100"]))
        #expect(!RemoteStatusResolver.matches(remote, urls: ["https://a.example/@charlie/900"]))
    }

    @Test func slowerLookupDoesNotUndoAnEarlyTapInTheSheetOrCache() async throws {
        let beta = makeClient(host: "b.example")
        let match = remote
        let (started, start) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        var calls = 0
        beta.searchHandler = { _,_,_,_,_ in
            calls += 1
            if calls == 1 {
                start.yield(())
                for await _ in resume { break }
            }
            return SearchResults(accounts: [], statuses: [match], hashtags: [])
        }
        beta.favouriteStatusHandler = { _ in match.updating(favouritesCount: 1, favourited: true) }
        let service = CrossAccountPostInteractionService(makeClient: { _ in beta }, notificationSnapshots: nil)
        let sheet = MultiAccountActionSheetModel(request: .init(status: post, action: .favourite),
            sessions: [a,b], activeSessionID: "A", service: service)
        let lookup = Task { await sheet.resolveAllAccounts() }
        for await _ in started { break }
        // Release the existing query once tapAccount suspends on the same in-flight request.
        Task { @MainActor in release.yield(()) }
        await sheet.tapAccount(b)
        let afterTap = service.cachedState(for: post, sessionID: "B")?.favourited
        await lookup.value
        #expect(calls == 1)
        try #require(afterTap == true)
        #expect(service.cachedState(for: post, sessionID: "B")?.favourited == true)
        if case .ready(let value) = sheet.rowStates["B"] {
            #expect(value.favourited)
        } else { Issue.record("The row must be ready") }
    }

    @Test func localFailureBannerAndTapMustNotAddUnreadEvents() async {
        let name = "review-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        let store = NotificationUnreadStore(userDefaults: UserDefaults(suiteName: name)!,
            streamEvents: Empty<StreamEvent, Never>().eraseToAnyPublisher(), badgeSetter: { _ in })
        await store.activate(sessionID: "A", availableSessionIDs: ["A","B"], apiClient: MockMastodonAPI())
        let original = PushNotificationPayload(userInfo: ["x": "B", "notification_type": "mention",
            "status_url": "https://a.example/@charlie/100"])
        let local = PushNotificationPayload(userInfo: original.fallbackUserInfo,
            requestIdentifier: PushNotificationPayload.failureIdentifierPrefix + "test")
        let before = store.unreadCount(for: "B")
        _ = store.receiveRemoteNotification(local)
        store.handleNotificationResponse(local)
        let extra = store.unreadCount(for: "B") - before
        #expect(extra == 0)
    }

    @Test func missingSessionFailureTapMustNotBindAnUnscopedIDToA() async {
        let name = "review-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        let store = NotificationUnreadStore(userDefaults: UserDefaults(suiteName: name)!,
            streamEvents: Empty<StreamEvent, Never>().eraseToAnyPublisher(), badgeSetter: { _ in })
        await store.activate(sessionID: "A", availableSessionIDs: ["A","B"], apiClient: MockMastodonAPI())
        let original = PushNotificationPayload(userInfo: ["notification_id": "777", "notification_type": "mention"])
        store.handleNotificationResponse(PushNotificationPayload(userInfo: original.fallbackUserInfo,
            requestIdentifier: PushNotificationPayload.failureIdentifierPrefix + "test"))
        #expect(store.pendingOpenRequest != nil)
        #expect(store.pendingOpenRequest?.sessionID == nil)
        #expect(store.pendingOpenRequest?.payload.notificationID == nil)
    }

    @Test func sameTargetPushReplyMustNotSilentlyReuseTheOtherAuthor() async throws {
        let beta = makeClient(host: "b.example")
        let match = remote
        beta.searchHandler = { _,_,_,_,_ in SearchResults(accounts: [], statuses: [match], hashtags: []) }
        let name = "review-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        let store = ComposeDraftStore(userDefaults: UserDefaults(suiteName: name)!)
        let coordinator = ComposeSessionCoordinator()
        coordinator.configure(dismissOverlyingRootSheet: { $0() }) { request in
            ComposeLiveSession(context: request.wrapper.context,
                apiClient: makeClient(host: "a.example"), currentUserID: "11",
                accountSwitching: switching(beta), draftStore: store)
        }
        let request = ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .reply(to: post)),
                                           preferredMode: .inlineDock)
        coordinator.open(request)
        let vm = try #require(coordinator.activeSession?.viewModel)
        vm.content += "A draft by B"
        _ = await vm.switchPostingAccount(to: "B")
        await vm.waitForRemoteTargetResolution()
        coordinator.minimize()
        // MainTabView opens this request when A's notification action resolves.
        coordinator.open(request)
        let author = coordinator.activeSession?.viewModel.postingSessionID
        #expect(coordinator.pendingConflict != nil || author == "A")
        coordinator.closeActiveSession(discardDraft: true)
    }

    @Test func duplicatePublicationSignalsRefreshTheThreadOncePerSession() async {
        let client = makeClient(host: "a.example")
        let target = post
        var requests = 0
        var session = "A"
        client.fetchStatusContextHandler = { _ in
            requests += 1
            return StatusContext(ancestors: [], descendants: [])
        }
        client.fetchStatusDetailHandler = { _ in target }
        let detail = StatusDetailViewModel(status: target, apiClient: client,
            threadCache: ThreadCache(), accountCache: AccountCache(),
            feedCoordinator: FeedCoordinator(session: { session }))
        await detail.refreshAfterPublication(id: "101")
        await detail.refreshAfterPublication(id: "101")
        #expect(requests == 1)
        session = "B"
        await detail.refreshAfterPublication(id: "101")
        #expect(requests == 2)
    }

    @Test func completedComposerDeliversOnlyOneCallbackAndRemovesItsDraft() async throws {
        let name = "publication-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ComposeDraftStore(userDefaults: defaults)
        let client = makeClient(host: "a.example")
        let result = post
        client.publishStatusResultHandler = { _,_,_,_,_,_,_,_,_,_ in .posted(result) }
        var delivered = [String]()
        let session = ComposeLiveSession(context: .newPost, apiClient: client, currentUserID: "11",
            draftStore: store, onPublish: { delivered.append($0.id) })
        session.viewModel.content = "One draft"
        try #require(session.saveManualDraft())
        let draftID = try #require(session.viewModel.activeDraftID)
        try #require(store.draft(id: draftID) != nil)
        let published = try await session.viewModel.publish()
        session.teardown(discardDraft: false)
        session.finishPublication(published)
        session.finishPublication(published)
        #expect(delivered == [result.id])
        #expect(store.draft(id: draftID) == nil)
        #expect(session.viewModel.activeDraftID == nil)
    }

    @Test func shortcutPrefillOpensUnderActiveSessionWithDuplicateAccountIDs() throws {
        let other = makeSession(id: "B", userID: a.account.id, username: "bob", host: "b.example")
        let accounts = ComposeAccountSwitching(
            accounts: [a, other].map(ComposePostingAccount.init(session:)),
            globalSessionID: "B", makeClient: { _ in nil }, onAccountMetadataRefreshed: nil
        )
        let root = RootTabCoordinator()
        let coordinator = ComposeSessionCoordinator()
        root.composeSessionCoordinator = coordinator
        coordinator.configure(dismissOverlyingRootSheet: { $0() }) { request in
            ComposeLiveSession(context: request.wrapper.context, apiClient: makeClient(host: "b.example"),
                currentUserID: other.account.id, accountSwitching: accounts, initialDraft: request.wrapper.draft)
        }
        root.openShortcutAction(.compose(initialText: "  From Siri  "), account: other.account, activeSessionID: "B")
        let wrapper = try #require(root.composeContext)
        root.composeContext = nil
        coordinator.open(.init(wrapper: wrapper))
        let vm = try #require(coordinator.activeSession?.viewModel)
        #expect(vm.postingSessionID == "B" && vm.content == "From Siri")
        var draft = try #require(wrapper.draft)
        #expect(draft.sessionID == "B" && draft.accountID == other.account.id)
        draft.sessionID = nil
        #expect(!vm.draftMatchesCurrentlySelectedAccount(draft))
        coordinator.closeActiveSession(discardDraft: false)

        root.openShortcutAction(.compose(initialText: "  "), account: other.account, activeSessionID: "B")
        let empty = try #require(root.composeContext)
        #expect(empty.draft == nil)
        coordinator.open(.init(wrapper: empty))
        #expect(coordinator.activeSession?.viewModel.content == "")
        coordinator.closeActiveSession(discardDraft: false)
    }

    @Test func foreignInitialDraftCannotBeAdoptedByCurrentSession() async throws {
        let beta = makeClient(host: "b.example")
        let editor = model(.newPost, beta: beta)
        _ = await editor.switchPostingAccount(to: "B")
        editor.content = "Only Bob"
        let draft = editor.makeDraft(category: .manual)
        try #require(draft.sessionID == "B")
        let alpha = ComposeViewModel(context: .newPost, apiClient: makeClient(host: "a.example"),
            currentUserID: "11", accountSwitching: switching(beta), initialDraft: draft)
        #expect(alpha.content.isEmpty)
        #expect(alpha.activeDraftID == nil)
        #expect(alpha.postingSessionID == "A")
    }

    @Test func latePublishMustNotBroadcastAsTheNextAccount() async throws {
        var session = "A"
        let bus = FeedCoordinator(session: { session })
        var destinations = [String]()
        let subscription = bus.updates.sink { event in
            if case .createdPost = event { destinations.append(bus.currentSession) }
        }
        defer { subscription.cancel() }
        let client = makeClient(host: "a.example")
        let result = post
        client.publishStatusResultHandler = { _,_,_,_,_,_,_,_,_,_ in
            session = "B"
            return .posted(result)
        }
        let vm = ComposeViewModel(context: .newPost, apiClient: client, currentUserID: "11",
            accountSwitching: switching(nil), feedCoordinator: bus, instanceMetadataStore: makeIsolatedMetadataStore())
        vm.content = "Sent by A"
        _ = try await vm.publish()
        #expect(!destinations.contains("B"))
    }

    @Test func notificationPickerCanUndoItsFirstTap() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = NotificationSnapshotStore(directory: directory)
        let bus = FeedCoordinator(sessionID: "A")
        let client = makeClient(host: "a.example")
        let original = post
        let item = NotificationItem(id: "901", type: "mention", createdAt: .now, account: post.account, status: post)
        client.fetchNotificationsHandler = { _,_,_,_ in [item] }
        client.favouriteStatusHandler = { _ in original.updating(favouritesCount: 1, favourited: true) }
        client.unfavouriteStatusHandler = { _ in original }
        let feed = NotificationFeedStore(apiClient: client, sessionID: "A", snapshotStore: disk,
                                         feedCoordinator: bus, isOffline: { false })
        let model = feed.model(for: .everything)
        _ = await model.loadInitial()
        let captured = try #require(model.notifications.first)
        // Match NotificationsView.presentMultiAccountAction's captured row.
        let first = await feed.performPickerAction(.favourite, on: captured, scope: .everything)
        try #require(first && model.notifications.first?.interactiveStatus?.favourited == true)
        let second = await feed.performPickerAction(.favourite, on: captured, scope: .everything)
        #expect(second)
        #expect(model.notifications.first?.interactiveStatus?.favourited == false)
        await disk.flushPendingWrites()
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
        quoteApproval: Status.QuoteApproval? = nil,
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
            quoteApproval: quoteApproval,
            visibility: visibility,
            uri: url?.absoluteString ?? "https://\(host)/statuses/\(id)",
            url: url ?? URL(string: "https://\(host)/@charlie/\(id)")
        )
    }
    private func makeClient(
        host: String,
        maxCharacters: Int = 500,
        maxMedia: Int = 4
    ) -> MockMastodonAPI {
        let api = MockMastodonAPI()
        api.instanceMetadataCacheKey = "https://\(host)"
        api.fetchInstanceV2Handler = {
            MastodonInstanceV2(
                domain: host,
                title: host,
                description: nil,
                thumbnail: nil,
                contact: nil,
                registrations: nil,
                rules: nil,
                languages: nil,
                configuration: InstanceConfiguration(
                    statuses: .init(maxCharacters: maxCharacters, maxMediaAttachments: maxMedia)
                )
            )
        }
        return api
    }

    private func makeIsolatedMetadataStore() -> InstanceMetadataStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("compose-account-meta-\(UUID().uuidString)", isDirectory: true)
        return InstanceMetadataStore(cacheDirectory: dir)
    }

}

extension AccountIsolationRegressionTests {
    @Test func activationFailureDoesNotDiscardTypedWork() throws {
        let name = "isolation-\(UUID().uuidString)"
        let defaults = try #require(RejectDraftWrites(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let coordinator = ComposeSessionCoordinator()
        coordinator.configure(dismissOverlyingRootSheet: { $0() }) { request in
            ComposeLiveSession(context: request.wrapper.context, apiClient: makeClient(host: "a.example"),
                currentUserID: "11", accountSwitching: switching(nil), draftStore: ComposeDraftStore(userDefaults: defaults))
        }
        coordinator.open(.init(wrapper: ComposeContextWrapper(context: .newPost), preferredMode: .inlineDock))
        let session = try #require(coordinator.activeSession)
        session.viewModel.content = "Still editing"
        var cancelled = false
        coordinator.confirmBeforeAccountChange(onCancel: { cancelled = true }) { Issue.record("Switched despite save failure") }
        #expect(cancelled)
        #expect(coordinator.activeSession?.id == session.id)
        #expect(!session.isTornDown && session.viewModel.content == "Still editing")
        coordinator.closeActiveSession(discardDraft: true)
    }

    @Test func preselectionIsSynchronousAndLocksTargetBeforeResolution() throws {
        let beta = makeClient(host: "b.example")
        let coordinator = ComposeSessionCoordinator()
        coordinator.configure(dismissOverlyingRootSheet: { $0() }) { request in
            ComposeLiveSession(context: request.wrapper.context, apiClient: makeClient(host: "a.example"),
                currentUserID: "11", accountSwitching: switching(beta))
        }
        coordinator.open(.init(wrapper: ComposeContextWrapper(context: .reply(to: post)),
                               preferredMode: .inlineDock, initialPostingSessionID: "B"))
        let vm = try #require(coordinator.activeSession?.viewModel)
        #expect(vm.postingSessionID == "B")
        vm.content += "Early input"
        #expect(vm.publishReplyToID == nil)
        #expect(vm.publishBlocker == .resolvingRemoteTarget)
        coordinator.closeActiveSession(discardDraft: true)
    }

    @Test func replyAudienceCannotBeBypassedWithModelMutation() async throws {
        let direct = makeStatus(id: "200", host: "a.example", visibility: "direct", favourited: false, reblogged: false)
        let alpha = makeClient(host: "a.example")
        let vm = ComposeViewModel(context: .reply(to: direct), apiClient: alpha, currentUserID: "11")
        vm.content += "Private"
        vm.visibility = .public
        #expect(!vm.canPublish)
        _ = try? await vm.publish()
        #expect(alpha.publishIdempotencyKeys.isEmpty)
        let draft = vm.makeDraft(category: .manual)
        let restored = ComposeViewModel(context: .newPost, apiClient: alpha, currentUserID: "11", initialDraft: draft)
        #expect(restored.visibility == .direct)
    }

    @Test func directStatusIsNeverAQuoteTarget() async {
        let direct = makeStatus(id: "200", host: "a.example", visibility: "direct", favourited: false, reblogged: false)
        let client = makeClient(host: "a.example")
        let vm = ComposeViewModel(context: .quote(original: direct), apiClient: client)
        vm.content = "Blocked quote"
        #expect(vm.publishBlocker == .remoteQuoteDisallowed)
        _ = try? await vm.publish()
        #expect(client.publishIdempotencyKeys.isEmpty)
    }

    @Test func quoteRequiresPermissionAndSurvivesFailedDraftResolution() async throws {
        let beta = makeClient(host: "b.example")
        let denied = makeStatus(id: "100", host: "a.example", quoteApproval: .init(currentUser: "unknown"),
                                favourited: false, reblogged: false)
        #expect(!QuoteButtonInfo.forStatus(denied, currentUserID: "11").isEnabled)
        let vm = model(.quote(original: post), beta: beta)
        vm.content = "Keep my quote"
        beta.searchHandler = { _,_,_,_,_ in SearchResults(accounts: [], statuses: [], hashtags: []) }
        _ = await vm.switchPostingAccount(to: "B")
        await vm.waitForRemoteTargetResolution()
        let draft = vm.makeDraft(category: .auto)
        #expect(draft.target.quotingID == nil && draft.target.referenceStatus?.id == "100")
        let restored = model(.newPost, beta: beta)
        _ = await restored.restoreDraft(draft)
        await restored.waitForRemoteTargetResolution()
        #expect(!restored.canPublish && restored.publishQuotingID == nil)
        #expect(restored.makeDraft(category: .auto).target.kind == .quote)
        let match = remote
        beta.searchHandler = { _,_,_,_,_ in SearchResults(accounts: [], statuses: [match], hashtags: []) }
        restored.retryRemoteTargetResolution()
        await restored.waitForRemoteTargetResolution()
        #expect(restored.canPublish && restored.publishQuotingID == "900")
        _ = await restored.restoreDraft(model(.newPost, beta: beta).makeDraft(category: .manual))
        #expect(!restored.isQuoteTargetActive && restored.publishQuotingID == nil)
    }

    @Test func wrongSessionOrResponseCannotCommitPush() async throws {
        let beta = makeClient(host: "b.example")
        let match = remote
        let other = post
        var writes = 0
        var changes = 0
        let bus = FeedCoordinator(sessionID: "B")
        let subscription = bus.updates.sink { _ in changes += 1 }
        defer { subscription.cancel() }
        beta.favouriteStatusHandler = { _ in writes += 1; return other }
        let executor = PushQuickActionExecutor(
            loadSession: { _ in PushQuickActionSession(sessionID: "B", accountHandle: nil, client: beta) },
            resolveStatusURL: { _,_ in match }, activeFeedCoordinator: bus,
            postFailureNotification: { _,_,_,_ in })
        for id in ["A", "B"] {
            let payload = PushNotificationPayload(userInfo: ["x": id, "status_url": "https://a.example/@charlie/100"])
            _ = await executor.execute(.favourite, payload: payload)
        }
        #expect(writes == 1)
        #expect(changes == 0)
    }

    @Test func slowCacheDoesNotReportAnAcceptedActionAsFailed() async {
        let beta = makeClient(host: "b.example")
        let match = remote
        beta.favouriteStatusHandler = { _ in match.updating(favourited: true) }
        var failures = 0
        let executor = PushQuickActionExecutor(
            loadSession: { _ in PushQuickActionSession(sessionID: "B", accountHandle: nil, client: beta) },
            resolveStatusURL: { _,_ in match }, activeFeedCoordinator: FeedCoordinator(sessionID: "B"),
            flushTimelineCache: { try? await Task.sleep(for: .seconds(10)) },
            postFailureNotification: { _,_,_,_ in failures += 1 }, deadline: .seconds(1))
        let payload = PushNotificationPayload(userInfo: ["x": "B", "status_url": "https://a.example/@charlie/100"])
        #expect(await executor.execute(.favourite, payload: payload) == .succeeded(statusID: "900", alreadyActed: false))
        #expect(failures == 0)
    }

    @Test func inFlightDockPublishNeverUsesNextAccountsCredentials() async throws {
        let name = "review-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        let store = ComposeDraftStore(userDefaults: UserDefaults(suiteName: name)!)
        let state = AppState()
        state.authToken = "fixture-A"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ComposeAccountWire.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let client = MastodonClient(baseURL: URL(string: "https://a.invalid")!,
            session: transport, authInterceptor: AuthInterceptor(tokenProvider: state))
        let coordinator = ComposeSessionCoordinator()
        coordinator.configure(dismissOverlyingRootSheet: { $0() }) { request in
            ComposeLiveSession(context: request.wrapper.context, apiClient: client,
                currentUserID: "11", accountSwitching: switching(nil), draftStore: store)
        }
        coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .newPost),
                                               preferredMode: .inlineDock))
        let vm = try #require(coordinator.activeSession?.viewModel)
        vm.content = "A post with ALT text"
        vm.mediaAttachments = [MediaAttachment(id: "1", url: URL(string: "https://a.invalid/image.png")!,
            previewURL: nil, type: "image", description: "ALT", focus: nil, uploadState: .uploaded)]
        var mediaSentAsA = false
        var switchedDuringPublish = false
        var postSentToAAsA = false
        ComposeAccountWire.observe = { request in
            if request.url?.path.contains("/media/") == true {
                mediaSentAsA = request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-A"
                coordinator.confirmBeforeAccountChange {
                    switchedDuringPublish = vm.isPublishing
                }
                // Simulate a second scene changing the root even if this scene blocks switching.
                state.authToken = "fixture-B"
            } else if request.httpMethod == "POST" {
                postSentToAAsA = request.url?.host == "a.invalid"
                    && request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-A"
            }
        }
        defer { ComposeAccountWire.observe = nil }
        // The interceptor intentionally cancels the statuses POST before it can leave the device.
        _ = try? await vm.publish()
        try #require(mediaSentAsA)
        #expect(!switchedDuringPublish)
        #expect(postSentToAAsA)
    }

    @Test func unavailablePreselectedAuthorDoesNotLeaveAPublishableFallback() async throws {
        let (attempts, signalled) = AsyncStream<Void>.makeStream()
        let accounts = ComposeAccountSwitching(accounts: [a, b].map(ComposePostingAccount.init(session:)),
            globalSessionID: "A", makeClient: { _ in signalled.yield(()); return nil },
            onAccountMetadataRefreshed: nil)
        let coordinator = ComposeSessionCoordinator()
        coordinator.configure(dismissOverlyingRootSheet: { $0() }) { request in
            ComposeLiveSession(context: request.wrapper.context,
                apiClient: makeClient(host: "a.example"), currentUserID: "11", accountSwitching: accounts)
        }
        coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .reply(to: post)),
            preferredMode: .inlineDock, initialPostingSessionID: "B"))
        for await _ in attempts { break }
        guard let vm = coordinator.activeSession?.viewModel else { return }
        vm.content += "This reply is for B"
        #expect(vm.postingSessionID == "B" || !vm.canPublish)
        coordinator.closeActiveSession(discardDraft: true)
    }
}

private final class RejectDraftWrites: UserDefaults, @unchecked Sendable {
    override func set(_ value: Any?, forKey defaultName: String) {}
}

/// Synthetic endpoints only. Intercepts every request before a network connection.
private final class ComposeAccountWire: URLProtocol, @unchecked Sendable {
    @MainActor static var observe: ((URLRequest) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Task { @MainActor [self] in
            Self.observe?(request)
            guard request.url?.path.contains("/media/") == true else {
                client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            let data = Data(#"{"id":"1","type":"image","url":"https://a.invalid/image.png","description":"ALT"}"#.utf8)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
