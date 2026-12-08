import Foundation
import Testing
@testable import moro

@Suite(.serialized) @MainActor
struct ServerFilterBehaviorTests {
    // MARK: - Helpers

    private func makeAccount(id: String = "acct-1") -> Account {
        Account(
            id: id,
            username: "user_\(id)",
            acct: "user_\(id)@example.social",
            displayName: "User \(id)",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 10,
            followingCount: 5,
            statusesCount: 20
        )
    }

    private func makeStatus(
        id: String,
        inReplyToID: String? = nil,
        reblog: Status? = nil,
        filtered: [Status.FilterResult]? = nil,
        pinned: Bool? = nil
    ) -> Status {
        Status(
            id: id,
            content: "<p>Status \(id)</p>",
            createdAt: Date(timeIntervalSince1970: 1_760_000_000),
            account: makeAccount(),
            mediaAttachments: [],
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            reblog: reblog.map(Indirect.init),
            inReplyToID: inReplyToID,
            filtered: filtered,
            pinned: pinned
        )
    }

    private func makeFilterResult(
        id: String = "f-1",
        title: String,
        contexts: [ServerFilter.Context] = [.home],
        action: ServerFilter.Action,
        expiresAt: Date? = nil
    ) -> Status.FilterResult {
        Status.FilterResult(
            filter: .init(
                id: id,
                title: title,
                context: contexts,
                expiresAt: expiresAt,
                filterAction: action
            )
        )
    }

    // MARK: - Model & Decoding

    @Test func serverFilterActionIncludesBlurAndLocalizedCopy() {
        #expect(ServerFilter.Action.configurableCases == [.warn, .blur, .hide])
        for action in ServerFilter.Action.configurableCases {
            #expect(!action.localizedTitle.isEmpty)
            #expect(!action.localizedDescription.isEmpty)
            #expect(!action.localizedTitle.hasPrefix("serverFilter."))
            #expect(!action.localizedDescription.hasPrefix("serverFilter."))
        }
    }

