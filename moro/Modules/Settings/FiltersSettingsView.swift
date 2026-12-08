//
//  FiltersSettingsView.swift
//  moro
//
//  Server-side content filters and domain-block management page.
//

import SwiftUI
import UIKit

struct FiltersSettingsView: View {
    @Environment(\.moroTheme) private var theme
    @StateObject private var viewModel: FiltersSettingsViewModel

    @State private var showEditor = false
    @State private var editorDraft = FilterEditorDraft.new
    @State private var isSavingEditor = false
    @State private var showDomainBlockPrompt = false
    @State private var domainInput = ""

    init(apiClient: MastodonAPI) {
        _viewModel = StateObject(wrappedValue: FiltersSettingsViewModel(apiClient: apiClient))
    }

    var body: some View {
        MoroSettingsList {
            if let transientErrorMessage = viewModel.transientErrorMessage {
                Section {
                    MoroInlineNoticeBanner(
                        message: transientErrorMessage,
                        tone: .error,
                        actionTitle: MoroL10n.Filters.retry,
                        action: { Task { await viewModel.refresh() } }
                    )
                }
            }

            filterSection
            domainBlockSection
        }
        .moroSettingsSwitchStyle()
        .moroSettingsListChrome()
        .navigationTitle(MoroL10n.Filters.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editorDraft = .new
                    showEditor = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(MoroL10n.Filters.newFilter)
                .accessibilityIdentifier("filters.newFilter")
            }
        }
        .refreshable {
            await viewModel.refresh()
        }
        .task {
            await viewModel.loadInitial()
        }
        .sheet(isPresented: $showEditor) {
            FilterEditorSheet(
                draft: $editorDraft,
                isSaving: isSavingEditor,
                onCancel: {
                    showEditor = false
                },
                onSave: {
                    await saveEditor()
                }
            )
            .moroNavigationSheetSurface(detents: [.large])
        }
        .alert(MoroL10n.Filters.domainBlockTitle, isPresented: $showDomainBlockPrompt) {
            TextField("example.social", text: $domainInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(MoroL10n.Common.cancel, role: .cancel) {
                domainInput = ""
            }
            Button(MoroL10n.Filters.domainBlockAction) {
                Task {
                    let success = await viewModel.blockDomain(domainInput)
                    if success {
                        domainInput = ""
                    }
                }
            }
        } message: {
            Text(MoroL10n.Filters.domainBlockMessage)
        }
    }

