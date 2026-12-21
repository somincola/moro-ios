import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// Imports are owned by the same session throughout sheet, dock and minimized presentations.
extension ComposeLiveSession {
    /// A server change must stop the previous shared-file loop before replacing media IDs.
    func switchAuthor(
        to sessionID: String, removeRemoteDraftMedia: Bool
    ) async -> (outcome: ComposeAccountSwitchOutcome, restartImports: Bool) {
        let previousImport = sharedImportTask
        let hadSharedImport = !viewModel.activeSharedImportItemIDs.isEmpty
        if previousImport != nil {
            sharedImportInterrupted = false
            viewModel.cancelSharedImports()
            previousImport?.cancel()
            await previousImport?.value
        }

        guard !isTornDown else { return (.unavailable, false) }
        let outcome = await viewModel.switchPostingAccount(
            to: sessionID,
            removeRemoteDraftMedia: removeRemoteDraftMedia
        )

        guard !isTornDown else { return (.unavailable, false) }
        if case .switched = outcome {
            publishFailureMessage = nil
            publishDraftSaved = nil
            mediaImportFeedback = nil
            attemptedSharedImportIDs.removeAll()
        } else if case .unavailable = outcome {
            AppFeedbackCenter.shared.showError(MoroL10n.Compose.accountSwitchFailed)
        }
        return (outcome, hadSharedImport && viewModel.hasPendingSharedMedia)
    }

    func nextPendingSharedImport() -> SharedComposeAttachmentImportPayload? {
        let pending = draftStore.pendingSharedStagingItems().filter { item in
            guard !attemptedSharedImportIDs.contains(item.id) else { return false }
            if viewModel.activeSharedImportItemIDs.contains(item.id) {
                return true
            }
            guard item.matches(accountID: viewModel.sharedImportAccountID,
                               sessionID: viewModel.postingSessionID) else { return false }
            let owner = draftStore.draftOwningSharedImport(item.id)
            return owner == nil || (owner?.accountID == viewModel.sharedImportAccountID
                && (owner?.sessionID == nil || owner?.sessionID == viewModel.postingSessionID)
                && owner?.id == viewModel.activeDraftID)
        }
        guard let item = pending.first(where: { $0.id == SharedComposeHandoff.shared.requestedItemID }) ?? pending.first else { return nil }
        return SharedComposeAttachmentImportPayload(stagingItemID: item.id, sourceApplication: item.sourceApplication,
            attachments: item.attachments, text: item.payload.content)
    }

    func importPhotos(_ newValue: [PhotosPickerItem]) {
        guard !isTornDown, !viewModel.isPublishing, !newValue.isEmpty else { return }
        mediaImportFeedback = nil
        let types = newValue.map(Self.mediaType(for:))
        guard !viewModel.wouldBreakVideoRule(adding: types) else {
            showMediaImportFeedback(.failed(.videoMustBeAlone))
            return
        }
        let acceptedItems = Array(
            newValue.prefix(viewModel.remainingMediaAttachmentSlots)
        )
        let reservationIDs = viewModel.reserveMediaImports(
            types: Array(types.prefix(acceptedItems.count)))
        guard !reservationIDs.isEmpty else { return }

        let taskID = UUID()
        photoImportTasks[taskID] = Task { @MainActor [self] in
            defer { photoImportTasks.removeValue(forKey: taskID) }
            await handlePhotoSelections(
                acceptedItems,
                reservationIDs: reservationIDs
            )
        }
    }

    nonisolated private static func mediaType(for item: PhotosPickerItem) -> String {
        // Live Photos can also advertise a movie representation; keep their still image.
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .image) }) { return "image" }
        return item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) ? "video" : "image"
    }

    private func handlePhotoSelections(
        _ items: [PhotosPickerItem],
        reservationIDs: [String]
    ) async {
        let imports = Array(zip(items, reservationIDs))
        let viewModel = viewModel
        var firstFailure: ComposeViewModel.MediaImportOutcome?

        // Loading several ProRAW/full-resolution assets as Data at once can create a large
        // transient memory spike. Process at most two selections concurrently while the
        // reservation placeholders keep all four chosen positions visible and stable.
        for batchStart in stride(
            from: 0,
            to: imports.count,
            by: ComposeMediaSelectionPolicy.maximumConcurrentImports
        ) {
            let batchEnd = min(
                batchStart + ComposeMediaSelectionPolicy.maximumConcurrentImports,
                imports.count
            )
            let batch = imports[batchStart..<batchEnd]

            await withTaskGroup(of: ComposeViewModel.MediaImportOutcome.self) { group in
                for (item, reservationID) in batch {
                    group.addTask {
                        do {
                            if Self.mediaType(for: item) == "video" {
                                guard let video = try await item.loadTransferable(type: ComposePickedVideo.self) else {
                                    await viewModel.cancelPhotoImportReservation(id: reservationID)
                                    return .failed(.fileRead)
                                }
                                defer { video.removeTemporaryFile() }
                                return await viewModel.importVideoFile(
                                    at: video.url, mimeType: video.mimeType, reservationID: reservationID)
                            }
                            guard let data = try await item.loadTransferable(type: Data.self) else {
                                await viewModel.cancelPhotoImportReservation(id: reservationID)
                                return .failed(.imageProcessing)
                            }
                            return await viewModel.importPhotoData(
                                data,
                                reservationID: reservationID
                            )
                        } catch is CancellationError {
                            await viewModel.cancelPhotoImportReservation(id: reservationID)
                            return .cancelled
                        } catch {
                            await viewModel.cancelPhotoImportReservation(id: reservationID)
                            return .failed(Self.mediaType(for: item) == "video" ? .fileRead : .imageProcessing)
                        }
                    }
                }

                for await outcome in group {
                    if case .failed = outcome, firstFailure == nil {
                        firstFailure = outcome
                    }
                }
            }
        }

        if let firstFailure {
            showMediaImportFeedback(firstFailure)
        }
    }

    func showMediaImportFeedback(_ outcome: ComposeViewModel.MediaImportOutcome) {
        guard case .failed(let failure) = outcome else {
            if outcome == .uploaded { mediaImportFeedback = nil }
            return
        }
        let message: String = switch failure {
        case .imageProcessing:
            MoroL10n.Compose.toastImageProcessFailed
        case .attachmentLimit:
            MoroL10n.ComposeMedia.pasteLimit(viewModel.maxMediaAttachments)
        case .pollConflict:
            MoroL10n.Compose.toastPollMediaConflict
        case .imageNotAccepted:
            MoroL10n.ComposeMedia.imageNotAccepted
        case .duplicateImage:
            MoroL10n.ComposeMedia.duplicateImage
        case .fileAccess:
            MoroL10n.Compose.toastFileAccessFailed
        case .fileRead:
            MoroL10n.Compose.toastFileReadFailed
        case .upload:
            MoroL10n.Compose.toastMediaUploadFailed
        case .retryUnavailable:
            MoroL10n.Compose.toastMediaCannotRetry
        case .videoMustBeAlone:
            MoroL10n.Compose.toastVideoMustBeAlone
        case .videoTooLarge:
            MoroL10n.Compose.toastVideoTooLarge
        }
        mediaImportFeedback = AppFeedbackMessage(kind: failure == .retryUnavailable ? .info : .error, text: message)
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}