    @Test func filterResultDecodesV2FieldsAndRoundTripsDates() throws {
        let json = Data(#"""
        {
          "filter": {
            "id": "42",
            "title": "Media spoilers",
            "context": ["home", "public"],
            "expires_at": "2099-05-01T12:30:00.000Z",
            "filter_action": "blur"
          },
          "keyword_matches": ["spoiler"],
          "status_matches": []
        }
        """#.utf8)

        let decoded = try JSONDecoder().decode(Status.FilterResult.self, from: json)
        #expect(decoded.filter?.id == "42")
        #expect(decoded.filter?.title == "Media spoilers")
        #expect(decoded.filter?.context == [.home, .public])
        #expect(decoded.filter?.filterAction == .blur)
        #expect(decoded.filter?.expiresAt != nil)
        #expect(decoded.effectiveAction == .blur)

        // Default JSONEncoder writes Date as Double; FilterResult.Filter must still decode it cleanly.
        let defaultEncoded = try JSONEncoder().encode(decoded)
        let defaultRoundTripped = try JSONDecoder().decode(Status.FilterResult.self, from: defaultEncoded)
        #expect(defaultRoundTripped.filter?.expiresAt == decoded.filter?.expiresAt)
        #expect(defaultRoundTripped.filter?.filterAction == .blur)

        // ISO8601 strategy (used by TimelineCache / NotificationSnapshotStore) must also round-trip.
        let isoEncoder = JSONEncoder()
        isoEncoder.dateEncodingStrategy = .iso8601
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        let isoEncoded = try isoEncoder.encode(decoded)
        let isoRoundTripped = try isoDecoder.decode(Status.FilterResult.self, from: isoEncoded)
        #expect(isoRoundTripped.filter?.expiresAt == decoded.filter?.expiresAt)
        #expect(isoRoundTripped.filter?.filterAction == .blur)
    }

    @Test func filterActionsRespectPrecedenceContextAndExpiry() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let future = now.addingTimeInterval(3_600)
        let past = now.addingTimeInterval(-60)

        let blurStatus = makeStatus(
            id: "blur",
            filtered: [makeFilterResult(title: "Sensitive art", contexts: [.home], action: .blur, expiresAt: future)]
        )
        #expect(blurStatus.effectiveFilterAction(in: .home, now: now) == .blur)
        #expect(!blurStatus.shouldHideByFilter(in: .home, now: now))
        #expect(!blurStatus.hasFilterWarning(in: .home, now: now))
        #expect(blurStatus.hasFilterMediaBlur(in: .home, now: now))
        #expect(blurStatus.filterMediaWarningText(in: .home, now: now) == MoroL10n.SensitiveMedia.filteredByRule("Sensitive art"))
        // Context mismatch deactivates the rule.
        #expect(blurStatus.effectiveFilterAction(in: .public, now: now) == nil)
        #expect(!blurStatus.hasFilterMediaBlur(in: .public, now: now))

        // Strictest precedence: warn beats blur, hide beats warn.
        let warnOverBlur = makeStatus(
            id: "warn-blur",
            filtered: [
                makeFilterResult(id: "1", title: "Blur rule", contexts: [.home], action: .blur),
                makeFilterResult(id: "2", title: "Warn rule", contexts: [.home], action: .warn),
            ]
        )
        #expect(warnOverBlur.effectiveFilterAction(in: .home, now: now) == .warn)
        #expect(warnOverBlur.hasFilterWarning(in: .home, now: now))
        #expect(warnOverBlur.filterWarningBannerText(in: .home, now: now) == MoroL10n.SensitiveMedia.filteredByRule("Warn rule"))
        #expect(!warnOverBlur.hasFilterMediaBlur(in: .home, now: now))

        let hideOverWarn = makeStatus(
            id: "hide-warn",
            filtered: [
                makeFilterResult(id: "1", title: "Warn rule", contexts: [.home], action: .warn),
                makeFilterResult(id: "2", title: "Hide rule", contexts: [.home], action: .hide),
            ]
        )
        #expect(hideOverWarn.effectiveFilterAction(in: .home, now: now) == .hide)
        #expect(hideOverWarn.shouldHideByFilter(in: .home, now: now))
        #expect(hideOverWarn.hasFilterWarning(in: .home, now: now))
        #expect(!hideOverWarn.hasFilterMediaBlur(in: .home, now: now))

        // Expired hide rule does not apply, allowing active blur rule to take effect.
        let expiredHide = makeStatus(
            id: "expired-hide",
            filtered: [
                makeFilterResult(id: "1", title: "Expired hide", contexts: [.home], action: .hide, expiresAt: past),
                makeFilterResult(id: "2", title: "Active blur", contexts: [.home], action: .blur, expiresAt: future),
            ]
        )
        #expect(expiredHide.effectiveFilterAction(in: .home, now: now) == .blur)
        #expect(!expiredHide.shouldHideByFilter(in: .home, now: now))
        #expect(expiredHide.filterMediaWarningText(in: .home, now: now) == MoroL10n.SensitiveMedia.filteredByRule("Active blur"))
    }

    @Test func reblogCombinesOuterAndInnerFilterResults() {
        let inner = makeStatus(
            id: "inner",
            filtered: [makeFilterResult(id: "inner-blur", title: "Inner blur", contexts: [.home], action: .blur)]
        )
        let outer = makeStatus(
            id: "outer",
            reblog: inner,
            filtered: [makeFilterResult(id: "outer-warn", title: "Outer warn", contexts: [.home], action: .warn)]
        )

        #expect(outer.effectiveFilterResults.count == 2)
        #expect(outer.effectiveFilterAction(in: .home) == .warn)
        #expect(outer.hasFilterWarning(in: .home))
        #expect(outer.filterWarningBannerText(in: .home) == MoroL10n.SensitiveMedia.filteredByRule("Outer warn"))
    }

    @Test func interactionUpdatePreservesFilteredWhenOmittedByServer() {
        let original = makeStatus(
            id: "s1",
            filtered: [makeFilterResult(title: "Keep me", contexts: [.home], action: .blur)]
        )
        let favouriteResponse = makeStatus(id: "s1", filtered: nil)
        let merged = original.incorporatingDisplayStatusUpdate(favouriteResponse)

        #expect(merged.hasFilterMediaBlur(in: .home))
        #expect(merged.filterMediaWarningText(in: .home) == MoroL10n.SensitiveMedia.filteredByRule("Keep me"))

        let explicitClear = makeStatus(id: "s1", filtered: [])
        let cleared = original.incorporatingDisplayStatusUpdate(explicitClear)
        #expect(!cleared.hasFilterMediaBlur(in: .home))
    }

    // MARK: - Feed & ViewModel Suppression

    @Test func timelineSuppressesHideRulesWhilePreservingPaginationCursorAndContext() async {
        let api = MockMastodonAPI()
        let timelineCache = TimelineCache(maxCachedStatuses: 100)
        let clientID = "filter-timeline-\(UUID().uuidString)"

        let hiddenHome = makeStatus(
            id: "300",
            filtered: [makeFilterResult(title: "Hide home", contexts: [.home], action: .hide)]
        )
        let hiddenPublicOnly = makeStatus(
            id: "250",
            filtered: [makeFilterResult(title: "Hide public", contexts: [.public], action: .hide)]
        )
        let blurHome = makeStatus(
            id: "200",
            filtered: [makeFilterResult(title: "Blur media", contexts: [.home], action: .blur)]
        )
        let hiddenOlder = makeStatus(
            id: "100",
            filtered: [makeFilterResult(title: "Hide older", contexts: [.home], action: .hide)]
        )

        var requestedMaxIDs: [String?] = []
        api.fetchHomeTimelineHandler = { maxID, _, _ in
            requestedMaxIDs.append(maxID)
            if maxID == nil {
                return [hiddenHome, hiddenPublicOnly, blurHome]
            }
            return [hiddenOlder]
        }

        let viewModel = TimelineViewModel(
            apiClient: api,
            timelineType: .home,
            timelineCache: timelineCache,
            cacheClientID: clientID,
            bootstrapConfig: TimelineViewModel.BootstrapConfig(
                initialLoadLimit: 3,
                refreshLoadLimit: 3,
                paginationLoadLimit: 1,
                initialRenderCap: 10,
                cacheHydrationSoftTimeoutNanoseconds: 50_000_000,
                deferredFillBatchSize: 10,
                deferredFillStepNanoseconds: 0,
                deferredFillInitialDelayNanoseconds: 0
            )
        )

        await viewModel.loadInitial()
        #expect(viewModel.statuses.map(\.id) == ["250", "200"])
        #expect(viewModel.hasMore)

        await viewModel.loadMore()
        #expect(requestedMaxIDs == [nil, "200"])
        #expect(viewModel.statuses.map(\.id) == ["250", "200"])
        #expect(viewModel.hasMore)

        // Live streaming hides matching .hide status immediately.
        let hiddenLive = makeStatus(
            id: "400",
            filtered: [makeFilterResult(title: "Live hide", contexts: [.home], action: .hide)]
        )
        viewModel.receiveLiveStatus(hiddenLive)
        viewModel.applyLiveUpdates()
        #expect(!viewModel.statuses.contains(where: { $0.id == "400" }))

        // Updating an existing status with a .hide rule removes it.
        let nowHidden = makeStatus(
            id: "200",
            filtered: [makeFilterResult(title: "Now hidden", contexts: [.home], action: .hide)]
        )
        viewModel.updateStatus(nowHidden)
        #expect(viewModel.statuses.map(\.id) == ["250"])
    }

    @Test func timelineGapFillDoesNotExhaustWhenRawPageWasCompletelyHidden() {
        let initial = [makeStatus(id: "500"), makeStatus(id: "100")]
        let gapID = UUID()
        let gap = TimelineGap(
            id: gapID,
            afterID: "500",
            beforeID: "100",
            maxID: "499",
            sinceID: "100",
            targetHeadID: "500",
            sequence: 1
        )
        var metadata = TimelineLiveMetadata(checkpointID: "500", fetchedHeadID: "500")
        metadata.gaps = [gap]
        var live = TimelineLiveUpdates(statuses: initial, metadata: metadata)

        let completelyFilteredPage = TimelinePage(
            statuses: [],
            isPartial: false,
            nextMaxID: "250",
            rawCount: 10
        )
        let progressed = live.fillGap(gapID, page: completelyFilteredPage, currentAccountID: nil)

        #expect(progressed)
        #expect(live.metadata.gaps.count == 1)
        #expect(live.metadata.gaps.first?.maxID == "250")
    }

    @Test func threadContextHidesThreadFilteredAncestorsAndDescendantsOnly() {
        let hiddenAncestor = makeStatus(
            id: "a1",
            filtered: [makeFilterResult(title: "Hide thread", contexts: [.thread], action: .hide)]
        )
        let visibleAncestor = makeStatus(
            id: "a2",
            inReplyToID: "a1",
            filtered: [makeFilterResult(title: "Warn thread", contexts: [.thread], action: .warn)]
        )
        let focused = makeStatus(id: "f1", inReplyToID: "a2")
        let hiddenReply = makeStatus(
            id: "d1",
            inReplyToID: "f1",
            filtered: [makeFilterResult(title: "Hide reply", contexts: [.thread], action: .hide)]
        )
        let homeOnlyHideReply = makeStatus(
            id: "d2",
            inReplyToID: "f1",
            filtered: [makeFilterResult(title: "Home hide", contexts: [.home], action: .hide)]
        )
        let blurReply = makeStatus(
            id: "d3",
            inReplyToID: "f1",
            filtered: [makeFilterResult(title: "Blur reply", contexts: [.thread], action: .blur)]
        )

        let model = ThreadedConversationModel(
            focusedStatus: focused,
            context: StatusContext(
                ancestors: [hiddenAncestor, visibleAncestor],
                descendants: [hiddenReply, homeOnlyHideReply, blurReply]
            )
        )

        let ids = model.threadItems.map(\.status.id)
        #expect(ids == ["a2", "f1", "d2", "d3"])
    }

    @Test func hashtagAndSearchAndNotificationsAndProfileSuppressHideRules() async {
        let api = MockMastodonAPI()

        let hiddenPublic = makeStatus(
            id: "pub-hide",
            filtered: [makeFilterResult(title: "Public hide", contexts: [.public], action: .hide)]
        )
        let blurPublic = makeStatus(
            id: "pub-blur",
            filtered: [makeFilterResult(title: "Public blur", contexts: [.public], action: .blur)]
        )
        api.fetchHashtagTimelineHandler = { _, _, _, _ in [hiddenPublic, blurPublic] }

        let hashtagVM = HashtagViewModel(apiClient: api, hashtag: "swift")
        await hashtagVM.loadInitial()
        #expect(hashtagVM.statuses.map(\.id) == ["pub-blur"])

        let hiddenNotificationStatus = makeStatus(
            id: "notif-hide",
            filtered: [makeFilterResult(title: "Notif hide", contexts: [.notifications], action: .hide)]
        )
        let warnNotificationStatus = makeStatus(
            id: "notif-warn",
            filtered: [makeFilterResult(title: "Notif warn", contexts: [.notifications], action: .warn)]
        )
        api.fetchNotificationsHandler = { _, _, _, _ in
            [
                NotificationItem(
                    id: "n1",
                    type: "mention",
                    createdAt: Date(),
                    account: self.makeAccount(id: "a1"),
                    status: hiddenNotificationStatus
                ),
                NotificationItem(
                    id: "n2",
                    type: "mention",
                    createdAt: Date(),
                    account: self.makeAccount(id: "a2"),
                    status: warnNotificationStatus
                ),
            ]
        }
        api.fetchRelationshipsHandler = { _ in [] }

        let notifStore = NotificationSnapshotStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("filter-notif-\(UUID().uuidString)")
        )
        let notifVM = NotificationsViewModel(
            apiClient: api,
            snapshotStore: notifStore,
            isOffline: { false }
        )
        _ = await notifVM.loadInitial()
        #expect(notifVM.notifications.compactMap { $0.status?.id } == ["notif-warn"])
        #expect(notifVM.filterInsight.hiddenByPolicyCount == 1)

        let hiddenAccountPost = makeStatus(
            id: "acct-hide",
            filtered: [makeFilterResult(title: "Account hide", contexts: [.account], action: .hide)]
        )
        let visibleAccountPost = makeStatus(id: "acct-ok")
        api.fetchAccountStatusesHandler = { _, _, _, _, _, _, _, pinned in
            pinned ? [hiddenAccountPost] : [hiddenAccountPost, visibleAccountPost]
        }
        api.fetchAccountHandler = { id in self.makeAccount(id: id) }
        api.fetchRelationshipsHandler = { _ in [] }

        let profileVM = ProfileViewModel(apiClient: api, accountID: "acct-1")
        await profileVM.loadInitial()
        #expect(profileVM.posts.map(\.id) == ["acct-ok"])
        #expect(profileVM.pinnedStatuses.isEmpty)

        api.searchHandler = { _, _, _, _, _ in
            SearchResults(accounts: [], statuses: [hiddenPublic, blurPublic], hashtags: [])
        }
        let searchVM = SearchViewModel(apiClient: api, initialQuery: "swift")
        searchVM.scope = .statuses
        searchVM.submitSearch()
        for _ in 0..<40 where searchVM.isLoading || searchVM.results.statuses.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(searchVM.results.statuses.map(\.id) == ["pub-blur"])
    }

    @Test func keywordMutationEncodesMastodonV2Attributes() throws {
        let createData = try JSONEncoder().encode(
            ServerFilter.KeywordMutation.create(keyword: "ads", wholeWord: false)
        )
        let createObj = try #require(
            try JSONSerialization.jsonObject(with: createData) as? [String: Any]
        )
        #expect(createObj["id"] == nil)
        #expect(createObj["keyword"] as? String == "ads")
        #expect(createObj["whole_word"] as? Bool == false)
        #expect(createObj["_destroy"] == nil)

        let updateData = try JSONEncoder().encode(
            ServerFilter.KeywordMutation.update(id: "kw-1", keyword: "promo", wholeWord: true)
        )
        let updateObj = try #require(
            try JSONSerialization.jsonObject(with: updateData) as? [String: Any]
        )
        #expect(updateObj["id"] as? String == "kw-1")
        #expect(updateObj["keyword"] as? String == "promo")
        #expect(updateObj["whole_word"] as? Bool == true)
        #expect(updateObj["_destroy"] == nil)

        let deleteData = try JSONEncoder().encode(
            ServerFilter.KeywordMutation.delete(id: "kw-2")
        )
        let deleteObj = try #require(
            try JSONSerialization.jsonObject(with: deleteData) as? [String: Any]
        )
        #expect(deleteObj["id"] as? String == "kw-2")
        #expect(deleteObj["_destroy"] as? Bool == true)
        #expect(deleteObj["keyword"] == nil)
        #expect(deleteObj["whole_word"] == nil)
    }

    @Test func filterEditorDraftEnforcesMinimumOneKeywordAndBuildsMinimalMutations() {
        var draft = FilterEditorDraft.new
        #expect(draft.keywords.count == 1)
        #expect(!draft.canRemoveKeyword)
        #expect(!draft.canSave)

        // Removing the only remaining row must be ignored.
        let firstID = draft.keywords[0].id
        draft.removeKeyword(id: firstID)
        #expect(draft.keywords.count == 1)

        draft.title = "Ads Filter"
        #expect(!draft.canSave) // Still needs at least one non-empty keyword.

        draft.keywords[0].keyword = "  ad  "
        draft.keywords[0].wholeWord = true
        #expect(draft.canSave)

        let secondID = draft.addKeyword()
        draft.keywords[1].keyword = "promo"
        draft.keywords[1].wholeWord = false
        let blankID = draft.addKeyword()
        draft.keywords[2].keyword = "   "
        #expect(draft.canRemoveKeyword)
        #expect(draft.keywordMutations() == [
            .create(keyword: "ad", wholeWord: true),
            .create(keyword: "promo", wholeWord: false),
        ])

        // Removing extra rows back down to 1 disables deletion again.
        draft.removeKeyword(id: blankID)
        draft.removeKeyword(id: secondID)
        #expect(draft.keywords.count == 1)
        #expect(!draft.canRemoveKeyword)

        // Editing an existing filter computes minimal diff (update, create, delete).
        let existingFilter = ServerFilter(
            id: "f-10",
            title: "Spam",
            context: [.home],
            filterAction: .warn,
            keywords: [
                ServerFilter.Keyword(id: "k1", keyword: "keep", wholeWord: true),
                ServerFilter.Keyword(id: "k2", keyword: "edit-me", wholeWord: true),
                ServerFilter.Keyword(id: "k3", keyword: "remove-me", wholeWord: false),
            ]
        )
        var editDraft = FilterEditorDraft.from(existingFilter)
        #expect(editDraft.keywords.count == 3)
        #expect(editDraft.keywordMutations().isEmpty)

        // Update k2, delete k3, add new keyword.
        editDraft.keywords[1].keyword = "edited"
        editDraft.keywords[1].wholeWord = false
        let thirdRowID = editDraft.keywords[2].id
        editDraft.removeKeyword(id: thirdRowID)
        _ = editDraft.addKeyword()
        editDraft.keywords[2].keyword = "brand-new"
        editDraft.keywords[2].wholeWord = true

        #expect(editDraft.keywordMutations() == [
            .update(id: "k2", keyword: "edited", wholeWord: false),
            .create(keyword: "brand-new", wholeWord: true),
            .delete(id: "k3"),
        ])

        // Clearing all keyword rows blocks saving so a filter can never have 0 keywords.
        for index in editDraft.keywords.indices {
            editDraft.keywords[index].keyword = "   "
        }
        #expect(!editDraft.canSave)

        // A server filter with 0 existing keywords still initializes 1 editable row.
        let emptyKeywordFilter = ServerFilter(
            id: "f-empty",
            title: "Empty",
            context: [.home],
            filterAction: .warn,
            keywords: []
        )
        let emptyDraft = FilterEditorDraft.from(emptyKeywordFilter)
        #expect(emptyDraft.keywords.count == 1)
        #expect(!emptyDraft.canRemoveKeyword)
        #expect(!emptyDraft.canSave)
    }

    @Test func filtersSettingsViewModelCreatesAndUpdatesMultiKeywordFilters() async {
        let api = MockMastodonAPI()
        var capturedAction: ServerFilter.Action?
        var capturedMutations: [ServerFilter.KeywordMutation] = []

        api.createFilterHandler = { title, keywords, contexts, action in
            capturedAction = action
            capturedMutations = keywords
            return ServerFilter(
                id: "new-1",
                title: title,
                context: contexts,
                filterAction: action,
                keywords: keywords.enumerated().compactMap { index, mutation in
                    guard let word = mutation.keyword else { return nil }
                    return ServerFilter.Keyword(
                        id: "kw-\(index + 1)",
                        keyword: word,
                        wholeWord: mutation.wholeWord ?? true
                    )
                }
            )
        }
        api.updateFilterHandler = { id, title, contexts, action, keywords in
            capturedAction = action
            capturedMutations = keywords
            return ServerFilter(
                id: id,
                title: title,
                context: contexts,
                filterAction: action,
                keywords: [
                    ServerFilter.Keyword(id: "kw-1", keyword: "spoiler", wholeWord: true),
                    ServerFilter.Keyword(id: "kw-3", keyword: "promo", wholeWord: false),
                ]
            )
        }

        let viewModel = FiltersSettingsViewModel(apiClient: api)
        let created = await viewModel.createFilter(
            title: "Blur media",
            keywords: [
                .create(keyword: "spoiler", wholeWord: true),
                .create(keyword: "leak", wholeWord: false),
            ],
            contexts: [.home, .public],
            action: .blur
        )
        #expect(created)
        #expect(capturedAction == .blur)
        #expect(capturedMutations == [
            .create(keyword: "spoiler", wholeWord: true),
            .create(keyword: "leak", wholeWord: false),
        ])
        #expect(viewModel.filters.first?.keywords.map(\.keyword) == ["spoiler", "leak"])

        let updated = await viewModel.updateFilter(
            id: "new-1",
            title: "Hide completely",
            contexts: [.home],
            action: .hide,
            keywords: [
                .delete(id: "kw-2"),
                .create(keyword: "promo", wholeWord: false),
            ]
        )
        #expect(updated)
        #expect(capturedAction == .hide)
        #expect(capturedMutations == [
            .delete(id: "kw-2"),
            .create(keyword: "promo", wholeWord: false),
        ])
        #expect(viewModel.filters.first?.filterAction == .hide)
        #expect(viewModel.filters.first?.keywords.map(\.keyword) == ["spoiler", "promo"])
    }
}
