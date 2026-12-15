//
//  ListsView.swift
//  moro
//
//  List timeline switcher and list management page.
//

import SwiftUI
import UIKit

struct ListsRouteView: View {
    @Environment(\.activeAccountKey) private var accountKey
    let apiClient: MastodonAPI

    var body: some View {
        ListsView(apiClient: apiClient, accountKey: accountKey)
            .id(accountKey)
    }
}

struct ListsView: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.activeAccountKey) private var activeAccountKey
    @Environment(\.appRouter) private var router
    @StateObject private var viewModel: ListsViewModel
    @ObservedObject private var settings = AppSettings.shared
    private let apiClient: MastodonAPI

    @State private var showManagementSheet = false
    @State private var showEditor = false
    @State private var editorDraft = ListEditorDraft.new
    @State private var createdListToOpen: MastodonList?
    /// iPhone Duo's inner display held landscape: the lists stay on the left and the open list
    /// (or the editor) fills the right. Elsewhere, scrollable tabs show the active list inline
    /// and management lives in a top-right sheet.
    @State private var isWide = false
    @State private var selectedListID: String?
    /// Visited list IDs kept alive in narrow mode so switching tabs preserves scroll position.
    @State private var visitedListIDs: [String] = []
    /// Wide: the editor is open in the right column, with cancel and save in the system bar.
    @State private var isEditingInline = false

    private let listsColumnWidth: CGFloat = 360

    init(apiClient: MastodonAPI, accountKey: String = "") {
        self.apiClient = apiClient
        _viewModel = StateObject(
            wrappedValue: ListsViewModel(apiClient: apiClient, accountKey: accountKey)
        )
    }

    var body: some View {
        ContentStateContainer(state: contentState) {
            if isWide {
                wideLayout
            } else {
                narrowLayout
            }
        }
        .background(theme.colors.surfaceBase)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width >= ThreadSplitLayout.splitMinimumWidth
        } action: { wide in
            isWide = wide
        }
        .navigationTitle(MoroL10n.Lists.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .task {
            await viewModel.loadInitial()
            syncSelectionWithLists()
        }
        .onChange(of: viewModel.lists.map(\.id)) { _, _ in
            syncSelectionWithLists()
        }
        .onChange(of: isWide) { _, wide in
            // Narrow again mid-edit: carry the draft over to the sheet.
            if !wide, isEditingInline {
                isEditingInline = false
                showEditor = true
            }
            if wide, showManagementSheet {
                showManagementSheet = false
            }
            syncSelectionWithLists()
        }
        .sheet(isPresented: $showManagementSheet) {
            ListsManagementSheet(
                viewModel: viewModel,
                apiClient: apiClient,
                selectedListID: $selectedListID,
                onSelectList: { list in
                    selectList(id: list.id)
                    showManagementSheet = false
                },
                onListDeleted: { deletedID in
                    handleListDeleted(id: deletedID)
                }
            )
            .environment(\.activeAccountKey, activeAccountKey)
            .moroNavigationSheetSurface(detents: [.large])
        }
        .sheet(isPresented: $showEditor, onDismiss: openCreatedListMembers) {
            ListEditorSheet(
                draft: $editorDraft,
                viewModel: viewModel,
                onCancel: {
                    showEditor = false
                },
                onSave: {
                    await saveEditor()
                }
            )
            .moroNavigationSheetSurface(detents: [.large])
        }
    }

    // MARK: - Toolbar

    /// In the system bar: manage lists (narrow), new list (wide or narrow empty state),
    /// or cancel and save while the inline wide editor is open.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isWide && isEditingInline {
            ToolbarItem(placement: .cancellationAction) {
                Button(action: cancelInlineEditor) {
                    Label(MoroL10n.Lists.formCancel, systemImage: "xmark")
                }
                .keyboardShortcut(.cancelAction)
                .disabled(viewModel.isMutating)
                .accessibilityIdentifier("lists.editor.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await saveEditor() }
                } label: {
                    Label(
                        editorDraft.isEditing ? MoroL10n.Lists.formSave : MoroL10n.Lists.formCreate,
                        systemImage: "checkmark")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSaveEditor)
                .accessibilityIdentifier("lists.editor.save")
            }
        } else if isWide || viewModel.lists.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: startNewList) {
                    Label(MoroL10n.Lists.newList, systemImage: "plus")
                }
                .accessibilityIdentifier("lists.new")
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showManagementSheet = true
                } label: {
                    Label(MoroL10n.Lists.manage, systemImage: "list.bullet")
                }
                .accessibilityIdentifier("lists.manage")
            }
        }
    }

    private var canSaveEditor: Bool {
        !viewModel.isMutating
            && !editorDraft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func startNewList() {
        viewModel.editorError = nil
        editorDraft = .new
        if isWide {
            withAnimation(.snappy(duration: 0.25)) { isEditingInline = true }
        } else {
            showEditor = true
        }
    }

    private func startEditing(_ list: MastodonList) {
        viewModel.editorError = nil
        editorDraft = .from(list)
        if isWide {
            selectList(id: list.id)
            withAnimation(.snappy(duration: 0.25)) { isEditingInline = true }
        } else {
            showEditor = true
        }
    }

    private func cancelInlineEditor() {
        withAnimation(.snappy(duration: 0.25)) { isEditingInline = false }
    }

    private func selectList(id: String) {
        selectedListID = id
        if !visitedListIDs.contains(id) {
            visitedListIDs.append(id)
        }
    }

    private func syncSelectionWithLists() {
        let validIDs = Set(viewModel.lists.map(\.id))
        visitedListIDs.removeAll { !validIDs.contains($0) }
        if let selectedListID, validIDs.contains(selectedListID) {
            if !visitedListIDs.contains(selectedListID) {
                visitedListIDs.append(selectedListID)
            }
            return
        }
        if let firstID = viewModel.lists.first?.id {
            selectList(id: firstID)
        } else {
            selectedListID = nil
        }
    }

    private func handleListDeleted(id: String) {
        settings.unpinTimelineList(id: id, accountKey: activeAccountKey)
        visitedListIDs.removeAll { $0 == id }
        if selectedListID == id {
            selectedListID = nil
        }
        syncSelectionWithLists()
    }

    private var selectedList: MastodonList? {
        viewModel.lists.first { $0.id == selectedListID }
    }

    // MARK: - Content

    private var contentState: ContentState {
        // Creating the first list happens beside the (empty) lists column.
        if isWide, isEditingInline { return .loaded }
        if viewModel.lists.isEmpty, case .loading = viewModel.loadingState {
            return .loading(.list)
        }
        if viewModel.lists.isEmpty, case .error(let error) = viewModel.loadingState {
            return .error(
                ErrorStateSpec(
                    title: MoroL10n.Lists.loadFailed,
                    message: MoroErrorCopy.message(for: error),
                    actionTitle: MoroL10n.Lists.retry,
                    action: { Task { await viewModel.refresh() } }
                )
            )
        }
        if viewModel.lists.isEmpty {
            return .empty(
                EmptyStateSpec(
                    icon: "list.bullet.rectangle.portrait",
                    title: MoroL10n.Lists.emptyTitle,
                    message: MoroL10n.Lists.emptyMessage,
                    actionTitle: MoroL10n.Lists.newList,
                    action: startNewList,
                    actionProminent: true
                )
            )
        }
        return .loaded
    }

    /// Narrow layout: scrollable underline tab strip on top, selected list timeline below.
    private var narrowLayout: some View {
        VStack(spacing: 0) {
            if let transientErrorMessage = viewModel.transientErrorMessage {
                MoroInlineNoticeBanner(
                    message: transientErrorMessage,
                    tone: .error,
                    actionTitle: MoroL10n.Lists.retry,
                    action: { Task { await viewModel.refresh() } }
                )
                .padding(.horizontal, theme.spacing.contentHorizontalInset)
                .padding(.vertical, theme.spacing.s)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }

            MoroScrollableTabBar(
                tabs: viewModel.lists.map(\.id),
                selection: selectedListID,
                usesReadingSize: true,
                title: { id in viewModel.lists.first { $0.id == id }?.title ?? "" },
                accessibilityIdentifier: { "lists.tab.\($0)" },
                onSelect: { selectList(id: $0) }
            )

            ZStack {
                ForEach(visitedListIDs, id: \.self) { listID in
                    if let list = viewModel.lists.first(where: { $0.id == listID }) {
                        let isSelected = selectedListID == listID
                        ListTimelineView(
                            list: list,
                            apiClient: apiClient,
                            cacheClientID: activeAccountKey,
                            setsNavigationTitle: false
                        )
                        .id(activeAccountKey + ":" + listID)
                        .opacity(isSelected ? 1 : 0)
                        .allowsHitTesting(isSelected)
                        .accessibilityHidden(!isSelected)
                        .zIndex(isSelected ? 1 : 0)
                    }
                }
            }
            .animation(
                reduceMotion ? nil : .easeOut(duration: AnimationTokens.duration.sm),
                value: selectedListID
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(
            reduceMotion ? nil : AnimationTokens.easing.easeOutMD,
            value: viewModel.transientErrorMessage
        )
        .background(theme.colors.surfaceBase)
    }

    /// Lists on the left at a fixed width; the open list, or the editor, on the right.
    private var wideLayout: some View {
        HStack(spacing: 0) {
            wideDirectoryList
                .frame(width: listsColumnWidth)
            Rectangle()
                .fill(theme.colors.borderSubtle)
                .frame(width: 0.5)
                .ignoresSafeArea(edges: .vertical)
            detailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var detailColumn: some View {
        if isEditingInline {
            // No title row of its own: the left column's highlighted row already says what's
            // being made, and a white band over the grouped form read as a stray strip.
            ListEditorForm(draft: $editorDraft, isSaving: viewModel.isMutating, error: viewModel.editorError)
                .transition(.opacity)
                .accessibilityIdentifier("lists.editor.inline")
        } else if let list = selectedList {
            VStack(spacing: 0) {
                columnHeader(list)
                ListTimelineView(
                    list: list, apiClient: apiClient, cacheClientID: activeAccountKey,
                    setsNavigationTitle: false)
                    .id(activeAccountKey + ":" + list.id)
            }
            .accessibilityIdentifier("lists.detail")
        } else {
            Color.clear
        }
    }

    /// The right column's title row, level with the system bar's title on the left.
    private func columnHeader(_ list: MastodonList) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.spacing.s) {
                Text(list.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(ListRowHelpers.subtitle(for: list))
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                ListMembersButton(list: list)
            }
            .padding(.horizontal, theme.spacing.contentHorizontalInset)
            .frame(height: 44)
            MoroDivider()
        }
        .background(theme.colors.surfaceBase)
    }

    @ViewBuilder
    private var wideDirectoryList: some View {
        List {
            if let transientErrorMessage = viewModel.transientErrorMessage {
                MoroInlineNoticeBanner(
                    message: transientErrorMessage,
                    tone: .error,
                    actionTitle: MoroL10n.Lists.retry,
                    action: { Task { await viewModel.refresh() } }
                )
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(
                    top: theme.spacing.s,
                    leading: theme.spacing.contentHorizontalInset,
                    bottom: theme.spacing.s,
                    trailing: theme.spacing.contentHorizontalInset
                ))
                .listRowBackground(theme.colors.surfaceBase)
            }

            ForEach(viewModel.lists.indexed(), id: \.element.id) { index, list in
                let isSelected = !isEditingInline && selectedListID == list.id
                ListDirectoryRow(
                    list: list,
                    isSelected: isSelected,
                    activeAccountKey: activeAccountKey,
                    onSelect: {
                        isEditingInline = false
                        selectList(id: list.id)
                    },
                    onMembers: { router.navigate(to: .listMembers(list)) },
                    onEdit: { startEditing(list) },
                    onDelete: {
                        Task {
                            if await viewModel.deleteList(list) {
                                handleListDeleted(id: list.id)
                            }
                        }
                    }
                )
                .accessibilityAction(named: MoroL10n.ComposeReading.moveUp) {
                    guard index > 0 else { return }
                    viewModel.moveLists(from: IndexSet(integer: index), to: index - 1)
                }
                .accessibilityAction(named: MoroL10n.ComposeReading.moveDown) {
                    guard index + 1 < viewModel.lists.count else { return }
                    viewModel.moveLists(from: IndexSet(integer: index), to: index + 2)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(
                    isSelected ? theme.colors.themeTint.opacity(0.10) : theme.colors.surfaceBase
                )
                .listRowSeparatorTint(theme.colors.borderSubtle)
            }
            .onMove { source, destination in
                viewModel.moveLists(from: source, to: destination)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }

            // Creating beside the lists: where the new list will land (at the end).
            if isWide, isEditingInline, !editorDraft.isEditing {
                draftRow
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(theme.colors.themeTint.opacity(0.10))
                    .listRowSeparatorTint(theme.colors.borderSubtle)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(theme.colors.surfaceBase)
        .refreshable {
            await viewModel.refresh()
        }
    }

    private var draftRow: some View {
        let name = editorDraft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name.isEmpty ? MoroL10n.Lists.newList : name)
                    .font(theme.typography.body.weight(.semibold))
                    .foregroundStyle(name.isEmpty ? theme.colors.textSecondary : theme.colors.textPrimary)
                    .lineLimit(1)
                Text(MoroL10n.Lists.formDraftHint)
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lists.draftRow")
    }

    private func saveEditor() async {
        let title = editorDraft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }

        if let editingList = editorDraft.editingList {
            guard await viewModel.updateList(
                editingList,
                title: title,
                repliesPolicy: editorDraft.repliesPolicy,
                exclusive: editorDraft.exclusive
            )
            else { return }
            settings.renamePinnedTimelineList(id: editingList.id, title: title, accountKey: activeAccountKey)
        } else {
            guard let created = await viewModel.createList(
                title: title,
                repliesPolicy: editorDraft.repliesPolicy,
                exclusive: editorDraft.exclusive
            )
            else { return }
            selectList(id: created.id)
            createdListToOpen = created
        }

        if showEditor {
            // Push only after the sheet has finished dismissing.
            showEditor = false
        } else {
            withAnimation(.snappy(duration: 0.25)) { isEditingInline = false }
            openCreatedListMembers()
        }
    }

    private func openCreatedListMembers() {
        guard let list = createdListToOpen else { return }
        createdListToOpen = nil
        router.navigate(to: .listMembers(list))
    }
}

// MARK: - Management Sheet (Narrow Mode)

private struct ListsManagementSheet: View {
    @ObservedObject var viewModel: ListsViewModel
    let apiClient: MastodonAPI
    @Binding var selectedListID: String?
    let onSelectList: (MastodonList) -> Void
    let onListDeleted: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.moroTheme) private var theme
    @Environment(\.activeAccountKey) private var activeAccountKey
    @ObservedObject private var settings = AppSettings.shared

    @State private var path: [MastodonList] = []
    @State private var showEditor = false
    @State private var editorDraft = ListEditorDraft.new
    @State private var createdListToOpen: MastodonList?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if viewModel.lists.isEmpty {
                    EmptyStateView(
                        spec: EmptyStateSpec(
                            icon: "list.bullet.rectangle.portrait",
                            title: MoroL10n.Lists.emptyTitle,
                            message: MoroL10n.Lists.emptyMessage,
                            actionTitle: MoroL10n.Lists.newList,
                            action: startNewList,
                            actionProminent: true
                        )
                    )
                } else {
                    List {
                        if let transientErrorMessage = viewModel.transientErrorMessage {
                            MoroInlineNoticeBanner(
                                message: transientErrorMessage,
                                tone: .error,
                                actionTitle: MoroL10n.Lists.retry,
                                action: { Task { await viewModel.refresh() } }
                            )
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(
                                top: theme.spacing.s,
                                leading: theme.spacing.contentHorizontalInset,
                                bottom: theme.spacing.s,
                                trailing: theme.spacing.contentHorizontalInset
                            ))
                            .listRowBackground(theme.colors.surfaceBase)
                        }

                        ForEach(viewModel.lists.indexed(), id: \.element.id) { index, list in
                            let isSelected = selectedListID == list.id
                            ListDirectoryRow(
                                list: list,
                                isSelected: isSelected,
                                activeAccountKey: activeAccountKey,
                                onSelect: { onSelectList(list) },
                                onMembers: { path.append(list) },
                                onEdit: { startEditing(list) },
                                onDelete: {
                                    Task {
                                        if await viewModel.deleteList(list) {
                                            onListDeleted(list.id)
                                        }
                                    }
                                }
                            )
                            .accessibilityAction(named: MoroL10n.ComposeReading.moveUp) {
                                guard index > 0 else { return }
                                viewModel.moveLists(from: IndexSet(integer: index), to: index - 1)
                            }
                            .accessibilityAction(named: MoroL10n.ComposeReading.moveDown) {
                                guard index + 1 < viewModel.lists.count else { return }
                                viewModel.moveLists(from: IndexSet(integer: index), to: index + 2)
                            }
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(
                                isSelected ? theme.colors.themeTint.opacity(0.10) : theme.colors.surfaceBase
                            )
                            .listRowSeparatorTint(theme.colors.borderSubtle)
                        }
                        .onMove { source, destination in
                            viewModel.moveLists(from: source, to: destination)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                    }
                    .listStyle(.plain)
                    .moroReadableListMargins()
                    .scrollContentBackground(.hidden)
                    .background(theme.colors.surfaceBase)
                    .refreshable {
                        await viewModel.refresh()
                    }
                }
            }
            .background(theme.colors.surfaceBase)
            .navigationTitle(MoroL10n.Lists.manage)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    MoroToolbarButton(MoroL10n.Common.close, kind: .close) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: startNewList) {
                        Label(MoroL10n.Lists.newList, systemImage: "plus")
                    }
                    .accessibilityIdentifier("lists.new")
                }
            }
            .navigationDestination(for: MastodonList.self) { list in
                ListMembersView(list: list, apiClient: apiClient)
            }
        }
        .sheet(isPresented: $showEditor, onDismiss: openCreatedListMembers) {
            ListEditorSheet(
                draft: $editorDraft,
                viewModel: viewModel,
                onCancel: { showEditor = false },
                onSave: { await saveEditor() }
            )
            .moroNavigationSheetSurface(detents: [.large])
        }
    }

    private func startNewList() {
        viewModel.editorError = nil
        editorDraft = .new
        showEditor = true
    }

    private func startEditing(_ list: MastodonList) {
        viewModel.editorError = nil
        editorDraft = .from(list)
        showEditor = true
    }

    private func saveEditor() async {
        let title = editorDraft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }

        if let editingList = editorDraft.editingList {
            guard await viewModel.updateList(
                editingList,
                title: title,
                repliesPolicy: editorDraft.repliesPolicy,
                exclusive: editorDraft.exclusive
            )
            else { return }
            settings.renamePinnedTimelineList(id: editingList.id, title: title, accountKey: activeAccountKey)
        } else {
            guard let created = await viewModel.createList(
                title: title,
                repliesPolicy: editorDraft.repliesPolicy,
                exclusive: editorDraft.exclusive
            )
            else { return }
            selectedListID = created.id
            createdListToOpen = created
        }

        showEditor = false
    }

    private func openCreatedListMembers() {
        guard let list = createdListToOpen else { return }
        createdListToOpen = nil
        path.append(list)
    }
}

