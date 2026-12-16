import Testing
import UIKit
import ImageIO
import os
import UniformTypeIdentifiers
@testable import moro

@MainActor
struct ComposePastedImageTests {
    private func provider(_ data: Data, type: UTType = .gif) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: type, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    @Test func allProvidersStartAtPasteBeforeWaitingForInstanceOrUploads() async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let gif = ProfileMediaFixture.gifData()
        let images = try (0..<3).map { _ in
            let item = NSItemProvider()
            item.registerDataRepresentation(for: .gif, visibility: .all) { finish in
                reads.withLock { $0 += 1 }
                finish(gif, nil)
                return nil
            }
            return try #require(ComposePastedImage(item))
        }
        for _ in 0..<100 where reads.withLock({ $0 }) != 3 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reads.withLock { $0 } == 3)
        for image in images { #expect(try await image.data() == gif) }
        #expect(reads.withLock { $0 } == 3)
    }

    @Test func fileRepresentationRemainsAvailableUntilTheBatchIsConsumed() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).gif")
        let bytes = ProfileMediaFixture.gifData()
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let item = NSItemProvider()
        item.registerFileRepresentation(forTypeIdentifier: UTType.gif.identifier,
                                        fileOptions: [], visibility: .all) { finish in
            finish(url, true, nil)
            return nil
        }
        let image = try #require(ComposePastedImage(item))
        #expect(try await image.data() == bytes)
        image.cancel()
        await #expect(throws: CancellationError.self) { try await image.data() }
    }

    @Test func closingBeforeLimitsResolveDiscardsTheBatchWithoutFeedback() async throws {
        let api = MockMastodonAPI()
        var started = false
        api.fetchInstanceV2Handler = {
            started = true
            try await Task.sleep(for: .milliseconds(150))
            throw URLError(.notConnectedToInternet)
        }
        api.uploadMediaHandler = { _, _, _ in Issue.record("closed editor uploaded"); throw CancellationError() }
        let model = ComposeViewModel(context: .newPost, apiClient: api)
        model.startPaste(providers: [provider(ProfileMediaFixture.gifData())]) { _ in Issue.record("late feedback") }
        for _ in 0..<100 where !started { try await Task.sleep(for: .milliseconds(2)) }
        #expect(started && !model.pasteTasks.isEmpty && model.mediaAttachments.isEmpty)
        model.cleanupMediaStaging()
        try await Task.sleep(for: .milliseconds(250))
        #expect(model.pasteTasks.isEmpty && model.pendingPasteIDs.isEmpty && model.mediaAttachments.isEmpty)
    }

    @Test func pasteValidatesTheLoadedLimitBeforeReservingAnySlot() async throws {
        for limit in [2, 8] {
            let api = MockMastodonAPI()
            api.fetchInstanceV2Handler = {
                MastodonInstanceV2(domain: "fixture.invalid", title: "Fixture", description: nil,
                    thumbnail: nil, contact: nil, registrations: nil, rules: nil, languages: nil,
                    configuration: InstanceConfiguration(statuses: .init(maxCharacters: 500, maxMediaAttachments: limit)))
            }
            var uploads = 0
            api.uploadMediaHandler = { _, _, _ in
                uploads += 1
                return .init(id: String(uploads), type: "image", url: URL(string: "https://fixture.invalid/img")!)
            }
            let model = ComposeViewModel(context: .newPost, apiClient: api)
            let images = try (1...(limit == 2 ? 4 : 5)).map { number in
                let png = UIGraphicsImageRenderer(size: CGSize(width: 24 + number, height: 40)).pngData { _ in }
                return try #require(ComposePastedImage(provider(png, type: .png)))
            }
            let result = await model.importPastedImages(images)
            #expect(result == (limit == 2 ? .failed(.attachmentLimit) : .uploaded))
            #expect(model.mediaAttachments.map(\.id) == (limit == 2 ? [] : ["1","2","3","4","5"]))
            #expect(uploads == (limit == 2 ? 0 : 5))
            model.cleanupMediaStaging()
        }
    }

    @Test func knownConflictsRejectBeforeAnyProviderRead() async throws {
        let model = ComposeViewModel(context: .newPost, apiClient: MockMastodonAPI())
        model.hasLoadedInstanceLimits = true
        model.maxMediaAttachments = 2
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let item = NSItemProvider()
        item.registerDataRepresentation(for: .png, visibility: .all) { finish in
            reads.withLock { $0 += 1 }
            finish(nil, URLError(.badServerResponse))
            return nil
        }
        var results = [ComposeViewModel.MediaImportOutcome]()
        model.startPaste(providers: [item, item, item]) { results.append($0) }
        model.isPollActive = true
        model.startPaste(providers: [item]) { results.append($0) }
        model.isPollActive = false
        let id = try #require(model.reserveMediaImports(types: ["video"]).first)
        model.startPaste(providers: [item]) { results.append($0) }
        #expect(results == [.failed(.attachmentLimit), .failed(.pollConflict), .failed(.videoMustBeAlone)])
        #expect(model.pasteTasks.isEmpty && model.removeMedia(id: id))
        try await Task.sleep(for: .milliseconds(150))
        #expect(reads.withLock { $0 } == 0)
        model.cleanupMediaStaging()
    }

    @Test func rejectedAlphaFormatsAndOversizedPNGsBecomeSmallerTransparentPNGs() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let bitmap = UIGraphicsImageRenderer(size: CGSize(width: 1400, height: 800), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 700, height: 800))
        }
        let raw = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(raw, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try #require(bitmap.cgImage), nil)
        try #require(CGImageDestinationFinalize(output))
        let png = try #require(bitmap.pngData())
        let unknown = try await ComposeMediaProcessor.shared.preparePaste(raw as Data)
        #expect(unknown.media.uploadMimeType == "image/png")
        let supportsTIFF = InstanceConfiguration.MediaAttachments(supportedMimeTypes: ["IMAGE/TIFF"])
        let original = try await ComposeMediaProcessor.shared.preparePaste(raw as Data, limits: supportsTIFF)
        #expect(original.media.uploadData == raw as Data)
        let testModel = ComposeViewModel(context: .newPost, apiClient: MockMastodonAPI())
        testModel.imageLimits = supportsTIFF
        #expect(testModel.acceptsPastedImage(raw as Data, mimeType: "Image/TIFF"))
        for (type, bytes, limit) in [(UTType.tiff, raw as Data, 2_000_000), (.png, png, png.count / 2)] {
            let api = MockMastodonAPI()
            let model = ComposeViewModel(context: .newPost, apiClient: api)
            defer { model.cleanupMediaStaging() }
            model.hasLoadedInstanceLimits = true
            model.imageLimits = .init(imageSizeLimit: limit, supportedMimeTypes: ["image/png", "image/jpeg"])
            var uploaded: Data?
            api.uploadMediaHandler = { data, mime, _ in
                #expect(mime == "image/png" && data.count <= limit)
                uploaded = data
                return .init(id: "ok", type: "image", url: URL(string: "https://fixture.invalid/a.png")!)
            }
            let image = try #require(ComposePastedImage(provider(bytes, type: type)))
            #expect(await model.importPastedImages([image]) == .uploaded)
            if let uploaded {
                let cg = try #require(UIImage(data: uploaded)?.cgImage)
                if type == .png { #expect(cg.width < 1400) }
                let alpha = try #require(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 2, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
                alpha.interpolationQuality = .none
                alpha.draw(cg, in: CGRect(x: 0, y: 0, width: 2, height: 1))
                let pixels = try #require(alpha.data?.assumingMemoryBound(to: UInt8.self))
                #expect(pixels[0] == 255 && pixels[1] == 0)
            }
            #expect(uploaded != nil)
        }
    }

    @Test func unsupportedTransparencyMustNeverFlattenIntoJPEG() async throws {
        let model = ComposeViewModel(context: .newPost, apiClient: MockMastodonAPI())
        model.hasLoadedInstanceLimits = true
        model.imageLimits = .init(supportedMimeTypes: ["image/jpeg"])
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).pngData { _ in }
        let image = try #require(ComposePastedImage(provider(bytes, type: .png)))
        #expect(await model.importPastedImages([image]) == .failed(.imageNotAccepted))
        #expect(model.mediaAttachments.isEmpty)
    }

    @Test func transparentPNGAndAlternativeRasterSurvivePaste() async throws {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).pngData { _ in }
        let item = provider(Data([0]), type: .svg)
        item.registerDataRepresentation(for: .png, visibility: .all) { finish in finish(png, nil); return nil }
        let image = try #require(ComposePastedImage(item))
        #expect(image.typeIdentifier == UTType.png.identifier)
        let prepared = try await ComposeMediaProcessor.shared.preparePaste(png)
        #expect(prepared.media.uploadMimeType == "image/png")
        #expect(prepared.media.uploadData == png)
        // Mastodon main and 4.2 use audio_or_video? (audio? || video?), not video_or_gifv?.
        #expect(!ComposeMediaSelectionPolicy.breaksVideoRule(existingTypes: ["image"], addingTypes: ["gifv"]))
        #expect(!ComposeMediaSelectionPolicy.breaksVideoRule(existingTypes: ["gifv"], addingTypes: ["gifv"]))
        #expect(ComposeMediaSelectionPolicy.breaksVideoRule(existingTypes: ["gifv"], addingTypes: ["video"]))
    }

    @Test func animatedPNGPreservesEveryFrame() async throws {
        let bytes = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 2, nil))
        for color in [UIColor.red, .blue] {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
            }
            CGImageDestinationAddImage(output, try #require(image.cgImage), [
                kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.2]
            ] as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(output))
        let source = try #require(CGImageSourceCreateWithData(bytes, nil))
        #expect(CGImageSourceGetCount(source) == 2)
        let prepared = try await ComposeMediaProcessor.shared.preparePaste(bytes as Data)
        #expect(prepared.media.uploadData == bytes as Data)
        #expect(prepared.media.uploadMimeType == "image/png")
    }

    @Test func oneItemPrefersOriginalGIFAndDoesNotChangeReplyText() async throws {
        let gif = ProfileMediaFixture.gifData()
        let item = provider(Data([0]), type: .png)
        item.registerDataRepresentation(for: .gif, visibility: .all) { completion in
            completion(gif, nil)
            return nil
        }
        let image = try #require(ComposePastedImage(item))
        #expect(ComposePastedImage(NSItemProvider(object: "plain" as NSString)) == nil)
        #expect(image.typeIdentifier == UTType.gif.identifier)
        let api = MockMastodonAPI()
        var uploads = 0
        api.uploadMediaHandler = { data, mime, _ in
            uploads += 1
            #expect(data == gif)
            #expect(mime == "image/gif")
            return .init(id: "server", type: "gifv", url: URL(string: "https://fixture.invalid/a.mp4")!)
        }
        let model = ComposeViewModel(context: .reply(to: ThreadReadingFixtures.status("post")), apiClient: api)
        model.hasLoadedInstanceLimits = true
        model.content = "开头 👋 end"
        #expect(await model.importPastedImages([image, image]) == .failed(.duplicateImage))
        #expect(model.content == "开头 👋 end")
        #expect(uploads == 1)
        #expect(model.mediaAttachments.first?.previewAttachment?.type == "gifv")
        #expect(model.remainingMediaAttachmentSlots == 3)
        #expect(model.hasMediaWithoutAltText)
        #expect(model.updateMediaAltText(id: "server", altText: "Animation"))
        #expect(!model.hasMediaWithoutAltText)
        #expect(model.removeMedia(id: "server"))
        #expect(await model.importPastedImages([image]) == .uploaded)
        #expect(uploads == 2)
        model.isContentWarningActive = true
        model.contentWarning = "CW"
        api.publishStatusResultHandler = { _, _, ids, _, cw, sensitive, _, _, _, _ in
            #expect(ids == ["server"] && cw == "CW" && sensitive == true)
            return .posted(ThreadReadingFixtures.status("animated"))
        }
        _ = try await model.publish()
        model.cleanupMediaStaging()
    }

    @Test func galleryGIFKeepsBothFramesAndOnlyUploadedVisualURLsCanOpen() async throws {
        let original = ProfileMediaFixture.gifData()
        let api = MockMastodonAPI()
        api.uploadMediaHandler = { bytes, mime, _ in
            #expect(bytes == original)
            #expect(mime == "image/gif")
            return .init(id: "still-gif", type: "image", url: URL(string: "https://fixture.invalid/a.gif?original=1")!)
        }
        let model = ComposeViewModel(context: .newPost, apiClient: api)
        defer { model.cleanupMediaStaging() }
        #expect(await model.importPhotoData(original) == .uploaded)
        let native = try #require(model.mediaAttachments.first)
        #expect(native.previewAttachment?.url.pathExtension == "gif")
        #expect(native.playbackKind == .gif)
        var still = native
        still.hasAnimatedGIFSource = false
        #expect(still.playbackKind == nil && still.previewAttachment != nil)
        for type in ["video", "gifv"] {
            var movie = MediaAttachment(id: "movie", url: URL(string: "https://fixture.invalid/m.mp4")!,
                                        previewURL: nil, type: type, uploadState: .uploaded)
            #expect(movie.playbackKind == (type == "video" ? .video : .gif))
            for state: MediaAttachment.UploadState in [.uploading(progress: 0.5), .pendingUpload, .failed(error: nil)] {
                movie.uploadState = state
                #expect(movie.playbackKind == nil && movie.previewAttachment == nil)
            }
        }
        for raw in ["temp://pending", "missing/path", "about:blank", "ftp://example.invalid/movie.mp4"] {
            let item = MediaAttachment(id: "unplayable", url: try #require(URL(string: raw)), previewURL: nil,
                                       type: "video", uploadState: .uploaded)
            #expect(item.previewAttachment == nil)
        }
    }

    @Test func nativeGIFSurvivesDraftRelaunchWithoutGuessingFromTheExtension() async throws {
        let suite = "native-gif-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = MockMastodonAPI()
        api.uploadMediaHandler = { _, _, _ in
            .init(id: "gif", type: "image", url: URL(string: "https://fixture.invalid/image.gif")!)
        }
        let model = ComposeViewModel(context: .newPost, apiClient: api, currentUserID: "author")
        #expect(await model.importPhotoData(ProfileMediaFixture.gifData()) == .uploaded)
        let draft = model.makeDraft(category: .manual)
        #expect(ComposeDraftStore(userDefaults: defaults).save(draft))
        model.cleanupMediaStaging()
        let reopened = ComposeDraftStore(userDefaults: try #require(UserDefaults(suiteName: suite)))
        let saved = try #require(reopened.draft(id: draft.id))
        let restored = ComposeViewModel(context: .newPost, apiClient: api, currentUserID: "author")
        await restored.restoreDraft(saved)
        #expect(restored.mediaAttachments.first?.playbackKind == .gif)
        #expect(restored.removeMedia(id: "gif"))
        #expect(restored.mediaAttachments.isEmpty)

        let still = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(still, UTType.gif.identifier as CFString, 1, nil))
        let frame = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in }
        CGImageDestinationAddImage(output, try #require(frame.cgImage), nil)
        try #require(CGImageDestinationFinalize(output))
        restored.hasLoadedInstanceLimits = true
        let single = try #require(ComposePastedImage(provider(still as Data)))
        #expect(await restored.importPastedImages([single]) == .uploaded)
        defer { restored.cleanupMediaStaging() }
        let photo = try #require(restored.makeDraft(category: .auto).payload.mediaAttachments.first)
        #expect(photo.mediaAttachment.playbackKind == nil)
        #expect(photo.mediaAttachment.previewAttachment != nil)

        let legacy = Data(#"{"id":"old","type":"image","url":"https://fixture.invalid/image.gif"}"#.utf8)
        let item = try JSONDecoder().decode(ComposeDraftAttachment.self, from: legacy)
        #expect(item.mediaAttachment.playbackKind == nil)
        #expect(item.mediaAttachment.previewAttachment != nil)
    }

    @Test func gifvWithPhotoSendsBothIDsAndSensitiveFlagAndFreezesPreviewOrder() async throws {
        let api = MockMastodonAPI()
        let model = ComposeViewModel(context: .newPost, apiClient: api, feedCoordinator: FeedCoordinator())
        model.hasLoadedInstanceLimits = true
        model.content = "two pictures"
        model.isContentWarningActive = true
        model.contentWarning = "spoiler"
        api.uploadMediaHandler = { _, mime, _ in
            let gif = mime == "image/gif"
            return .init(id: gif ? "gif" : "photo", type: gif ? "gifv" : "image",
                         url: URL(string: gif ? "https://fixture.invalid/a.mp4" : "https://fixture.invalid/a.png")!)
        }
        let gif = try #require(ComposePastedImage(provider(ProfileMediaFixture.gifData())))
        let png = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 20)).pngData { _ in }
        let photo = try #require(ComposePastedImage(provider(png, type: .png)))
        #expect(await model.importPastedImages([gif, photo]) == .uploaded)
        let animated = try #require(model.mediaAttachments.first)
        #expect(animated.thumbnailURL == nil && animated.previewImage != nil)
        let preview = try #require(ComposeMediaPreview(selected: "photo", in: model.mediaAttachments))
        #expect(preview.photos.map(\.id) == ["photo"] && preview.photoIndex == 0)
        let movie = try #require(ComposeMediaPreview(selected: "gif", in: model.mediaAttachments))
        #expect(movie.target.type == "gifv" && movie.photoIndex == nil)
        var other = animated
        for type in ["audio", "unknown"] {
            other.type = type
            #expect(other.previewAttachment == nil)
        }
        api.publishStatusResultHandler = { _, _, ids, _, cw, sensitive, _, _, _, _ in
            #expect(ids == ["gif", "photo"])
            #expect(cw == "spoiler" && sensitive == true)
            return .posted(ThreadReadingFixtures.status("mixed"))
        }
        _ = try await model.publish()
        #expect(preview.target.id == "photo")
        model.cleanupMediaStaging()
    }

    @Test func closingDuringUploadDiscardsTheLocalTileAndLateServerResponse() async throws {
        let api = MockMastodonAPI()
        let model = ComposeViewModel(context: .newPost, apiClient: api)
        model.hasLoadedInstanceLimits = true
        let image = try #require(ComposePastedImage(provider(ProfileMediaFixture.gifData())))
        var didUpload = false
        api.uploadMediaHandler = { [weak model] _, _, _ in
            didUpload = true
            #expect(model?.mediaAttachments.first?.hasLocalReuploadSource == true)
            model?.cleanupMediaStaging()
            #expect(Task.isCancelled)
            // The transport may still return its final response after close.
            return .init(id: "late", type: "gifv", url: URL(string: "https://fixture.invalid/late.mp4")!)
        }
        model.startPaste([image]) { _ in Issue.record("feedback after close") }
        let task = try #require(model.pasteTasks.values.first?.task)
        await task.value
        #expect(didUpload)
        #expect(model.pasteTasks.isEmpty && model.pendingPasteIDs.isEmpty)
        #expect(model.mediaAttachments.isEmpty && model.mediaUploadStates.isEmpty)
    }

    @Test func finishingTheFirstUploadDoesNotChangeTheOpenSecondPhoto() throws {
        let url = URL(string: "https://fixture.invalid/screenshot.png")!
        var grid = ["first", "second"].map {
            MediaAttachment(id: $0, url: url, previewURL: nil, type: "image",
                            description: nil, focus: nil, uploadState: .uploaded)
        }
        grid[0].uploadState = .uploading(progress: 0.4)
        let open = try #require(ComposeMediaPreview(selected: "second", in: grid))
        grid[0].uploadState = .uploaded
        let reopened = try #require(ComposeMediaPreview(selected: "second", in: grid))
        #expect(open.photos.map(\.id) == ["second"] && open.photoIndex == 0)
        #expect(reopened.photos.map(\.id) == ["first", "second"] && reopened.photoIndex == 1)
        #expect(open.target.id == "second" && reopened.target.id == "second")
    }

    @Test func closingWhileReadingCancelsTasksAndRemovesReservations() async throws {
        let api = MockMastodonAPI()
        api.uploadMediaHandler = { _, _, _ in Issue.record("closed editor uploaded"); throw CancellationError() }
        let model = ComposeViewModel(context: .newPost, apiClient: api)
        model.hasLoadedInstanceLimits = true
        let item = NSItemProvider()
        let gif = ProfileMediaFixture.gifData()
        item.registerDataRepresentation(for: .gif, visibility: .all) { finish in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { finish(gif, nil) }
            return Progress(totalUnitCount: 1)
        }
        let image = try #require(ComposePastedImage(item))
        model.startPaste([image]) { _ in Issue.record("feedback after close") }
        for _ in 0..<50 where model.pendingPasteIDs.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!model.pendingPasteIDs.isEmpty && model.publishBlocker == .mediaUploading)
        model.cleanupMediaStaging()
        try await Task.sleep(for: .milliseconds(350))
        #expect(model.pasteTasks.isEmpty && model.pendingPasteIDs.isEmpty)
        await #expect(throws: CancellationError.self) { try await image.data() }
        #expect(model.mediaAttachments.isEmpty && model.mediaUploadStates.isEmpty)
    }

    @Test func limitsAndFailedDecodingReleaseReservations() async throws {
        let image = try #require(ComposePastedImage(provider(ProfileMediaFixture.gifData())))
        let model = ComposeViewModel(context: .newPost, apiClient: MockMastodonAPI())
        model.hasLoadedInstanceLimits = true
        model.maxMediaAttachments = 1
        #expect(await model.importPastedImages([image, image]) == .failed(.attachmentLimit))
        model.isPollActive = true
        #expect(await model.importPastedImages([image]) == .failed(.pollConflict))
        model.isPollActive = false
        let video = try #require(model.reserveMediaImports(types: ["video"]).first)
        #expect(await model.importPastedImages([image]) == .failed(.videoMustBeAlone))
        #expect(model.removeMedia(id: video))
        model.imageLimits = .init(imageSizeLimit: 1)
        #expect(await model.importPastedImages([image]) == .failed(.imageNotAccepted))
        model.imageLimits = .init(supportedMimeTypes: ["image/jpeg"])
        #expect(await model.importPastedImages([image]) == .failed(.imageNotAccepted))
        let invalid = try #require(ComposePastedImage(provider(Data([1, 2]))))
        #expect(await model.importPastedImages([invalid]) == .failed(.imageProcessing))
        #expect(model.mediaAttachments.isEmpty)
        #expect(model.mediaUploadStates.isEmpty)
        #expect(model.pendingPasteIDs.isEmpty)
    }

    @Test func screenshotUsesExistingProcessingRetryAndPreview() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 80), format: format).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 80))
        }
        let image = try #require(ComposePastedImage(provider(png, type: .png)))
        let api = MockMastodonAPI()
        api.uploadMediaHandler = { _, _, _ in throw URLError(.networkConnectionLost) }
        let model = ComposeViewModel(context: .newPost, apiClient: api)
        model.hasLoadedInstanceLimits = true
        #expect(await model.importPastedImages([image]) == .failed(.upload))
        let failed = try #require(model.mediaAttachments.first)
        #expect(failed.previewAttachment == nil)
        #expect(failed.previewImage != nil)
        api.uploadMediaHandler = { data, mime, _ in
            #expect(!data.isEmpty && mime == "image/jpeg")
            return .init(id: "server", type: "image", url: URL(string: "https://fixture.invalid/a.jpg")!)
        }
        model.imageLimits = .init(imageSizeLimit: 1)
        #expect(await model.retryMediaUpload(attachmentID: failed.id) == .failed(.imageNotAccepted))
        #expect(model.accountSwitchMediaFeedback == nil)
        model.imageLimits = nil
        #expect(await model.retryMediaUpload(attachmentID: failed.id) == .uploaded)
        #expect(model.updateMediaAltText(id: "server", altText: "Screen"))
        #expect(model.mediaAttachments.first?.previewAttachment?.description == "Screen")
        model.cleanupMediaStaging()
    }

    @Test func staleProviderCannotAttachToSwitchedAccount() async throws {
        let a = MockMastodonAPI(), b = MockMastodonAPI()
        a.uploadMediaHandler = { _, _, _ in Issue.record("stale upload"); throw URLError(.cancelled) }
        b.uploadMediaHandler = a.uploadMediaHandler
        let accounts = [
            ComposePostingAccount(sessionID: "a", account: ThreadReadingFixtures.author, instanceHost: "a.invalid"),
            ComposePostingAccount(sessionID: "b", account: ThreadReadingFixtures.other, instanceHost: "b.invalid")
        ]
        let model = ComposeViewModel(context: .newPost, apiClient: a,
            accountSwitching: ComposeAccountSwitching(accounts: accounts, globalSessionID: "a",
                makeClient: { _ in b }, onAccountMetadataRefreshed: nil))
        model.hasLoadedInstanceLimits = true
        let item = NSItemProvider()
        let gif = ProfileMediaFixture.gifData()
        item.registerDataRepresentation(for: .gif, visibility: .all) { completion in
            Task { @MainActor in
                await model.switchPostingAccount(to: "b")
                completion(gif, nil)
            }
            return nil
        }
        let image = try #require(ComposePastedImage(item))
        #expect(await model.importPastedImages([image]) == .cancelled)
        #expect(model.selectedPostingAccount?.sessionID == "b")
        #expect(model.mediaAttachments.isEmpty)
        #expect(model.pendingPasteIDs.isEmpty)
    }
}
