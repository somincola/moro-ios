import Combine
import Foundation
import Testing
import UIKit
@testable import moro

@MainActor
struct ComposeAccountSwitchingTests {
    @Test func switchingIsAllowedForNewPostReplyAndQuoteButNotEdit() throws {
        let accountA = makeAccount(id: "1", username: "alpha", host: "alpha.example")
        let accountB = makeAccount(id: "2", username: "beta", host: "beta.example")
        let switching = makeSwitching(accounts: [
            ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
            ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
        ], globalSessionID: "sess-a", clients: [:])
        let status = try makeStatus(account: accountA)

        let newPost = ComposeViewModel(context: .newPost, apiClient: MockMastodonAPI(), currentUserID: "1", accountSwitching: switching)
        #expect(newPost.canSwitchPostingAccount)

        let singleAccountSwitching = makeSwitching(accounts: [
            ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example")
        ], globalSessionID: "sess-a", clients: [:])
        let singleNewPost = ComposeViewModel(context: .newPost, apiClient: MockMastodonAPI(), currentUserID: "1", accountSwitching: singleAccountSwitching)
        #expect(!singleNewPost.canSwitchPostingAccount)

        let reply = ComposeViewModel(context: .reply(to: status), apiClient: MockMastodonAPI(), currentUserID: "1", accountSwitching: switching)
        let quote = ComposeViewModel(context: .quote(original: status), apiClient: MockMastodonAPI(), currentUserID: "1", accountSwitching: switching)
        let edit = ComposeViewModel(context: .edit(status: status), apiClient: MockMastodonAPI(), currentUserID: "1", accountSwitching: switching)
        #expect(reply.canSwitchPostingAccount)
        #expect(quote.canSwitchPostingAccount)
        #expect(!edit.canSwitchPostingAccount)
    }

    @Test func replyCrossInstanceSwitchResolvesTargetRewritesMentionsAndPreservesBody() async throws {
        let accountA = makeAccount(id: "1", username: "alice", host: "alpha.example")
        let accountB = makeAccount(id: "2", username: "bob", host: "beta.example")
        let charlieLocal = Account(
            id: "10",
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
            url: "https://alpha.example/@charlie"
        )
        let mentionDave = Status.Mention(
            id: "20",
            username: "dave",
            url: URL(string: "https://delta.example/@dave")!,
            acct: "dave@delta.example"
        )
        let mentionBob = Status.Mention(
            id: "21",
            username: "bob",
            url: URL(string: "https://beta.example/@bob")!,
            acct: "bob@beta.example"
        )
        let alphaStatus = Status(
            id: "alpha-status-10",
            content: "<p>Original thread</p>",
            createdAt: Date(),
            account: charlieLocal,
            mediaAttachments: [],
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            visibility: "public",
            uri: "https://alpha.example/statuses/10",
            url: URL(string: "https://alpha.example/@charlie/10"),
            mentions: [mentionDave, mentionBob]
        )
        let resolvedOnBeta = Status(
            id: "beta-resolved-99",
            content: "<p>Original thread</p>",
            createdAt: Date(),
            account: charlieLocal,
            mediaAttachments: [],
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            visibility: "public",
            uri: "https://alpha.example/statuses/10",
            url: URL(string: "https://alpha.example/@charlie/10")
        )

        let apiA = makeClient(host: "alpha.example")
        let apiB = makeClient(host: "beta.example")
        apiB.searchHandler = { query, type, resolve, _, _ in
            #expect(query == "https://alpha.example/@charlie/10")
            #expect(type == .statuses)
            #expect(resolve == true)
            return SearchResults(accounts: [], statuses: [resolvedOnBeta], hashtags: [])
        }
        var publishedReplyIDOnB: String?
        var publishedTextOnB: String?
        apiB.publishStatusResultHandler = { text, _, _, inReplyToID, _, _, _, _, _, _ in
            publishedTextOnB = text
            publishedReplyIDOnB = inReplyToID
            return .posted(resolvedOnBeta)
        }

        let switching = makeSwitching(accounts: [
            ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
            ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
        ], globalSessionID: "sess-a", clients: ["sess-b": apiB])

        let model = ComposeViewModel(
            context: .reply(to: alphaStatus),
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: switching,
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore()
        )
        #expect(model.content == "@charlie @dave@delta.example @bob@beta.example ")
        model.content += "Great point!"

        // Switch to @bob@beta.example -> @charlie qualifies to @charlie@alpha.example, @bob excluded, body kept!
        _ = await model.switchPostingAccount(to: "sess-b")
        await model.waitForRemoteTargetResolution()
        #expect(model.content == "@charlie@alpha.example @dave@delta.example Great point!")
        #expect(model.remoteTargetResolutionState == .resolved(statusID: "beta-resolved-99"))
        #expect(model.publishBlocker == nil)

        _ = try await model.publish()
        #expect(publishedReplyIDOnB == "beta-resolved-99")
        #expect(publishedTextOnB == "@charlie@alpha.example @dave@delta.example Great point!")
    }

