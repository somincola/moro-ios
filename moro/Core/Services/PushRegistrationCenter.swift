//
//  PushRegistrationCenter.swift
//  moro
//
//  Manages APNs authorization and device token lifecycle.
//

import Foundation
import UIKit
import UserNotifications
import Combine

@MainActor
final class PushRegistrationCenter: NSObject, ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    static let shared = PushRegistrationCenter()

    /// Whether the app currently ships a usable APNs push capability.
    ///
    /// `true` now that the `aps-environment` entitlement is present
    /// (`development` in `moro.entitlements`, `production` in
    /// `moroRelease.entitlements`) and the App ID `com.somincola.moro` is
    /// registered on the developer portal with Push Notifications enabled.
    ///
    /// This gates two things: the push section in `NotificationSettingsView` and
    /// `registerForRemoteNotifications()` below. If signing ever ships without the
    /// entitlement again (so `registerForRemoteNotifications()` would fail with
    /// `no valid 'aps-environment' entitlement string found`), flip this back to
    /// `false` and remove the entitlement together.
    static let isPushCapabilityEnabled = true

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var deviceTokenHex: String?
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var isRegisteringRemoteNotifications: Bool = false
    @Published private(set) var lastTokenUpdatedAt: Date?

    private let userDefaults = UserDefaults.standard
    private let tokenStorageKey = "push_device_token_hex"
    private let tokenUpdatedAtKey = "push_device_token_updated_at"
    private let notificationStore: NotificationUnreadStore
    private let quickActionExecutor: PushQuickActionExecutor
    private let categoryRegistrar: @MainActor (Set<UNNotificationCategory>) -> Void
    private var localeObserver: AnyCancellable?

    override init() {
        notificationStore = .shared
        quickActionExecutor = .shared
        categoryRegistrar = { UNUserNotificationCenter.current().setNotificationCategories($0) }
        super.init()
        deviceTokenHex = userDefaults.string(forKey: tokenStorageKey)
        lastTokenUpdatedAt = userDefaults.object(forKey: tokenUpdatedAtKey) as? Date
    }

    init(
        notificationStore: NotificationUnreadStore,
        quickActionExecutor: PushQuickActionExecutor? = nil,
        categoryRegistrar: (@MainActor (Set<UNNotificationCategory>) -> Void)? = nil
    ) {
        self.notificationStore = notificationStore
        self.quickActionExecutor = quickActionExecutor ?? .shared
        self.categoryRegistrar = categoryRegistrar ?? { UNUserNotificationCenter.current().setNotificationCategories($0) }
        super.init()
    }

    func configure() {
        UNUserNotificationCenter.current().delegate = self
        refreshNotificationCategories()
        if localeObserver == nil {
            localeObserver = NotificationCenter.default
                .publisher(for: NSLocale.currentLocaleDidChangeNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.refreshNotificationCategories()
                }
        }
        Task { await refreshAuthorizationStatus() }
    }

    func refreshNotificationCategories(config: PushQuickActionConfig? = nil) {
        let resolved = config ?? PushQuickActionConfig.load()
        categoryRegistrar(Self.makeNotificationCategories(for: resolved))
    }

    static func makeNotificationCategories(
        for config: PushQuickActionConfig
    ) -> Set<UNNotificationCategory> {
        let actions: [UNNotificationAction] = config.activeOrderedActions.map { action in
            var options: UNNotificationActionOptions = []
            if action.opensAppInForeground {
                options.insert(.foreground)
            } else if action == .boost, config.boostRequiresAuthentication {
                options.insert(.authenticationRequired)
            }
            return UNNotificationAction(
                identifier: action.actionIdentifier,
                title: action.localizedTitle,
                options: options,
                icon: UNNotificationActionIcon(systemImageName: action.systemImageName)
            )
        }
        guard !actions.isEmpty else { return [] }
        let category = UNNotificationCategory(
            identifier: PushQuickActionConfig.categoryIdentifier,
            actions: actions,
            intentIdentifiers: [],
            options: []
        )
        return [category]
    }

    func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    func requestAuthorizationAndRegister() async {
        lastErrorMessage = nil
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge, .sound])
            await refreshAuthorizationStatus()
            guard granted else {
                lastErrorMessage = MoroL10n.Push.permissionDenied
                return
            }
            registerForRemoteNotifications()
        } catch {
            lastErrorMessage = MoroL10n.Push.permissionFailed
        }
    }

    func registerForRemoteNotifications() {
        // Backstop: never hit APNs while the capability is off (no entitlement),
        // even if some path other than the (hidden) settings button calls this.
        guard Self.isPushCapabilityEnabled else { return }
        isRegisteringRemoteNotifications = true
        UIApplication.shared.registerForRemoteNotifications()
    }

    func handleDidRegisterForRemoteNotifications(deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02.2hhx", $0) }.joined()
        isRegisteringRemoteNotifications = false
        lastErrorMessage = nil

        deviceTokenHex = token
        lastTokenUpdatedAt = Date()

        userDefaults.set(token, forKey: tokenStorageKey)
        userDefaults.set(lastTokenUpdatedAt, forKey: tokenUpdatedAtKey)
    }

    func handleDidFailToRegisterForRemoteNotifications(error: Error) {
        isRegisteringRemoteNotifications = false
        lastErrorMessage = error.localizedDescription
        AppFeedbackCenter.shared.showError(MoroL10n.Push.registrationFailed)
    }

    // MARK: - Relay endpoint

    /// Base URL of the self-hosted Web Push → APNs relay (moro-push-relay).
    static let relayBaseURL = "https://push.somincola.org"

    /// The Web Push endpoint handed to the Mastodon instance: the relay wraps
    /// the still-encrypted payload into an APNs push for this device. Debug
    /// builds are signed with the development aps-environment, so they must
    /// route through APNs' development gateway.
    ///
    /// `sessionKey` is carried as an opaque path suffix the relay echoes back
    /// in the notification (`x`), so a tap can later route to the right account.
    static func relayEndpointURL(deviceTokenHex: String, sessionKey: String?) -> String {
        #if DEBUG
            let environment = "development"
        #else
            let environment = "production"
        #endif
        var url = "\(relayBaseURL)/relay-to/\(environment)/\(deviceTokenHex)"
        if let sessionKey, !sessionKey.isEmpty,
            let encoded = sessionKey.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        {
            url += "/\(encoded)"
        }
        return url
    }
}