    @ViewBuilder
    private var filterSection: some View {
        Section {
            if viewModel.filters.isEmpty && isLoadingState {
                MoroLoadingStateView(mascotSize: 36)
                    .frame(minHeight: 140)
            } else if viewModel.filters.isEmpty, case .error(let error) = viewModel.loadingState {
                ErrorStateView(
                    spec: ErrorStateSpec(
                        title: MoroL10n.Filters.loadFailed,
                        message: MoroErrorCopy.message(for: error),
                        actionTitle: MoroL10n.Filters.retry,
                        action: { Task { await viewModel.refresh() } }
                    )
                )
                .frame(minHeight: 200)
            } else if viewModel.filters.isEmpty {
                emptyFiltersCard
            } else {
                ForEach(viewModel.filters) { filter in
                    FilterRow(filter: filter) {
                        editorDraft = .from(filter)
                        showEditor = true
                    }
                    .accessibilityIdentifier("filters.rule.\(filter.id)")
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button {
                            Task {
                                await viewModel.deleteFilter(filter)
                            }
                        } label: {
                            Label {
                                Text(MoroL10n.Filters.delete)
                            } icon: {
                                MoroMenuGlyph(systemImage: "trash", tintColor: .white)
                            }
                            .labelStyle(.titleAndIcon)
                        }
                        .tint(theme.colors.error)
                        .accessibilityIdentifier("filters.delete.\(filter.id)")
                    }
                }
            }
        } header: {
            sectionHeader(
                title: MoroL10n.Filters.sectionRules,
                count: viewModel.filters.count
            )
        }
        .listSectionSeparator(.visible, edges: .bottom)
        .listSectionSeparatorTint(theme.colors.divider)
    }

    private var emptyFiltersCard: some View {
        let shape = RoundedRectangle(cornerRadius: MoroSettingsMetrics.cardCornerRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: theme.spacing.s) {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .moroScaledFont(size: 18, weight: .medium)
                    .foregroundStyle(theme.colors.textSecondary)
                    .accessibilityHidden(true)

                Text(MoroL10n.Filters.emptyTitle)
                    .font(theme.typography.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.colors.textPrimary)
            }

            Text(MoroL10n.Filters.emptyMessage)
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                editorDraft = .new
                showEditor = true
            } label: {
                Text(MoroL10n.Filters.newFilter)
                    .font(theme.typography.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.colors.primaryForeground)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(theme.colors.primary500))
            }
            .buttonStyle(.borderless)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(theme.colors.surfaceSubtle, in: shape)
        .overlay {
            shape.strokeBorder(theme.colors.borderSubtle, lineWidth: 0.75)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var domainBlockSection: some View {
        Section {
            if isLoadingState && viewModel.domainBlocks.isEmpty {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, theme.spacing.s)
            } else if viewModel.domainBlocks.isEmpty {
                Text(MoroL10n.Filters.domainBlockEmpty)
                    .font(theme.typography.caption)
                    .foregroundStyle(theme.colors.textTertiary)
                    .padding(.vertical, 4)
            } else {
                ForEach(viewModel.domainBlocks, id: \.self) { domain in
                    HStack(spacing: 12) {
                        Image(systemName: "globe")
                            .moroScaledFont(size: 15, weight: .regular)
                            .foregroundStyle(theme.colors.textSecondary)
                            .frame(width: 30, height: 30)
                            .background(
                                theme.colors.surfaceSubtle,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .accessibilityHidden(true)

                        Text(domain)
                            .font(theme.typography.body)
                            .foregroundStyle(theme.colors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityIdentifier("filters.domain.\(domain)")

                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button {
                            Task { await viewModel.unblockDomain(domain) }
                        } label: {
                            Label {
                                Text(MoroL10n.Filters.domainBlockUnblock)
                            } icon: {
                                MoroMenuGlyph(systemImage: "trash", tintColor: .white)
                            }
                            .labelStyle(.titleAndIcon)
                        }
                        .tint(theme.colors.error)
                        .accessibilityIdentifier("filters.unblock.\(domain)")
                    }
                }
            }

            Button {
                showDomainBlockPrompt = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .moroScaledFont(size: 14, weight: .semibold)
                    Text(MoroL10n.Filters.domainBlockAddLabel)
                        .font(theme.typography.body)
                        .fontWeight(.medium)
                }
                .foregroundStyle(theme.colors.primary500)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background {
                    RoundedRectangle(cornerRadius: MoroSettingsMetrics.cardCornerRadius, style: .continuous)
                        .strokeBorder(
                            theme.colors.primary500.opacity(0.45),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                        )
                }
                .contentShape(
                    RoundedRectangle(cornerRadius: MoroSettingsMetrics.cardCornerRadius, style: .continuous)
                )
            }
            .buttonStyle(.borderless)
            .padding(.top, 4)
            .accessibilityIdentifier("filters.domainBlock.add")
        } header: {
            sectionHeader(
                title: MoroL10n.Filters.sectionDomains,
                count: viewModel.domainBlocks.count
            )
        }
    }

    private func sectionHeader(title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            MoroSettingsSectionHeader(title: title)
            if count > 0 {
                Text("\(count)")
                    .font(theme.typography.caption)
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .foregroundStyle(theme.colors.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(theme.colors.surfaceSubtle))
            }
        }
    }

    private var isLoadingState: Bool {
        if case .idle = viewModel.loadingState {
            return true
        }
        if case .loading = viewModel.loadingState {
            return true
        }
        return false
    }

    private func saveEditor() async {
        guard !isSavingEditor, editorDraft.canSave else { return }
        isSavingEditor = true

        let contexts = Array(editorDraft.contexts)
        let title = editorDraft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let mutations = editorDraft.keywordMutations()

        var success = false
        if let editingID = editorDraft.filterID {
            success = await viewModel.updateFilter(
                id: editingID,
                title: title,
                contexts: contexts,
                action: editorDraft.action,
                keywords: mutations
            )
        } else {
            success = await viewModel.createFilter(
                title: title,
                keywords: mutations,
                contexts: contexts,
                action: editorDraft.action
            )
        }

        isSavingEditor = false
        if success {
            showEditor = false
        }
    }
}