    @Test func replySwitchNeverWidensPrivateOrDirectVisibilityAndReadsReblogCanonicalStatus() async {
        let accountA = makeAccount(id: "1", username: "alice", host: "alpha.example", privacy: "public")
        let accountB = makeAccount(id: "2", username: "bob", host: "beta.example", privacy: "public")
        let author = makeAccount(id: "30", username: "carol", host: "alpha.example")

        let innerPrivateStatus = Status(
            id: "inner-private",
            content: "<p>Private note</p>",
            createdAt: Date(),
            account: author,
            mediaAttachments: [],
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            spoilerText: "Sensitive CW",
            visibility: "private",
            uri: "https://alpha.example/statuses/inner-private",
            url: URL(string: "https://alpha.example/@carol/inner-private")
        )
        let reblogWrapper = Status(
            id: "wrapper-public",
            content: "",
            createdAt: Date(),
            account: accountA,
            mediaAttachments: [],
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            reblog: Indirect(innerPrivateStatus),
            visibility: "public"
        )

        let apiA = makeClient(host: "alpha.example")
        let apiB = makeClient(host: "beta.example")
        apiB.searchHandler = { _, _, _, _, _ in
            SearchResults(accounts: [], statuses: [innerPrivateStatus], hashtags: [])
        }

        let switching = makeSwitching(accounts: [
            ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
            ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
        ], globalSessionID: "sess-a", clients: ["sess-b": apiB])

        let model = ComposeViewModel(
            context: .reply(to: reblogWrapper),
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: switching,
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore()
        )
        #expect(model.isContentWarningActive == true)
        #expect(model.contentWarning == "Sensitive CW")
        #expect(model.visibility == .followers)

        // Switching to account B (whose default visibility is public) must NOT widen .followers to .public.
        _ = await model.switchPostingAccount(to: "sess-b")
        await model.waitForRemoteTargetResolution()
        #expect(model.visibility == .followers)
    }

    @Test func replyTargetResolutionFailureBlocksPublishAndQuoteApprovalDenialBlocksQuote() async {
        let accountA = makeAccount(id: "1", username: "alice", host: "alpha.example")
        let accountB = makeAccount(id: "2", username: "bob", host: "beta.example")
        let targetStatus = Status(
            id: "alpha-88",
            content: "<p>Hello</p>",
            createdAt: Date(),
            account: accountA,
            mediaAttachments: [],
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            visibility: "public",
            uri: "https://alpha.example/statuses/88",
            url: URL(string: "https://alpha.example/@alice/88")
        )

        let apiA = makeClient(host: "alpha.example")
        let apiB = makeClient(host: "beta.example")
        apiB.searchHandler = { _, _, _, _, _ in
            SearchResults(accounts: [], statuses: [], hashtags: [])
        }
        let switching = makeSwitching(accounts: [
            ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
            ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
        ], globalSessionID: "sess-a", clients: ["sess-b": apiB])

        let replyModel = ComposeViewModel(
            context: .reply(to: targetStatus),
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: switching,
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore()
        )
        replyModel.content += "Replying"
        _ = await replyModel.switchPostingAccount(to: "sess-b")
        await replyModel.waitForRemoteTargetResolution()
        #expect(replyModel.publishBlocker == .remoteTargetUnavailable)
        #expect(replyModel.publishReplyToID == nil)
        #expect(replyModel.publishDisabledReason != nil)

        // Switching back restores original ID immediately.
        await replyModel.switchBackToGlobalAccount()
        #expect(replyModel.publishBlocker == nil)
        #expect(replyModel.publishReplyToID == "alpha-88")

        // Quote mode where resolved status on Beta denies quoting.
        let deniedOnBeta = Status(
            id: "beta-88",
            content: "<p>Hello</p>",
            createdAt: Date(),
            account: accountA,
            mediaAttachments: [],
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            quoteApproval: Status.QuoteApproval(automatic: [], manual: [], currentUser: "denied"),
            visibility: "public",
            uri: "https://alpha.example/statuses/88",
            url: URL(string: "https://alpha.example/@alice/88")
        )
        apiB.searchHandler = { _, _, _, _, _ in
            SearchResults(accounts: [], statuses: [deniedOnBeta], hashtags: [])
        }
        let quoteModel = ComposeViewModel(
            context: .quote(original: targetStatus),
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: switching,
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore()
        )
        quoteModel.content = "Quoting this"
        _ = await quoteModel.switchPostingAccount(to: "sess-b")
        await quoteModel.waitForRemoteTargetResolution()
        #expect(quoteModel.publishBlocker == .remoteQuoteDisallowed)
        #expect(quoteModel.publishQuotingID == nil)
    }

