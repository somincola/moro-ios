import Foundation
import Testing
@testable import moro

@Suite(.serialized) @MainActor
struct ListOrderAndCreationTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "list-order-tests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    private func makeList(_ id: String, title: String) -> MastodonList {
        MastodonList(id: id, title: title, repliesPolicy: .list, exclusive: nil)
    }

    @Test func newlyCreatedListIsAppendedAtEndAndPersisted() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let api = MockMastodonAPI()
        let first = makeList("l1", title: "Alpha")
        let second = makeList("l2", title: "Beta")
        let created = makeList("l3", title: "Gamma")
        api.fetchListsHandler = { [first, second] }
        api.createListHandler = { _, _ in created }

        let model = ListsViewModel(apiClient: api, accountKey: "acct-a", defaults: defaults)
        await model.loadInitial()
        #expect(model.lists.map(\.id) == ["l1", "l2"])

        let result = await model.createList(title: "Gamma", repliesPolicy: .list)
        #expect(result?.id == "l3")
        #expect(model.lists.map(\.id) == ["l1", "l2", "l3"])
    }

    @Test func dragReorderPersistsAcrossReloadAppendsNewServerListsAndIsolatesAccounts() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let api = MockMastodonAPI()
        let l1 = makeList("l1", title: "Alpha")
        let l2 = makeList("l2", title: "Beta")
        let l3 = makeList("l3", title: "Gamma")
        let l4 = makeList("l4", title: "Delta")
        api.fetchListsHandler = { [l1, l2, l3] }

        let model = ListsViewModel(apiClient: api, accountKey: "acct-a", defaults: defaults)
        await model.loadInitial()

        // Move l3 (index 2) to the front (index 0).
        model.moveLists(from: IndexSet(integer: 2), to: 0)
        #expect(model.lists.map(\.id) == ["l3", "l1", "l2"])

        // Reloading with server order [l1, l2, l3, l4] preserves [l3, l1, l2] and appends l4 at end.
        api.fetchListsHandler = { [l1, l2, l3, l4] }
        let reloaded = ListsViewModel(apiClient: api, accountKey: "acct-a", defaults: defaults)
        await reloaded.loadInitial()
        #expect(reloaded.lists.map(\.id) == ["l3", "l1", "l2", "l4"])

        // Another account does not inherit acct-a's custom order.
        let otherAccount = ListsViewModel(apiClient: api, accountKey: "acct-b", defaults: defaults)
        await otherAccount.loadInitial()
        #expect(otherAccount.lists.map(\.id) == ["l1", "l2", "l3", "l4"])
    }

    @Test func deletingListPrunesSavedOrderAndPreservesRemainingOrder() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let api = MockMastodonAPI()
        let l1 = makeList("l1", title: "Alpha")
        let l2 = makeList("l2", title: "Beta")
        let l3 = makeList("l3", title: "Gamma")
        api.fetchListsHandler = { [l1, l2, l3] }
        api.deleteListHandler = { _ in }

        let model = ListsViewModel(apiClient: api, accountKey: "acct-a", defaults: defaults)
        await model.loadInitial()
        model.moveLists(from: IndexSet(integer: 2), to: 0)
        #expect(model.lists.map(\.id) == ["l3", "l1", "l2"])

        let deleted = await model.deleteList(l1)
        #expect(deleted)
        #expect(model.lists.map(\.id) == ["l3", "l2"])

        api.fetchListsHandler = { [l2, l3] }
        let reloaded = ListsViewModel(apiClient: api, accountKey: "acct-a", defaults: defaults)
        await reloaded.loadInitial()
        #expect(reloaded.lists.map(\.id) == ["l3", "l2"])
    }
}
