//
//  AccountNoteSheet.swift
//  moro
//
//  Private personal note editor for another Mastodon account.
//

import SwiftUI

struct AccountNoteSheet: View {
    let account: Account
    let initialNote: String
    let onCancel: () -> Void
    let onSave: (String) async -> Bool

    @Environment(\.moroTheme) private var theme
    @FocusState private var isEditorFocused: Bool
    @State private var noteText: String
    @State private var isSaving = false

    private static let maxLength = 2000

    init(
        account: Account,
        initialNote: String,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String) async -> Bool
    ) {
        self.account = account
        self.initialNote = initialNote
        self.onCancel = onCancel
        self.onSave = onSave
        _noteText = State(initialValue: initialNote)
    }

    private var trimmedText: String {
        noteText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasChanges: Bool {
        trimmedText != initialNote.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isOverLimit: Bool {
        noteText.count > Self.maxLength
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    MoroAvatar(
                        imageURL: account.avatarAnimatedURL,
                        staticImageURL: account.avatarURL,
                        initials: account.displayNameInitials,
                        seed: account.placeholderSeed,
                        size: 32
                    )
                    VStack(alignment: .leading, spacing: 1) {
                        AccountDisplayNameView(
                            account: account,
                            typography: .bodyStrong,
                            textColor: theme.colors.textPrimary,
                            lineLimit: 1
                        )
                        Text(verbatim: "@\(account.acct)")
                            .font(theme.typography.caption)
                            .foregroundStyle(theme.colors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, MoroSettingsMetrics.pageHorizontalInset)
                .padding(.vertical, 12)

                MoroDivider(leadingInset: MoroSettingsMetrics.pageHorizontalInset)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $noteText)
                        .font(theme.typography.body)
                        .foregroundStyle(theme.colors.textPrimary)
                        .scrollContentBackground(.hidden)
                        .focused($isEditorFocused)
                        .padding(.horizontal, MoroSettingsMetrics.pageHorizontalInset - 5)
                        .padding(.top, 10)
                        .accessibilityIdentifier("accountNote.editor")

                    if noteText.isEmpty {
                        Text(MoroL10n.AccountNote.placeholder)
                            .font(theme.typography.body)
                            .foregroundStyle(theme.colors.textTertiary)
                            .padding(.horizontal, MoroSettingsMetrics.pageHorizontalInset)
                            .padding(.top, 18)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(theme.colors.surfaceBase)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    MoroDivider()
                    HStack(spacing: 12) {
                        Text(MoroL10n.AccountNote.privacyHint)
                            .font(theme.typography.caption)
                            .foregroundStyle(theme.colors.textSecondary)

                        Spacer(minLength: 8)

                        if !trimmedText.isEmpty && !initialNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button(role: .destructive) {
                                noteText = ""
                            } label: {
                                Text(MoroL10n.AccountNote.clearAction)
                                    .font(theme.typography.caption.weight(.medium))
                            }
                            .disabled(isSaving)
                            .accessibilityIdentifier("accountNote.clear")
                        }

                        Text("\(noteText.count)/\(Self.maxLength)")
                            .font(theme.typography.caption)
                            .monospacedDigit()
                            .foregroundStyle(isOverLimit ? theme.colors.error : theme.colors.textTertiary)
                    }
                    .padding(.horizontal, MoroSettingsMetrics.pageHorizontalInset)
                    .padding(.vertical, 10)
                    .background(theme.colors.surfaceBase)
                }
            }
            .disabled(isSaving)
            .overlay {
                if isSaving {
                    ZStack {
                        theme.colors.textPrimary.opacity(0.10).ignoresSafeArea()
                        ProgressView()
                            .padding(20)
                            .background(.ultraThinMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
            .navigationTitle(MoroL10n.AccountNote.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.colors.surfaceBase, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    MoroToolbarButton(MoroL10n.Common.cancel, kind: .close) {
                        onCancel()
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    MoroToolbarButton(MoroL10n.Common.save, kind: .confirm, identifier: "accountNote.save") {
                        Task {
                            isSaving = true
                            let saved = await onSave(trimmedText)
                            isSaving = false
                            if saved { onCancel() }
                        }
                    }
                    .disabled(isSaving || !hasChanges || isOverLimit)
                }
            }
            .onAppear {
                isEditorFocused = true
            }
        }
        .interactiveDismissDisabled(isSaving)
    }
}
