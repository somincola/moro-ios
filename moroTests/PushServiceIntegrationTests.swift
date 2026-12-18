import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import moro

@MainActor
struct PushServiceIntegrationTests {
    @Test func encryptedDeliveryReadsTheCurrentLayoutAndPreservesNavigation() throws {
        let suite = "push.service.fixture.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = NotificationService(layoutDefaults: defaults)
        let userInfo = try Self.envelope(for: [
            "title": "❤️ Alice favorited your post", "body": "Post excerpt", "notification_type": "favourite",
            "notification_id": 42, "preferred_locale": "en", "url": "https://social.example/@alice/1",
            "access_token": "fixture-only",
        ])
        let original = UNMutableNotificationContent()
        original.title = "Moro"
        defaults.set(Data(#"[{"id":"a"},{"id":"b"}]"#.utf8), forKey: "stored_account_sessions")
        original.userInfo = userInfo.merging(["x": "a"]) { _, new in new }
        let request = UNNotificationRequest(identifier: "push.fixture", content: original, trigger: nil)
        var delivered: [UNNotificationContent] = []
        service.didReceive(request) { delivered.append($0) }

        var layout = PushNotificationLayout()
        layout[symbolFor: "favourite"] = "⭐️"
        defaults.set(try JSONEncoder().encode(layout), forKey: PushNotificationLayout.storageKey)
        service.didReceive(request) { delivered.append($0) }
        service.serviceExtensionTimeWillExpire()

        #expect(delivered.map(\.title) == ["❤️ Alice favorited your post", "⭐️ · ❤️ Alice favorited your post"])
        #expect(delivered.map(\.subtitle) == ["", ""])
        let last = try #require(delivered.last)
        #expect(last.body == "Post excerpt")
        #expect(last.threadIdentifier == "a:favourite")
        #expect(last.categoryIdentifier.isEmpty)
        #expect(last.userInfo["notification_id"] as? String == "42")
        #expect(last.userInfo["status_url"] as? String == "https://social.example/@alice/1")
        #expect(last.userInfo["access_token"] == nil)
        defaults.set(Data(#"[{"id":"b"}]"#.utf8), forKey: "stored_account_sessions")
        defaults.set(["a": 1, "b": 3], forKey: "notification_unread_counts_by_session_v1")
        service.didReceive(request) { delivered.append($0) }
        let removed = try #require(delivered.last)
        #expect(removed.title == "Moro" && removed.body.isEmpty)
        #expect(removed.userInfo["notification_id"] == nil)
        #expect(removed.userInfo["x"] == nil)
        #expect(removed.badge == 3)
        #expect(defaults.dictionary(forKey: "notification_unread_counts_by_session_v1")?["a"] == nil)
    }

    @Test func multiAccountDeliveryAddsSubtitleIsolatesThreadsAndAttachesCategoryOnlyForActionableTypes() throws {
        let suite = "push.service.multi.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = NotificationService(layoutDefaults: defaults)

        let sessionsJSON = """
        [
          {"id":"sess-a","account":{"username":"alice","acct":"alice"},"instanceURLString":"https://alpha.example"},
          {"id":"sess-b","account":{"username":"bob","acct":"bob@beta.example"},"instanceURLString":"https://beta.example"}
        ]
        """
        defaults.set(Data(sessionsJSON.utf8), forKey: "stored_account_sessions")

        func deliver(sessionID: String, type: String) throws -> UNNotificationContent {
            let userInfo = try Self.envelope(for: [
                "title": "Charlie mentioned you",
                "body": "Hello",
                "notification_type": type,
                "notification_id": UUID().uuidString,
            ])
            let content = UNMutableNotificationContent()
            content.title = "Moro"
            content.userInfo = userInfo.merging(["x": sessionID]) { _, new in new }
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            var result: UNNotificationContent?
            service.didReceive(request) { result = $0 }
            return try #require(result)
        }

        // Default config: multiAccountOnly subtitle, Like enabled.
        let mentionA = try deliver(sessionID: "sess-a", type: "mention")
        #expect(mentionA.subtitle == "@alice@alpha.example")
        #expect(mentionA.threadIdentifier == "sess-a:mention")
        #expect(mentionA.categoryIdentifier == PushQuickActionConfig.categoryIdentifier)

        let mentionB = try deliver(sessionID: "sess-b", type: "mention")
        #expect(mentionB.subtitle == "@bob@beta.example")
        #expect(mentionB.threadIdentifier == "sess-b:mention")
        #expect(mentionB.categoryIdentifier == PushQuickActionConfig.categoryIdentifier)

        let statusB = try deliver(sessionID: "sess-b", type: "status")
        #expect(statusB.categoryIdentifier == PushQuickActionConfig.categoryIdentifier)

        let quoteB = try deliver(sessionID: "sess-b", type: "quote")
        #expect(quoteB.categoryIdentifier == PushQuickActionConfig.categoryIdentifier)

        // Non-actionable types must never receive quick actions.
        for nonActionable in ["follow", "follow_request", "favourite", "reblog", "admin.sign_up"] {
            let delivered = try deliver(sessionID: "sess-a", type: nonActionable)
            #expect(delivered.categoryIdentifier.isEmpty)
        }

        // Disabling all quick actions omits categoryIdentifier even for mentions.
        let disabledConfig = PushQuickActionConfig(enabledActions: [])
        disabledConfig.save(to: defaults)
        #expect(try deliver(sessionID: "sess-a", type: "mention").categoryIdentifier.isEmpty)

        // Turning subtitle off suppresses the receiving handle even with multiple accounts.
        var layout = PushNotificationLayout()
        layout.accountSubtitleMode = .off
        defaults.set(try JSONEncoder().encode(layout), forKey: PushNotificationLayout.storageKey)
        #expect(try deliver(sessionID: "sess-a", type: "mention").subtitle == "")
    }

    /// Build a sender-side RFC 8291 record for this simulator's receiver.
    static func envelope(for fields: [String: Any]) throws -> [String: Any] {
        let receiver = try WebPushKeyStore.privateKey().publicKey
        let sender = P256.KeyAgreement.PrivateKey()
        let shared = try sender.sharedSecretFromKeyAgreement(with: receiver)
        let info = Data("WebPush: info\0".utf8) + receiver.x963Representation + sender.publicKey.x963Representation
        let inputKey = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: try WebPushKeyStore.authSecret(),
                                                      sharedInfo: info, outputByteCount: 32)
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: inputKey, salt: salt,
                                         info: Data("Content-Encoding: aes128gcm\0".utf8), outputByteCount: 16)
        let nonceKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: inputKey, salt: salt,
                                              info: Data("Content-Encoding: nonce\0".utf8), outputByteCount: 12)
        let nonce = try AES.GCM.Nonce(data: nonceKey.withUnsafeBytes { Data($0) })
        let plaintext = try JSONSerialization.data(withJSONObject: fields) + Data([2])
        let encrypted = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        var record = salt + Data([0, 0, 16, 0, 65])
        record.append(sender.publicKey.x963Representation)
        record.append(encrypted.ciphertext)
        record.append(encrypted.tag)
        return ["p": record.base64URLEncodedString(), "e": "aes128gcm"]
    }
}
