//
//  ComposeSessionCoordinator.swift
//  moro
//
//  Scene-scoped coordinator owning the single live ComposeLiveSession so the composer
//  can move seamlessly between three continuous states:
//    1. minimizedPill — docked Liquid Glass capsule at the bottom for full-screen browsing
//    2. inlineDock    — compact floating dock anchored above the keyboard for browse-while-writing
//    3. fullSheet     — full Tier 3 .large modal sheet for complete authoring
//

import Combine
import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ComposePresentationMode: Equatable, Sendable {
    case fullSheet
    case inlineDock
    case minimizedPill
}

struct ComposeLaunchRequest {
    let wrapper: ComposeContextWrapper
    let preferredMode: ComposePresentationMode
    let initialPostingSessionID: String?
    let onPublish: ((Status) -> Void)?
    let dismissOverlyingModal: ((@escaping () -> Void) -> Void)?

    init(
        wrapper: ComposeContextWrapper,
        preferredMode: ComposePresentationMode = .fullSheet,
        initialPostingSessionID: String? = nil,
        onPublish: ((Status) -> Void)? = nil,
        dismissOverlyingModal: ((@escaping () -> Void) -> Void)? = nil
    ) {
        self.wrapper = wrapper
        self.preferredMode = preferredMode == .minimizedPill ? .fullSheet : preferredMode
        self.initialPostingSessionID = initialPostingSessionID ?? wrapper.initialPostingSessionID
        self.onPublish = onPublish
        self.dismissOverlyingModal = dismissOverlyingModal
    }

    var targetIdentityKey: String {
        Self.identityKey(for: wrapper.context, draft: wrapper.draft)
    }

    static func identityKey(
        for context: ComposeViewModel.ComposeContext,
        draft: ComposeDraft?
    ) -> String {
        if let draft {
            switch draft.target.kind {
            case .reply:
                if let id = draft.target.inReplyToID ?? draft.target.referenceStatus?.displayStatus.id, !id.isEmpty {
                    return "reply:\(id)"
                }
            case .quote:
                if let id = draft.target.quotingID ?? draft.target.referenceStatus?.displayStatus.id, !id.isEmpty {
                    return "quote:\(id)"
                }
            case .newPost:
                break
            }
        }
        switch context {
        case .newPost:
            return "newPost"
        case .reply(let status):
            return "reply:\(status?.displayStatus.id ?? "")"
        case .quote(let original):
            return "quote:\(original?.displayStatus.id ?? "")"
        case .edit(let status):
            return "edit:\(status.displayStatus.id)"
        }
    }
}

struct ComposeConflictRequest: Identifiable {
    let id = UUID()
    let incoming: ComposeLaunchRequest
}

/// Memory-resident compose session that survives transitions between full sheet,
/// inline dock, and minimized pill without dropping uploads, staging files,
/// Live Activity, edit context, or cursor selection.
@MainActor
final class ComposeLiveSession: ObservableObject, Identifiable {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    let id = UUID()
    let viewModel: ComposeViewModel
    let autocomplete: ComposeAutocompleteModel
    let sharedEditingSession: SharedComposeEditingSession
    let draftStore: ComposeDraftStore
    let initialSharedImport: SharedComposeAttachmentImportPayload?
    var onPublish: ((Status) -> Void)?

    // Resumable UI & import state previously trapped in ComposeView @State.
    var textSelection: NSRange
    @Published var isExpandedEditor = false
    var hasProcessedSharedImport = false
    @Published var isRunningSharedImportTask = false
    var sharedImportTask: Task<Void, Never>? {
        didSet {
            isRunningSharedImportTask = sharedImportTask != nil
        }
    }
    var attemptedSharedImportIDs: Set<String> = []
    var pendingSharedImportIDs: Set<String> = []
    @Published var sharedImportMessage: String?
    @Published var mediaImportFeedback: AppFeedbackMessage?
    var sharedImportInterrupted = false
    @Published var publishFailureMessage: String?
    @Published var publishDraftSaved: Bool?
    var photoImportTasks: [UUID: Task<Void, Never>] = [:] {
        didSet {
            isImportingPhotos = !photoImportTasks.isEmpty
        }
    }
    @Published private(set) var isImportingPhotos = false
    /// Mirrors the hosting scene's active state so background tasks outliving ComposeView
    /// can check scene visibility without reading detached SwiftUI `@Environment`.
    var isSceneActive = true
    private(set) var isTornDown = false