private enum FilterActionVisuals {
    static func systemImage(for action: ServerFilter.Action) -> String {
        switch action {
        case .warn:
            return "exclamationmark.triangle"
        case .blur:
            return "eye.slash"
        case .hide:
            return "nosign"
        case .unknown:
            return "questionmark.circle"
        }
    }

    static func badgeForeground(for action: ServerFilter.Action, theme: MoroTheme) -> Color {
        switch action {
        case .warn:
            return theme.colors.warning
        case .blur:
            return theme.colors.textPrimary
        case .hide:
            return theme.colors.error
        case .unknown:
            return theme.colors.textSecondary
        }
    }

    static func badgeBackground(for action: ServerFilter.Action, theme: MoroTheme) -> Color {
        switch action {
        case .warn:
            return theme.colors.warning.opacity(0.14)
        case .blur:
            return theme.colors.surfaceBase
        case .hide:
            return theme.colors.error.opacity(0.12)
        case .unknown:
            return theme.colors.surfaceBase
        }
    }
}

private struct FilterRow: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.displayScale) private var displayScale

    let filter: ServerFilter
    let onTapEdit: () -> Void

    private static let maxVisibleKeywordChips = 5

    private var activeContexts: [ServerFilter.Context] {
        filter.context.filter { $0 != .unknown }
    }

    private var hasMetadataFooter: Bool {
        !filter.keywords.isEmpty || !activeContexts.isEmpty
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MoroSettingsMetrics.cardCornerRadius, style: .continuous)

        return Button(action: onTapEdit) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    actionBadge

                    VStack(alignment: .leading, spacing: 2) {
                        Text(filter.title)
                            .font(theme.typography.body)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.colors.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        Text(filter.filterAction.localizedTitle)
                            .font(theme.typography.caption)
                            .foregroundStyle(theme.colors.textSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.right")
                        .moroScaledFont(size: 12, weight: .semibold)
                        .foregroundStyle(theme.colors.textTertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                if hasMetadataFooter {
                    Rectangle()
                        .fill(theme.colors.borderSubtle)
                        .frame(height: 1 / max(displayScale, 1))

                    VStack(alignment: .leading, spacing: 8) {
                        if !filter.keywords.isEmpty {
                            keywordChipGroup
                        }

                        if !activeContexts.isEmpty {
                            Text(activeContexts.map(\.localizedTitle).joined(separator: " · "))
                                .font(theme.typography.caption)
                                .foregroundStyle(theme.colors.textTertiary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
            .background(theme.colors.surfaceSubtle, in: shape)
            .overlay {
                shape.strokeBorder(theme.colors.borderSubtle, lineWidth: 0.75)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 3)
    }

    private var actionBadge: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Image(systemName: FilterActionVisuals.systemImage(for: filter.filterAction))
            .moroScaledFont(size: 14, weight: .semibold)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(FilterActionVisuals.badgeForeground(for: filter.filterAction, theme: theme))
            .frame(width: 32, height: 32)
            .background(FilterActionVisuals.badgeBackground(for: filter.filterAction, theme: theme), in: shape)
            .overlay {
                if filter.filterAction == .blur || filter.filterAction == .unknown {
                    shape.strokeBorder(theme.colors.borderSubtle, lineWidth: 0.5)
                }
            }
            .accessibilityHidden(true)
    }

    private var keywordChipGroup: some View {
        let visibleKeywords = Array(filter.keywords.prefix(Self.maxVisibleKeywordChips))
        let overflowCount = max(filter.keywords.count - visibleKeywords.count, 0)

        return FilterChipFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(visibleKeywords) { keyword in
                keywordChip(keyword.keyword, isMuted: false)
            }
            if overflowCount > 0 {
                keywordChip("+\(overflowCount)", isMuted: true)
            }
        }
    }

    private func keywordChip(_ text: String, isMuted: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Text(text)
            .font(theme.typography.caption)
            .fontWeight(.medium)
            .foregroundStyle(isMuted ? theme.colors.textSecondary : theme.colors.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(theme.colors.surfaceBase, in: shape)
            .overlay {
                shape.strokeBorder(theme.colors.borderSubtle, lineWidth: 0.5)
            }
    }
}

private struct FilterChipFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
            )
            if currentX > 0, currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            totalWidth = max(totalWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(
            width: maxWidth.isFinite ? maxWidth : totalWidth,
            height: currentY + rowHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let maxWidth = bounds.width
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if currentX > bounds.minX, currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, maxWidth), height: size.height)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct FilterKeywordDraft: Identifiable, Equatable {
    let id: UUID
    let serverID: String?
    var keyword: String
    var wholeWord: Bool

    init(
        id: UUID = UUID(),
        serverID: String? = nil,
        keyword: String = "",
        wholeWord: Bool = true
    ) {
        self.id = id
        self.serverID = serverID
        self.keyword = keyword
        self.wholeWord = wholeWord
    }

    var trimmedKeyword: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct FilterEditorDraft: Equatable {
    let filterID: String?
    var title: String
    var contexts: Set<ServerFilter.Context>
    var action: ServerFilter.Action
    var keywords: [FilterKeywordDraft]
    let originalKeywords: [ServerFilter.Keyword]

    static let supportedContexts: [ServerFilter.Context] = [
        .home, .notifications, .public, .thread, .account,
    ]

    static var new: FilterEditorDraft {
        FilterEditorDraft(
            filterID: nil,
            title: "",
            contexts: [.home],
            action: .warn,
            keywords: [FilterKeywordDraft()],
            originalKeywords: []
        )
    }

    static func from(_ filter: ServerFilter) -> FilterEditorDraft {
        let contexts = Set(filter.context.filter { $0 != .unknown })
        let mappedKeywords = filter.keywords.map {
            FilterKeywordDraft(
                serverID: $0.id,
                keyword: $0.keyword,
                wholeWord: $0.wholeWord
            )
        }
        return FilterEditorDraft(
            filterID: filter.id,
            title: filter.title,
            contexts: contexts.isEmpty ? [.home] : contexts,
            action: filter.filterAction == .unknown ? .warn : filter.filterAction,
            keywords: mappedKeywords.isEmpty ? [FilterKeywordDraft()] : mappedKeywords,
            originalKeywords: filter.keywords
        )
    }

    var isEditing: Bool {
        filterID != nil
    }

    var canRemoveKeyword: Bool {
        keywords.count > 1
    }

    var nonEmptyKeywords: [FilterKeywordDraft] {
        keywords.filter { !$0.trimmedKeyword.isEmpty }
    }

    var canSave: Bool {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !cleanTitle.isEmpty && !contexts.isEmpty && !nonEmptyKeywords.isEmpty
    }

    @discardableResult
    mutating func addKeyword() -> UUID {
        let entry = FilterKeywordDraft()
        keywords.append(entry)
        return entry.id
    }

    mutating func removeKeyword(id: UUID) {
        guard canRemoveKeyword else { return }
        keywords.removeAll { $0.id == id }
    }

    /// Computes minimal Mastodon v2 `keywords_attributes` mutations for atomic create/update.
    func keywordMutations() -> [ServerFilter.KeywordMutation] {
        guard isEditing else {
            return nonEmptyKeywords.map {
                .create(keyword: $0.trimmedKeyword, wholeWord: $0.wholeWord)
            }
        }

        let originalByID = Dictionary(uniqueKeysWithValues: originalKeywords.map { ($0.id, $0) })
        var retainedServerIDs = Set<String>()
        var mutations: [ServerFilter.KeywordMutation] = []

        for row in keywords {
            let trimmed = row.trimmedKeyword
            if let serverID = row.serverID {
                guard !trimmed.isEmpty else { continue }
                retainedServerIDs.insert(serverID)
                if let original = originalByID[serverID] {
                    if original.keyword != trimmed || original.wholeWord != row.wholeWord {
                        mutations.append(.update(id: serverID, keyword: trimmed, wholeWord: row.wholeWord))
                    }
                } else {
                    mutations.append(.update(id: serverID, keyword: trimmed, wholeWord: row.wholeWord))
                }
            } else if !trimmed.isEmpty {
                mutations.append(.create(keyword: trimmed, wholeWord: row.wholeWord))
            }
        }

        for original in originalKeywords where !retainedServerIDs.contains(original.id) {
            mutations.append(.delete(id: original.id))
        }

        return mutations
    }
}

private struct FilterEditorSheet: View {
    private enum FocusedField: Hashable {
        case title
        case keyword(UUID)
    }

    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @Binding var draft: FilterEditorDraft

    let isSaving: Bool
    let onCancel: () -> Void
    let onSave: () async -> Void

    @FocusState private var focusedField: FocusedField?

    var body: some View {
        NavigationStack {
            MoroSettingsList {
                Section {
                    styledTextField(
                        MoroL10n.Filters.formTitlePlaceholder,
                        text: $draft.title,
                        field: .title,
                        submitLabel: .next,
                        onSubmit: {
                            if let firstKeywordID = draft.keywords.first?.id {
                                focusedField = .keyword(firstKeywordID)
                            }
                        },
                        accessibilityID: "filters.editor.title"
                    )
                } header: {
                    MoroSettingsSectionHeader(title: MoroL10n.Filters.formTitleSection)
                }

                keywordsSection

                Section {
                    ForEach(ServerFilter.Action.configurableCases, id: \.self) { action in
                        actionOptionRow(action)
                    }
                } header: {
                    MoroSettingsSectionHeader(title: MoroL10n.Filters.formActionSection)
                }

                Section {
                    ForEach(FilterEditorDraft.supportedContexts, id: \.self) { context in
                        Toggle(
                            context.localizedTitle,
                            isOn: Binding(
                                get: { draft.contexts.contains(context) },
                                set: { enabled in
                                    if enabled {
                                        draft.contexts.insert(context)
                                    } else {
                                        draft.contexts.remove(context)
                                    }
                                }
                            )
                        )
                        .accessibilityIdentifier("filters.editor.context.\(context.rawValue)")
                    }
                } header: {
                    MoroSettingsSectionHeader(title: MoroL10n.Filters.formScopeSection)
                }
            }
            .moroSettingsSwitchStyle()
            .moroSettingsListChrome()
            .scrollDismissesKeyboard(.interactively)
            .disabled(isSaving)
            .navigationTitle(draft.isEditing ? MoroL10n.Filters.formEditTitle : MoroL10n.Filters.newFilter)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    MoroToolbarButton(
                        MoroL10n.Filters.formCancel,
                        kind: .close,
                        identifier: "filters.editor.cancel"
                    ) {
                        onCancel()
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    MoroToolbarButton(
                        draft.isEditing ? MoroL10n.Filters.formSave : MoroL10n.Filters.formCreate,
                        kind: .confirm,
                        identifier: "filters.editor.save"
                    ) {
                        focusedField = nil
                        Task { await onSave() }
                    }
                    .disabled(isSaving || !draft.canSave)
                }
            }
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
        }
        .interactiveDismissDisabled(isSaving)
    }

    @ViewBuilder
    private var keywordsSection: some View {
        Section {
            ForEach(Array(draft.keywords.enumerated()), id: \.element.id) { index, row in
                keywordRowCard(row, index: index)
            }

            Button(action: addKeywordRow) {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .moroScaledFont(size: 14, weight: .semibold)
                    Text(MoroL10n.Filters.formAddKeyword)
                        .font(theme.typography.body)
                        .fontWeight(.medium)
                }
                .foregroundStyle(theme.colors.primary500)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background {
                    RoundedRectangle(cornerRadius: MoroSettingsMetrics.cardCornerRadius, style: .continuous)
                        .strokeBorder(
                            theme.colors.primary500.opacity(0.45),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                        )
                }
                .contentShape(
                    RoundedRectangle(cornerRadius: MoroSettingsMetrics.cardCornerRadius, style: .continuous)
                )
            }
            .buttonStyle(.borderless)
            .padding(.top, 4)
            .accessibilityIdentifier("filters.editor.addKeyword")
        } header: {
            MoroSettingsSectionHeader(title: MoroL10n.Filters.formKeywordsSection)
        } footer: {
            Text(MoroL10n.Filters.formKeywordsFooter)
        }
    }

    private func keywordRowCard(_ row: FilterKeywordDraft, index: Int) -> some View {
        let isFocused = focusedField == .keyword(row.id)
        let shape = RoundedRectangle(cornerRadius: MoroSettingsMetrics.cardCornerRadius, style: .continuous)
        let isLastRow = index >= draft.keywords.count - 1

        return VStack(alignment: .leading, spacing: 0) {
            TextField(
                MoroL10n.Filters.formKeywordPlaceholder,
                text: keywordTextBinding(for: row.id)
            )
            .font(theme.typography.body)
            .foregroundStyle(theme.colors.textPrimary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focusedField, equals: .keyword(row.id))
            .submitLabel(isLastRow ? .done : .next)
            .onSubmit {
                if !isLastRow, draft.keywords.indices.contains(index + 1) {
                    focusedField = .keyword(draft.keywords[index + 1].id)
                } else {
                    focusedField = nil
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .accessibilityIdentifier("filters.editor.keyword.\(index)")

            Rectangle()
                .fill(theme.colors.borderSubtle)
                .frame(height: 1 / max(displayScale, 1))

            keywordCardControls(for: row, index: index)
        }
        .background(theme.colors.surfaceSubtle, in: shape)
        .overlay {
            shape.strokeBorder(
                isFocused ? theme.colors.primary500 : theme.colors.borderSubtle,
                lineWidth: isFocused ? 1.5 : 0.75
            )
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filters.editor.keywordRow.\(index)")
    }

    @ViewBuilder
    private func keywordCardControls(for row: FilterKeywordDraft, index: Int) -> some View {
        let wholeWordButton = Button {
            toggleWholeWord(for: row.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: row.wholeWord ? "checkmark.square.fill" : "square")
                    .moroScaledFont(size: 16, weight: .semibold)
                    .foregroundStyle(row.wholeWord ? theme.colors.primary500 : theme.colors.textTertiary)
                    .accessibilityHidden(true)
                Text(MoroL10n.Filters.formMatchWholeWord)
                    .font(theme.typography.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(theme.colors.textPrimary)
            }
            .frame(minHeight: 40, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(row.wholeWord ? .isSelected : [])
        .accessibilityIdentifier("filters.editor.keyword.\(index).wholeWord")

        let deleteButton = Button {
            removeKeywordRow(row.id)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "xmark")
                    .moroScaledFont(size: 11, weight: .semibold)
                    .accessibilityHidden(true)
                Text(MoroL10n.Filters.delete)
                    .font(theme.typography.caption)
                    .fontWeight(.medium)
            }
            .foregroundStyle(
                draft.canRemoveKeyword
                    ? theme.colors.textSecondary
                    : theme.colors.textTertiary.opacity(0.45)
            )
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!draft.canRemoveKeyword)
        .accessibilityIdentifier("filters.editor.keyword.\(index).delete")

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    wholeWordButton
                    deleteButton
                }
            } else {
                HStack(spacing: 12) {
                    wholeWordButton
                    Spacer(minLength: 8)
                    deleteButton
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 2)
    }

    private func keywordTextBinding(for id: UUID) -> Binding<String> {
        Binding(
            get: { draft.keywords.first(where: { $0.id == id })?.keyword ?? "" },
            set: { newValue in
                guard let index = draft.keywords.firstIndex(where: { $0.id == id }) else { return }
                draft.keywords[index].keyword = newValue
            }
        )
    }

    private func toggleWholeWord(for id: UUID) {
        guard let index = draft.keywords.firstIndex(where: { $0.id == id }) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        draft.keywords[index].wholeWord.toggle()
    }

    private func addKeywordRow() {
        UISelectionFeedbackGenerator().selectionChanged()
        let newID: UUID = withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            draft.addKeyword()
        }
        DispatchQueue.main.async {
            focusedField = .keyword(newID)
        }
    }

    private func removeKeywordRow(_ id: UUID) {
        guard draft.canRemoveKeyword else { return }
        if focusedField == .keyword(id) {
            focusedField = nil
        }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            draft.removeKeyword(id: id)
        }
    }

    private func styledTextField(
        _ placeholder: String,
        text: Binding<String>,
        field: FocusedField,
        autocapitalization: TextInputAutocapitalization = .sentences,
        autocorrectionDisabled: Bool = false,
        submitLabel: SubmitLabel = .done,
        onSubmit: (() -> Void)? = nil,
        accessibilityID: String
    ) -> some View {
        let isFocused = focusedField == field
        let shape = RoundedRectangle(cornerRadius: MoroSettingsMetrics.cardCornerRadius, style: .continuous)
        return TextField(placeholder, text: text)
            .font(theme.typography.body)
            .foregroundStyle(theme.colors.textPrimary)
            .textInputAutocapitalization(autocapitalization)
            .autocorrectionDisabled(autocorrectionDisabled)
            .submitLabel(submitLabel)
            .onSubmit { onSubmit?() }
            .focused($focusedField, equals: field)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(theme.colors.surfaceSubtle, in: shape)
            .overlay {
                shape.strokeBorder(
                    isFocused ? theme.colors.primary500 : theme.colors.borderSubtle,
                    lineWidth: isFocused ? 1.5 : 0.75
                )
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
            .accessibilityIdentifier(accessibilityID)
    }

    private func actionOptionRow(_ action: ServerFilter.Action) -> some View {
        let isSelected = draft.action == action
        return Button {
            guard draft.action != action else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(reduceMotion ? nil : AnimationTokens.easing.springFirm) {
                draft.action = action
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: FilterActionVisuals.systemImage(for: action))
                    .moroScaledFont(size: 16, weight: .regular)
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(isSelected ? theme.colors.primary500 : theme.colors.textSecondary)
                    .frame(width: 26)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(action.localizedTitle)
                        .font(theme.typography.body)
                        .fontWeight(.medium)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text(action.localizedDescription)
                        .font(theme.typography.caption)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                MoroSelectionIndicator(isSelected: isSelected)
                    .animation(reduceMotion ? nil : AnimationTokens.easing.springFirm, value: isSelected)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("filters.editor.action.\(action.rawValue)")
    }
}
