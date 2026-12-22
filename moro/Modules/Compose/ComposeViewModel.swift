//
//  ComposeViewModel.swift
//  moro
//
//  Manages compose view state for posting new statuses, replies, quotes, and edits.
//

import Foundation
import Combine
import SwiftUI
import os

nonisolated enum ComposeMediaSelectionPolicy {
    /// Mastodon's limit, used until (or unless) the instance reports its own.
    static let maximumAttachmentCount = 4
    /// Guards the layout against an implausible instance value.
    static let largestSupportedAttachmentCount = 20
    static let maximumConcurrentImports = 2

    /// The instance's `configuration.statuses.max_media_attachments`, sanitized.
    static func attachmentLimit(reportedByInstance value: Int?) -> Int {
        guard let value, value > 0 else { return maximumAttachmentCount }
        return min(value, largestSupportedAttachmentCount)
    }

    static func remainingSlots(existingCount: Int, limit: Int = maximumAttachmentCount) -> Int {
        max(0, limit - max(0, existingCount))
    }

    static func acceptedSelectionCount(
        requestedCount: Int, existingCount: Int, limit: Int = maximumAttachmentCount
    ) -> Int {
        min(max(0, requestedCount), remainingSlots(existingCount: existingCount, limit: limit))
    }

    /// Mastodon's default `video_size_limit`, used until the instance reports its own.
    static let defaultVideoSizeLimit = 99 * 1024 * 1024

    static func videoSizeLimit(reportedByInstance value: Int?) -> Int {
        guard let value, value > 0 else { return defaultVideoSizeLimit }
        return value
    }

    // Mastodon's post validation uses audio_or_video?, distinct from video_or_gifv?.
    static func isVideo(_ mediaType: String) -> Bool { mediaType == "video" || mediaType == "audio" }

    /// Mastodon accepts at most one video per post, and never together with other media.
    static func breaksVideoRule(existingTypes: [String], addingTypes: [String]) -> Bool {
        let all = existingTypes + addingTypes
        return all.count > 1 && all.contains(where: isVideo)
    }
}

nonisolated enum ComposePollPolicy {
    static let minimumOptionCount = 2
    /// Mastodon's default `max_options`, used until (or unless) the instance reports its own.
    static let defaultMaxOptions = 4
    /// Guards the compose UI against an implausible instance value.
    static let largestSupportedOptions = 20
    /// Mastodon's default `max_characters_per_option`.
    static let defaultMaxCharactersPerOption = 50
    /// Mastodon's default `min_expiration` (5 minutes).
    static let defaultMinExpiration = 300
    /// Mastodon's default `max_expiration` (~30 days).
    static let defaultMaxExpiration = 2_629_746

    static func maxOptions(reportedByInstance value: Int?) -> Int {
        guard let value, value >= minimumOptionCount else { return defaultMaxOptions }
        return min(value, largestSupportedOptions)
    }

    static func maxCharactersPerOption(reportedByInstance value: Int?) -> Int {
        guard let value, value > 0 else { return defaultMaxCharactersPerOption }
        return value
    }

    static func expirationRange(minReported: Int?, maxReported: Int?) -> ClosedRange<Int> {
        let minValue = (minReported.flatMap { $0 > 0 ? $0 : nil }) ?? defaultMinExpiration
        let maxValue = (maxReported.flatMap { $0 > 0 ? $0 : nil }) ?? defaultMaxExpiration
        guard minValue <= maxValue else { return defaultMinExpiration...defaultMaxExpiration }
        return minValue...maxValue
    }

    static func availableExpirationOptions(within range: ClosedRange<Int>) -> [PollExpirationOption] {
        PollExpirationOption.allCases.filter { range.contains($0.seconds) }
    }

    static func clampedExpiration(_ seconds: Int, within range: ClosedRange<Int>) -> Int {
        if range.contains(seconds) { return seconds }
        let presets = availableExpirationOptions(within: range)
        if let nearest = presets.min(by: { abs($0.seconds - seconds) < abs($1.seconds - seconds) }) {
            return nearest.seconds
        }
        return min(max(seconds, range.lowerBound), range.upperBound)
    }
}