// MARK: - Shared Directory Row & Actions

private enum ListRowHelpers {
    static func subtitle(for list: MastodonList) -> String {
        let reply = repliesPolicyLabel(for: list.repliesPolicy)
        if list.exclusive == true {
            return "\(reply) · \(MoroL10n.Lists.exclusiveBadge)"
        }
        return reply
    }

    static func repliesPolicyLabel(for policy: MastodonList.RepliesPolicy?) -> String {
        switch policy {
        case .some(.followed):
            return MoroL10n.Lists.replyPolicyFollowed
        case .some(.list):
            return MoroL10n.Lists.replyPolicyList
        case .some(.none):
            return MoroL10n.Lists.replyPolicyNone
        case nil:
            return MoroL10n.Lists.replyPolicyDefault
        }
    }
}

private struct ListDirectoryActionsMenu: View {
    let isPinned: Bool
    let onTogglePin: () -> Void
    let onMembers: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onTogglePin) {
            Label(
                isPinned ? MoroL10n.PinnedTimeline.unpin : MoroL10n.PinnedTimeline.pin,
                systemImage: isPinned ? "pin.slash" : "pin"
            )
        }
        Button(action: onMembers) {
            Label(MoroL10n.Lists.members, systemImage: "person.2")
        }
        Button(action: onEdit) {
            Label(MoroL10n.Lists.formEditTitle, systemImage: "square.and.pencil")
        }
        Divider()
        Button(role: .destructive, action: onDelete) {
            Label(MoroL10n.Lists.delete, systemImage: "trash")
        }
    }
}

