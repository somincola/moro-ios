//
//  ComposeView.swift
//  moro
//
//  Compose view for creating new posts, replies, quotes, and editing statuses.
//

import AVFoundation
import Combine
import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

enum ComposeInputMode: Equatable {
    case idle
    case keyboard
    case emoji

    var requestsTextFocus: Bool {
        self != .idle
    }

    var showsEmojiPicker: Bool {
        self == .emoji
    }

    func togglingEmojiPicker() -> ComposeInputMode {
        self == .emoji ? .keyboard : .emoji
    }

    func updatingTextFocus(_ isFocused: Bool) -> ComposeInputMode {
        if isFocused {
            return self == .idle ? .keyboard : self
        }

        return .idle
    }
}

enum ComposeInputLayout {
    static let defaultEmojiPickerHeight: CGFloat = 300
    static let minimumEmojiPickerHeight: CGFloat = 240
    static let maximumEmojiPickerHeight: CGFloat = 500

    static func emojiPickerHeight(from keyboardFrame: CGRect) -> CGFloat? {
        let height = keyboardFrame.height
        guard height.isFinite, height > 0 else { return nil }
        return min(max(height, minimumEmojiPickerHeight), maximumEmojiPickerHeight)
    }
}

enum ComposeEmojiAnimationPolicy {
    static func shouldLoadImage(isVisible: Bool) -> Bool {
        isVisible
    }

    static func imageURL(
        animatedURL: URL,
        staticURL: URL,
        animationsEnabled: Bool = true,
        reduceMotion: Bool,
        usesStaticFallback: Bool = false
    ) -> URL {
        if animationsEnabled, !reduceMotion, !usesStaticFallback {
            return animatedURL
        }
        return staticURL
    }

    static func shouldAnimate(
        isVisible: Bool,
        isSceneActive: Bool,
        animationsEnabled: Bool,
        reduceMotion: Bool,
        usesStaticFallback: Bool = false
    ) -> Bool {
        isVisible
            && isSceneActive
            && animationsEnabled
            && !reduceMotion
            && !usesStaticFallback
    }

    static func shouldFallbackAfterLoadFailure(
        animationsEnabled: Bool,
        reduceMotion: Bool,
        usesStaticFallback: Bool
    ) -> Bool {
        animationsEnabled && !reduceMotion && !usesStaticFallback
    }
}

struct ComposeTextInsertionResult: Equatable {
    let text: String
    let selection: NSRange
}

struct ComposeTextSelectionCommand: Equatable {
    let id = UUID()
    let range: NSRange
    let scrollsToSelection: Bool
}

enum ComposeTextEditing {
    static func insertingEmoji(
        shortcode: String,
        into text: String,
        selection: NSRange
    ) -> (range: NSRange, replacement: String) {
        let source = text as NSString
        let safeSelection = clamped(selection, in: source.length)
        let replacedEnd = NSMaxRange(safeSelection)

        var insertion = ":\(shortcode):"
        if safeSelection.location > 0,
           needsSeparator(in: source, at: safeSelection.location - 1) {
            insertion.insert(" ", at: insertion.startIndex)
        }
        if replacedEnd == source.length || needsSeparator(in: source, at: replacedEnd) {
            insertion.append(" ")
        }

        return (safeSelection, insertion)
    }

    private static func clamped(_ range: NSRange, in length: Int) -> NSRange {
        let location = min(max(range.location, 0), length)
        let remaining = max(length - location, 0)
        return NSRange(location: location, length: min(max(range.length, 0), remaining))
    }

    private static func needsSeparator(in text: NSString, at location: Int) -> Bool {
        let character = text.substring(with: text.rangeOfComposedCharacterSequence(at: location))
        return character == ":" || character.rangeOfCharacter(from: .alphanumerics) != nil
    }
}

@MainActor
private final class ComposeOwnedSessionBox: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}
    let session: ComposeLiveSession?

    init(session: ComposeLiveSession?) {
        self.session = session
    }
}

struct ComposeView: View {
    private let externalSession: ComposeLiveSession?
    @StateObject private var ownedSession: ComposeOwnedSessionBox
    private let onDismiss: (() -> Void)?
    private let onMinimize: (() -> Void)?
    private let onSwitchToInline: (() -> Void)?
    private let onFinishDismiss: ((ComposeLiveSession, Bool) -> Void)?

    /// Coordinator-managed initializer backed by a scene-scoped `ComposeLiveSession`.
    init(
        session: ComposeLiveSession,
        onMinimize: (() -> Void)? = nil,
        onSwitchToInline: (() -> Void)? = nil,
        onFinishDismiss: ((ComposeLiveSession, Bool) -> Void)? = nil
    ) {
        self.externalSession = session
        _ownedSession = StateObject(wrappedValue: ComposeOwnedSessionBox(session: nil))
        self.onDismiss = nil
        self.onMinimize = onMinimize
        self.onSwitchToInline = onSwitchToInline
        self.onFinishDismiss = onFinishDismiss
    }

    /// Standalone initializer owning its own `ComposeLiveSession` for harnesses and fallbacks.
    init(
        context: ComposeViewModel.ComposeContext,
        apiClient: MastodonAPI,
        currentUserID: String? = nil,
        accountSwitching: ComposeAccountSwitching? = nil,
        draftStore: ComposeDraftStore? = nil,
        initialDraft: ComposeDraft? = nil,
        accountCache: AccountCache? = nil,
        sharedImport: SharedComposeAttachmentImportPayload? = nil,
        onDismiss: (() -> Void)? = nil,
        onPublish: ((Status) -> Void)? = nil
    ) {
        self.externalSession = nil
        self.onDismiss = onDismiss
        self.onMinimize = nil
        self.onSwitchToInline = nil
        self.onFinishDismiss = nil
        _ownedSession = StateObject(wrappedValue: ComposeOwnedSessionBox(
            session: ComposeLiveSession(
                context: context,
                apiClient: apiClient,
                currentUserID: currentUserID,
                accountSwitching: accountSwitching,
                draftStore: draftStore,
                initialDraft: initialDraft,
                accountCache: accountCache,
                sharedImport: sharedImport,
                onPublish: onPublish
            )
        ))
    }

    var body: some View {
        if let session = externalSession ?? ownedSession.session {
            ComposeEditorContentView(
                session: session,
                viewModel: session.viewModel,
                autocomplete: session.autocomplete,
                onDismiss: onDismiss,
                onMinimize: onMinimize,
                onSwitchToInline: onSwitchToInline,
                onFinishDismiss: onFinishDismiss
            )
        }
    }
}

private struct ComposeEditorContentView: View {
    @ObservedObject var session: ComposeLiveSession
    @ObservedObject var viewModel: ComposeViewModel
    @ObservedObject var autocomplete: ComposeAutocompleteModel
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.moroTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceEmojiMotion
    @Environment(\.accessibilityPlayAnimatedImages) private var systemPlaysAnimatedImages
    @State private var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    @EnvironmentObject private var appState: AppState

    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var destination: ComposeDestination?
    @State private var pendingAccountPickerSelectionID: String?
    @State private var pendingRemoteMediaSwitchTargetID: String?
    @State private var showsCameraAccessAlert = false
    @State private var inputMode: ComposeInputMode = .keyboard
    @State private var emojiPickerHeight = ComposeInputLayout.defaultEmojiPickerHeight
    @State private var textSelection: NSRange
    @State private var textSelectionCommand: ComposeTextSelectionCommand?
    @State private var editingAltText: String = ""
    @State private var hasMarkedText = false
    @State private var completedAutocompleteToken: ComposeAutocompleteToken?
    @State private var emojiInput = ComposeEmojiInputTarget()
    @State private var pendingScheduledDate = ComposeViewModel.defaultScheduledDate()
    @State private var isCompletingPublish = false

    private let onDismiss: (() -> Void)?
    private let onMinimize: (() -> Void)?
    private let onSwitchToInline: (() -> Void)?
    private let onFinishDismiss: ((ComposeLiveSession, Bool) -> Void)?

    private var draftStore: ComposeDraftStore { session.draftStore }
    private var sharedImport: SharedComposeAttachmentImportPayload? { session.initialSharedImport }
    private var sharedEditingSession: SharedComposeEditingSession { session.sharedEditingSession }
    private var onPublish: ((Status) -> Void)? { session.onPublish }

    private var isExpandedEditor: Bool {
        get { session.isExpandedEditor }
        nonmutating set { session.isExpandedEditor = newValue }
    }
    private var hasProcessedSharedImport: Bool {
        get { session.hasProcessedSharedImport }
        nonmutating set { session.hasProcessedSharedImport = newValue }
    }
    private var sharedImportTask: Task<Void, Never>? {
        get { session.sharedImportTask }
        nonmutating set { session.sharedImportTask = newValue }
    }
    private var attemptedSharedImportIDs: Set<String> {
        get { session.attemptedSharedImportIDs }
        nonmutating set { session.attemptedSharedImportIDs = newValue }
    }
    private var pendingSharedImportIDs: Set<String> {
        get { session.pendingSharedImportIDs }
        nonmutating set { session.pendingSharedImportIDs = newValue }
    }
    private var sharedImportMessage: String? {
        get { session.sharedImportMessage }
        nonmutating set { session.sharedImportMessage = newValue }
    }
    private var mediaImportFeedback: AppFeedbackMessage? {
        get { session.mediaImportFeedback }
        nonmutating set { session.mediaImportFeedback = newValue }
    }
    private var sharedImportInterrupted: Bool {
        get { session.sharedImportInterrupted }
        nonmutating set { session.sharedImportInterrupted = newValue }
    }
    private var publishFailureMessage: String? {
        get { session.publishFailureMessage }
        nonmutating set { session.publishFailureMessage = newValue }
    }
    private var publishDraftSaved: Bool? {
        get { session.publishDraftSaved }
        nonmutating set { session.publishDraftSaved = newValue }
    }

    init(
        session: ComposeLiveSession,
        viewModel: ComposeViewModel,
        autocomplete: ComposeAutocompleteModel,
        onDismiss: (() -> Void)?,
        onMinimize: (() -> Void)?,
        onSwitchToInline: (() -> Void)?,
        onFinishDismiss: ((ComposeLiveSession, Bool) -> Void)?
    ) {
        self.session = session
        self.viewModel = viewModel
        self.autocomplete = autocomplete
        self.onDismiss = onDismiss
        self.onMinimize = onMinimize
        self.onSwitchToInline = onSwitchToInline
        self.onFinishDismiss = onFinishDismiss
        _textSelection = State(initialValue: session.textSelection)
        _textSelectionCommand = State(initialValue: nil)
    }
    
    private var currentPostingAccount: Account? {
        viewModel.selectedPostingAccount?.account ?? appState.currentAccount
    }

    // Current user avatar info
    private var currentUserAvatar: (url: URL?, staticURL: URL?, initials: String, seed: String?) {
        if let account = currentPostingAccount {
            return (
                url: account.avatarAnimatedURL,
                staticURL: account.avatarURL,
                initials: account.displayNameInitials,
                seed: account.placeholderSeed
            )
        }
        return (url: nil, staticURL: nil, initials: "ME", seed: nil)
    }

    private var sheetDestination: Binding<ComposeDestination?> {
        Binding(
            get: {
                guard destination?.presentation == .sheet else { return nil }
                return destination
            },
            set: { newValue in
                if let newValue {
                    destination = newValue
                } else if destination?.presentation == .sheet {
                    destination = nil
                }
            }
        )
    }

    private var isPublishingOrClosing: Bool {
        viewModel.isPublishing || viewModel.hasPublished
    }
    
    var body: some View {
        NavigationStack {
            composeRootContent
                .modifier(
                    ComposeNavigationChromeModifier(
                        navigationTitle: navigationTitle,
                        hasDraftableContent: viewModel.hasDraftableContent || !viewModel.pasteTasks.isEmpty,
                        isEditingSourceReady: viewModel.isEditingSourceReady,
                        isPublishingOrClosing: isPublishingOrClosing,
                        canPublish: viewModel.canPublish,
                        isExpandedEditor: isExpandedEditor,
                        canReorderMedia: viewModel.mediaAttachments.count >= 2,
                        primaryActionTitle: primaryActionTitle,
                        publishingButtonText: publishingButtonText,
                        onCancel: {
                            if viewModel.hasDraftableContent || viewModel.hasPendingSharedMedia {
                                destination = .discardConfirmation
                            } else {
                                discardDraftAndDismiss()
                            }
                        },
                        onMinimize: onMinimize.map { minimizeAction in
                            {
                                inputMode = .idle
                                session.textSelection = textSelection
                                minimizeAction()
                            }
                        },
                        onSwitchToInline: onSwitchToInline.map { dockAction in
                            {
                                inputMode = .idle
                                session.textSelection = textSelection
                                dockAction()
                            }
                        },
                        onToggleExpand: {
                            let selection = textSelection
                            isExpandedEditor.toggle()
                            textSelectionCommand = ComposeTextSelectionCommand(
                                range: selection, scrollsToSelection: true
                            )
                        },
                        onPreview: {
                            inputMode = .idle
                            destination = .preview
                        },
                        onMediaOrder: {
                            inputMode = .idle
                            destination = .mediaOrder
                        },
                        onPublish: {
                            Task { await publish() }
                        }
                    )
                )
                .modifier(
                    ComposeAlertsModifier(
                        missingAltPresented: destinationBinding(for: .missingAltTextConfirmation),
                        discardPresented: destinationBinding(for: .discardConfirmation),
                        cameraAccessPresented: $showsCameraAccessAlert,
                        removeRemoteDraftMediaTargetID: $pendingRemoteMediaSwitchTargetID,
                        onContinuePublish: {
                            Task { await performPublish() }
                        },
                        onSaveDraftAndDismiss: saveDraftAndDismiss,
                        onDiscardDraftAndDismiss: discardDraftAndDismiss,
                        onConfirmRemoveRemoteMedia: { targetSessionID in
                            Task {
                                await switchPostingAccount(to: targetSessionID, removeRemoteDraftMedia: true)
                            }
                        }
                    )
                )
                .modifier(
                    ComposeMediaAndSheetModifier(
                        sheetDestination: sheetDestination,
                        photoLibraryPresented: destinationBinding(for: .photoLibrary),
                        fileImporterPresented: destinationBinding(for: .fileImporter),
                        selectedPhotos: $selectedPhotos,
                        maxPhotoSelectionCount: max(viewModel.remainingMediaAttachmentSlots, 1),
                        onPhotoSelectionChanged: handlePhotosPickerChange,
                        onFileSelected: { url in
                            Task { await handleFileSelection(url) }
                        },
                        onSheetDismiss: {
                            if let targetSessionID = pendingAccountPickerSelectionID {
                                pendingAccountPickerSelectionID = nil
                                Task {
                                    await switchPostingAccount(to: targetSessionID)
                                }
                            }
                        },
                        makeSheet: makeDestinationSheet(for:)
                    )
                )
                .modifier(
                    ComposeLifecycleModifier(
                        scenePhase: scenePhase,
                        autocompleteTaskID: ComposeAutocompleteTaskID(
                            token: autocompleteToken,
                            accountRevision: viewModel.activeAccountRevision
                        ),
                        accountSyncTaskID: "\(viewModel.activeAccountRevision)|\(accountHost ?? "")",
                        accountSwitchMediaFeedback: viewModel.accountSwitchMediaFeedback,
                        onAppear: {
                            session.isSceneActive = (scenePhase == .active)
                            sharedEditingSession.activate()
                            startSharedImports()
                        },
                        onDisappear: {
                            if onMinimize == nil {
                                viewModel.cancelLiveActivityIfNeeded()
                            }
                            if isCompletingPublish {
                                AppLogger.debug("[Compose] Published composer disappeared")
                            }
                        },
                        onSharedHandoffReceived: {
                            startSharedImports()
                        },
                        onKeyboardFrameChanged: updateEmojiPickerHeight(from:),
                        onScenePhaseChanged: handleScenePhaseChange,
                        onPowerStateChanged: {
                            lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                        },
                        onLoadInstanceLimits: {
                            await viewModel.loadInstanceLimits()
                        },
                        onLoadEditingSource: {
                            await loadEditingSource()
                        },
                        onLoadAutocomplete: {
                            await autocomplete.load(for: autocompleteToken)
                        },
                        onSyncAccountClient: {
                            autocomplete.updateAPIClient(
                                viewModel.apiClient,
                                emojiHost: accountHost,
                                isTemporaryClient: viewModel.isUsingAlternatePostingAccount
                            )
                        },
                        onAccountSwitchMediaFeedback: { failure in
                            showMediaImportFeedback(.failed(failure))
                            viewModel.accountSwitchMediaFeedback = nil
                        }
                    )
                )
                .onChange(of: textSelection) { _, newSelection in
                    session.textSelection = newSelection
                }
                .onChange(of: viewModel.replyPrefixRewriteRevision) { _, _ in
                    let delta = viewModel.lastReplyPrefixRewriteDelta
                    guard delta != 0 else { return }
                    let utf16Count = (viewModel.content as NSString).length
                    let adjustedLocation = min(max(textSelection.location + delta, 0), utf16Count)
                    let adjustedLength = min(textSelection.length, max(utf16Count - adjustedLocation, 0))
                    let nextSelection = NSRange(location: adjustedLocation, length: adjustedLength)
                    textSelection = nextSelection
                    textSelectionCommand = ComposeTextSelectionCommand(
                        range: nextSelection,
                        scrollsToSelection: false
                    )
                }
        }
    }

