//
//  MoroSpotlightIndexer.swift
//  moro
//
//  CoreSpotlight global search indexing for cached Bookmarks, Lists, and Saved Remote Instances.
//

import CoreSpotlight
import Foundation
import MoroLocalization
import UniformTypeIdentifiers

nonisolated enum MoroSpotlightTarget: Equatable, Hashable, Sendable {
    case bookmark(accountKey: String, statusID: String)
    case list(accountKey: String, listID: String)
    case remoteInstance(domain: String)

    private static let prefix = "com.somincola.moro.spotlight."
    private static let bookmarkPrefix = prefix + "bookmark."
    private static let listPrefix = prefix + "list."
    private static let remotePrefix = prefix + "remote."

    var uniqueIdentifier: String {
        switch self {
        case .bookmark(let accountKey, let statusID):
            return Self.bookmarkPrefix + Self.encodeAccountKey(accountKey) + "." + statusID
        case .list(let accountKey, let listID):
            return Self.listPrefix + Self.encodeAccountKey(accountKey) + "." + listID
        case .remoteInstance(let domain):
            return Self.remotePrefix + domain.lowercased()
        }
    }

    init?(uniqueIdentifier: String) {
        if uniqueIdentifier.hasPrefix(Self.bookmarkPrefix) {
            let suffix = String(uniqueIdentifier.dropFirst(Self.bookmarkPrefix.count))
            guard let (accountKey, statusID) = Self.decodeAccountScopedSuffix(suffix) else { return nil }
            self = .bookmark(accountKey: accountKey, statusID: statusID)
            return
        }

        if uniqueIdentifier.hasPrefix(Self.listPrefix) {
            let suffix = String(uniqueIdentifier.dropFirst(Self.listPrefix.count))
            guard let (accountKey, listID) = Self.decodeAccountScopedSuffix(suffix) else { return nil }
            self = .list(accountKey: accountKey, listID: listID)
            return
        }

        if uniqueIdentifier.hasPrefix(Self.remotePrefix) {
            let rawDomain = String(uniqueIdentifier.dropFirst(Self.remotePrefix.count))
            guard let domain = MoroRemoteDomainNormalizer.normalize(rawDomain) else { return nil }
            self = .remoteInstance(domain: domain)
            return
        }

        return nil
    }

    static func bookmarksDomain(accountKey: String) -> String {
        prefix + "account." + encodeAccountKey(accountKey) + ".bookmarks"
    }

    static func listsDomain(accountKey: String) -> String {
        prefix + "account." + encodeAccountKey(accountKey) + ".lists"
    }

    static let remoteInstancesDomain = prefix + "remote"

    static func accountDomains(accountKey: String) -> [String] {
        [bookmarksDomain(accountKey: accountKey), listsDomain(accountKey: accountKey)]
    }

    private static func encodeAccountKey(_ value: String) -> String {
        Data(value.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decodeAccountKey(_ encoded: String) -> String? {
        guard !encoded.isEmpty else { return nil }
        var base64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64),
            let decoded = String(data: data, encoding: .utf8),
            !decoded.isEmpty
        else {
            return nil
        }
        return decoded
    }

    private static func decodeAccountScopedSuffix(_ suffix: String) -> (String, String)? {
        guard let dotIndex = suffix.firstIndex(of: ".") else { return nil }
        let encodedAccount = String(suffix[..<dotIndex])
        let itemID = String(suffix[suffix.index(after: dotIndex)...])
        guard !itemID.isEmpty,
            let accountKey = decodeAccountKey(encodedAccount)
        else {
            return nil
        }
        return (accountKey, itemID)
    }
}

protocol SpotlightIndexBackend: AnyObject {
    var isIndexingAvailable: Bool { get }
    func replaceDomain(_ domainIdentifier: String, with items: [CSSearchableItem]) async
    func deleteDomains(_ domainIdentifiers: [String]) async
    func deleteIdentifiers(_ identifiers: [String]) async
    func deleteAll() async
}

final class CoreSpotlightIndexBackend: SpotlightIndexBackend {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private let index: CSSearchableIndex

    init(index: CSSearchableIndex = .default()) {
        self.index = index
    }

    var isIndexingAvailable: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["UITEST_ISOLATED_DEFAULTS"] == "1" {
            return false
        }
        return CSSearchableIndex.isIndexingAvailable()
    }

    func replaceDomain(_ domainIdentifier: String, with items: [CSSearchableItem]) async {
        guard isIndexingAvailable else { return }
        do {
            try await index.deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
            guard !items.isEmpty else { return }
            try await index.indexSearchableItems(items)
        } catch {
            AppLogger.debug("[Spotlight] Failed to update domain \(domainIdentifier): \(error)")
        }
    }

    func deleteDomains(_ domainIdentifiers: [String]) async {
        guard isIndexingAvailable, !domainIdentifiers.isEmpty else { return }
        do {
            try await index.deleteSearchableItems(withDomainIdentifiers: domainIdentifiers)
        } catch {
            AppLogger.debug("[Spotlight] Failed to delete domains: \(error)")
        }
    }

    func deleteIdentifiers(_ identifiers: [String]) async {
        guard isIndexingAvailable, !identifiers.isEmpty else { return }
        do {
            try await index.deleteSearchableItems(withIdentifiers: identifiers)
        } catch {
            AppLogger.debug("[Spotlight] Failed to delete identifiers: \(error)")
        }
    }

    func deleteAll() async {
        guard isIndexingAvailable else { return }
        do {
            try await index.deleteAllSearchableItems()
        } catch {
            AppLogger.debug("[Spotlight] Failed to clear index: \(error)")
        }
    }
}