    init(
        context: ComposeViewModel.ComposeContext,
        apiClient: MastodonAPI,
        currentUserID: String? = nil,
        accountSwitching: ComposeAccountSwitching? = nil,
        draftStore: ComposeDraftStore? = nil,
        initialDraft: ComposeDraft? = nil,
        accountCache: AccountCache? = nil,
        sharedImport: SharedComposeAttachmentImportPayload? = nil,
        onPublish: ((Status) -> Void)? = nil
    ) {
        let resolvedDraftStore = draftStore ?? ComposeDraftStore.shared
        let resolvedViewModel = ComposeViewModel(
            context: context,
            apiClient: apiClient,
            currentUserID: currentUserID,
            accountSwitching: accountSwitching,
            accountCache: accountCache,
            initialDraft: initialDraft
        )
        resolvedViewModel.configureSharedImportRecovery(using: resolvedDraftStore)
        self.viewModel = resolvedViewModel
        self.autocomplete = ComposeAutocompleteModel(apiClient: resolvedViewModel.apiClient)
        self.sharedEditingSession = SharedComposeEditingSession()
        self.draftStore = resolvedDraftStore
        self.initialSharedImport = sharedImport
        self.onPublish = onPublish
        self.textSelection = NSRange(
            location: (resolvedViewModel.content as NSString).length,
            length: 0
        )
    }

    var targetIdentityKey: String {
        switch viewModel.context {
        case .edit(let status):
            return "edit:\(status.displayStatus.id)"
        case .reply(let status):
            let id = viewModel.initialReplyToID ?? viewModel.publishReplyToID ?? status?.displayStatus.id ?? ""
            return "reply:\(id)"
        case .quote(let original):
            let id = viewModel.initialQuotingID ?? viewModel.publishQuotingID ?? original?.displayStatus.id ?? ""
            return "quote:\(id)"
        case .newPost:
            if let replyID = viewModel.initialReplyToID ?? viewModel.publishReplyToID, !replyID.isEmpty {
                return "reply:\(replyID)"
            }
            if let quoteID = viewModel.initialQuotingID ?? viewModel.publishQuotingID, !quoteID.isEmpty {
                return "quote:\(quoteID)"
            }
            return "newPost"
        }
    }

    var replyTargetStatusID: String? {
        guard viewModel.isReplyTargetActive else { return nil }
        return viewModel.initialReplyToID
            ?? viewModel.publishReplyToID
            ?? viewModel.originalStatus?.displayStatus.id
    }

    /// Empty composers close directly instead of leaving an empty pill behind.
    var hasMinimizableContent: Bool {
        guard !viewModel.hasPublished, !isTornDown else { return false }
        let hasContentWarning = viewModel.isContentWarningActive
            && !viewModel.contentWarning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return viewModel.isEditContext
            || viewModel.hasDraftableContent
            || hasContentWarning
            || viewModel.hasPendingSharedMedia
            || viewModel.hasUploadingMedia
            || viewModel.hasPendingUploadMedia
            || !viewModel.pasteTasks.isEmpty
            || isImportingPhotos
    }

    var canSaveAsDraft: Bool {
        !viewModel.isEditContext && viewModel.draftPersistenceBlocker == nil
    }

    var modeLabel: String {
        switch viewModel.context {
        case .edit:
            return MoroL10n.Compose.minimizedEditing
        case .reply(let status):
            let username = (viewModel.originalStatus ?? status?.displayStatus)?.account.username
            return username.map { MoroL10n.Compose.minimizedReplyTo("@\($0)") }
                ?? MoroL10n.Compose.navigationReply
        case .quote(let original):
            let username = (viewModel.originalStatus ?? original?.displayStatus)?.account.username
            return username.map { MoroL10n.Compose.minimizedQuote("@\($0)") }
                ?? MoroL10n.Compose.navigationQuote
        case .newPost:
            return MoroL10n.Compose.minimizedNewPost
        }
    }

