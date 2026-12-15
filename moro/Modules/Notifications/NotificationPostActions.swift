import Foundation
import SwiftUI

enum NotificationPostAction: String, CaseIterable {
    case reply, boost, favourite

    func title(for status: Status) -> String {
        switch self {
        case .reply: MoroL10n.StatusAction.reply
        case .boost: status.reblogged ? MoroL10n.StatusAction.unboost : MoroL10n.StatusAction.boost
        case .favourite: status.favourited ? MoroL10n.StatusAction.unfavourite : MoroL10n.StatusAction.favourite
        }
    }

    func icon(for status: Status) -> String {
        switch self {
        case .reply: "arrowshape.turn.up.left"
        case .boost: "arrow.2.squarepath"
        case .favourite: status.favourited ? "heart.fill" : "heart"
        }
    }

    func isAvailable(for status: Status) -> Bool {
        self != .boost || status.reblogged || status.visibility == "public" || status.visibility == "unlisted"
    }
}

extension NotificationItem {
    func referencesAnyPost(in ids: Set<String>) -> Bool {
        guard let status else { return false }
        if ids.contains(status.id) || ids.contains(status.displayStatus.id) { return true }
        if type == "quoted_update", let target = status.quote?.displayableStatus {
            return ids.contains(target.displayStatus.id)
        }
        return false
    }
}

extension NotificationDisplayItem {
    /// A concealed post must be opened before interacting. Never infer a target
    /// from an actor, a group ID or the notification's own ID.
    var interactiveStatus: Status? {
        guard kind == .mention || kind == .status,
              let target = effectiveStatusTarget, !target.id.isEmpty,
              target.spoilerText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
              !target.shouldHideByFilter(in: .notifications), !target.hasFilterWarning(in: .notifications),
              !target.hasFilterMediaBlur(in: .notifications),
              status?.spoilerText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
              status?.hasFilterMediaBlur(in: .notifications) != true,
              status?.hasFilterWarning(in: .notifications) != true,
              status?.shouldHideByFilter(in: .notifications) != true else { return nil }
        return target
    }
}

/// Apply just the interaction fields. The wrapper, filters, actor samples, content,
/// notification/group IDs and paging cursors belong to each original notification.
struct NotificationInteractionUpdate {
    let id: String
    let action: NotificationPostAction
    let value: Bool
    let count: Int

    init(_ status: Status, action: NotificationPostAction) {
        let status = status.displayStatus
        id = status.id
        self.action = action
        value = action == .boost ? status.reblogged : status.favourited
        count = action == .boost ? status.reblogsCount : status.favouritesCount
    }

    func applying(to status: Status) -> Status {
        guard status.displayStatus.id == id else { return status }
        switch action {
        case .favourite: return status.updating(favouritesCount: count, favourited: value)
        case .boost: return status.updating(reblogsCount: count, reblogged: value)
        case .reply: return status
        }
    }

    func apply(to items: inout [NotificationItem]) {
        for index in items.indices {
            guard let status = items[index].status, status.displayStatus.id == id else { continue }
            items[index].status = applying(to: status)
        }
    }
}

struct NotificationPostButtons: View {
    @Environment(\.moroTheme) private var theme
    let item: NotificationDisplayItem
    let status: Status
    let perform: (NotificationPostAction) -> Void

    var body: some View {
        let iconSize = min(28, theme.postReadingMetrics.secondaryActionUIFont.pointSize + 3)
        let layout = theme.dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            ForEach(NotificationPostAction.allCases, id: \.self) { action in
                let title = action.title(for: status)
                Button { perform(action) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: action.icon(for: status))
                            .font(.system(size: iconSize, weight: .medium))
                            .frame(width: theme.dynamicTypeSize.isAccessibilitySize ? iconSize * 1.3 : nil)
                        if theme.dynamicTypeSize.isAccessibilitySize {
                            Text(title).font(theme.postReadingMetrics.secondaryActionFont)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(action.isAvailable(for: status) ? color(action) : theme.colors.textTertiary)
                .opacity(action.isAvailable(for: status) ? 1 : 0.65)
                .disabled(!action.isAvailable(for: status))
                .accessibilityLabel(title)
                .accessibilityIdentifier("notifications.\(action.rawValue).\(item.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func color(_ action: NotificationPostAction) -> Color {
        switch action {
        case .favourite where status.favourited: return Color(hex: 0xFF3B5C)
        case .boost where status.reblogged: return theme.colors.success
        default: return theme.colors.textSecondary
        }
    }
}
