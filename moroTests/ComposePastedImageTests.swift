import Testing
import UIKit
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
        #expect(model.removeMedia(id: "server"))
        #expect(await model.importPastedImages([image]) == .uploaded)
        #expect(uploads == 2)
        model.cleanupMediaStaging()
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
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 80)).pngData { context in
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