    var modeIconName: String {
        switch viewModel.context {
        case .newPost: return "square.and.pencil"
        case .reply: return "arrowshape.turn.up.left"
        case .quote: return "quote.bubble"
        case .edit: return "pencil"
        }
    }

    var mediaUploadCounts: (completed: Int, total: Int) {
        let total = viewModel.mediaAttachments.count
        guard total > 0 else { return (0, 0) }
        let completed = viewModel.mediaAttachments.filter { $0.uploadState.isUploaded }.count
        return (completed, total)
    }

    var pillSummaryText: String {
        if viewModel.hasFailedMedia || viewModel.sharedStagingUnreadable {
            return MoroL10n.Compose.minimizedUploadFailed
        }
        if viewModel.hasUploadingMedia || viewModel.hasPendingUploadMedia || !viewModel.pasteTasks.isEmpty || isImportingPhotos {
            let counts = mediaUploadCounts
            if counts.total > 0 {
                return MoroL10n.Compose.minimizedUploading(counts.completed, counts.total)
            }
        }
        let body = singleLinePreviewBody
        if !body.isEmpty {
            return "\(modeLabel) · \(body)"
        }
        if !viewModel.mediaAttachments.isEmpty {
            return "\(modeLabel) · \(MoroL10n.Compose.chipMediaCount(viewModel.mediaAttachments.count))"
        }
        if viewModel.isPollActive {
            return "\(modeLabel) · \(MoroL10n.ComposeDrafts.pollBadge)"
        }
        return modeLabel
    }

    private var singleLinePreviewBody: String {
        var text = viewModel.content
        if viewModel.isReplyTargetActive, !viewModel.autoGeneratedReplyPrefix.isEmpty,
           text.hasPrefix(viewModel.autoGeneratedReplyPrefix) {
            text = String(text.dropFirst(viewModel.autoGeneratedReplyPrefix.count))
        }
        return text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func autosaveDraftIfNeeded() {
        guard canSaveAsDraft, viewModel.hasDraftableContent else { return }
        let draft = viewModel.makeDraft(category: .auto)
        guard draft.payload.hasSubstantivePayload else { return }
        if !draftStore.save(draft) {
            AppLogger.error("Failed to autosave compose draft")
        }
    }

    @discardableResult
    func saveManualDraft() -> Bool {
        guard !viewModel.isEditContext else { return false }
        if let blocker = viewModel.draftPersistenceBlocker {
            AppFeedbackCenter.shared.showError(blocker)
            return false
        }
        let draft = viewModel.makeDraft(category: .manual)
        guard draftStore.save(draft) else {
            AppFeedbackCenter.shared.showError(MoroL10n.ComposeDrafts.saveFailed)
            return false
        }
        return true
    }

    private var didHandlePublication = false

    /// Both presentations release their binding before refreshing the originating screen.
    func finishPublication(_ result: StatusPublishResult) {
        guard viewModel.hasPublished, !didHandlePublication else { return }
        didHandlePublication = true
        if let draftID = viewModel.activeDraftID {
            // Publishing already verified that this editor has no pending shared files.
            _ = draftStore.removeDraft(id: draftID, removeStaging: false)
            viewModel.clearActiveDraftReference()
        }
        let alternate = viewModel.isUsingAlternatePostingAccount
        let handle = alternate ? viewModel.selectedPostingAccount?.shortHandle : nil
        switch result {
        case .posted(let status):
            AppFeedbackCenter.shared.showSuccess(
                handle.map { MoroL10n.Compose.successPostedAs($0) } ?? MoroL10n.Compose.successPosted
            )
            guard viewModel.isCurrentFeedSession else { return }
            if !alternate || (viewModel.isAlternateAccountOnSameInstanceAsGlobal && viewModel.isReplyOrQuoteTargetActive) {
                onPublish?(status)
            }
        case .scheduled(let scheduled):
            let date = scheduled.scheduledAt.formatted(.dateTime.month().day().hour().minute())
            AppFeedbackCenter.shared.showSuccess(
                handle.map { MoroL10n.Compose.scheduleSuccessAs($0, date) } ?? MoroL10n.Compose.scheduleSuccess(date)
            )
        }
    }

    /// Synchronously applies an explicit initial posting author before the editor becomes visible
    /// and starts loading its instance limits and remote target resolution in the background.
    @discardableResult
    func applyInitialPostingSessionIfNeeded(_ initialSessionID: String?) -> Bool {
        guard let initialSessionID, initialSessionID != viewModel.postingSessionID else { return true }
        guard case .switched(let author) = viewModel.beginPostingAccountSwitch(to: initialSessionID) else {
            return false
        }
        let revision = viewModel.accountSwitchGeneration
        textSelection = NSRange(location: (viewModel.content as NSString).length, length: 0)
        Task { @MainActor [weak self] in
            guard let self, !self.isTornDown else { return }
            await self.viewModel.finishPostingAccountSwitch(to: author, generation: revision)
        }
        return true
    }

    func teardown(discardDraft: Bool) {
        guard !isTornDown else { return }
        isTornDown = true
        viewModel.accountSwitchGeneration = UUID()
        viewModel.cancelTransientAccountTasks(discardPastes: true)
        viewModel.cancelSharedImports()
        sharedImportTask?.cancel()
        sharedImportTask = nil
        for task in photoImportTasks.values {
            task.cancel()
        }
        photoImportTasks.removeAll()
        if discardDraft, let draftID = viewModel.activeDraftID {
            _ = draftStore.removeDraft(id: draftID)
            viewModel.clearActiveDraftReference()
        }
        viewModel.cleanupMediaStaging()
        viewModel.cancelLiveActivityIfNeeded()
        sharedEditingSession.finish()
    }
}

/// Evaluates whether the current viewport has enough vertical room for the keyboard +
/// inline dock while keeping meaningful reading space above.
enum ComposeInlineLayoutPolicy {
    static func supportsInlineDock(
        verticalSizeClass: UserInterfaceSizeClass?,
        dynamicTypeSize: DynamicTypeSize
    ) -> Bool {
        if verticalSizeClass == .compact { return false }
        if dynamicTypeSize >= .accessibility3 { return false }
        return true
    }
}

@MainActor
final class ComposeSessionCoordinator: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    struct SessionFactory {
        let makeSession: (ComposeLaunchRequest) -> ComposeLiveSession
    }

