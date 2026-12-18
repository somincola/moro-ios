import Foundation

/// Builds and updates reply mention prefixes from data already loaded by the caller or detail page.
enum ComposeReplyRecipients {
    struct CanonicalRecipient: Equatable {
        let id: String
        let username: String
        let host: String?
        let rawAcct: String

        var canonicalKey: String {
            let lowerUser = username.lowercased()
            if let host, !host.isEmpty {
                return "\(lowerUser)@\(host.lowercased())"
            }
            return lowerUser
        }

        func mention(forTargetHost targetHost: String?) -> String {
            let normalizedTarget = CrossAccountPostInteractionService.normalizedHost(targetHost)
            let normalizedHost = CrossAccountPostInteractionService.normalizedHost(host)
            if let normalizedHost, !normalizedHost.isEmpty {
                if let normalizedTarget, normalizedTarget == normalizedHost {
                    return "@\(username)"
                }
                return "@\(username)@\(normalizedHost)"
            }
            let trimmed = rawAcct.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "@\(username)" }
            return trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
        }
    }

    private static func parseRecipient(
        id: String,
        acct: String,
        username: String,
        profileURLString: String?,
        sourceHost: String?
    ) -> CanonicalRecipient? {
        let trimmedAcct = acct.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        let parts = trimmedAcct.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: true)
        let resolvedUsername: String
        let resolvedHost: String?

        if parts.count == 2 {
            resolvedUsername = String(parts[0])
            resolvedHost = CrossAccountPostInteractionService.normalizedHost(String(parts[1]))
        } else {
            resolvedUsername = !trimmedAcct.isEmpty ? trimmedAcct : trimmedUser
            let urlHost = profileURLString.flatMap { CrossAccountPostInteractionService.normalizedHost($0) }
            resolvedHost = CrossAccountPostInteractionService.normalizedHost(sourceHost) ?? urlHost
        }

        guard !resolvedUsername.isEmpty else { return nil }
        return CanonicalRecipient(
            id: id,
            username: resolvedUsername,
            host: resolvedHost,
            rawAcct: trimmedAcct.isEmpty ? resolvedUsername : trimmedAcct
        )
    }

    @MainActor
    static func canonicalRecipients(
        for status: Status,
        sourceHost: String?,
        accountCache: AccountCache
    ) -> [CanonicalRecipient] {
        let target = status.displayStatus
        var available: [CanonicalRecipient] = []
        if let author = parseRecipient(
            id: target.account.id,
            acct: target.account.acct,
            username: target.account.username,
            profileURLString: target.account.url,
            sourceHost: sourceHost
        ) {
            available.append(author)
        }
        for mention in target.mentions ?? [] {
            if let parsed = parseRecipient(
                id: mention.id,
                acct: mention.acct,
                username: mention.username,
                profileURLString: mention.url.absoluteString,
                sourceHost: sourceHost
            ) {
                available.append(parsed)
            }
        }

        var ordered: [CanonicalRecipient] = []
        // Preserve the existing order: parent author, reply author, other participants.
        if target.inReplyToID != nil, let parentID = target.inReplyToAccountID {
            if let parent = available.first(where: { $0.id == parentID }) {
                ordered.append(parent)
            } else if let cached = accountCache.get(id: parentID),
                      let parsed = parseRecipient(
                          id: cached.id,
                          acct: cached.acct,
                          username: cached.username,
                          profileURLString: cached.url,
                          sourceHost: sourceHost
                      ) {
                ordered.append(parsed)
            }
        }
        ordered += available

        var seenKeys = Set<String>()
        var seenIDs = Set<String>()
        return ordered.filter { recipient in
            let insertedKey = seenKeys.insert(recipient.canonicalKey).inserted
            let insertedID = recipient.id.isEmpty ? true : seenIDs.insert(recipient.id).inserted
            return insertedKey && insertedID
        }
    }

    static func prefix(
        for recipients: [CanonicalRecipient],
        excludingUsername: String?,
        excludingHost: String?,
        excludingUserID: String?,
        targetHost: String?,
        sourceHost: String? = nil
    ) -> String {
        let normalizedExcludedUser = excludingUsername?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            .lowercased()
        let normalizedExcludedHost = CrossAccountPostInteractionService.normalizedHost(excludingHost)
        let normalizedSourceHost = CrossAccountPostInteractionService.normalizedHost(sourceHost)
        let normalizedTargetHost = CrossAccountPostInteractionService.normalizedHost(targetHost)
        let sameServerAsSource = normalizedSourceHost != nil
            && normalizedTargetHost != nil
            && normalizedSourceHost == normalizedTargetHost

        var seenMentions = Set<String>()
        let mentions = recipients.compactMap { recipient -> String? in
            if let normalizedExcludedUser, !normalizedExcludedUser.isEmpty,
               recipient.username.lowercased() == normalizedExcludedUser {
                if let normalizedExcludedHost, let recipientHost = recipient.host?.lowercased() {
                    if normalizedExcludedHost == recipientHost {
                        return nil
                    }
                } else if recipient.host == nil || normalizedExcludedHost == nil {
                    return nil
                }
            }
            if let excludingUserID, !excludingUserID.isEmpty,
               (sameServerAsSource || normalizedExcludedHost == nil),
               recipient.id == excludingUserID {
                return nil
            }
            let mention = recipient.mention(forTargetHost: targetHost)
            guard seenMentions.insert(mention.lowercased()).inserted else { return nil }
            return mention
        }
        return mentions.isEmpty ? "" : mentions.joined(separator: " ") + " "
    }

    /// Rewrites an unmodified auto-generated reply mention prefix when switching posting accounts,
    /// leaving any user-authored body text untouched. If the user already modified or removed the
    /// auto-generated prefix, returns the text unchanged.
    static func rewritingPrefix(
        in content: String,
        previousAutoPrefix: String,
        nextAutoPrefix: String
    ) -> (content: String, autoPrefix: String, didRewrite: Bool) {
        guard previousAutoPrefix != nextAutoPrefix else {
            return (content, previousAutoPrefix, false)
        }
        guard content.hasPrefix(previousAutoPrefix) else {
            return (content, previousAutoPrefix, false)
        }
        let suffix = String(content.dropFirst(previousAutoPrefix.count))
        return (nextAutoPrefix + suffix, nextAutoPrefix, true)
    }

    @MainActor
    static func text(for status: Status, currentUserID: String?, accountCache: AccountCache) -> String {
        let target = status.displayStatus
        let recipients = canonicalRecipients(for: target, sourceHost: nil, accountCache: accountCache)
        let mentions = recipients.compactMap { recipient -> String? in
            guard recipient.id != currentUserID else { return nil }
            let trimmed = recipient.rawAcct.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
        }
        return mentions.isEmpty ? "" : mentions.joined(separator: " ") + " "
    }
}
