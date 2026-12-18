//
//  ComposeInlineDockView.swift
//  moro
//
//  Compact browse-while-writing floating dock anchored above the keyboard (State 2).
//  Inspired by X's inline reply dock while supporting bidirectional expansion/collapse
//  with the full composer sheet and swipe-down minimization into a bottom pill.
//

import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ComposeInlineDockView: View {
    @ObservedObject var session: ComposeLiveSession
    @ObservedObject var viewModel: ComposeViewModel
    let fallbackAccount: Account?
    var bottomSafeAreaInset: CGFloat = 0
    let onExpandToFull: () -> Void
    let onMinimize: () -> Void
    let onDismissCompleted: (ComposeLiveSession) -> Void

    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isTextFocused: Bool
    @State private var showingAccountPicker = false
    @State private var pendingAccountSelectionID: String?
    @State private var pendingRemoteMediaSwitchTargetID: String?
    @State private var showingMissingAltAlert = false
    @State private var showingPhotoPicker = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var dragOffsetY: CGFloat = 0

    private var postingAccount: Account? {
        viewModel.selectedPostingAccount?.account ?? fallbackAccount
    }

    private var placeholderText: String {
        switch viewModel.context {
        case .newPost: return MoroL10n.Compose.placeholderNewPost
        case .reply: return MoroL10n.Compose.placeholderReply
        case .quote: return MoroL10n.Compose.placeholderQuote
        case .edit: return MoroL10n.Compose.placeholderEdit
        }
    }

    private var contextCaption: String? {
        switch viewModel.context {
        case .reply(let status):
            let username = (viewModel.originalStatus ?? status?.displayStatus)?.account.username
            return username.map { MoroL10n.Compose.inlineReplyingTo("@\($0)") }
        case .quote(let original):
            let username = (viewModel.originalStatus ?? original?.displayStatus)?.account.username
            return username.map { MoroL10n.Compose.inlineQuoting("@\($0)") }
        case .edit:
            return MoroL10n.Compose.inlineEditing
        case .newPost:
            return nil
        }
    }

    private var remainingCharacters: Int {
        viewModel.maxCharacters - viewModel.characterCount
    }

    private var characterCountColor: Color {
        if remainingCharacters < 0 { return theme.colors.error }
        if remainingCharacters <= 20 { return theme.colors.warning }
        return theme.colors.textTertiary
    }

    private var visibilityIcon: String {
        switch viewModel.visibility {
        case .public: return "globe"
        case .unlisted: return "moon"
        case .followers: return "lock"
        case .direct: return "envelope"
        case ._other: return "globe"
        }
    }

    private var supportsVisibilityChange: Bool {
        !viewModel.isEditContext
    }

    private var primaryButtonTitle: String {
        switch viewModel.context {
        case .reply: return MoroL10n.StatusAction.reply
        case .newPost, .quote, .edit: return MoroL10n.Compose.actionPublish
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            grabberAndHeader
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            guard value.translation.height > 0 else { return }
                            dragOffsetY = value.translation.height * 0.7
                        }
                        .onEnded { value in
                            if value.translation.height >= 40 || value.predictedEndTranslation.height >= 120 {
                                dragOffsetY = 0
                                isTextFocused = false
                                onMinimize()
                            } else {
                                withAnimation(reduceMotion ? nil : AnimationTokens.easing.springFirm) {
                                    dragOffsetY = 0
                                }
                            }
                        }
                )

            if let caption = contextCaption {
                Text(caption)
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
            }

            if viewModel.isContentWarningActive {
                TextField(MoroL10n.Compose.contentWarningPlaceholder, text: $viewModel.contentWarning)
                    .font(theme.typography.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(theme.colors.surfaceSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 14)
                    .accessibilityIdentifier("compose.inline.cwInput")
            }

            inputField

            if !viewModel.mediaAttachments.isEmpty {
                compactMediaStrip
            }

            if let reason = viewModel.publishDisabledReason {
                compactValidationBanner(reason)
            }

            if let failure = session.publishFailureMessage {
                Text(failure)
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.error)
                    .lineLimit(2)
                    .padding(.horizontal, 14)
            }

            actionBar
        }
        .padding(.bottom, 10 + bottomSafeAreaInset)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 20,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 20,
                style: .continuous
            )
            .fill(theme.colors.surfaceElevated)
            .ignoresSafeArea(edges: .bottom)
        )
        .overlay(alignment: .top) {
            UnevenRoundedRectangle(
                topLeadingRadius: 20,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 20,
                style: .continuous
            )
            .strokeBorder(
                theme.colors.borderSubtle.opacity(colorScheme == .dark ? 0.9 : 0.7),
                lineWidth: 0.5
            )
        }
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 14, x: 0, y: -4)
        .offset(y: max(dragOffsetY, 0))
        .moroReadableColumn()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("compose.inlineDock")
        .onAppear {
            session.sharedEditingSession.activate()
            Task {
                await viewModel.loadInstanceLimits()
                if case .edit = viewModel.context {
                    await viewModel.loadEditingSourceIfNeeded()
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                isTextFocused = true
            }
        }
        .onDisappear {
            isTextFocused = false
        }
        .photosPicker(
            isPresented: $showingPhotoPicker,
            selection: $selectedPhotos,
            maxSelectionCount: max(viewModel.remainingMediaAttachmentSlots, 1),
            matching: .any(of: [.images, .videos])
        )
        .onChange(of: selectedPhotos) { _, items in
            handlePhotoPickerItems(items)
        }
        .sheet(isPresented: $showingAccountPicker, onDismiss: {
            if let targetID = pendingAccountSelectionID {
                pendingAccountSelectionID = nil
                Task { await switchAccount(to: targetID) }
            }
        }) {
            ComposeAccountPickerSheet(
                accounts: viewModel.availablePostingAccounts,
                selectedSessionID: viewModel.postingSessionID
            ) { account in
                pendingAccountSelectionID = account.sessionID
                showingAccountPicker = false
            }
            .moroTheme(theme)
        }
        .alert(MoroL10n.Compose.missingAltTitle, isPresented: $showingMissingAltAlert) {
            Button(MoroL10n.Common.cancel, role: .cancel) {}
            Button(MoroL10n.Compose.continuePublish) {
                Task { await performPublish() }
            }
        } message: {
            Text(MoroL10n.Compose.missingAltMessage)
        }
        .alert(
            MoroL10n.Compose.accountSwitchRemoteMediaTitle,
            isPresented: Binding(
                get: { pendingRemoteMediaSwitchTargetID != nil },
                set: { if !$0 { pendingRemoteMediaSwitchTargetID = nil } }
            )
        ) {
            Button(MoroL10n.Common.cancel, role: .cancel) {
                pendingRemoteMediaSwitchTargetID = nil
            }
            Button(MoroL10n.Compose.accountSwitchRemoveAndSwitch, role: .destructive) {
                if let targetID = pendingRemoteMediaSwitchTargetID {
                    pendingRemoteMediaSwitchTargetID = nil
                    Task { await switchAccount(to: targetID, removeRemoteDraftMedia: true) }
                }
            }
        } message: {
            Text(MoroL10n.Compose.accountSwitchRemoteMediaMessage)
        }
    }

    private var grabberAndHeader: some View {
        VStack(spacing: 6) {
            Capsule()
                .fill(theme.colors.textTertiary.opacity(0.4))
                .frame(width: 36, height: 4)
                .padding(.top, 8)
                .accessibilityHidden(true)

            HStack(spacing: 8) {
                accountHeaderButton

                Spacer(minLength: 4)

                Button {
                    isTextFocused = false
                    session.textSelection = NSRange(location: (viewModel.content as NSString).length, length: 0)
                    onExpandToFull()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .moroScaledFont(size: 14, weight: .semibold)
                        .foregroundStyle(theme.colors.textSecondary)
                        .frame(width: 40, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isPublishing)
                .accessibilityLabel(Text(MoroL10n.Compose.inlineExpandAction))
                .accessibilityIdentifier("compose.inline.expand")

                Button {
                    isTextFocused = false
                    onMinimize()
                } label: {
                    Image(systemName: "chevron.down")
                        .moroScaledFont(size: 15, weight: .semibold)
                        .foregroundStyle(theme.colors.textSecondary)
                        .frame(width: 40, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isPublishing)
                .accessibilityLabel(Text(MoroL10n.Compose.minimizeAction))
                .accessibilityIdentifier("compose.inline.minimize")
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
        }
    }

    @ViewBuilder
    private var accountHeaderButton: some View {
        let title = viewModel.selectedPostingAccount?.displayTitle
            ?? postingAccount?.displayNameFormatted
            ?? ""
        let handle = viewModel.selectedPostingAccount?.fullHandle
            ?? postingAccount.map { "@\($0.acct)" }
            ?? ""

        let label = HStack(spacing: 8) {
            if let account = postingAccount {
                MoroAvatar(
                    imageURL: account.avatarAnimatedURL,
                    staticImageURL: account.avatarURL,
                    initials: account.displayNameInitials,
                    seed: account.placeholderSeed,
                    size: 28
                )
                .overlay {
                    if viewModel.isUsingAlternatePostingAccount {
                        Circle().strokeBorder(theme.colors.themeTint, lineWidth: 1.5)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(theme.typography.caption.weight(.semibold))
                        .foregroundStyle(theme.colors.textPrimary)
                        .lineLimit(1)
                    if viewModel.hasAccountSwitcherControl {
                        Image(systemName: "chevron.down")
                            .moroScaledFont(size: 10, weight: .semibold)
                            .foregroundStyle(theme.colors.textSecondary)
                            .accessibilityHidden(true)
                    }
                }
                if !handle.isEmpty {
                    Text(handle)
                        .font(.caption2)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .frame(minHeight: 36, alignment: .leading)
        .contentShape(Rectangle())

        if viewModel.hasAccountSwitcherControl {
            Button {
                isTextFocused = false
                showingAccountPicker = true
            } label: {
                label
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.canSwitchPostingAccount)
            .accessibilityLabel(Text(MoroL10n.Compose.switchAccountAccessibility(title)))
            .accessibilityIdentifier("compose.inline.accountButton")
        } else {
            label
        }
    }

    private var inputField: some View {
        TextField(placeholderText, text: $viewModel.content, axis: .vertical)
            .font(theme.typography.body)
            .foregroundStyle(theme.colors.textPrimary)
            .lineLimit(1...5)
            .focused($isTextFocused)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(theme.colors.surfaceSubtle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 14)
            .accessibilityIdentifier("compose.inline.textInput")
    }

    private var compactMediaStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(viewModel.mediaAttachments) { attachment in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            isTextFocused = false
                            onExpandToFull()
                        } label: {
                            Group {
                                if let image = attachment.previewImage {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    CachedAsyncImage(url: attachment.previewURL ?? attachment.url) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: {
                                        theme.colors.surfaceSubtle
                                    }
                                }
                            }
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                if case .uploading = attachment.uploadState {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(.black.opacity(0.35))
                                        .overlay(ProgressView().tint(.white).controlSize(.small))
                                } else if case .failed = attachment.uploadState {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(.black.opacity(0.45))
                                        .overlay(
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .foregroundStyle(theme.colors.error)
                                        )
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        Button {
                            _ = viewModel.removeMedia(id: attachment.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.white, .black.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 4, y: -4)
                    }
                    .padding(.top, 4)
                    .padding(.trailing, 4)
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private func compactValidationBanner(_ reason: String) -> some View {
        HStack(spacing: 6) {
            if case .resolving = viewModel.remoteTargetResolutionState {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(theme.colors.warning)
            }
            Text(reason)
                .font(.caption2)
                .foregroundStyle(theme.colors.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if case .failed = viewModel.remoteTargetResolutionState {
                Button(MoroL10n.Compose.retry) {
                    viewModel.retryRemoteTargetResolution()
                }
                .font(.caption2.weight(.semibold))
            }
        }
        .padding(.horizontal, 14)
    }

    private var actionBar: some View {
        HStack(spacing: 4) {
            Button {
                showingPhotoPicker = true
            } label: {
                Image(systemName: "photo")
                    .moroScaledFont(size: 18, weight: .regular)
                    .foregroundStyle(
                        (viewModel.isPollActive || !viewModel.canAddMedia)
                            ? theme.colors.textTertiary
                            : theme.colors.textSecondary
                    )
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isPollActive || !viewModel.canAddMedia || viewModel.isPublishing)
            .accessibilityLabel(Text(MoroL10n.Compose.toolbarMedia))
            .accessibilityIdentifier("compose.inline.media")

            Button {
                withAnimation(reduceMotion ? nil : AnimationTokens.easing.springSoft) {
                    viewModel.isContentWarningActive.toggle()
                }
            } label: {
                Image(systemName: viewModel.isContentWarningActive ? "exclamationmark.triangle.fill" : "exclamationmark.triangle")
                    .moroScaledFont(size: 17, weight: .regular)
                    .foregroundStyle(
                        viewModel.isContentWarningActive ? theme.colors.themeTint : theme.colors.textSecondary
                    )
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isPublishing)
            .accessibilityLabel(Text(MoroL10n.Compose.toolbarContentWarning))
            .accessibilityIdentifier("compose.inline.cw")

            if supportsVisibilityChange {
                Menu {
                    Button { viewModel.selectVisibility(.public) } label: {
                        visibilityMenuItem(MoroL10n.Compose.visibilityPublic, selected: viewModel.visibility == .public)
                    }
                    Button { viewModel.selectVisibility(.unlisted) } label: {
                        visibilityMenuItem(MoroL10n.Compose.visibilityUnlisted, selected: viewModel.visibility == .unlisted)
                    }
                    Button { viewModel.selectVisibility(.followers) } label: {
                        visibilityMenuItem(MoroL10n.Compose.visibilityFollowersOnly, selected: viewModel.visibility == .followers)
                    }
                    Button { viewModel.selectVisibility(.direct) } label: {
                        visibilityMenuItem(MoroL10n.Compose.visibilityMentionedOnly, selected: viewModel.visibility == .direct)
                    }
                } label: {
                    Image(systemName: visibilityIcon)
                        .moroScaledFont(size: 17, weight: .regular)
                        .foregroundStyle(theme.colors.textSecondary)
                        .frame(width: 40, height: 40)
                }
                .menuStyle(.borderlessButton)
                .disabled(viewModel.isPublishing)
                .accessibilityLabel(Text(MoroL10n.Compose.optionVisibility))
                .accessibilityIdentifier("compose.inline.visibility")
            }

            Spacer(minLength: 8)

            Text("\(remainingCharacters)")
                .font(theme.typography.caption.monospacedDigit())
                .foregroundStyle(characterCountColor)
                .padding(.trailing, 4)

            Button {
                if AppSettings.shared.askBeforePostingWithoutAltText && viewModel.hasMediaWithoutAltText {
                    showingMissingAltAlert = true
                } else {
                    Task { await performPublish() }
                }
            } label: {
                Group {
                    if viewModel.isPublishing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(theme.colors.themeTintForeground)
                    } else {
                        Text(primaryButtonTitle)
                            .font(theme.typography.caption.weight(.semibold))
                            .foregroundStyle(
                                viewModel.canPublish ? theme.colors.themeTintForeground : theme.colors.textTertiary
                            )
                    }
                }
                .padding(.horizontal, 16)
                .frame(minWidth: 64, minHeight: 36)
                .background(
                    Capsule().fill(
                        viewModel.canPublish ? theme.colors.themeTint : theme.colors.surfaceSubtle
                    )
                )
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.canPublish || viewModel.isPublishing)
            .accessibilityIdentifier("compose.inline.postButton")
        }
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private func visibilityMenuItem(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private func switchAccount(to sessionID: String, removeRemoteDraftMedia: Bool = false) async {
        guard sessionID != viewModel.postingSessionID else { return }
        if viewModel.willRequireRemovingRemoteDraftMedia(
            forSwitchingTo: sessionID,
            removeRemoteDraftMedia: removeRemoteDraftMedia
        ) {
            pendingRemoteMediaSwitchTargetID = sessionID
            return
        }
        let outcome = await viewModel.switchPostingAccount(
            to: sessionID,
            removeRemoteDraftMedia: removeRemoteDraftMedia
        )
        if case .requiresRemovingRemoteDraftMedia(let targetID, _) = outcome {
            pendingRemoteMediaSwitchTargetID = targetID
        } else if case .unavailable = outcome {
            AppFeedbackCenter.shared.showError(MoroL10n.Compose.accountSwitchFailed)
        }
    }

    private func handlePhotoPickerItems(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        selectedPhotos = []
        let types = items.map { item -> String in
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .image) }) { return "image" }
            return item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) ? "video" : "image"
        }
        guard !viewModel.wouldBreakVideoRule(adding: types) else {
            AppFeedbackCenter.shared.showError(MoroL10n.Compose.toastVideoMustBeAlone)
            return
        }
        let accepted = Array(items.prefix(viewModel.remainingMediaAttachmentSlots))
        let reservationIDs = viewModel.reserveMediaImports(types: Array(types.prefix(accepted.count)))
        guard !reservationIDs.isEmpty else { return }

        let taskID = UUID()
        let vm = viewModel
        let liveSession = session
        liveSession.photoImportTasks[taskID] = Task { @MainActor in
            defer { liveSession.photoImportTasks.removeValue(forKey: taskID) }
            for (item, reservationID) in zip(accepted, reservationIDs) {
                let isVideo = !item.supportedContentTypes.contains(where: { $0.conforms(to: .image) })
                    && item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) })
                do {
                    if isVideo {
                        guard let video = try await item.loadTransferable(type: ComposePickedVideo.self) else {
                            vm.cancelPhotoImportReservation(id: reservationID)
                            continue
                        }
                        defer { video.removeTemporaryFile() }
                        _ = await vm.importVideoFile(at: video.url, mimeType: video.mimeType, reservationID: reservationID)
                    } else if let data = try await item.loadTransferable(type: Data.self) {
                        _ = await vm.importPhotoData(data, reservationID: reservationID)
                    } else {
                        vm.cancelPhotoImportReservation(id: reservationID)
                    }
                } catch {
                    vm.cancelPhotoImportReservation(id: reservationID)
                }
            }
        }
    }

    private func performPublish() async {
        guard !viewModel.isPublishing else { return }
        session.publishFailureMessage = nil
        do {
            let result = try await viewModel.publish()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            isTextFocused = false
            switch result {
            case .posted(let status):
                if viewModel.isUsingAlternatePostingAccount,
                   let handle = viewModel.selectedPostingAccount?.shortHandle {
                    AppFeedbackCenter.shared.showSuccess(MoroL10n.Compose.successPostedAs(handle))
                    if viewModel.isAlternateAccountOnSameInstanceAsGlobal && viewModel.isReplyOrQuoteTargetActive {
                        session.onPublish?(status)
                    }
                } else {
                    AppFeedbackCenter.shared.showSuccess(MoroL10n.Compose.successPosted)
                    session.onPublish?(status)
                }
            case .scheduled:
                AppFeedbackCenter.shared.showSuccess(MoroL10n.Compose.successPosted)
            }
            if let draftID = viewModel.activeDraftID {
                _ = session.draftStore.removeDraft(id: draftID, removeStaging: false)
                viewModel.clearActiveDraftReference()
            }
            onDismissCompleted(session)
        } catch {
            session.publishFailureMessage = ComposePublishFailure.message(for: error)
            session.autosaveDraftIfNeeded()
        }
    }
}
