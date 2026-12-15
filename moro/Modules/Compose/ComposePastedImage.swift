import CryptoKit
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// One pasteboard item can advertise GIF, PNG and JPEG renditions of the same image.
@MainActor
struct ComposePastedImage {
    let typeIdentifier: String
    private let provider: NSItemProvider

    init?(_ provider: NSItemProvider) {
        let types = provider.registeredContentTypes(conformingTo: .image)
        guard let type = types.first(where: { $0.conforms(to: .gif) }) ?? types.first else { return nil }
        self.provider = provider
        typeIdentifier = type.identifier
    }

    func data() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, error in
                if let data {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? ComposeMediaProcessor.ProcessingError.invalidImage)
                }
            }
        }
    }
}

extension ComposeMediaProcessor {
    func preparePaste(_ data: Data) throws -> (media: PreparedMedia, digest: Data) {
        try Task.checkCancellation()
        let digest = Data(SHA256.hash(data: data))
        // Inspect the bytes. Providers can advertise a generic image even for a GIF.
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetType(source) as String? == UTType.gif.identifier {
            let media = try prepareImportedData(data, mimeType: "image/gif", mediaType: "image")
            guard media.previewImage != nil else { throw ProcessingError.invalidImage }
            return (media, digest)
        }
        return (try preparePhotoData(data), digest)
    }
}

extension ComposeViewModel {
    func acceptsPastedImage(_ data: Data, mimeType: String) -> Bool {
        if let limit = imageLimits?.imageSizeLimit, limit > 0, data.count > limit { return false }
        if let types = imageLimits?.supportedMimeTypes, !types.isEmpty {
            return types.contains { $0.lowercased() == mimeType || $0 == "image/*" }
        }
        return true
    }

    func importPastedImages(_ images: [ComposePastedImage]) async -> MediaImportOutcome {
        guard !images.isEmpty, !isPublishing, !hasPublished, isEditingSourceReady else { return .cancelled }
        guard !isPollActive else { return .failed(.pollConflict) }
        guard !hasVideoAttachment else { return .failed(.videoMustBeAlone) }
        guard images.count <= remainingMediaAttachmentSlots else { return .failed(.attachmentLimit) }

        let generation = accountSwitchGeneration
        let ids = reservePhotoImports(count: images.count)
        pendingPasteIDs.formUnion(ids)
        defer { pendingPasteIDs.subtract(ids) }
        if !hasLoadedInstanceLimits { await loadInstanceLimits() }

        // Keep order, bound memory to one provider transfer, and reserve all slots
        // before suspension so a second paste or picker cannot overbook the post.
        var result: MediaImportOutcome = .cancelled
        for (image, id) in zip(images, ids) {
            guard generation == accountSwitchGeneration else { return .cancelled }
            guard pendingPasteIDs.contains(id), mediaAttachment(id: id) != nil else { continue }
            guard !isOverMediaLimit, !isPollActive, !Task.isCancelled else {
                cancelPhotoImportReservation(id: id)
                result = Task.isCancelled ? .cancelled : .failed(isPollActive ? .pollConflict : .attachmentLimit)
                continue
            }
            do {
                let data = try await image.data()
                guard pendingPasteIDs.contains(id), mediaAttachment(id: id) != nil else { continue }
                let (media, digest) = try await ComposeMediaProcessor.shared.preparePaste(data)
                guard generation == accountSwitchGeneration, pendingPasteIDs.contains(id),
                      let index = mediaAttachments.firstIndex(where: { $0.id == id }) else { continue }
                guard !mediaAttachments.contains(where: { $0.pasteDigest == digest }) else {
                    cancelPhotoImportReservation(id: id)
                    result = .failed(.duplicateImage)
                    continue
                }
                guard acceptsPastedImage(media.uploadData, mimeType: media.uploadMimeType) else {
                    cancelPhotoImportReservation(id: id)
                    result = .failed(.imageNotAccepted)
                    continue
                }
                mediaAttachments[index].pasteDigest = digest
                let outcome = await importPreparedMedia(media, reservationID: id)
                if case .failed = result { continue }
                result = outcome
            } catch {
                guard pendingPasteIDs.contains(id), mediaAttachment(id: id) != nil else { continue }
                cancelPhotoImportReservation(id: id)
                result = Task.isCancelled ? .cancelled : .failed(.imageProcessing)
            }
        }
        return result
    }
}
