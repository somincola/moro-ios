//
//  NotificationUnreadStore.swift
//  moro
//
//  Owns unread notification state across APNs, streaming, server markers, and UI badges.
//

import Combine
import Foundation
import UserNotifications
import WidgetKit

@MainActor
final class NotificationUnreadStore: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    typealias BadgeSetter = @MainActor (Int) async -> Void

    static let shared = NotificationUnreadStore()

    @Published private(set) var activeUnreadCount = 0
    @Published private(set) var refreshVersion = 0
    @Published private(set) var pendingOpenRequest: PendingNotificationOpen?
    @Published private(set) var isNotificationListVisible = false

    private enum Keys {
        static let countsBySession = "notification_unread_counts_by_session_v1"
        static let recentIDsBySession = "notification_unread_recent_ids_by_session_v1"
    }

    private let userDefaults: UserDefaults
    private let badgeSetter: BadgeSetter
    private var streamCancellable: AnyCancellable?
    private var countsBySession: [String: Int]
    private(set) var activeSessionID: String?
    private var availableIDs: Set<String>?
    private var activeAPIClient: MastodonAPI?
    private var eventGenerationBySession: [String: Int] = [:]
    private var stateRevisionBySession: [String: Int] = [:]
    private var seenNotificationIDsBySession: [String: Set<String>] = [:]
    private var seenNotificationIDOrderBySession: [String: [String]] = [:]
    /// The read marker this launch last saved, per account; it only moves forward.
    private var markedNotificationIDBySession: [String: String] = [:]
    private var markerWriteInFlight: Set<String> = []
    private var pendingSeenMarkerBySession: [String: SeenMarkerRequest] = [:]

    private struct SeenMarkerRequest {
        let notificationID: String
        let remainingUnread: Int
        let startingGeneration: Int
        let isNewer: @MainActor (String, String) -> Bool?
    }

    init(
        userDefaults: UserDefaults = MoroSharedContainer.sharedUserDefaults(),
        streamEvents: AnyPublisher<StreamEvent, Never>? = nil,
        badgeSetter: @escaping BadgeSetter = { count in
            try? await UNUserNotificationCenter.current().setBadgeCount(count)
        }
    ) {
        self.userDefaults = userDefaults
        self.badgeSetter = badgeSetter
        self.countsBySession = Self.loadCounts(from: userDefaults)
        self.seenNotificationIDOrderBySession = Self.loadRecentIDs(from: userDefaults)
        self.seenNotificationIDsBySession = self.seenNotificationIDOrderBySession.mapValues(Set.init)

        let publisher = streamEvents ?? StreamWatcher.shared.events.eraseToAnyPublisher()
        streamCancellable = publisher.sink { [weak self] event in
            guard case .notification(let notification) = event else { return }
            Task { @MainActor [weak self] in
                self?.receiveStreamNotification(notification)
            }
        }

        Task { [weak self] in
            await self?.refreshAppIconBadge()
        }
    }

    func removeSession(_ id: String) {
        availableIDs?.remove(id)
        if activeSessionID == id {
            activeSessionID = nil
            activeAPIClient = nil
        }
        stateRevisionBySession[id, default: 0] &+= 1
        pendingSeenMarkerBySession[id] = nil
        countsBySession = Self.loadCounts(from: userDefaults)
        countsBySession[id] = nil
        seenNotificationIDOrderBySession = Self.loadRecentIDs(from: userDefaults)
        seenNotificationIDOrderBySession[id] = nil
        seenNotificationIDsBySession = seenNotificationIDOrderBySession.mapValues(Set.init)
        persistCounts()
        persistRecentIDs()
        publishActiveCount()
        Task {
            await refreshAppIconBadge()
            await removeDeliveredNotifications(for: id)
        }
    }

    func activate(
        sessionID: String?,
        availableSessionIDs: [String],
        apiClient: MastodonAPI
    ) async {
        let availableSessionIDs = Set(availableSessionIDs)
        availableIDs = availableSessionIDs
        activeSessionID = sessionID
        activeAPIClient = apiClient

        if !availableSessionIDs.isEmpty {
            countsBySession = countsBySession.filter { availableSessionIDs.contains($0.key) }
            seenNotificationIDOrderBySession = seenNotificationIDOrderBySession.filter {
                availableSessionIDs.contains($0.key)
            }
            seenNotificationIDsBySession = seenNotificationIDsBySession.filter {
                availableSessionIDs.contains($0.key)
            }
            persistCounts()
            persistRecentIDs()
        }

        publishActiveCount()
        await refreshAppIconBadge()
        await reconcileActiveCount()
    }

    func reconcileActiveCount() async {
        guard let sessionID = activeSessionID, let apiClient = activeAPIClient else { return }
        let startingGeneration = eventGenerationBySession[sessionID, default: 0]
        let startingRevision = stateRevisionBySession[sessionID, default: 0]

        do {
            let serverCount = try await authoritativeUnreadCount(apiClient: apiClient)
            let generationChanged = eventGenerationBySession[sessionID, default: 0] != startingGeneration
            let stateChanged = stateRevisionBySession[sessionID, default: 0] != startingRevision
            if stateChanged, !generationChanged {
                return
            }
            let resolvedCount = generationChanged
                ? max(serverCount, countsBySession[sessionID, default: 0])
                : serverCount
            setCount(resolvedCount, for: sessionID)
        } catch {
            // Keep the last server value plus any optimistic push/stream increments.
            AppLogger.error("[Notifications] unread reconciliation failed: \(error)")
        }
    }

    func setNotificationListVisible(_ isVisible: Bool) {
        guard isNotificationListVisible != isVisible else { return }
        isNotificationListVisible = isVisible
        if isVisible {
            refreshVersion &+= 1
        }
    }

    func receiveRemoteNotification(userInfo: [AnyHashable: Any]) async -> Bool {
        receiveRemoteNotification(PushNotificationPayload(userInfo: userInfo))
    }

    private func acceptsPush(for id: String) -> Bool {
        availableIDs?.contains(id) ?? AccountSessionStore.containsSession(id, in: userDefaults)
    }

    private func badgeSession(for payload: PushNotificationPayload) -> String? {
        // An empty, redacted fallback may open the inbox but belongs to no account.
        if let id = payload.sessionID { return id }
        return payload.notificationID != nil || payload.notificationType != nil || payload.statusURL != nil
            ? activeSessionID : nil
    }

    func receiveRemoteNotification(_ payload: PushNotificationPayload) -> Bool {
        if payload.isActionFailure { return true }
        let sessionID = badgeSession(for: payload)
        if let sessionID {
            guard acceptsPush(for: sessionID) else { return false }
            recordIncomingNotification(
                sessionID: sessionID,
                notificationID: payload.notificationID
            )
            if isNotificationListVisible, sessionID == activeSessionID {
                refreshVersion &+= 1
            }
        }

        return !(isNotificationListVisible && sessionID == activeSessionID)
    }

    func openInboxWithoutTarget() {
        pendingOpenRequest = PendingNotificationOpen(
            sessionID: nil, payload: PushNotificationPayload(userInfo: [:]))
    }

    func handleNotificationResponse(userInfo: [AnyHashable: Any]) async {
        handleNotificationResponse(PushNotificationPayload(userInfo: userInfo))
    }

    func handleNotificationResponse(
        _ payload: PushNotificationPayload,
        opensReplyComposer: Bool = false
    ) {
        if payload.isActionFailure {
            // Local feedback is route-only. Orphaned server IDs must never be resolved on another account.
            guard let owner = payload.sessionID, acceptsPush(for: owner) else {
                openInboxWithoutTarget()
                return
            }
            pendingOpenRequest = PendingNotificationOpen(sessionID: owner, payload: payload)
            return
        }
        let sessionID = payload.sessionID ?? activeSessionID
        if let sessionID = badgeSession(for: payload), acceptsPush(for: sessionID) {
            recordIncomingNotification(
                sessionID: sessionID,
                notificationID: payload.notificationID
            )
        }
        pendingOpenRequest = PendingNotificationOpen(
            sessionID: sessionID,
            payload: payload,
            opensReplyComposer: opensReplyComposer
        )
    }

    func consumePendingNotificationOpen(id: UUID) {
        guard pendingOpenRequest?.id == id else { return }
        pendingOpenRequest = nil
    }

    /// Marks everything up to `notificationID` read, leaving no unread notifications.
    func markActiveNotificationsRead(through notificationID: String) async {
        await markActiveNotificationsSeen(through: notificationID, remainingUnread: 0)
    }

    /// Moves the read marker to the newest notification the reader has actually seen.
    ///
    /// Downloaded or merged rows don't count; only rows that were on screen do. The marker only
    /// moves forward (`isNewer` orders two IDs, nil when it can't tell), and `remainingUnread`
    /// is how many loaded notifications are newer than the seen one, so they stay unread.
    /// While a write is in flight, later calls collapse into one follow-up write.
    func markActiveNotificationsSeen(
        through notificationID: String,
        remainingUnread: Int,
        isNewer: @escaping @MainActor (String, String) -> Bool? = { _, _ in nil }
    ) async {
        guard let sessionID = activeSessionID else { return }
        if let marked = markedNotificationIDBySession[sessionID],
            marked == notificationID || isNewer(notificationID, marked) == false
        {
            return
        }
        let request = SeenMarkerRequest(
            notificationID: notificationID,
            remainingUnread: remainingUnread,
            startingGeneration: eventGenerationBySession[sessionID, default: 0],
            isNewer: isNewer
        )
        guard !markerWriteInFlight.contains(sessionID) else {
            pendingSeenMarkerBySession[sessionID] = request
            return
        }
        markerWriteInFlight.insert(sessionID)
        defer { markerWriteInFlight.remove(sessionID) }

        var next: SeenMarkerRequest? = request
        while let current = next {
            next = nil
            await writeSeenMarker(current, sessionID: sessionID)
            guard let pending = pendingSeenMarkerBySession.removeValue(forKey: sessionID) else { break }
            if let marked = markedNotificationIDBySession[sessionID],
                pending.notificationID == marked || pending.isNewer(pending.notificationID, marked) == false
            {
                break
            }
            next = pending
        }
    }

    private func writeSeenMarker(_ request: SeenMarkerRequest, sessionID: String) async {
        guard let apiClient = activeAPIClient, activeSessionID == sessionID else { return }
        do {
            try await saveNotificationMarkerWithConflictRetry(
                notificationID: request.notificationID,
                apiClient: apiClient
            )
            markedNotificationIDBySession[sessionID] = request.notificationID
            // Notifications that arrived after the reader's view was measured are still unread.
            let newEvents = max(
                0,
                eventGenerationBySession[sessionID, default: 0] - request.startingGeneration
            )
            let remaining = max(0, request.remainingUnread) + newEvents
            setCount(remaining, for: sessionID)
            if remaining == 0 {
                await removeDeliveredNotifications(for: sessionID)
            }
        } catch {
            // Do not clear the badge until the server accepts the read marker.
            AppLogger.error("[Notifications] failed to save read marker: \(error)")
        }
    }

    func unreadCount(for sessionID: String) -> Int {
        countsBySession[sessionID, default: 0]
    }

    func recordIncomingNotification(sessionID: String, notificationID: String?) {
        guard availableIDs?.contains(sessionID) != false else { return }
        synchronizeSessionStateFromDefaults(sessionID: sessionID)
        if let notificationID, hasSeen(notificationID: notificationID, sessionID: sessionID) {
            publishActiveCount()
            Task { [weak self] in
                await self?.refreshAppIconBadge()
            }
            return
        }

        if let notificationID {
            remember(notificationID: notificationID, sessionID: sessionID)
        }
        eventGenerationBySession[sessionID, default: 0] &+= 1
        setCount(countsBySession[sessionID, default: 0] + 1, for: sessionID)
    }

    private func receiveStreamNotification(_ notification: NotificationItem) {
        guard let activeSessionID else { return }
        recordIncomingNotification(sessionID: activeSessionID, notificationID: notification.id)
        if isNotificationListVisible {
            refreshVersion &+= 1
        }
    }

    private func authoritativeUnreadCount(apiClient: MastodonAPI) async throws -> Int {
        do {
            return max(0, try await apiClient.fetchUnreadNotificationCount())
        } catch {
            if let apiError = error as? APIError,
                let statusCode = apiError.httpStatusCode,
                [404, 405, 422, 501].contains(statusCode)
            {
                return try await markerBasedUnreadCount(apiClient: apiClient)
            }
            throw error
        }
    }

    private func markerBasedUnreadCount(apiClient: MastodonAPI) async throws -> Int {
        let marker = try await apiClient.fetchMarkers(timelines: [.notifications])
        guard let lastReadID = marker.notifications?.lastReadId else { return 0 }

        let pageSize = 80
        let maximumCount = 1_000
        var maxID: String?
        var seenIDs = Set<String>()

        while seenIDs.count < maximumCount {
            let page = try await apiClient.fetchNotifications(
                maxID: maxID,
                sinceID: lastReadID,
                limit: pageSize
            )
            let previousCount = seenIDs.count
            page.forEach { seenIDs.insert($0.id) }

            guard page.count == pageSize,
                seenIDs.count > previousCount,
                let nextMaxID = page.last?.id,
                nextMaxID != maxID
            else {
                break
            }
            maxID = nextMaxID
        }

        return min(seenIDs.count, maximumCount)
    }

    private func saveNotificationMarkerWithConflictRetry(
        notificationID: String,
        apiClient: MastodonAPI
    ) async throws {
        do {
            _ = try await apiClient.saveMarker(home: nil, notifications: notificationID)
        } catch {
            if let apiError = error as? APIError, apiError.httpStatusCode == 409 {
                _ = try await apiClient.saveMarker(home: nil, notifications: notificationID)
            } else {
                throw error
            }
        }
    }

    private func setCount(_ count: Int, for sessionID: String) {
        guard availableIDs?.contains(sessionID) != false else { return }
        countsBySession[sessionID] = max(0, count)
        stateRevisionBySession[sessionID, default: 0] &+= 1
        persistCounts()
        publishActiveCount()
        Task { [weak self] in
            await self?.refreshAppIconBadge()
        }
    }

    private func publishActiveCount() {
        activeUnreadCount = activeSessionID.map { countsBySession[$0, default: 0] } ?? 0
    }

    func refreshAppIconBadge() async {
        let notificationTotal = countsBySession.values.reduce(0, +)
        await badgeSetter(notificationTotal)
    }

    private func persistCounts() {
        userDefaults.set(countsBySession, forKey: Keys.countsBySession)
        WidgetCenter.shared.reloadTimelines(ofKind: MoroWidgetKind.overview)
        WidgetCenter.shared.reloadTimelines(ofKind: MoroWidgetKind.quickActions)
        WidgetCenter.shared.reloadTimelines(ofKind: MoroWidgetKind.profileCard)
    }

    private func persistRecentIDs() {
        userDefaults.set(seenNotificationIDOrderBySession, forKey: Keys.recentIDsBySession)
    }

    private static func loadCounts(from userDefaults: UserDefaults) -> [String: Int] {
        guard let stored = userDefaults.dictionary(forKey: Keys.countsBySession) else { return [:] }
        return stored.reduce(into: [:]) { result, entry in
            if let number = entry.value as? NSNumber {
                result[entry.key] = max(0, number.intValue)
            }
        }
    }

    private static func loadRecentIDs(from userDefaults: UserDefaults) -> [String: [String]] {
        guard let stored = userDefaults.dictionary(forKey: Keys.recentIDsBySession) else { return [:] }
        return stored.reduce(into: [:]) { result, entry in
            if let ids = entry.value as? [String] {
                result[entry.key] = Array(ids.suffix(200))
            }
        }
    }

    private func synchronizeSessionStateFromDefaults(sessionID: String) {
        if let number = userDefaults.dictionary(forKey: Keys.countsBySession)?[sessionID] as? NSNumber {
            let persistedCount = max(0, number.intValue)
            if countsBySession[sessionID] != persistedCount {
                countsBySession[sessionID] = persistedCount
                stateRevisionBySession[sessionID, default: 0] &+= 1
            }
        }
        if let ids = userDefaults.dictionary(forKey: Keys.recentIDsBySession)?[sessionID] as? [String] {
            let recentIDs = Array(ids.suffix(200))
            seenNotificationIDOrderBySession[sessionID] = recentIDs
            seenNotificationIDsBySession[sessionID] = Set(recentIDs)
        }
    }

    private func hasSeen(notificationID: String, sessionID: String) -> Bool {
        seenNotificationIDsBySession[sessionID, default: []].contains(notificationID)
    }

    private func remember(notificationID: String, sessionID: String) {
        seenNotificationIDsBySession[sessionID, default: []].insert(notificationID)
        seenNotificationIDOrderBySession[sessionID, default: []].append(notificationID)

        let maximumRememberedIDs = 200
        if seenNotificationIDOrderBySession[sessionID, default: []].count > maximumRememberedIDs {
            let removedID = seenNotificationIDOrderBySession[sessionID]!.removeFirst()
            seenNotificationIDsBySession[sessionID]?.remove(removedID)
        }
        persistRecentIDs()
    }

    private func payloadSessionID(in userInfo: [AnyHashable: Any]) -> String? {
        guard let rawValue = userInfo["x"] as? String, !rawValue.isEmpty else { return nil }
        return rawValue.removingPercentEncoding ?? rawValue
    }

    private func removeDeliveredNotifications(for sessionID: String) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let identifiers = delivered.compactMap { notification -> String? in
            payloadSessionID(in: notification.request.content.userInfo) == sessionID
                ? notification.request.identifier
                : nil
        }
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}
