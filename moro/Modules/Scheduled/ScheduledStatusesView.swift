//
//  ScheduledStatusesView.swift
//  moro
//
//  Scheduled statuses queue management with rescheduling and cancellation.
//

import SwiftUI

struct ScheduledStatusesView: View {
    @StateObject private var viewModel: ScheduledStatusesViewModel
    @Environment(\.moroTheme) private var theme
    @State private var reschedulingItem: ScheduledStatus?

    init(apiClient: MastodonAPI) {
        _viewModel = StateObject(wrappedValue: ScheduledStatusesViewModel(apiClient: apiClient))
    }

    var body: some View {
        ContentStateContainer(state: contentState) {
            contentList
        }
        .background(theme.colors.surfaceBase)
        .navigationTitle(MoroL10n.Scheduled.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadInitial()
        }
        .sheet(item: $reschedulingItem) { item in
            RescheduleStatusSheet(
                item: item,
                isSaving: viewModel.isUpdating(item.id),
                onSave: { newDate in
                    let success = await viewModel.reschedule(item, to: newDate)
                    if success {
                        reschedulingItem = nil
                    }
                }
            )
            .moroNavigationSheetSurface(detents: [.large])
        }
    }

    private var isLoadingMore: Bool {
        if case .loadingMore = viewModel.loadingState { return true }
        return false
    }

    private var contentState: ContentState {
        if viewModel.items.isEmpty, case .loading = viewModel.loadingState {
            return .loading(.list)
        }
        if viewModel.items.isEmpty, case .error(let error) = viewModel.loadingState {
            return .error(
                ErrorStateSpec(
                    title: MoroL10n.Scheduled.loadFailed,
                    message: MoroErrorCopy.message(for: error),
                    actionTitle: MoroL10n.Scheduled.retry,
                    action: {
                        Task { await viewModel.loadInitial() }
                    }
                )
            )
        }
        if viewModel.items.isEmpty {
            return .empty(
                EmptyStateSpec(
                    icon: "calendar.badge.clock",
                    title: MoroL10n.Scheduled.emptyTitle,
                    message: MoroL10n.Scheduled.emptyMessage,
                    actionTitle: MoroL10n.Scheduled.refresh,
                    action: {
                        Task { await viewModel.refresh() }
                    }
                )
            )
        }
        return .loaded
    }

    @ViewBuilder
    private var contentList: some View {
        List {
            Text(MoroL10n.Scheduled.queueSummary(viewModel.items.count))
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(EdgeInsets(
                    top: theme.spacing.s,
                    leading: theme.spacing.contentHorizontalInset,
                    bottom: theme.spacing.s,
                    trailing: theme.spacing.contentHorizontalInset
                ))
                .listRowSeparator(.hidden)
                .listRowBackground(theme.colors.surfaceBase)

            if let transientErrorMessage = viewModel.transientErrorMessage {
                MoroInlineNoticeBanner(
                    message: transientErrorMessage,
                    tone: .error,
                    actionTitle: MoroL10n.Scheduled.retry,
                    action: { Task { await viewModel.refresh() } }
                )
                .listRowInsets(EdgeInsets(
                    top: 0,
                    leading: theme.spacing.contentHorizontalInset,
                    bottom: theme.spacing.s,
                    trailing: theme.spacing.contentHorizontalInset
                ))
                .listRowSeparator(.hidden)
                .listRowBackground(theme.colors.surfaceBase)
            }

            ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { index, item in
                row(item)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(theme.colors.surfaceBase)
                    .listRowSeparatorTint(theme.colors.borderSubtle)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task { await viewModel.cancel(item) }
                        } label: {
                            Label(MoroL10n.Scheduled.cancel, systemImage: "trash")
                        }
                        .disabled(viewModel.isCancelling(item.id) || viewModel.isUpdating(item.id))

                        Button {
                            reschedulingItem = item
                        } label: {
                            Label(MoroL10n.Scheduled.reschedule, systemImage: "calendar.badge.clock")
                        }
                        .tint(theme.colors.themeTint)
                        .disabled(viewModel.isCancelling(item.id) || viewModel.isUpdating(item.id))
                    }
                    .onAppear {
                        if viewModel.items.count - index <= 3 {
                            Task { await viewModel.loadMore() }
                        }
                    }
            }

