import Combine
import Foundation
import Testing
@testable import moro

@MainActor
struct ComposePublishingTests {
    @Test func successfulSubmissionCannotPublishTwiceOrAutosaveAgain() async throws {
        let api = MockMastodonAPI()
        let status = try makeStatus()
        let feed = FeedCoordinator()
        var updates = 0
        let observation = feed.updates.sink { _ in updates += 1 }
        defer { observation.cancel() }
        api.publishStatusResultHandler = { _, _, _, _, _, _, _, _, _, _ in .posted(status) }
        let model = makeModel(api, feed: feed)

        _ = try await model.publish()
        _ = try await model.publish()
        #expect(api.publishIdempotencyKeys.count == 1)
        #expect(updates == 1)
        #expect(model.hasPublished && !model.isPublishing)
        #expect(!model.canPublish && !model.hasDraftableContent)
    }

    @Test func uncertainSubmissionAndRestoredDraftReuseTheSameRequestKey() async throws {
        let status = try makeStatus(visibility: "public")
        for context: ComposeViewModel.ComposeContext in [.newPost, .reply(to: status), .quote(original: status)] {
            let api = MockMastodonAPI()
            let model = makeModel(api, context: context)
            model.content += ":blobcat: :unknown:"
            let source = model.content
            var serverPosts = Set<String>()
            api.publishStatusResultHandler = { text, _, _, _, _, _, _, _, _, _ in
                #expect(text == source)
                let key = try #require(api.publishIdempotencyKeys.last ?? nil)
                if serverPosts.insert(key).inserted { throw APIError.timeout }
                return .posted(status)
            }
            do { _ = try await model.publish(); Issue.record("Expected the lost response") }
            catch { #expect(error is APIError) }
            #expect(model.canPublish && !model.hasPublished)
            let draft = model.makeDraft(category: .auto)
            let restoredDraft = try JSONDecoder().decode(ComposeDraft.self, from: JSONEncoder().encode(draft))
            #expect(restoredDraft.payload.content == source)
            let restored = ComposeViewModel(context: context, apiClient: api, currentUserID: "me", initialDraft: restoredDraft)
            restored.maxCharacters = 5_000
            _ = try await restored.publish()
            #expect(api.publishIdempotencyKeys.count == 2)
            #expect(api.publishIdempotencyKeys[0] == api.publishIdempotencyKeys[1])
            #expect(serverPosts.count == 1)
        }
    }

    @Test func changedContentAndPublishingOptionsGetNewKeys() async throws {
        let api = MockMastodonAPI()
        api.publishStatusResultHandler = { _, _, _, _, _, _, _, _, _, _ in throw APIError.timeout }
        let model = makeModel(api)
        let changes: [() -> Void] = [
            {}, { model.content += " changed" }, { model.visibility = .unlisted },
            { model.isContentWarningActive = true; model.contentWarning = "CW" },
            { model.selectedLanguageCode = "fr" }, { model.quotePolicy = .none },
            { model.isPollActive = true; model.pollOptions = ["One", "Two"] },
            { model.pollOptions.reverse() }, { model.pollMultiple = true },
        ]
        for change in changes {
            change()
            _ = try? await model.publish()
        }
        #expect(api.publishIdempotencyKeys.count == changes.count)
        #expect(Set(api.publishIdempotencyKeys.compactMap { $0 }).count == changes.count)
    }

    @Test func overlappingSubmitIsRejectedBeforeASecondRequest() async throws {
        let api = MockMastodonAPI()
        let status = try makeStatus()
        let started = AsyncStream<Void>.makeStream()
        let response = AsyncStream<Void>.makeStream()
        defer { started.continuation.finish(); response.continuation.finish() }
        api.publishStatusResultHandler = { _, _, _, _, _, _, _, _, _, _ in
            started.continuation.yield(())
            for await _ in response.stream { break }
            return .posted(status)
        }
        let model = makeModel(api)
        let first = Task { try await model.publish() }
        for await _ in started.stream { break }
        #expect(model.isPublishing && !model.canPublish)
        do { _ = try await model.publish(); Issue.record("Expected overlapping submission to be rejected") }
        catch ComposeError.alreadyPublishing {}
        #expect(api.publishIdempotencyKeys.count == 1)
        response.continuation.yield(())
        _ = try await first.value
    }

    @Test func oldDraftWithoutAnAttemptStillDecodes() throws {
        let model = makeModel(MockMastodonAPI())
        let data = try JSONEncoder().encode(model.makeDraft(category: .manual))
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "publishAttempt")
        let decoded = try JSONDecoder().decode(ComposeDraft.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.publishAttempt == nil)
        #expect(decoded.payload.content == model.content)
    }