    @Test func explicitAppDefaultLanguageTakesPriorityOverAlternateAccountServerDefault() async {
        await withIsolatedSettings { settings in
            let accountA = makeAccount(id: "1", username: "alpha", host: "alpha.example", language: "en")
            let accountB = makeAccount(id: "2", username: "beta", host: "beta.example", language: "ja")
            let apiA = makeClient(host: "alpha.example")
            let apiB = makeClient(host: "beta.example")
            let switching = makeSwitching(accounts: [
                ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
                ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
            ], globalSessionID: "sess-a", clients: ["sess-b": apiB])

            settings.defaultPostLanguage = "de"
            let model = ComposeViewModel(
                context: .newPost,
                apiClient: apiA,
                currentUserID: accountA.id,
                accountSwitching: switching,
                feedCoordinator: FeedCoordinator(),
                instanceMetadataStore: makeIsolatedMetadataStore(),
                settings: settings
            )
            _ = await model.switchPostingAccount(to: "sess-b")
            #expect(model.effectivePostLanguageCode == "de")

            settings.defaultPostLanguage = ""
            #expect(model.effectivePostLanguageCode == "ja")
        }
    }

    @Test func publishingWithAlternateAccountUsesTargetClientAndDoesNotPolluteGlobalFeed() async throws {
        let accountA = makeAccount(id: "1", username: "alpha", host: "alpha.example")
        let accountB = makeAccount(id: "2", username: "beta", host: "beta.example")
        let apiA = makeClient(host: "alpha.example")
        let apiB = makeClient(host: "beta.example")
        let statusA = try makeStatus(id: "status-a", account: accountA)
        let statusB = try makeStatus(id: "status-b", account: accountB)

        var publishedOnA = 0
        var publishedOnB = 0
        apiA.publishStatusResultHandler = { _, _, _, _, _, _, _, _, _, _ in
            publishedOnA += 1
            return .posted(statusA)
        }
        apiB.publishStatusResultHandler = { _, _, _, _, _, _, _, _, _, _ in
            publishedOnB += 1
            return .posted(statusB)
        }

        let feed = FeedCoordinator()
        var feedUpdates: [UpdatedElement] = []
        let sub = feed.updates.sink { feedUpdates.append($0) }
        defer { sub.cancel() }

        let model = ComposeViewModel(
            context: .newPost,
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: makeSwitching(
                accounts: [
                    ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
                    ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
                ],
                globalSessionID: "sess-a",
                clients: ["sess-b": apiB]
            ),
            feedCoordinator: feed,
            instanceMetadataStore: makeIsolatedMetadataStore()
        )

        let outcome = await model.switchPostingAccount(to: "sess-b")
        #expect(outcome == .switched(model.availablePostingAccounts[1]))
        #expect(model.isUsingAlternatePostingAccount)

        model.content = "Posted from alt"
        let result = try await model.publish()
        guard case .posted(let posted) = result else {
            Issue.record("Expected posted result")
            return
        }
        #expect(posted.id == "status-b")
        #expect(publishedOnA == 0)
        #expect(publishedOnB == 1)
        #expect(feedUpdates.isEmpty)
    }

