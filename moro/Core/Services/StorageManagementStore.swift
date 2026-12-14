import Combine
import Foundation
import SDWebImage

@MainActor
final class StorageManagementStore: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    static let shared = StorageManagementStore()
    struct Usage {
        let images: Int64
        let timelines: Int64
        let responses: Int64
        var total: Int64 { images + timelines + responses }
    }
    @Published private(set) var usage: Usage?
    @Published private(set) var isClearing = false
    @Published private(set) var failed = false

    static func configureImageCache() {
        SDImageCache.shared.config.maxDiskSize = 256 * 1_024 * 1_024
        SDImageCache.shared.config.maxDiskAge = 7 * 86_400
        SDImageCache.shared.config.maxMemoryCost = memoryCacheCostLimit(
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory
        )
        SDImageCache.shared.config.maxMemoryCount = 240
        SDImageCache.shared.deleteOldFiles { }
        ImageCache.removeLegacyDiskCache()
    }

    /// Computes a bounded decoded-bitmap RAM cap for `SDImageCache` based on device memory.
    /// SDWebImage defaults `maxMemoryCost` to `0` (unlimited), which lets long media-heavy
    /// scroll sessions retain hundreds of megabytes until iOS sends a memory warning or Jetsam kills the app.
    nonisolated static func memoryCacheCostLimit(physicalMemoryBytes: UInt64) -> UInt {
        let gib: UInt64 = 1_024 * 1_024 * 1_024
        switch physicalMemoryBytes {
        case ..<(3 * gib):
            return 64 * 1_024 * 1_024
        case ..<(5 * gib):
            return 96 * 1_024 * 1_024
        default:
            return 128 * 1_024 * 1_024
        }
    }

    func refresh() async {
        let media: UInt = await withCheckedContinuation { continuation in
            SDImageCache.shared.calculateSize { _, size in continuation.resume(returning: size) }
        }
        let timelines = await CacheManager.shared.timelineCache.contentDiskSize()
        usage = Usage(images: Int64(media), timelines: timelines, responses: Int64(URLCache.shared.currentDiskUsage))
    }

    func clear() async {
        // NotificationReadingState is account reading data in Application Support,
        // like drafts and read markers. It is intentionally not included here or in usage.
        guard !isClearing else { return }
        isClearing = true
        failed = false
        NotificationCenter.default.post(name: .timelineContentWillClear, object: CacheManager.shared.timelineCache)
        CacheManager.shared.threadCache.invalidateAll()
        CacheManager.shared.accountCache.clear()
        SDWebImageManager.shared.cancelAll()
        SDImageCache.shared.clearMemory()
        await withCheckedContinuation { continuation in
            SDImageCache.shared.clearDisk { continuation.resume() }
        }
        do { try await CacheManager.shared.timelineCache.clearContentCache() } catch { failed = true }
        URLCache.shared.removeAllCachedResponses()
        await refresh()
        isClearing = false
    }

    static func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
