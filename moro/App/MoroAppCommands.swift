//
//  MoroAppCommands.swift
//  moro
//
//  Scene-scoped external routing bridge and hardware keyboard / Menu Bar commands
//  for iPadOS, multi-window iPhone Duo, and macOS (Designed for iPad).
//

import Combine
import CoreSpotlight
import Foundation
import MoroLocalization
import SwiftUI

/// Per-window external routing queue so `.onOpenURL` and Spotlight continuations
/// delivered to a specific SwiftUI scene only drive that scene.
@MainActor
final class MoroSceneRoutingBridge: ObservableObject {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    @Published private(set) var revision = 0

    private(set) var pendingDestination: MoroWidgetDestination?
    private(set) var pendingShortcutAction: MoroShortcutAction?
    private(set) var pendingSpotlightTarget: MoroSpotlightTarget?

    @discardableResult
    func receive(url: URL) -> Bool {
        if let destination = MoroWidgetDestination(deepLinkURL: url) {
            pendingDestination = destination
            revision &+= 1
            return true
        }
        if let domain = AppQuickActionCenter.parseRemoteDeepLinkDomain(url) {
            pendingShortcutAction = .openRemoteInstance(domain: domain)
            revision &+= 1
            return true
        }
        return false
    }

    @discardableResult
    func handleSpotlightActivity(_ activity: NSUserActivity) -> Bool {
        guard activity.activityType == CSSearchableItemActionType,
            let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
            let target = MoroSpotlightTarget(uniqueIdentifier: identifier)
        else {
            return false
        }
        pendingSpotlightTarget = target
        revision &+= 1
        return true
    }

    func consumePendingDestination() -> MoroWidgetDestination? {
        defer { pendingDestination = nil }
        return pendingDestination
    }

    func consumePendingShortcutAction() -> MoroShortcutAction? {
        defer { pendingShortcutAction = nil }
        return pendingShortcutAction
    }

    func consumePendingSpotlightTarget() -> MoroSpotlightTarget? {
        defer { pendingSpotlightTarget = nil }
        return pendingSpotlightTarget
    }
}

extension EnvironmentValues {
    @Entry var moroSceneRoutingBridge: MoroSceneRoutingBridge? = nil
}

/// Actions exposed by the currently focused window to SwiftUI Menu Bar & keyboard shortcuts.
struct MoroWindowActions {
    let newPost: @MainActor () -> Void
    let openSearch: @MainActor () -> Void
    let openSettings: @MainActor () -> Void
    let selectTab: @MainActor (MainTab) -> Void
    let toggleDrawer: @MainActor () -> Void
    let refreshActiveTab: @MainActor () -> Void
}

private struct MoroWindowActionsFocusedValueKey: FocusedValueKey {
    typealias Value = MoroWindowActions
}

extension FocusedValues {
    var moroWindowActions: MoroWindowActions? {
        get { self[MoroWindowActionsFocusedValueKey.self] }
        set { self[MoroWindowActionsFocusedValueKey.self] = newValue }
    }
}

/// Global keyboard shortcuts and Menu Bar commands for iPadOS / macOS hardware keyboards.
struct MoroAppCommands: Commands {
    @FocusedValue(\.moroWindowActions) private var windowActions

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(MoroL10n.Navigation.compose) {
                windowActions?.newPost()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(windowActions == nil)
        }

        CommandGroup(replacing: .appSettings) {
            Button(MoroL10n.Navigation.settings) {
                windowActions?.openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(windowActions == nil)
        }

        CommandMenu(MoroL10n.Commands.navigate) {
            Button(MoroL10n.Navigation.home) {
                windowActions?.selectTab(.home)
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(windowActions == nil)

            Button(MoroL10n.Navigation.explore) {
                windowActions?.selectTab(.explore)
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(windowActions == nil)

            Button(MoroL10n.Navigation.inbox) {
                windowActions?.selectTab(.inbox)
            }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(windowActions == nil)

            Button(MoroL10n.Navigation.me) {
                windowActions?.selectTab(.me)
            }
            .keyboardShortcut("4", modifiers: .command)
            .disabled(windowActions == nil)

            Divider()

            Button(MoroL10n.Navigation.search) {
                windowActions?.openSearch()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(windowActions == nil)

            Button(MoroL10n.Commands.refresh) {
                windowActions?.refreshActiveTab()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(windowActions == nil)

            Button(MoroL10n.Commands.toggleMenu) {
                windowActions?.toggleDrawer()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(windowActions == nil)
        }
    }
}