    @Test func switchingAppliesTargetAccountDefaultsUnlessManuallyEditedAndResetsIdempotencyKey() async throws {
        try await withIsolatedSettings { settings in
            let accountA = makeAccount(id: "1", username: "alpha", host: "alpha.example", privacy: "public", language: "en")
            let accountB = makeAccount(id: "2", username: "beta", host: "beta.example", privacy: "private", language: "ja")
            let apiA = makeClient(host: "alpha.example")
            let apiB = makeClient(host: "beta.example")
            let statusB = try makeStatus(id: "status-b", account: accountB)
            apiA.publishStatusResultHandler = { _, _, _, _, _, _, _, _, _, _ in throw APIError.timeout }
            apiB.publishStatusResultHandler = { _, _, _, _, _, _, _, _, _, _ in .posted(statusB) }

            let model = ComposeViewModel(
                context: .newPost,
                apiClient: apiA,
                currentUserID: accountA.id,
                accountSwitching: makeSwitching(
                    accounts: [
                        ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
                        ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
                    ],
                    globalSessionID: "sess-a",
                    clients: ["sess-b": apiB]
                ),
                feedCoordinator: FeedCoordinator(),
                instanceMetadataStore: makeIsolatedMetadataStore(),
                settings: settings
            )
            model.content = "Hello world"
            _ = try? await model.publish()
            let keyOnA = try #require(apiA.publishIdempotencyKeys.last ?? nil)

            // Switching without manual edits adopts B's server defaults.
            _ = await model.switchPostingAccount(to: "sess-b")
            #expect(model.visibility == .followers)
            #expect(model.effectivePostLanguageCode == "ja")

            // Publishing on B must generate a fresh idempotency key rather than reusing A's.
            _ = try await model.publish()
            let keyOnB = try #require(apiB.publishIdempotencyKeys.last ?? nil)
            #expect(keyOnA != keyOnB)

            // Manual visibility and language selections survive subsequent switches.
            let model2 = ComposeViewModel(
                context: .newPost,
                apiClient: apiA,
                currentUserID: accountA.id,
                accountSwitching: makeSwitching(
                    accounts: [
                        ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
                        ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
                    ],
                    globalSessionID: "sess-a",
                    clients: ["sess-b": apiB]
                ),
                feedCoordinator: FeedCoordinator(),
                instanceMetadataStore: makeIsolatedMetadataStore(),
                settings: settings
            )
            model2.selectVisibility(.unlisted)
            model2.selectLanguageCode("fr")
            _ = await model2.switchPostingAccount(to: "sess-b")
            #expect(model2.visibility == .unlisted)
            #expect(model2.effectivePostLanguageCode == "fr")
        }
    }

    @Test func switchingUpdatesInstanceCharacterLimitWithoutTruncatingText() async {
        let accountA = makeAccount(id: "1", username: "alpha", host: "alpha.example")
        let accountB = makeAccount(id: "2", username: "beta", host: "beta.example")
        let apiA = makeClient(host: "alpha.example", maxCharacters: 2000, maxMedia: 6)
        let apiB = makeClient(host: "beta.example", maxCharacters: 500, maxMedia: 4)

        let model = ComposeViewModel(
            context: .newPost,
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: makeSwitching(
                accounts: [
                    ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
                    ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
                ],
                globalSessionID: "sess-a",
                clients: ["sess-b": apiB]
            ),
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore()
        )
        await model.loadInstanceLimits()
        model.content = String(repeating: "a", count: 650)
        #expect(model.maxCharacters == 2000)
        #expect(model.canPublish)

        _ = await model.switchPostingAccount(to: "sess-b")
        #expect(model.maxCharacters == 500)
        #expect(model.content.count == 650)
        #expect(model.publishBlocker == .characterLimitExceeded)
        #expect(!model.canPublish)
    }