    @Test func lostResponsesAreShownAsUnconfirmedInsteadOfSilentlySavingADraft() {
        #expect(ComposePublishFailure.message(for: APIError.timeout) == MoroL10n.Compose.publishUnconfirmed)
        #expect(ComposePublishFailure.message(for: APIError.decoding(URLError(.cannotDecodeContentData))) == MoroL10n.Compose.publishUnconfirmed)
        #expect(ComposePublishFailure.message(for: ComposeError.characterLimitExceeded) == MoroL10n.Compose.errorCharacterLimitExceeded)
    }

    @Test func rejectedPostShowsTheServersReason() {
        let reason = "Validation failed: Text character limit of 500 exceeded"
        let rejected = APIError.serverError(MastodonServerError(error: reason, httpCode: 422))
        #expect(ComposePublishFailure.message(for: rejected) == reason)

        let blank = APIError.serverError(MastodonServerError(error: "  ", httpCode: 422))
        #expect(ComposePublishFailure.message(for: blank) == MoroL10n.AppError.http(422))
    }

    @Test func replyInheritingAContentWarningCountsItTowardTheLimit() throws {
        let status = try makeStatus()
        let model = ComposeViewModel(context: .reply(to: status), apiClient: MockMastodonAPI(), currentUserID: "me")
        model.maxCharacters = 500
        model.content = String(repeating: "a", count: 490)
        model.contentWarning = String(repeating: "w", count: 20)
        model.isContentWarningActive = true
        #expect(model.characterCount == 510)
        #expect(model.publishBlocker == .characterLimitExceeded)

        // A warning that is switched off is not sent, so it no longer counts.
        model.isContentWarningActive = false
        #expect(model.characterCount == 490)
        #expect(model.publishBlocker == nil)
    }

    @Test func instanceV2DecodesPollConfigurationLimits() throws {
        let json = """
        {
          "domain": "glitch.example",
          "title": "Glitch",
          "configuration": {
            "statuses": { "max_characters": 1000, "max_media_attachments": 6 },
            "polls": {
              "max_options": 8,
              "max_characters_per_option": 75,
              "min_expiration": 600,
              "max_expiration": 1209600
            }
          }
        }
        """
        let instance = try JSONDecoder().decode(MastodonInstanceV2.self, from: Data(json.utf8))
        let polls = try #require(instance.configuration?.polls)
        #expect(polls.maxOptions == 8)
        #expect(polls.maxCharactersPerOption == 75)
        #expect(polls.minExpiration == 600)
        #expect(polls.maxExpiration == 1_209_600)
    }

