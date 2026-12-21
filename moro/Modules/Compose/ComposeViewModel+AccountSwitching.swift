//
//  ComposeViewModel+AccountSwitching.swift
//  moro
//
//  Temporary per-post account switching, cross-server media re-upload, and multi-account
//  draft restoration for ComposeViewModel.
//

import Foundation
import os

extension ComposeViewModel {
    // MARK: - Initial Account & Defaults

    static func resolveInitialPostingAccount(
        accounts: [ComposePostingAccount],
        globalSessionID: String?,
        currentUserID: String?
    ) -> ComposePostingAccount? {
        if let globalSessionID,
           let match = accounts.first(where: { $0.sessionID == globalSessionID }) {
            return match
        }
        if let currentUserID,
           let match = accounts.first(where: { $0.account.id == currentUserID }) {
            return match
        }
        return accounts.first
    }

    static func defaultVisibility(from privacy: String?) -> MastodonVisibility? {
        switch privacy {
        case "public":
            return .public
        case "unlisted":
            return .unlisted
        case "private", "followers":
            return .followers
        case "direct":
            return .direct
        default:
            return nil
        }
    }

    var postingAccountDefaultVisibility: MastodonVisibility {
        if isUsingAlternatePostingAccount {
            return Self.defaultVisibility(from: selectedPostingAccount?.account.source?.privacy) ?? .public
        }
        return defaultVisibilityFromSettings()
    }

    static func moreRestrictiveVisibility(
        _ lhs: MastodonVisibility,
        _ rhs: MastodonVisibility
    ) -> MastodonVisibility {
        func rank(_ visibility: MastodonVisibility) -> Int {
            switch visibility {
            case .public: return 0
            case .unlisted: return 1
            case .followers: return 2
            case .direct, ._other: return 3
            }
        }
        return rank(lhs) >= rank(rhs) ? lhs : rhs
    }

    var effectiveAutoVisibilityForSelectedAccount: MastodonVisibility {
        let candidate = postingAccountDefaultVisibility
        if let replyFloor = inheritedReplyVisibility {
            return Self.moreRestrictiveVisibility(replyFloor, candidate)
        }
        return candidate
    }

    func resetInstanceLimitsToDefaults() {
        hasLoadedInstanceLimits = false
        imageLimits = nil
        maxCharacters = 500
        maxMediaAttachments = ComposeMediaSelectionPolicy.maximumAttachmentCount
        videoSizeLimit = ComposeMediaSelectionPolicy.defaultVideoSizeLimit
        maxPollOptions = ComposePollPolicy.defaultMaxOptions
        maxPollOptionCharacters = ComposePollPolicy.defaultMaxCharactersPerOption
        pollExpirationRange = ComposePollPolicy.defaultMinExpiration...ComposePollPolicy.defaultMaxExpiration
        pollExpiresIn = ComposePollPolicy.clampedExpiration(pollExpiresIn, within: pollExpirationRange)
    }

    // MARK: - Temporary Account Switching

    /// Attachments that exist only on the previous server (no local bytes for re-uploading)
    /// and therefore require user confirmation to remove before switching posting accounts.
    var remoteOnlyDraftAttachments: [MediaAttachment] {
        mediaAttachments.filter { $0.url.scheme != "temp" && !$0.hasLocalReuploadSource }
    }

    func willRequireRemovingRemoteDraftMedia(
        forSwitchingTo sessionID: String,
        removeRemoteDraftMedia: Bool = false
    ) -> Bool {
        guard canSwitchPostingAccount,
              sessionID != selectedPostingAccount?.sessionID,
              postingAccountChoices.contains(where: { $0.sessionID == sessionID }),
              !removeRemoteDraftMedia else {
            return false
        }
        return !remoteOnlyDraftAttachments.isEmpty
    }

    @discardableResult
    func switchPostingAccount(
        to sessionID: String,
        removeRemoteDraftMedia: Bool = false
    ) async -> ComposeAccountSwitchOutcome {
        let outcome = beginPostingAccountSwitch(to: sessionID, removeRemoteDraftMedia: removeRemoteDraftMedia)
        guard case .switched(let account) = outcome else { return outcome }
        return await finishPostingAccountSwitch(to: account, generation: accountSwitchGeneration)
    }

