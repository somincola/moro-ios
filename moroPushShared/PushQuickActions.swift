//
//  PushQuickActions.swift
//  moroPushShared
//
//  Shared configuration for system push notification long-press quick actions and
//  minimal stored-session summary decoding used by both the main app and the
//  Notification Service Extension. Never reads or stores OAuth credentials.
//

import Foundation

nonisolated enum PushQuickAction: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case favourite
    case boost
    case bookmark
    case reply

    var id: String { rawValue }

    var actionIdentifier: String {
        "moro.push.action.\(rawValue)"
    }

    init?(actionIdentifier: String) {
        guard let matched = Self.allCases.first(where: { $0.actionIdentifier == actionIdentifier }) else {
            return nil
        }
        self = matched
    }

    var systemImageName: String {
        switch self {
        case .favourite: return "heart"
        case .boost: return "arrow.2.squarepath"
        case .bookmark: return "bookmark"
        case .reply: return "arrowshape.turn.up.left"
        }
    }

    /// Reply brings the user into the composer under the receiving account instead of
    /// posting blindly from the lock screen without CW/visibility context.
    var opensAppInForeground: Bool {
        self == .reply
    }
}

/// Device-local configuration for interactive long-press actions on system push notifications.
/// Stored in the shared App Group `UserDefaults` so `moroNotificationService` can decide
/// whether to attach `categoryIdentifier` without waking the main app.
nonisolated struct PushQuickActionConfig: Codable, Equatable, Sendable {
    static let storageKey = "push.notification.quickActions.v1"
    static let categoryIdentifier = "moro.push.category.status"
    static let maxActions = 4
    /// Only notifications carrying someone else's actionable post receive quick actions.
    static let supportedNotificationTypes: Set<String> = ["mention", "status", "quote"]
    static let defaultOrder: [PushQuickAction] = [.favourite, .boost, .bookmark, .reply]

    static var sharedDefaults: UserDefaults? { PushNotificationLayout.sharedDefaults }

    var orderedActions: [PushQuickAction] = defaultOrder
    var enabledActions: Set<PushQuickAction> = [.favourite]
    var boostRequiresAuthentication: Bool = true

    init(
        orderedActions: [PushQuickAction] = defaultOrder,
        enabledActions: Set<PushQuickAction> = [.favourite],
        boostRequiresAuthentication: Bool = true
    ) {
        self.orderedActions = Self.normalizeOrder(orderedActions)
        self.enabledActions = enabledActions
        self.boostRequiresAuthentication = boostRequiresAuthentication
    }

    private enum CodingKeys: String, CodingKey {
        case orderedActions, enabledActions, boostRequiresAuthentication
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decodedOrder = (try? values.decodeIfPresent([PushQuickAction].self, forKey: .orderedActions))
            ?? Self.defaultOrder
        orderedActions = Self.normalizeOrder(decodedOrder)
        if let decodedEnabled = try? values.decodeIfPresent(Set<PushQuickAction>.self, forKey: .enabledActions) {
            enabledActions = decodedEnabled
        } else if let decodedArray = try? values.decodeIfPresent([PushQuickAction].self, forKey: .enabledActions) {
            enabledActions = Set(decodedArray)
        } else {
            enabledActions = [.favourite]
        }
        boostRequiresAuthentication = (try? values.decodeIfPresent(Bool.self, forKey: .boostRequiresAuthentication))
            ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.normalizeOrder(orderedActions), forKey: .orderedActions)
        // Encode deterministically in current order so diffs/tests remain stable.
        let orderedEnabled = Self.normalizeOrder(orderedActions).filter { enabledActions.contains($0) }
        try container.encode(orderedEnabled, forKey: .enabledActions)
        try container.encode(boostRequiresAuthentication, forKey: .boostRequiresAuthentication)
    }

    var activeOrderedActions: [PushQuickAction] {
        Array(Self.normalizeOrder(orderedActions).filter { enabledActions.contains($0) }.prefix(Self.maxActions))
    }

    var hasEnabledActions: Bool {
        !activeOrderedActions.isEmpty
    }

    func isEnabled(_ action: PushQuickAction) -> Bool {
        enabledActions.contains(action)
    }

    mutating func setEnabled(_ action: PushQuickAction, _ enabled: Bool) {
        if enabled {
            enabledActions.insert(action)
        } else {
            enabledActions.remove(action)
        }
    }

    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = Self.normalizeOrder(orderedActions)
        let moving = source.sorted().compactMap { $0 < list.count ? list[$0] : nil }
        for index in source.sorted(by: >) where index < list.count {
            list.remove(at: index)
        }
        let removedBeforeDestination = source.filter { $0 < destination }.count
        let clampedDestination = min(max(destination - removedBeforeDestination, 0), list.count)
        list.insert(contentsOf: moving, at: clampedDestination)
        orderedActions = list
    }

    func categoryIdentifier(for notificationType: String?) -> String? {
        guard hasEnabledActions,
              let type = notificationType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              Self.supportedNotificationTypes.contains(type)
        else {
            return nil
        }
        return Self.categoryIdentifier
    }

    static func load(from defaults: UserDefaults? = sharedDefaults) -> Self {
        decode(defaults?.data(forKey: storageKey))
    }

    static func decode(_ data: Data?) -> Self {
        guard let data, let decoded = try? JSONDecoder().decode(Self.self, from: data) else {
            return Self()
        }
        return decoded
    }

    func save(to defaults: UserDefaults? = sharedDefaults) {
        guard let defaults, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private static func normalizeOrder(_ input: [PushQuickAction]) -> [PushQuickAction] {
        var seen = Set<PushQuickAction>()
        var result: [PushQuickAction] = []
        for action in input where seen.insert(action).inserted {
            result.append(action)
        }
        for action in defaultOrder where seen.insert(action).inserted {
            result.append(action)
        }
        return result
    }
}

/// Minimal public identity decoded from App Group `stored_account_sessions` so the
/// Notification Service Extension can label multi-account notifications with their
/// receiving handle without accessing Keychain or full `Account` models.
/// `account` and `instanceURLString` stay optional for compatibility with minimal fixtures.
nonisolated struct PushStoredSessionSummary: Decodable, Equatable, Sendable {
    struct AccountSummary: Decodable, Equatable, Sendable {
        let username: String?
        let acct: String?
    }

    let id: String
    let account: AccountSummary?
    let instanceURLString: String?

    var fullHandle: String? {
        let host = instanceURLString
            .flatMap(URL.init(string:))?
            .host?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawAcct = account?.acct?.trimmingCharacters(in: .whitespacesAndNewlines), !rawAcct.isEmpty {
            if rawAcct.contains("@") {
                return "@\(rawAcct)"
            }
            if let host, !host.isEmpty {
                return "@\(rawAcct)@\(host)"
            }
            return "@\(rawAcct)"
        }
        if let rawUser = account?.username?.trimmingCharacters(in: .whitespacesAndNewlines), !rawUser.isEmpty {
            if let host, !host.isEmpty {
                return "@\(rawUser)@\(host)"
            }
            return "@\(rawUser)"
        }
        return nil
    }
}