@MainActor
final class MoroSpotlightIndexer {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    static let shared = MoroSpotlightIndexer()
    static let maxIndexedBookmarks = 100

    private let backend: SpotlightIndexBackend

    init(backend: SpotlightIndexBackend? = nil) {
        self.backend = backend ?? CoreSpotlightIndexBackend()
    }

    func indexBookmarks(_ statuses: [Status], accountKey: String) {
        guard !accountKey.isEmpty, backend.isIndexingAvailable else { return }
        let items = Self.makeBookmarkItems(from: statuses, accountKey: accountKey)
        let domain = MoroSpotlightTarget.bookmarksDomain(accountKey: accountKey)
        Task { [backend] in
            await backend.replaceDomain(domain, with: items)
        }
    }

    func removeBookmark(statusID: String, accountKey: String) {
        guard !accountKey.isEmpty, !statusID.isEmpty, backend.isIndexingAvailable else { return }
        let identifier = MoroSpotlightTarget.bookmark(accountKey: accountKey, statusID: statusID).uniqueIdentifier
        Task { [backend] in
            await backend.deleteIdentifiers([identifier])
        }
    }

    func indexLists(_ lists: [MastodonList], accountKey: String) {
        guard !accountKey.isEmpty, backend.isIndexingAvailable else { return }
        let items = Self.makeListItems(from: lists, accountKey: accountKey)
        let domain = MoroSpotlightTarget.listsDomain(accountKey: accountKey)
        Task { [backend] in
            await backend.replaceDomain(domain, with: items)
        }
    }

    func indexRemoteInstances(_ domains: [String]) {
        guard backend.isIndexingAvailable else { return }
        let items = Self.makeRemoteInstanceItems(from: domains)
        Task { [backend] in
            await backend.replaceDomain(MoroSpotlightTarget.remoteInstancesDomain, with: items)
        }
    }

    func clearAccountIndex(accountKey: String) {
        guard !accountKey.isEmpty, backend.isIndexingAvailable else { return }
        let domains = MoroSpotlightTarget.accountDomains(accountKey: accountKey)
        Task { [backend] in
            await backend.deleteDomains(domains)
        }
    }

