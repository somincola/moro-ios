//
//  RemoteInstanceTimelineViewModel.swift
//  moro
//
//  ViewModel for browsing a remote Mastodon instance's public local timeline
//  (or trending public statuses when anonymous local timeline access is restricted)
//  and resolving cross-instance interactions onto the signed-in account's server.
//

import Combine
import Foundation

@MainActor
final class RemoteInstanceTimelineViewModel: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    enum LoadingState {
        case idle
        case loading
        case loadingMore
        case loaded
        case error(Error)
    }

    @Published var statuses: [Status] = []
    @Published var loadingState: LoadingState = .idle
    @Published private(set) var feedKind: RemoteTimelineFeedKind = .local
    @Published var loadMoreFailed = false
    @Published var refreshFailed = false

    let domain: String
    private let remoteClient: RemoteInstanceTimelineFetching
    private let apiClient: MastodonAPI
    private let pageSize = 20
    private var currentMaxID: String?
    private var currentOffset = 0
    private var hasMore = true
    private var resolvedStatusesByRemoteID: [String: Status] = [:]
    private var resolvedAccountsByRemoteID: [String: Account] = [:]
    private var inFlightStatusResolves: [String: Task<Status?, Never>] = [:]
    private var inFlightAccountResolves: [String: Task<Account?, Never>] = [:]

    init(
        domain: String,
        apiClient: MastodonAPI,
        remoteClient: RemoteInstanceTimelineFetching? = nil
    ) {
        self.domain = RemoteInstanceTimelineClient.normalizeDomain(domain) ?? domain
        self.apiClient = apiClient
        self.remoteClient = remoteClient ?? RemoteInstanceTimelineClient()
    }

    func loadInitial() async {
        switch loadingState {
        case .loading, .loadingMore, .loaded:
            return
        case .idle, .error:
            break
        }
        loadingState = .loading
        refreshFailed = false
        await fetchFirstPage()
    }

    func refresh() async {
        refreshFailed = false
        await fetchFirstPage()
    }

    func loadMore() async {
        guard hasMore, case .loaded = loadingState else { return }
        if feedKind == .local, currentMaxID == nil { return }

        loadingState = .loadingMore
        loadMoreFailed = false
        do {
            let page = try await remoteClient.fetchTimelinePage(
                domain: domain,
                preferredKind: feedKind,
                maxID: feedKind == .local ? currentMaxID : nil,
                offset: feedKind == .trendingFallback ? currentOffset : 0,
                limit: pageSize
            )
            feedKind = page.kind
            let existingIDs = Set(statuses.map(\.id))
            let unique = page.statuses.filter { !existingIDs.contains($0.id) }
            statuses.append(contentsOf: unique)
            currentMaxID = page.nextMaxID ?? currentMaxID
            currentOffset = page.nextOffset ?? (currentOffset + page.statuses.count)
            hasMore = page.statuses.count >= pageSize && !unique.isEmpty
            loadingState = .loaded
        } catch {
            loadingState = .loaded
            loadMoreFailed = true
        }
    }

    func cachedResolvedStatus(for remoteStatus: Status) -> Status? {
        resolvedStatusesByRemoteID[remoteStatus.displayStatus.id]
    }

    func cachedResolvedAccount(for remoteAccount: Account) -> Account? {
        resolvedAccountsByRemoteID[remoteAccount.id]
    }

    func resolveStatus(_ remoteStatus: Status) async -> Status? {
        let key = remoteStatus.displayStatus.id
        if let cached = resolvedStatusesByRemoteID[key] {
            return cached
        }
        if let existing = inFlightStatusResolves[key] {
            return await existing.value
        }
        let client = apiClient
        let task = Task<Status?, Never> {
            await RemoteStatusResolver.resolveStatus(remoteStatus, using: client)
        }
        inFlightStatusResolves[key] = task
        let resolved = await task.value
        if inFlightStatusResolves[key] == task {
            inFlightStatusResolves.removeValue(forKey: key)
        }
        if let resolved {
            resolvedStatusesByRemoteID[key] = resolved
        }
        return resolved
    }

    func resolveAccount(_ remoteAccount: Account) async -> Account? {
        let key = remoteAccount.id
        if let cached = resolvedAccountsByRemoteID[key] {
            return cached
        }
        if let existing = inFlightAccountResolves[key] {
            return await existing.value
        }
        let client = apiClient
        let remoteDomain = domain
        let task = Task<Account?, Never> {
            await RemoteStatusResolver.resolveAccount(
                remoteAccount,
                remoteDomain: remoteDomain,
                using: client
            )
        }
        inFlightAccountResolves[key] = task
        let resolved = await task.value
        if inFlightAccountResolves[key] == task {
            inFlightAccountResolves.removeValue(forKey: key)
        }
        if let resolved {
            resolvedAccountsByRemoteID[key] = resolved
        }
        return resolved
    }

    func applyUpdatedStatus(_ updated: Status, forRemoteStatusID remoteID: String) {
        resolvedStatusesByRemoteID[remoteID] = updated
        guard let index = statuses.firstIndex(where: { $0.id == remoteID || $0.displayStatus.id == remoteID }) else {
            return
        }
        let original = statuses[index]
        statuses[index] = original.updating(
            favouritesCount: updated.favouritesCount,
            reblogsCount: updated.reblogsCount,
            bookmarked: updated.bookmarked,
            favourited: updated.favourited,
            reblogged: updated.reblogged
        )
    }

    private func fetchFirstPage() async {
        do {
            let page = try await remoteClient.fetchTimelinePage(
                domain: domain,
                preferredKind: .local,
                maxID: nil,
                offset: 0,
                limit: pageSize
            )
            feedKind = page.kind
            statuses = page.statuses
            currentMaxID = page.nextMaxID
            currentOffset = page.nextOffset ?? page.statuses.count
            hasMore = page.statuses.count >= pageSize
            loadingState = .loaded
            refreshFailed = false
        } catch {
            if statuses.isEmpty {
                loadingState = .error(error)
            } else {
                loadingState = .loaded
                refreshFailed = true
            }
        }
    }
}
