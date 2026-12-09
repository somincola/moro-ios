import Foundation
import ImageIO
import UniformTypeIdentifiers
import UserNotifications

/// The extension deadline and the avatar request may complete concurrently.
nonisolated final class PushNotificationDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var bestContent: UNNotificationContent
    private var handler: ((UNNotificationContent) -> Void)?
    private var avatarTask: Task<Void, Never>?

    init(fallback: UNNotificationContent, handler: @escaping (UNNotificationContent) -> Void) {
        bestContent = fallback
        self.handler = handler
    }

    func deliver(_ content: UNNotificationContent, avatarURL: URL?,
                 loadAvatar: @escaping @Sendable (URL) async -> UNNotificationAttachment? = { await PushAvatarAttachment.load($0) }) {
        let downloading = lock.withLock {
            guard handler != nil else { return false }
            bestContent = content
            guard let avatarURL, PushAvatarAttachment.accepts(avatarURL) else { return false }
            avatarTask = Task {
                let attachment = await loadAvatar(avatarURL)
                self.finish(with: attachment)
            }
            return true
        }
        if !downloading { finish() }
    }

    func finish(with attachment: UNNotificationAttachment? = nil) {
        lock.lock()
        guard let handler else {
            lock.unlock()
            if let attachment { try? FileManager.default.removeItem(at: attachment.url) }
            return
        }
        self.handler = nil
        let task = avatarTask
        avatarTask = nil
        let content = bestContent
        lock.unlock()

        task?.cancel()
        if let attachment, let copy = content.mutableCopy() as? UNMutableNotificationContent {
            copy.attachments = [attachment]
            handler(copy)
        } else {
            handler(content)
        }
    }
}

nonisolated enum PushAvatarAttachment {
    static func accepts(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty && url.user == nil && url.password == nil
    }

    static func load(_ url: URL, configuration: URLSessionConfiguration = .ephemeral) async -> UNNotificationAttachment? {
        guard accepts(url) else { return nil }
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        guard let result = try? await BoundedAvatarDownload.load(
            url, configuration: configuration, resourceTimeout: 5, allowsRedirect: accepts
        ), !Task.isCancelled else { return nil }
        return makeAttachment(from: result.data)
    }

    static func makeAttachment(from data: Data) -> UNNotificationAttachment? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceShouldCache: false,
        ]
        guard !data.isEmpty, data.count <= BoundedAvatarDownload.maximumFileBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true,
              let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = size[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(width),
              let height = size[kCGImagePropertyPixelHeight] as? Int, (1...8192).contains(height),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        guard let image = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(image, thumbnail, nil)
        guard CGImageDestinationFinalize(image),
              let attachment = try? UNNotificationAttachment(
                  identifier: "actor-avatar",
                  url: url,
                  options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.png.identifier]
              )
        else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return attachment
    }
}
