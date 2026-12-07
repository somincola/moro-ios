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

    func resolveStatus(_ remoteStatus: Status) async -> Status? {
        let key = remoteStatus.displayStatus.id
        if let cached = resolvedStatusesByRemoteID[key] {
            return cached
        }
        if let resolved = await RemoteStatusResolver.resolveStatus(remoteStatus, using: apiClient) {
            resolvedStatusesByRemoteID[key] = resolved
            return resolved
        }
        return nil
    }

    func resolveAccount(_ remoteAccount: Account) async -> Account? {
        if let cached = resolvedAccountsByRemoteID[remoteAccount.id] {
            return cached
        }
        if let resolved = await RemoteStatusResolver.resolveAccount(
            remoteAccount,
            remoteDomain: domain,
            using: apiClient
        ) {
            resolvedAccountsByRemoteID[remoteAccount.id] = resolved
            return resolved
        }
        return nil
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
