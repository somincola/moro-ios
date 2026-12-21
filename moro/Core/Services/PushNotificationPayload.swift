import Foundation
import CoreFoundation

/// Only the routing fields cross from the system callback to the main actor.
/// The relay ciphertext and any credentials are never retained in the request.
struct PushNotificationPayload: Equatable, Sendable {
    let sessionID: String?
    let notificationID: String?
    let notificationType: String?
    let statusURL: URL?
    let isActionFailure: Bool
    nonisolated static let failureIdentifierPrefix = "moro.push.action.failed."

    nonisolated init(userInfo: [AnyHashable: Any], requestIdentifier: String? = nil) {
        // Never infer a local alert from untrusted remote userInfo.
        isActionFailure = requestIdentifier?.hasPrefix(Self.failureIdentifierPrefix) == true
        let rawSession = Self.text(userInfo["x"])
        sessionID = rawSession.flatMap { Self.text($0.removingPercentEncoding ?? $0) }
        notificationID = Self.identifier(userInfo["notification_id"])
        notificationType = Self.text(userInfo["notification_type"])?.lowercased()
        statusURL = Self.webURL(userInfo["status_url"]) ?? Self.webURL(userInfo["url"])
    }

    private nonisolated static func text(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private nonisolated static func identifier(_ value: Any?) -> String? {
        let string: String?
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            string = number.stringValue
        } else {
            string = text(value)
        }
        guard let string, string.count <= 256, !string.isEmpty,
            string.unicodeScalars.allSatisfy({
                CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_").contains($0)
            })
        else { return nil }
        return string
    }

    private nonisolated static func webURL(_ value: Any?) -> URL? {
        guard let string = text(value), let url = URL(string: string),
            ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
            let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
        else { return nil }
        return url
    }
    /// Sanitized routing fields suitable for attaching to a local failure fallback notification.
    nonisolated var fallbackUserInfo: [AnyHashable: Any] {
        var info: [AnyHashable: Any] = [:]
        if let sessionID { info["x"] = sessionID }
        if let notificationID { info["notification_id"] = notificationID }
        if let notificationType { info["notification_type"] = notificationType }
        if let statusURL { info["status_url"] = statusURL.absoluteString }
        return info
    }
}

struct PendingNotificationOpen: Identifiable, Equatable, Sendable {
    let id = UUID()
    let sessionID: String?
    let payload: PushNotificationPayload
    let opensReplyComposer: Bool

    init(
        sessionID: String?,
        payload: PushNotificationPayload,
        opensReplyComposer: Bool = false
    ) {
        self.sessionID = sessionID
        self.payload = payload
        self.opensReplyComposer = opensReplyComposer
    }
}
