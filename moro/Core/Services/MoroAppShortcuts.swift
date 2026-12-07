//
//  MoroAppShortcuts.swift
//  moro
//
//  System App Shortcuts & Siri phrases exposed by Moro in the Shortcuts app and Spotlight.
//

import AppIntents

struct MoroAppShortcutsProvider: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .navy

    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ComposeMoroPostIntent(),
            phrases: [
                "New post in \(.applicationName)",
                "Post with \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("New Post", table: "AppIntents"),
            systemImageName: "square.and.pencil"
        )

        AppShortcut(
            intent: OpenMoroDestinationIntent(destination: .search),
            phrases: [
                "Search in \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Search", table: "AppIntents"),
            systemImageName: "magnifyingglass"
        )

        AppShortcut(
            intent: OpenMoroDestinationIntent(destination: .inbox),
            phrases: [
                "Open inbox in \(.applicationName)",
                "Check notifications in \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Inbox", table: "AppIntents"),
            systemImageName: "bell.fill"
        )

        AppShortcut(
            intent: OpenRemoteInstanceIntent(),
            phrases: [
                "Browse server in \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Remote Server", table: "AppIntents"),
            systemImageName: "globe"
        )
    }
}
