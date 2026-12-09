import Foundation
import SDWebImage

nonisolated enum AvatarAnimationLimits {
    static let maximumFileBytes = BoundedAvatarDownload.maximumFileBytes
    static let maximumCanvasSide = 1024
    static let maximumFrames = 200
    static let maximumContexts = 8
    static let dataBudget = 4 * 1024 * 1024
    static let frameBudget = 4 * 1024 * 1024
    static let frameReservation = 512 * 1024
    static let frameBufferBytes: UInt = 300 * 1024
    static let warmCount = 2
    static let warmBudget = 2 * 1024 * 1024
    static let warmLifetime: TimeInterval = 2

    static func pixelSize(for points: CGFloat, scale: CGFloat) -> Int {
        let pixels = points * scale
        return pixels <= 96 ? 96 : pixels <= 128 ? 128 : 160
    }
}

/// Stores compressed originals only. Animated UIImage/provider objects never enter the
/// shared SDImageCache; their only owner outside a visible view is the bounded avatar pool.
actor AvatarAnimationDataStore {
    static let shared = AvatarAnimationDataStore()
    private let cache: SDImageCache
    private struct Request {
        let id: UUID
        let task: Task<Data, Error>
        var consumers: Set<UUID>
    }
    private var requests: [URL: Request] = [:]
    private var runningDownloads = 0
    private var downloadWaiters: [CheckedContinuation<Void, Never>] = []

    init(namespace: String = "timeline-animated-avatars") {
        let config = SDImageCacheConfig()
        config.shouldCacheImagesInMemory = false
        config.maxDiskSize = 64 * 1024 * 1024
        config.maxDiskAge = 7 * 24 * 60 * 60
        cache = SDImageCache(namespace: namespace, diskCacheDirectory: nil, config: config)
    }

    func data(for url: URL) async throws -> Data {
        try Task.checkCancellation()
        if url.isFileURL {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            guard (values.fileSize ?? .max) <= AvatarAnimationLimits.maximumFileBytes else {
                throw URLError(.dataLengthExceedsMaximum)
            }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        }
        if let data = cache.diskImageData(forKey: url.absoluteString),
           data.count <= AvatarAnimationLimits.maximumFileBytes { return data }
        let consumer = UUID()
        let request: Request
        if var existing = requests[url] {
            existing.consumers.insert(consumer)
            requests[url] = existing
            request = existing
        } else {
            request = Request(id: UUID(), task: Task { try await download(url) }, consumers: [consumer])
            requests[url] = request
        }
        return try await withTaskCancellationHandler {
            defer { release(url, requestID: request.id, consumer: consumer) }
            let data = try await request.task.value
            try Task.checkCancellation()
            return data
        } onCancel: {
            Task { await self.release(url, requestID: request.id, consumer: consumer) }
        }
    }

    private func release(_ url: URL, requestID: UUID, consumer: UUID) {
        guard var request = requests[url], request.id == requestID else { return }
        request.consumers.remove(consumer)
        if request.consumers.isEmpty {
            request.task.cancel()
            requests[url] = nil
        } else { requests[url] = request }
    }

    private func download(_ url: URL) async throws -> Data {
        if runningDownloads < 2 { runningDownloads += 1 }
        else { await withCheckedContinuation { downloadWaiters.append($0) } }
        defer {
            if downloadWaiters.isEmpty { runningDownloads -= 1 }
            else { downloadWaiters.removeFirst().resume() }
        }
        try Task.checkCancellation()
        let result = try await BoundedAvatarDownload.load(url)
        try Task.checkCancellation()
        if result.cacheable {
            cache.storeImageData(toDisk: result.data, forKey: url.absoluteString)
            await cache.deleteOldFiles()
        }
        return result.data
    }
}