    @Test func composeUsesInstancePollLimitsAndCachesThemForNextComposer() async throws {
        let cacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
            "poll-limits-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        let store = InstanceMetadataStore(cacheDirectory: cacheRoot)

        let api = MockMastodonAPI()
        api.instanceMetadataCacheKey = "https://polls.example"
        api.fetchInstanceV2Handler = {
            MastodonInstanceV2(
                domain: "polls.example",
                title: "Polls",
                description: nil,
                thumbnail: nil,
                contact: nil,
                registrations: nil,
                rules: nil,
                languages: nil,
                configuration: InstanceConfiguration(
                    statuses: .init(maxCharacters: 500, maxMediaAttachments: 4),
                    polls: .init(
                        maxOptions: 6,
                        maxCharactersPerOption: 25,
                        minExpiration: 3600,
                        maxExpiration: 21_600
                    )
                )
            )
        }

        let model = ComposeViewModel(
            context: .newPost,
            apiClient: api,
            currentUserID: "me",
            instanceMetadataStore: store
        )
        #expect(model.maxPollOptions == 4)
        #expect(model.maxPollOptionCharacters == 50)
        #expect(model.pollExpiresIn == 86_400)

        await model.loadInstanceLimits()

        #expect(model.maxPollOptions == 6)
        #expect(model.maxPollOptionCharacters == 25)
        #expect(model.pollExpirationRange == 3600...21_600)
        #expect(model.availablePollExpirationOptions == [.oneHour, .sixHours])
        // Default 24h is outside 1h...6h so it clamps to the nearest allowed preset (6h).
        #expect(model.pollExpiresIn == 21_600)

        // Add up to the server's 6-option cap, then verify further adds are ignored.
        while model.canAddPollOption {
            model.addPollOption()
        }
        #expect(model.pollOptions.count == 6)
        model.addPollOption()
        #expect(model.pollOptions.count == 6)

        // Remove down to the 2-option minimum, then verify minimum 2 is enforced.
        while model.canRemovePollOption {
            model.removePollOption(at: model.pollOptions.count - 1)
        }
        #expect(model.pollOptions.count == 2)
        model.removePollOption(at: 0)
        #expect(model.pollOptions.count == 2)

        // A second composer for the same server inherits cached poll limits immediately at init.
        let cachedModel = ComposeViewModel(
            context: .newPost,
            apiClient: api,
            currentUserID: "me",
            instanceMetadataStore: store
        )
        #expect(cachedModel.maxPollOptions == 6)
        #expect(cachedModel.maxPollOptionCharacters == 25)
        #expect(cachedModel.pollExpiresIn == 21_600)
        #expect(api.fetchInstanceV2CallCount == 1)
    }

    @Test func composeValidatesPollOptionCountAndOptionCharacterLimit() async throws {
        let api = MockMastodonAPI()
        let status = try makeStatus()
        var publishedPoll: StatusPollPayload?
        api.publishStatusResultHandler = { _, _, _, _, _, _, _, _, _, poll in
            publishedPoll = poll
            return .posted(status)
        }
        api.fetchInstanceV2Handler = {
            MastodonInstanceV2(
                domain: "strict.example",
                title: "Strict",
                description: nil,
                thumbnail: nil,
                contact: nil,
                registrations: nil,
                rules: nil,
                languages: nil,
                configuration: InstanceConfiguration(
                    statuses: .init(maxCharacters: 500),
                    polls: .init(
                        maxOptions: 3,
                        maxCharactersPerOption: 10,
                        minExpiration: 1800,
                        maxExpiration: 86_400
                    )
                )
            )
        }

        let model = ComposeViewModel(context: .newPost, apiClient: api, currentUserID: "me")
        await model.loadInstanceLimits()
        model.content = "Pick one"
        model.isPollActive = true

        // Too many non-empty options (e.g. from a draft created on another instance) blocks publish.
        model.pollOptions = ["A", "B", "C", "D"]
        #expect(model.publishBlocker == .pollTooManyOptions)
        #expect(!model.canPublish)
        do { _ = try await model.publish(); Issue.record("Expected invalidPoll for too many options") }
        catch ComposeError.invalidPoll {}

        // Removing the 4th option resolves the option-count blocker.
        model.removePollOption(at: 3)
        #expect(model.publishBlocker == nil)

        // Exceeding max_characters_per_option blocks publish.
        model.pollOptions[0] = "12345678901"
        #expect(model.publishBlocker == .pollOptionTooLong)
        #expect(!model.canPublish)
        do { _ = try await model.publish(); Issue.record("Expected invalidPoll for overlong option") }
        catch ComposeError.invalidPoll {}

        // Trimming to within limit succeeds and clamps expiration into server range.
        model.pollOptions[0] = "1234567890"
        model.pollExpiresIn = 300 // below minExpiration (1800)
        #expect(model.publishBlocker == nil)
        _ = try await model.publish()
        #expect(publishedPoll?.options == ["1234567890", "B", "C"])
        #expect(publishedPoll?.expiresIn == 1800)
    }