    // Install identity, target validation and media barriers before exposing an editor to input.
    func beginPostingAccountSwitch(
        to sessionID: String, removeRemoteDraftMedia: Bool = false
    ) -> ComposeAccountSwitchOutcome {
        guard canSwitchPostingAccount else { return .unavailable }
        if sessionID == selectedPostingAccount?.sessionID {
            return .unchanged
        }
        guard let targetAccount = postingAccountChoices.first(where: { $0.sessionID == sessionID }) else {
            return .unavailable
        }
        guard let targetClient = resolveClient(forSessionID: sessionID) else {
            return .unavailable
        }

        let remoteOnlyAttachments = remoteOnlyDraftAttachments
        if !remoteOnlyAttachments.isEmpty && !removeRemoteDraftMedia {
            return .requiresRemovingRemoteDraftMedia(
                targetSessionID: sessionID,
                count: remoteOnlyAttachments.count
            )
        }

        cancelTransientAccountTasks()
        let generation = UUID()
        accountSwitchGeneration = generation
        activeAccountRevision += 1
        accountSwitchMediaFeedback = nil
        publishError = nil
        publishAttempt = nil

        // Keep any previously saved manual/auto draft untouched under its original saving account.
        // Active Share-Extension drafts stay attached so staging ownership is never split across
        // two separate draft records.
        let keepsSharedImportDraft = activeDraftID?.hasPrefix(ComposeDraftStore.sharedDraftIDPrefix) == true
            && !activeSharedImportItemIDs.isEmpty
        if !keepsSharedImportDraft {
            detachActiveDraftIdentity()
        }

        selectedPostingAccount = targetAccount
        apiClient = targetClient

        if removeRemoteDraftMedia {
            let removed = remoteOnlyDraftAttachments
            let removedIDs = Set(removed.map(\.id))
            for attachment in removed {
                mediaUploadStates.removeValue(forKey: attachment.id)
                cleanupStagedFiles(for: attachment)
            }
            mediaAttachments.removeAll { removedIDs.contains($0.id) }
        }

        if !hasManuallyEditedVisibility {
            visibility = effectiveAutoVisibilityForSelectedAccount
        }

        // Update auto-generated reply @mentions when switching posting accounts so local
        // handles gain @sourceHost across instances and the new author is never self-mentioned.
        if isReplyTargetActive, tracksAutomaticReplyPrefix, !replyCanonicalRecipients.isEmpty {
            let nextPrefix = ComposeReplyRecipients.prefix(
                for: replyCanonicalRecipients,
                excludingUsername: targetAccount.account.username,
                excludingHost: targetAccount.instanceHost,
                excludingUserID: targetAccount.account.id,
                targetHost: targetAccount.instanceHost,
                sourceHost: initialSourceHost
            )
            let previousLength = (autoGeneratedReplyPrefix as NSString).length
            let rewritten = ComposeReplyRecipients.rewritingPrefix(
                in: content,
                previousAutoPrefix: autoGeneratedReplyPrefix,
                nextAutoPrefix: nextPrefix
            )
            if rewritten.didRewrite {
                autoGeneratedReplyPrefix = rewritten.autoPrefix
                content = rewritten.content
                let nextLength = (rewritten.autoPrefix as NSString).length
                recordReplyPrefixRewrite(delta: nextLength - previousLength)
            } else if !content.hasPrefix(autoGeneratedReplyPrefix) {
                tracksAutomaticReplyPrefix = false
            }
        }

        // Update reply/quote target ID synchronously before any network suspension so an ID
        // belonging to another server can never be submitted.
        prepareReplyOrQuoteTarget(
            for: targetAccount,
            using: targetClient,
            generation: generation
        )

        // Invalidate previous server media IDs synchronously before any network suspension so
        // an attachment ID belonging to another account/server can never be submitted.
        prepareAttachmentsForTargetAccount()

        resetInstanceLimitsToDefaults()
        if let cachedConfig = instanceMetadataStore.cachedInstance(for: targetClient)?.configuration {
            applyInstanceConfiguration(cachedConfig)
        }

        return .switched(targetAccount)
    }

