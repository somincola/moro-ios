//
//  ServerCapabilityStore.swift
//  moro
//
//  Maintains inferred and runtime-observed `ServerCapabilityProfile` records per server key.
//

import Combine
import Foundation

@MainActor
final class ServerCapabilityStore: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    static let shared = ServerCapabilityStore()

    @Published private(set) var profilesByKey: [String: ServerCapabilityProfile] = [:]

    init() {}

    func profile(for cacheKey: String) -> ServerCapabilityProfile? {
        profilesByKey[Self.normalizeKey(cacheKey)]
    }

    @discardableResult
    func update(
        from instance: MastodonInstanceV2,
        cacheKey: String
    ) -> ServerCapabilityProfile {
        let key = Self.normalizeKey(cacheKey)
        var inferred = ServerCapabilityProfile.infer(
            domain: instance.domain ?? key,
            versionString: instance.version ?? "",
            translationEnabled: instance.configuration?.translation?.enabled
        )
        // Preserve runtime-discovered restrictions (e.g. closed public timelines or disabled v2 notifications).
        if let existing = profilesByKey[key], existing.rawVersion == inferred.rawVersion {
            inferred.supportsGroupedNotifications = inferred.supportsGroupedNotifications && existing.supportsGroupedNotifications
            inferred.supportsPublicLocalTimeline = inferred.supportsPublicLocalTimeline && existing.supportsPublicLocalTimeline
        }
        profilesByKey[key] = inferred
        return inferred
    }

    func recordGroupedNotificationsSupported(_ supported: Bool, for cacheKey: String) {
        let key = Self.normalizeKey(cacheKey)
        if var existing = profilesByKey[key] {
            existing.supportsGroupedNotifications = supported
            profilesByKey[key] = existing
        }
    }

    func recordPublicLocalTimelineSupported(_ supported: Bool, for cacheKey: String) {
        let key = Self.normalizeKey(cacheKey)
        if var existing = profilesByKey[key] {
            existing.supportsPublicLocalTimeline = supported
            profilesByKey[key] = existing
        } else {
            var baseline = ServerCapabilityProfile.infer(domain: key, versionString: "")
            baseline.supportsPublicLocalTimeline = supported
            profilesByKey[key] = baseline
        }
    }

    func clear(for cacheKey: String) {
        profilesByKey.removeValue(forKey: Self.normalizeKey(cacheKey))
    }

    private static func normalizeKey(_ rawKey: String) -> String {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let url = URL(string: trimmed), let host = url.host?.lowercased(), !host.isEmpty {
            return host
        }
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