    @Published private(set) var activeSession: ComposeLiveSession?
    @Published private(set) var mode: ComposePresentationMode = .fullSheet {
        didSet {
            if oldValue == .inlineDock, mode != .inlineDock { inlineDockHeight = 0 }
        }
    }
    @Published private(set) var lastExpandedMode: ComposePresentationMode = .fullSheet
    /// Bound directly to the root `.sheet(item:)` in `MainTabView`.
    @Published var presentedSheetSession: ComposeLiveSession?
    @Published private(set) var pendingConflict: ComposeConflictRequest?
    @Published private var discardConfirmationID: UUID?
    @Published private var accountSwitchAlertID: UUID?
    var showsMinimizedDiscardConfirmation: Bool { discardConfirmationID != nil }
    var pendingAccountSwitchAlertPresented: Bool { accountSwitchAlertID != nil }
    /// Additional bottom height occupied by pushed input bars (e.g. ConversationDetailView).
    @Published var bottomObstructionHeight: CGFloat = 0
    @Published private(set) var inlineDockHeight: CGFloat = 0
    /// Whether the system keyboard is currently visible while the composer is NOT in `.inlineDock`.
    @Published var isExternalKeyboardVisible = false

    @Published private(set) var isPublishing = false
    private var publishingObservation: AnyCancellable?
    private var pendingAccountSwitchAction: (() -> Void)?
    private var pendingAccountSwitchCancellation: (() -> Void)?
    // A nil sheet binding starts dismissal. Only onDismiss releases the presentation.
    // A request cancelled before onAppear has no presentation to wait for.
    private var visibleSheetSessionID: UUID?
    private var restoreAfterDismissal: ComposePresentationMode?
    private var waitingRequests: [ComposeLaunchRequest] = []
    private var accountSessionID: String?
    private var isDismissingSheet: Bool { visibleSheetSessionID != nil && presentedSheetSession == nil }
    private var dismissOverlyingRootSheet: ((@escaping () -> Void) -> Void)?
    private var sessionFactory: ((ComposeLaunchRequest) -> ComposeLiveSession)?
    private var inlineDockAllowed: () -> Bool = { true }

