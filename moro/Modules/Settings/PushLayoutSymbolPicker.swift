import SwiftUI

private typealias Copy = MoroL10n.PushLayout

struct PushLayoutSymbolPicker: View {
    let kind: NotificationKind
    @Binding var layout: PushNotificationLayout
    var onSelectKind: (NotificationKind) -> Void = { _ in }
    var onRequestCustomSymbol: (NotificationKind) -> Void = { _ in }

    private var selected: String { layout[symbolFor: kind.rawValue] }

    var body: some View {
        Menu {
            Picker(kind.pushLabel, selection: Binding(get: { selected }, set: choose)) {
                Text(Copy.none).tag("")
                ForEach(kind.pushSymbolPresets, id: \.self) { Text(verbatim: $0).tag($0) }
                if !selected.isEmpty, !kind.pushSymbolPresets.contains(selected) {
                    Text(verbatim: selected).tag(selected)
                }
            }
            .pickerStyle(.inline)
            Button(Copy.customSymbol) {
                onSelectKind(kind)
                onRequestCustomSymbol(kind)
            }
        } label: {
            LabeledContent(kind.pushLabel) {
                HStack(spacing: 7) {
                    Text(selected.isEmpty ? Copy.none : selected)
                        .foregroundStyle(selected.isEmpty ? .secondary : .primary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(kind.pushLabel)
        .accessibilityValue(selected.isEmpty ? Copy.none : selected)
        .accessibilityIdentifier("pushLayout.symbol.\(kind.rawValue)")
    }

    private func choose(_ symbol: String) {
        layout[symbolFor: kind.rawValue] = symbol
        onSelectKind(kind)
    }
}

struct PushLayoutPreviewTypeMenu: View {
    @Binding var sample: NotificationKind

    var body: some View {
        Menu {
            Picker(Copy.preview, selection: $sample) {
                ForEach(NotificationKind.pushSymbolKinds, id: \.self) { Text($0.pushLabel).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Text(sample.pushLabel)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Copy.preview)
        .accessibilityValue(sample.pushLabel)
        .accessibilityIdentifier("pushLayout.previewType")
    }
}

extension NotificationKind {
    static let frequentPushSymbolKinds: [Self] = [
        .favourite, .reblog, .follow, .mention, .status, .poll,
    ]

    static let additionalPushSymbolKinds: [Self] = {
        let remaining = supportedRawValues
            .map(Self.init(rawValue:))
            .filter { !frequentPushSymbolKinds.contains($0) }
        // Mastodon also sends annual reports, which the inbox displays using its fallback.
        return remaining + [.unknown("annual_report")]
    }()

    static let pushSymbolKinds: [Self] = frequentPushSymbolKinds + additionalPushSymbolKinds

    var pushLabel: String {
        typealias Label = MoroL10n.Notifications
        switch self {
        case .favourite: return Label.badgeFavourite
        case .reblog: return Label.badgeReblog
        case .follow: return Label.badgeFollow
        case .status: return Label.badgeNewStatus
        case .mention: return Label.badgeMention
        case .followRequest: return Label.badgeFollowRequest
        case .quote: return Label.badgeQuote
        case .quotedUpdate: return Label.badgeQuotedUpdate
        case .poll: return Label.badgePoll
        case .update: return Label.badgeEdit
        case .adminSignUp: return Label.badgeSignUp
        case .adminReport: return Label.badgeReport
        case .severedRelationships: return Label.badgeSeveredRelationships
        case .moderationWarning: return Label.badgeWarning
        case .addedToCollection: return Label.actionAddedToCollection
        case .collectionUpdate: return Label.actionCollectionUpdated
        case .unknown("annual_report"): return Copy.annualReport
        case .unknown(let raw): return raw
        }
    }

    fileprivate var pushSymbolPresets: [String] {
        switch self {
        case .favourite: ["❤️", "⭐️", "♡"]
        case .reblog: ["🔁", "⇄", "🚀"]
        case .follow, .followRequest, .adminSignUp: ["👤", "➕", "👋"]
        case .status: ["📝", "🔔", "📣"]
        case .mention: ["💬", "@", "👋"]
        case .quote, .quotedUpdate: ["💬", "❝", "✏️"]
        case .update: ["✏️", "📝", "🔔"]
        case .poll: ["📊", "🗳️", "✓"]
        case .adminReport, .moderationWarning, .severedRelationships: ["⚠️", "🚩", "🔔"]
        case .addedToCollection, .collectionUpdate: ["📚", "📌", "🔖"]
        case .unknown: ["📅", "📊", "🔔"]
        }
    }

    var pushExample: PushDisplayMessage {
        let title: String
        switch self {
        case .favourite: title = Copy.sampleFavourite
        case .reblog: title = Copy.sampleBoost
        case .poll, .adminSignUp, .adminReport, .severedRelationships, .moderationWarning, .unknown:
            title = pushLabel
        default: title = "Alice \(actionText())"
        }
        return PushDisplayMessage(
            title: title,
            body: descriptor.showsStatusPreview ? Copy.sampleBody : nil,
            type: rawValue,
            id: "1042",
            locale: MoroL10n.preferredLocale.identifier,
            icon: URL(string: "https://social.example/alice.png"),
            statusURL: descriptor.showsStatusPreview ? "https://social.example/@alice/1042" : nil
        )
    }
}