    @ViewBuilder
    private var composeRootContent: some View {
        VStack(spacing: 0) {
            if isExpandedEditor && viewModel.isEditingSourceReady {
                VStack(spacing: theme.spacing.s) {
                    if viewModel.hasAccountSwitcherControl || !viewModel.mediaAttachments.isEmpty {
                        HStack(spacing: theme.spacing.s) {
                            if viewModel.hasAccountSwitcherControl {
                                expandedAccountSwitchButton
                            }
                            Spacer(minLength: 0)
                            if !viewModel.mediaAttachments.isEmpty {
                                Label(
                                    MoroL10n.Compose.chipMediaCount(viewModel.mediaAttachments.count),
                                    systemImage: "paperclip"
                                )
                                .font(theme.typography.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("compose.expanded.mediaCount")
                            }
                        }
                    }
                    if viewModel.isContentWarningActive { contentWarningSection }
                    textInputSection
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(theme.spacing.m)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        if let originalStatus = viewModel.originalStatus {
                            ComposeOriginalPostSection(
                                originalStatus: originalStatus,
                                presentationStyle: originalPostPresentationStyle
                            )
                        }

                        if viewModel.isEditingSourceReady {
                            inputSection
                        } else {
                            editSourcePlaceholder
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .contentShape(Rectangle())
                .scrollDismissesKeyboard(.interactively)
                .onScrollPhaseChange { _, phase in emojiInput.editor?.setEmojiPageScrolling(phase != .idle) }
                .accessibilityIdentifier("compose.contentScroll")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            publishFailureNotice

            if let token = autocompleteToken {
                ComposeSuggestionsView(token: token, model: autocomplete) { suggestion in
                    insertSuggestion(suggestion, for: token)
                }
            }

            bottomSection
                .disabled(!viewModel.isEditingSourceReady)
        }
        .disabled(isPublishingOrClosing)
        .background(theme.colors.background)
        .safeAreaInset(edge: .top, spacing: 0) {
            ComposeTopNoticeInsetView(
                sharedImportMessage: sharedImportMessage
                    ?? (viewModel.sharedStagingUnreadable ? MoroL10n.ShareImport.retryMessage : nil),
                sharedImportActionsDisabled: sharedImportTask != nil || isPublishingOrClosing,
                mediaImportFeedback: mediaImportFeedback,
                onRetrySharedImports: { startSharedImports(retry: true) },
                onIgnoreSharedImports: ignorePendingSharedImports,
                onDismissMediaFeedback: { mediaImportFeedback = nil }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handlePhotosPickerChange(_ newValue: [PhotosPickerItem]) {
        guard !newValue.isEmpty else { return }
        selectedPhotos = []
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
        let liveSession = session
        liveSession.photoImportTasks[taskID] = Task { @MainActor in
            defer { liveSession.photoImportTasks.removeValue(forKey: taskID) }
            await handlePhotoSelections(
                acceptedItems,
                reservationIDs: reservationIDs
            )
        }
    }

    private func handleScenePhaseChange(_ newPhase: ScenePhase) {
        session.isSceneActive = (newPhase == .active)
        if newPhase == .background {
            autosaveDraftIfNeeded()
            if sharedImportTask != nil { sharedImportInterrupted = true }
        } else if newPhase == .active {
            // A batch cut short in the background is resumed once automatically,
            // instead of waiting for the person to tap "Retry".
            let resume = sharedImportInterrupted && sharedImportTask == nil
            if resume { sharedImportInterrupted = false }
            startSharedImports(retry: resume)
        }
    }

    private var editSourcePlaceholder: some View {
        VStack(spacing: theme.spacing.m) {
            if viewModel.editSourceState == .failed {
                Image(systemName: "exclamationmark.triangle")
                    .font(theme.typography.title)
                    .foregroundStyle(theme.colors.textSecondary)
                    .accessibilityHidden(true)
                Text(MoroL10n.Compose.editSourceFailed)
                    .font(theme.typography.body)
                    .foregroundStyle(theme.colors.textSecondary)
                    .multilineTextAlignment(.center)
                Button {
                    Task { await loadEditingSource() }
                } label: {
                    Text(MoroL10n.Compose.retry)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .tint(theme.colors.primary500)
                .accessibilityIdentifier("compose.retryEditSource")
            } else {
                ProgressView(MoroL10n.Compose.editSourceLoading)
                    .accessibilityIdentifier("compose.editSourceLoading")
            }
        }
        .frame(maxWidth: .infinity, minHeight: fixedTextInputHeight)
        .padding(theme.spacing.m)
    }

    private func loadEditingSource() async {
        await viewModel.loadEditingSourceIfNeeded()
        if case .edit = viewModel.context, viewModel.isEditingSourceReady {
            textSelection = NSRange(location: (viewModel.content as NSString).length, length: 0)
        }
    }

    private func destinationBinding(for target: ComposeDestination) -> Binding<Bool> {
        Binding(
            get: { destination == target },
            set: { isPresented in
                if isPresented {
                    destination = target
                } else if destination == target {
                    destination = nil
                }
            }
        )
    }

    private func makeDestinationSheet(for target: ComposeDestination) -> ComposeDestinationSheetHost {
        ComposeDestinationSheetHost(
            destination: target,
            viewModel: viewModel,
            autocomplete: autocomplete,
            draftStore: draftStore,
            currentPostingAccount: currentPostingAccount,
            editingAltText: $editingAltText,
            pendingScheduledDate: $pendingScheduledDate,
            onDismissSheet: { self.destination = nil },
            onSelectPostingAccount: { selected in
                self.pendingAccountPickerSelectionID = selected.sessionID
                self.destination = nil
            },
            onRestoreDraft: { draft in
                self.destination = nil
                Task {
                    await restoreDraftFromSheet(draft)
                }
            },
            onCapturedImage: { image in
                self.destination = nil
                Task {
                    await handleImageSelection(image)
                }
            },
            onApplySchedule: applyScheduledDate,
            onClearSchedule: clearScheduledDate
        )
    }

    // MARK: - Navigation Title
    
    private var navigationTitle: String {
        switch viewModel.context {
        case .newPost:
            return MoroL10n.Compose.navigationNewPost
        case .reply:
            return MoroL10n.Compose.navigationReply
        case .quote:
            return MoroL10n.Compose.navigationQuote
        case .edit:
            return MoroL10n.Compose.navigationEdit
        }
    }

    private var originalPostPresentationStyle: ComposeOriginalPostView.PresentationStyle {
        switch viewModel.context {
        case .quote:
            return .quote
        case .newPost, .reply, .edit:
            return .reply
        }
    }
    
    // MARK: - Content Warning Section

    private var contentWarningSection: some View {
        ComposeContentWarningField(text: $viewModel.contentWarning)
    }
    
    // MARK: - Input Section
    
    @ViewBuilder
    private var inputSection: some View {
        VStack(alignment: .leading, spacing: usesCompactReplyComposerLayout ? theme.spacing.xs : theme.spacing.s) {
            composeIdentityHeader

            if viewModel.isContentWarningActive {
                contentWarningSection
            }

            textInputSection
                .zIndex(1)

            if !viewModel.mediaAttachments.isEmpty {
                mediaAttachmentsSection
                    .zIndex(0)
            }

            if viewModel.isPollActive {
                pollSection
            }
        }
        .padding(.horizontal, theme.spacing.m)
        .padding(.top, usesCompactReplyComposerLayout ? theme.spacing.xs : theme.spacing.s)
        .padding(.bottom, usesCompactReplyComposerLayout ? theme.spacing.s : theme.spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var composeIdentityHeader: some View {
        let avatar = currentUserAvatar
        let switchTitle = viewModel.selectedPostingAccount?.displayTitle
            ?? currentPostingAccount?.displayNameFormatted
            ?? ""
        let fullHandle = viewModel.selectedPostingAccount?.fullHandle
            ?? currentPostingAccount.map { "@\($0.acct)" }
            ?? ""
        return ComposeIdentityHeaderView(
            avatarURL: avatar.url,
            avatarStaticURL: avatar.staticURL,
            avatarInitials: avatar.initials,
            avatarSeed: avatar.seed,
            avatarSize: usesCompactReplyComposerLayout ? 36 : 40,
            accountDisplayTitle: switchTitle,
            accountFullHandle: fullHandle,
            isUsingAlternatePostingAccount: viewModel.isUsingAlternatePostingAccount,
            hasAccountSwitcherControl: viewModel.hasAccountSwitcherControl,
            canSwitchPostingAccount: viewModel.canSwitchPostingAccount,
            switchAccountAccessibilityLabel: MoroL10n.Compose.switchAccountAccessibility(switchTitle),
            onTapAccountAvatar: {
                inputMode = .idle
                destination = .accountPicker
            },
            supportsAudienceConfiguration: supportsAudienceConfiguration,
            visibility: viewModel.visibility,
            quotePolicy: viewModel.quotePolicy,
            showsQuotePolicyOption: showsQuotePolicyOption,
            isAudienceCustomized: isAudienceConfigurationCustomized,
            visibilityIcon: visibilityIcon,
            audienceSummary: audienceConfigurationSummary,
            onSelectVisibility: { viewModel.selectVisibility($0) },
            onSelectQuotePolicy: { viewModel.quotePolicy = $0 }
        )
    }
    
    // MARK: - Reply Context Hint
    
    @ViewBuilder
    private func replyContextHint(originalStatus: Status) -> some View {
        HStack(spacing: 4) {
            Text(MoroL10n.Compose.replyHint)
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.textSecondary)
            Text("@\(originalStatus.account.username)")
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.primary500)
        }
        .padding(.bottom, theme.spacing.xs)
    }
    
    // MARK: - Text Input Section

    private var textEditorFocus: Binding<Bool> {
        Binding(
            get: { inputMode.requestsTextFocus },
            set: { isFocused in
                inputMode = inputMode.updatingTextFocus(isFocused)
            }
        )
    }

    private func toggleEmojiPicker() {
        inputMode = inputMode.togglingEmojiPicker()
    }

    private func updateEmojiPickerHeight(from notification: Notification) {
        guard
            inputMode == .keyboard,
            let value = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue,
            let height = ComposeInputLayout.emojiPickerHeight(from: value.cgRectValue),
            abs(emojiPickerHeight - height) >= 1
        else { return }
        emojiPickerHeight = height
    }
    
    // Computed property for placeholder text
    private var placeholderText: String {
        switch viewModel.context {
        case .newPost:
            return MoroL10n.Compose.placeholderNewPost
        case .reply:
            return MoroL10n.Compose.placeholderReply
        case .quote:
            return MoroL10n.Compose.placeholderQuote
        case .edit:
            return MoroL10n.Compose.placeholderEdit
        }
    }
    
    @ViewBuilder
    private var textInputSection: some View {
        ComposeTextViewRepresentable(
            text: $viewModel.content,
            selection: $textSelection,
            selectionCommand: $textSelectionCommand,
            isFocused: textEditorFocus,
            hasMarkedText: $hasMarkedText,
            isExpanded: isExpandedEditor,
            minimumHeight: viewModel.isPollActive ? 100 : (usesCompactReplyComposerLayout ? 120 : 180),
            inputMode: inputMode,
            emojiPickerHeight: emojiPickerHeight,
            emojiViewModel: autocomplete.emojiCatalog,
            emojiInput: emojiInput,
            hasEmojiHost: accountHost != nil,
            isSceneActive: scenePhase == .active,
            playAnimations: settings.playAnimations,
            playsInlineEmoji: settings.playAnimations && systemPlaysAnimatedImages && !reduceEmojiMotion
                && !lowPowerMode && scenePhase == .active && destination == nil && !isPublishingOrClosing,
            theme: theme,
            textColor: UIColor(theme.colors.textPrimary),
            placeholder: placeholderText,
            placeholderColor: UIColor(theme.colors.textSecondary),
            onPasteImages: pasteImages
        )
        .onGeometryChange(for: CGRect.self) { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            return bounds.intersection(proxy.bounds(of: .scrollView) ?? bounds)
        } action: { rect in
            emojiInput.editor?.setEmojiViewport(rect)
        }
    }

    private func pasteImages(_ providers: [NSItemProvider]) {
        mediaImportFeedback = nil
        viewModel.startPaste(providers: providers, completion: showMediaImportFeedback)
    }

    private var expandedAccountSwitchButton: some View {
        let avatar = currentUserAvatar
        let switchTitle = viewModel.selectedPostingAccount?.displayTitle
            ?? currentPostingAccount?.displayNameFormatted
            ?? ""
        let handle = viewModel.selectedPostingAccount?.fullHandle
            ?? currentPostingAccount.map { "@\($0.acct)" }
            ?? ""
        return Button {
            inputMode = .idle
            destination = .accountPicker
        } label: {
            HStack(spacing: 6) {
                MoroAvatar(
                    imageURL: avatar.url,
                    staticImageURL: avatar.staticURL,
                    initials: avatar.initials,
                    seed: avatar.seed,
                    size: 24
                )
                Text(handle)
                    .font(theme.typography.caption.weight(.medium))
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .moroScaledFont(size: 10, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 36)
            .background(theme.colors.surfaceSubtle, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!viewModel.canSwitchPostingAccount)
        .accessibilityLabel(Text(MoroL10n.Compose.switchAccountAccessibility(switchTitle)))
        .accessibilityIdentifier("compose.accountAvatarButton")
    }

    // MARK: - Media Attachments Section
    
    @ViewBuilder
    private var mediaAttachmentsSection: some View {
        ComposeMediaGridView(
            attachments: viewModel.mediaAttachments,
            onRemove: { attachmentID in
                viewModel.removeMedia(id: attachmentID)
            },
            onEditAlt: { attachmentID in
                guard let attachment = viewModel.mediaAttachment(id: attachmentID) else {
                    return
                }
                editingAltText = attachment.description ?? ""
                destination = .altText(attachmentID: attachmentID)
            },
            onRetry: { attachmentID in
                Task {
                    await retryMediaUpload(attachmentID: attachmentID)
                }
            }
        )
    }

    private var nonMediaPublishDisabledReason: String? {
        switch viewModel.publishBlocker {
        case .mediaUploading, .mediaUploadFailed, .mediaPendingUpload:
            return nil
        default:
            return viewModel.publishDisabledReason
        }
    }

    // MARK: - Poll Section

    @ViewBuilder
    private var pollSection: some View {
        ComposePollEditorView(
            options: $viewModel.pollOptions,
            allowsMultipleChoices: $viewModel.pollMultiple,
            expiresIn: $viewModel.pollExpiresIn,
            maxOptions: viewModel.maxPollOptions,
            maxCharactersPerOption: viewModel.maxPollOptionCharacters,
            canAddOption: viewModel.canAddPollOption,
            canRemoveOption: viewModel.canRemovePollOption,
            hasTooManyOptions: viewModel.hasTooManyPollOptions,
            availableExpirationOptions: viewModel.availablePollExpirationOptions,
            onAddOption: {
                viewModel.addPollOption()
            },
            onRemoveOption: { index in
                viewModel.removePollOption(at: index)
            },
            onClose: {
                viewModel.isPollActive = false
            }
        )
    }

    // MARK: - Bottom Section

    private var bottomSection: some View {
        ComposeBottomSectionView(
            usesCompactReplyComposerLayout: usesCompactReplyComposerLayout,
            validationReason: nonMediaPublishDisabledReason,
            isMediaLimitExceeded: viewModel.publishBlocker == .mediaLimitExceeded,
            remoteTargetResolutionState: viewModel.remoteTargetResolutionState,
            maxMediaAttachments: viewModel.maxMediaAttachments,
            isMediaDisabled: viewModel.isPollActive || !viewModel.canAddMedia,
            showsEmojiPicker: inputMode.showsEmojiPicker,
            isContentWarningActive: viewModel.isContentWarningActive,
            supportsPollConfiguration: supportsPollConfiguration,
            isPollActive: viewModel.isPollActive,
            supportsScheduling: supportsScheduling,
            isSchedulingEnabled: viewModel.isSchedulingEnabled,
            scheduledSummaryText: viewModel.isSchedulingEnabled ? scheduledPublishSummary(for: viewModel.scheduledAt) : "",
            supportsLanguageSelection: supportsLanguageSelection,
            selectedLanguageCode: viewModel.selectedLanguageCode,
            defaultLanguageBehavior: viewModel.effectiveDefaultLanguageBehavior,
            defaultLanguageCode: viewModel.effectiveDefaultLanguageCode,
            recentLanguageOptions: recentLanguageOptions,
            toolbarLanguageBadgeText: toolbarLanguageBadgeText,
            isExplicitLanguageSelection: isExplicitLanguageSelection,
            characterCounterText: inlineCharacterCounterText,
            characterCounterColor: inlineCharacterCounterColor,
            characterCount: viewModel.characterCount,
            maxCharacters: viewModel.maxCharacters,
            onTrimMediaToLimit: { viewModel.trimMediaToInstanceLimit() },
            onRetryRemoteTarget: { viewModel.retryRemoteTargetResolution() },
            onSwitchBackToGlobalAccount: {
                Task { await viewModel.switchBackToGlobalAccount() }
            },
            onOpenPhotoLibrary: { destination = .photoLibrary },
            onOpenCamera: {
                // iPad and the Simulator can be camera-less; presenting
                // .camera anyway raises an exception.
                guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
                Task {
                    if await CameraAccess.requestIfNeeded() {
                        destination = .camera
                    } else {
                        showsCameraAccessAlert = true
                    }
                }
            },
            onOpenFileImporter: { destination = .fileImporter },
            onToggleEmojiPicker: toggleEmojiPicker,
            onToggleContentWarning: {
                withAnimation(AnimationTokens.easing.springSoft) {
                    viewModel.isContentWarningActive.toggle()
                }
            },
            onTogglePoll: {
                if !viewModel.isPollActive && !viewModel.mediaAttachments.isEmpty {
                    AppFeedbackCenter.shared.showInfo(MoroL10n.Compose.toastPollMediaConflict)
                    return
                }
                withAnimation(AnimationTokens.easing.springSoft) {
                    isExpandedEditor = false
                    viewModel.isPollActive.toggle()
                }
            },
            onOpenDrafts: openDrafts,
            onOpenSchedulePicker: openSchedulePicker,
            onSelectLanguageCode: { viewModel.selectLanguageCode($0) },
            onOpenMoreLanguages: { destination = .language }
        )
    }

    private var visibilityOptionLabel: String {
        switch viewModel.visibility {
        case .public:
            return MoroL10n.Compose.visibilityPublic
        case .unlisted:
            return MoroL10n.Compose.visibilityUnlisted
        case .followers:
            return MoroL10n.Compose.visibilityFollowersOnly
        case .direct:
            return MoroL10n.Compose.visibilityMentionedOnly
        case ._other(let value):
            return value
        }
    }

    private var inlineCharacterCounterText: String {
        "\(rawRemainingCharacterCount)"
    }

    private var rawRemainingCharacterCount: Int {
        viewModel.maxCharacters - viewModel.characterCount
    }

    private var inlineCharacterCounterColor: Color {
        if rawRemainingCharacterCount < 0 {
            return theme.colors.error
        }
        if rawRemainingCharacterCount <= 20 {
            return theme.colors.warning
        }
        return theme.colors.textSecondary
    }

    private var supportsScheduling: Bool {
        guard ComposeFeatureAvailability.scheduledPublishing else { return false }
        switch viewModel.context {
        case .edit:
            return false
        case .newPost, .reply, .quote:
            return true
        }
    }

    private var supportsPollConfiguration: Bool {
        switch viewModel.context {
        case .edit:
            return false
        case .newPost, .reply, .quote:
            return true
        }
    }

    private var supportsLanguageSelection: Bool {
        switch viewModel.context {
        case .edit:
            return false
        case .newPost, .reply, .quote:
            return true
        }
    }

    private var supportsAudienceConfiguration: Bool {
        switch viewModel.context {
        case .edit:
            return false
        case .newPost, .reply, .quote:
            return true
        }
    }

    private var showsQuotePolicyOption: Bool {
        switch viewModel.context {
        case .newPost, .reply, .quote:
            return viewModel.visibility == .public || viewModel.visibility == .unlisted
        case .edit:
            return false
        }
    }

    private var usesCompactReplyComposerLayout: Bool {
        switch viewModel.context {
        case .reply, .quote:
            return true
        case .newPost, .edit:
            return false
        }
    }

    private var fixedTextInputHeight: CGFloat {
        switch viewModel.context {
        case .reply, .quote:
            return 132
        case .newPost:
            return 190
        case .edit:
            return 210
        }
    }

    private var primaryActionTitle: String {
        viewModel.isScheduledPublishingActive ? MoroL10n.Compose.actionSchedulePublish : MoroL10n.Compose.actionPublish
    }

    private var publishingButtonText: String {
        viewModel.isScheduledPublishingActive ? MoroL10n.Compose.actionScheduling : MoroL10n.Compose.actionPublishing
    }

    private var toolbarLanguageBadgeText: String? {
        let currentCode = viewModel.selectedLanguageCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !currentCode.isEmpty {
            return compactLanguageBadge(for: currentCode)
        }

        let defaultCode = viewModel.effectiveDefaultLanguageCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !defaultCode.isEmpty else { return nil }
        return compactLanguageBadge(for: defaultCode)
    }

    private var recentLanguageOptions: [String] {
        let selectedCode = PostLanguageCatalog.canonicalLanguageCode(for: viewModel.selectedLanguageCode)
        let defaultCode = PostLanguageCatalog.canonicalLanguageCode(for: viewModel.effectiveDefaultLanguageCode)
        return settings.recentPostLanguageCodes.filter { code in
            !code.isEmpty && code != defaultCode && code != selectedCode
        }
    }

    private var isExplicitLanguageSelection: Bool {
        !viewModel.selectedLanguageCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var audienceConfigurationSummary: String {
        if showsQuotePolicyOption {
            return "\(visibilityOptionLabel) · \(quotePolicyAudienceLabel)"
        }
        return visibilityOptionLabel
    }

    private var isAudienceConfigurationCustomized: Bool {
        if showsQuotePolicyOption {
            return isVisibilityCustomized || isQuotePolicyCustomized
        }
        return isVisibilityCustomized
    }

    private var isVisibilityCustomized: Bool {
        viewModel.visibility != defaultVisibilityBaseline
    }

    private var isQuotePolicyCustomized: Bool {
        showsQuotePolicyOption && viewModel.quotePolicy != .anyone
    }

    private var visibilityIcon: String {
        switch viewModel.visibility {
        case .public:
            return "globe"
        case .unlisted:
            return "lock.open"
        case .followers:
            return "lock"
        case .direct:
            return "at"
        case ._other:
            return "questionmark.circle"
        }
    }

    private var defaultVisibilityBaseline: MastodonVisibility {
        switch viewModel.context {
        case .reply(let status):
            if let rawVisibility = status?.displayStatus.visibility {
                return MastodonVisibility(rawValue: rawVisibility) ?? viewModel.postingAccountDefaultVisibility
            }
            return viewModel.postingAccountDefaultVisibility
        case .newPost, .quote:
            return viewModel.postingAccountDefaultVisibility
        case .edit:
            return viewModel.visibility
        }
    }

    private var quotePolicyAudienceLabel: String {
        switch viewModel.quotePolicy {
        case .anyone:
            return MoroL10n.Compose.quotePolicyLabelAllow
        case .followers:
            return MoroL10n.Compose.quotePolicyLabelFollowers
        case .none:
            return MoroL10n.Compose.quotePolicyLabelNone
        }
    }

    private func compactLanguageBadge(for code: String) -> String {
        let canonical = PostLanguageCatalog.canonicalLanguageCode(for: code)
        let compact = canonical.split(separator: "-").first.map(String.init) ?? canonical
        return compact.uppercased()
    }
    
    // Some accounts use a different public profile domain from the server handling this post.
    private var accountHost: String? {
        let instance = viewModel.apiClient.instanceURL
            ?? viewModel.selectedPostingAccount?.instanceURL
            ?? currentPostingAccount?.url.flatMap(URL.init(string:))
        guard let instance, let host = instance.host?.lowercased() else { return nil }
        return host + (instance.port.map { ":\($0)" } ?? "")
    }

    private var autocompleteToken: ComposeAutocompleteToken? {
        guard inputMode == .keyboard, destination == nil, viewModel.isEditingSourceReady else { return nil }
        let token = ComposeAutocompleteToken.active(
            in: viewModel.content, selection: textSelection, isComposing: hasMarkedText
        )
        // Selecting a suggestion before existing whitespace or punctuation keeps that
        // suffix intact, so the caret can still sit at a token boundary. Close its panel.
        return token == completedAutocompleteToken ? nil : token
    }

    private func insertSuggestion(_ suggestion: ComposeSuggestion, for token: ComposeAutocompleteToken) {
        guard !hasMarkedText, autocompleteToken == token else { return }
        if case .emoji(let emoji) = suggestion {
            emojiInput.editor?.insertEmoji(emoji.shortcode, replacing: token.range)
            return
        }
        guard let result = token.inserting(suggestion.completion, into: viewModel.content, selection: textSelection)
        else { return }
        viewModel.content = result.text
        textSelection = result.selection
        textSelectionCommand = ComposeTextSelectionCommand(range: result.selection, scrollsToSelection: true)
        completedAutocompleteToken = ComposeAutocompleteToken.active(in: result.text, selection: result.selection)
    }
    
    private func openSchedulePicker() {
        if viewModel.isSchedulingEnabled {
            pendingScheduledDate = max(viewModel.scheduledAt, viewModel.minimumScheduledDate)
        } else {
            pendingScheduledDate = ComposeViewModel.defaultScheduledDate()
            if pendingScheduledDate < viewModel.minimumScheduledDate {
                pendingScheduledDate = ComposeViewModel.defaultScheduledDate(
                    from: viewModel.minimumScheduledDate
                )
            }
        }
        destination = .schedule
    }

    private func applyScheduledDate() {
        viewModel.isSchedulingEnabled = true
        viewModel.scheduledAt = pendingScheduledDate
        destination = nil
    }

    private func clearScheduledDate() {
        viewModel.isSchedulingEnabled = false
        pendingScheduledDate = ComposeViewModel.defaultScheduledDate()
        destination = nil
    }

    private func openDrafts() {
        if let blocker = viewModel.draftPersistenceBlocker {
            AppFeedbackCenter.shared.showError(blocker)
            return
        }

        if viewModel.hasDraftableContent {
            let draft = viewModel.makeDraft(category: .auto)
            guard draftStore.save(draft) else {
                AppFeedbackCenter.shared.showError(MoroL10n.ComposeDrafts.saveFailed)
                return
            }
        }

        destination = .drafts
    }

    private func autosaveDraftIfNeeded() {
        guard viewModel.hasDraftableContent else { return }
        let draft = viewModel.makeDraft(category: .auto)
        guard draft.payload.hasSubstantivePayload else { return }
        if !draftStore.save(draft) {
            AppLogger.error("Failed to autosave compose draft while entering background")
        }
    }

    private func saveDraftAndDismiss() {
        if let blocker = viewModel.draftPersistenceBlocker {
            AppFeedbackCenter.shared.showError(blocker)
            return
        }

        let draft = viewModel.makeDraft(category: .manual)
        guard draftStore.save(draft) else {
            AppFeedbackCenter.shared.showError(MoroL10n.ComposeDrafts.saveFailed)
            return
        }

        AppFeedbackCenter.shared.showSuccess(MoroL10n.ComposeDrafts.saved)
        dismissComposer()
    }

    private func discardDraftAndDismiss() {
        viewModel.cancelSharedImports()
        sharedImportTask?.cancel()
        if let draftID = viewModel.activeDraftID {
            guard draftStore.removeDraft(id: draftID) else {
                AppFeedbackCenter.shared.showError(MoroL10n.ComposeDrafts.saveFailed)
                return
            }
        }
        viewModel.clearActiveDraftReference()
        dismissComposer(discardDraft: true)
    }
    
    // MARK: - Actions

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
    
    private func handleImageSelection(_ image: UIImage) async {
        mediaImportFeedback = nil
        showMediaImportFeedback(await viewModel.importCameraImage(image))
    }
    
    private func retryMediaUpload(attachmentID: String) async {
        if let attachment = viewModel.mediaAttachment(id: attachmentID),
           attachment.sharedImportItemID != nil,
           !attachment.hasLocalReuploadSource {
            startSharedImports(retry: true)
            return
        }
        showMediaImportFeedback(
            await viewModel.retryMediaUpload(attachmentID: attachmentID)
        )
    }

    private func startSharedImports(retry: Bool = false) {
        guard sharedEditingSession.isActive, scenePhase == .active,
              sharedImportTask == nil, !isCompletingPublish else { return }
        // The extension or another surface may have changed staging while we were away.
        viewModel.refreshPendingSharedMedia()
        if retry { attemptedSharedImportIDs.subtract(pendingSharedImportIDs) }
        // Ask iOS for extra time so a batch keeps uploading for a while after the person
        // switches away. If the time runs out, the batch resumes on returning (see scenePhase).
        let backgroundAssertion = SharedImportBackgroundAssertion()
        let liveSession = session
        sharedImportTask = Task { @MainActor in
            defer {
                liveSession.sharedImportTask = nil
                backgroundAssertion.end()
                if liveSession.sharedImportInterrupted, liveSession.isSceneActive, !liveSession.pendingSharedImportIDs.isEmpty {
                    // The batch was cut short by going to the background; resume it once.
                    liveSession.sharedImportInterrupted = false
                    startSharedImports(retry: true)
                }
            }
            var initial = hasProcessedSharedImport ? nil : sharedImport
            while !Task.isCancelled {
                let incoming: SharedComposeAttachmentImportPayload
                let isInitialImport: Bool
                if let first = initial {
                    initial = nil
                    hasProcessedSharedImport = true
                    incoming = first
                    isInitialImport = true
                } else if let next = nextPendingSharedImport() {
                    incoming = next
                    isInitialImport = false
                } else { break }
                attemptedSharedImportIDs.insert(incoming.stagingItemID)
                let outcome = await viewModel.importSharedAttachments(from: incoming, draftStore: draftStore)
                if outcome == .withdrawn {
                    // Cancelled in the share sheet after Moro had already opened it.
                    pendingSharedImportIDs.remove(incoming.stagingItemID)
                    if pendingSharedImportIDs.isEmpty { sharedImportMessage = nil }
                    if isInitialImport,
                       viewModel.activeDraftID == ComposeDraftStore.sharedDraftIDPrefix + incoming.stagingItemID,
                       !viewModel.mediaAttachments.contains(where: { $0.uploadState.isUploaded }) {
                        // The editor exists only for that share: close it and leave nothing behind.
                        discardDraftAndDismiss()
                        break
                    }
                    continue
                }
                if Task.isCancelled || outcome == .cancelled {
                    attemptedSharedImportIDs.remove(incoming.stagingItemID)
                    hasProcessedSharedImport = true // Resume from the fresh, remaining staged files.
                    break
                }
                if outcome == .complete {
                    pendingSharedImportIDs.remove(incoming.stagingItemID)
                    if pendingSharedImportIDs.isEmpty { sharedImportMessage = nil }
                    AppFeedbackCenter.shared.showInfo(MoroL10n.Compose.toastImportComplete)
                } else {
                    pendingSharedImportIDs.insert(incoming.stagingItemID)
                    sharedImportMessage = viewModel.sharedImportFailureMessage ?? MoroL10n.ShareImport.retryMessage
                }
            }
        }
    }

    private func switchPostingAccount(
        to sessionID: String,
        removeRemoteDraftMedia: Bool = false
    ) async {
        guard sessionID != viewModel.postingSessionID else { return }
        if viewModel.willRequireRemovingRemoteDraftMedia(
            forSwitchingTo: sessionID,
            removeRemoteDraftMedia: removeRemoteDraftMedia
        ) {
            pendingRemoteMediaSwitchTargetID = sessionID
            return
        }

        let previousImport = sharedImportTask
        let hadSharedImport = !viewModel.activeSharedImportItemIDs.isEmpty
        if previousImport != nil {
            viewModel.cancelSharedImports()
            previousImport?.cancel()
            await previousImport?.value
        }

        let outcome = await viewModel.switchPostingAccount(
            to: sessionID,
            removeRemoteDraftMedia: removeRemoteDraftMedia
        )

        switch outcome {
        case .unchanged:
            if previousImport != nil, hadSharedImport {
                startSharedImports(retry: true)
            }
        case .switched:
            publishFailureMessage = nil
            publishDraftSaved = nil
            mediaImportFeedback = nil
            if hadSharedImport {
                attemptedSharedImportIDs.removeAll()
                startSharedImports(retry: true)
            }
        case .requiresRemovingRemoteDraftMedia(let targetSessionID, _):
            pendingRemoteMediaSwitchTargetID = targetSessionID
            if previousImport != nil, hadSharedImport {
                startSharedImports(retry: true)
            }
        case .unavailable:
            AppFeedbackCenter.shared.showError(MoroL10n.Compose.accountSwitchFailed)
            if previousImport != nil, hadSharedImport {
                startSharedImports(retry: true)
            }
        }
    }

    private func restoreDraftFromSheet(_ draft: ComposeDraft) async {
        let previousImport = sharedImportTask
        previousImport?.cancel()
        await previousImport?.value

        let result = await viewModel.restoreDraft(draft)
        switch result {
        case .restored:
            AppFeedbackCenter.shared.showInfo(MoroL10n.ComposeDrafts.restored)
        case .restoredWithAccountSwitch:
            AppFeedbackCenter.shared.showInfo(MoroL10n.ComposeDrafts.restored)
        case .restoredFromSignedOutAccount:
            AppFeedbackCenter.shared.showInfo(MoroL10n.Compose.accountSwitchRemovedAccountDraft)
        case .switchFailed:
            AppFeedbackCenter.shared.showError(MoroL10n.Compose.accountSwitchFailed)
            return
        }

        publishFailureMessage = nil
        publishDraftSaved = nil
        mediaImportFeedback = nil
        hasProcessedSharedImport = true
        attemptedSharedImportIDs.removeAll()
        pendingSharedImportIDs.removeAll()
        sharedImportMessage = nil
        textSelection = NSRange(location: (viewModel.content as NSString).length, length: 0)
        startSharedImports()
    }

    private func nextPendingSharedImport() -> SharedComposeAttachmentImportPayload? {
        let pending = draftStore.pendingSharedStagingItems().filter { item in
            guard !attemptedSharedImportIDs.contains(item.id) else { return false }
            if viewModel.activeSharedImportItemIDs.contains(item.id) {
                return true
            }
            guard item.accountID == nil || item.accountID == viewModel.sharedImportAccountID else { return false }
            let owner = draftStore.draftOwningSharedImport(item.id)
            return owner == nil || (owner?.accountID == viewModel.sharedImportAccountID
                && owner?.id == viewModel.activeDraftID)
        }
        guard let item = pending.first(where: { $0.id == SharedComposeHandoff.shared.requestedItemID }) ?? pending.first else { return nil }
        return SharedComposeAttachmentImportPayload(stagingItemID: item.id, sourceApplication: item.sourceApplication,
            attachments: item.attachments, text: item.payload.content)
    }

    private func ignorePendingSharedImports() {
        if viewModel.sharedStagingUnreadable {
            // The queue cannot be decoded, so the remaining files cannot be identified one by
            // one. Discarding is explicit: repair the index and keep what already uploaded.
            guard viewModel.discardRemainingSharedImports(using: draftStore) else {
                AppFeedbackCenter.shared.showError(MoroL10n.ShareImport.retryMessage)
                return
            }
            pendingSharedImportIDs.removeAll()
            sharedImportMessage = nil
            if viewModel.hasDraftableContent { _ = draftStore.save(viewModel.makeDraft(category: .auto)) }
            return
        }
        do {
            let stagedIDs = Set(try draftStore.pendingSharedStagingItemsForPublishing().map(\.id))
            for id in pendingSharedImportIDs {
                if stagedIDs.contains(id), !draftStore.removePendingSharedStagingItem(id: id) {
                    AppFeedbackCenter.shared.showError(MoroL10n.ShareImport.retryMessage)
                    return
                }
                SharedComposeHandoff.shared.acknowledge(id)
            }
        } catch {
            AppFeedbackCenter.shared.showError(MoroL10n.ShareImport.retryMessage)
            return
        }
        for attachment in viewModel.mediaAttachments where !attachment.uploadState.isUploaded
            && attachment.sharedImportItemID.map({ pendingSharedImportIDs.contains($0) }) == true {
            _ = viewModel.removeMedia(id: attachment.id)
        }
        pendingSharedImportIDs.removeAll()
        sharedImportMessage = nil
        viewModel.refreshPendingSharedMedia()
        if viewModel.hasDraftableContent { _ = draftStore.save(viewModel.makeDraft(category: .auto)) }
    }

    private func scheduledPublishSummary(for date: Date) -> String {
        MoroL10n.Compose.scheduleSummary(scheduledDateText(date))
    }

    private func scheduledDateText(_ date: Date) -> String {
        date.formatted(.dateTime.month().day().hour().minute())
    }
    
    private func handleFileSelection(_ url: URL) async {
        mediaImportFeedback = nil
        showMediaImportFeedback(await viewModel.importFile(at: url))
    }

    private func showMediaImportFeedback(_ outcome: ComposeViewModel.MediaImportOutcome) {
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
    
    private func publish() async {
        // Check if we need to ask before posting without alt text
        if AppSettings.shared.askBeforePostingWithoutAltText {
            if viewModel.hasMediaWithoutAltText {
                destination = .missingAltTextConfirmation
                return
            }
        }
        
        await performPublish()
    }
    
    private func performPublish() async {
        guard !viewModel.isPublishing, !isCompletingPublish else { return }
        publishFailureMessage = nil
        publishDraftSaved = nil
        AppLogger.debug("[Compose] Publish started")
        do {
            let result = try await viewModel.publish()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            isCompletingPublish = true
            // The presentation owner clears its binding before any refresh callback.
            // Keep the progress indicator active until the composer has disappeared.
            AppLogger.debug("[Compose] Publish succeeded; requesting dismissal")
            dismissComposer()
            switch result {
            case .posted(let status):
                if viewModel.isUsingAlternatePostingAccount,
                   let handle = viewModel.selectedPostingAccount?.shortHandle {
                    AppFeedbackCenter.shared.showSuccess(MoroL10n.Compose.successPostedAs(handle))
                    if viewModel.isAlternateAccountOnSameInstanceAsGlobal && viewModel.isReplyOrQuoteTargetActive {
                        onPublish?(status)
                    }
                } else {
                    AppFeedbackCenter.shared.showSuccess(MoroL10n.Compose.successPosted)
                    onPublish?(status)
                }
            case .scheduled(let scheduledStatus):
                let dateText = scheduledDateText(scheduledStatus.scheduledAt)
                if viewModel.isUsingAlternatePostingAccount,
                   let handle = viewModel.selectedPostingAccount?.shortHandle {
                    AppFeedbackCenter.shared.showSuccess(
                        MoroL10n.Compose.scheduleSuccessAs(handle, dateText)
                    )
                } else {
                    AppFeedbackCenter.shared.showSuccess(
                        MoroL10n.Compose.scheduleSuccess(dateText)
                    )
                }
            }
            if let draftID = viewModel.activeDraftID {
                // Publishing already verified that this editor has no pending shared files.
                _ = draftStore.removeDraft(id: draftID, removeStaging: false)
                viewModel.clearActiveDraftReference()
            }
        } catch {
            publishFailureMessage = ComposePublishFailure.message(for: error)
            if viewModel.hasDraftableContent {
                let draft = viewModel.makeDraft(category: .auto)
                publishDraftSaved = draftStore.save(draft)
            }
            AppLogger.error("Failed to publish: \(error)")
        }
    }

    private func dismissComposer(discardDraft: Bool = false) {
        inputMode = .idle
        if let onFinishDismiss {
            onFinishDismiss(session, discardDraft)
            return
        }
        session.teardown(discardDraft: discardDraft)
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    @ViewBuilder private var publishFailureNotice: some View {
        if let publishFailureMessage {
            HStack(alignment: .top, spacing: theme.spacing.s) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(theme.colors.error)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(publishFailureMessage)
                        .foregroundStyle(theme.colors.textPrimary)
                    if let publishDraftSaved {
                        Text(publishDraftSaved ? MoroL10n.ComposeDrafts.saved : MoroL10n.ComposeDrafts.saveFailed)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .font(theme.typography.caption)
            .padding(theme.spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.colors.surfaceSubtle)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("compose.publishError")
        }
    }
    
}

// MARK: - Camera View

/// Asks for camera access before the picker opens, so a denial gets a clear path to
/// Settings instead of a black camera screen.
@MainActor
enum CameraAccess {
    static func requestIfNeeded() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            return false
        }
    }
}

struct CameraView: UIViewControllerRepresentable {
    let onImageCaptured: (UIImage) -> Void
    
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        // Stills only — video recording would also require NSMicrophoneUsageDescription.
        // Users can still attach videos via the Photos picker (PHPicker).
        picker.mediaTypes = ["public.image"]
        picker.delegate = context.coordinator
        return picker
    }
    
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    
    func makeCoordinator() -> Coordinator {
        Coordinator(onImageCaptured: onImageCaptured)
    }
    
    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
        nonisolated deinit {}

        let onImageCaptured: (UIImage) -> Void
        
        init(onImageCaptured: @escaping (UIImage) -> Void) {
            self.onImageCaptured = onImageCaptured
        }
        
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
            if let image = info[.originalImage] as? UIImage {
                onImageCaptured(image)
            }
            picker.dismiss(animated: true)
        }
        
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            picker.dismiss(animated: true)
        }
    }
}

private final class ComposeEmojiInputTarget {
    nonisolated deinit {}
    weak var editor: ComposeUIKitTextView?
}

private struct ComposeTextViewRepresentable: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    @Binding var selectionCommand: ComposeTextSelectionCommand?
    @Binding var isFocused: Bool
    @Binding var hasMarkedText: Bool

    let isExpanded: Bool
    let minimumHeight: CGFloat
    let inputMode: ComposeInputMode
    let emojiPickerHeight: CGFloat
    let emojiViewModel: CustomEmojiViewModel?
    let emojiInput: ComposeEmojiInputTarget
    let hasEmojiHost: Bool
    let isSceneActive: Bool
    let playAnimations: Bool
    let playsInlineEmoji: Bool
    let theme: MoroTheme
    let textColor: UIColor
    let placeholder: String
    let placeholderColor: UIColor
    let onPasteImages: ([NSItemProvider]) -> Void

    func makeUIView(context: Context) -> ComposeUIKitTextView {
        let textView = ComposeUIKitTextView(emojiLayout: ComposeEmojiLayoutManager())
        emojiInput.editor = textView
        textView.onPasteImages = onPasteImages
        textView.backgroundColor = .clear
        textView.isOpaque = false
        textView.textColor = textColor
        context.coordinator.updateFont(textView)
        textView.isScrollEnabled = isExpanded
        textView.alwaysBounceVertical = isExpanded
        textView.showsVerticalScrollIndicator = isExpanded
        textView.keyboardDismissMode = .interactive
        textView.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 12, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.accessibilityIdentifier = "compose.textInput"
        textView.text = text
        textView.updatePlaceholder(text: placeholder, color: placeholderColor)
        textView.selectedRange = clampedRange(selection, in: textView.textStorage.length)
        context.coordinator.updateHighlighting(textView)
        textView.delegate = context.coordinator
        textView.setEmojiPlaybackEnabled(playsInlineEmoji)
        textView.updateFocusRequest(isFocused)
        return textView
    }

    func updateUIView(_ textView: ComposeUIKitTextView, context: Context) {
        context.coordinator.parent = self
        textView.onPasteImages = onPasteImages
        context.coordinator.updateFont(textView)
        if textView.isScrollEnabled != isExpanded {
            textView.isScrollEnabled = isExpanded
            textView.alwaysBounceVertical = isExpanded
            textView.showsVerticalScrollIndicator = isExpanded
        }
        if textView.text != text, textView.markedTextRange == nil {
            let preservedSelection = clampedRange(
                textView.selectedRange,
                in: (text as NSString).length
            )
            context.coordinator.isUpdatingFromSwiftUI = true
            textView.text = text
            textView.selectedRange = preservedSelection
            context.coordinator.isUpdatingFromSwiftUI = false
            textView.requestSelectionReveal()
        }
        textView.updatePlaceholder(text: placeholder, color: placeholderColor)

        if let command = selectionCommand,
           command.id != context.coordinator.lastAppliedSelectionCommandID,
           textView.markedTextRange == nil {
            let desiredSelection = clampedRange(command.range, in: textView.textStorage.length)
            context.coordinator.isUpdatingFromSwiftUI = true
            textView.selectedRange = desiredSelection
            context.coordinator.isUpdatingFromSwiftUI = false
            context.coordinator.lastAppliedSelectionCommandID = command.id
            context.coordinator.finishSelectionCommand(command.id)

            if command.scrollsToSelection,
               textView.isFirstResponder,
               !textView.isDragging {
                textView.requestSelectionReveal()
            }
        }

        context.coordinator.updateHighlighting(textView)
        textView.setEmojiPlaybackEnabled(playsInlineEmoji)
        textView.updateInputMode(
            inputMode,
            emojiPickerHeight: emojiPickerHeight,
            configuration: ComposeEmojiPickerConfiguration(catalog: emojiViewModel.map(ObjectIdentifier.init),
                hasHost: hasEmojiHost, isSceneActive: isSceneActive, playAnimations: playAnimations,
                colors: theme.colors, dynamicTypeSize: theme.dynamicTypeSize),
            emojiRootView: {
                AnyView(
                    ComposeEmojiInputSurface(
                        emojiViewModel: emojiViewModel,
                        hasEmojiHost: hasEmojiHost,
                        isSceneActive: isSceneActive,
                        playAnimations: playAnimations,
                        onEmojiSelected: { [weak textView] shortcode in
                            textView?.insertEmoji(shortcode)
                        }
                    )
                    .environment(\.moroTheme, theme)
                )
            }
        )

        textView.updateFocusRequest(isFocused)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposeUIKitTextView, context: Context) -> CGSize? {
        guard !isExpanded, let width = proposal.width, width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(minimumHeight, ceil(fitted.height)))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    private func clampedRange(_ range: NSRange, in length: Int) -> NSRange {
        let location = min(max(range.location, 0), length)
        let remaining = max(length - location, 0)
        let rangeLength = min(max(range.length, 0), remaining)
        return NSRange(location: location, length: rangeLength)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
        nonisolated deinit {}

        var parent: ComposeTextViewRepresentable
        var isUpdatingFromSwiftUI = false
        var lastAppliedSelectionCommandID: UUID?
        private var fontSize: MoroPostFontSize?
        private var dynamicType: DynamicTypeSize?
        private var highlightedRevision: Int?
        private var highlightedColors: MoroColors?

        init(parent: ComposeTextViewRepresentable) {
            self.parent = parent
        }

        func updateFont(_ textView: UITextView) {
            let theme = parent.theme
            guard textView.markedTextRange == nil,
                  fontSize != theme.postFontSize || dynamicType != theme.dynamicTypeSize else { return }
            fontSize = theme.postFontSize
            dynamicType = theme.dynamicTypeSize
            textView.font = theme.postUIFont()
            textView.invalidateIntrinsicContentSize()
            highlightedRevision = nil
        }

        func finishSelectionCommand(_ id: UUID) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.selectionCommand?.id == id else { return }
                self.parent.selectionCommand = nil
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            updateHighlighting(textView)
            updateSelectionIfNeeded(textView.selectedRange)
            updateFocusIfNeeded(true)
            (textView as? ComposeUIKitTextView)?.requestSelectionReveal()
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isUpdatingFromSwiftUI else { return }
            updateMarkedText(textView)
            updateHighlighting(textView)
            if parent.text != textView.text {
                parent.text = textView.text
            }
            updateSelectionIfNeeded(textView.selectedRange)
            textView.invalidateIntrinsicContentSize()
            (textView as? ComposeUIKitTextView)?.requestSelectionReveal()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isUpdatingFromSwiftUI else { return }
            updateMarkedText(textView)
            updateHighlighting(textView)
            if let editor = textView as? ComposeUIKitTextView, editor.markedTextRange == nil {
                isUpdatingFromSwiftUI = true
                editor.normalizeEmojiSelection(previous: parent.selection)
                isUpdatingFromSwiftUI = false
            }
            updateSelectionIfNeeded(textView.selectedRange)
            (textView as? ComposeUIKitTextView)?.requestSelectionReveal()
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            updateHighlighting(textView)
            updateSelectionIfNeeded(textView.selectedRange)
            updateFocusIfNeeded(false)
            updateMarkedText(textView)
        }

        func updateHighlighting(_ textView: UITextView) {
            guard !isUpdatingFromSwiftUI else { return }
            isUpdatingFromSwiftUI = true
            defer { isUpdatingFromSwiftUI = false }
            guard let editor = textView as? ComposeUIKitTextView else { return }
            editor.emojiLayout.refresh(in: editor, catalog: parent.emojiViewModel)
            guard editor.markedTextRange == nil else { return }
            let revision = editor.emojiLayout.textRevision
            if highlightedRevision == revision, highlightedColors == parent.theme.colors {
                ComposeTextHighlighter.resetTypingColor(in: editor, to: parent.textColor)
                return
            }
            ComposeTextHighlighter.apply(
                to: textView,
                textColor: parent.textColor,
                tokenColor: UIColor(parent.theme.colors.contentLink)
            )
            highlightedRevision = revision
            highlightedColors = parent.theme.colors
        }

        private func updateMarkedText(_ textView: UITextView) {
            let isComposing = textView.markedTextRange != nil
            if parent.hasMarkedText != isComposing { parent.hasMarkedText = isComposing }
        }

        private func updateSelectionIfNeeded(_ selection: NSRange) {
            guard parent.selection != selection else { return }
            parent.selection = selection
        }

        private func updateFocusIfNeeded(_ focused: Bool) {
            guard parent.isFocused != focused else { return }
            parent.isFocused = focused
        }
    }
}

final class ComposeUIKitTextView: UITextView {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    var onPasteImages: (([NSItemProvider]) -> Void)?

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), isEditable, onPasteImages != nil, UIPasteboard.general.hasImages {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        // Inspect representations only for a user-initiated paste. Never insert
        // an NSTextAttachment or replace the selection for a media-only paste.
        if isEditable, let onPasteImages {
            let providers = UIPasteboard.general.itemProviders
            let selected = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
            if !selected.isEmpty {
                onPasteImages(selected)
                // A separate text item is intentional. Ignore URLs/text renditions of an image.
                let textItems = IndexSet(providers.indices.filter {
                    !providers[$0].hasItemConformingToTypeIdentifier(UTType.image.identifier)
                        && providers[$0].hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                })
                let strings = textItems.compactMap { index -> String? in
                    for type in providers[index].registeredContentTypes(conformingTo: .plainText) {
                        let item = UIPasteboard.general.values(
                            forPasteboardType: type.identifier, inItemSet: IndexSet(integer: index))?.first
                        if let text = item as? String { return text }
                        if let bytes = item as? Data {
                            let encoding: String.Encoding = type == .utf16ExternalPlainText || type == .utf16PlainText
                                ? .utf16 : .utf8
                            if let text = String(data: bytes, encoding: encoding) { return text }
                        }
                    }
                    return nil
                }
                if !strings.isEmpty { insertText(strings.joined(separator: "\n")) }
                return
            }
        }
        super.paste(sender)
    }

    private var requestsFocus = false
    private var needsSelectionReveal = false
    private var emojiInputView: ComposeEmojiInputView?
    private let placeholderLabel = UILabel()
    private var placeholderNeedsMeasurement = true
    private var placeholderMeasurementWidth: CGFloat = -1
    private var placeholderMeasuredSize: CGSize = .zero

    let emojiLayout: ComposeEmojiLayoutManager
    private var emojiPlayback: ComposeEmojiPlayback?
    private var emojiPlaybackEnabled = false
    private var emojiPageScrolling = false
    private var emojiViewport: CGRect?
    // Remember only the separators inserted by the picker/completion, until the caret moves.
    private var recentEmojiInsertion: (range: NSRange, shortcodeRange: NSRange)?

    init(emojiLayout: ComposeEmojiLayoutManager) {
        self.emojiLayout = emojiLayout
        let storage = NSTextStorage()
        let container = NSTextContainer(size: .zero)
        container.widthTracksTextView = true
        storage.addLayoutManager(emojiLayout)
        emojiLayout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        emojiLayout.delegate = emojiLayout
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func insertEmoji(_ shortcode: String, replacing range: NSRange? = nil) {
        guard markedTextRange == nil else { return }
        let edit = ComposeTextEditing.insertingEmoji(shortcode: shortcode, into: text, selection: range ?? selectedRange)
        selectedRange = edit.range
        insertText(edit.replacement)
        let insertion = NSRange(location: edit.range.location, length: edit.replacement.utf16.count)
        let code = NSRange(location: edit.range.location + (edit.replacement.hasPrefix(" ") ? 1 : 0),
                           length: shortcode.utf16.count + 2)
        recentEmojiInsertion = (insertion, code)
    }

    func normalizeEmojiSelection(previous: NSRange) {
        if let inserted = recentEmojiInsertion, selectedRange != NSRange(location: NSMaxRange(inserted.range), length: 0) {
            recentEmojiInsertion = nil
        }
        let atomic = emojiLayout.atomicSelection(selectedRange, previous: previous)
        if selectedRange != atomic { selectedRange = atomic }
    }

    override func deleteBackward() {
        let inserted = recentEmojiInsertion
        recentEmojiInsertion = nil
        let caret = selectedRange.location
        guard markedTextRange == nil, selectedRange.length == 0 else { return super.deleteBackward() }
        let range: NSRange
        if let inserted, NSMaxRange(inserted.range) == caret,
           emojiLayout.emojiEnding(at: NSMaxRange(inserted.shortcodeRange)) == inserted.shortcodeRange {
            range = inserted.range
        } else if let emoji = emojiLayout.emojiEnding(at: caret) {
            range = emoji
        } else {
            return super.deleteBackward()
        }
        // UIKit's smart selection deletion can also eat a space that the author typed.
        // An explicit text replacement targets exactly the emoji and retains native undo.
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: beginningOfDocument, offset: NSMaxRange(range)),
              let emojiRange = textRange(from: start, to: end) else { return super.deleteBackward() }
        replace(emojiRange, withText: "")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopEmojiPlayback() }
        else if emojiPlaybackEnabled { setNeedsLayout() }
        // The initial focus request can arrive before UIKit attaches the editor.
        // Apply it here once attached; normal resigning still updates ComposeInputMode.
        if window != nil, requestsFocus, !isFirstResponder { becomeFirstResponder() }
    }

    func updateFocusRequest(_ requested: Bool) {
        requestsFocus = requested
        if requested, window != nil, !isFirstResponder { becomeFirstResponder() }
        if !requested, isFirstResponder { resignFirstResponder() }
    }

    func requestSelectionReveal() {
        needsSelectionReveal = true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        let leftInset = textContainerInset.left + textContainer.lineFragmentPadding
        let rightInset = textContainerInset.right + textContainer.lineFragmentPadding
        let availableWidth = max(bounds.width - leftInset - rightInset, 0)

        if let font, placeholderLabel.font != font {
            placeholderLabel.font = font
            placeholderNeedsMeasurement = true
        }
        if placeholderNeedsMeasurement || abs(placeholderMeasurementWidth - availableWidth) >= 0.5 {
            placeholderMeasuredSize = placeholderLabel.sizeThatFits(
                CGSize(width: availableWidth, height: .greatestFiniteMagnitude)
            )
            placeholderMeasurementWidth = availableWidth
            placeholderNeedsMeasurement = false
        }

        let desiredFrame = CGRect(
            x: leftInset,
            y: textContainerInset.top,
            width: availableWidth,
            height: placeholderMeasuredSize.height
        )
        if placeholderLabel.frame != desiredFrame {
            placeholderLabel.frame = desiredFrame
        }

        if needsSelectionReveal, isFirstResponder, let selectedTextRange {
            needsSelectionReveal = false
            let caret = caretRect(for: selectedTextRange.end).insetBy(dx: 0, dy: -12)
            scrollRectToVisible(caret, animated: false)
        }
        updateEmojiPlayback()
    }

    func setEmojiPlaybackEnabled(_ enabled: Bool) {
        guard emojiPlaybackEnabled != enabled else { return }
        emojiPlaybackEnabled = enabled
        if enabled { setNeedsLayout() } else { stopEmojiPlayback() }
    }

    func setEmojiPageScrolling(_ scrolling: Bool) {
        guard emojiPageScrolling != scrolling else { return }
        emojiPageScrolling = scrolling
        if scrolling { stopEmojiPlayback() } else if emojiPlaybackEnabled { setNeedsLayout() }
    }

    /// SwiftUI supplies the outer page clip. An expanded editor also scrolls its native content.
    func setEmojiViewport(_ rect: CGRect) {
        guard emojiViewport != rect else { return }
        emojiViewport = rect
        if emojiPlaybackEnabled && !emojiPageScrolling && emojiLayout.hasEmoji { setNeedsLayout() }
    }

    private func updateEmojiPlayback() {
        guard emojiPlaybackEnabled, !emojiPageScrolling, emojiLayout.hasEmoji, let window else {
            stopEmojiPlayback()
            return
        }
        let clip = emojiViewport?.offsetBy(dx: bounds.minX, dy: bounds.minY) ?? bounds
        let visible = bounds.intersection(clip).intersection(convert(window.bounds, from: window))
        guard !visible.isEmpty else { stopEmojiPlayback(); return }
        let playback = emojiPlayback ?? ComposeEmojiPlayback()
        emojiPlayback = playback
        playback.update(in: self, viewport: visible)
    }

    private func stopEmojiPlayback() {
        emojiPlayback?.stop(in: self)
        emojiPlayback = nil
    }

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        if isScrollEnabled {
            super.scrollRectToVisible(rect, animated: animated)
        } else {
            // A growing editor delegates caret visibility to the page's single scroll view.
            var ancestor = superview
            while let view = ancestor {
                if let scrollView = view as? UIScrollView {
                    scrollView.scrollRectToVisible(convert(rect, to: scrollView), animated: animated)
                    break
                }
                ancestor = view.superview
            }
        }
    }

    private func configure() {
        placeholderLabel.numberOfLines = 0
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)
    }

    func updatePlaceholder(text: String, color: UIColor) {
        var needsLayout = false

        if placeholderLabel.text != text {
            placeholderLabel.text = text
            needsLayout = true
        }
        if placeholderLabel.textColor != color {
            placeholderLabel.textColor = color
        }
        if let font, placeholderLabel.font != font {
            placeholderLabel.font = font
            needsLayout = true
        }

        let shouldHidePlaceholder = !self.text.isEmpty
        if placeholderLabel.isHidden != shouldHidePlaceholder {
            placeholderLabel.isHidden = shouldHidePlaceholder
        }
        if accessibilityLabel != text {
            accessibilityLabel = text
        }

        if needsLayout {
            placeholderNeedsMeasurement = true
            setNeedsLayout()
        }
    }

    func updateInputMode(
        _ mode: ComposeInputMode,
        emojiPickerHeight: CGFloat,
        configuration: ComposeEmojiPickerConfiguration,
        emojiRootView: () -> AnyView
    ) {
        var shouldReloadInputViews = false

        switch mode {
        case .emoji:
            let pickerInputView: ComposeEmojiInputView
            if let emojiInputView {
                pickerInputView = emojiInputView
                if pickerInputView.update(
                    configuration: configuration, rootView: emojiRootView,
                    preferredHeight: emojiPickerHeight
                ) {
                    shouldReloadInputViews = true
                }
            } else {
                let newInputView = ComposeEmojiInputView(
                    configuration: configuration, rootView: emojiRootView(),
                    preferredHeight: emojiPickerHeight
                )
                emojiInputView = newInputView
                pickerInputView = newInputView
            }

            if inputView !== pickerInputView {
                inputView = pickerInputView
                shouldReloadInputViews = true
            }

        case .idle, .keyboard:
            if inputView != nil {
                inputView = nil
                shouldReloadInputViews = true
            }
        }

        if isFirstResponder && shouldReloadInputViews {
            reloadInputViews()
        }
    }

}

struct ComposeEmojiPickerConfiguration: Equatable {
    let catalog: ObjectIdentifier?
    let hasHost: Bool
    let isSceneActive: Bool
    let playAnimations: Bool
    let colors: MoroColors
    let dynamicTypeSize: DynamicTypeSize
}

private final class ComposeEmojiInputView: UIInputView {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private let hostingController: UIHostingController<AnyView>
    private var preferredHeight: CGFloat
    private var configuration: ComposeEmojiPickerConfiguration

    init(configuration: ComposeEmojiPickerConfiguration, rootView: AnyView, preferredHeight: CGFloat) {
        self.configuration = configuration
        self.hostingController = UIHostingController(rootView: rootView)
        self.preferredHeight = preferredHeight
        super.init(
            frame: CGRect(x: 0, y: 0, width: 0, height: preferredHeight),
            inputViewStyle: .keyboard
        )

        allowsSelfSizing = true
        autoresizingMask = [.flexibleWidth]
        backgroundColor = .clear

        let hostedView = hostingController.view!
        hostedView.translatesAutoresizingMaskIntoConstraints = false
        hostedView.backgroundColor = .clear
        addSubview(hostedView)
        NSLayoutConstraint.activate([
            hostedView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostedView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostedView.topAnchor.constraint(equalTo: topAnchor),
            hostedView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: preferredHeight)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: preferredHeight)
    }

    @discardableResult
    func update(configuration: ComposeEmojiPickerConfiguration, rootView: () -> AnyView, preferredHeight: CGFloat) -> Bool {
        if self.configuration != configuration {
            self.configuration = configuration
            hostingController.rootView = rootView()
        }
        guard self.preferredHeight != preferredHeight else { return false }

        self.preferredHeight = preferredHeight
        frame.size.height = preferredHeight
        invalidateIntrinsicContentSize()
        return true
    }
}

private struct ComposeEmojiInputSurface: View {
    let emojiViewModel: CustomEmojiViewModel?
    let hasEmojiHost: Bool
    let isSceneActive: Bool
    let playAnimations: Bool
    let onEmojiSelected: (String) -> Void

    @Environment(\.moroTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            Divider()

            if let emojiViewModel {
                EmojiPickerContentView(
                    emojiViewModel: emojiViewModel,
                    isSceneActive: isSceneActive,
                    playAnimations: playAnimations,
                    onEmojiSelected: onEmojiSelected
                )
            } else if hasEmojiHost {
                VStack(spacing: theme.spacing.s) {
                    ProgressView()
                    Text(MoroL10n.Compose.emojiLoading)
                        .font(theme.typography.caption)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(MoroL10n.Compose.emojiLoadFailed)
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.colors.background)
        .accessibilityIdentifier("compose.emojiPicker")
    }
}

// MARK: - Emoji Picker Content View

struct EmojiPickerContentView: View {
    @ObservedObject var emojiViewModel: CustomEmojiViewModel
    let isSceneActive: Bool
    let playAnimations: Bool
    let onEmojiSelected: (String) -> Void
    
    @Environment(\.moroTheme) private var theme
    
    var body: some View {
        VStack(spacing: 0) {
            if !emojiViewModel.emojiGroups.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: theme.spacing.s) {
                        ForEach(Array(emojiViewModel.emojiGroups.enumerated()), id: \.element.id) { index, group in
                            Button {
                                emojiViewModel.selectGroup(at: index)
                            } label: {
                                Group {
                                    if let coverEmoji = group.emojis.first {
                                        EmojiPickerThumbnail(
                                            url: coverEmoji.staticURL,
                                            size: 28
                                        )
                                    } else {
                                        Image(systemName: "face.smiling")
                                            .moroScaledFont(size: 18)
                                            .foregroundStyle(theme.colors.textSecondary)
                                    }
                                }
                                .frame(width: 44, height: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(
                                            emojiViewModel.selectedGroupIndex == index
                                                ? theme.colors.primary500.opacity(0.12)
                                                : Color.clear
                                        )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(
                                            emojiViewModel.selectedGroupIndex == index
                                                ? theme.colors.primary500.opacity(0.28)
                                                : Color.clear,
                                            lineWidth: 1
                                        )
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(group.name))
                            .accessibilityAddTraits(
                                emojiViewModel.selectedGroupIndex == index ? [.isSelected] : []
                            )
                        }
                    }
                    .padding(.horizontal, theme.spacing.m)
                    .padding(.vertical, theme.spacing.xs)
                }
                .background(theme.colors.background)

                Divider()
            }

            ZStack(alignment: .top) {
                ScrollView {
                    LazyVGrid(columns: [
                        GridItem(.adaptive(minimum: 50), spacing: theme.spacing.m)
                    ], spacing: theme.spacing.m) {
                        ForEach(emojiViewModel.currentGroupEmojis) { emoji in
                            Button(action: {
                                onEmojiSelected(emoji.shortcode)
                            }) {
                                AnimatedEmojiPickerThumbnail(
                                    animatedURL: emoji.url,
                                    staticURL: emoji.staticURL,
                                    isSceneActive: isSceneActive,
                                    animationsEnabled: playAnimations
                                )
                                    .frame(width: 48, height: 48)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(emoji.id)
                            .accessibilityLabel(Text(":\(emoji.shortcode):"))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                    .padding(theme.spacing.m)
                }
                .defaultScrollAnchor(.top)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .id(emojiViewModel.selectedGroupIndex)

                if emojiViewModel.loadState == .loading,
                   emojiViewModel.emojiGroups.isEmpty {
                    emojiLoadingState
                } else if emojiViewModel.loadState == .fail,
                          emojiViewModel.emojiGroups.isEmpty {
                    emojiFailureState
                } else if emojiViewModel.loadState == .finish,
                          emojiViewModel.emojiGroups.isEmpty {
                    emojiEmptyState
                }
            }
        }
        .background(theme.colors.background)
    }

    private var emojiLoadingState: some View {
        VStack(spacing: theme.spacing.s) {
            ProgressView()
            Text(MoroL10n.Compose.emojiLoading)
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.colors.background)
    }

    private var emojiFailureState: some View {
        VStack(spacing: theme.spacing.s) {
            Text(MoroL10n.Compose.emojiLoadFailed)
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.textSecondary)
            Button(MoroL10n.Compose.retry) {
                emojiViewModel.load()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.colors.background)
    }

    private var emojiEmptyState: some View {
        Text(MoroL10n.Emoji.noCustomEmoji)
            .font(theme.typography.caption)
            .foregroundStyle(theme.colors.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.colors.background)
    }
}

struct EmojiPickerThumbnail: View {
    let url: URL
    let size: CGFloat

    @Environment(\.moroTheme) private var theme
    @State private var loaded: (url: URL, image: UIImage)?

    init(url: URL, size: CGFloat = 40) {
        self.url = url
        self.size = size
    }

    var body: some View {
        Group {
            if let loaded, loaded.url == url {
                Image(uiImage: loaded.image)
                    .resizable()
                    .scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.colors.surfaceSubtle)
                    .overlay {
                        Image(systemName: "face.smiling")
                            .moroScaledFont(size: max(size * 0.32, 10))
                            .foregroundStyle(theme.colors.textTertiary)
                    }
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard let image = await InlineEmojiRendering.loadThumbnail(for: url), !Task.isCancelled else { return }
            loaded = (url, image)
        }
    }
}

private struct AnimatedEmojiPickerThumbnail: View {
    let animatedURL: URL
    let staticURL: URL
    let isSceneActive: Bool
    let animationsEnabled: Bool
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var isLoaded = false
    @State private var isVisible = false
    @State private var usesStaticFallback = false

    init(
        animatedURL: URL,
        staticURL: URL,
        isSceneActive: Bool,
        animationsEnabled: Bool,
        size: CGFloat = 40
    ) {
        self.animatedURL = animatedURL
        self.staticURL = staticURL
        self.isSceneActive = isSceneActive
        self.animationsEnabled = animationsEnabled
        self.size = size
    }

    private var activeURL: URL? {
        // This view lives inside a standalone UIHostingController used as UITextView.inputView.
        // That host does not reliably inherit SwiftUI's scenePhase environment. Loading must
        // therefore depend only on cell visibility; scene activity controls playback below.
        guard ComposeEmojiAnimationPolicy.shouldLoadImage(isVisible: isVisible) else {
            return nil
        }
        return ComposeEmojiAnimationPolicy.imageURL(
            animatedURL: animatedURL,
            staticURL: staticURL,
            animationsEnabled: animationsEnabled,
            reduceMotion: reduceMotion,
            usesStaticFallback: usesStaticFallback
        )
    }

    private var shouldAnimate: Bool {
        ComposeEmojiAnimationPolicy.shouldAnimate(
            isVisible: isVisible,
            isSceneActive: isSceneActive,
            animationsEnabled: animationsEnabled,
            reduceMotion: reduceMotion,
            usesStaticFallback: usesStaticFallback
        )
    }

    var body: some View {
        let showsOriginal = animationsEnabled && !reduceMotion && !usesStaticFallback
        ZStack {
            if isVisible {
                // Keep the server's still ready for insertion even when the grid plays
                // its original. Hiding the still avoids stacking two transparent frames.
                EmojiPickerThumbnail(url: staticURL, size: size)
                    .opacity(showsOriginal && isLoaded ? 0 : 1)
            }
            if showsOriginal, let activeURL {
                SDWebRemoteImage(
                    url: activeURL,
                    thumbnailPixelSize: size * displayScale,
                    contentMode: .scaleAspectFit,
                    allowsAnimation: true,
                    isAnimationPlaybackActive: shouldAnimate,
                    animationLoadingMode: .boundedPreview,
                    maximumAnimatedBufferSize: 2 * 1024 * 1024,
                    onLoadStateChange: { isLoaded = $0 },
                    onLoadFailure: {
                        if ComposeEmojiAnimationPolicy.shouldFallbackAfterLoadFailure(
                            animationsEnabled: animationsEnabled, reduceMotion: reduceMotion,
                            usesStaticFallback: usesStaticFallback
                        ) { usesStaticFallback = true }
                    }
                )
                .opacity(isLoaded ? 1 : 0)
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            isVisible = true
        }
        .onDisappear {
            isVisible = false
            isLoaded = false
        }
        .onChange(of: animatedURL) {
            isLoaded = false
            usesStaticFallback = false
        }
        .onChange(of: animationsEnabled) {
            isLoaded = false
            usesStaticFallback = false
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Extracted Composer Subviews & Modifier Boundaries
// Concrete View / ViewModifier types keep ComposeView's generic type metadata shallow and
// bounded so Debug builds stay well within iOS's 1 MB main-thread stack limit on device.

private struct ComposeContentWarningField: View {
    @Environment(\.moroTheme) private var theme
    @Binding var text: String

    var body: some View {
        TextField(
            "",
            text: $text,
            prompt: Text(MoroL10n.Compose.contentWarningPlaceholder)
                .foregroundStyle(theme.colors.textSecondary),
            axis: .vertical
        )
        .textFieldStyle(.plain)
        .font(theme.typography.body)
        .foregroundStyle(theme.colors.textPrimary)
        .tint(theme.colors.primary500)
        .lineLimit(1...3)
        .padding(.horizontal, theme.spacing.m + 5)
        .padding(.vertical, theme.spacing.s)
        .frame(minHeight: 44)
        .accessibilityIdentifier("compose.contentWarningInput")
        .accessibilityLabel(MoroL10n.Compose.contentWarningPlaceholder)
        .background(theme.colors.surfaceSubtle)
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(theme.colors.borderSubtle, lineWidth: 1)
        }
        .overlay(alignment: .leading) {
            Image("ContentWarningHazardStripe")
                .resizable(resizingMode: .tile)
                .frame(width: 5)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .trailing) {
            Image("ContentWarningHazardStripe")
                .resizable(resizingMode: .tile)
                .frame(width: 5)
                .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct ComposeTopNoticeInsetView: View {
    @Environment(\.moroTheme) private var theme

    let sharedImportMessage: String?
    let sharedImportActionsDisabled: Bool
    let mediaImportFeedback: AppFeedbackMessage?
    let onRetrySharedImports: () -> Void
    let onIgnoreSharedImports: () -> Void
    let onDismissMediaFeedback: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let sharedImportMessage {
                VStack(alignment: .leading, spacing: theme.spacing.s) {
                    Text(sharedImportMessage)
                        .font(theme.typography.caption)
                        .accessibilityIdentifier("compose.sharedImportNotice")
                    HStack {
                        Button(MoroL10n.ShareImport.retry, action: onRetrySharedImports)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("compose.sharedImportRetry")
                        Spacer()
                        Button(MoroL10n.ShareImport.ignore, role: .destructive, action: onIgnoreSharedImports)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("compose.sharedImportIgnore")
                    }
                    .font(theme.typography.caption)
                    .disabled(sharedImportActionsDisabled)
                }
                .padding(theme.spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.colors.surfaceSubtle)
            }

            if let feedback = mediaImportFeedback {
                InlineFeedbackCard(
                    kind: feedback.kind,
                    message: feedback.text,
                    actionTitle: MoroL10n.Common.ok,
                    action: onDismissMediaFeedback
                )
                .padding(theme.spacing.m)
                .accessibilityIdentifier("compose.mediaImportError")
            }
        }
    }
}

private struct ComposeBottomSectionView: View {
    @Environment(\.moroTheme) private var theme

    let usesCompactReplyComposerLayout: Bool
    let validationReason: String?
    let isMediaLimitExceeded: Bool
    let remoteTargetResolutionState: ComposeViewModel.RemoteTargetResolutionState
    let maxMediaAttachments: Int
    let isMediaDisabled: Bool
    let showsEmojiPicker: Bool
    let isContentWarningActive: Bool
    let supportsPollConfiguration: Bool
    let isPollActive: Bool
    let supportsScheduling: Bool
    let isSchedulingEnabled: Bool
    let scheduledSummaryText: String
    let supportsLanguageSelection: Bool
    let selectedLanguageCode: String
    let defaultLanguageBehavior: PostLanguageDefaultBehavior
    let defaultLanguageCode: String
    let recentLanguageOptions: [String]
    let toolbarLanguageBadgeText: String?
    let isExplicitLanguageSelection: Bool
    let characterCounterText: String
    let characterCounterColor: Color
    let characterCount: Int
    let maxCharacters: Int
    let onTrimMediaToLimit: () -> Void
    let onRetryRemoteTarget: () -> Void
    let onSwitchBackToGlobalAccount: () -> Void
    let onOpenPhotoLibrary: () -> Void
    let onOpenCamera: () -> Void
    let onOpenFileImporter: () -> Void
    let onToggleEmojiPicker: () -> Void
    let onToggleContentWarning: () -> Void
    let onTogglePoll: () -> Void
    let onOpenDrafts: () -> Void
    let onOpenSchedulePicker: () -> Void
    let onSelectLanguageCode: (String) -> Void
    let onOpenMoreLanguages: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            if let reason = validationReason {
                ComposeValidationBannerView(
                    reason: reason,
                    isMediaLimitExceeded: isMediaLimitExceeded,
                    remoteTargetResolutionState: remoteTargetResolutionState,
                    maxMediaAttachments: maxMediaAttachments,
                    onTrimMediaToLimit: onTrimMediaToLimit,
                    onRetryRemoteTarget: onRetryRemoteTarget,
                    onSwitchBackToGlobalAccount: onSwitchBackToGlobalAccount
                )
            }
            composeToolbar
        }
        .background(theme.colors.background)
    }

    private var composeToolbar: some View {
        HStack(spacing: usesCompactReplyComposerLayout ? theme.spacing.s : theme.spacing.m) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: theme.spacing.s) {
                    mediaMenuButton
                    emojiToggleButton
                    contentWarningButton
                    if supportsPollConfiguration {
                        pollToggleButton
                    }
                    draftsButton
                    if supportsScheduling {
                        scheduleButton
                    }
                    if supportsLanguageSelection {
                        languageMenuButton
                    }
                }
            }
            inlineCharacterCounter
        }
        .padding(.horizontal, theme.spacing.m)
        .padding(.vertical, usesCompactReplyComposerLayout ? theme.spacing.xs : theme.spacing.s)
        // Keep fixed-size toolbar chrome readable without allowing scaled SF Symbols
        // to overflow their 44pt controls. The editor above still receives the
        // user's full Dynamic Type preference.
        .dynamicTypeSize(.xSmall ... .xxxLarge)
    }

    private var mediaMenuButton: some View {
        Menu {
            Button(action: onOpenPhotoLibrary) {
                HStack(spacing: theme.spacing.s) {
                    Image(systemName: "photo.on.rectangle")
                        .moroScaledFont(size: 14)
                        .frame(width: 16)
                    Text(MoroL10n.Compose.mediaPhotoLibrary)
                        .font(theme.typography.caption)
                }
            }

            Button(action: onOpenCamera) {
                HStack(spacing: theme.spacing.s) {
                    Image(systemName: "camera")
                        .moroScaledFont(size: 14)
                        .frame(width: 16)
                    Text(MoroL10n.Compose.mediaTakePhotoOrVideo)
                        .font(theme.typography.caption)
                }
            }

            Button(action: onOpenFileImporter) {
                HStack(spacing: theme.spacing.s) {
                    Image(systemName: "folder")
                        .moroScaledFont(size: 14)
                        .frame(width: 16)
                    Text(MoroL10n.Compose.mediaBrowseFiles)
                        .font(theme.typography.caption)
                }
            }
        } label: {
            toolbarIcon(symbol: "photo", isActive: false, isDisabled: isMediaDisabled)
        }
        .menuStyle(.borderlessButton)
        .disabled(isMediaDisabled)
        .accessibilityLabel(Text(MoroL10n.Compose.toolbarMedia))
        .accessibilityIdentifier("compose.mediaMenu")
    }

    private var emojiToggleButton: some View {
        Button(action: onToggleEmojiPicker) {
            toolbarIcon(
                symbol: showsEmojiPicker ? "keyboard" : "face.smiling",
                isActive: showsEmojiPicker,
                isDisabled: false
            )
        }
        .accessibilityIdentifier("compose.emojiToggle")
        .accessibilityLabel(Text(MoroL10n.Compose.toolbarEmoji))
        .accessibilityAddTraits(showsEmojiPicker ? [.isSelected] : [])
    }

    private var contentWarningButton: some View {
        Button(action: onToggleContentWarning) {
            toolbarIcon(
                symbol: isContentWarningActive ? "exclamationmark.triangle.fill" : "exclamationmark.triangle",
                isActive: isContentWarningActive,
                isDisabled: false,
                activeColor: theme.colors.error
            )
        }
        .accessibilityIdentifier("compose.contentWarningToggle")
        .accessibilityLabel(Text(MoroL10n.Compose.toolbarContentWarning))
        .accessibilityAddTraits(isContentWarningActive ? [.isSelected] : [])
    }

    private var pollToggleButton: some View {
        Button(action: onTogglePoll) {
            toolbarIcon(
                symbol: isPollActive ? "chart.bar.fill" : "chart.bar",
                isActive: isPollActive,
                isDisabled: false
            )
        }
        .accessibilityIdentifier("compose.pollToggle")
        .accessibilityLabel(Text(MoroL10n.Compose.toolbarPoll))
        .accessibilityAddTraits(isPollActive ? [.isSelected] : [])
    }

    private var draftsButton: some View {
        Button(action: onOpenDrafts) {
            toolbarIcon(symbol: "doc.text", isActive: false, isDisabled: false)
        }
        .padding(.leading, theme.spacing.xs)
        .accessibilityLabel(Text(MoroL10n.Compose.toolbarDrafts))
        .accessibilityIdentifier("compose.destination.drafts")
    }

    @ViewBuilder
    private var scheduleButton: some View {
        if isSchedulingEnabled {
            Button(action: onOpenSchedulePicker) {
                configurationChip(
                    icon: "calendar.badge.clock",
                    title: scheduledSummaryText,
                    isActive: true
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("compose.scheduleToggle")
        } else {
            Button(action: onOpenSchedulePicker) {
                toolbarIcon(symbol: "calendar.badge.clock", isActive: false, isDisabled: false)
            }
            .accessibilityLabel(Text(MoroL10n.Compose.scheduleTitle))
            .accessibilityIdentifier("compose.scheduleToggle")
        }
    }

    private var languageMenuButton: some View {
        Menu {
            languageQuickMenuContent
        } label: {
            toolbarLanguageControl
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(Text(MoroL10n.Compose.toolbarLanguage))
        .accessibilityValue(toolbarLanguageBadgeText ?? "")
        .accessibilityIdentifier("compose.languageMenu")
    }

    private var inlineCharacterCounter: some View {
        Text(characterCounterText)
            .moroScaledFont(size: 12, weight: .medium)
            .monospacedDigit()
            .foregroundStyle(characterCounterColor)
            .fixedSize()
            .accessibilityIdentifier("compose.characterCounter")
            .accessibilityLabel(MoroL10n.Compose.accessibilityCharacterProgress)
            .accessibilityValue("\(characterCount)/\(maxCharacters)")
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var toolbarLanguageControl: some View {
        if let languageBadge = toolbarLanguageBadgeText {
            let color = isExplicitLanguageSelection ? theme.colors.primary500 : theme.colors.textSecondary
            Text(languageBadge)
                .moroScaledFont(size: 11, weight: .bold)
                .monospaced()
                .foregroundStyle(color)
                .padding(.horizontal, 8)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill((isExplicitLanguageSelection ? color : theme.colors.surfaceSubtle).opacity(isExplicitLanguageSelection ? 0.12 : 1))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(theme.colors.borderSubtle, lineWidth: 1)
                )
                .frame(minWidth: MoroUtilityButtonMetrics.hitTargetSize, minHeight: MoroUtilityButtonMetrics.hitTargetSize)
        } else {
            toolbarIcon(symbol: "character.bubble", isActive: false, isDisabled: false)
        }
    }

    @ViewBuilder
    private var languageQuickMenuContent: some View {
        let defaultTitle = PostLanguageCatalog.defaultOptionTitle(for: defaultLanguageBehavior)
        let explicitCode = PostLanguageCatalog.canonicalLanguageCode(for: selectedLanguageCode)
        let defaultCode = PostLanguageCatalog.canonicalLanguageCode(for: defaultLanguageCode)

        Section(MoroL10n.Compose.langCurrentDefault) {
            languageChoiceButton(
                title: defaultTitle,
                isSelected: selectedLanguageCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ) {
                onSelectLanguageCode("")
            }
        }

        if !explicitCode.isEmpty && explicitCode != defaultCode && !recentLanguageOptions.contains(explicitCode) {
            Section(MoroL10n.Compose.langCurrentSelection) {
                languageChoiceButton(
                    title: PostLanguageCatalog.displayName(for: explicitCode),
                    isSelected: true
                ) {
                    onSelectLanguageCode(explicitCode)
                }
            }
        }

        if !recentLanguageOptions.isEmpty {
            Section(MoroL10n.Compose.langRecentlyUsed) {
                ForEach(recentLanguageOptions, id: \.self) { code in
                    languageChoiceButton(
                        title: PostLanguageCatalog.displayName(for: code),
                        isSelected: PostLanguageCatalog.canonicalLanguageCode(for: selectedLanguageCode) == code
                    ) {
                        onSelectLanguageCode(code)
                    }
                }
            }
        }

        Section(MoroL10n.Compose.langMore) {
            Button(MoroL10n.Compose.langMoreLanguages, action: onOpenMoreLanguages)
        }
    }

    @ViewBuilder
    private func languageChoiceButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isSelected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func configurationChip(icon: String, title: String, isActive: Bool) -> some View {
        let color = isActive ? theme.colors.primary500 : theme.colors.textSecondary
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .moroScaledFont(size: 11, weight: .semibold)
            Text(title)
                .font(theme.typography.caption)
                .fontWeight(.semibold)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill((isActive ? color : theme.colors.surfaceSubtle).opacity(isActive ? 0.12 : 1))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke((isActive ? color.opacity(0.24) : theme.colors.borderSubtle), lineWidth: 1)
        )
        .frame(minHeight: MoroUtilityButtonMetrics.hitTargetSize)
    }

    private func toolbarIcon(
        symbol: String,
        isActive: Bool,
        isDisabled: Bool,
        activeColor: Color? = nil
    ) -> some View {
        let color = isDisabled
            ? theme.colors.textTertiary
            : (isActive ? (activeColor ?? theme.colors.primary500) : theme.colors.textSecondary)

        return MoroUtilityIconSurface(
            systemImage: symbol,
            isActive: isActive,
            isDisabled: isDisabled,
            activeColor: activeColor,
            inactiveColor: color
        )
    }
}

private struct ComposeValidationBannerView: View {
    @Environment(\.moroTheme) private var theme

    let reason: String
    let isMediaLimitExceeded: Bool
    let remoteTargetResolutionState: ComposeViewModel.RemoteTargetResolutionState
    let maxMediaAttachments: Int
    let onTrimMediaToLimit: () -> Void
    let onRetryRemoteTarget: () -> Void
    let onSwitchBackToGlobalAccount: () -> Void

    private var isResolvingRemoteTarget: Bool {
        if case .resolving = remoteTargetResolutionState { return true }
        return false
    }

    private var isRemoteTargetFailed: Bool {
        if case .failed = remoteTargetResolutionState { return true }
        return false
    }

    private var isRemoteQuoteDisallowed: Bool {
        remoteTargetResolutionState == .quoteDisallowed
    }

    var body: some View {
        HStack(spacing: theme.spacing.s) {
            if isResolvingRemoteTarget {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .moroScaledFont(size: 12, weight: .semibold)
                    .foregroundStyle(theme.colors.warning)
            }

            Text(reason)
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.textSecondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if isMediaLimitExceeded {
                bannerActionButton(
                    title: MoroL10n.Compose.validationMediaLimitKeepFirst(maxMediaAttachments),
                    identifier: "compose.mediaLimitTrimButton",
                    action: onTrimMediaToLimit
                )
            } else if isRemoteTargetFailed {
                HStack(spacing: 6) {
                    bannerActionButton(
                        title: MoroL10n.Compose.retry,
                        identifier: "compose.remoteTargetRetryButton",
                        action: onRetryRemoteTarget
                    )
                    bannerActionButton(
                        title: MoroL10n.Compose.accountSwitchSwitchBack,
                        identifier: "compose.remoteTargetSwitchBackButton",
                        action: onSwitchBackToGlobalAccount
                    )
                }
            } else if isRemoteQuoteDisallowed {
                bannerActionButton(
                    title: MoroL10n.Compose.accountSwitchSwitchBack,
                    identifier: "compose.remoteTargetSwitchBackButton",
                    action: onSwitchBackToGlobalAccount
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.colors.surfaceSubtle)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    isResolvingRemoteTarget
                        ? theme.colors.borderSubtle
                        : theme.colors.warning.opacity(0.25),
                    lineWidth: 1
                )
        )
        .padding(.horizontal, theme.spacing.m)
        .padding(.bottom, theme.spacing.s)
        .accessibilityIdentifier(
            isMediaLimitExceeded
                ? "compose.mediaLimitBanner"
                : "compose.validationBanner"
        )
    }

    private func bannerActionButton(title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(theme.typography.caption.weight(.semibold))
                .foregroundStyle(theme.colors.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.colors.background)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(theme.colors.borderSubtle, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

private struct ComposeIdentityHeaderView: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let avatarURL: URL?
    let avatarStaticURL: URL?
    let avatarInitials: String
    let avatarSeed: String?
    let avatarSize: CGFloat
    let accountDisplayTitle: String
    let accountFullHandle: String
    let isUsingAlternatePostingAccount: Bool
    let hasAccountSwitcherControl: Bool
    let canSwitchPostingAccount: Bool
    let switchAccountAccessibilityLabel: String
    let onTapAccountAvatar: () -> Void
    let supportsAudienceConfiguration: Bool
    let visibility: MastodonVisibility
    let quotePolicy: ComposeViewModel.QuotePolicy
    let showsQuotePolicyOption: Bool
    let isAudienceCustomized: Bool
    let visibilityIcon: String
    let audienceSummary: String
    let onSelectVisibility: (MastodonVisibility) -> Void
    let onSelectQuotePolicy: (ComposeViewModel.QuotePolicy) -> Void

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: theme.spacing.s))
            : AnyLayout(HStackLayout(alignment: .center, spacing: theme.spacing.s))

        layout {
            avatarControl

            if hasAccountSwitcherControl && !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 4)
            }

            if supportsAudienceConfiguration {
                Menu {
                    audienceMenuContent
                } label: {
                    audienceHeaderControl
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("compose.audienceMenu")
            }

            if !hasAccountSwitcherControl && !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, minHeight: MoroUtilityButtonMetrics.hitTargetSize, alignment: .leading)
    }

    @ViewBuilder
    private var avatarControl: some View {
        let avatarView = MoroAvatar(
            imageURL: avatarURL,
            staticImageURL: avatarStaticURL,
            initials: avatarInitials,
            seed: avatarSeed,
            size: avatarSize
        )

        if hasAccountSwitcherControl {
            Button(action: onTapAccountAvatar) {
                HStack(spacing: theme.spacing.s) {
                    avatarView
                        .overlay {
                            if isUsingAlternatePostingAccount {
                                Circle()
                                    .strokeBorder(theme.colors.themeTint, lineWidth: 1.5)
                            }
                        }

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(accountDisplayTitle)
                                .font(theme.typography.caption.weight(.semibold))
                                .foregroundStyle(theme.colors.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Image(systemName: "chevron.down")
                                .moroScaledFont(size: 10, weight: .semibold)
                                .foregroundStyle(theme.colors.textSecondary)
                                .accessibilityHidden(true)
                        }

                        if !accountFullHandle.isEmpty {
                            Text(accountFullHandle)
                                .font(.caption2)
                                .foregroundStyle(theme.colors.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .layoutPriority(-1)
                }
                .frame(minHeight: MoroUtilityButtonMetrics.hitTargetSize, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canSwitchPostingAccount)
            .accessibilityLabel(Text(switchAccountAccessibilityLabel))
            .accessibilityValue(Text(accountFullHandle))
            .accessibilityIdentifier("compose.accountAvatarButton")
        } else {
            avatarView
        }
    }

    @ViewBuilder
    private var audienceMenuContent: some View {
        Section(MoroL10n.Compose.optionVisibility) {
            menuChoiceButton(title: MoroL10n.Compose.visibilityPublic, isSelected: visibility == .public) {
                onSelectVisibility(.public)
            }
            menuChoiceButton(title: MoroL10n.Compose.visibilityUnlisted, isSelected: visibility == .unlisted) {
                onSelectVisibility(.unlisted)
            }
            menuChoiceButton(title: MoroL10n.Compose.visibilityFollowersOnly, isSelected: visibility == .followers) {
                onSelectVisibility(.followers)
            }
            menuChoiceButton(title: MoroL10n.Compose.visibilityMentionedOnly, isSelected: visibility == .direct) {
                onSelectVisibility(.direct)
            }
        }

        if showsQuotePolicyOption {
            Section(MoroL10n.Compose.optionQuote) {
                menuChoiceButton(title: MoroL10n.Compose.quotePolicyAnyone, isSelected: quotePolicy == .anyone) {
                    onSelectQuotePolicy(.anyone)
                }
                menuChoiceButton(title: MoroL10n.Compose.quotePolicyFollowers, isSelected: quotePolicy == .followers) {
                    onSelectQuotePolicy(.followers)
                }
                menuChoiceButton(title: MoroL10n.Compose.quotePolicySelfOnly, isSelected: quotePolicy == .none) {
                    onSelectQuotePolicy(.none)
                }
            }
        }
    }

    private var audienceHeaderControl: some View {
        let color = isAudienceCustomized ? theme.colors.primary500 : theme.colors.textSecondary

        return HStack(spacing: 6) {
            Image(systemName: visibilityIcon)
                .moroScaledFont(size: 13, weight: .semibold)

            Text(audienceSummary)
                .font(theme.typography.caption)
                .fontWeight(.semibold)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Image(systemName: "chevron.down")
                .moroScaledFont(size: 9, weight: .bold)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .frame(minHeight: 34)
        .background(
            Capsule(style: .continuous)
                .fill(isAudienceCustomized ? color.opacity(0.10) : theme.colors.surfaceSubtle)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(isAudienceCustomized ? color.opacity(0.24) : theme.colors.borderSubtle, lineWidth: 1)
        )
        .frame(minHeight: MoroUtilityButtonMetrics.hitTargetSize)
        .contentShape(Capsule(style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(audienceSummary))
    }

    @ViewBuilder
    private func menuChoiceButton(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            if isSelected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

private struct ComposeNavigationChromeModifier: ViewModifier {
    let navigationTitle: String
    let hasDraftableContent: Bool
    let isEditingSourceReady: Bool
    let isPublishingOrClosing: Bool
    let canPublish: Bool
    let isExpandedEditor: Bool
    let canReorderMedia: Bool
    let primaryActionTitle: String
    let publishingButtonText: String
    let onCancel: () -> Void
    let onMinimize: (() -> Void)?
    let onSwitchToInline: (() -> Void)?
    let onToggleExpand: () -> Void
    let onPreview: () -> Void
    let onMediaOrder: () -> Void
    let onPublish: () -> Void

    func body(content: Content) -> some View {
        content
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            // When coordinator-managed, swipe-down minimizes non-empty drafts instead of
            // discarding them; standalone callers keep swipe blocked when unsaved.
            .interactiveDismissDisabled(onMinimize != nil ? isPublishingOrClosing : hasDraftableContent)
            .toolbar {
                ToolbarItemGroup(placement: .cancellationAction) {
                    MoroToolbarButton(MoroL10n.Common.cancel, kind: .close, action: onCancel)
                        .disabled(isPublishingOrClosing)

                    if let onMinimize {
                        Button(action: onMinimize) {
                            Image(systemName: "chevron.down")
                        }
                        .disabled(isPublishingOrClosing)
                        .accessibilityLabel(Text(MoroL10n.Compose.minimizeAccessibilityLabel))
                        .accessibilityIdentifier("compose.minimizeButton")
                    }
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Menu {
                        if let onSwitchToInline {
                            Button(action: onSwitchToInline) {
                                Label(
                                    MoroL10n.Compose.inlineDockAction,
                                    systemImage: "rectangle.bottomthird.inset.filled"
                                )
                            }
                            .accessibilityIdentifier("compose.dockInline")
                        }

                        Button(action: onToggleExpand) {
                            Label(
                                isExpandedEditor ? MoroL10n.ComposeReading.collapse : MoroL10n.ComposeReading.expand,
                                systemImage: isExpandedEditor
                                    ? "arrow.down.right.and.arrow.up.left"
                                    : "arrow.up.left.and.arrow.down.right"
                            )
                        }
                        .accessibilityIdentifier("compose.expandEditor")

                        Button(action: onPreview) {
                            Label(MoroL10n.ComposeReading.preview, systemImage: "eye")
                        }
                        .accessibilityIdentifier("compose.preview")

                        Button(action: onMediaOrder) {
                            Label(MoroL10n.ComposeReading.mediaOrder, systemImage: "arrow.up.arrow.down")
                        }
                        .disabled(!canReorderMedia)
                        .accessibilityIdentifier("compose.mediaOrder")
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .disabled(!isEditingSourceReady || isPublishingOrClosing)
                    .accessibilityLabel(MoroL10n.ComposeReading.options)
                    .accessibilityIdentifier("compose.editorOptions")

                    publishButton
                        .disabled(!canPublish)
                        .accessibilityIdentifier("compose.postButton")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(primaryActionTitle))
                        .accessibilityValue(Text(isPublishingOrClosing ? publishingButtonText : ""))
                }
            }
    }

    /// iOS 26+: the system confirm button with an arrow (the title stays the accessibility label),
    /// so it can move into iPhone Duo's vertical side bar; earlier systems keep the text button.
    @ViewBuilder
    private var publishButton: some View {
        if #available(iOS 26.0, *) {
            Button(role: .confirm, action: onPublish) {
                if isPublishingOrClosing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label(primaryActionTitle, systemImage: "arrow.up")
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
        } else {
            Button(action: onPublish) {
                ZStack {
                    Text(primaryActionTitle)
                        .opacity(isPublishingOrClosing ? 0 : 1)
                    if isPublishingOrClosing {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .fontWeight(.semibold)
            .keyboardShortcut(.return, modifiers: .command)
        }
    }
}

private struct ComposeAlertsModifier: ViewModifier {
    let missingAltPresented: Binding<Bool>
    let discardPresented: Binding<Bool>
    let cameraAccessPresented: Binding<Bool>
    @Binding var removeRemoteDraftMediaTargetID: String?
    let onContinuePublish: () -> Void
    let onSaveDraftAndDismiss: () -> Void
    let onDiscardDraftAndDismiss: () -> Void
    let onConfirmRemoveRemoteMedia: (String) -> Void

    private var removeRemoteDraftMediaPresented: Binding<Bool> {
        Binding(
            get: { removeRemoteDraftMediaTargetID != nil },
            set: { isPresented in
                if !isPresented {
                    removeRemoteDraftMediaTargetID = nil
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .alert(
                MoroL10n.Compose.missingAltTitle,
                isPresented: missingAltPresented
            ) {
                Button(MoroL10n.Common.cancel, role: .cancel) { }
                Button(MoroL10n.Compose.continuePublish, action: onContinuePublish)
            } message: {
                Text(MoroL10n.Compose.missingAltMessage)
            }
            .alert(
                MoroL10n.ComposeDrafts.discardTitle,
                isPresented: discardPresented
            ) {
                Button(MoroL10n.ComposeDrafts.saveDraftAction, action: onSaveDraftAndDismiss)
                Button(MoroL10n.ComposeDrafts.discardAction, role: .destructive, action: onDiscardDraftAndDismiss)
                Button(MoroL10n.Common.cancel, role: .cancel) { }
            }
            .alert(MoroL10n.Compose.cameraAccessTitle, isPresented: cameraAccessPresented) {
                Button(MoroL10n.Compose.cameraAccessOpenSettings) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button(MoroL10n.Common.cancel, role: .cancel) { }
            } message: {
                Text(MoroL10n.Compose.cameraAccessMessage)
            }
            .alert(
                MoroL10n.Compose.accountSwitchRemoteMediaTitle,
                isPresented: removeRemoteDraftMediaPresented,
                presenting: removeRemoteDraftMediaTargetID
            ) { targetSessionID in
                Button(
                    MoroL10n.Compose.accountSwitchRemoveAndSwitch,
                    role: .destructive
                ) {
                    onConfirmRemoveRemoteMedia(targetSessionID)
                }
                Button(MoroL10n.Common.cancel, role: .cancel) { }
            } message: { _ in
                Text(MoroL10n.Compose.accountSwitchRemoteMediaMessage)
            }
    }
}

private struct ComposeMediaAndSheetModifier: ViewModifier {
    let sheetDestination: Binding<ComposeDestination?>
    let photoLibraryPresented: Binding<Bool>
    let fileImporterPresented: Binding<Bool>
    let selectedPhotos: Binding<[PhotosPickerItem]>
    let maxPhotoSelectionCount: Int
    let onPhotoSelectionChanged: ([PhotosPickerItem]) -> Void
    let onFileSelected: (URL) -> Void
    let onSheetDismiss: () -> Void
    let makeSheet: (ComposeDestination) -> ComposeDestinationSheetHost

    func body(content: Content) -> some View {
        content
            .sheet(item: sheetDestination, onDismiss: onSheetDismiss) { target in
                makeSheet(target)
            }
            .photosPicker(
                isPresented: photoLibraryPresented,
                selection: selectedPhotos,
                maxSelectionCount: maxPhotoSelectionCount,
                selectionBehavior: .ordered,
                matching: .any(of: [.images, .videos]),
                preferredItemEncoding: .current
            )
            .fileImporter(
                isPresented: fileImporterPresented,
                allowedContentTypes: [.image, .movie],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        onFileSelected(url)
                    }
                case .failure:
                    break
                }
            }
            .onChange(of: selectedPhotos.wrappedValue) { _, newValue in
                onPhotoSelectionChanged(newValue)
            }
    }
}

private struct ComposeAutocompleteTaskID: Equatable {
    let token: ComposeAutocompleteToken?
    let accountRevision: Int
}

private struct ComposeLifecycleModifier: ViewModifier {
    let scenePhase: ScenePhase
    let autocompleteTaskID: ComposeAutocompleteTaskID
    let accountSyncTaskID: String
    let accountSwitchMediaFeedback: ComposeViewModel.MediaImportFailure?
    let onAppear: () -> Void
    let onDisappear: () -> Void
    let onSharedHandoffReceived: () -> Void
    let onKeyboardFrameChanged: (Notification) -> Void
    let onScenePhaseChanged: (ScenePhase) -> Void
    let onPowerStateChanged: () -> Void
    let onLoadInstanceLimits: () async -> Void
    let onLoadEditingSource: () async -> Void
    let onLoadAutocomplete: () async -> Void
    let onSyncAccountClient: () -> Void
    let onAccountSwitchMediaFeedback: (ComposeViewModel.MediaImportFailure) -> Void

    func body(content: Content) -> some View {
        content
            .onAppear(perform: onAppear)
            .onDisappear(perform: onDisappear)
            .onReceive(NotificationCenter.default.publisher(for: SharedComposeHandoff.received)) { _ in
                onSharedHandoffReceived()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)) { notification in
                onKeyboardFrameChanged(notification)
            }
            .onChange(of: scenePhase) { _, newPhase in
                onScenePhaseChanged(newPhase)
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                onPowerStateChanged()
            }
            .task(priority: .utility) {
                await onLoadInstanceLimits()
            }
            .task {
                await onLoadEditingSource()
            }
            .onChange(of: accountSyncTaskID, initial: true) { _, _ in
                onSyncAccountClient()
            }
            .task(id: autocompleteTaskID) {
                await onLoadAutocomplete()
            }
            .onChange(of: accountSwitchMediaFeedback) { _, failure in
                guard let failure else { return }
                onAccountSwitchMediaFeedback(failure)
            }
    }
}

private struct ComposeDestinationSheetHost: View {
    let destination: ComposeDestination
    @ObservedObject var viewModel: ComposeViewModel
    @ObservedObject var autocomplete: ComposeAutocompleteModel
    let draftStore: ComposeDraftStore
    let currentPostingAccount: Account?
    @Binding var editingAltText: String
    @Binding var pendingScheduledDate: Date
    let onDismissSheet: () -> Void
    let onSelectPostingAccount: (ComposePostingAccount) -> Void
    let onRestoreDraft: (ComposeDraft) -> Void
    let onCapturedImage: (UIImage) -> Void
    let onApplySchedule: () -> Void
    let onClearSchedule: () -> Void

    var body: some View {
        switch destination {
        case .accountPicker:
            ComposeAccountPickerSheet(
                accounts: viewModel.availablePostingAccounts,
                selectedSessionID: viewModel.postingSessionID,
                onSelect: onSelectPostingAccount
            )
        case .preview:
            ComposePreviewSheet(viewModel: viewModel, autocomplete: autocomplete, account: currentPostingAccount)
                .moroNavigationSheetSurface(detents: [.large])
        case .mediaOrder:
            ComposeMediaOrderSheet(viewModel: viewModel)
                .moroNavigationSheetSurface(detents: [.large])
        case .drafts:
            ComposeDraftsSheet(
                accountID: viewModel.effectiveUserID,
                sessionID: viewModel.postingSessionID,
                availableAccounts: viewModel.allowsCrossAccountDrafts ? viewModel.availablePostingAccounts : [],
                draftStore: draftStore,
                onRestore: onRestoreDraft
            )
            .moroNavigationSheetSurface(detents: [.large])
            .accessibilityIdentifier("compose.draftsSheet")
        case .camera:
            CameraView(onImageCaptured: onCapturedImage)
        case .altText(let attachmentID):
            if let attachment = viewModel.mediaAttachment(id: attachmentID) {
                AltTextEditorView(
                    altText: $editingAltText,
                    imageURL: attachment.previewURL ?? attachment.url,
                    onSave: {
                        viewModel.updateMediaAltText(id: attachmentID, altText: editingAltText)
                        onDismissSheet()
                    },
                    onCancel: onDismissSheet
                )
                .moroNavigationSheetSurface(detents: [.large])
            }
        case .language:
            NavigationStack {
                PostLanguagePickerView(
                    title: MoroL10n.Language.composePickerTitle,
                    selectedLanguageCode: Binding(
                        get: { viewModel.selectedLanguageCode },
                        set: { viewModel.selectLanguageCode($0) }
                    ),
                    defaultBehavior: viewModel.effectiveDefaultLanguageBehavior,
                    showsDismissButton: true
                )
            }
            .moroNavigationSheetSurface(detents: [.large])
        case .schedule:
            ComposeSchedulePickerSheet(
                pendingScheduledDate: $pendingScheduledDate,
                minimumScheduledDate: viewModel.minimumScheduledDate,
                isSchedulingEnabled: viewModel.isSchedulingEnabled,
                onCancel: onDismissSheet,
                onConfirm: onApplySchedule,
                onClear: onClearSchedule
            )
            .moroNavigationSheetSurface(detents: [.large])
            .accessibilityIdentifier("compose.scheduleSheet")
        case .photoLibrary, .fileImporter, .missingAltTextConfirmation, .discardConfirmation:
            EmptyView()
        }
    }
}

private struct ComposeSchedulePickerSheet: View {
    @Environment(\.moroTheme) private var theme
    @Binding var pendingScheduledDate: Date
    let minimumScheduledDate: Date
    let isSchedulingEnabled: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void
    let onClear: () -> Void

    private var summaryText: String {
        MoroL10n.Compose.scheduleSummary(
            pendingScheduledDate.formatted(.dateTime.month().day().hour().minute())
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.spacing.l) {
                    Text(summaryText)
                        .font(theme.typography.body.weight(.medium))
                        .foregroundStyle(theme.colors.themeTint)

                    DatePicker(
                        MoroL10n.Compose.optionScheduleDate,
                        selection: $pendingScheduledDate,
                        in: minimumScheduledDate...,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.graphical)
                    .tint(theme.colors.themeTint)

                    Text(MoroL10n.Compose.minimumScheduleHint)
                        .font(theme.typography.caption)
                        .foregroundStyle(theme.colors.textSecondary)

                    if isSchedulingEnabled {
                        Button(role: .destructive, action: onClear) {
                            Text(MoroL10n.Compose.scheduleClear)
                                .font(theme.typography.body)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, theme.spacing.s)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(theme.colors.error)
                        .accessibilityIdentifier("compose.schedule.clear")
                    }
                }
                .padding(.horizontal, theme.spacing.contentHorizontalInset)
                .padding(.vertical, theme.spacing.m)
            }
            .background(theme.colors.surfaceBase)
            .navigationTitle(MoroL10n.Compose.scheduleTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    MoroToolbarButton(MoroL10n.Common.cancel, kind: .close, action: onCancel)
                        .accessibilityIdentifier("compose.schedule.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    MoroToolbarButton(MoroL10n.Compose.scheduleConfirm, kind: .confirm, action: onConfirm)
                        .accessibilityIdentifier("compose.schedule.confirm")
                }
            }
        }
    }
}
