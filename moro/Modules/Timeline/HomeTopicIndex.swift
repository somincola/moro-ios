import Combine
import Foundation

/// A match on a public post is not evidence of why the server delivered it.
/// Keep this index local to the home timeline's signed-in session.
@MainActor
final class HomeTopicIndex: ObservableObject {
    nonisolated deinit {}

    @Published private(set) var followed = Set<String>()
    @Published private var followingByAuthor: [String: Bool] = [:]
    private let scope: String
    private let api: MastodonAPI
    private let relationships: RelationshipStore
    private var refreshID: UUID?
    private var changesDuringRefresh: [String: Bool] = [:]
    private var pendingAuthors = Set<String>()
    private var changes: AnyCancellable?
    private var authorChanges: AnyCancellable?
    private var listRefreshes: AnyCancellable?
    private(set) var needsRefresh = true
    private var revalidateAuthors = false

    init(scope: String, api: MastodonAPI, feed: FeedCoordinator, relationships: RelationshipStore) {
        self.scope = scope
        self.api = (api as? MastodonClient)?.sessionSnapshot() ?? api
        self.relationships = relationships
        authorChanges = relationships.followingChanges.sink { [weak self] event in
            guard let self, event.scope == scope,
                  self.followingByAuthor[event.relationship.id] != nil || self.pendingAuthors.contains(event.relationship.id)
            else { return }
            self.updateRelationship(event.relationship)
        }
        listRefreshes = feed.topicListRefreshes.sink { [weak self] owner in
            guard owner == scope else { return }
            // A management page may be incomplete. Fetch the full index before replacing it.
            Task { @MainActor [weak self] in await self?.refresh() }
        }
        changes = feed.topicChanges.sink { [weak self] change in
            guard let self, change.scope == scope else { return }
            let key = Self.key(change.name)
            if self.refreshID != nil { self.changesDuringRefresh[key] = change.following }
            if change.following { self.followed.insert(key) }
            else { self.followed.remove(key) }
        }
    }

    func refresh() async {
        guard !scope.isEmpty, scope != "no-active-session", scope == relationships.activeScope else { return }
        let token = UUID()
        needsRefresh = true
        refreshID = token
        changesDuringRefresh.removeAll()
        defer { if refreshID == token { refreshID = nil } }
        let model = FollowedTopicsViewModel(apiClient: api)
        var pages = 0
        repeat {
            guard pages < 100 else { return }
            pages += 1
            await model.load()
            guard !Task.isCancelled, token == refreshID, scope == relationships.activeScope else { return }
            guard model.error == nil else { return }
            if model.lastPageWasEmpty { break }
        } while model.nextMaxID != nil

        var names = Set(model.tags.filter { $0.following != false }.map { Self.key($0.name) })
        for (name, following) in changesDuringRefresh {
            if following { names.insert(name) } else { names.remove(name) }
        }
        // Publish once, even for a long list. Missing pages never imply a match.
        revalidateAuthors = !followed.isEmpty
        needsRefresh = false
        followed = names
    }

    func updateRelationship(_ relationship: Relationship) {
        guard scope == relationships.activeScope else { return }
        guard followingByAuthor[relationship.id] != relationship.following else { return }
        followingByAuthor[relationship.id] = relationship.following
    }

    /// Batch only the authors with actual matches. The client chunks large requests.
    func resolveAuthors(in statuses: [Status], currentAccountID: String?) async {
        guard !followed.isEmpty, scope == relationships.activeScope else { return }
        let candidates = Set(statuses.lazy.filter {
            !self.matchingTags(for: $0, currentAccountID: currentAccountID).isEmpty
        }.map(\.account.id))
        var known = followingByAuthor.filter { candidates.contains($0.key) }
        var missing = Set<String>()
        var versions = [String: UUID]()
        for id in candidates {
            if let cached = relationships.relationship(for: id, scope: scope) {
                known[id] = cached.following
                versions[id] = relationships.version(for: id, scope: scope)
            }
            if (revalidateAuthors || known[id] == nil) && !pendingAuthors.contains(id) {
                missing.insert(id)
            }
        }
        revalidateAuthors = false
        if followingByAuthor != known { followingByAuthor = known }
        guard !missing.isEmpty else { return }
        pendingAuthors.formUnion(missing)
        defer { pendingAuthors.subtract(missing) }
        guard let result = try? await api.fetchRelationships(accountIDs: missing.sorted()),
              !Task.isCancelled, scope == relationships.activeScope else { return }
        // A Follow/Unfollow action received during the request wins over its response.
        var updated = followingByAuthor
        for relationship in result where missing.contains(relationship.id) {
            let id = relationship.id
            guard relationships.version(for: id, scope: scope) == versions[id] else {
                updated[id] = relationships.relationship(for: id, scope: scope)?.following
                continue
            }
            updated[id] = relationship.following
            relationships.store(relationship, scope: scope)
        }
        if followingByAuthor != updated { followingByAuthor = updated }
    }

    func tags(for status: Status, currentAccountID: String?) -> [String] {
        guard scope == relationships.activeScope, followingByAuthor[status.account.id] == false else { return [] }
        return matchingTags(for: status, currentAccountID: currentAccountID)
    }

    private func matchingTags(for status: Status, currentAccountID: String?) -> [String] {
        guard let currentAccountID, !currentAccountID.isEmpty,
              !followed.isEmpty, status.visibility == "public", status.reblog == nil,
              status.inReplyToID == nil, status.inReplyToAccountID == nil,
              !status.account.id.isEmpty, status.account.id != currentAccountID,
              status.spoilerText?.isEmpty != false, !status.hasFilterWarning(in: .home),
              !status.shouldHideByFilter(in: .home), !status.hasFilterMediaBlur(in: .home),
              let tags = status.tags else { return [] }
        var seen = Set<String>()
        return tags.compactMap { tag in
            let name = Self.normalized(tag.name)
            let key = Self.key(name)
            guard !key.isEmpty, followed.contains(key), seen.insert(key).inserted else { return nil }
            return "#" + name
        }
    }

    private static func normalized(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "#" }))
    }

    private static func key(_ name: String) -> String {
        normalized(name).lowercased()
    }
}
