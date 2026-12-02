import CryptoKit
import Foundation

/// Account-scoped bounded, disposable copy of bookmarked statuses for offline viewing.
@MainActor
final class BookmarkLibraryStore {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private struct Snapshot: Codable {
        let statuses: [Status]
        let updatedAt: Date
    }

    static let capacity = 200
    private(set) var cachedStatuses: [Status] = []
    private(set) var updatedAt: Date?
    private let fileURL: URL

    init(accountKey: String, directory: URL? = nil) {
        let digest = SHA256.hash(data: Data(accountKey.utf8)).map { String(format: "%02x", $0) }.joined()
        let directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BookmarkLibrary", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("\(digest).json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: fileURL), let snapshot = try? decoder.decode(Snapshot.self, from: data) {
            cachedStatuses = Array(snapshot.statuses.prefix(Self.capacity))
            updatedAt = snapshot.updatedAt
        }
    }

    func cache(_ statuses: [Status], complete: Bool) {
        var seen = Set<String>()
        cachedStatuses = Array((complete ? statuses : statuses + cachedStatuses)
            .filter { seen.insert($0.id).inserted }.prefix(Self.capacity))
        updatedAt = Date()
        persist()
    }

    func remove(id: String) {
        cachedStatuses.removeAll { $0.id == id || $0.displayStatus.id == id }
        persist()
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(Snapshot(statuses: cachedStatuses, updatedAt: updatedAt ?? Date())) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