extension PushRegistrationCenter: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let payload = PushNotificationPayload(
            userInfo: notification.request.content.userInfo, requestIdentifier: notification.request.identifier)
        Task { @MainActor in
            let shouldPresent = notificationStore.receiveRemoteNotification(payload)
            completionHandler(shouldPresent ? [.banner, .list, .sound] : [])
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        handleResponse(
            PushNotificationPayload(userInfo: response.notification.request.content.userInfo,
                                    requestIdentifier: response.notification.request.identifier),
            actionIdentifier: response.actionIdentifier,
            completionHandler: completionHandler
        )
    }

    nonisolated func handleResponse(
        _ payload: PushNotificationPayload,
        actionIdentifier: String,
        completionHandler: @escaping () -> Void
    ) {
        // Complete on main to avoid lifecycle issues from the async delegate's
        // generated background completion on affected OS versions.
        Task { @MainActor in
            defer { completionHandler() }
            if actionIdentifier == UNNotificationDefaultActionIdentifier {
                notificationStore.handleNotificationResponse(payload)
                return
            }
            guard let action = PushQuickAction(actionIdentifier: actionIdentifier) else { return }
            if action == .reply {
                guard payload.sessionID?.isEmpty == false else {
                    notificationStore.openInboxWithoutTarget()
                    return
                }
                notificationStore.handleNotificationResponse(payload, opensReplyComposer: true)
                return
            }
            await quickActionExecutor.execute(action, payload: payload)
        }
    }
}
