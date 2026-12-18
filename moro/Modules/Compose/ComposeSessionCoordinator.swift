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
        self.initialPostingSessionID = initialPostingSessionID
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
        self.autocomplete = ComposeAutocompleteModel(apiClient: apiClient)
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

    func teardown(discardDraft: Bool) {
        guard !isTornDown else { return }
        isTornDown = true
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
    @Published private(set) var mode: ComposePresentationMode = .fullSheet
    @Published private(set) var lastExpandedMode: ComposePresentationMode = .fullSheet
    /// Bound directly to the root `.sheet(item:)` in `MainTabView`.
    @Published var presentedSheetSession: ComposeLiveSession?
    @Published var pendingConflict: ComposeConflictRequest?
    @Published var showsMinimizedDiscardConfirmation = false
    @Published var pendingAccountSwitchAlertPresented = false
    /// Additional bottom height occupied by pushed input bars (e.g. ConversationDetailView).
    @Published var bottomObstructionHeight: CGFloat = 0
    /// Whether the system keyboard is currently visible while the composer is NOT in `.inlineDock`.
    @Published var isExternalKeyboardVisible = false

    private var pendingAccountSwitchAction: (() -> Void)?
    private var explicitSheetDismissSessionID: UUID?
    private var dismissOverlyingRootSheet: ((@escaping () -> Void) -> Void)?
    private var sessionFactory: ((ComposeLaunchRequest) -> ComposeLiveSession)?
    private var inlineDockAllowed: () -> Bool = { true }

    var hasActiveSession: Bool { activeSession != nil }
    var isFullSheetPresented: Bool { activeSession != nil && mode == .fullSheet }
    var isInlineDockVisible: Bool { activeSession != nil && mode == .inlineDock }
    var isMinimizedPillVisible: Bool { activeSession != nil && mode == .minimizedPill }

    /// Extra vertical clearance for floating pills (e.g. PostFloatingCollapsePill) when a
    /// minimized compose pill sits at the bottom of the screen.
    var minimizedOverlayClearance: CGFloat {
        isMinimizedPillVisible ? 62 : 0
    }

    init() {}

    func configure(
        dismissOverlyingRootSheet: @escaping (@escaping () -> Void) -> Void,
        inlineDockAllowed: @escaping () -> Bool = { true },
        sessionFactory: @escaping (ComposeLaunchRequest) -> ComposeLiveSession
    ) {
        self.dismissOverlyingRootSheet = dismissOverlyingRootSheet
        self.inlineDockAllowed = inlineDockAllowed
        self.sessionFactory = sessionFactory
    }

    /// Opens a compose request, resuming an existing session when it matches the same target,
    /// prompting on conflict when an unfinished session targets something else, and coordinating
    /// dismissal of any overlying modal sheet (Search / Settings / MediaPreview).
    func open(_ request: ComposeLaunchRequest) {
        if let existing = activeSession {
            if existing.targetIdentityKey == request.targetIdentityKey && request.wrapper.draft == nil && request.wrapper.sharedImport == nil {
                let targetMode = normalizedExpandedMode(request.preferredMode)
                dismissModalsIfNeeded(request) { [weak self] in
                    self?.restore(to: targetMode)
                }
                return
            }
            if !existing.hasMinimizableContent {
                closeActiveSession(discardDraft: true)
            } else {
                dismissModalsIfNeeded(request) { [weak self] in
                    self?.pendingConflict = ComposeConflictRequest(incoming: request)
                }
                return
            }
        }

        dismissModalsIfNeeded(request) { [weak self] in
            self?.startNewSession(for: request)
        }
    }

    func resolveConflictResumeCurrent() {
        pendingConflict = nil
        restore(to: normalizedExpandedMode(lastExpandedMode))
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
        pendingConflict = nil
    }

    /// Explicit minimize triggered by tapping the minimize button or swiping down the inline dock.
    func minimize() {
        guard let session = activeSession else { return }
        guard !session.viewModel.isPublishing, !session.viewModel.hasPublished else { return }
        guard session.hasMinimizableContent else {
            closeActiveSession(discardDraft: true)
            return
        }
        if mode == .fullSheet || mode == .inlineDock {
            lastExpandedMode = mode
        }
        if presentedSheetSession?.id == session.id {
            explicitSheetDismissSessionID = session.id
            presentedSheetSession = nil
        }
        mode = .minimizedPill
        session.autosaveDraftIfNeeded()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// Transitions smoothly between `.fullSheet` and `.inlineDock` (bidirectional!).
    func switchToInlineDock() {
        guard let session = activeSession else { return }
        guard !session.viewModel.isPublishing, !session.viewModel.hasPublished else { return }
        guard inlineDockAllowed() else { return }
        if presentedSheetSession?.id == session.id {
            explicitSheetDismissSessionID = session.id
            presentedSheetSession = nil
        }
        mode = .inlineDock
        lastExpandedMode = .inlineDock
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func expandToFullSheet() {
        guard let session = activeSession else { return }
        mode = .fullSheet
        lastExpandedMode = .fullSheet
        presentedSheetSession = session
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func restore(to targetMode: ComposePresentationMode? = nil) {
        guard let session = activeSession else { return }
        let resolved = normalizedExpandedMode(targetMode ?? lastExpandedMode)
        mode = resolved
        lastExpandedMode = resolved
        if resolved == .fullSheet {
            presentedSheetSession = session
        } else if presentedSheetSession?.id == session.id {
            explicitSheetDismissSessionID = session.id
            presentedSheetSession = nil
        }
    }

    /// Called by the root `.sheet(item: $presentedSheetSession, onDismiss:)` in `MainTabView`.
    func handleSheetDismissed(onAfterDismiss: (() -> Void)? = nil) {
        defer { onAfterDismiss?() }
        guard let session = activeSession else {
            explicitSheetDismissSessionID = nil
            return
        }
        if explicitSheetDismissSessionID == session.id {
            explicitSheetDismissSessionID = nil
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
        guard let session = activeSession else { return }
        if session.hasMinimizableContent {
            showsMinimizedDiscardConfirmation = true
        } else {
            closeActiveSession(discardDraft: true)
        }
    }

    func saveMinimizedDraftAndClose() {
        guard let session = activeSession else { return }
        guard session.saveManualDraft() else { return }
        AppFeedbackCenter.shared.showSuccess(MoroL10n.ComposeDrafts.saved)
        showsMinimizedDiscardConfirmation = false
        closeActiveSession(discardDraft: false)
    }

    func discardMinimizedAndClose() {
        showsMinimizedDiscardConfirmation = false
        closeActiveSession(discardDraft: true)
    }

    /// Called when the user explicitly finishes (Cancel -> Save/Discard, or Publish succeeded).
    func finishSession(_ session: ComposeLiveSession, discardDraft: Bool = false) {
        guard activeSession?.id == session.id else {
            session.teardown(discardDraft: discardDraft)
            return
        }
        closeActiveSession(discardDraft: discardDraft)
    }

    func closeActiveSession(discardDraft: Bool) {
        guard let session = activeSession else { return }
        if presentedSheetSession?.id == session.id {
            explicitSheetDismissSessionID = session.id
            presentedSheetSession = nil
        }
        activeSession = nil
        mode = .fullSheet
        lastExpandedMode = .fullSheet
        showsMinimizedDiscardConfirmation = false
        session.teardown(discardDraft: discardDraft)
    }

    /// Handles app lifecycle phase transitions while the composer is minimized or docked.
    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        guard let session = activeSession else { return }
        session.isSceneActive = (newPhase == .active)
        if newPhase == .background {
            if mode != .fullSheet {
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
        if mode != .fullSheet {
            expandToFullSheet()
        }
        return true
    }

    /// Guards global account switch or logout so a minimized draft is autosaved or confirmed
    /// before `MainTabView` is recreated for the new session.
    func confirmBeforeAccountChange(_ proceed: @escaping () -> Void) {
        guard let session = activeSession, session.hasMinimizableContent else {
            closeActiveSession(discardDraft: true)
            proceed()
            return
        }
        if session.canSaveAsDraft && session.viewModel.hasDraftableContent {
            let draft = session.viewModel.makeDraft(category: .auto)
            if draft.payload.hasSubstantivePayload, session.draftStore.save(draft) {
                AppFeedbackCenter.shared.showInfo(MoroL10n.Compose.minimizedSavedToast)
            }
            closeActiveSession(discardDraft: false)
            proceed()
            return
        }
        pendingAccountSwitchAction = proceed
        pendingAccountSwitchAlertPresented = true
    }

    func confirmDiscardAndProceedAccountChange() {
        let action = pendingAccountSwitchAction
        pendingAccountSwitchAction = nil
        pendingAccountSwitchAlertPresented = false
        closeActiveSession(discardDraft: true)
        action?()
    }

    func cancelAccountChange() {
        pendingAccountSwitchAction = nil
        pendingAccountSwitchAlertPresented = false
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
        if let initialSessionID = request.initialPostingSessionID,
           initialSessionID != session.viewModel.postingSessionID {
            Task { @MainActor in
                _ = await session.viewModel.switchPostingAccount(to: initialSessionID)
            }
        }
        activeSession = session
        let resolvedMode = normalizedExpandedMode(request.preferredMode)
        mode = resolvedMode
        lastExpandedMode = resolvedMode
        if resolvedMode == .fullSheet {
            presentedSheetSession = session
        }
    }
}

extension EnvironmentValues {
    @Entry var composeSessionCoordinator: ComposeSessionCoordinator? = nil
}