    @Test func switchingReuploadsLocalMediaToTargetServerAndPreservesAltText() async throws {
        let accountA = makeAccount(id: "1", username: "alpha", host: "alpha.example")
        let accountB = makeAccount(id: "2", username: "beta", host: "beta.example")
        let apiA = makeClient(host: "alpha.example", maxMedia: 4)
        let apiB = makeClient(host: "beta.example", maxMedia: 4)

        var uploadsOnA = 0
        var uploadsOnB = 0
        var updatedAltOnB: [String: String?] = [:]
        var publishedMediaIDsOnB: [String]? = nil
        let statusB = try makeStatus(id: "status-b", account: accountB)

        apiA.uploadMediaHandler = { _, _, _ in
            uploadsOnA += 1
            return Status.Attachment(id: "a-\(uploadsOnA)", type: "image", url: URL(string: "https://alpha.example/m/\(uploadsOnA).jpg")!, previewURL: nil, description: nil)
        }
        apiB.uploadMediaHandler = { _, _, _ in
            uploadsOnB += 1
            return Status.Attachment(id: "b-\(uploadsOnB)", type: "image", url: URL(string: "https://beta.example/m/\(uploadsOnB).jpg")!, previewURL: nil, description: nil)
        }
        apiB.updateMediaHandler = { id, description, _ in
            updatedAltOnB[id] = description
            return Status.Attachment(id: id, type: "image", url: URL(string: "https://beta.example/m/\(id).jpg")!, previewURL: nil, description: description)
        }
        apiB.publishStatusResultHandler = { _, _, mediaIDs, _, _, _, _, _, _, _ in
            publishedMediaIDsOnB = mediaIDs
            return .posted(statusB)
        }

        let model = ComposeViewModel(
            context: .newPost,
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: makeSwitching(
                accounts: [
                    ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
                    ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
                ],
                globalSessionID: "sess-a",
                clients: ["sess-b": apiB]
            ),
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore()
        )
        defer { model.cleanupMediaStaging() }

        let imageData = makeTestJPEGData()
        #expect(await model.importPhotoData(imageData) == .uploaded)
        #expect(await model.importPhotoData(imageData) == .uploaded)
        #expect(uploadsOnA == 2)
        #expect(model.updateMediaAltText(id: "a-1", altText: "Sunset view"))

        let outcome = await model.switchPostingAccount(to: "sess-b")
        #expect(outcome == .switched(model.availablePostingAccounts[1]))
        await model.waitForPendingMediaReupload()

        #expect(uploadsOnB == 2)
        #expect(model.mediaAttachments.map(\.id) == ["b-1", "b-2"])
        #expect(model.mediaAttachments[0].description == "Sunset view")
        #expect(model.mediaAttachments[0].requiresMetadataSync)

        _ = try await model.publish()
        #expect(publishedMediaIDsOnB == ["b-1", "b-2"])
        #expect(updatedAltOnB["b-1"] == "Sunset view")
    }

    @Test func switchingToLowerMediaLimitRetainsAttachmentsBlocksUntilTrimmedThenUploads() async {
        let accountA = makeAccount(id: "1", username: "alpha", host: "alpha.example")
        let accountB = makeAccount(id: "2", username: "beta", host: "beta.example")
        let apiA = makeClient(host: "alpha.example", maxMedia: 6)
        let apiB = makeClient(host: "beta.example", maxMedia: 4)

        var uploadsOnA = 0
        var uploadsOnB = 0
        apiA.uploadMediaHandler = { _, _, _ in
            uploadsOnA += 1
            return Status.Attachment(id: "a-\(uploadsOnA)", type: "image", url: URL(string: "https://alpha.example/m/\(uploadsOnA).jpg")!, previewURL: nil, description: nil)
        }
        apiB.uploadMediaHandler = { _, _, _ in
            uploadsOnB += 1
            return Status.Attachment(id: "b-\(uploadsOnB)", type: "image", url: URL(string: "https://beta.example/m/\(uploadsOnB).jpg")!, previewURL: nil, description: nil)
        }

        let model = ComposeViewModel(
            context: .newPost,
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: makeSwitching(
                accounts: [
                    ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
                    ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
                ],
                globalSessionID: "sess-a",
                clients: ["sess-b": apiB]
            ),
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore()
        )
        defer { model.cleanupMediaStaging() }
        await model.loadInstanceLimits()

        let imageData = makeTestJPEGData()
        for _ in 0..<5 {
            #expect(await model.importPhotoData(imageData) == .uploaded)
        }
        #expect(model.mediaAttachments.count == 5)

        _ = await model.switchPostingAccount(to: "sess-b")
        // Keeps all 5 attachments without silently dropping any, blocks publish, defers upload.
        #expect(model.maxMediaAttachments == 4)
        #expect(model.mediaAttachments.count == 5)
        #expect(model.publishBlocker == .mediaLimitExceeded)
        #expect(!model.canPublish)
        #expect(uploadsOnB == 0)

        // Trimming to the instance limit automatically uploads the kept 4 attachments to B.
        model.trimMediaToInstanceLimit()
        await model.waitForPendingMediaReupload()
        #expect(model.mediaAttachments.count == 4)
        #expect(uploadsOnB == 4)
        #expect(model.mediaAttachments.map(\.id) == ["b-1", "b-2", "b-3", "b-4"])
        #expect(model.publishBlocker == nil)
    }