    func clearAll() {
        guard backend.isIndexingAvailable else { return }
        Task { [backend] in
            await backend.deleteAll()
        }
    }

    // MARK: - Searchable Item Builders

    static func makeBookmarkItems(from statuses: [Status], accountKey: String) -> [CSSearchableItem] {
        let domain = MoroSpotlightTarget.bookmarksDomain(accountKey: accountKey)
        return statuses.prefix(maxIndexedBookmarks).map { status in
            let targetStatus = status.displayStatus
            let attributeSet = CSSearchableItemAttributeSet(contentType: .text)

            let authorName = targetStatus.account.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let handle = targetStatus.account.acct.hasPrefix("@")
                ? targetStatus.account.acct
                : "@\(targetStatus.account.acct)"
            attributeSet.title = authorName.isEmpty ? handle : "\(authorName) (\(handle))"

            let bodyText = HTMLParser.stripHTML(targetStatus.content)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let spoiler = targetStatus.spoilerText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !spoiler.isEmpty && !bodyText.isEmpty {
                attributeSet.contentDescription = "\(spoiler) — \(bodyText)"
            } else if !bodyText.isEmpty {
                attributeSet.contentDescription = bodyText
            } else if !spoiler.isEmpty {
                attributeSet.contentDescription = spoiler
            } else {
                attributeSet.contentDescription = MoroL10n.Spotlight.bookmarkKind
            }

            attributeSet.contentCreationDate = targetStatus.createdAt
            var keywords = [
                MoroL10n.Spotlight.bookmarkKind,
                authorName,
                targetStatus.account.username,
                handle,
                "Moro",
                "Mastodon",
            ]
            if let tags = targetStatus.tags {
                keywords.append(contentsOf: tags.map(\.name))
            }
            attributeSet.keywords = keywords.filter { !$0.isEmpty }

            return CSSearchableItem(
                uniqueIdentifier: MoroSpotlightTarget.bookmark(
                    accountKey: accountKey,
                    statusID: targetStatus.id
                ).uniqueIdentifier,
                domainIdentifier: domain,
                attributeSet: attributeSet
            )
        }
    }

    static func makeListItems(from lists: [MastodonList], accountKey: String) -> [CSSearchableItem] {
        let domain = MoroSpotlightTarget.listsDomain(accountKey: accountKey)
        return lists.map { list in
            let attributeSet = CSSearchableItemAttributeSet(contentType: .item)
            attributeSet.title = list.title
            attributeSet.contentDescription = MoroL10n.Spotlight.listKind
            attributeSet.keywords = [list.title, MoroL10n.Spotlight.listKind, "Moro", "Mastodon"]

            return CSSearchableItem(
                uniqueIdentifier: MoroSpotlightTarget.list(
                    accountKey: accountKey,
                    listID: list.id
                ).uniqueIdentifier,
                domainIdentifier: domain,
                attributeSet: attributeSet
            )
        }
    }

    static func makeRemoteInstanceItems(from domains: [String]) -> [CSSearchableItem] {
        let normalizedDomains = domains.compactMap(MoroRemoteDomainNormalizer.normalize)
        var seen = Set<String>()
        return normalizedDomains.filter { seen.insert($0).inserted }.map { domain in
            let attributeSet = CSSearchableItemAttributeSet(contentType: .url)
            attributeSet.title = domain
            attributeSet.contentDescription = MoroL10n.Spotlight.remoteInstanceSubtitle
            attributeSet.keywords = [domain, MoroL10n.Spotlight.remoteInstanceKind, "Moro", "Mastodon"]

            return CSSearchableItem(
                uniqueIdentifier: MoroSpotlightTarget.remoteInstance(domain: domain).uniqueIdentifier,
                domainIdentifier: MoroSpotlightTarget.remoteInstancesDomain,
                attributeSet: attributeSet
            )
        }
    }
}
