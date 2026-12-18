import Foundation

/// Only display and navigation fields belong here. In particular, the subscription's
/// access token must never reach a preview, notification text, or attachment request.
nonisolated struct PushDisplayMessage: Sendable {
    var title: String?
    var body: String?
    var type: String?
    var id: String?
    var locale: String?
    var icon: URL?
    var statusURL: String?
}

extension PushDisplayMessage: Decodable {
    private enum CodingKeys: String, CodingKey {
        case title, body, icon, url
        case type = "notification_type"
        case id = "notification_id"
        case locale = "preferred_locale"
        case statusURL = "status_url"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        title = try? values.decode(String.self, forKey: .title)
        body = try? values.decode(String.self, forKey: .body)
        type = try? values.decode(String.self, forKey: .type)
        id = (try? values.decode(String.self, forKey: .id))
            ?? (try? values.decode(Int64.self, forKey: .id)).map(String.init)
        locale = try? values.decode(String.self, forKey: .locale)
        icon = try? values.decode(URL.self, forKey: .icon)
        statusURL = (try? values.decode(String.self, forKey: .statusURL))
            ?? (try? values.decode(String.self, forKey: .url))
    }
}

/// Device-local presentation preferences for decrypted Mastodon Web Push notifications.
///
/// Banner structure is intentionally fixed to the server's localized title and body
/// (with the system app icon on the left). Users can optionally prepend a symbol per
/// notification type (separated by a middle dot) and toggle the sender avatar attachment.
/// All notification types default to no prefix symbol.
nonisolated struct PushNotificationLayout: Codable, Equatable, Sendable {
    struct Presentation: Equatable, Sendable {
        let title: String
        let body: String
        let avatarURL: URL?
        let subtitle: String

        init(title: String, body: String, avatarURL: URL?, subtitle: String = "") {
            self.title = title
            self.body = body
            self.avatarURL = avatarURL
            self.subtitle = subtitle
        }
    }

    enum AccountSubtitleMode: String, Codable, CaseIterable, Equatable, Sendable {
        case multiAccountOnly
        case always
        case off
    }

    static let appGroup = "group.com.somincola.moro.app"
    static let storageKey = "push.notification.layout.v1"
    static let prefixSeparator = " · "
    static var sharedDefaults: UserDefaults? { UserDefaults(suiteName: appGroup) }

    var showsAvatar = true
    var accountSubtitleMode: AccountSubtitleMode = .multiAccountOnly
    private var symbolsByType: [String: String] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey {
        case showsAvatar, accountSubtitleMode, symbolsByType
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)

        enum LegacyKeys: String, CodingKey {
            case enabled, subtitleSecond, bodySecond, favouriteSymbol, boostSymbol
        }
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let legacyEnabled = try legacy.decodeIfPresent(Bool.self, forKey: .enabled) ?? true

        if let explicitShowsAvatar = try values.decodeIfPresent(Bool.self, forKey: .showsAvatar) {
            showsAvatar = explicitShowsAvatar
        } else if legacy.contains(.bodySecond) || legacy.contains(.subtitleSecond) {
            let hadAvatar = (try? legacy.decodeIfPresent(String.self, forKey: .bodySecond)) == "icon"
                || (try? legacy.decodeIfPresent(String.self, forKey: .subtitleSecond)) == "icon"
            showsAvatar = legacyEnabled && hadAvatar
        } else {
            showsAvatar = true
        }

        accountSubtitleMode = (try? values.decodeIfPresent(AccountSubtitleMode.self, forKey: .accountSubtitleMode))
            ?? .multiAccountOnly

        if legacyEnabled {
            if let rawSymbols = try values.decodeIfPresent([String: String].self, forKey: .symbolsByType) {
                for (type, raw) in rawSymbols {
                    self[symbolFor: type] = raw
                }
            } else {
                if let value = try legacy.decodeIfPresent(String.self, forKey: .favouriteSymbol) {
                    self[symbolFor: "favourite"] = value
                }
                if let value = try legacy.decodeIfPresent(String.self, forKey: .boostSymbol) {
                    self[symbolFor: "reblog"] = value
                }
            }
        }
    }

    subscript(symbolFor type: String) -> String {
        get { symbolsByType[type].map(Self.symbol(from:)) ?? "" }
        set {
            let value = Self.symbol(from: newValue)
            symbolsByType[type] = value.isEmpty ? nil : value
        }
    }

    static func load(from defaults: UserDefaults? = sharedDefaults) -> Self {
        decode(defaults?.data(forKey: storageKey))
    }

    static func decode(_ data: Data?) -> Self {
        guard let data, let layout = try? JSONDecoder().decode(Self.self, from: data) else {
            return Self()
        }
        return layout
    }

    /// One visible grapheme, including emoji with a skin tone, variation selector or ZWJ.
    static func symbol(from input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first,
              first.unicodeScalars.contains(where: {
                  !CharacterSet.controlCharacters.contains($0) && !$0.properties.isDefaultIgnorableCodePoint
              })
        else { return "" }
        return String(first)
    }

    private func nonempty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    func resolvedSubtitle(accountHandle: String?, accountCount: Int) -> String {
        guard let handle = nonempty(accountHandle) else { return "" }
        switch accountSubtitleMode {
        case .multiAccountOnly:
            return accountCount > 1 ? handle : ""
        case .always:
            return handle
        case .off:
            return ""
        }
    }

    func render(
        _ message: PushDisplayMessage,
        fallbackTitle: String = "Moro",
        fallbackBody: String = "",
        accountHandle: String? = nil,
        accountCount: Int = 1
    ) -> Presentation {
        let serverTitle = nonempty(message.title)
        let symbol = message.type.map { self[symbolFor: $0] } ?? ""
        let rawTitle: String
        if !symbol.isEmpty, let serverTitle {
            rawTitle = "\(symbol)\(Self.prefixSeparator)\(serverTitle)"
        } else {
            rawTitle = serverTitle ?? fallbackTitle
        }
        let normalizedTitle = rawTitle.split(whereSeparator: \.isNewline).joined(separator: " ")

        // A follow with an empty bio has no body. The relay fallback is for an unrecognizable message.
        let body = nonempty(message.body) ?? (serverTitle == nil && message.type == nil ? fallbackBody : "")
        let avatarURL = showsAvatar ? message.icon : nil
        let subtitle = resolvedSubtitle(accountHandle: accountHandle, accountCount: accountCount)

        return Presentation(
            title: normalizedTitle,
            body: body,
            avatarURL: avatarURL,
            subtitle: subtitle
        )
    }
}