@MainActor
final class ComposeViewModel: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {
        if hasCreatedMediaStagingDirectory.withLock({ $0 }) {
            let directory = mediaStagingDirectory
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.removeItem(at: directory)
            }
        }
    }

    // MARK: - Compose Context
    
    enum ComposeContext: Hashable {
        case newPost
        case reply(to: Status?)
        case quote(original: Status?)
        case edit(status: Status)
        
        func hash(into hasher: inout Hasher) {
            switch self {
            case .newPost:
                hasher.combine("newPost")
            case .reply(let status):
                hasher.combine("reply")
                hasher.combine(status?.id)
            case .quote(let status):
                hasher.combine("quote")
                hasher.combine(status?.id)
            case .edit(let status):
                hasher.combine("edit")
                hasher.combine(status.id)
            }
        }
        
        static func == (lhs: ComposeContext, rhs: ComposeContext) -> Bool {
            switch (lhs, rhs) {
            case (.newPost, .newPost):
                return true
            case (.reply(let ls), .reply(let rs)):
                return ls?.id == rs?.id
            case (.quote(let ls), .quote(let rs)):
                return ls?.id == rs?.id
            case (.edit(let ls), .edit(let rs)):
                return ls.id == rs.id
            default:
                return false
            }
        }
    }
    
    // MARK: - Published Properties
    
    @Published var content: String = ""
    @Published var contentWarning: String = ""
    @Published var isContentWarningActive: Bool = false
    @Published var visibility: MastodonVisibility = .public
    @Published var mediaAttachments: [MediaAttachment] = []
    @Published var isPublishing: Bool = false
    @Published private(set) var hasPublished = false
    @Published var publishError: Error?
    @Published var isSchedulingEnabled: Bool = false
    @Published var scheduledAt: Date = ComposeViewModel.defaultScheduledDate()
    @Published var selectedLanguageCode: String = ""
    @Published private(set) var editSourceState: EditSourceState = .notRequired

    enum EditSourceState {
        case notRequired, pending, loading, ready, failed
    }

    var isEditingSourceReady: Bool {
        editSourceState == .notRequired || editSourceState == .ready
    }
    
    // Character counting
    @Published var characterCount: Int = 0
    @Published var maxCharacters: Int = 500
    
    // Media upload state tracking
    @Published var mediaUploadStates: [String: MediaAttachment.UploadState] = [:] // attachmentID -> upload state

    /// Attachments per post on this instance (4 on standard Mastodon).
    @Published var maxMediaAttachments = ComposeMediaSelectionPolicy.maximumAttachmentCount
    var hasLoadedInstanceLimits = false
    var imageLimits: InstanceConfiguration.MediaAttachments?
    @Published var pasteTasks: [UUID: (task: Task<Void, Never>, images: [ComposePastedImage])] = [:]
    var pendingPasteIDs = Set<String>()

    /// Largest video upload this instance accepts; bigger ones are re-encoded first.
    @Published var videoSizeLimit = ComposeMediaSelectionPolicy.defaultVideoSizeLimit

    /// Latest non-blocking feedback from a background media re-upload after account switching.
    @Published var accountSwitchMediaFeedback: MediaImportFailure? = nil

    var isOverMediaLimit: Bool {
        mediaAttachments.count > maxMediaAttachments
    }

    var remainingMediaAttachmentSlots: Int {
        // A video is always the post's only attachment.
        if hasVideoAttachment { return 0 }
        return ComposeMediaSelectionPolicy.remainingSlots(existingCount: mediaAttachments.count, limit: maxMediaAttachments)
    }

    var hasMediaWithoutAltText: Bool {
        mediaAttachments.contains {
            $0.isVisual && ($0.description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    var hasVideoAttachment: Bool {
        mediaAttachments.contains { ComposeMediaSelectionPolicy.isVideo($0.type) }
    }

    /// Whether adding media of these types would break Mastodon's one-video rule.
    func wouldBreakVideoRule(adding types: [String]) -> Bool {
        ComposeMediaSelectionPolicy.breaksVideoRule(
            existingTypes: mediaAttachments.map(\.type), addingTypes: types)
    }

    var canAddMedia: Bool {
        remainingMediaAttachmentSlots > 0
    }
    
    // Poll
    @Published var isPollActive: Bool = false
    @Published var pollOptions: [String] = ["", ""]
    @Published var pollMultiple: Bool = false
    @Published var pollExpiresIn: Int = 86400 // 24 hours in seconds
    /// Options per poll on this instance (4 on standard Mastodon).
    @Published var maxPollOptions = ComposePollPolicy.defaultMaxOptions
    /// Character limit per poll option on this instance (50 on standard Mastodon).
    @Published var maxPollOptionCharacters = ComposePollPolicy.defaultMaxCharactersPerOption
    /// Allowed poll duration range in seconds on this instance.
    @Published var pollExpirationRange = ComposePollPolicy.defaultMinExpiration...ComposePollPolicy.defaultMaxExpiration

    var canAddPollOption: Bool {
        pollOptions.count < maxPollOptions
    }

    var canRemovePollOption: Bool {
        pollOptions.count > ComposePollPolicy.minimumOptionCount
    }

    var availablePollExpirationOptions: [PollExpirationOption] {
        ComposePollPolicy.availableExpirationOptions(within: pollExpirationRange)
    }

    var hasTooManyPollOptions: Bool {
        normalizedPollOptions.count > maxPollOptions
    }

    var hasOverlongPollOption: Bool {
        pollOptions.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).count > maxPollOptionCharacters
        }
    }

    func addPollOption() {
        guard canAddPollOption else { return }
        pollOptions.append("")
    }

    func removePollOption(at index: Int) {
        guard canRemovePollOption, pollOptions.indices.contains(index) else { return }
        pollOptions.remove(at: index)
    }
    
    // Emoji picker
    @Published var showEmojiPicker: Bool = false
    
    // Original status for reply/quote display
    @Published var originalStatus: Status?
    
    // Quote policy (who can quote this post)
    enum QuotePolicy: String, Codable {
        case anyone = "public"      // 任何人
        case followers = "followers" // 粉丝
        case none = "none"          // 仅自己（不允许引用）

        // Keep the persisted draft value `none` compatible with older app versions.
        var apiValue: MastodonQuoteApprovalPolicy {
            switch self {
            case .anyone: return .anyone
            case .followers: return .followers
            case .none: return .nobody
            }
        }
    }

    enum PublishBlocker: Equatable {
        case editSourceUnavailable
        case emptyContent
        case publishing
        case mediaLimitExceeded
        case mediaUploading
        case mediaPendingUpload
        case mediaUploadFailed
        case sharedImportIncomplete
        case resolvingRemoteTarget
        case remoteTargetUnavailable
        case remoteQuoteDisallowed
        case characterLimitExceeded
        case pollNeedsMoreOptions
        case pollTooManyOptions
        case pollOptionTooLong
        case pollCannotIncludeMedia
        case videoMustBeAlone
        case scheduledDateTooSoon
    }

    enum MediaImportFailure: Equatable, Sendable {
        case imageProcessing
        case imageNotAccepted
        case duplicateImage
        case attachmentLimit
        case pollConflict
        case fileAccess
        case fileRead
        case upload
        case retryUnavailable
        /// A video must be the post's only attachment.
        case videoMustBeAlone
        /// Over the instance's video limit even after re-encoding.
        case videoTooLarge
    }

    enum MediaImportOutcome: Equatable, Sendable {
        case uploaded
        case cancelled
        case failed(MediaImportFailure)
    }

    enum SharedImportOutcome: Equatable {
        case complete
        case partial
        case failed
        case cancelled
        case blocked
        /// The share was cancelled in the extension (its staging item is gone) after the
        /// app had already read it. Nothing of it should remain in the editor.
        case withdrawn
    }

    enum MediaUploadResult {
        case uploaded
        case removed
        case failed
        case stale
    }

    enum DraftRestoreResult: Equatable {
        case restored
        case restoredWithAccountSwitch(ComposePostingAccount)
        case restoredFromSignedOutAccount(omittedMediaCount: Int)
        case switchFailed
    }

    enum RemoteTargetResolutionState: Equatable {
        case idle
        case resolving(host: String)
        case resolved(statusID: String)
        case failed(host: String)
        case quoteDisallowed
    }

    @Published var quotePolicy: QuotePolicy = .anyone
    @Published var availablePostingAccounts: [ComposePostingAccount]
    @Published var selectedPostingAccount: ComposePostingAccount?
    @Published var activeAccountRevision: Int = 0
    @Published var apiClient: MastodonAPI
    @Published var remoteTargetResolutionState: RemoteTargetResolutionState = .idle
    
    @Published private(set) var context: ComposeContext
    let globalSessionID: String?
    let initialAPIClient: MastodonAPI
    let accountSwitching: ComposeAccountSwitching
    let mediaStagingDirectory: URL
    let hasCreatedMediaStagingDirectory = OSAllocatedUnfairLock(initialState: false)
    private let feedCoordinator: FeedCoordinator
    private let settings: AppSettings
    private let originalFeedSession: String
    var isCurrentFeedSession: Bool { originalFeedSession == feedCoordinator.currentSession }
    let instanceMetadataStore: InstanceMetadataStore
    private let liveActivityController = ComposeLiveActivityController()
    private var cancellables = Set<AnyCancellable>()
    let currentUserID: String?
    var hasManuallyEditedVisibility = false
    var inheritedReplyVisibility: MastodonVisibility?
    var accountSwitchGeneration = UUID()
    var mediaReuploadTask: Task<Void, Never>?
    var mediaReuploadTaskID: UUID?
    var accountRefreshTask: Task<Void, Never>?
    var remoteTargetResolutionTask: Task<Void, Never>?
    private static let minimumScheduleLeadTime: TimeInterval = 5 * 60
    var publishReplyToID: String?
    var publishQuotingID: String?
    var initialReplyToID: String?
    var initialQuotingID: String?
    var initialSourceHost: String?
    var resolvedTargetCache: [String: Status] = [:]
    var replyCanonicalRecipients: [ComposeReplyRecipients.CanonicalRecipient] = []
    var autoGeneratedReplyPrefix: String = ""
    var tracksAutomaticReplyPrefix = false
    @Published private(set) var replyPrefixRewriteRevision: Int = 0
    private(set) var lastReplyPrefixRewriteDelta: Int = 0

    func recordReplyPrefixRewrite(delta: Int) {
        lastReplyPrefixRewriteDelta = delta
        replyPrefixRewriteRevision += 1
    }
    private(set) var activeDraftID: String?
    private(set) var activeSharedImportItemIDs: Set<String> = []
    @Published private(set) var isImportingSharedMedia = false
    private var sharedImportDraftStore: ComposeDraftStore?
    private var sharedImportGeneration = UUID()
    private(set) var sharedImportFailureMessage: String?
    var sharedImportAccountID: String? { effectiveUserID }
    var postingSessionID: String? { selectedPostingAccount?.sessionID ?? globalSessionID }
    var effectiveUserID: String? { selectedPostingAccount?.account.id ?? currentUserID }

    var isUsingAlternatePostingAccount: Bool {
        guard let selectedSessionID = selectedPostingAccount?.sessionID,
              let globalSessionID else { return false }
        return selectedSessionID != globalSessionID
    }

    var isEditContext: Bool {
        if case .edit = context { return true }
        return false
    }

    var isReplyTargetActive: Bool {
        if case .reply = context { return true }
        return false
    }

    var isQuoteTargetActive: Bool {
        if case .quote = context { return true }
        return false
    }

    var isReplyOrQuoteTargetActive: Bool {
        isReplyTargetActive || isQuoteTargetActive
    }

    var isAlternateAccountOnSameInstanceAsGlobal: Bool {
        guard isUsingAlternatePostingAccount,
              let selectedHost = CrossAccountPostInteractionService.normalizedHost(selectedPostingAccount?.instanceHost),
              let sourceHost = CrossAccountPostInteractionService.normalizedHost(
                initialAPIClient.instanceURL?.absoluteString ?? availablePostingAccounts.first { $0.sessionID == globalSessionID }?.instanceHost
              ) else {
            return false
        }
        return selectedHost == sourceHost
    }

    /// Whether the composer supports browsing and restoring drafts across all signed-in accounts.
    var allowsCrossAccountDrafts: Bool {
        guard !isEditContext else { return false }
        return availablePostingAccounts.count > 1
    }

    func isTargetSourceInstance(_ account: ComposePostingAccount) -> Bool {
        guard let source = CrossAccountPostInteractionService.normalizedHost(initialSourceHost) else { return false }
        return account.normalizedInstanceHost == source
    }

    /// An ID-only draft has no URL to resolve on another instance. Keep the full list for
    /// identifying draft owners, but only offer authors who can use this target.
    var postingAccountChoices: [ComposePostingAccount] {
        guard isReplyOrQuoteTargetActive, originalStatus == nil else { return availablePostingAccounts }
        guard let selectedPostingAccount, isTargetSourceInstance(selectedPostingAccount) else { return [] }
        return availablePostingAccounts.filter { isTargetSourceInstance($0) }
    }

    /// Keep the header stable while publishing.
    var hasAccountSwitcherControl: Bool {
        !isEditContext && postingAccountChoices.count > 1
    }

    var canSwitchPostingAccount: Bool {
        hasAccountSwitcherControl && !isPublishing && !hasPublished
    }

    func permitsVisibility(_ value: MastodonVisibility) -> Bool {
        guard let limit = inheritedReplyVisibility else { return true }
        return Self.moreRestrictiveVisibility(limit, value) == value
    }

    func selectVisibility(_ newVisibility: MastodonVisibility) {
        guard permitsVisibility(newVisibility) else { return }
        hasManuallyEditedVisibility = true
        visibility = newVisibility
    }

    func selectLanguageCode(_ code: String) {
        selectedLanguageCode = code
    }

    func cancelTransientAccountTasks(discardPastes: Bool = false) {
        // Providers still decoding belong to the previous editor/account. Already
        // attached media follows the normal explicit account-switch reupload flow.
        for batch in pasteTasks.values {
            batch.task.cancel()
            for image in batch.images { image.cancel() }
        }
        pasteTasks.removeAll()
        for id in pendingPasteIDs where discardPastes || mediaAttachment(id: id)?.hasLocalReuploadSource == false {
            cancelPhotoImportReservation(id: id)
        }
        pendingPasteIDs.removeAll()
        mediaReuploadTask?.cancel()
        mediaReuploadTask = nil
        mediaReuploadTaskID = nil
        accountRefreshTask?.cancel()
        accountRefreshTask = nil
        remoteTargetResolutionTask?.cancel()
        remoteTargetResolutionTask = nil
    }

    func cleanupMediaStaging() {
        // No new account will take ownership of an in-flight tile after closing.
        cancelTransientAccountTasks(discardPastes: true)
        if hasCreatedMediaStagingDirectory.withLock({ $0 }) {
            let directory = mediaStagingDirectory
            hasCreatedMediaStagingDirectory.withLock { $0 = false }
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.removeItem(at: directory)
            }
        }
    }
    func cancelSharedImports() { sharedImportGeneration = UUID() }
    func configureSharedImportRecovery(using draftStore: ComposeDraftStore) {
        sharedImportDraftStore = draftStore
        refreshPendingSharedMedia()
    }

    /// Last known staging state for this draft's shares. Rendering reads this snapshot;
    /// it never takes the cross-process index lock. Starts conservative (pending) until
    /// the recovery store is bound and read.
    @Published private var stagedSharedMediaPending = true

    var hasPendingSharedMedia: Bool {
        if isImportingSharedMedia { return true }
        guard !activeSharedImportItemIDs.isEmpty else { return false }
        return stagedSharedMediaPending
    }

    /// Reads the shared index once and updates the snapshot. Called after imports, retry,
    /// ignore, draft changes and on returning to the foreground, and authoritatively right
    /// before publishing. A transient read failure keeps the draft "incomplete".
    @discardableResult
    func refreshPendingSharedMedia() -> Bool {
        let pending: Bool
        var unreadable = false
        if activeSharedImportItemIDs.isEmpty {
            pending = false
        } else if let sharedImportDraftStore {
            do {
                pending = try sharedImportDraftStore.pendingSharedStagingItemsForPublishing().contains {
                    activeSharedImportItemIDs.contains($0.id) && !$0.attachments.isEmpty
                }
            } catch SharedComposeDraftStagingStore.PersistenceError.indexCorrupt {
                pending = true
                unreadable = true
            } catch { pending = true }
        } else {
            pending = true
        }
        if stagedSharedMediaPending != pending { stagedSharedMediaPending = pending }
        if sharedStagingUnreadable != unreadable { sharedStagingUnreadable = unreadable }
        return isImportingSharedMedia || pending
    }

    /// Only a readable index that no longer lists the item counts as withdrawn (cancelled in
    /// the extension, or tombstoned). A busy or unreadable index is not evidence of that.
    private func isWithdrawn(_ itemID: String, draftStore: ComposeDraftStore) -> Bool {
        guard let items = try? draftStore.pendingSharedStagingItemsForPublishing() else { return false }
        return !items.contains { $0.id == itemID }
    }

    /// Drops reserved tiles of a batch that never began preparing. Tiles that failed keep
    /// their failed state (and retry button); uploaded tiles are untouched.
    private func releaseUnstartedSharedReservations(itemID: String) {
        let unstarted = mediaAttachments.filter { attachment in
            guard attachment.sharedImportItemID == itemID, attachment.url.scheme == "temp",
                  attachment.sourceUploadData == nil, attachment.previewImage == nil else { return false }
            if case .uploading = attachment.uploadState { return true }
            return false
        }
        for attachment in unstarted { _ = removeMedia(id: attachment.id) }
    }

    private func removeSharedPlaceholders(itemID: String) {
        let placeholders = mediaAttachments.filter { $0.sharedImportItemID == itemID && !$0.uploadState.isUploaded }
        for attachment in placeholders { _ = removeMedia(id: attachment.id) }
    }

    /// The draft's share queue cannot be decoded. Publishing stays blocked, and the editor
    /// offers the explicit discard, which repairs the index.
    @Published private(set) var sharedStagingUnreadable = false

    /// Drops this draft's remaining shared files after the person chose to discard them.
    /// Works even when the shared index is unreadable. Uploaded attachments are kept.
    @discardableResult
    func discardRemainingSharedImports(using draftStore: ComposeDraftStore) -> Bool {
        guard !activeSharedImportItemIDs.isEmpty else { return true }
        guard draftStore.discardSharedStagingItems(ids: activeSharedImportItemIDs) else { return false }
        for attachment in mediaAttachments where !attachment.uploadState.isUploaded
            && attachment.sharedImportItemID.map({ activeSharedImportItemIDs.contains($0) }) == true {
            _ = removeMedia(id: attachment.id)
        }
        refreshPendingSharedMedia()
        return true
    }
    var activeDraftCreatedAt: Date?
    var activeDraftCategory: ComposeDraftCategory?
    private var editSource: StatusSource?
    var publishAttempt: ComposePublishAttempt?
    private var completedPublishResult: StatusPublishResult?

    init(
        context: ComposeContext,
        apiClient: MastodonAPI,
        currentUserID: String? = nil,
        accountSwitching: ComposeAccountSwitching? = nil,
        feedCoordinator: FeedCoordinator? = nil,
        instanceMetadataStore: InstanceMetadataStore? = nil,
        accountCache: AccountCache? = nil,
        initialDraft: ComposeDraft? = nil,
        settings: AppSettings? = nil
    ) {
        let resolvedAccountSwitching = accountSwitching ?? .disabled
        self.context = context
        // The root can change accounts between a media update and the following post request.
        let pinnedClient: MastodonAPI = (apiClient as? MastodonClient)?.sessionSnapshot() ?? apiClient
        self.initialAPIClient = pinnedClient
        self.apiClient = pinnedClient
        self.accountSwitching = resolvedAccountSwitching
        self.globalSessionID = resolvedAccountSwitching.globalSessionID
        self.availablePostingAccounts = resolvedAccountSwitching.accounts
        self.selectedPostingAccount = Self.resolveInitialPostingAccount(
            accounts: resolvedAccountSwitching.accounts,
            globalSessionID: resolvedAccountSwitching.globalSessionID,
            currentUserID: currentUserID
        )
        self.mediaStagingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("moro-compose-media-\(UUID().uuidString)", isDirectory: true)
        let feed = feedCoordinator ?? .shared
        self.feedCoordinator = feed
        self.settings = settings ?? .shared
        self.originalFeedSession = resolvedAccountSwitching.globalSessionID ?? feed.currentSession
        let resolvedInstanceMetadataStore = instanceMetadataStore ?? .shared
        self.instanceMetadataStore = resolvedInstanceMetadataStore
        self.currentUserID = currentUserID
        self.initialSourceHost = CrossAccountPostInteractionService.normalizedHost(apiClient.instanceURL?.absoluteString)
            ?? self.selectedPostingAccount?.normalizedInstanceHost

        if let cachedConfiguration = resolvedInstanceMetadataStore
            .cachedInstance(for: apiClient)?
            .configuration {
            applyInstanceConfiguration(cachedConfiguration)
        }
        
        // Initialize based on context
        switch context {
        case .newPost:
            // Use default visibility from AppSettings
            visibility = defaultVisibilityFromSettings()
            quotePolicy = .anyone // Default: anyone can quote
            publishReplyToID = nil
            publishQuotingID = nil
        case .reply(let status):
            if let status {
                initializeForReply(to: status, accountCache: accountCache ?? CacheManager.shared.accountCache)
            } else {
                visibility = defaultVisibilityFromSettings()
            }
            quotePolicy = .anyone // Default for now
            publishReplyToID = status?.displayStatus.id
            initialReplyToID = status?.displayStatus.id
            publishQuotingID = nil
            initialQuotingID = nil
        case .quote(let original):
            originalStatus = original?.displayStatus
            content = ""
            // Use default visibility from AppSettings for quotes
            visibility = defaultVisibilityFromSettings()
            quotePolicy = .anyone // Default for quotes
            publishReplyToID = nil
            initialReplyToID = nil
            publishQuotingID = original?.displayStatus.id
            initialQuotingID = original?.displayStatus.id
            if let original, !original.displayStatus.permitsQuoteSubmission {
                publishQuotingID = nil
                remoteTargetResolutionState = .quoteDisallowed
            }
        case .edit(let status):
            let displayStatus = status.displayStatus
            editSourceState = .pending
            if let spoilerText = displayStatus.spoilerText, !spoilerText.isEmpty {
                isContentWarningActive = true
                contentWarning = spoilerText
            }
            visibility = MastodonVisibility(rawValue: displayStatus.visibility ?? "public") ?? .public
            mediaAttachments = displayStatus.mediaAttachments.map {
                MediaAttachment(
                    id: $0.id,
                    url: $0.url,
                    previewURL: $0.previewURL,
                    type: $0.type,
                    description: $0.description,
                    focus: nil,
                    originalDescription: $0.description,
                    originalFocus: nil,
                    uploadState: .uploaded
                )
            }
            mediaUploadStates = Dictionary(
                uniqueKeysWithValues: mediaAttachments.map { ($0.id, $0.uploadState) }
            )
            selectedLanguageCode = displayStatus.language ?? ""
            quotePolicy = .anyone // Default for edits (future: parse from status)
            publishReplyToID = nil
            publishQuotingID = nil
        }

        if let initialDraft, postingSessionID == nil || draftMatchesCurrentlySelectedAccount(initialDraft) {
            applyDraft(initialDraft)
            hasManuallyEditedVisibility = true
        }
        
        // Count the way Mastodon does (URLs = 23 chars, remote-mention domains excluded)
        // so we don't block valid posts. The server checks the content warning and the
        // text together, so an active CW counts too — including one inherited by a reply.
        Publishers.CombineLatest3($content, $contentWarning, $isContentWarningActive)
            .map { content, contentWarning, isContentWarningActive in
                MastodonTextCounter.count(
                    text: content,
                    spoilerText: isContentWarningActive ? contentWarning : ""
                )
            }
            .assign(to: &$characterCount)
    }

    /// Load once per editor. A failed/cancelled request can be retried, while a late
    /// response must never replace text the user has already changed or restored.
    func loadEditingSourceIfNeeded() async {
        guard case .edit(let status) = context,
              editSource == nil,
              editSourceState != .loading else { return }

        let displayStatus = status.displayStatus
        let previousContent = content
        let previousWarning = contentWarning
        let previousWarningActive = isContentWarningActive
        let warningWasUnedited = previousWarning == (displayStatus.spoilerText ?? "")
            && previousWarningActive == !(displayStatus.spoilerText ?? "").isEmpty
        editSourceState = .loading

        do {
            let source = try await apiClient.fetchStatusSource(id: displayStatus.id)
            try Task.checkCancellation()
            guard source.id == displayStatus.id else {
                throw ComposeError.editSourceUnavailable
            }
            if activeDraftID == nil, previousContent.isEmpty, content == previousContent {
                content = source.text
            }
            if activeDraftID == nil, warningWasUnedited,
               contentWarning == previousWarning,
               isContentWarningActive == previousWarningActive {
                contentWarning = source.spoilerText
                isContentWarningActive = !source.spoilerText.isEmpty
            }
            editSource = source
            editSourceState = .ready
        } catch {
            editSourceState = Task.isCancelled || error is CancellationError ? .pending : .failed
        }
    }

    var effectiveQuoteApprovalPolicy: MastodonQuoteApprovalPolicy {
        switch visibility {
        case .followers, .direct, ._other: return .nobody
        case .public, .unlisted: return quotePolicy.apiValue
        }
    }

    /// Reads the authenticated server's shared v2 metadata; keeps defaults when
    /// the server is unavailable or doesn't advertise positive limits.
    func loadInstanceLimits() async {
        let client = apiClient
        let generation = accountSwitchGeneration
        guard let instance = try? await instanceMetadataStore.load(apiClient: client) else { return }
        guard generation == accountSwitchGeneration else { return }
        hasLoadedInstanceLimits = true
        applyInstanceConfiguration(instance.configuration)
    }

    func applyInstanceConfiguration(_ configuration: InstanceConfiguration?) {
        imageLimits = configuration?.mediaAttachments
        let statuses = configuration?.statuses
        if let limit = statuses?.maxCharacters, limit > 0, maxCharacters != limit {
            maxCharacters = limit
        }
        let mediaLimit = ComposeMediaSelectionPolicy.attachmentLimit(reportedByInstance: statuses?.maxMediaAttachments)
        if maxMediaAttachments != mediaLimit {
            maxMediaAttachments = mediaLimit
        }
        let videoLimit = ComposeMediaSelectionPolicy.videoSizeLimit(
            reportedByInstance: configuration?.mediaAttachments?.videoSizeLimit)
        if videoSizeLimit != videoLimit {
            videoSizeLimit = videoLimit
        }
        let polls = configuration?.polls
        let pollOptionLimit = ComposePollPolicy.maxOptions(reportedByInstance: polls?.maxOptions)
        if maxPollOptions != pollOptionLimit {
            maxPollOptions = pollOptionLimit
        }
        let pollOptionCharLimit = ComposePollPolicy.maxCharactersPerOption(
            reportedByInstance: polls?.maxCharactersPerOption)
        if maxPollOptionCharacters != pollOptionCharLimit {
            maxPollOptionCharacters = pollOptionCharLimit
        }
        let expirationRange = ComposePollPolicy.expirationRange(
            minReported: polls?.minExpiration,
            maxReported: polls?.maxExpiration
        )
        if pollExpirationRange != expirationRange {
            pollExpirationRange = expirationRange
        }
        let clampedExpiration = ComposePollPolicy.clampedExpiration(pollExpiresIn, within: expirationRange)
        if pollExpiresIn != clampedExpiration {
            pollExpiresIn = clampedExpiration
        }
    }

    static func defaultScheduledDate(from referenceDate: Date = Date()) -> Date {
        let target = referenceDate.addingTimeInterval(30 * 60)
        let roundedTimestamp = ceil(target.timeIntervalSince1970 / 300) * 300
        return Date(timeIntervalSince1970: roundedTimestamp)
    }

    /// Media sensitivity follows the content warning: visual media under an active,
    /// non-empty CW is marked sensitive so other clients blur it behind the warning.
    /// No visual media → nil (omit the field).
    nonisolated static func resolveMediaSensitivity(
        hasVisualMedia: Bool,
        contentWarningActive: Bool,
        contentWarning: String
    ) -> Bool? {
        guard hasVisualMedia else { return nil }
        return contentWarningActive
            && !contentWarning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func prepareSchedulingDateIfNeeded(referenceDate: Date = Date()) {
        guard isScheduledPublishingActive else { return }
        let minimumDate = referenceDate.addingTimeInterval(Self.minimumScheduleLeadTime)
        if scheduledAt < minimumDate {
            scheduledAt = Self.defaultScheduledDate(from: referenceDate)
        }
    }

    var minimumScheduledDate: Date {
        Date().addingTimeInterval(Self.minimumScheduleLeadTime)
    }

    var scheduledPublishDate: Date? {
        guard isScheduledPublishingActive else { return nil }
        return scheduledAt
    }

    var isScheduledPublishingActive: Bool {
        ComposeFeatureAvailability.scheduledPublishing && isSchedulingEnabled
    }

    var effectiveDefaultLanguageBehavior: PostLanguageDefaultBehavior {
        if isUsingAlternatePostingAccount {
            let explicit = settings.defaultPostLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !explicit.isEmpty {
                return .appDefault(defaultLanguageCode: explicit)
            }
            if let serverLang = selectedPostingAccount?.account.defaultPostingLanguage, !serverLang.isEmpty {
                return .serverDefault(languageCode: serverLang)
            }
            return .systemDefault
        }
        return settings.defaultPostLanguageBehavior
    }

    var effectiveDefaultLanguageCode: String {
        if isUsingAlternatePostingAccount {
            let explicit = settings.defaultPostLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !explicit.isEmpty {
                return explicit
            }
            if let serverLang = selectedPostingAccount?.account.defaultPostingLanguage, !serverLang.isEmpty {
                return serverLang
            }
            return MoroAppLanguage.current
        }
        return settings.effectiveDefaultPostLanguageCode
    }

    var effectivePostLanguageCode: String? {
        let selectedCode = selectedLanguageCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selectedCode.isEmpty {
            return selectedCode
        }

        let defaultCode = effectiveDefaultLanguageCode.trimmingCharacters(in: .whitespacesAndNewlines)
        return defaultCode.isEmpty ? nil : defaultCode
    }

    private var publishLanguageCode: String? {
        switch context {
        case .edit:
            let selectedCode = selectedLanguageCode.trimmingCharacters(in: .whitespacesAndNewlines)
            return selectedCode.isEmpty ? nil : selectedCode
        case .newPost, .reply, .quote:
            return effectivePostLanguageCode
        }
    }
    
    // MARK: - Initialization Helpers
    
    /// Get default visibility from AppSettings.
    @MainActor
    func defaultVisibilityFromSettings() -> MastodonVisibility {
        let settingsVisibility = settings.defaultPostVisibility
        switch settingsVisibility {
        case .public:
            return .public
        case .unlisted:
            return .unlisted
        case .followersOnly:
            return .followers
        case .mentionedOnly:
            return .direct
        }
    }
    
    private func initializeForReply(to status: Status, accountCache: AccountCache) {
        // Get the actual status to reply to (handle reblog case)
        // If it's a reblog, we want to reply to the original post, not the reblog wrapper
        let statusToReplyTo: Status = status.displayStatus
        
        originalStatus = statusToReplyTo
        let sourceHost = initialSourceHost ?? selectedPostingAccount?.instanceHost
        let recipients = ComposeReplyRecipients.canonicalRecipients(
            for: statusToReplyTo,
            sourceHost: sourceHost,
            accountCache: accountCache
        )
        replyCanonicalRecipients = recipients

        let initialPrefix: String
        if let postingAccount = selectedPostingAccount {
            initialPrefix = ComposeReplyRecipients.prefix(
                for: recipients,
                excludingUsername: postingAccount.account.username,
                excludingHost: postingAccount.instanceHost,
                excludingUserID: postingAccount.account.id,
                targetHost: postingAccount.instanceHost,
                sourceHost: sourceHost
            )
        } else {
            initialPrefix = ComposeReplyRecipients.text(
                for: statusToReplyTo,
                currentUserID: currentUserID,
                accountCache: accountCache
            )
        }
        tracksAutomaticReplyPrefix = true
        autoGeneratedReplyPrefix = initialPrefix
        content = initialPrefix

        // Inherit CW from the canonical status being replied to.
        if let spoilerText = statusToReplyTo.spoilerText, !spoilerText.isEmpty {
            isContentWarningActive = true
            contentWarning = spoilerText
        }
        
        // Inherit visibility from the canonical status (reply must never widen past original).
        if let originalVisibility = statusToReplyTo.visibility {
            let originalVis = MastodonVisibility(rawValue: originalVisibility) ?? .public
            inheritedReplyVisibility = originalVis
            visibility = originalVis
        }
    }
    
    func applyRestoredDraft(_ draft: ComposeDraft) {
        cancelSharedImports()
        applyDraft(draft)
    }

    private func applyDraft(_ draft: ComposeDraft) {
        guard !isPublishing, !hasPublished else { return }
        publishAttempt = draft.publishAttempt
        activeDraftID = draft.id
        activeDraftCreatedAt = draft.createdAt
        activeDraftCategory = draft.category
        activeSharedImportItemIDs = Set(draft.sharedImportItemIDs ?? [])
        if draft.id.hasPrefix(ComposeDraftStore.sharedDraftIDPrefix) {
            activeSharedImportItemIDs.insert(String(draft.id.dropFirst(ComposeDraftStore.sharedDraftIDPrefix.count)))
        }
        refreshPendingSharedMedia()
        // Loading text into an existing edit must retain its PUT destination.
        if !isEditContext { context = draft.target.composeContext }
        originalStatus = draft.target.referenceStatus?.displayStatus
        // The reference and the owner-local ID may belong to different servers.
        let ownerHost = selectedPostingAccount?.normalizedInstanceHost
            ?? CrossAccountPostInteractionService.normalizedHost(apiClient.instanceURL?.absoluteString)
        let localID = isQuoteTargetActive ? draft.target.quotingID : draft.target.inReplyToID
        initialSourceHost = draft.target.referenceHost
            ?? (originalStatus == nil || originalStatus?.id == localID ? ownerHost : nil)
        let referenceID = originalStatus?.id ?? localID
        initialReplyToID = isReplyTargetActive ? referenceID : nil
        initialQuotingID = isQuoteTargetActive ? referenceID : nil
        publishReplyToID = isReplyTargetActive ? draft.target.inReplyToID : nil
        // A stored ID alone is not proof of permission, including before an author is available.
        publishQuotingID = isQuoteTargetActive && originalStatus != nil ? draft.target.quotingID : nil
        inheritedReplyVisibility = nil
        tracksAutomaticReplyPrefix = false
        remoteTargetResolutionState = .idle
        resolvedTargetCache.removeAll()
        if let ref = originalStatus, draft.target.kind == .reply {
            if let originalVis = ref.visibility.flatMap(MastodonVisibility.init(rawValue:)) {
                inheritedReplyVisibility = originalVis
            }
            replyCanonicalRecipients = ComposeReplyRecipients.canonicalRecipients(
                for: ref,
                sourceHost: initialSourceHost ?? selectedPostingAccount?.instanceHost,
                accountCache: CacheManager.shared.accountCache
            )
            // A missing prefix means manual/legacy text. A known empty prefix means a self-reply.
            autoGeneratedReplyPrefix = draft.target.automaticReplyPrefix ?? ""
            tracksAutomaticReplyPrefix = draft.target.automaticReplyPrefix != nil
                && draft.payload.content.hasPrefix(autoGeneratedReplyPrefix)
        } else {
            inheritedReplyVisibility = nil
            replyCanonicalRecipients = []
            autoGeneratedReplyPrefix = ""
        }

        let payload = draft.payload
        content = payload.content
        contentWarning = payload.contentWarning
        isContentWarningActive = payload.isContentWarningActive
        visibility = inheritedReplyVisibility.map { Self.moreRestrictiveVisibility($0, payload.visibility) } ?? payload.visibility
        mediaAttachments = payload.mediaAttachments.map(\.mediaAttachment)
        mediaUploadStates = Dictionary(
            uniqueKeysWithValues: mediaAttachments.map { ($0.id, $0.uploadState) }
        )
        isPollActive = payload.isPollActive
        pollOptions = payload.pollOptions.count >= 2 ? payload.pollOptions : ["", ""]
        pollMultiple = payload.pollMultiple
        pollExpiresIn = ComposePollPolicy.clampedExpiration(payload.pollExpiresIn, within: pollExpirationRange)
        isSchedulingEnabled = ComposeFeatureAvailability.scheduledPublishing && payload.isSchedulingEnabled
        scheduledAt = isSchedulingEnabled
            ? (payload.scheduledAt ?? Self.defaultScheduledDate())
            : Self.defaultScheduledDate()
        selectedLanguageCode = payload.selectedLanguageCode
        quotePolicy = QuotePolicy(rawValue: payload.quotePolicyRawValue) ?? .anyone
        if isReplyOrQuoteTargetActive, let account = selectedPostingAccount,
           localID?.isEmpty != false || isQuoteTargetActive {
            prepareReplyOrQuoteTarget(for: account, using: apiClient, generation: accountSwitchGeneration)
        } else if isQuoteTargetActive, originalStatus?.permitsQuoteSubmission == false {
            publishQuotingID = nil
            remoteTargetResolutionState = .quoteDisallowed
        }
    }
    
    // MARK: - Media Management
    
    func addMedia(_ attachment: Status.Attachment, uploadState: MediaAttachment.UploadState = .uploaded) {
        let mediaAttachment = MediaAttachment(
            id: attachment.id,
            url: attachment.url,
            previewURL: attachment.previewURL,
            type: attachment.type,
            description: attachment.description,
            focus: nil,
            originalDescription: attachment.description,
            originalFocus: nil,
            uploadState: uploadState
        )
        mediaAttachments.append(mediaAttachment)
        mediaUploadStates[attachment.id] = uploadState
    }
    
    func updateMediaUploadState(id: String, state: MediaAttachment.UploadState) {
        mediaUploadStates[id] = state
        if let index = mediaAttachments.firstIndex(where: { $0.id == id }) {
            mediaAttachments[index].uploadState = state
        }
        syncUploadLiveActivity()
    }

    /// Adds lightweight placeholders immediately after the system picker is confirmed.
    /// Expensive Photos transfers and image preparation then happen behind visible progress UI.
    func reservePhotoImports(count: Int) -> [String] {
        reserveMediaImports(types: Array(repeating: "image", count: max(0, count)))
    }

    /// Typed placeholders: a video placeholder already counts as the post's only video.
    func reserveMediaImports(types: [String]) -> [String] {
        guard !isPublishing, !hasPublished, !wouldBreakVideoRule(adding: types) else { return [] }
        let acceptedCount = ComposeMediaSelectionPolicy.acceptedSelectionCount(
            requestedCount: types.count,
            existingCount: mediaAttachments.count,
            limit: maxMediaAttachments
        )

        return types.prefix(acceptedCount).map { type in
            let reservationID = UUID().uuidString
            let attachment = MediaAttachment(
                id: reservationID,
                url: URL(string: "temp://\(reservationID)")!,
                previewURL: nil,
                type: type,
                description: nil,
                focus: nil,
                uploadState: .uploading(progress: 0.0)
            )
            mediaAttachments.append(attachment)
            mediaUploadStates[reservationID] = .uploading(progress: 0.0)
            return reservationID
        }
    }

    func cancelPhotoImportReservation(id: String) {
        _ = removeMedia(id: id)
    }
    
    func mediaAttachment(id: String) -> MediaAttachment? {
        mediaAttachments.first { $0.id == id }
    }

    func moveMedia(from source: IndexSet, to destination: Int) {
        guard !isPublishing, destination >= 0, destination <= mediaAttachments.count,
            source.allSatisfy({ mediaAttachments.indices.contains($0) }) else { return }
        mediaAttachments.move(fromOffsets: source, toOffset: destination)
    }

    @discardableResult
    func removeMedia(id: String) -> Bool {
        guard let index = mediaAttachments.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let removedAttachment = mediaAttachments.remove(at: index)
        mediaUploadStates.removeValue(forKey: removedAttachment.id)
        cleanupStagedFiles(for: removedAttachment)
        syncUploadLiveActivity()
        if !isOverMediaLimit, hasPendingUploadMedia, mediaReuploadTask == nil {
            startPendingMediaReupload()
        }
        return true
    }

    @discardableResult
    func updateMediaAltText(id: String, altText: String) -> Bool {
        guard let index = mediaAttachments.firstIndex(where: { $0.id == id }) else {
            return false
        }
        mediaAttachments[index].description = altText.isEmpty ? nil : altText
        return true
    }

    func importPhotoData(
        _ data: Data,
        reservationID: String? = nil
    ) async -> MediaImportOutcome {
        if let reservationID,
           !mediaAttachments.contains(where: { $0.id == reservationID }) {
            return .cancelled
        }

        do {
            let prepared = try await ComposeMediaProcessor.shared.preparePhotoData(data)
            return await importPreparedMedia(prepared, reservationID: reservationID)
        } catch is CancellationError {
            if let reservationID {
                cancelPhotoImportReservation(id: reservationID)
            }
            return .cancelled
        } catch {
            if let reservationID {
                cancelPhotoImportReservation(id: reservationID)
            }
            return .failed(.imageProcessing)
        }
    }

    func importCameraImage(_ image: UIImage) async -> MediaImportOutcome {
        do {
            let prepared = try await ComposeMediaProcessor.shared.prepareCameraImage(image)
            return await importPreparedMedia(prepared)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed(.imageProcessing)
        }
    }

    func importFile(at url: URL) async -> MediaImportOutcome {
        guard url.startAccessingSecurityScopedResource() else {
            return .failed(.fileAccess)
        }
        defer { url.stopAccessingSecurityScopedResource() }

        let resolved = ComposeMediaType.resolve(fileExtension: url.pathExtension)
        guard !wouldBreakVideoRule(adding: [resolved.mediaKind]) else {
            return .failed(.videoMustBeAlone)
        }
        guard let reservationID = reserveMediaImports(types: [resolved.mediaKind]).first else { return .cancelled }
        var stagedOriginalVideoURL: URL?
        do {
            if resolved.mediaKind == "video" {
                if !hasLoadedInstanceLimits { await loadInstanceLimits() }
                stagedOriginalVideoURL = await stageOriginalVideoToDisk(from: url)
            }
            let prepared = try await ComposeMediaProcessor.shared.prepareFile(
                at: stagedOriginalVideoURL ?? url,
                mimeType: resolved.mimeType,
                mediaType: resolved.mediaKind,
                videoSizeLimit: videoSizeLimit
            )
            return await importPreparedMedia(
                prepared,
                reservationID: reservationID,
                originalVideoSourceURL: stagedOriginalVideoURL
            )
        } catch is CancellationError {
            if let stagedOriginalVideoURL { try? FileManager.default.removeItem(at: stagedOriginalVideoURL) }
            cancelPhotoImportReservation(id: reservationID)
            return .cancelled
        } catch ComposeMediaProcessor.ProcessingError.videoTooLarge {
            if let stagedOriginalVideoURL { try? FileManager.default.removeItem(at: stagedOriginalVideoURL) }
            cancelPhotoImportReservation(id: reservationID)
            return .failed(.videoTooLarge)
        } catch {
            if let stagedOriginalVideoURL { try? FileManager.default.removeItem(at: stagedOriginalVideoURL) }
            cancelPhotoImportReservation(id: reservationID)
            return .failed(.fileRead)
        }
    }

    /// A video from the photo picker, already copied to a temporary file the caller owns.
    func importVideoFile(at url: URL, mimeType: String, reservationID: String) async -> MediaImportOutcome {
        guard mediaAttachments.contains(where: { $0.id == reservationID }) else { return .cancelled }
        var stagedOriginalVideoURL: URL?
        do {
            if !hasLoadedInstanceLimits { await loadInstanceLimits() }
            stagedOriginalVideoURL = await stageOriginalVideoToDisk(from: url)
            let prepared = try await ComposeMediaProcessor.shared.prepareVideoFile(
                at: stagedOriginalVideoURL ?? url, mimeType: mimeType, sizeLimit: videoSizeLimit)
            return await importPreparedMedia(
                prepared,
                reservationID: reservationID,
                originalVideoSourceURL: stagedOriginalVideoURL
            )
        } catch is CancellationError {
            if let stagedOriginalVideoURL { try? FileManager.default.removeItem(at: stagedOriginalVideoURL) }
            cancelPhotoImportReservation(id: reservationID)
            return .cancelled
        } catch ComposeMediaProcessor.ProcessingError.videoTooLarge {
            if let stagedOriginalVideoURL { try? FileManager.default.removeItem(at: stagedOriginalVideoURL) }
            cancelPhotoImportReservation(id: reservationID)
            return .failed(.videoTooLarge)
        } catch {
            if let stagedOriginalVideoURL { try? FileManager.default.removeItem(at: stagedOriginalVideoURL) }
            cancelPhotoImportReservation(id: reservationID)
            return .failed(.fileRead)
        }
    }

    func retryMediaUpload(attachmentID: String) async -> MediaImportOutcome {
        guard !isPublishing, !hasPublished, !isOverMediaLimit else {
            return .cancelled
        }
        guard let attachment = mediaAttachments.first(where: { $0.id == attachmentID }) else {
            return .failed(.retryUnavailable)
        }
        guard case .failed = attachment.uploadState else {
            return .cancelled
        }

        let generation = accountSwitchGeneration
        let client = apiClient
        let uploadData: Data
        let uploadMimeType: String
        if attachment.type == "video" {
            updateMediaUploadState(id: attachment.id, state: .uploading(progress: 0.0))
            guard let prepared = await prepareVideoPayloadForCurrentServer(
                attachment: attachment,
                attachmentID: attachment.id,
                generation: generation
            ) else {
                guard generation == accountSwitchGeneration else { return .cancelled }
                if case .failed(let error) = mediaUploadStates[attachment.id],
                   let processingError = error as? ComposeMediaProcessor.ProcessingError,
                   case .videoTooLarge = processingError {
                    return .failed(.videoTooLarge)
                }
                return .failed(.retryUnavailable)
            }
            uploadData = prepared.data
            uploadMimeType = prepared.mimeType
        } else if let sourceData = attachment.sourceUploadData, let sourceMimeType = attachment.sourceMimeType {
            uploadData = sourceData
            uploadMimeType = sourceMimeType
        } else if let localSourceURL = attachment.localSourceURL,
                  let localMimeType = attachment.localSourceMimeType,
                  let loaded = await loadDataFromDisk(localSourceURL) {
            uploadData = loaded
            uploadMimeType = localMimeType
        } else {
            return .failed(.retryUnavailable)
        }

        guard generation == accountSwitchGeneration,
              !isPublishing,
              !hasPublished,
              !isOverMediaLimit,
              mediaAttachments.contains(where: { $0.id == attachment.id }) else {
            return .cancelled
        }

        if attachment.pasteDigest != nil, !acceptsPastedImage(uploadData, mimeType: uploadMimeType) {
            return .failed(.imageNotAccepted)
        }
        updateMediaUploadState(id: attachment.id, state: .uploading(progress: 0.0))
        switch await uploadTemporaryAttachment(
            tempID: attachment.id,
            data: uploadData,
            mimeType: uploadMimeType,
            client: client,
            generation: generation
        ) {
        case .uploaded:
            return .uploaded
        case .removed, .stale:
            return .cancelled
        case .failed:
            return .failed(.upload)
        }
    }

    func importSharedAttachments(
        from sharedImport: SharedComposeAttachmentImportPayload,
        draftStore: ComposeDraftStore
    ) async -> SharedImportOutcome {
        configureSharedImportRecovery(using: draftStore)
        // A share can arrive before the editor's own limits task finishes; judge the batch
        // against this instance's real attachment limit, not the 4-attachment fallback.
        if !hasLoadedInstanceLimits { await loadInstanceLimits() }
        guard !Task.isCancelled else { return .cancelled }
        guard !isImportingSharedMedia else { return .cancelled }
        guard let failure = sharedImportBlocker(for: sharedImport) else {
            return await performSharedImport(sharedImport, draftStore: draftStore)
        }
        sharedImportFailureMessage = failure
        return .blocked
    }

    func sharedImportBlocker(for sharedImport: SharedComposeAttachmentImportPayload) -> String? {
        if isPublishing || hasPublished || !isEditingSourceReady { return MoroL10n.ShareImport.busy }
        if case .edit = context { return MoroL10n.ShareImport.editingPost }
        if isPollActive, !sharedImport.attachments.isEmpty { return MoroL10n.Compose.validationPollCannotIncludeMedia }
        let newAttachments = sharedImport.attachments.filter { reference in
            !mediaAttachments.contains { $0.sharedImportItemID == sharedImport.stagingItemID
                && $0.sharedImportAttachmentID == reference.id }
        }
        if wouldBreakVideoRule(adding: newAttachments.map { Self.mediaKind(forMimeType: $0.mimeType) }) {
            return MoroL10n.Compose.toastVideoMustBeAlone
        }
        if newAttachments.count > remainingMediaAttachmentSlots { return MoroL10n.ShareImport.mediaLimit(maxMediaAttachments) }
        return nil
    }

    nonisolated static func mediaKind(forMimeType mimeType: String) -> String {
        mimeType.lowercased().hasPrefix("video/") ? "video" : "image"
    }

    private func performSharedImport(
        _ sharedImport: SharedComposeAttachmentImportPayload, draftStore: ComposeDraftStore
    ) async -> SharedImportOutcome {
        isImportingSharedMedia = true
        let generation = sharedImportGeneration
        defer {
            isImportingSharedMedia = false
            refreshPendingSharedMedia()
        }
        sharedImportFailureMessage = nil
        // A share this editor already took in may legitimately be gone from staging once fully
        // consumed (a repeated URL/foreground delivery). Only a new one can be "withdrawn".
        if !activeSharedImportItemIDs.contains(sharedImport.stagingItemID),
           isWithdrawn(sharedImport.stagingItemID, draftStore: draftStore) {
            SharedComposeHandoff.shared.acknowledge(sharedImport.stagingItemID)
            return .withdrawn
        }
        let previousContent = content
        let previousIDs = activeSharedImportItemIDs
        if activeSharedImportItemIDs.insert(sharedImport.stagingItemID).inserted {
            let incomingText = sharedImport.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !incomingText.isEmpty {
                content = content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? incomingText : content + "\n\n" + incomingText
            }
        }
        guard draftStore.save(makeDraft(category: .auto)) else {
            content = previousContent
            activeSharedImportItemIDs = previousIDs
            sharedImportFailureMessage = MoroL10n.ComposeDrafts.saveFailed
            return .failed
        }
        SharedComposeHandoff.shared.acknowledge(sharedImport.stagingItemID)
        if sharedImport.attachments.isEmpty {
            draftStore.removePendingSharedStagingItem(id: sharedImport.stagingItemID)
            return .complete
        }
        var successfulUploadCount = 0
        var encounteredFailure = false
        var progressPersistenceFailed = false

        // Reserve every tile of the batch up front, like the photo picker does, so the grid
        // settles on its final layout once instead of reflowing after each upload.
        for attachment in sharedImport.attachments where !mediaAttachments.contains(where: {
            $0.sharedImportItemID == sharedImport.stagingItemID && $0.sharedImportAttachmentID == attachment.id
        }) {
            guard let id = reserveMediaImports(types: [Self.mediaKind(forMimeType: attachment.mimeType)]).first,
                  let index = mediaAttachments.firstIndex(where: { $0.id == id }) else { break }
            mediaAttachments[index].sharedImportItemID = sharedImport.stagingItemID
            mediaAttachments[index].sharedImportAttachmentID = attachment.id
        }
        // A tile that never started (cancelled, discarded or withdrawn mid-batch) must not
        // stay behind as an endless spinner; its file remains staged for a later retry.
        defer { releaseUnstartedSharedReservations(itemID: sharedImport.stagingItemID) }

        for attachment in sharedImport.attachments {
            if Task.isCancelled {
                return successfulUploadCount > 0 ? .partial : .cancelled
            }
            let alreadyUploaded = mediaAttachments.contains {
                $0.sharedImportItemID == sharedImport.stagingItemID && $0.sharedImportAttachmentID == attachment.id
                    && $0.uploadState.isUploaded
            }
            if !alreadyUploaded, isWithdrawn(sharedImport.stagingItemID, draftStore: draftStore) {
                removeSharedPlaceholders(itemID: sharedImport.stagingItemID)
                activeSharedImportItemIDs.remove(sharedImport.stagingItemID)
                sharedImportFailureMessage = nil
                _ = draftStore.save(makeDraft(category: .auto))
                return .withdrawn
            }

            let existing = mediaAttachments.first {
                $0.sharedImportItemID == sharedImport.stagingItemID && $0.sharedImportAttachmentID == attachment.id
            }
            let outcome: MediaImportOutcome
            if existing?.uploadState.isUploaded == true {
                outcome = .uploaded
            } else if let existing, existing.sourceUploadData != nil {
                outcome = await retryMediaUpload(attachmentID: existing.id)
            } else {
                let reservationID: String
                if let existing { reservationID = existing.id }
                else if let id = reserveMediaImports(types: [Self.mediaKind(forMimeType: attachment.mimeType)]).first {
                    reservationID = id
                }
                else { encounteredFailure = true; continue }
                if let index = mediaAttachments.firstIndex(where: { $0.id == reservationID }) {
                    mediaAttachments[index].sharedImportItemID = sharedImport.stagingItemID
                    mediaAttachments[index].sharedImportAttachmentID = attachment.id
                }
                let fileURL = draftStore.sharedAttachmentFileURL(for: attachment)
                do {
                    let mediaKind = Self.mediaKind(forMimeType: attachment.mimeType)
                    let stagedOriginalVideoURL = mediaKind == "video"
                        ? await stageOriginalVideoToDisk(from: fileURL) : nil
                    let prepared = try await ComposeMediaProcessor.shared.prepareFile(
                        at: stagedOriginalVideoURL ?? fileURL, mimeType: attachment.mimeType,
                        mediaType: mediaKind, videoSizeLimit: videoSizeLimit)
                    try Task.checkCancellation()
                    outcome = await importPreparedMedia(
                        prepared,
                        reservationID: reservationID,
                        originalVideoSourceURL: stagedOriginalVideoURL
                    )
                } catch is CancellationError {
                    return successfulUploadCount > 0 ? .partial : .cancelled
                } catch {
                    if let processingError = error as? ComposeMediaProcessor.ProcessingError,
                       case .videoTooLarge = processingError {
                        sharedImportFailureMessage = MoroL10n.Compose.toastVideoTooLarge
                    }
                    updateMediaUploadState(id: reservationID, state: .failed(error: error))
                    encounteredFailure = true
                    continue
                }
            }
            // Even a transport that ignores cancellation cannot recreate a discarded draft.
            guard generation == sharedImportGeneration else { return .cancelled }
            guard outcome == .uploaded else {
                encounteredFailure = true
                continue
            }

            successfulUploadCount += 1
            // Persist the uploaded server attachment before consuming its staged file.
            // This keeps completed work recoverable if the import task is cancelled
            // before the remaining attachments finish.
            let didSaveDraftProgress = draftStore.save(makeDraft(category: .auto))
            guard didSaveDraftProgress else {
                progressPersistenceFailed = true
                encounteredFailure = true
                continue
            }

            do {
                let needsAcknowledgement = try draftStore.pendingSharedStagingItemsForPublishing()
                    .first(where: { $0.id == sharedImport.stagingItemID })?
                    .attachments.contains(where: { $0.id == attachment.id }) == true
                let didAcknowledgeAttachment = !needsAcknowledgement || draftStore.acknowledgeImportedSharedAttachment(
                    stagingItemID: sharedImport.stagingItemID, attachmentID: attachment.id)
                progressPersistenceFailed = progressPersistenceFailed || !didAcknowledgeAttachment
            } catch {
                progressPersistenceFailed = true
            }
        }

        // Failed or unacknowledged files stay recoverable. The editor offers an explicit
        // retry; publishing/discarding the owning draft cleans up all remaining staging.
        if encounteredFailure || progressPersistenceFailed {
            sharedImportFailureMessage = sharedImportFailureMessage ?? MoroL10n.ShareImport.retryMessage
        }
        guard successfulUploadCount > 0 else { return .failed }
        if !encounteredFailure
            && !progressPersistenceFailed
            && successfulUploadCount == sharedImport.attachments.count {
            return .complete
        }
        return .partial
    }

    func importPreparedMedia(
        _ preparedMedia: ComposeMediaProcessor.PreparedMedia,
        reservationID: String? = nil,
        originalVideoSourceURL: URL? = nil
    ) async -> MediaImportOutcome {
        guard !isPublishing, !hasPublished else {
            if let originalVideoSourceURL { try? FileManager.default.removeItem(at: originalVideoSourceURL) }
            if let reservationID { cancelPhotoImportReservation(id: reservationID) }
            return .cancelled
        }
        let otherTypes = mediaAttachments.filter { $0.id != reservationID }.map(\.type)
        guard !ComposeMediaSelectionPolicy.breaksVideoRule(
            existingTypes: otherTypes, addingTypes: [preparedMedia.mediaType]) else {
            if let originalVideoSourceURL { try? FileManager.default.removeItem(at: originalVideoSourceURL) }
            if let reservationID { cancelPhotoImportReservation(id: reservationID) }
            return .failed(.videoMustBeAlone)
        }
        let stagedLocalURL = await stageUploadDataToDisk(
            preparedMedia.uploadData,
            mimeType: preparedMedia.uploadMimeType
        )
        let cleanupOnAbort = {
            if let stagedLocalURL { try? FileManager.default.removeItem(at: stagedLocalURL) }
            if let originalVideoSourceURL, originalVideoSourceURL != stagedLocalURL {
                try? FileManager.default.removeItem(at: originalVideoSourceURL)
            }
        }
        guard !isPublishing, !hasPublished else {
            cleanupOnAbort()
            if let reservationID { cancelPhotoImportReservation(id: reservationID) }
            return .cancelled
        }
        let tempID: String
        if let reservationID {
            guard populatePhotoImportReservation(
                id: reservationID,
                with: preparedMedia,
                localSourceURL: stagedLocalURL,
                originalVideoURL: originalVideoSourceURL
            ) else {
                cleanupOnAbort()
                return .cancelled
            }
            tempID = reservationID
        } else {
            guard canAddMedia else {
                cleanupOnAbort()
                return .cancelled
            }
            tempID = appendTemporaryMediaAttachment(
                preparedMedia,
                localSourceURL: stagedLocalURL,
                originalVideoURL: originalVideoSourceURL
            )
        }
        if isOverMediaLimit {
            updateMediaUploadState(id: tempID, state: .pendingUpload)
            return .cancelled
        }
        updateMediaUploadState(id: tempID, state: .uploading(progress: 0.05))
        let uploadResult = await uploadTemporaryAttachment(
            tempID: tempID,
            data: preparedMedia.uploadData,
            mimeType: preparedMedia.uploadMimeType
        )
        switch uploadResult {
        case .uploaded:
            return .uploaded
        case .removed, .stale:
            return .cancelled
        case .failed:
            return .failed(.upload)
        }
    }

    private func populatePhotoImportReservation(
        id: String,
        with preparedMedia: ComposeMediaProcessor.PreparedMedia,
        localSourceURL: URL?,
        originalVideoURL: URL?
    ) -> Bool {
        guard let index = mediaAttachments.firstIndex(where: { $0.id == id }) else {
            mediaUploadStates.removeValue(forKey: id)
            return false
        }

        mediaAttachments[index].type = preparedMedia.mediaType
        mediaAttachments[index].previewImage = preparedMedia.previewImage
        mediaAttachments[index].sourceUploadData = preparedMedia.uploadData
        mediaAttachments[index].sourceMimeType = preparedMedia.uploadMimeType
        mediaAttachments[index].localSourceURL = localSourceURL
        mediaAttachments[index].localSourceMimeType = preparedMedia.uploadMimeType
        if let originalVideoURL {
            mediaAttachments[index].originalVideoURL = originalVideoURL
        }
        return true
    }

    private func appendTemporaryMediaAttachment(
        _ preparedMedia: ComposeMediaProcessor.PreparedMedia,
        localSourceURL: URL?,
        originalVideoURL: URL?
    ) -> String {
        let tempID = UUID().uuidString
        var tempAttachment = MediaAttachment(
            id: tempID,
            url: URL(string: "temp://\(tempID)")!,
            previewURL: nil,
            type: preparedMedia.mediaType,
            description: nil,
            focus: nil,
            uploadState: .uploading(progress: 0.0),
            previewImage: preparedMedia.previewImage,
            sourceUploadData: preparedMedia.uploadData,
            sourceMimeType: preparedMedia.uploadMimeType
        )
        tempAttachment.localSourceURL = localSourceURL
        tempAttachment.localSourceMimeType = preparedMedia.uploadMimeType
        tempAttachment.originalVideoURL = originalVideoURL

        mediaAttachments.append(tempAttachment)
        mediaUploadStates[tempID] = .uploading(progress: 0.0)
        return tempID
    }

    func uploadTemporaryAttachment(
        tempID: String,
        data: Data,
        mimeType: String,
        client: MastodonAPI? = nil,
        generation: UUID? = nil
    ) async -> MediaUploadResult {
        let isPastedImage = mediaAttachment(id: tempID)?.pasteDigest != nil
        if isPastedImage, !acceptsPastedImage(data, mimeType: mimeType) {
            updateMediaUploadState(id: tempID, state: .failed(error: nil))
            accountSwitchMediaFeedback = .imageNotAccepted
            return .failed
        }
        let uploadClient = client ?? apiClient
        let uploadGeneration = generation ?? accountSwitchGeneration
        do {
            updateMediaUploadState(id: tempID, state: .uploading(progress: 0.1))
            let attachment = try await uploadClient.uploadMedia(
                data: data,
                mimeType: mimeType,
                description: nil
            )

            // A .gif suffix alone cannot tell a still image from an animation.
            let animatedGIF = attachment.type == "image" && mimeType.lowercased() == "image/gif"
                ? await ComposeMediaProcessor.shared.isAnimatedGIF(data) : false

            // Shared imports intentionally keep a successful in-flight response after cancellation.
            guard !(isPastedImage && Task.isCancelled), uploadGeneration == accountSwitchGeneration else {
                return .stale
            }

            guard let index = mediaAttachments.firstIndex(where: { $0.id == tempID }) else {
                // The user removed this attachment while its request was in flight.
                // Do not resurrect it or leave a ghost upload-state entry.
                mediaUploadStates.removeValue(forKey: tempID)
                return .removed
            }

            updateMediaUploadState(id: tempID, state: .uploading(progress: 0.9))
            let existing = mediaAttachments[index]
            var uploaded = MediaAttachment(
                id: attachment.id,
                url: attachment.url,
                previewURL: attachment.previewURL,
                type: attachment.type,
                description: existing.description ?? attachment.description,
                focus: existing.focus,
                originalDescription: attachment.description,
                originalFocus: nil,
                uploadState: .uploaded,
                // Keep the downsampled local preview: the server copy may still be processing
                // or loading, and the tile must never flash blank after a successful upload.
                previewImage: existing.previewImage,
                sourceUploadData: nil,
                sourceMimeType: nil
            )
            uploaded.hasAnimatedGIFSource = animatedGIF
            uploaded.pasteDigest = existing.pasteDigest
            uploaded.sharedImportItemID = existing.sharedImportItemID
            uploaded.sharedImportAttachmentID = existing.sharedImportAttachmentID
            uploaded.localSourceURL = existing.localSourceURL
            uploaded.localSourceMimeType = existing.localSourceMimeType
            uploaded.originalVideoURL = existing.originalVideoURL
            mediaAttachments[index] = uploaded
            mediaUploadStates[attachment.id] = .uploaded
            mediaUploadStates.removeValue(forKey: tempID)
            syncUploadLiveActivity()
            return .uploaded
        } catch {
            if Task.isCancelled || error is CancellationError
                || (error as? URLError)?.code == .cancelled
            {
                return .stale
            }
            guard uploadGeneration == accountSwitchGeneration else {
                return .stale
            }
            guard mediaAttachments.contains(where: { $0.id == tempID }) else {
                mediaUploadStates.removeValue(forKey: tempID)
                syncUploadLiveActivity()
                return .removed
            }
            updateMediaUploadState(id: tempID, state: .failed(error: error))
            AppLogger.error("Failed to upload media: \(error)")
            return .failed
        }
    }
    
    // MARK: - Publishing
    
    func publish() async throws -> StatusPublishResult {
        // A completed editor can never create another post, even if dismissal is delayed.
        if let completedPublishResult { return completedPublishResult }
        guard isEditingSourceReady else {
            throw ComposeError.editSourceUnavailable
        }
        guard !isPublishing else {
            throw ComposeError.alreadyPublishing
        }

        if let blocker = targetPublishBlocker {
            throw ComposeError.invalidTarget(blocker == .remoteQuoteDisallowed
                ? MoroL10n.Compose.accountSwitchQuoteDisallowed
                : MoroL10n.Compose.accountSwitchTargetUnavailable(selectedPostingAccount?.instanceHost ?? ""))
        }
        guard !isOverMediaLimit else {
            throw ComposeError.mediaLimitExceeded(
                currentCount: mediaAttachments.count,
                limit: maxMediaAttachments
            )
        }

        guard pasteTasks.isEmpty, !hasUploadingMedia, !hasPendingUploadMedia else {
            throw ComposeError.mediaUploading
        }

        guard !hasFailedMedia else {
            throw ComposeError.uploadFailed
        }

        guard !refreshPendingSharedMedia() else {
            throw ComposeError.sharedImportIncomplete
        }

        guard characterCount <= maxCharacters else {
            throw ComposeError.characterLimitExceeded
        }

        if isPollActive && !mediaAttachments.isEmpty {
            throw ComposeError.pollCannotIncludeMedia
        }

        if wouldBreakVideoRule(adding: []) { throw ComposeError.videoMustBeAlone }

        if let scheduledPublishDate, scheduledPublishDate < minimumScheduledDate {
            throw ComposeError.invalidScheduledDate
        }

        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPollOptions = self.normalizedPollOptions
        if isPollActive && (
            normalizedPollOptions.count < ComposePollPolicy.minimumOptionCount
                || normalizedPollOptions.count > maxPollOptions
                || hasOverlongPollOption
        ) {
            throw ComposeError.invalidPoll
        }

        guard !trimmedContent.isEmpty || isPollActive || !mediaAttachments.isEmpty else {
            throw ComposeError.emptyContent
        }
        
        isPublishing = true
        publishError = nil
        liveActivityController.beginPublishing(
            mediaCount: mediaAttachments.count,
            isScheduled: scheduledPublishDate != nil,
            accountHandle: liveActivityAccountHandle,
            accent: liveActivityAccent
        )
        
        defer {
            isPublishing = false
        }
        
        do {
            // Freeze the request before the first suspension point.
            let attachments = mediaAttachments
            // Collect media IDs for posting
            let mediaIDs = mediaAttachments.compactMap { attachment -> String? in
                guard case .uploaded = attachment.uploadState else { return nil }
                guard attachment.url.scheme != "temp", !attachment.id.isEmpty else { return nil }
                return attachment.id
            }

            let pollPayload: StatusPollPayload? = isPollActive
                ? StatusPollPayload(
                    options: normalizedPollOptions,
                    expiresIn: ComposePollPolicy.clampedExpiration(pollExpiresIn, within: pollExpirationRange),
                    multiple: pollMultiple,
                    hideTotals: nil
                )
                : nil
            
            // Media inherits the content warning's sensitivity: a CW post with media must
            // mark the media sensitive so other clients blur it behind the warning.
            let hasVisualMedia = mediaAttachments.contains(where: \.isVisual)
            let isSensitive = Self.resolveMediaSensitivity(
                hasVisualMedia: hasVisualMedia,
                contentWarningActive: isContentWarningActive,
                contentWarning: contentWarning
            )

            let publishDate = scheduledPublishDate
            let payload = StatusPublishPayload(
                status: content, visibility: visibility,
                mediaIDs: mediaIDs.isEmpty ? nil : mediaIDs,
                inReplyToID: publishReplyToID,
                spoilerText: isContentWarningActive && !contentWarning.isEmpty ? contentWarning : nil,
                sensitive: isSensitive, quoteID: publishQuotingID,
                quoteApprovalPolicy: effectiveQuoteApprovalPolicy,
                language: publishLanguageCode, scheduledAt: publishDate?.ISO8601Format(), poll: pollPayload)

            for attachment in attachments where attachment.requiresMetadataSync {
                _ = try await apiClient.updateMedia(
                    id: attachment.id, description: attachment.description, focus: attachment.focus)
            }

            let result: StatusPublishResult
            if case .edit(let status) = context {
                let warningIsUnchanged = contentWarning == editSource?.spoilerText
                    && isContentWarningActive == !(editSource?.spoilerText ?? "").isEmpty
                let updatedStatus = try await apiClient.editStatus(
                    id: status.displayStatus.id,
                    text: content,
                    visibility: visibility,
                    mediaIDs: mediaIDs,
                    inReplyToID: publishReplyToID,
                    spoilerText: isContentWarningActive ? contentWarning : "",
                    sensitive: warningIsUnchanged ? status.displayStatus.sensitive : (isSensitive ?? false),
                    quotingID: publishQuotingID,
                    language: publishLanguageCode,
                    poll: nil
                )
                result = .posted(updatedStatus)
            } else {
                publishAttempt = try ComposePublishAttempt.resolving(payload, previous: publishAttempt)
                result = try await apiClient.publishStatus(
                    text: payload.status, visibility: payload.visibility, mediaIDs: payload.mediaIDs,
                    inReplyToID: payload.inReplyToID, spoilerText: payload.spoilerText,
                    sensitive: payload.sensitive, quotingID: payload.quoteID,
                    quoteApprovalPolicy: payload.quoteApprovalPolicy, language: payload.language,
                    scheduledAt: publishDate, poll: payload.poll,
                    idempotencyKey: publishAttempt?.idempotencyKey
                )
            }

            completedPublishResult = result
            hasPublished = true
            liveActivityController.finishPublishing(
                succeeded: true,
                mediaCount: attachments.count,
                isScheduled: publishDate != nil
            )
            settings.recordRecentPostLanguage(payload.language)

            if case .posted(let status) = result, isCurrentFeedSession {
                if case .edit = context {
                    feedCoordinator.publishUpdate(.post(status))
                } else if !isUsingAlternatePostingAccount {
                    feedCoordinator.publishUpdate(.createdPost(status))
                }
            }

            return result
        } catch {
            liveActivityController.finishPublishing(
                succeeded: false,
                mediaCount: mediaAttachments.count,
                isScheduled: scheduledPublishDate != nil
            )
            publishError = error
            throw error
        }
    }

    // MARK: - Live Activity

    func cancelLiveActivityIfNeeded() {
        guard !hasPublished else { return }
        liveActivityController.cancelIfActive()
    }

    private var liveActivityAccountHandle: String {
        if let selectedPostingAccount {
            return selectedPostingAccount.fullHandle
        }
        return MoroWidgetSharedStore.loadSnapshot()?.account.handle ?? ""
    }

    private var liveActivityAccent: MoroWidgetAccent {
        MoroWidgetSharedStore.loadAccent()
    }

    func syncUploadLiveActivity() {
        var uploadingProgressSum = 0.0
        var uploadingCount = 0
        var uploadedCount = 0
        var failedCount = 0

        let countsPendingAsActiveUpload = !isOverMediaLimit && mediaReuploadTask != nil
        for attachment in mediaAttachments {
            switch attachment.uploadState {
            case .uploading(let progress):
                uploadingCount += 1
                uploadingProgressSum += min(max(progress, 0.0), 1.0)
            case .pendingUpload:
                if countsPendingAsActiveUpload {
                    uploadingCount += 1
                }
            case .uploaded:
                uploadedCount += 1
            case .failed:
                failedCount += 1
            }
        }

        liveActivityController.syncMediaUploadProgress(
            uploadingProgressSum: uploadingProgressSum,
            uploadingCount: uploadingCount,
            uploadedCount: uploadedCount,
            failedCount: failedCount,
            totalCount: mediaAttachments.count,
            accountHandle: liveActivityAccountHandle,
            accent: liveActivityAccent
        )
    }
    
    // MARK: - Validation

    // Both the UI and the request builder must reject a missing target.
    private var targetPublishBlocker: PublishBlocker? {
        switch remoteTargetResolutionState {
        case .resolving: return .resolvingRemoteTarget
        case .failed: return .remoteTargetUnavailable
        case .quoteDisallowed: return .remoteQuoteDisallowed
        case .idle, .resolved: break
        }
        if isReplyTargetActive && (publishReplyToID?.isEmpty != false || !permitsVisibility(visibility)) {
            return .remoteTargetUnavailable
        }
        if isQuoteTargetActive && publishQuotingID?.isEmpty != false { return .remoteTargetUnavailable }
        return nil
    }

    var publishBlocker: PublishBlocker? {
        if !isEditingSourceReady {
            return .editSourceUnavailable
        }
        if isPublishing || hasPublished {
            return .publishing
        }

        if isOverMediaLimit {
            return .mediaLimitExceeded
        }

        if !pasteTasks.isEmpty || hasUploadingMedia {
            return .mediaUploading
        }

        if hasPendingUploadMedia {
            return .mediaPendingUpload
        }

        if hasFailedMedia {
            return .mediaUploadFailed
        }

        if hasPendingSharedMedia {
            return .sharedImportIncomplete
        }

        if let targetPublishBlocker { return targetPublishBlocker }

        if characterCount > maxCharacters {
            return .characterLimitExceeded
        }

        if isPollActive && !mediaAttachments.isEmpty {
            return .pollCannotIncludeMedia
        }

        if wouldBreakVideoRule(adding: []) { return .videoMustBeAlone }

        if let scheduledPublishDate, scheduledPublishDate < minimumScheduledDate {
            return .scheduledDateTooSoon
        }

        if isPollActive && normalizedPollOptions.count < ComposePollPolicy.minimumOptionCount {
            return .pollNeedsMoreOptions
        }

        if isPollActive && hasTooManyPollOptions {
            return .pollTooManyOptions
        }

        if isPollActive && hasOverlongPollOption {
            return .pollOptionTooLong
        }

        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isPollActive
            && mediaAttachments.isEmpty
        {
            return .emptyContent
        }

        return nil
    }

    var publishDisabledReason: String? {
        switch publishBlocker {
        case .editSourceUnavailable:
            return nil // The editor itself presents loading or retry UI.
        case .emptyContent, .publishing, .characterLimitExceeded,
             .pollNeedsMoreOptions, .none:
            return nil
        case .resolvingRemoteTarget:
            let host = selectedPostingAccount?.instanceHost ?? ""
            return MoroL10n.Compose.accountSwitchResolvingTarget(host)
        case .remoteTargetUnavailable:
            let host = selectedPostingAccount?.instanceHost ?? ""
            return MoroL10n.Compose.accountSwitchTargetUnavailable(host)
        case .remoteQuoteDisallowed:
            return MoroL10n.Compose.accountSwitchQuoteDisallowed
        case .pollTooManyOptions:
            return MoroL10n.Compose.validationPollTooManyOptions(maxPollOptions)
        case .pollOptionTooLong:
            return MoroL10n.Compose.validationPollOptionTooLong(maxPollOptionCharacters)
        case .mediaLimitExceeded:
            return MoroL10n.Compose.validationMediaLimitExceeded(mediaAttachments.count, maxMediaAttachments)
        case .mediaUploading:
            return MoroL10n.Compose.validationMediaUploading
        case .mediaPendingUpload:
            return MoroL10n.Compose.validationMediaPendingUpload
        case .mediaUploadFailed:
            return MoroL10n.Compose.validationMediaUploadFailed
        case .sharedImportIncomplete:
            return MoroL10n.ShareImport.unfinished
        case .pollCannotIncludeMedia:
            return MoroL10n.Compose.validationPollCannotIncludeMedia
        case .videoMustBeAlone:
            return MoroL10n.Compose.toastVideoMustBeAlone
        case .scheduledDateTooSoon:
            return MoroL10n.Compose.errorInvalidScheduledDate
        }
    }

    var normalizedPollOptions: [String] {
        pollOptions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var hasUploadingMedia: Bool {
        mediaAttachments.contains {
            if case .uploading = $0.uploadState {
                return true
            }
            return false
        }
    }

    var hasPendingUploadMedia: Bool {
        mediaAttachments.contains {
            if case .pendingUpload = $0.uploadState {
                return true
            }
            return false
        }
    }

    var hasFailedMedia: Bool {
        mediaAttachments.contains {
            if case .failed = $0.uploadState {
                return true
            }
            return false
        }
    }

    var draftPersistenceBlocker: String? {
        if !isEditingSourceReady {
            return MoroL10n.Compose.editSourceFailed
        }
        if isOverMediaLimit {
            return MoroL10n.Compose.validationMediaLimitExceeded(mediaAttachments.count, maxMediaAttachments)
        }
        if hasUploadingMedia {
            return MoroL10n.Compose.validationMediaUploading
        }
        if hasPendingUploadMedia {
            return MoroL10n.Compose.validationMediaPendingUpload
        }
        for attachment in mediaAttachments where attachment.sharedImportItemID == nil {
            if case .failed = attachment.uploadState {
                return MoroL10n.Compose.validationMediaUploadFailed
            }
        }
        return nil
    }
    
    var canPublish: Bool {
        publishBlocker == nil
    }

    // MARK: - Draft Support

    var hasDraftableContent: Bool {
        guard isEditingSourceReady, !hasPublished else { return false }
        let hasTextContent = !draftableTextContent.isEmpty
        let hasPollContent = isPollActive && pollOptions.contains {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return hasTextContent
            || !mediaAttachments.isEmpty
            || hasPollContent
    }

    private var draftableTextContent: String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        if case .reply = context, Self.isMentionOnlyText(trimmed) {
            return ""
        }

        return trimmed
    }

    private static func isMentionOnlyText(_ text: String) -> Bool {
        let tokens = text.split(whereSeparator: { $0.isWhitespace })
        guard !tokens.isEmpty else { return true }
        return tokens.allSatisfy(isMentionToken)
    }

    private static func isMentionToken(_ token: Substring) -> Bool {
        guard token.hasPrefix("@"), token.count > 1 else { return false }

        let body = token.dropFirst()
        guard let first = body.unicodeScalars.first,
              CharacterSet.alphanumerics
                .union(CharacterSet(charactersIn: "_"))
                .contains(first) else {
            return false
        }

        let allowedScalars = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "._-@"))
        return body.unicodeScalars.allSatisfy { allowedScalars.contains($0) }
    }

    func makeDraft(category: ComposeDraftCategory) -> ComposeDraft {
        let target: ComposeDraftTarget
        switch context {
        case .newPost:
            target = ComposeDraftTarget(kind: .newPost)
        case .reply:
            let automatic = tracksAutomaticReplyPrefix && content.hasPrefix(autoGeneratedReplyPrefix)
            target = ComposeDraftTarget(
                kind: .reply, referenceStatus: originalStatus, inReplyToID: publishReplyToID,
                referenceHost: initialSourceHost,
                automaticReplyPrefix: automatic ? autoGeneratedReplyPrefix : nil
            )
        case .quote:
            // ID-only drafts cannot switch instances. Preserve their sole lookup key even
            // while publication is blocked. References with a Status can be resolved by URL.
            let legacyID = originalStatus == nil ? initialQuotingID : nil
            target = ComposeDraftTarget(
                kind: .quote, referenceStatus: originalStatus, quotingID: publishQuotingID ?? legacyID,
                referenceHost: initialSourceHost
            )
        case .edit:
            target = ComposeDraftTarget(kind: .newPost)
        }

        let payload = ComposeDraftPayload(
            content: content,
            contentWarning: contentWarning,
            isContentWarningActive: isContentWarningActive,
            visibility: visibility,
            mediaAttachments: mediaAttachments
                .filter { $0.uploadState.isUploaded }
                .map { ComposeDraftAttachment($0) },
            isPollActive: isPollActive,
            pollOptions: pollOptions,
            pollMultiple: pollMultiple,
            pollExpiresIn: pollExpiresIn,
            isSchedulingEnabled: isScheduledPublishingActive,
            scheduledAt: isScheduledPublishingActive ? scheduledAt : nil,
            selectedLanguageCode: selectedLanguageCode,
            quotePolicyRawValue: quotePolicy.rawValue
        )

        let now = Date()
        let resolvedID = activeDraftID ?? UUID().uuidString
        let resolvedCreatedAt = activeDraftCreatedAt ?? now
        let resolvedCategory: ComposeDraftCategory = activeDraftCategory == .manual ? .manual : category

        activeDraftID = resolvedID
        activeDraftCreatedAt = resolvedCreatedAt
        activeDraftCategory = resolvedCategory

        var draft = ComposeDraft(
            id: resolvedID,
            accountID: effectiveUserID,
            sessionID: postingSessionID,
            category: resolvedCategory,
            target: target,
            payload: payload,
            createdAt: resolvedCreatedAt,
            updatedAt: now,
            publishAttempt: publishAttempt
        )
        draft.sharedImportItemIDs = activeSharedImportItemIDs.isEmpty ? nil : activeSharedImportItemIDs.sorted()
        return draft
    }

    /// Detaches the editor from any previously restored draft without clearing active shared
    /// imports. Used when switching accounts so the original draft stays untouched under its
    /// saving account.
    func detachActiveDraftIdentity() {
        activeDraftID = nil
        activeDraftCreatedAt = nil
        activeDraftCategory = nil
    }

    func clearActiveDraftReference() {
        activeDraftID = nil
        activeDraftCreatedAt = nil
        activeDraftCategory = nil
        activeSharedImportItemIDs.removeAll()
        stagedSharedMediaPending = false
        sharedStagingUnreadable = false
    }
}