    var hasActiveSession: Bool { activeSession != nil }
    var isFullSheetPresented: Bool { activeSession != nil && mode == .fullSheet }
    var isInlineDockVisible: Bool { activeSession != nil && mode == .inlineDock }
    var isMinimizedPillVisible: Bool { activeSession != nil && mode == .minimizedPill }

    func updateInlineDockHeight(_ height: CGFloat, for session: ComposeLiveSession) {
        // The outgoing view can still report geometry while its dismissal is animating.
        guard isInlineDockVisible, activeSession === session, height != inlineDockHeight else { return }
        inlineDockHeight = height
    }

    /// Extra vertical clearance for floating pills (e.g. PostFloatingCollapsePill) when a
    /// minimized compose pill sits at the bottom of the screen.
    var minimizedOverlayClearance: CGFloat {
        isMinimizedPillVisible ? 62 : 0
    }

    init() {}

    func configure(
        accountSessionID: String? = nil,
        dismissOverlyingRootSheet: @escaping (@escaping () -> Void) -> Void,
        inlineDockAllowed: @escaping () -> Bool = { true },
        sessionFactory: @escaping (ComposeLaunchRequest) -> ComposeLiveSession
    ) {
        if self.accountSessionID != accountSessionID {
            waitingRequests.removeAll()
            self.accountSessionID = accountSessionID
        }
        self.dismissOverlyingRootSheet = dismissOverlyingRootSheet
        self.inlineDockAllowed = inlineDockAllowed
        self.sessionFactory = sessionFactory
        if isInlineDockVisible && !inlineDockAllowed() { expandToFullSheet() }
    }

    /// Opens a compose request, resuming an existing session when it matches the same target,
    /// prompting on conflict when an unfinished session targets something else, and coordinating
    /// dismissal of any overlying modal sheet (Search / Settings / MediaPreview).
    func open(_ request: ComposeLaunchRequest) {
        dismissModalsIfNeeded(request) { [weak self, accountSessionID] in
            guard let self, self.accountSessionID == accountSessionID, !self.isPublishing else { return }
            // A second tap for the visible editor must not reopen it after the user closes it.
            if let presented = self.presentedSheetSession, self.canResume(presented, for: request) {
                if request.preferredMode == .inlineDock { self.switchToInlineDock() }
                return
            }
            self.waitingRequests.append(request)
            self.openNextRequestIfPossible()
        }
    }

    private func canResume(_ session: ComposeLiveSession, for request: ComposeLaunchRequest) -> Bool {
        let author = request.initialPostingSessionID ?? session.viewModel.globalSessionID
        return (author == nil || author == session.viewModel.postingSessionID)
            && session.targetIdentityKey == request.targetIdentityKey
            && request.wrapper.draft == nil && request.wrapper.sharedImport == nil
    }

    // Present one editor or conflict at a time. In particular, do not replace the first
    // empty reply with the next request while SwiftUI is still presenting it.
    private func openNextRequestIfPossible() {
        guard !isPublishing, !isDismissingSheet, presentedSheetSession == nil,
              pendingConflict == nil, !showsMinimizedDiscardConfirmation,
              !pendingAccountSwitchAlertPresented else { return }
        while !waitingRequests.isEmpty {
            openAfterDismissal(waitingRequests.removeFirst())
            if activeSession != nil || pendingConflict != nil { return }
        }
    }

    private func openAfterDismissal(_ request: ComposeLaunchRequest) {
        if let existing = activeSession {
            if canResume(existing, for: request) {
                restore(to: request.preferredMode)
                return
            }
            if !existing.hasMinimizableContent {
                closeActiveSession(discardDraft: true)
            } else {
                pendingConflict = ComposeConflictRequest(incoming: request)
                return
            }
        }

        startNewSession(for: request)
    }