    @discardableResult
    func finishPostingAccountSwitch(to targetAccount: ComposePostingAccount, generation: UUID) async -> ComposeAccountSwitchOutcome {
        guard generation == accountSwitchGeneration else { return .unchanged }
        let sessionID = targetAccount.sessionID
        let targetClient = apiClient
        await loadInstanceLimits()
        guard generation == accountSwitchGeneration else {
            return .unchanged
        }

        if !isOverMediaLimit, hasPendingUploadMedia {
            startPendingMediaReupload()
        } else {
            syncUploadLiveActivity()
        }

        startAccountMetadataRefresh(
            forSessionID: sessionID,
            using: targetClient,
            generation: generation
        )

        return .switched(targetAccount)
    }

    /// Trims excess attachments to the current server's attachment limit and immediately
    /// begins uploading any deferred attachments.
    func trimMediaToInstanceLimit() {
        guard mediaAttachments.count > maxMediaAttachments else { return }
        let removed = Array(mediaAttachments.dropFirst(maxMediaAttachments))
        mediaAttachments = Array(mediaAttachments.prefix(maxMediaAttachments))
        for attachment in removed {
            mediaUploadStates.removeValue(forKey: attachment.id)
            cleanupStagedFiles(for: attachment)
        }
        syncUploadLiveActivity()
        if !isOverMediaLimit, hasPendingUploadMedia {
            startPendingMediaReupload()
        }
    }

