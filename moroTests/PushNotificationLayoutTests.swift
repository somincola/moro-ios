import Foundation
import Testing
import UIKit
import UserNotifications
@testable import moro

struct PushNotificationLayoutTests {
    private func message(_ json: String) throws -> PushDisplayMessage {
        try JSONDecoder().decode(PushDisplayMessage.self, from: Data(json.utf8))
    }

    @Test func defaultsKeepServerTitleAndBodyCleanWhileEnablingAvatar() throws {
        let payload = try message(#"{"notification_type":"favourite","notification_id":123,"title":"❤️ Alice a aimé votre message","body":"Texte","preferred_locale":"fr","icon":"https://social.example/alice.png","url":"https://social.example/@alice/1","access_token":"private-test-value"}"#)
        let layout = PushNotificationLayout()
        #expect(layout.showsAvatar)
        #expect(layout[symbolFor: "favourite"].isEmpty)
        #expect(layout[symbolFor: "reblog"].isEmpty)

        let output = layout.render(payload)
        #expect(output.title == "❤️ Alice a aimé votre message")
        #expect(output.body == "Texte")
        #expect(output.avatarURL?.lastPathComponent == "alice.png")
        #expect(payload.id == "123")
        #expect(payload.statusURL == "https://social.example/@alice/1")
    }

    @Test func localChoicesPersistAndRenderMiddleDotPrefixOnNextNotification() throws {
        let suite = "test.pushLayout.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }

        var layout = PushNotificationLayout.load(from: store)
        layout[symbolFor: "reblog"] = "🚀"
        layout.showsAvatar = false
        store.set(try JSONEncoder().encode(layout), forKey: PushNotificationLayout.storageKey)

        let payload = try message(#"{"notification_type":"reblog","notification_id":"018","preferred_locale":"de","title":"Name\nsagt","body":"Hallo","icon":"https://social.example/avatar.png"}"#)
        let output = PushNotificationLayout.load(from: store).render(payload)
        #expect(output.title == "🚀 · Name sagt")
        #expect(output.body == "Hallo")
        #expect(output.avatarURL == nil)

        store.set(Data("invalid".utf8), forKey: PushNotificationLayout.storageKey)
        #expect(PushNotificationLayout.load(from: store) == PushNotificationLayout())
    }

    @Test func missingOrMalformedFieldsNeverLeaveSeparatorsOrReplaceTheFallback() throws {
        let payload = try message(#"{"notification_type":"mention","notification_id":[],"title":"Original","preferred_locale":1,"icon":false,"body":"Body"}"#)
        var layout = PushNotificationLayout()
        let output = layout.render(payload)
        #expect(output.title == "Original")
        #expect(output.body == "Body")
        #expect(output.avatarURL == nil)

        layout[symbolFor: "favourite"] = "❤️"
        #expect(layout.render(try message(#"{"notification_type":"favourite"}"#), fallbackTitle: "Moro").title == "Moro")
        #expect(PushNotificationLayout.symbol(from: "  👩🏽‍🚀🎉") == "👩🏽‍🚀")
        #expect(PushNotificationLayout.symbol(from: " \n") == "")

        let noBio = PushDisplayMessage(title: "Alice followed you", body: "  ", type: "follow")
        #expect(layout.render(noBio, fallbackBody: "New notification").body == "")
        #expect(layout.render(.init(), fallbackBody: "New notification").body == "New notification")
    }

    @Test func avatarAndSymbolsWorkIndependentlyForEveryKnownKind() throws {
        var layout = PushNotificationLayout()
        let known = NotificationKind.pushSymbolKinds.map(\.rawValue)
        #expect(Set(known).count == known.count)
        #expect(Set(NotificationKind.supportedRawValues).isSubset(of: Set(known)))

        for kind in known {
            #expect(layout[symbolFor: kind].isEmpty)
            layout[symbolFor: kind] = "📌"
            let payload = PushDisplayMessage(title: "Original", type: kind, icon: URL(string: "https://example.org/avatar.png"))
            #expect(layout.render(payload).title == "📌 · Original")
            #expect(layout.render(payload).avatarURL == payload.icon)
            layout[symbolFor: kind] = ""
            #expect(layout.render(payload).title == "Original")
        }

        let example = PushDisplayMessage(title: "Original", type: "future_type", icon: URL(string: "https://example.org/a.png"))
        layout.showsAvatar = false
        #expect(layout.render(example).avatarURL == nil)
        #expect(layout.render(example).title == "Original")
    }

    @Test func oldPrototypePayloadsDecodeSafelyIntoSimplifiedLayout() {
        let previous = Data(#"{"bodySecond":"icon","favouriteSymbol":"","boostSymbol":"🚀","subtitleFirst":"type"}"#.utf8)
        let migrated = PushNotificationLayout.decode(previous)
        #expect(migrated.showsAvatar)
        #expect(migrated[symbolFor: "favourite"] == "")
        #expect(migrated[symbolFor: "reblog"] == "🚀")

        let disabledLegacy = Data(#"{"enabled":false,"showsAvatar":true,"symbolsByType":{"favourite":"❤️"}}"#.utf8)
        let decodedDisabled = PushNotificationLayout.decode(disabledLegacy)
        #expect(decodedDisabled.showsAvatar)
        #expect(decodedDisabled[symbolFor: "favourite"] == "")

        #expect(!PushNotificationLayout.decode(Data(#"{"bodySecond":"none"}"#.utf8)).showsAvatar)
    }

    @Test @MainActor func avatarIsAnImageAttachmentAndExpiryCanOnlyDeliverOnce() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let attachment = try #require(PushAvatarAttachment.makeAttachment(from: image))
        defer { try? FileManager.default.removeItem(at: attachment.url) }
        #expect(attachment.identifier == "actor-avatar")
        #expect(PushAvatarAttachment.makeAttachment(from: Data("not an image".utf8)) == nil)
        #expect(!PushAvatarAttachment.accepts(try #require(URL(string: "https://name:secret@example.org/icon"))))
        #expect(!PushAvatarAttachment.accepts(try #require(URL(string: "file:///tmp/avatar"))))

        let content = UNMutableNotificationContent()
        content.title = "Decrypted title"
        var delivered: [UNNotificationContent] = []
        let delivery = PushNotificationDelivery(fallback: content) { delivered.append($0) }
        delivery.finish(with: attachment)
        delivery.finish()
        #expect(delivered.count == 1)
        #expect(delivered.first?.attachments.first?.identifier == "actor-avatar")

        let fallback = PushNotificationDelivery(fallback: UNMutableNotificationContent()) { delivered.append($0) }
        fallback.deliver(content, avatarURL: nil)
        fallback.finish()
        #expect(delivered.map(\.title) == ["Decrypted title", "Decrypted title"])
    }

    @Test func remoteAvatarAndFailedDownloadBothDeliverThePreparedNotification() async throws {
        for path in ["image", "missing"] {
            let url = try #require(URL(string: "https://push-avatar.invalid/\(path)"))
            let content = UNMutableNotificationContent()
            content.title = "⭐️ · Alice"
            content.userInfo = ["notification_id": "123"]
            let (outputs, sender) = AsyncStream<[String]>.makeStream()
            let delivery = PushNotificationDelivery(fallback: UNMutableNotificationContent()) { result in
                let image = result.attachments.first
                sender.yield([result.title, result.userInfo["notification_id"] as? String ?? "", image?.identifier ?? ""])
                sender.finish()
                if let image { try? FileManager.default.removeItem(at: image.url) }
            }
            delivery.deliver(content, avatarURL: url) { source in
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [PushAvatarFixtureProtocol.self]
                return await PushAvatarAttachment.load(source, configuration: config)
            }
            var iterator = outputs.makeAsyncIterator()
            let output = await iterator.next()
            #expect(output == ["⭐️ · Alice", "123", path == "image" ? "actor-avatar" : ""])
        }
    }

    @Test func deadlineDuringDownloadReturnsTheLatestText() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (waiting, release) = AsyncStream<Void>.makeStream()
        let (outputs, sender) = AsyncStream<String>.makeStream()
        let delivery = PushNotificationDelivery(fallback: UNMutableNotificationContent()) { content in
            sender.yield(content.title)
            sender.finish()
        }
        let content = UNMutableNotificationContent()
        content.title = "Decrypted"
        delivery.deliver(content, avatarURL: URL(string: "https://push-avatar.invalid/slow")) { _ in
            signal.yield()
            signal.finish()
            for await _ in waiting { break }
            return nil
        }
        for await _ in started { break }
        delivery.finish()
        release.finish()
        var iterator = outputs.makeAsyncIterator()
        let title = await iterator.next()
        #expect(title == "Decrypted")
    }
}

nonisolated private final class PushAvatarFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "push-avatar.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let status = url.lastPathComponent == "image" ? 200 : 404
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if status == 200 {
            client?.urlProtocol(self, didLoad: Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==")!)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