    func resolveConflictResumeCurrent() {
        guard pendingConflict != nil else { return }
        pendingConflict = nil
        restore()
    }

    func resolveConflictSaveAndStartNew() {
        guard let conflict = pendingConflict else { return }
        if let existing = activeSession {
            guard existing.saveManualDraft() else { return }
            AppFeedbackCenter.shared.showSuccess(MoroL10n.ComposeDrafts.saved)
            closeActiveSession(discardDraft: false)
        }
        pendingConflict = nil
        startNewSession(for: conflict.incoming)
    }

    func resolveConflictDiscardAndStartNew() {
        guard let conflict = pendingConflict else { return }
        closeActiveSession(discardDraft: true)
        pendingConflict = nil
        startNewSession(for: conflict.incoming)
    }

    func cancelConflict() {
        guard pendingConflict != nil else { return }
        pendingConflict = nil
        openNextRequestIfPossible()
    }

    func sheetDidAppear(_ session: ComposeLiveSession) {
        guard presentedSheetSession === session else { return }
        visibleSheetSessionID = session.id
    }

    /// Explicit minimize triggered by tapping the minimize button or swiping down the inline dock.
    func minimize() {
        guard let session = activeSession else { return }
        guard !session.viewModel.isPublishing, !session.viewModel.hasPublished else { return }
        guard session.hasMinimizableContent else {
            closeActiveSession(discardDraft: true)
            openNextRequestIfPossible()
            return
        }
        if mode == .fullSheet || mode == .inlineDock {
            lastExpandedMode = mode
        }
        restoreAfterDismissal = nil
        if presentedSheetSession === session { presentedSheetSession = nil }
        mode = .minimizedPill
        session.autosaveDraftIfNeeded()
        UISelectionFeedbackGenerator().selectionChanged()
        openNextRequestIfPossible()
    }

