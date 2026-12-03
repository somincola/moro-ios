//
//  ListsViewModel.swift
//  moro
//
//  ViewModel for lists management, ordering, and list timeline loading.
//

import Combine
import Foundation
import SwiftUI

@MainActor
final class ListsViewModel: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    enum LoadingState {
        case idle
        case loading
        case loaded
        case error(Error)
    }

    @Published private(set) var lists: [MastodonList] = []
    @Published private(set) var loadingState: LoadingState = .idle
    @Published var transientErrorMessage: String?
    @Published var editorError: String?
    @Published var isMutating: Bool = false

    private let apiClient: MastodonAPI
    private let defaults: UserDefaults
    private let accountKey: String
    private let orderKey: String?

    init(
        apiClient: MastodonAPI,
        accountKey: String = "",
        defaults: UserDefaults = .standard
    ) {
        self.apiClient = apiClient
        self.defaults = defaults
        self.accountKey = accountKey
        self.orderKey = accountKey.isEmpty ? nil : "list_order_v1.\(accountKey)"
    }

    func loadInitial() async {
        guard case .idle = loadingState else { return }
        loadingState = .loading
        await refresh()
    }

    func refresh() async {
        do {
            let fetched = try await apiClient.fetchLists()
            lists = applySavedOrder(to: fetched)
            syncSpotlightIndex()
            loadingState = .loaded
            transientErrorMessage = nil
        } catch {
            if lists.isEmpty {
                loadingState = .error(error)
            } else {
                loadingState = .loaded
            }
            transientErrorMessage = MoroL10n.ListsVM.loadFailed
        }
    }

    func createList(
        title: String,
        repliesPolicy: MastodonList.RepliesPolicy?,
        exclusive: Bool = false
    ) async -> MastodonList? {
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTitle.isEmpty, !isMutating else { return nil }

        editorError = nil
        isMutating = true
        defer { isMutating = false }

        do {
            let created = try await apiClient.createList(
                title: cleanedTitle,
                repliesPolicy: repliesPolicy,
                exclusive: exclusive
            )
            lists.append(created)
            persistCurrentOrder()
            syncSpotlightIndex()
            transientErrorMessage = nil
            return created
        } catch {
            editorError = MoroL10n.ListsVM.createFailed
            return nil
        }
    }

    func updateList(
        _ list: MastodonList,
        title: String,
        repliesPolicy: MastodonList.RepliesPolicy?,
        exclusive: Bool? = nil
    ) async -> Bool {
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTitle.isEmpty else { return false }
        guard !isMutating else { return false }

        editorError = nil
        isMutating = true
        defer { isMutating = false }

        do {
            let updated = try await apiClient.updateList(
                id: list.id,
                title: cleanedTitle,
                repliesPolicy: repliesPolicy,
                exclusive: exclusive
            )
            if let index = lists.firstIndex(where: { $0.id == list.id }) {
                lists[index] = updated
            } else {
                lists.append(updated)
                persistCurrentOrder()
            }
            syncSpotlightIndex()
            transientErrorMessage = nil
            return true
        } catch {
            editorError = MoroL10n.ListsVM.updateFailed
            return false
        }
    }

    @discardableResult
    func deleteList(_ list: MastodonList) async -> Bool {
        guard !isMutating else { return false }
        isMutating = true
        defer { isMutating = false }

        do {
            try await apiClient.deleteList(id: list.id)
            lists.removeAll { $0.id == list.id }
            if hasSavedOrder {
                persistCurrentOrder()
            }
            syncSpotlightIndex()
            transientErrorMessage = nil
            AppFeedbackCenter.shared.showSuccess(MoroL10n.ListsVM.deleted)
            return true
        } catch {
            transientErrorMessage = MoroL10n.ListsVM.deleteFailed
            AppFeedbackCenter.shared.showError(MoroL10n.ListsVM.deleteFailedShort)
            return false
        }
    }

    func moveLists(from source: IndexSet, to destination: Int) {
        lists.move(fromOffsets: source, toOffset: destination)
        persistCurrentOrder()
    }

    // MARK: - Order Persistence

    private func syncSpotlightIndex() {
        guard !accountKey.isEmpty, defaults == .standard else { return }
        MoroSpotlightIndexer.shared.indexLists(lists, accountKey: accountKey)
    }

    private var hasSavedOrder: Bool {
        guard let orderKey else { return false }
        return defaults.stringArray(forKey: orderKey) != nil
    }

    private func applySavedOrder(to fetched: [MastodonList]) -> [MastodonList] {
        guard let orderKey, let savedIDs = defaults.stringArray(forKey: orderKey), !savedIDs.isEmpty else {
            return fetched
        }
        let byID = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0) })
        var ordered: [MastodonList] = []
        var seen = Set<String>()

        for id in savedIDs {
            if let item = byID[id], seen.insert(id).inserted {
                ordered.append(item)
            }
        }
        for item in fetched where seen.insert(item.id).inserted {
            ordered.append(item)
        }

        let updatedIDs = ordered.map(\.id)
        if updatedIDs != savedIDs {
            defaults.set(updatedIDs, forKey: orderKey)
        }
        return ordered
    }

    private func persistCurrentOrder() {
        guard let orderKey else { return }
        defaults.set(lists.map(\.id), forKey: orderKey)
        if defaults === UserDefaults.standard {
            NotificationCenter.default.post(name: CloudSettingsSync.listOrderDidChangeNotification, object: nil)
        }
    }
}
