//
//  PushQuickActionExecutor.swift
//  moro
//
//  Executes background quick actions (favourite, boost, bookmark) invoked from system
//  push notifications strictly under the receiving account (`userInfo["x"]`).
//  Designed for cold background wakes where SwiftUI scenes and `AppCoordinator.start()`
//  may not have run yet.
//

import Foundation
import UserNotifications

enum PushQuickActionFailure: Equatable, Sendable, Error {
    case missingSession
    case credentialsUnavailable
    case statusNotFound
    case cannotBoostPrivateOrDirect
    case timeout
    case networkOrServer
}

enum PushQuickActionOutcome: Equatable, Sendable {
    case succeeded(statusID: String, alreadyActed: Bool)
    case failed(PushQuickActionFailure)
}

@MainActor
struct PushQuickActionSession {
    let sessionID: String
    let accountHandle: String?
    let client: MastodonAPI
}

@MainActor
final class PushQuickActionExecutor {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    static let shared = PushQuickActionExecutor()

    /// Dedicated short-timeout ephemeral session keeping 2-hop lookups well inside
    /// iOS's ~30s background notification action execution budget.
    static func makeBackgroundURLSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }

    typealias SessionLoader = @MainActor (String) -> PushQuickActionSession?
    typealias StatusURLResolver = @MainActor (URL, MastodonAPI) async -> Status?
    typealias FailureNotifier = @MainActor (_ title: String, _ body: String, _ subtitle: String, _ payload: PushNotificationPayload) async -> Void
    typealias TimelineCacheFlusher = @MainActor () async -> Void

    private static let backgroundSession = makeBackgroundURLSession()

    private let loadSession: SessionLoader
    private let resolveStatusURL: StatusURLResolver
    private let activeFeedCoordinator: FeedCoordinator
    private let notificationSnapshots: NotificationSnapshotStore
    private let flushTimelineCache: TimelineCacheFlusher
    private let postFailureNotification: FailureNotifier
    private let deadline: Duration

    init(
        loadSession: SessionLoader? = nil,
        resolveStatusURL: StatusURLResolver? = nil,
        activeFeedCoordinator: FeedCoordinator? = nil,
        notificationSnapshots: NotificationSnapshotStore? = nil,
        flushTimelineCache: TimelineCacheFlusher? = nil,
        postFailureNotification: FailureNotifier? = nil,
        deadline: Duration = .seconds(20)
    ) {
        self.loadSession = loadSession ?? Self.defaultSessionLoader
        self.resolveStatusURL = resolveStatusURL ?? Self.defaultStatusURLResolver
        self.activeFeedCoordinator = activeFeedCoordinator ?? .shared
        self.notificationSnapshots = notificationSnapshots ?? .shared
        self.flushTimelineCache = flushTimelineCache ?? {
            await CacheManager.shared.timelineCache.flushPendingWrites()
        }
        self.postFailureNotification = postFailureNotification ?? Self.defaultFailureNotifier
        self.deadline = deadline
    }

    @discardableResult
    func execute(
        _ action: PushQuickAction,
        payload: PushNotificationPayload
    ) async -> PushQuickActionOutcome {
        guard !action.opensAppInForeground else {
            return .failed(.networkOrServer)
        }
        guard let sessionID = payload.sessionID, !sessionID.isEmpty else {
            await notifyFailure(.missingSession, action: action, accountHandle: nil, payload: payload)
            return .failed(.missingSession)
        }
        guard let resolvedSession = loadSession(sessionID) else {
            // Strictly abort — never fall back to or mutate the currently active account.
            await notifyFailure(.credentialsUnavailable, action: action, accountHandle: nil, payload: payload)
            return .failed(.credentialsUnavailable)
        }

        let outcome = await runWithDeadline(deadline) { [self] in
            await self.performAction(action, payload: payload, session: resolvedSession)
        }
        if case .failed(let failure) = outcome {
            await notifyFailure(
                failure,
                action: action,
                accountHandle: resolvedSession.accountHandle,
                payload: payload
            )
        }
        return outcome
    }

    private func performAction(
        _ action: PushQuickAction,
        payload: PushNotificationPayload,
        session: PushQuickActionSession
    ) async -> PushQuickActionOutcome {
        let targetResult = await resolveTargetStatus(for: payload, client: session.client)
        guard case .success(let target) = targetResult else {
            if case .failure(let failure) = targetResult {
                return .failed(failure)
            }
            return .failed(.statusNotFound)
        }

        // Forward-only idempotency: if the receiving account has already acted on this post,
        // treat as success without toggling off.
        switch action {
        case .favourite:
            if target.favourited {
                await syncInteraction(target, action: .favourite, sessionID: session.sessionID)
                return .succeeded(statusID: target.id, alreadyActed: true)
            }
        case .boost:
            if target.reblogged {
                await syncInteraction(target, action: .boost, sessionID: session.sessionID)
                return .succeeded(statusID: target.id, alreadyActed: true)
            }
            guard target.allowsReblogAction else {
                return .failed(.cannotBoostPrivateOrDirect)
            }
        case .bookmark:
            if target.bookmarked {
                await syncInteraction(target, action: .bookmark, sessionID: session.sessionID)
                return .succeeded(statusID: target.id, alreadyActed: true)
            }
        case .reply:
            return .failed(.networkOrServer)
        }

        do {
            try Task.checkCancellation()
            let response: Status
            switch action {
            case .favourite:
                response = try await session.client.favouriteStatus(id: target.id)
            case .boost:
                response = try await session.client.reblogStatus(id: target.id)
            case .bookmark:
                response = try await session.client.bookmarkStatus(id: target.id)
            case .reply:
                return .failed(.networkOrServer)
            }
            let updated = response.displayStatus
            await syncInteraction(updated, action: notificationPostAction(for: action), sessionID: session.sessionID)
            return .succeeded(statusID: updated.id, alreadyActed: false)
        } catch {
            return .failed(classify(error))
        }
    }

    private func resolveTargetStatus(
        for payload: PushNotificationPayload,
        client: MastodonAPI
    ) async -> Result<Status, PushQuickActionFailure> {
        var lastError: PushQuickActionFailure = .statusNotFound

        if let notificationID = payload.notificationID {
            do {
                try Task.checkCancellation()
                let notification = try await client.fetchNotification(id: notificationID)
                if notification.id == notificationID,
                   let target = NotificationDisplayItem(from: notification).effectiveStatusTarget?.displayStatus,
                   !target.id.isEmpty {
                    return .success(target)
                }
                lastError = .statusNotFound
            } catch {
                let classified = classify(error)
                if classified == .timeout || Task.isCancelled {
                    return .failure(.timeout)
                }
                lastError = classified
            }
        }

        if let statusURL = payload.statusURL, !Task.isCancelled {
            if let status = await resolveStatusURL(statusURL, client) {
                let display = status.displayStatus
                if !display.id.isEmpty {
                    return .success(display)
                }
            }
        }

        return .failure(Task.isCancelled ? .timeout : lastError)
    }

    private func syncInteraction(
        _ updated: Status,
        action: NotificationPostAction,
        sessionID: String
    ) async {
        let delta = NotificationInteractionUpdate(updated, action: action)
        if !sessionID.isEmpty && activeFeedCoordinator.currentSession == sessionID {
            activeFeedCoordinator.publishUpdate(.post(updated), interaction: delta)
            await notificationSnapshots.flushPendingWrites()
            await flushTimelineCache()
        } else {
            // Never broadcast a non-active (or uninitialized cold-wake) account's status
            // into `FeedCoordinator.shared`.
            _ = notificationSnapshots.applyInteraction(
                delta,
                for: notificationSnapshots.session(for: sessionID)
            )
            await notificationSnapshots.flushPendingWrites()
        }
    }

    private func notificationPostAction(for action: PushQuickAction) -> NotificationPostAction {
        switch action {
        case .favourite: return .favourite
        case .boost: return .boost
        case .bookmark: return .bookmark
        case .reply: return .reply
        }
    }

    private func classify(_ error: Error) -> PushQuickActionFailure {
        if error is CancellationError { return .timeout }
        if let urlError = error as? URLError, urlError.code == .timedOut || urlError.code == .cancelled {
            return .timeout
        }
        if let apiError = error as? APIError, case .http(let code, _) = apiError {
            if code == 404 || code == 410 { return .statusNotFound }
            if code == 401 || code == 403 { return .credentialsUnavailable }
        }
        return .networkOrServer
    }

    private func runWithDeadline(
        _ deadline: Duration,
        operation: @escaping @MainActor @Sendable () async -> PushQuickActionOutcome
    ) async -> PushQuickActionOutcome {
        await withTaskGroup(of: PushQuickActionOutcome.self) { group in
            group.addTask {
                await operation()
            }
            group.addTask {
                do {
                    try await Task.sleep(for: deadline)
                    return .failed(.timeout)
                } catch {
                    return .failed(.timeout)
                }
            }
            let result = await group.next() ?? .failed(.timeout)
            group.cancelAll()
            return result
        }
    }

    private func notifyFailure(
        _ failure: PushQuickActionFailure,
        action: PushQuickAction,
        accountHandle: String?,
        payload: PushNotificationPayload
    ) async {
        let actionName = action.localizedTitle
        let title: String
        if let accountHandle, !accountHandle.isEmpty {
            title = MoroL10n.PushQuickActions.failureTitleAsAccount(accountHandle, actionName)
        } else {
            title = MoroL10n.PushQuickActions.failureTitleGeneric(actionName)
        }
        let body: String
        switch failure {
        case .missingSession, .credentialsUnavailable:
            body = MoroL10n.PushQuickActions.failureCredentials
        case .statusNotFound:
            body = MoroL10n.PushQuickActions.failureNotFound
        case .cannotBoostPrivateOrDirect:
            body = MoroL10n.PushQuickActions.failureCannotBoost
        case .timeout:
            body = MoroL10n.PushQuickActions.failureTimeout
        case .networkOrServer:
            body = MoroL10n.PushQuickActions.failureGeneric
        }
        await postFailureNotification(title, body, accountHandle ?? "", payload)
    }

    private static func defaultSessionLoader(sessionID: String) -> PushQuickActionSession? {
        let store = AccountSessionStore(syncBootstrapOnInit: false)
        guard let payload = try? store.payload(forSessionID: sessionID),
              !payload.token.isEmpty else {
            return nil
        }
        let client = MastodonClient(
            baseURL: payload.instanceURL,
            session: backgroundSession,
            authInterceptor: .staticToken(payload.token)
        )
        let acct = payload.session.account.acct.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = payload.session.instanceHost
        let handle = acct.isEmpty ? nil : (acct.contains("@") ? "@\(acct)" : "@\(acct)@\(host)")
        return PushQuickActionSession(
            sessionID: sessionID,
            accountHandle: handle,
            client: client
        )
    }

    private static func defaultStatusURLResolver(url: URL, client: MastodonAPI) async -> Status? {
        guard case .statusLink = URLHandler.shared.parseMastodonURL(url),
              case .statusDetail(let status) = await URLHandler.shared.resolveStatusLink(url, apiClient: client)
        else {
            return nil
        }
        return status
    }

    private static func defaultFailureNotifier(
        title: String,
        body: String,
        subtitle: String,
        payload: PushNotificationPayload
    ) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        content.sound = .default
        content.userInfo = payload.fallbackUserInfo
        let request = UNNotificationRequest(
            identifier: "moro.push.action.failed.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }
}

extension PushQuickAction {
    var localizedTitle: String {
        switch self {
        case .favourite: return MoroL10n.StatusAction.favourite
        case .boost: return MoroL10n.StatusAction.boost
        case .bookmark: return MoroL10n.StatusAction.bookmark
        case .reply: return MoroL10n.StatusAction.reply
        }
    }

    var localizedSubtitle: String {
        switch self {
        case .favourite: return MoroL10n.PushQuickActions.subtitleFavourite
        case .boost: return MoroL10n.PushQuickActions.subtitleBoost
        case .bookmark: return MoroL10n.PushQuickActions.subtitleBookmark
        case .reply: return MoroL10n.PushQuickActions.subtitleReply
        }
    }
}

extension PushQuickActionConfig {
    var localizedSummary: String {
        let active = activeOrderedActions
        guard !active.isEmpty else { return MoroL10n.SettingsSwitch.off }
        return ListFormatter.localizedString(byJoining: active.map(\.localizedTitle))
    }
}