    @Test func pollPolicySanitizesImplausibleServerValues() {
        #expect(ComposePollPolicy.maxOptions(reportedByInstance: nil) == 4)
        #expect(ComposePollPolicy.maxOptions(reportedByInstance: 0) == 4)
        #expect(ComposePollPolicy.maxOptions(reportedByInstance: 1) == 4)
        #expect(ComposePollPolicy.maxOptions(reportedByInstance: 2) == 2)
        #expect(ComposePollPolicy.maxOptions(reportedByInstance: 10) == 10)
        #expect(ComposePollPolicy.maxOptions(reportedByInstance: 500) == ComposePollPolicy.largestSupportedOptions)

        #expect(ComposePollPolicy.maxCharactersPerOption(reportedByInstance: nil) == 50)
        #expect(ComposePollPolicy.maxCharactersPerOption(reportedByInstance: -5) == 50)
        #expect(ComposePollPolicy.maxCharactersPerOption(reportedByInstance: 120) == 120)

        #expect(ComposePollPolicy.expirationRange(minReported: 5000, maxReported: 1000)
            == ComposePollPolicy.defaultMinExpiration...ComposePollPolicy.defaultMaxExpiration)
        #expect(ComposePollPolicy.clampedExpiration(86_400, within: 600...1200) == 1200)
        #expect(!PollExpirationOption.formattedDuration(seconds: 900).isEmpty)
    }

    @Test func instanceMetadataStoreRefreshesPrePollDiskCacheOnce() async throws {
        let cacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
            "legacy-instance-cache-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)

        let key = "https://legacy-polls.example"
        let fileName = Data(key.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        // Write a legacy v1 disk cache record (no schemaVersion, no polls config).
        let legacyRecord: [String: Any] = [
            "fetchedAt": Date().timeIntervalSinceReferenceDate,
            "instance": [
                "domain": "legacy-polls.example",
                "title": "Legacy",
                "configuration": ["statuses": ["max_characters": 500]],
            ],
        ]
        try JSONSerialization.data(withJSONObject: legacyRecord)
            .write(to: cacheRoot.appendingPathComponent("\(fileName).json"))

        let api = MockMastodonAPI()
        api.instanceMetadataCacheKey = key
        api.fetchInstanceV2Handler = {
            MastodonInstanceV2(
                domain: "legacy-polls.example",
                title: "Legacy",
                description: nil,
                thumbnail: nil,
                contact: nil,
                registrations: nil,
                rules: nil,
                languages: nil,
                configuration: InstanceConfiguration(
                    statuses: .init(maxCharacters: 500),
                    polls: .init(maxOptions: 8)
                )
            )
        }

        let store = InstanceMetadataStore(cacheDirectory: cacheRoot)
        let first = try await store.load(apiClient: api)
        let second = try await store.load(apiClient: api)
        #expect(first.configuration?.polls?.maxOptions == 8)
        #expect(second.configuration?.polls?.maxOptions == 8)
        #expect(api.fetchInstanceV2CallCount == 1)
    }

    private func makeModel(_ api: MockMastodonAPI, context: ComposeViewModel.ComposeContext = .newPost,
        feed: FeedCoordinator? = nil) -> ComposeViewModel {
        let model = ComposeViewModel(context: context, apiClient: api, currentUserID: "me", feedCoordinator: feed ?? FeedCoordinator())
        model.maxCharacters = 5_000
        model.content = String(repeating: "长文发布测试 😀 https://example.com/article\n", count: 60)
        return model
    }

    private func makeStatus(visibility: String? = nil) throws -> Status {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            return try #require(DateFormatting.parseISO8601(string))
        }
        var post = DirectMessagesFixtureProtocol.root
        if let visibility { post["visibility"] = visibility }
        return try decoder.decode(Status.self, from: JSONSerialization.data(withJSONObject: post))
    }
}
