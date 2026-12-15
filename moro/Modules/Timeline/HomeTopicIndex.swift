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

    init(scope: String, api: MastodonAPI, feed: FeedCoordinator, relationships: RelationshipStore) {
        self.scope = scope
        self.api = (api as? MastodonClient)?.sessionSnapshot() ?? api
        self.relationships = relationships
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
        refreshID = token
        changesDuringRefresh.removeAll()
        defer { if refreshID == token { refreshID = nil } }
        let model = FollowedTopicsViewModel(apiClient: api)
        repeat {
            await model.load()
            guard !Task.isCancelled, token == refreshID, scope == relationships.activeScope else { return }
            if model.error != nil { break }
        } while model.nextMaxID != nil

        var names = Set(model.tags.filter { $0.following != false }.map { Self.key($0.name) })
        for (name, following) in changesDuringRefresh {
            if following { names.insert(name) } else { names.remove(name) }
        }
        // Publish once, even for a long list. Missing pages never imply a match.
        followed = names
    }

    func updateRelationship(_ relationship: Relationship) {
        guard scope == relationships.activeScope else { return }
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
        for id in candidates where known[id] == nil && !pendingAuthors.contains(id) {
            if let cached = relationships.relationship(for: id, scope: scope) {
                known[id] = cached.following
            } else {
                missing.insert(id)
            }
        }
        if followingByAuthor != known { followingByAuthor = known }
        guard !missing.isEmpty else { return }
        pendingAuthors.formUnion(missing)
        defer { pendingAuthors.subtract(missing) }
        guard let result = try? await api.fetchRelationships(accountIDs: missing.sorted()),
              !Task.isCancelled, scope == relationships.activeScope else { return }
        // A Follow/Unfollow action received during the request wins over its response.
        var updated = followingByAuthor
        for relationship in result where missing.contains(relationship.id) && updated[relationship.id] == nil {
            updated[relationship.id] = relationship.following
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
            let name = tag.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Self.key(name)
            guard !key.isEmpty, followed.contains(key), seen.insert(key).inserted else { return nil }
            return "#" + name
        }
    }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