    /// Transitions smoothly between `.fullSheet` and `.inlineDock` (bidirectional!).
    func switchToInlineDock() {
        guard let session = activeSession else { return }
        guard !session.viewModel.isPublishing, !session.viewModel.hasPublished else { return }
        guard inlineDockAllowed() else { return }
        restore(to: .inlineDock)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func expandToFullSheet() {
        guard activeSession != nil else { return }
        restore(to: .fullSheet)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func restore(to targetMode: ComposePresentationMode? = nil) {
        guard let session = activeSession else { return }
        let resolved = normalizedExpandedMode(targetMode ?? lastExpandedMode)
        if resolved == .inlineDock, presentedSheetSession === session {
            presentedSheetSession = nil
        }
        if isDismissingSheet {
            restoreAfterDismissal = resolved
            return
        }
        mode = resolved
        lastExpandedMode = resolved
        if resolved == .fullSheet, presentedSheetSession !== session {
            presentedSheetSession = session
        }
    }

    /// Called by the root `.sheet(item: $presentedSheetSession, onDismiss:)` in `MainTabView`.
    func handleSheetDismissed(onAfterDismiss: (() -> Void)? = nil) {
        guard let dismissedID = visibleSheetSessionID, presentedSheetSession == nil else { return }
        visibleSheetSessionID = nil
        let restoreMode = restoreAfterDismissal
        restoreAfterDismissal = nil
        defer {
            openNextRequestIfPossible()
            onAfterDismiss?()
        }
        guard let session = activeSession, session.id == dismissedID else { return }
        if let restoreMode {
            restore(to: restoreMode)
            return
        }
        // System interactive swipe-down (or iPad backdrop tap) -> minimize if non-empty, else close.
        if mode == .fullSheet {
            if session.hasMinimizableContent {
                lastExpandedMode = .fullSheet
                mode = .minimizedPill
                session.autosaveDraftIfNeeded()
                UISelectionFeedbackGenerator().selectionChanged()
            } else {
                closeActiveSession(discardDraft: true)
            }
        }
    }

    func requestCloseMinimized() {
        guard let session = activeSession, !showsMinimizedDiscardConfirmation else { return }
        if session.hasMinimizableContent {
            discardConfirmationID = UUID()
        } else {
            closeActiveSession(discardDraft: true)
            openNextRequestIfPossible()
        }
    }

    func cancelMinimizedDiscard() {
        guard showsMinimizedDiscardConfirmation else { return }
        discardConfirmationID = nil
        openNextRequestIfPossible()
    }

    func saveMinimizedDraftAndClose() {
        guard let session = activeSession else { return }
        guard session.saveManualDraft() else { return }
        AppFeedbackCenter.shared.showSuccess(MoroL10n.ComposeDrafts.saved)
        closeActiveSession(discardDraft: false)
        openNextRequestIfPossible()
    }

    func discardMinimizedAndClose() {
        closeActiveSession(discardDraft: true)
        openNextRequestIfPossible()
    }

    /// Called when the user explicitly finishes (Cancel -> Save/Discard, or Publish succeeded).
    func finishSession(_ session: ComposeLiveSession, discardDraft: Bool = false) {
        guard activeSession?.id == session.id else {
            session.teardown(discardDraft: discardDraft)
            return
        }
        closeActiveSession(discardDraft: discardDraft)
        openNextRequestIfPossible()
    }

    func closeActiveSession(discardDraft: Bool) {
        guard let session = activeSession else { return }
        restoreAfterDismissal = nil
        if presentedSheetSession === session { presentedSheetSession = nil }
        publishingObservation = nil
        isPublishing = false
        activeSession = nil
        mode = .fullSheet
        lastExpandedMode = .fullSheet
        if showsMinimizedDiscardConfirmation { discardConfirmationID = nil }
        session.teardown(discardDraft: discardDraft)
    }

    /// Handles app lifecycle phase transitions while the composer is minimized, docked, or dismissing.
    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        guard let session = activeSession else { return }
        session.isSceneActive = (newPhase == .active)
        if newPhase == .background {
            if mode != .fullSheet || isDismissingSheet {
                session.autosaveDraftIfNeeded()
                if session.sharedImportTask != nil {
                    session.sharedImportInterrupted = true
                }
            }
        } else if newPhase == .active {
            if mode == .minimizedPill && session.sharedImportInterrupted && session.sharedImportTask == nil {
                // Restore full sheet so the resumed shared import completes visibly.
                expandToFullSheet()
            }
        }
    }

    /// Called when `SharedComposeHandoff.received` arrives while a session is minimized.
    func handleIncomingSharedHandoffIfMinimized() -> Bool {
        guard activeSession != nil else { return false }
        if mode != .fullSheet || restoreAfterDismissal == .inlineDock {
            expandToFullSheet()
        }
        return true
    }

    private func completeAccountChange(discardDraft: Bool, proceed: () -> Void) {
        // The old sheet may finish dismissing before MainTabView installs the new account.
        waitingRequests.removeAll()
        closeActiveSession(discardDraft: discardDraft)
        proceed()
    }

    /// Guards global account switch or logout so a minimized draft is autosaved or confirmed
    /// before `MainTabView` is recreated for the new session.
    func confirmBeforeAccountChange(
        isCurrent: @escaping () -> Bool = { true },
        onCancel: (() -> Void)? = nil,
        _ proceed: @escaping () -> Void
    ) {
        guard isCurrent() else { return }
        guard activeSession?.viewModel.isPublishing != true else {
            AccountSwitchTransition.shared.cancel()
            AppFeedbackCenter.shared.showInfo(MoroL10n.Compose.actionPublishing)
            onCancel?()
            return
        }
        guard let session = activeSession, session.hasMinimizableContent else {
            completeAccountChange(discardDraft: true, proceed: proceed)
            return
        }
        if session.canSaveAsDraft && session.viewModel.hasDraftableContent {
            let draft = session.viewModel.makeDraft(category: .auto)
            guard draft.payload.hasSubstantivePayload, session.draftStore.save(draft) else {
                AccountSwitchTransition.shared.cancel()
                AppFeedbackCenter.shared.showError(MoroL10n.ComposeDrafts.saveFailed)
                onCancel?()
                return
            }
            AppFeedbackCenter.shared.showInfo(MoroL10n.Compose.minimizedSavedToast)
            completeAccountChange(discardDraft: false, proceed: proceed)
            return
        }
        pendingAccountSwitchCancellation = onCancel
        let editorID = session.id
        pendingAccountSwitchAction = { [weak self] in
            // The request or the editor can change while the destructive alert is visible.
            guard let self, self.activeSession?.id == editorID, !self.isPublishing, isCurrent() else {
                AccountSwitchTransition.shared.cancel()
                onCancel?()
                return
            }
            self.completeAccountChange(discardDraft: true, proceed: proceed)
        }
        accountSwitchAlertID = UUID()
    }

    func confirmDiscardAndProceedAccountChange() {
        guard pendingAccountSwitchAlertPresented else { return }
        let action = pendingAccountSwitchAction
        pendingAccountSwitchCancellation = nil
        pendingAccountSwitchAction = nil
        accountSwitchAlertID = nil
        action?()
    }

    func cancelAccountChange() {
        guard pendingAccountSwitchAlertPresented else { return }
        let cancel = pendingAccountSwitchCancellation
        pendingAccountSwitchCancellation = nil
        pendingAccountSwitchAction = nil
        accountSwitchAlertID = nil
        AccountSwitchTransition.shared.cancel()
        cancel?()
        openNextRequestIfPossible()
    }

    private func normalizedExpandedMode(_ preferred: ComposePresentationMode) -> ComposePresentationMode {
        if preferred == .inlineDock && inlineDockAllowed() {
            return .inlineDock
        }
        return .fullSheet
    }

    private func dismissModalsIfNeeded(_ request: ComposeLaunchRequest, then action: @escaping () -> Void) {
        if let dismissModal = request.dismissOverlyingModal {
            dismissModal { [weak self] in
                guard let self else { return }
                if let dismissRoot = self.dismissOverlyingRootSheet {
                    dismissRoot(action)
                } else {
                    action()
                }
            }
        } else if let dismissRoot = dismissOverlyingRootSheet {
            dismissRoot(action)
        } else {
            action()
        }
    }

    private func startNewSession(for request: ComposeLaunchRequest) {
        guard let sessionFactory else { return }
        let session = sessionFactory(request)
        if let draft = request.wrapper.draft, session.viewModel.postingSessionID != nil,
           !session.viewModel.draftMatchesCurrentlySelectedAccount(draft) {
            session.teardown(discardDraft: false)
            AppFeedbackCenter.shared.showError(MoroL10n.Compose.accountSwitchFailed)
            return
        }
        if !session.applyInitialPostingSessionIfNeeded(request.initialPostingSessionID) {
            session.teardown(discardDraft: false)
            AppFeedbackCenter.shared.showError(MoroL10n.Compose.accountSwitchFailed)
            return
        }
        activeSession = session
        publishingObservation = session.viewModel.$isPublishing.removeDuplicates().sink { [weak self] value in
            self?.isPublishing = value
        }
        let resolvedMode = normalizedExpandedMode(request.preferredMode)
        mode = resolvedMode
        lastExpandedMode = resolvedMode
        if resolvedMode == .fullSheet {
            presentedSheetSession = session
        }
    }
}

extension ComposeSessionCoordinator {
    // SwiftUI can write false more than once, including during the next view update.
    // Only the presentation that supplied this binding may consume a dismissal.
    private func alertBinding(
        _ currentID: @escaping () -> UUID?,
        dismiss: @escaping () -> Void
    ) -> Binding<Bool> {
        let presentedID = currentID()
        return Binding(
            get: { currentID() != nil },
            set: { visible in
                guard !visible, let presentedID, currentID() == presentedID else { return }
                dismiss()
            }
        )
    }

    var conflictAlertBinding: Binding<Bool> {
        alertBinding({ self.pendingConflict?.id }, dismiss: cancelConflict)
    }

    var discardAlertBinding: Binding<Bool> {
        alertBinding({ self.discardConfirmationID }, dismiss: cancelMinimizedDiscard)
    }

    var accountSwitchAlertBinding: Binding<Bool> {
        alertBinding({ self.accountSwitchAlertID }, dismiss: cancelAccountChange)
    }
}

extension EnvironmentValues {
    @Entry var composeSessionCoordinator: ComposeSessionCoordinator? = nil
}