    @Test(arguments: [false, true])
    func switchingWithRemoteOnlyDraftMediaRequiresConfirmationBeforeRemoving(animated: Bool) async {
        let accountA = makeAccount(id: "1", username: "alpha", host: "alpha.example")
        let accountB = makeAccount(id: "2", username: "beta", host: "beta.example")
        let apiA = makeClient(host: "alpha.example")
        let apiB = makeClient(host: "beta.example")

        var remoteAttachment = ComposeDraftAttachment(
            id: "remote-a-1",
            url: URL(string: "https://alpha.example/media/1.gif")!,
            previewURL: nil,
            type: "image",
            description: "Old draft photo",
            focus: nil
        )
        remoteAttachment.hasAnimatedGIFSource = animated ? true : nil
        let draft = makeDraft(
            id: "draft-a",
            accountID: accountA.id,
            sessionID: "sess-a",
            content: "Draft text",
            attachments: [remoteAttachment]
        )

        let model = ComposeViewModel(
            context: .newPost,
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: makeSwitching(
                accounts: [
                    ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
                    ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
                ],
                globalSessionID: "sess-a",
                clients: ["sess-b": apiB]
            ),
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore(),
            initialDraft: draft
        )

        let firstAttempt = await model.switchPostingAccount(to: "sess-b")
        #expect(firstAttempt == .requiresRemovingRemoteDraftMedia(targetSessionID: "sess-b", count: 1))
        #expect(model.postingSessionID == "sess-a")
        #expect(model.mediaAttachments.count == 1)
        #expect(model.mediaAttachments.first?.playbackKind == (animated ? .gif : nil))

        let confirmed = await model.switchPostingAccount(to: "sess-b", removeRemoteDraftMedia: true)
        #expect(confirmed == .switched(model.availablePostingAccounts[1]))
        #expect(model.postingSessionID == "sess-b")
        #expect(model.mediaAttachments.isEmpty)
        #expect(model.content == "Draft text")
    }