            if isLoadingMore || viewModel.loadMoreFailed {
                PaginationFooter(
                    isLoadingMore: isLoadingMore,
                    didFail: viewModel.loadMoreFailed,
                    onRetry: { Task { await viewModel.loadMore() } }
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(theme.colors.surfaceBase)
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

    @ViewBuilder
    private func row(_ item: ScheduledStatus) -> some View {
        let isBusy = viewModel.isCancelling(item.id) || viewModel.isUpdating(item.id)
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            HStack(spacing: theme.spacing.s) {
                Label(
                    scheduledDateText(item.scheduledAt),
                    systemImage: "calendar.badge.clock"
                )
                .font(theme.typography.caption.weight(.medium))
                .foregroundStyle(theme.colors.themeTint)

                Spacer()

                if isBusy {
                    ProgressView()
                        .scaleEffect(0.8)
                } else {
                    Menu {
                        Button {
                            reschedulingItem = item
                        } label: {
                            Label(MoroL10n.Scheduled.reschedule, systemImage: "calendar.badge.clock")
                        }
                        Divider()
                        Button(role: .destructive) {
                            Task { await viewModel.cancel(item) }
                        } label: {
                            Label(MoroL10n.Scheduled.cancel, systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .moroScaledFont(size: 14, weight: .semibold)
                            .foregroundStyle(theme.colors.textTertiary)
                            .frame(width: 32, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(MoroL10n.StatusAction.more)
                    .accessibilityIdentifier("scheduled.more.\(item.id)")
                }
            }

            Text(item.previewText)
                .font(Font(theme.postReadingMetrics.previewBodyUIFont))
                .foregroundStyle(theme.colors.textPrimary)
                .lineLimit(3)

            if item.mediaAttachments.isEmpty == false {
                HStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle")
                        .moroScaledFont(size: 11, weight: .medium)
                    Text(MoroL10n.Scheduled.mediaCount(item.mediaAttachments.count))
                        .font(theme.postReadingMetrics.metadataFont)
                }
                .foregroundStyle(theme.colors.textSecondary)
            }
        }
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scheduledDateText(_ date: Date) -> String {
        date.formatted(.dateTime.month().day().hour().minute())
    }
}

private struct RescheduleStatusSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.moroTheme) private var theme

    let item: ScheduledStatus
    let isSaving: Bool
    let onSave: (Date) async -> Void

    @State private var selectedDate: Date

    private var minimumDate: Date {
        Date().addingTimeInterval(6 * 60)
    }

    init(item: ScheduledStatus, isSaving: Bool, onSave: @escaping (Date) async -> Void) {
        self.item = item
        self.isSaving = isSaving
        self.onSave = onSave
        let minDate = Date().addingTimeInterval(6 * 60)
        _selectedDate = State(initialValue: max(item.scheduledAt, minDate))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.spacing.l) {
                    Text(selectedDate.formatted(.dateTime.month().day().hour().minute()))
                        .font(theme.typography.body.weight(.medium))
                        .foregroundStyle(theme.colors.themeTint)

                    DatePicker(
                        MoroL10n.Compose.optionScheduleDate,
                        selection: $selectedDate,
                        in: minimumDate...,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.graphical)
                    .tint(theme.colors.themeTint)

                    Text(MoroL10n.Compose.minimumScheduleHint)
                        .font(theme.typography.caption)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                .padding(.horizontal, theme.spacing.contentHorizontalInset)
                .padding(.vertical, theme.spacing.m)
            }
            .background(theme.colors.surfaceBase)
            .navigationTitle(MoroL10n.Scheduled.reschedule)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    MoroToolbarButton(MoroL10n.Common.cancel, kind: .close) {
                        dismiss()
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    MoroToolbarButton(MoroL10n.Compose.scheduleConfirm, kind: .confirm) {
                        Task { await onSave(selectedDate) }
                    }
                    .disabled(isSaving)
                    .accessibilityIdentifier("scheduled.reschedule.confirm")
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
    }
}

#Preview {
    let appState = AppState()
    let interceptor = AuthInterceptor(tokenProvider: appState)
    let client = MastodonClient(authInterceptor: interceptor)

    return ScheduledStatusesView(apiClient: client)
        .environmentObject(appState)
        .moroTheme(MoroTheme())
}
