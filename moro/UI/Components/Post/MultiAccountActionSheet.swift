//
//  MultiAccountActionSheet.swift
//  moro
//
//  Compact Tier 1 floating sheet for choosing which signed-in account(s)
//  favourite or boost a post via toolbar long-press.
//

import Combine
import SwiftUI
import UIKit

@MainActor
final class MultiAccountActionSheetModel: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    enum RowState: Equatable {
        case loading
        case ready(ResolvedCrossAccountStatus)
        case submitting(previous: ResolvedCrossAccountStatus?)
        case unavailable(CrossAccountStatusFailure)
    }

    let request: MultiAccountActionRequest
    let sessions: [StoredAccountSession]
    let activeSessionID: String?
    private let service: CrossAccountPostInteractionService

    @Published private(set) var rowStates: [String: RowState] = [:]

    private var activeSession: StoredAccountSession? {
        sessions.first { $0.id == activeSessionID }
    }

    init(
        request: MultiAccountActionRequest,
        sessions: [StoredAccountSession],
        activeSessionID: String?,
        service: CrossAccountPostInteractionService? = nil
    ) {
        self.request = request
        let orderedIDs = ComposeAccountSwitching.orderedAccounts(
            from: sessions,
            activeSessionID: activeSessionID
        ).map(\.sessionID)
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.sessions = orderedIDs.compactMap { byID[$0] }
        self.activeSessionID = activeSessionID
        let service = service ?? .shared
        self.service = service

        let canonical = request.status.displayStatus
        for session in self.sessions {
            if session.id == activeSessionID && request.sourceHost == nil {
                let state = ResolvedCrossAccountStatus(
                    localStatusID: canonical.id,
                    favourited: canonical.favourited,
                    reblogged: canonical.reblogged,
                    bookmarked: canonical.bookmarked,
                    allowsReblogAction: canonical.allowsReblogAction,
                    resolvedAt: Date()
                )
                service.storeCachedState(state, for: canonical, sessionID: session.id)
                rowStates[session.id] = Self.resolvedRowState(for: state, action: request.action)
            } else if let cached = service.cachedState(for: canonical, sessionID: session.id) {
                rowStates[session.id] = Self.resolvedRowState(for: cached, action: request.action)
            } else {
                rowStates[session.id] = .loading
            }
        }
    }

    func resolveAllAccounts() async {
        await withTaskGroup(of: (String, Result<ResolvedCrossAccountStatus, CrossAccountStatusFailure>).self) { group in
            for session in sessions {
                if case .ready = rowStates[session.id] {
                    continue
                }
                if case .submitting = rowStates[session.id] {
                    continue
                }
                let service = self.service
                let status = request.status
                let active = activeSession
                let sourceHost = request.sourceHost
                group.addTask { @MainActor in
                    let result = await service.resolveState(
                        for: status,
                        targetSession: session,
                        activeSession: active,
                        sourceHost: sourceHost
                    )
                    return (session.id, result)
                }
            }

            for await (sessionID, result) in group {
                guard !Task.isCancelled else { return }
                guard case .loading = rowStates[sessionID] else { continue }
                applyResolution(result, for: sessionID)
            }
        }
    }

    func tapAccount(_ session: StoredAccountSession) async {
        let current = rowStates[session.id]
        switch current {
        case .submitting:
            return
        case .unavailable(let error) where !error.isRetryable:
            return
        case .unavailable:
            // Retry lookup first; if retry succeeds, immediately execute the user's tap.
            rowStates[session.id] = .submitting(previous: nil)
            let resolved = await service.resolveState(
                for: request.status,
                targetSession: session,
                activeSession: activeSession,
                sourceHost: request.sourceHost,
                forceRefresh: true
            )
            switch resolved {
            case .failure(let error):
                rowStates[session.id] = .unavailable(error)
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                return
            case .success(let state):
                if !state.canPerform(request.action) {
                    rowStates[session.id] = .unavailable(.cannotBoost)
                    return
                }
            }
        case .ready(let state):
            guard state.canPerform(request.action) else {
                rowStates[session.id] = .unavailable(.cannotBoost)
                return
            }
            rowStates[session.id] = .submitting(previous: state)
        case .loading, .none:
            rowStates[session.id] = .submitting(previous: nil)
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        let result = await service.toggle(
            request.action,
            for: request.status,
            targetSession: session,
            activeSession: activeSession,
            sourceHost: request.sourceHost,
            onActAsActiveAccount: session.id == activeSessionID ? request.onActAsActiveAccount : nil
        )

        switch result {
        case .success(let updated):
            rowStates[session.id] = Self.resolvedRowState(for: updated, action: request.action)
            UISelectionFeedbackGenerator().selectionChanged()
        case .failure(let error):
            rowStates[session.id] = .unavailable(error)
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func applyResolution(
        _ result: Result<ResolvedCrossAccountStatus, CrossAccountStatusFailure>,
        for sessionID: String
    ) {
        switch result {
        case .success(let state):
            rowStates[sessionID] = Self.resolvedRowState(for: state, action: request.action)
        case .failure(let error):
            rowStates[sessionID] = .unavailable(error)
        }
    }

    private static func resolvedRowState(
        for state: ResolvedCrossAccountStatus,
        action: MultiAccountPostAction
    ) -> RowState {
        if !state.canPerform(action) {
            return .unavailable(.cannotBoost)
        }
        return .ready(state)
    }
}

struct MultiAccountActionSheet: View {
    @StateObject private var model: MultiAccountActionSheetModel
    @Environment(\.moroTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Metrics {
        static let avatarSize: CGFloat = 40
        static let rowSpacing: CGFloat = 12
        static let headerHeight: CGFloat = 52
        static let rowHeight: CGFloat = 66
        static let verticalChromeHeight: CGFloat = 34
        static let maxCompactSheetHeight: CGFloat = 440
        static let statusBadgeSize: CGFloat = 36
    }

    init(
        request: MultiAccountActionRequest,
        sessions: [StoredAccountSession],
        activeSessionID: String?,
        service: CrossAccountPostInteractionService? = nil
    ) {
        _model = StateObject(
            wrappedValue: MultiAccountActionSheetModel(
                request: request,
                sessions: sessions,
                activeSessionID: activeSessionID,
                service: service
            )
        )
    }

    private var sheetDetents: Set<PresentationDetent> {
        if dynamicTypeSize.isAccessibilitySize {
            return [.medium, .large]
        }
        let targetHeight = Metrics.headerHeight
            + CGFloat(max(model.sessions.count, 1)) * Metrics.rowHeight
            + Metrics.verticalChromeHeight
        if targetHeight >= Metrics.maxCompactSheetHeight {
            return [.medium, .large]
        }
        return [.height(max(targetHeight, 188))]
    }

    private var actionAccentColor: Color {
        switch model.request.action {
        case .favourite: return theme.colors.error
        case .boost: return theme.colors.boostActive
        case .bookmark: return theme.colors.bookmarkActive
        }
    }

    private func actionIconName(active: Bool) -> String {
        switch model.request.action {
        case .favourite:
            return theme.icons.systemName(for: .postLike, active: active)
        case .boost:
            return theme.icons.systemName(for: .postBoost, active: active)
        case .bookmark:
            return theme.icons.systemName(for: .postBookmark, active: active)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader

            MoroDivider(height: 0.5)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(Array(model.sessions.enumerated()), id: \.element.id) { index, session in
                        accountRow(session)
                        if index < model.sessions.count - 1 {
                            MoroDivider(
                                leadingInset: theme.spacing.contentHorizontalInset + Metrics.avatarSize + Metrics.rowSpacing,
                                height: 0.5
                            )
                        }
                    }
                }
                .padding(.bottom, theme.spacing.m)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(theme.colors.background)
        .environment(\.animatesPostEmoji, true)
        .moroSheetSurface(detents: sheetDetents, dragIndicator: .visible, cornerRadius: 24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("multiAccountAction.sheet")
        .task {
            await model.resolveAllAccounts()
        }
    }

    private var sheetHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: actionIconName(active: true))
                .moroScaledFont(size: 16, weight: .semibold)
                .foregroundStyle(actionAccentColor)
                .accessibilityHidden(true)

            Text(model.request.action.sheetTitle)
                .font(theme.typography.subtitle)
                .foregroundStyle(theme.colors.textPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private func accountRow(_ session: StoredAccountSession) -> some View {
        let postingAccount = ComposePostingAccount(session: session)
        let isCurrent = session.id == model.activeSessionID
        let state = model.rowStates[session.id] ?? .loading
        let isDisabled: Bool = {
            switch state {
            case .submitting:
                return true
            case .unavailable(let error):
                return !error.isRetryable
            case .loading, .ready:
                return false
            }
        }()

        return Button {
            Task {
                await model.tapAccount(session)
            }
        } label: {
            HStack(spacing: Metrics.rowSpacing) {
                MoroAvatar(
                    imageURL: session.account.avatarAnimatedURL,
                    staticImageURL: session.account.avatarURL,
                    initials: session.account.displayNameInitials,
                    seed: session.account.placeholderSeed,
                    size: Metrics.avatarSize
                )
                .overlay {
                    Circle()
                        .strokeBorder(theme.colors.textPrimary.opacity(0.08), lineWidth: 0.5)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        AccountDisplayNameView(
                            account: session.account,
                            typography: .subtitle,
                            textColor: isDisabled ? theme.colors.textTertiary : theme.colors.textPrimary
                        )

                        if isCurrent {
                            Text(MoroL10n.MultiAccountAction.currentBadge)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(theme.colors.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(theme.colors.surfaceSubtle, in: Capsule())
                        }
                    }

                    subtitleView(for: state, handle: postingAccount.fullHandle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                trailingIndicator(for: state)
                    .animation(reduceMotion ? nil : AnimationTokens.easing.springFirm, value: state)
            }
            .padding(.horizontal, theme.spacing.contentHorizontalInset)
            .padding(.vertical, 12)
            .frame(minHeight: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(MultiAccountRowButtonStyle(pressedBackground: theme.colors.surfaceSubtle))
        .disabled(isDisabled)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(accessibilityLabel(for: postingAccount, isCurrent: isCurrent)))
        .accessibilityValue(Text(accessibilityValue(for: state)))
        .accessibilityAddTraits(accessibilityTraits(for: state))
        .accessibilityIdentifier("multiAccountAction.row.\(session.id)")
    }

    @ViewBuilder
    private func subtitleView(for state: MultiAccountActionSheetModel.RowState, handle: String) -> some View {
        switch state {
        case .unavailable(let error):
            Text(error.localizedMessage)
                .font(theme.typography.caption)
                .foregroundStyle(error.isRetryable ? theme.colors.error : theme.colors.textTertiary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                .fixedSize(horizontal: false, vertical: true)
        case .loading, .ready, .submitting:
            Text(handle)
                .font(theme.typography.caption)
                .foregroundStyle(theme.colors.textSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private func trailingIndicator(for state: MultiAccountActionSheetModel.RowState) -> some View {
        switch state {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(width: Metrics.statusBadgeSize, height: Metrics.statusBadgeSize)
        case .submitting:
            ProgressView()
                .controlSize(.small)
                .tint(actionAccentColor)
                .frame(width: Metrics.statusBadgeSize, height: Metrics.statusBadgeSize)
        case .ready(let resolved):
            let isActed = resolved.isActed(for: model.request.action)
            Image(systemName: actionIconName(active: isActed))
                .moroScaledFont(size: 16, weight: isActed ? .semibold : .regular)
                .foregroundStyle(isActed ? actionAccentColor : theme.colors.textSecondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Metrics.statusBadgeSize, height: Metrics.statusBadgeSize)
                .background(
                    Circle().fill(isActed ? actionAccentColor.opacity(0.12) : theme.colors.surfaceSubtle)
                )
        case .unavailable(let error):
            Image(systemName: error.isRetryable ? "arrow.clockwise" : actionIconName(active: false))
                .moroScaledFont(size: 15, weight: .regular)
                .foregroundStyle(error.isRetryable ? theme.colors.textSecondary : theme.colors.textTertiary)
                .frame(width: Metrics.statusBadgeSize, height: Metrics.statusBadgeSize)
                .background(
                    Circle().fill(theme.colors.surfaceSubtle.opacity(error.isRetryable ? 1 : 0.6))
                )
        }
    }

    private func accessibilityLabel(for account: ComposePostingAccount, isCurrent: Bool) -> String {
        if isCurrent {
            return "\(account.displayTitle), \(MoroL10n.MultiAccountAction.currentBadge), \(account.fullHandle)"
        }
        return "\(account.displayTitle), \(account.fullHandle)"
    }

    private func accessibilityValue(for state: MultiAccountActionSheetModel.RowState) -> String {
        switch state {
        case .loading, .submitting:
            return ""
        case .ready(let resolved):
            return resolved.isActed(for: model.request.action)
                ? model.request.action.activeStateAccessibilityLabel
                : ""
        case .unavailable(let error):
            return error.localizedMessage
        }
    }

    private func accessibilityTraits(for state: MultiAccountActionSheetModel.RowState) -> AccessibilityTraits {
        if case .ready(let resolved) = state, resolved.isActed(for: model.request.action) {
            return [.isButton, .isSelected]
        }
        return .isButton
    }
}

private struct MultiAccountRowButtonStyle: ButtonStyle {
    let pressedBackground: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? pressedBackground : Color.clear)
    }
}