    func startPendingMediaReupload() {
        mediaReuploadTask?.cancel()
        let generation = accountSwitchGeneration
        let client = apiClient
        let taskID = UUID()
        mediaReuploadTaskID = taskID
        mediaReuploadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performPendingMediaReupload(
                using: client,
                generation: generation,
                taskID: taskID
            )
        }
    }

    /// Awaits any active background re-upload task (useful for deterministic testing).
    func waitForPendingMediaReupload() async {
        await mediaReuploadTask?.value
    }

    /// Awaits any active remote reply/quote target lookup task (useful for deterministic testing).
    func waitForRemoteTargetResolution() async {
        await remoteTargetResolutionTask?.value
    }

    func retryRemoteTargetResolution() {
        guard let targetAccount = selectedPostingAccount,
              let targetClient = resolveClient(forSessionID: targetAccount.sessionID),
              isReplyOrQuoteTargetActive else {
            return
        }
        resolvedTargetCache.removeValue(forKey: targetAccount.sessionID)
        prepareReplyOrQuoteTarget(
            for: targetAccount,
            using: targetClient,
            generation: accountSwitchGeneration
        )
    }

    func switchBackToGlobalAccount() async {
        guard let globalSessionID else { return }
        _ = await switchPostingAccount(to: globalSessionID, removeRemoteDraftMedia: false)
    }

    func prepareReplyOrQuoteTarget(
        for targetAccount: ComposePostingAccount,
        using targetClient: MastodonAPI,
        generation: UUID
    ) {
        remoteTargetResolutionTask?.cancel()
        remoteTargetResolutionTask = nil

        guard isReplyOrQuoteTargetActive else {
            remoteTargetResolutionState = .idle
            return
        }

        let sameInstance = isTargetSourceInstance(targetAccount)
        if sameInstance, isReplyTargetActive, let id = initialReplyToID, !id.isEmpty {
            publishReplyToID = id
            remoteTargetResolutionState = .idle
            return
        }

        // Only replies can reuse a previous lookup. Quote permissions belong to the author.
        if isReplyTargetActive, let cached = resolvedTargetCache[targetAccount.sessionID] {
            applyResolvedRemoteTarget(cached, for: targetAccount)
            return
        }

        // Never submit a foreign server's local ID while resolving or if reference is missing.
        if isReplyTargetActive { publishReplyToID = nil }
        if isQuoteTargetActive { publishQuotingID = nil }

        let resolveTarget: @MainActor () async throws -> Status?
        if sameInstance, isQuoteTargetActive, let id = initialQuotingID, !id.isEmpty {
            resolveTarget = {
                let fetched = try await targetClient.fetchStatusDetail(id: id)
                return fetched.displayStatus.id == id ? fetched : nil
            }
        } else if let reference = originalStatus?.displayStatus {
            resolveTarget = { await RemoteStatusResolver.resolveStatus(reference, using: targetClient) }
        } else {
            remoteTargetResolutionState = .failed(host: targetAccount.instanceHost)
            return
        }

        remoteTargetResolutionState = .resolving(host: targetAccount.instanceHost)
        remoteTargetResolutionTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.accountSwitchGeneration == generation else { return }
            do {
                let resolved = try await resolveTarget()
                guard !Task.isCancelled, self.accountSwitchGeneration == generation else { return }
                guard let resolvedStatus = resolved?.displayStatus else {
                    self.remoteTargetResolutionState = .failed(host: targetAccount.instanceHost)
                    return
                }
                self.resolvedTargetCache[targetAccount.sessionID] = resolvedStatus
                self.applyResolvedRemoteTarget(resolvedStatus, for: targetAccount)
            } catch {
                guard !Task.isCancelled, self.accountSwitchGeneration == generation else { return }
                AppLogger.error("Failed to resolve remote compose target on \(targetAccount.instanceHost): \(error)")
                self.remoteTargetResolutionState = .failed(host: targetAccount.instanceHost)
            }
        }
    }

    private func applyResolvedRemoteTarget(_ resolvedStatus: Status, for targetAccount: ComposePostingAccount) {
        let canonical = resolvedStatus.displayStatus
        if isReplyTargetActive {
            if let raw = canonical.visibility, let limit = MastodonVisibility(rawValue: raw) {
                inheritedReplyVisibility = Self.moreRestrictiveVisibility(inheritedReplyVisibility ?? limit, limit)
                visibility = Self.moreRestrictiveVisibility(visibility, limit)
            }
            publishReplyToID = canonical.id
            remoteTargetResolutionState = .resolved(statusID: canonical.id)
        } else if isQuoteTargetActive {
            let quoteInfo = QuoteButtonInfo.forStatus(canonical, currentUserID: targetAccount.account.id)
            if !quoteInfo.isEnabled {
                publishQuotingID = nil
                remoteTargetResolutionState = .quoteDisallowed
            } else {
                publishQuotingID = canonical.id
                remoteTargetResolutionState = .resolved(statusID: canonical.id)
            }
        }
    }

    private func performPendingMediaReupload(
        using client: MastodonAPI,
        generation: UUID,
        taskID: UUID
    ) async {
        defer {
            if mediaReuploadTaskID == taskID {
                mediaReuploadTask = nil
                mediaReuploadTaskID = nil
            }
        }

        let pendingIDs = mediaAttachments.compactMap { attachment -> String? in
            guard case .pendingUpload = attachment.uploadState else { return nil }
            return attachment.id
        }

        for attachmentID in pendingIDs {
            guard !Task.isCancelled,
                  generation == accountSwitchGeneration,
                  !isOverMediaLimit,
                  !isPublishing,
                  !hasPublished else { return }
            guard let index = mediaAttachments.firstIndex(where: { $0.id == attachmentID }),
                  case .pendingUpload = mediaAttachments[index].uploadState else { continue }

            let attachment = mediaAttachments[index]
            guard attachment.hasLocalReuploadSource else {
                // Unstarted shared-import placeholder; let the shared import loop handle it.
                continue
            }

            updateMediaUploadState(id: attachmentID, state: .uploading(progress: 0.05))

            let preparedPayload: (data: Data, mimeType: String)?
            if attachment.type == "video" {
                preparedPayload = await prepareVideoPayloadForCurrentServer(
                    attachment: attachment,
                    attachmentID: attachmentID,
                    generation: generation
                )
            } else if let data = attachment.sourceUploadData, let mimeType = attachment.sourceMimeType {
                preparedPayload = (data, mimeType)
            } else if let url = attachment.localSourceURL,
                      let mimeType = attachment.localSourceMimeType,
                      let data = await loadDataFromDisk(url) {
                preparedPayload = (data, mimeType)
            } else {
                preparedPayload = nil
            }

            guard !Task.isCancelled, generation == accountSwitchGeneration else { return }

            guard let payload = preparedPayload else {
                if mediaAttachments.contains(where: { $0.id == attachmentID }),
                   case .uploading = mediaUploadStates[attachmentID] {
                    updateMediaUploadState(id: attachmentID, state: .failed(error: nil))
                    if accountSwitchMediaFeedback == nil {
                        accountSwitchMediaFeedback = .retryUnavailable
                    }
                }
                continue
            }

            let result = await uploadTemporaryAttachment(
                tempID: attachmentID,
                data: payload.data,
                mimeType: payload.mimeType,
                client: client,
                generation: generation
            )
            if result == .stale { return }
            if result == .failed, accountSwitchMediaFeedback == nil {
                accountSwitchMediaFeedback = .upload
            }
        }
    }

    func prepareVideoPayloadForCurrentServer(
        attachment: MediaAttachment,
        attachmentID: String,
        generation: UUID
    ) async -> (data: Data, mimeType: String)? {
        if let localURL = attachment.localSourceURL,
           let localMime = attachment.localSourceMimeType,
           let fileSize = fileSizeOnDisk(localURL),
           fileSize <= videoSizeLimit,
           let data = await loadDataFromDisk(localURL) {
            return (data, localMime)
        }

        if let data = attachment.sourceUploadData,
           let mime = attachment.sourceMimeType,
           data.count <= videoSizeLimit {
            return (data, mime)
        }

        guard let sourceURL = attachment.originalVideoURL ?? attachment.localSourceURL else {
            updateMediaUploadState(
                id: attachmentID,
                state: .failed(error: ComposeMediaProcessor.ProcessingError.videoTooLarge)
            )
            accountSwitchMediaFeedback = .videoTooLarge
            return nil
        }

        let sourceMime = attachment.localSourceMimeType ?? attachment.sourceMimeType ?? "video/mp4"
        do {
            let reencoded = try await ComposeMediaProcessor.shared.prepareVideoFile(
                at: sourceURL,
                mimeType: sourceMime,
                sizeLimit: videoSizeLimit
            )
            guard !Task.isCancelled, generation == accountSwitchGeneration else { return nil }
            let newLocalURL = await stageUploadDataToDisk(
                reencoded.uploadData,
                mimeType: reencoded.uploadMimeType
            )
            guard !Task.isCancelled, generation == accountSwitchGeneration else {
                if let newLocalURL { try? FileManager.default.removeItem(at: newLocalURL) }
                return nil
            }
            if let index = mediaAttachments.firstIndex(where: { $0.id == attachmentID }) {
                if let oldLocal = mediaAttachments[index].localSourceURL,
                   oldLocal != mediaAttachments[index].originalVideoURL {
                    try? FileManager.default.removeItem(at: oldLocal)
                }
                mediaAttachments[index].localSourceURL = newLocalURL
                mediaAttachments[index].localSourceMimeType = reencoded.uploadMimeType
                mediaAttachments[index].sourceUploadData = nil
                mediaAttachments[index].sourceMimeType = nil
            } else if let newLocalURL {
                try? FileManager.default.removeItem(at: newLocalURL)
                return nil
            }
            return (reencoded.uploadData, reencoded.uploadMimeType)
        } catch is CancellationError {
            return nil
        } catch ComposeMediaProcessor.ProcessingError.videoTooLarge {
            guard !Task.isCancelled, generation == accountSwitchGeneration else { return nil }
            updateMediaUploadState(
                id: attachmentID,
                state: .failed(error: ComposeMediaProcessor.ProcessingError.videoTooLarge)
            )
            accountSwitchMediaFeedback = .videoTooLarge
            return nil
        } catch {
            guard !Task.isCancelled, generation == accountSwitchGeneration else { return nil }
            updateMediaUploadState(id: attachmentID, state: .failed(error: error))
            if accountSwitchMediaFeedback == nil {
                accountSwitchMediaFeedback = .fileRead
            }
            return nil
        }
    }

    private func prepareAttachmentsForTargetAccount() {
        guard !mediaAttachments.isEmpty else { return }
        var updatedStates: [String: MediaAttachment.UploadState] = [:]
        mediaAttachments = mediaAttachments.map { existing in
            // Unstarted local import reservations (e.g. PhotosPicker still decoding) have not
            // touched the previous server yet; preserve their reservation ID so the in-flight
            // preparation populates and uploads directly to the newly selected account.
            if existing.url.scheme == "temp",
               !existing.hasLocalReuploadSource,
               existing.sharedImportItemID == nil {
                updatedStates[existing.id] = existing.uploadState
                return existing
            }
            let tempID = UUID().uuidString
            var next = MediaAttachment(
                id: tempID,
                url: URL(string: "temp://\(tempID)")!,
                previewURL: nil,
                type: existing.type,
                description: existing.description,
                focus: existing.focus,
                originalDescription: nil,
                originalFocus: nil,
                uploadState: .pendingUpload,
                previewImage: existing.previewImage,
                sourceUploadData: existing.sourceUploadData,
                sourceMimeType: existing.sourceMimeType
            )
            next.pasteDigest = existing.pasteDigest
            next.localSourceURL = existing.localSourceURL
            next.localSourceMimeType = existing.localSourceMimeType
            next.originalVideoURL = existing.originalVideoURL
            next.sharedImportItemID = existing.sharedImportItemID
            next.sharedImportAttachmentID = existing.sharedImportAttachmentID
            updatedStates[tempID] = .pendingUpload
            return next
        }
        mediaUploadStates = updatedStates
    }

    // MARK: - Multi-Account Draft Restoration

    @discardableResult
    func restoreDraft(_ draft: ComposeDraft) async -> DraftRestoreResult {
        guard !isPublishing, !hasPublished else { return .restored }

        let previousAttachments = mediaAttachments

        if draftMatchesCurrentlySelectedAccount(draft) || (availablePostingAccounts.isEmpty && postingSessionID == nil) {
            cancelTransientAccountTasks()
            accountSwitchGeneration = UUID()
            accountSwitchMediaFeedback = nil
            publishError = nil
            for attachment in previousAttachments {
                cleanupStagedFiles(for: attachment)
            }
            applyRestoredDraft(draft)
            hasManuallyEditedVisibility = true
            syncUploadLiveActivity()
            return .restored
        }

        if !isEditContext,
           let ownerAccount = matchingPostingAccount(for: draft) {
            guard let targetClient = resolveClient(forSessionID: ownerAccount.sessionID) else {
                return .switchFailed
            }

            cancelTransientAccountTasks()
            let generation = UUID()
            accountSwitchGeneration = generation
            activeAccountRevision += 1
            accountSwitchMediaFeedback = nil
            publishError = nil
            for attachment in previousAttachments {
                cleanupStagedFiles(for: attachment)
            }

            selectedPostingAccount = ownerAccount
            apiClient = targetClient

            resetInstanceLimitsToDefaults()
            if let cachedConfig = instanceMetadataStore.cachedInstance(for: targetClient)?.configuration {
                applyInstanceConfiguration(cachedConfig)
            }

            applyRestoredDraft(draft)
            hasManuallyEditedVisibility = true
            syncUploadLiveActivity()

            await loadInstanceLimits()
            if generation == accountSwitchGeneration {
                startAccountMetadataRefresh(
                    forSessionID: ownerAccount.sessionID,
                    using: targetClient,
                    generation: generation
                )
            }
            return .restoredWithAccountSwitch(ownerAccount)
        }

        // A removed owner's reply or quote must never silently turn into a standalone post.
        guard draft.target.kind == .newPost else { return .switchFailed }
        // Only recover portable text and polls. Leave the original draft untouched.
        cancelTransientAccountTasks()
        accountSwitchGeneration = UUID()
        accountSwitchMediaFeedback = nil
        publishError = nil
        for attachment in previousAttachments {
            cleanupStagedFiles(for: attachment)
        }

        let omittedMediaCount = draft.payload.mediaAttachments.count
        let sanitizedPayload: ComposeDraftPayload
        if omittedMediaCount > 0 {
            sanitizedPayload = ComposeDraftPayload(
                content: draft.payload.content,
                contentWarning: draft.payload.contentWarning,
                isContentWarningActive: draft.payload.isContentWarningActive,
                visibility: draft.payload.visibility,
                mediaAttachments: [],
                isPollActive: draft.payload.isPollActive,
                pollOptions: draft.payload.pollOptions,
                pollMultiple: draft.payload.pollMultiple,
                pollExpiresIn: draft.payload.pollExpiresIn,
                isSchedulingEnabled: draft.payload.isSchedulingEnabled,
                scheduledAt: draft.payload.scheduledAt,
                selectedLanguageCode: draft.payload.selectedLanguageCode,
                quotePolicyRawValue: draft.payload.quotePolicyRawValue
            )
        } else {
            sanitizedPayload = draft.payload
        }
        let sanitizedDraft = ComposeDraft(
            id: draft.id,
            accountID: draft.accountID,
            sessionID: draft.sessionID,
            category: draft.category,
            target: ComposeDraftTarget(kind: .newPost),
            payload: sanitizedPayload,
            createdAt: draft.createdAt,
            updatedAt: draft.updatedAt,
            publishAttempt: nil,
            sharedImportItemIDs: nil
        )
        applyRestoredDraft(sanitizedDraft)
        detachActiveDraftIdentity()
        publishAttempt = nil
        hasManuallyEditedVisibility = true
        syncUploadLiveActivity()
        return .restoredFromSignedOutAccount(omittedMediaCount: omittedMediaCount)
    }

    func draftMatchesCurrentlySelectedAccount(_ draft: ComposeDraft) -> Bool {
        if let draftSessionID = draft.sessionID, !draftSessionID.isEmpty,
           let currentSessionID = postingSessionID, !currentSessionID.isEmpty {
            return draftSessionID == currentSessionID
        }
        if let accountID = draft.accountID,
           availablePostingAccounts.filter({ $0.account.id == accountID }).count > 1 {
            return false
        }
        return draft.accountID == effectiveUserID
    }

    func matchingPostingAccount(for draft: ComposeDraft) -> ComposePostingAccount? {
        if let draftSessionID = draft.sessionID, !draftSessionID.isEmpty {
            return availablePostingAccounts.first { $0.sessionID == draftSessionID }
        }
        if let accountID = draft.accountID {
            let matching = availablePostingAccounts.filter { $0.account.id == accountID }
            return matching.count == 1 ? matching.first : nil
        }
        return nil
    }

    // MARK: - Client & Metadata Helpers

    private func resolveClient(forSessionID sessionID: String) -> MastodonAPI? {
        if sessionID == globalSessionID {
            return initialAPIClient
        }
        return accountSwitching.makeClient(sessionID)
    }

    private func startAccountMetadataRefresh(
        forSessionID sessionID: String,
        using client: MastodonAPI,
        generation: UUID
    ) {
        accountRefreshTask?.cancel()
        accountRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let refreshed = try? await client.verifyCredentials() else { return }
            guard !Task.isCancelled,
                  self.accountSwitchGeneration == generation,
                  !self.isPublishing,
                  !self.hasPublished else { return }
            if let index = self.availablePostingAccounts.firstIndex(where: { $0.sessionID == sessionID }) {
                self.availablePostingAccounts[index].account = refreshed
            }
            if self.selectedPostingAccount?.sessionID == sessionID {
                self.selectedPostingAccount?.account = refreshed
                if !self.hasManuallyEditedVisibility {
                    self.visibility = self.effectiveAutoVisibilityForSelectedAccount
                }
            }
            self.accountSwitching.onAccountMetadataRefreshed?(sessionID, refreshed)
        }
    }

    // MARK: - Temporary Disk Media Staging

    func stageUploadDataToDisk(_ data: Data, mimeType: String) async -> URL? {
        let directory = mediaStagingDirectory
        let stagingFlag = hasCreatedMediaStagingDirectory
        let ext = Self.fileExtension(forMimeType: mimeType)
        let targetURL = directory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        return await Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                stagingFlag.withLock { $0 = true }
                try data.write(to: targetURL, options: .atomic)
                return targetURL
            } catch {
                return nil
            }
        }.value
    }

    func stageOriginalVideoToDisk(from sourceURL: URL) async -> URL? {
        let directory = mediaStagingDirectory
        let stagingFlag = hasCreatedMediaStagingDirectory
        let ext = sourceURL.pathExtension.isEmpty ? "mp4" : sourceURL.pathExtension
        let targetURL = directory.appendingPathComponent("orig-\(UUID().uuidString).\(ext)")
        return await Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                stagingFlag.withLock { $0 = true }
                if FileManager.default.fileExists(atPath: targetURL.path) {
                    try FileManager.default.removeItem(at: targetURL)
                }
                try FileManager.default.copyItem(at: sourceURL, to: targetURL)
                return targetURL
            } catch {
                return nil
            }
        }.value
    }

    func loadDataFromDisk(_ url: URL) async -> Data? {
        await Task.detached(priority: .utility) {
            try? Data(contentsOf: url)
        }.value
    }

    func cleanupStagedFiles(for attachment: MediaAttachment) {
        if let localURL = attachment.localSourceURL {
            try? FileManager.default.removeItem(at: localURL)
        }
        if let originalURL = attachment.originalVideoURL,
           originalURL != attachment.localSourceURL {
            try? FileManager.default.removeItem(at: originalURL)
        }
    }

    private func fileSizeOnDisk(_ url: URL) -> Int? {
        try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    }

    private nonisolated static func fileExtension(forMimeType mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        default: return "jpg"
        }
    }
}
