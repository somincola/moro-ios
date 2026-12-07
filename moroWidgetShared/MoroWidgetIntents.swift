//
//  MoroWidgetIntents.swift
//  moro
//
//  Interactive widget actions shared by the app and WidgetKit extension.
//

import AppIntents

nonisolated extension MoroWidgetDestination: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: LocalizedStringResource("Moro Destination", table: "AppIntents"))
    static let caseDisplayRepresentations: [MoroWidgetDestination: DisplayRepresentation] = [
        .home: DisplayRepresentation(title: LocalizedStringResource("Home", table: "AppIntents")),
        .compose: DisplayRepresentation(title: LocalizedStringResource("Post", table: "AppIntents")),
        .search: DisplayRepresentation(title: LocalizedStringResource("Search", table: "AppIntents")),
        .inbox: DisplayRepresentation(title: LocalizedStringResource("Inbox", table: "AppIntents")),
        .profile: DisplayRepresentation(title: LocalizedStringResource("Profile", table: "AppIntents")),
    ]
}

struct OpenMoroDestinationIntent: AppIntent {
    static let title = LocalizedStringResource("Open Moro", table: "AppIntents")
    static let description = IntentDescription(LocalizedStringResource("Open Moro at the selected destination.", table: "AppIntents"))
    static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("Destination", table: "AppIntents"))
    var destination: MoroWidgetDestination

    init() {
        destination = .home
    }

    init(destination: MoroWidgetDestination) {
        self.destination = destination
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        MoroWidgetHandoffStore.write(destination: destination)
        return .result()
    }
}

struct ComposeMoroPostIntent: AppIntent {
    static let title = LocalizedStringResource("New Post in Moro", table: "AppIntents")
    static let description = IntentDescription(
        LocalizedStringResource("Open Moro's composer, optionally pre-filled with text.", table: "AppIntents")
    )
    static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("Text", table: "AppIntents"))
    var text: String?

    init() {
        text = nil
    }

    init(text: String? = nil) {
        self.text = text
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        MoroShortcutHandoffStore.write(action: .compose(initialText: normalized))
        return .result()
    }
}

struct OpenRemoteInstanceIntent: AppIntent {
    static let title = LocalizedStringResource("Open Remote Instance", table: "AppIntents")
    static let description = IntentDescription(
        LocalizedStringResource("Browse a remote Mastodon server's public timeline in Moro.", table: "AppIntents")
    )
    static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("Server Domain", table: "AppIntents"))
    var domain: String

    init() {
        domain = "mastodon.social"
    }

    init(domain: String) {
        self.domain = domain
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let normalized = MoroRemoteDomainNormalizer.normalize(domain) {
            MoroShortcutHandoffStore.write(action: .openRemoteInstance(domain: normalized))
        } else {
            MoroWidgetHandoffStore.write(destination: .home)
        }
        return .result()
    }
}
