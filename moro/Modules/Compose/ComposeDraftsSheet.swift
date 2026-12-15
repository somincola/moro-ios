//
//  ComposeDraftsSheet.swift
//  moro
//
//  Saved drafts list. Tap to restore into compose, swipe to delete.
//  When multiple accounts are signed in, offers a minimalist monochrome scope switcher
//  between the current posting account and all signed-in accounts without changing
//  any draft's ownership.
//

import SwiftUI

struct ComposeDraftsSheet: View {
    private enum DraftScope: Hashable {
        case currentAccount
        case allAccounts

        var title: String {
            switch self {
            case .currentAccount:
                return MoroL10n.ComposeDrafts.tabCurrentAccount
            case .allAccounts:
                return MoroL10n.ComposeDrafts.tabAllAccounts
            }
        }

        var accessibilityID: String {
            switch self {
            case .currentAccount:
                return "compose.drafts.tab.current"
            case .allAccounts:
                return "compose.drafts.tab.all"
            }
        }
    }

    let accountID: String?
    let sessionID: String?
    let availableAccounts: [ComposePostingAccount]
    let draftStore: ComposeDraftStore
    let onRestore: (ComposeDraft) -> Void

    @Environment(\.moroTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var scope: DraftScope = .currentAccount
    @State private var drafts: [ComposeDraft] = []

    init(
        accountID: String?,
        sessionID: String? = nil,
        availableAccounts: [ComposePostingAccount] = [],
        draftStore: ComposeDraftStore,
        onRestore: @escaping (ComposeDraft) -> Void
    ) {
        self.accountID = accountID
        self.sessionID = sessionID
        self.availableAccounts = availableAccounts
        self.draftStore = draftStore
        self.onRestore = onRestore
    }

    private var showsAccountScopeTabs: Bool {
        availableAccounts.count > 1
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if showsAccountScopeTabs {
                    MoroSectionTabBar(
                        tabs: [DraftScope.currentAccount, .allAccounts],
                        selection: scope,
                        usesReadingSize: true,
                        title: \.title,
                        accessibilityIdentifier: \.accessibilityID
                    ) { selected in
                        scope = selected
                    }

                    MoroDivider(height: 0.5)
                }

                Group {
                    if drafts.isEmpty {
                        emptyState
                    } else {
                        draftList
                    }
                }
            }
            .background(theme.colors.surfaceBase)
            .navigationTitle(MoroL10n.ComposeDrafts.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    MoroToolbarButton(MoroL10n.Common.done, kind: .confirm) {
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            reloadDrafts()
        }
        .onChange(of: scope) { _, _ in
            reloadDrafts()
        }
    }

    private func reloadDrafts() {
        switch scope {
        case .currentAccount:
            drafts = draftStore.drafts(forSessionID: sessionID, accountID: accountID)
        case .allAccounts:
            drafts = draftStore.allDrafts()
        }
    }

    private func ownerAccount(for draft: ComposeDraft) -> ComposePostingAccount? {
        if let draftSessionID = draft.sessionID, !draftSessionID.isEmpty {
            return availableAccounts.first { $0.sessionID == draftSessionID }
        }
        if let draftAccountID = draft.accountID {
            return availableAccounts.first { $0.account.id == draftAccountID }
        }
        return nil
    }

    private var emptyState: some View {
        VStack(spacing: theme.spacing.m) {
            Image(systemName: "doc.text")
                .moroScaledFont(size: 40)
                .foregroundStyle(theme.colors.textTertiary)
            Text(MoroL10n.ComposeDrafts.emptyTitle)
                .font(theme.typography.body)
                .foregroundStyle(theme.colors.textSecondary)
            Text(MoroL10n.ComposeDrafts.emptyMessage)
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.textTertiary)
                .multilineTextAlignment(.center)
        }
        .padding(theme.spacing.xxxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var draftList: some View {
        List {
            ForEach(drafts) { draft in
                Button {
                    onRestore(draft)
                } label: {
                    draftRow(draft)
                }
                .listRowBackground(theme.colors.surfaceBase)
            }
            .onDelete { indexSet in
                var didFail = false
                for index in indexSet {
                    if !draftStore.removeDraft(id: drafts[index].id) {
                        didFail = true
                    }
                }
                reloadDrafts()
                if didFail {
                    AppFeedbackCenter.shared.showError(MoroL10n.ComposeDrafts.saveFailed)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func draftRow(_ draft: ComposeDraft) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            HStack(spacing: theme.spacing.xs) {
                if scope == .allAccounts {
                    draftOwnerIndicator(for: draft)

                    Text("·")
                        .font(theme.typography.caption)
                        .foregroundStyle(theme.colors.textTertiary)
                        .accessibilityHidden(true)
                }

                Text(draft.contextLabel)
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.primary500)
                    .fixedSize()

                if draft.category == .auto {
                    Text(draft.categoryLabel)
                        .moroScaledFont(size: 10, weight: .medium)
                        .foregroundStyle(theme.colors.textTertiary)
                        .padding(.horizontal, theme.spacing.xs)
                        .padding(.vertical, theme.spacing.micro)
                        .background(
                            Capsule()
                                .fill(theme.colors.surfaceSubtle)
                        )
                        .fixedSize()
                }

                Spacer(minLength: 4)

                Text(DateFormatting.relativeString(for: draft.updatedAt))
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.textTertiary)
                    .fixedSize()
            }

            Text(draft.displayPreviewText)
                .font(theme.typography.body)
                .foregroundStyle(theme.colors.textPrimary)
                .lineLimit(3)

            if draft.payload.isPollActive || !draft.payload.mediaAttachments.isEmpty {
                HStack(spacing: theme.spacing.m) {
                    if draft.payload.isPollActive {
                        Label(MoroL10n.ComposeDrafts.pollBadge, systemImage: "chart.bar")
                            .font(theme.typography.caption)
                            .foregroundStyle(theme.colors.textSecondary)
                    }

                    if !draft.payload.mediaAttachments.isEmpty {
                        Label(
                            "\(draft.payload.mediaAttachments.count)",
                            systemImage: "photo"
                        )
                        .font(theme.typography.caption)
                        .foregroundStyle(theme.colors.textSecondary)
                    }
                }
            }
        }
        .padding(.vertical, theme.spacing.xs)
    }

    @ViewBuilder
    private func draftOwnerIndicator(for draft: ComposeDraft) -> some View {
        if let owner = ownerAccount(for: draft) {
            HStack(spacing: 5) {
                MoroAvatar(
                    imageURL: owner.account.avatarAnimatedURL,
                    staticImageURL: owner.account.avatarURL,
                    initials: owner.account.displayNameInitials,
                    seed: owner.account.placeholderSeed,
                    size: 18
                )
                .overlay {
                    Circle()
                        .strokeBorder(theme.colors.textPrimary.opacity(0.08), lineWidth: 0.5)
                }

                Text(owner.shortHandle)
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else {
            HStack(spacing: 4) {
                Image(systemName: "person.crop.circle")
                    .moroScaledFont(size: 14, weight: .regular)
                    .foregroundStyle(theme.colors.textTertiary)
                Text(MoroL10n.ComposeDrafts.signedOutAccount)
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.textTertiary)
                    .lineLimit(1)
            }
        }
    }
}
