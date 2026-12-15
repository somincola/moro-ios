import CryptoKit
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// A provider may finish before instance discovery or before an earlier upload.
/// Keep just a protected temporary file until this explicit paste is consumed.
private nonisolated final class PasteFile: Sendable {
    let url: URL

    init(_ data: Data) throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("moro-paste-\(UUID())")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

@MainActor
final class ComposePastedImage {
    let typeIdentifier: String
    private let provider: NSItemProvider
    private let progress: Progress
    private var transfer: Task<PasteFile, Error>?

    init?(_ provider: NSItemProvider) {
        let types = provider.registeredContentTypes(conformingTo: .image)
        guard let type = [.gif, .webP, .png].first(where: { types.contains($0) })
            ?? types.first(where: { !$0.conforms(to: .svg) }) ?? types.first else { return nil }
        self.provider = provider
        typeIdentifier = type.identifier

        // Begin inside UITextView.paste(_:), never in a later task or after a network wait.
        let (stream, continuation) = AsyncThrowingStream<PasteFile, Error>.makeStream()
        progress = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
            do {
                guard let data else { throw error ?? ComposeMediaProcessor.ProcessingError.invalidImage }
                continuation.yield(try PasteFile(data))
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        transfer = Task.detached(priority: .userInitiated) {
            for try await file in stream { return file }
            throw CancellationError()
        }
    }

    nonisolated deinit {
        progress.cancel()
        transfer?.cancel()
    }

    func cancel() {
        progress.cancel()
        transfer?.cancel()
        transfer = nil
    }

    func data() async throws -> Data {
        guard let transfer else { throw CancellationError() }
        let progress = self.progress
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let file = try await transfer.value
            try Task.checkCancellation()
            return try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: file.url, options: .mappedIfSafe)
            }.value
        } onCancel: {
            transfer.cancel()
            progress.cancel()
        }
    }
}

extension ComposeMediaProcessor {
    func preparePaste(_ data: Data) throws -> (media: PreparedMedia, digest: Data) {
        try Task.checkCancellation()
        let digest = Data(SHA256.hash(data: data))
        // Inspect the bytes. Providers can advertise a generic image even for a GIF.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), !type.conforms(to: .svg) else {
            throw ProcessingError.invalidImage
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let preserve = type == .gif || CGImageSourceGetCount(source) > 1
            || properties?[kCGImagePropertyHasAlpha] as? Bool == true
        if preserve, let mime = type.preferredMIMEType, mime.hasPrefix("image/") {
            let media = try prepareImportedData(data, mimeType: mime, mediaType: "image")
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

    func startPaste(_ images: [ComposePastedImage], completion: @escaping (MediaImportOutcome) -> Void) {
        let activeCount = pasteTasks.values.reduce(0) { $0 + $1.images.count }
        guard activeCount + images.count <= ComposeMediaSelectionPolicy.largestSupportedAttachmentCount else {
            completion(.failed(.attachmentLimit))
            return
        }
        let id = UUID()
        let generation = accountSwitchGeneration
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled, generation == self.accountSwitchGeneration else { return }
            defer { self.pasteTasks[id] = nil }
            let outcome = await self.importPastedImages(images)
            guard !Task.isCancelled, generation == self.accountSwitchGeneration else { return }
            completion(outcome)
        }
        pasteTasks[id] = (task, images)
    }

    func importPastedImages(_ images: [ComposePastedImage]) async -> MediaImportOutcome {
        guard !images.isEmpty, !isPublishing, !hasPublished, isEditingSourceReady else { return .cancelled }
        let generation = accountSwitchGeneration
        if !hasLoadedInstanceLimits { await loadInstanceLimits() }
        guard generation == accountSwitchGeneration, !Task.isCancelled, !isPublishing, !hasPublished,
              isEditingSourceReady else { return .cancelled }
        guard !isPollActive else { return .failed(.pollConflict) }
        guard !hasVideoAttachment else { return .failed(.videoMustBeAlone) }
        guard images.count <= remainingMediaAttachmentSlots else { return .failed(.attachmentLimit) }

        // Reserve the complete batch atomically against the current account's limits.
        let ids = reservePhotoImports(count: images.count)
        pendingPasteIDs.formUnion(ids)
        defer { pendingPasteIDs.subtract(ids) }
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
                try Task.checkCancellation()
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
                if outcome == .uploaded, wouldBreakVideoRule(adding: []) {
                    result = .failed(.videoMustBeAlone)
                    continue
                }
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