    @Test func draftsIsolateBySessionIDForkOnSwitchAndRestoreCrossAccountDrafts() async throws {
        // Intentionally give both accounts the SAME numeric accountID on two different instances.
        let accountA = makeAccount(id: "1", username: "alpha", host: "alpha.example")
        let accountB = makeAccount(id: "1", username: "beta", host: "beta.example")
        let apiA = makeClient(host: "alpha.example")
        let apiB = makeClient(host: "beta.example")

        let suiteName = "compose-account-drafts-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let draftStore = ComposeDraftStore(userDefaults: defaults)

        let switching = makeSwitching(
            accounts: [
                ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "alpha.example", instanceURL: URL(string: "https://alpha.example")),
                ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "beta.example", instanceURL: URL(string: "https://beta.example")),
            ],
            globalSessionID: "sess-a",
            clients: ["sess-b": apiB]
        )

        let model = ComposeViewModel(
            context: .newPost,
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: switching,
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore()
        )
        model.content = "Saved on A"
        let draftA = model.makeDraft(category: .manual)
        #expect(draftStore.save(draftA))

        // Switch to B and save: must fork instead of mutating A's original draft ownership.
        _ = await model.switchPostingAccount(to: "sess-b")
        #expect(model.activeDraftID == nil)
        model.content = "Edited on B"
        let draftB = model.makeDraft(category: .manual)
        #expect(draftB.id != draftA.id)
        #expect(draftB.sessionID == "sess-b")
        #expect(draftStore.save(draftB))

        // Both drafts stay isolated under their respective saving sessions despite sharing accountID "1".
        let draftsForA = draftStore.drafts(forSessionID: "sess-a", accountID: "1")
        let draftsForB = draftStore.drafts(forSessionID: "sess-b", accountID: "1")
        #expect(draftsForA.map(\.payload.content) == ["Saved on A"])
        #expect(draftsForB.map(\.payload.content) == ["Edited on B"])
        #expect(draftStore.allDrafts().count == 2)

        // Restoring B's draft from a fresh composer on A automatically switches the composer to B.
        let freshModel = ComposeViewModel(
            context: .newPost,
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: switching,
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore()
        )
        let restoreOutcome = await freshModel.restoreDraft(draftB)
        #expect(restoreOutcome == .restoredWithAccountSwitch(freshModel.availablePostingAccounts[1]))
        #expect(freshModel.postingSessionID == "sess-b")
        #expect(freshModel.content == "Edited on B")
        #expect(freshModel.activeDraftID == draftB.id)

        // Restoring a draft from a signed-out account omits its remote media and forks cleanly.
        let orphanDraft = makeDraft(
            id: "draft-orphan",
            accountID: "99",
            sessionID: "sess-removed",
            content: "Orphan text",
            attachments: [
                ComposeDraftAttachment(
                    id: "orphan-media",
                    url: URL(string: "https://removed.example/m.jpg")!,
                    previewURL: nil,
                    type: "image",
                    description: nil,
                    focus: nil
                )
            ]
        )
        let orphanOutcome = await freshModel.restoreDraft(orphanDraft)
        #expect(orphanOutcome == .restoredFromSignedOutAccount(omittedMediaCount: 1))
        #expect(freshModel.content == "Orphan text")
        #expect(freshModel.mediaAttachments.isEmpty)
        #expect(freshModel.activeDraftID == nil)

        // Legacy draft JSON without `sessionID` still decodes cleanly.
        let encoded = try JSONEncoder().encode(draftA)
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "sessionID")
        let legacyDecoded = try JSONDecoder().decode(ComposeDraft.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(legacyDecoded.sessionID == nil)
        #expect(legacyDecoded.payload.content == "Saved on A")
    }

    @Test func restoredReplyDraftDisablesAccountSwitchAndOrphanDoesNotReplaceIt() async throws {
        let accountA = makeAccount(id: "1", username: "alice", host: "a.example", privacy: "public")
        let accountB = makeAccount(id: "2", username: "bob", host: "b.example", privacy: "public")
        let apiA = makeClient(host: "a.example")
        let apiB = makeClient(host: "b.example")
        let switching = makeSwitching(
            accounts: [
                ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "a.example"),
                ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "b.example"),
            ],
            globalSessionID: "sess-a",
            clients: ["sess-a": apiA, "sess-b": apiB]
        )

        let model = ComposeViewModel(
            context: .newPost,
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: switching,
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore()
        )
        #expect(model.canSwitchPostingAccount == true)

        // Restoring a reply draft owned by A into a new-post composer disables cross-account switching.
        let now = Date()
        let replyDraftOnA = ComposeDraft(
            id: "draft-reply-a",
            accountID: accountA.id,
            sessionID: "sess-a",
            category: .manual,
            target: ComposeDraftTarget(kind: .reply, inReplyToID: "local-status-42"),
            payload: makeDraft(id: "tmp", accountID: accountA.id, sessionID: "sess-a", content: "Reply body").payload,
            createdAt: now,
            updatedAt: now
        )
        _ = await model.restoreDraft(replyDraftOnA)
        #expect(model.canSwitchPostingAccount == false)
        let switchResult = await model.switchPostingAccount(to: "sess-b")
        #expect(switchResult == .unavailable)

        // Without an authenticated owner, keep both the saved reply and the open editor intact.
        let foreignReplyDraft = ComposeDraft(
            id: "draft-reply-removed",
            accountID: "99",
            sessionID: "sess-removed",
            category: .manual,
            target: ComposeDraftTarget(kind: .reply, inReplyToID: "foreign-status-999"),
            payload: makeDraft(id: "tmp2", accountID: "99", sessionID: "sess-removed", content: "Recovered reply text").payload,
            createdAt: now,
            updatedAt: now
        )
        let foreignResult = await model.restoreDraft(foreignReplyDraft)
        #expect(foreignResult == .switchFailed)
        #expect(model.makeDraft(category: .manual).target.inReplyToID == "local-status-42")
        #expect(model.content == "Reply body")
        #expect(model.canSwitchPostingAccount == false)
    }

    @Test func initialDraftPreservesVisibilityAndRemoteSharedDraftMediaRequiresConfirmation() async throws {
        let accountA = makeAccount(id: "1", username: "alice", host: "a.example", privacy: "followers")
        let accountB = makeAccount(id: "2", username: "bob", host: "b.example", privacy: "public")
        let apiA = makeClient(host: "a.example")
        let apiB = makeClient(host: "b.example")
        let switching = makeSwitching(
            accounts: [
                ComposePostingAccount(sessionID: "sess-a", account: accountA, instanceHost: "a.example"),
                ComposePostingAccount(sessionID: "sess-b", account: accountB, instanceHost: "b.example"),
            ],
            globalSessionID: "sess-a",
            clients: ["sess-a": apiA, "sess-b": apiB]
        )

        var sharedRemoteAttachment = ComposeDraftAttachment(
            id: "srv-shared-1",
            url: URL(string: "https://a.example/media/shared.jpg")!,
            previewURL: nil,
            type: "image",
            description: nil,
            focus: nil
        )
        sharedRemoteAttachment.sharedImportItemID = "staging-item-1"

        let now = Date()
        let initialRedraft = ComposeDraft(
            id: "redraft-1",
            accountID: accountA.id,
            sessionID: "sess-a",
            category: .manual,
            target: ComposeDraftTarget(kind: .newPost),
            payload: ComposeDraftPayload(
                content: "Followers-only redraft",
                contentWarning: "",
                isContentWarningActive: false,
                visibility: .followers,
                mediaAttachments: [sharedRemoteAttachment],
                isPollActive: false,
                pollOptions: ["", ""],
                pollMultiple: false,
                pollExpiresIn: 86_400,
                isSchedulingEnabled: false,
                scheduledAt: nil,
                selectedLanguageCode: "",
                quotePolicyRawValue: ComposeViewModel.QuotePolicy.anyone.rawValue
            ),
            createdAt: now,
            updatedAt: now
        )

        let model = ComposeViewModel(
            context: .newPost,
            apiClient: apiA,
            currentUserID: accountA.id,
            accountSwitching: switching,
            feedCoordinator: FeedCoordinator(),
            instanceMetadataStore: makeIsolatedMetadataStore(),
            initialDraft: initialRedraft
        )

        // Remote-only saved Share-Extension attachment must prompt removal instead of deadlocking in `.pendingUpload`.
        let firstOutcome = await model.switchPostingAccount(to: "sess-b")
        #expect(firstOutcome == .requiresRemovingRemoteDraftMedia(targetSessionID: "sess-b", count: 1))

        let confirmedOutcome = await model.switchPostingAccount(to: "sess-b", removeRemoteDraftMedia: true)
        #expect(confirmedOutcome == .switched(model.availablePostingAccounts[1]))
        #expect(model.mediaAttachments.isEmpty)
        // Explicit initial draft visibility must not silently widen to target account's `.public` default.
        #expect(model.visibility == .followers)
    }

    // MARK: - Helpers

    private func makeSwitching(
        accounts: [ComposePostingAccount],
        globalSessionID: String?,
        clients: [String: MastodonAPI]
    ) -> ComposeAccountSwitching {
        ComposeAccountSwitching(
            accounts: accounts,
            globalSessionID: globalSessionID,
            makeClient: { clients[$0] },
            onAccountMetadataRefreshed: nil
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

    private func withIsolatedSettings<T>(_ body: (AppSettings) async throws -> T) async rethrows -> T {
        let suiteName = "compose-account-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        return try await body(AppSettings(userDefaults: defaults))
    }

    private func makeAccount(
        id: String,
        username: String,
        host: String,
        privacy: String? = "public",
        language: String? = nil
    ) -> Account {
        Account(
            id: id,
            username: username,
            acct: "\(username)@\(host)",
            displayName: username.capitalized,
            note: "",
            avatar: "https://\(host)/avatars/\(username).png",
            avatarStatic: "https://\(host)/avatars/\(username).png",
            header: "",
            headerStatic: "",
            followersCount: 10,
            followingCount: 5,
            statusesCount: 20,
            url: "https://\(host)/@\(username)",
            source: Account.Source(language: language, privacy: privacy)
        )
    }

    private func makeStatus(id: String = "status-1", account: Account) throws -> Status {
        Status(
            id: id,
            content: "<p>Hello</p>",
            createdAt: Date(),
            account: account,
            mediaAttachments: [],
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false
        )
    }

    private func makeDraft(
        id: String,
        accountID: String?,
        sessionID: String?,
        content: String,
        attachments: [ComposeDraftAttachment] = []
    ) -> ComposeDraft {
        let now = Date()
        return ComposeDraft(
            id: id,
            accountID: accountID,
            sessionID: sessionID,
            category: .manual,
            target: ComposeDraftTarget(kind: .newPost),
            payload: ComposeDraftPayload(
                content: content,
                contentWarning: "",
                isContentWarningActive: false,
                visibility: .public,
                mediaAttachments: attachments,
                isPollActive: false,
                pollOptions: ["", ""],
                pollMultiple: false,
                pollExpiresIn: 86_400,
                isSchedulingEnabled: false,
                scheduledAt: nil,
                selectedLanguageCode: "",
                quotePolicyRawValue: ComposeViewModel.QuotePolicy.anyone.rawValue
            ),
            createdAt: now,
            updatedAt: now
        )
    }

    private func makeTestJPEGData() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
        let image = renderer.image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        return image.jpegData(compressionQuality: 0.8) ?? Data()
    }
}
