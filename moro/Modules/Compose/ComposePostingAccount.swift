//
//  ComposePostingAccount.swift
//  moro
//
//  Models and isolated client resolution for per-post account switching in the composer.
//

import Foundation

/// A signed-in account selectable as the temporary author of a single compose session.
struct ComposePostingAccount: Identifiable, Equatable {
    let sessionID: String
    var account: Account
    let instanceHost: String
    let instanceURL: URL?

    var id: String { sessionID }

    /// Instance-local status IDs must not cross ports on a shared host.
    var normalizedInstanceHost: String? {
        CrossAccountPostInteractionService.normalizedHost(instanceURL?.absoluteString ?? instanceHost)
    }

    var fullHandle: String {
        let acct = account.acct
        if acct.contains("@") {
            return "@\(acct)"
        }
        return instanceHost.isEmpty ? "@\(acct)" : "@\(acct)@\(instanceHost)"
    }

    var shortHandle: String {
        "@\(account.username)"
    }

    var displayTitle: String {
        let formatted = account.displayNameFormatted.trimmingCharacters(in: .whitespacesAndNewlines)
        return formatted.isEmpty ? account.username : formatted
    }

    init(session: StoredAccountSession) {
        self.sessionID = session.id
        self.account = session.account
        self.instanceHost = session.instanceHost
        self.instanceURL = session.instanceURL
    }

    init(sessionID: String, account: Account, instanceHost: String, instanceURL: URL? = nil) {
        self.sessionID = sessionID
        self.account = account
        self.instanceHost = instanceHost
        self.instanceURL = instanceURL
    }
}

/// Result of attempting to switch the composer's temporary posting account.
enum ComposeAccountSwitchOutcome: Equatable {
    case unchanged
    case switched(ComposePostingAccount)
    /// The composer currently holds server-only attachments (e.g. from a saved draft)
    /// that lack local bytes and cannot be re-uploaded to another account.
    case requiresRemovingRemoteDraftMedia(targetSessionID: String, count: Int)
    case unavailable
}

/// Dependency bundle for temporary per-post account switching without altering global app state.
@MainActor
struct ComposeAccountSwitching {
    let accounts: [ComposePostingAccount]
    let globalSessionID: String?
    /// Builds an isolated `MastodonAPI` bound to `sessionID` without mutating global `AppState`
    /// or `AccountSessionStore.activeSessionID`.
    let makeClient: (String) -> MastodonAPI?
    /// Persists refreshed `Account` metadata back to the stored session when available.
    let onAccountMetadataRefreshed: ((String, Account) -> Void)?

    static let disabled = ComposeAccountSwitching(
        accounts: [],
        globalSessionID: nil,
        makeClient: { _ in nil },
        onAccountMetadataRefreshed: nil
    )

    static func orderedAccounts(
        from sessions: [StoredAccountSession],
        activeSessionID: String?
    ) -> [ComposePostingAccount] {
        let active = sessions.first { $0.id == activeSessionID }
        let others = sessions
            .filter { $0.id != activeSessionID }
            .sorted { $0.lastUsedAt > $1.lastUsedAt }
        let ordered = (active.map { [$0] } ?? []) + others
        return ordered.map(ComposePostingAccount.init(session:))
    }

    /// Creates a live switching bundle from already-loaded sessions. Avoids eager Keychain or
    /// `AccountSessionStore` initialization during SwiftUI view construction; credentials are
    /// read lazily only when the user actually selects another account.
    static func live(
        sessions: [StoredAccountSession],
        activeSessionID: String?,
        keychain: KeychainService = KeychainService()
    ) -> ComposeAccountSwitching {
        let accounts = orderedAccounts(from: sessions, activeSessionID: activeSessionID)
        let sessionsByID = Dictionary(
            sessions.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return ComposeAccountSwitching(
            accounts: accounts,
            globalSessionID: activeSessionID,
            makeClient: { sessionID in
                guard let session = sessionsByID[sessionID],
                      let instanceURL = session.instanceURL,
                      let token = try? keychain.get(forKey: session.tokenStorageKey),
                      !token.isEmpty else {
                    return nil
                }
                return MastodonClient(
                    baseURL: instanceURL,
                    authInterceptor: .staticToken(token)
                )
            },
            onAccountMetadataRefreshed: { sessionID, refreshedAccount in
                AccountSessionStore(keychain: keychain, syncBootstrapOnInit: false)
                    .updateAccount(refreshedAccount, forSessionID: sessionID)
            }
        )
    }
}