// MARK: - Supporting Types

struct MediaAttachment: Identifiable {
    let id: String
    let url: URL
    let previewURL: URL?
    var type: String
    var description: String?
    var focus: String? // Format: "x,y" where x and y are between -1.0 and 1.0
    var originalDescription: String? = nil
    var originalFocus: String? = nil
    
    // Upload state
    enum UploadState {
        case uploading(progress: Double) // 0.0 to 1.0
        case pendingUpload
        case uploaded
        case failed(error: Error?)

        var isUploaded: Bool {
            if case .uploaded = self { return true }
            return false
        }
    }
    var uploadState: UploadState = .uploading(progress: 0.0)
    
    // Prepared off-main once, so SwiftUI rendering never decodes the same bytes repeatedly.
    var previewImage: UIImage? = nil

    // Keep original upload payload for retry when upload fails.
    var sourceUploadData: Data? = nil
    var sourceMimeType: String? = nil
    /// Composer-session temporary file copies so attachments can be re-uploaded when the
    /// user switches posting accounts without keeping raw bytes resident in memory.
    var localSourceURL: URL? = nil
    var localSourceMimeType: String? = nil
    var originalVideoURL: URL? = nil
    var pasteDigest: Data? = nil
    var hasAnimatedGIFSource = false
    var isVisual: Bool { type == "image" || type == "video" || type == "gifv" }
    var sharedImportItemID: String? = nil
    var sharedImportAttachmentID: String? = nil