private struct ListDirectoryRow: View {
    @Environment(\.moroTheme) private var theme
    @ObservedObject private var settings = AppSettings.shared

    let list: MastodonList
    let isSelected: Bool
    let activeAccountKey: String
    let onSelect: () -> Void
    let onMembers: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        let isPinned = settings.isTimelineListPinned(list.id, accountKey: activeAccountKey)
        HStack(spacing: 12) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(list.title)
                        .font(theme.typography.body.weight(.semibold))
                        .foregroundStyle(theme.colors.textPrimary)
                        .lineLimit(1)

                    Text(ListRowHelpers.subtitle(for: list))
                        .font(theme.typography.caption)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lists.row.\(list.id)")

            Menu {
                ListDirectoryActionsMenu(
                    isPinned: isPinned,
                    onTogglePin: { handlePinTap(isPinned: isPinned) },
                    onMembers: onMembers,
                    onEdit: onEdit,
                    onDelete: onDelete
                )
            } label: {
                Image(systemName: "ellipsis")
                    .moroScaledFont(size: 14, weight: .semibold)
                    .foregroundStyle(theme.colors.textTertiary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(MoroL10n.StatusAction.more)
            .accessibilityIdentifier("lists.more.\(list.id)")
        }
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func handlePinTap(isPinned: Bool) {
        if isPinned {
            settings.unpinTimelineList(id: list.id, accountKey: activeAccountKey)
            AppFeedbackCenter.shared.showSuccess(MoroL10n.PinnedTimeline.unpinned)
        } else {
            settings.pinTimelineList(
                id: list.id, title: list.title, accountKey: activeAccountKey)
            AppFeedbackCenter.shared.showSuccess(MoroL10n.PinnedTimeline.pinned)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

// MARK: - List Editor

private struct ListEditorDraft {
    var editingList: MastodonList?
    var title: String
    var repliesPolicy: MastodonList.RepliesPolicy
    var exclusive: Bool

    static let new = ListEditorDraft(
        editingList: nil,
        title: "",
        repliesPolicy: .list,
        exclusive: false
    )

    static func from(_ list: MastodonList) -> ListEditorDraft {
        ListEditorDraft(
            editingList: list,
            title: list.title,
            repliesPolicy: list.repliesPolicy ?? .list,
            exclusive: list.exclusive ?? false
        )
    }

    var isEditing: Bool { editingList != nil }
}

/// The editor's fields: in a sheet, or beside the lists on iPhone Duo.
private struct ListEditorForm: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var draft: ListEditorDraft
    let isSaving: Bool
    let error: String?
    @FocusState private var isNameFocused: Bool

    var body: some View {
        MoroSettingsList {
            Section {
                TextField(MoroL10n.Lists.formNamePlaceholder, text: $draft.title)
                    .focused($isNameFocused)
                    .accessibilityIdentifier("lists.editor.name")
                if let error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(theme.typography.caption)
                        .foregroundStyle(theme.colors.error)
                }
            } header: {
                MoroSettingsSectionHeader(title: MoroL10n.Lists.formNameSection)
            }

            Section {
                ForEach(Self.replyOptions, id: \.policy) { option in
                    replyOptionRow(option)
                }
            } header: {
                MoroSettingsSectionHeader(title: MoroL10n.Lists.formReplySection)
            }

            Section {
                Toggle(MoroL10n.Lists.formExclusiveTitle, isOn: $draft.exclusive)
                    .accessibilityIdentifier("lists.editor.exclusive")
            } footer: {
                Text(MoroL10n.Lists.formExclusiveDetail)
            }
        }
        .moroSettingsSwitchStyle()
        .moroSettingsListChrome()
        .disabled(isSaving)
        .overlay {
            if isSaving {
                ZStack {
                    theme.colors.textPrimary.opacity(0.12).ignoresSafeArea()
                    ProgressView()
                        .padding(20)
                        .background(.ultraThinMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        .onAppear {
            if !draft.isEditing { isNameFocused = true }
        }
    }

    private struct ReplyOption {
        let policy: MastodonList.RepliesPolicy
        let icon: String
        let title: String
        let detail: String
    }

    private static var replyOptions: [ReplyOption] {
        [
            ReplyOption(policy: .list, icon: "bubble.left.and.bubble.right", title: MoroL10n.Lists.formReplyList,
                detail: MoroL10n.Lists.formReplyListDetail),
            ReplyOption(policy: .followed, icon: "person.bubble",
                title: MoroL10n.Lists.formReplyFollowed, detail: MoroL10n.Lists.formReplyFollowedDetail),
            ReplyOption(policy: MastodonList.RepliesPolicy.none, icon: "minus.circle", title: MoroL10n.Lists.formReplyNone,
                detail: MoroL10n.Lists.formReplyNoneDetail),
        ]
    }

    /// One choice per row, with what it means underneath, rather than a cramped segmented
    /// control whose labels don't say what they do.
    private func replyOptionRow(_ option: ReplyOption) -> some View {
        let isSelected = draft.repliesPolicy == option.policy
        return Button {
            guard draft.repliesPolicy != option.policy else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(reduceMotion ? nil : AnimationTokens.easing.springFirm) {
                draft.repliesPolicy = option.policy
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: option.icon)
                    .moroScaledFont(size: 16, weight: .regular)
                    .foregroundStyle(isSelected ? theme.colors.themeTint : theme.colors.textSecondary)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title)
                        .font(theme.typography.body)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text(option.detail)
                        .font(theme.typography.caption)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                Spacer(minLength: 0)
                MoroSelectionIndicator(isSelected: isSelected)
                    .animation(reduceMotion ? nil : AnimationTokens.easing.springFirm, value: isSelected)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("lists.editor.reply.\(option.policy.rawValue)")
    }
}

private struct ListEditorSheet: View {
    @Binding var draft: ListEditorDraft
    @ObservedObject var viewModel: ListsViewModel
    private var isSaving: Bool { viewModel.isMutating }
    let onCancel: () -> Void
    let onSave: () async -> Void

    var body: some View {
        NavigationStack {
            ListEditorForm(draft: $draft, isSaving: isSaving, error: viewModel.editorError)
                .navigationTitle(draft.isEditing ? MoroL10n.Lists.formEditTitle : MoroL10n.Lists.newList)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        MoroToolbarButton(MoroL10n.Lists.formCancel, kind: .close) { onCancel() }
                            .disabled(isSaving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        MoroToolbarButton(
                            draft.isEditing ? MoroL10n.Lists.formSave : MoroL10n.Lists.formCreate, kind: .confirm
                        ) {
                            Task { await onSave() }
                        }
                        .disabled(isSaving || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("lists.editor.save")
                    }
                }
        }
        .interactiveDismissDisabled(isSaving)
    }
}

private struct ListMembersButton: View {
    @Environment(\.appRouter) private var router
    let list: MastodonList

    var body: some View {
        Button {
            router.navigate(to: .listMembers(list))
        } label: {
            Label(MoroL10n.Lists.members, systemImage: "person.2")
        }
        .labelStyle(.iconOnly)
        .accessibilityIdentifier("lists.timeline.members")
    }
}

/// Titles the page only when it stands alone; beside the lists or inside the tab host the page keeps its own title.
private struct ListTimelineTitle: ViewModifier {
    let title: String?

    func body(content: Content) -> some View {
        if let title {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } else {
            content
        }
    }
}

// MARK: - List Timeline View

struct ListTimelineView: View {
    private let apiClient: MastodonAPI
    let list: MastodonList
    /// False inside ListsView (narrow tabs or iPhone Duo wide column), where the page keeps the Lists title.
    var setsNavigationTitle = true
    @StateObject private var viewModel: TimelineViewModel
    @StateObject private var interactionService: PostInteractionService
    @StateObject private var actionSurface = PostActionSurfaceCenter()
    @StateObject private var postMenuActionCenter: PostMenuActionCenter
    @StateObject private var swipeCoordinator = PostSwipeListCoordinator()
    @StateObject private var textCollapseCoordinator = PostTextCollapseCoordinator()
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cacheManager) private var cacheManager
    @Environment(\.appRouter) private var router
    @EnvironmentObject private var appState: AppState

    init(
        list: MastodonList, apiClient: MastodonAPI, cacheClientID: String,
        timelineCache: TimelineCache? = nil, setsNavigationTitle: Bool = true
    ) {
        self.list = list
        self.apiClient = apiClient
        self.setsNavigationTitle = setsNavigationTitle
        _viewModel = StateObject(
            wrappedValue: TimelineViewModel(
                apiClient: apiClient,
                timelineType: .list(id: list.id, title: list.title),
                timelineCache: timelineCache,
                cacheClientID: cacheClientID
            )
        )
        _interactionService = StateObject(wrappedValue: PostInteractionService(apiClient: apiClient))
        _postMenuActionCenter = StateObject(wrappedValue: PostMenuActionCenter(apiClient: apiClient))
    }

    var body: some View {
        ContentStateContainer(state: contentState) {
            timelineList
        }
        .environment(\.mediaPreviewHandlers, handlers)
        .environment(\.moroFilterContext, .home)
        .modifier(
            PostInteractionSheets(
                actionSurface: actionSurface,
                interactionService: interactionService,
                apiClient: apiClient,
                onConfirmDelete: { status, redraft in
                    handlers.performDelete(status, redraft: redraft)
                }
            )
        )
        .modifier(ListTimelineTitle(title: setsNavigationTitle ? list.title : nil))
        .toolbar {
            if setsNavigationTitle {
                ToolbarItem(placement: .topBarTrailing) { ListMembersButton(list: list) }
            }
        }
        .background(theme.colors.surfaceBase)
        .task {
            await viewModel.loadInitial()
        }
    }

    private var isLoadingMore: Bool {
        if case .loadingMore = viewModel.loadingState { return true }
        return false
    }

    private var contentState: ContentState {
        if viewModel.statuses.isEmpty, case .loading = viewModel.loadingState {
            return .loading(.timeline)
        }
        if viewModel.statuses.isEmpty, case .error(let error) = viewModel.loadingState {
            return .error(
                ErrorStateSpec(
                    title: MoroL10n.Lists.loadFailed,
                    message: MoroErrorCopy.message(for: error),
                    actionTitle: MoroL10n.Lists.retry,
                    action: {
                        Task { await viewModel.loadInitial() }
                    }
                )
            )
        }
        if viewModel.statuses.isEmpty {
            return .empty(
                EmptyStateSpec(
                    icon: "list.bullet.rectangle.portrait",
                    title: MoroL10n.Lists.timelineEmptyTitle,
                    message: MoroL10n.Lists.timelineEmptyMessage,
                    actionTitle: MoroL10n.Lists.timelineRefresh,
                    action: {
                        Task { await viewModel.refresh() }
                    }
                )
            )
        }
        return .loaded
    }

    @ViewBuilder
    private var timelineList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                if case .failed = viewModel.refreshState {
                    TimelineCachedContentNotice { Task { await viewModel.refresh() } }
                }

                ForEach(viewModel.statuses.indexed(), id: \.element.id) { index, status in
                    let isNearBottom = viewModel.statuses.count - index <= 3
                    let rowActions = buildPostActions(for: status)
                    PostSwipeRow(
                        rowID: status.id,
                        previousRowID: index > 0 ? viewModel.statuses[index - 1].id : nil,
                        nextRowID: index + 1 < viewModel.statuses.count ? viewModel.statuses[index + 1].id : nil,
                        status: status,
                        actions: rowActions,
                        coordinator: swipeCoordinator
                    ) {
                        TimelinePostRow(
                            status: status,
                            threadContext: .none,
                            translationAPIClient: apiClient,
                            accountCache: cacheManager.accountCache,
                            actions: rowActions
                        )
                    } divider: {
                        MoroDivider()
                    }
                    .id(status.id)
                    .onAppear {
                        if isNearBottom {
                            Task { await viewModel.loadMore() }
                        }
                    }
                }

                PaginationFooter(
                    isLoadingMore: isLoadingMore,
                    didFail: viewModel.loadMoreFailed,
                    onRetry: { Task { await viewModel.loadMore() } }
                )
            }
            .moroReadableColumn()
        }
        .postTextCollapseContainer(
            coordinator: textCollapseCoordinator,
            bottomOverlayPadding: 12,
            onScrollToRow: { rowID in
                if reduceMotion {
                    proxy.scrollTo(rowID, anchor: .top)
                } else {
                    withAnimation(.easeInOut(duration: 0.44)) {
                        proxy.scrollTo(rowID, anchor: .top)
                    }
                }
            }
        )
        .refreshable {
            await viewModel.refresh()
        }
        }
    }

    private var handlers: PostInteractionHandlers {
        PostInteractionHandlers(
            interactionService: interactionService,
            actionSurface: actionSurface,
            postMenuActionCenter: postMenuActionCenter,
            apiClient: apiClient,
            appState: appState,
            router: router,
            onRemoveStatus: { id in viewModel.removeStatus(id: id) }
        )
    }

    private func buildPostActions(for status: Status) -> PostActions {
        handlers.buildPostActions(
            for: status,
            onPollVote: { pollID, choices in
                await viewModel.votePoll(pollID: pollID, choices: choices)
            }
        )
    }
}