    var hasLocalReuploadSource: Bool {
        sourceUploadData != nil || localSourceURL != nil
    }

    private static func normalizedMetadata(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    var requiresMetadataSync: Bool {
        Self.normalizedMetadata(description) != Self.normalizedMetadata(originalDescription)
            || Self.normalizedMetadata(focus) != Self.normalizedMetadata(originalFocus)
    }
}

enum ComposeError: LocalizedError {
    case invalidTarget(String)
    case editSourceUnavailable
    case emptyContent
    case alreadyPublishing
    case mediaLimitExceeded(currentCount: Int, limit: Int)
    case mediaUploading
    case uploadFailed
    case sharedImportIncomplete
    case characterLimitExceeded
    case invalidPoll
    case pollCannotIncludeMedia
    case videoMustBeAlone
    case invalidScheduledDate
    
    var errorDescription: String? {
        switch self {
        case .invalidTarget(let reason): return reason
        case .editSourceUnavailable:
            return MoroL10n.Compose.editSourceFailed
        case .emptyContent:
            return MoroL10n.Compose.errorEmptyContent
        case .alreadyPublishing:
            return MoroL10n.Compose.errorAlreadyPublishing
        case .mediaLimitExceeded(let currentCount, let limit):
            return MoroL10n.Compose.validationMediaLimitExceeded(currentCount, limit)
        case .mediaUploading:
            return MoroL10n.Compose.errorMediaUploading
        case .uploadFailed:
            return MoroL10n.Compose.errorUploadFailed
        case .sharedImportIncomplete:
            return MoroL10n.ShareImport.unfinished
        case .characterLimitExceeded:
            return MoroL10n.Compose.errorCharacterLimitExceeded
        case .invalidPoll:
            return MoroL10n.Compose.errorInvalidPoll
        case .pollCannotIncludeMedia:
            return MoroL10n.Compose.errorPollCannotIncludeMedia
        case .videoMustBeAlone:
            return MoroL10n.Compose.toastVideoMustBeAlone
        case .invalidScheduledDate:
            return MoroL10n.Compose.errorInvalidScheduledDate
        }
    }
}
