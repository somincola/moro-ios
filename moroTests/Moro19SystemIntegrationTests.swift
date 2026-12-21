//
//  Moro19SystemIntegrationTests.swift
//  moroTests
//
//  Unit tests for Moro 1.9.0 Apple OS deep integration:
//  - Live Activities upload & publish progress controller
//  - Control Center & Shortcuts AppIntents handoff + remote deep links
//  - CoreSpotlight indexing, identifier round-tripping, and continuation routing
//

import CoreGraphics
import CoreSpotlight
import Foundation
import Testing
import UIKit

@testable import moro

// MARK: - Live Activity Mock

private final class MockLiveActivityBackend: ComposeLiveActivityBackend {
    nonisolated deinit {}

    var areActivitiesEnabled = true
    var startedEvents: [(MoroUploadActivityAttributes, MoroUploadActivityAttributes.ContentState)] = []
    var updatedStates: [MoroUploadActivityAttributes.ContentState] = []
    var endedEvents: [(String, MoroUploadActivityAttributes.ContentState, TimeInterval?)] = []

    func start(
        attributes: MoroUploadActivityAttributes,
        state: MoroUploadActivityAttributes.ContentState
    ) -> String? {
        guard areActivitiesEnabled else { return nil }
        startedEvents.append((attributes, state))
        return "activity-\(startedEvents.count)"
    }

    func update(id: String, state: MoroUploadActivityAttributes.ContentState) async {
        updatedStates.append(state)
    }

    func end(
        id: String,
        finalState: MoroUploadActivityAttributes.ContentState,
        dismissalAfter seconds: TimeInterval?
    ) async {
        endedEvents.append((id, finalState, seconds))
    }
}

// MARK: - Spotlight Mock

private final class MockSpotlightBackend: SpotlightIndexBackend {
    nonisolated deinit {}

    var isIndexingAvailable = true
    var replacedDomains: [(String, [CSSearchableItem])] = []
    var deletedDomains: [[String]] = []
    var deletedIdentifiers: [[String]] = []
    var didDeleteAll = false

    func replaceDomain(_ domainIdentifier: String, with items: [CSSearchableItem]) async {
        replacedDomains.append((domainIdentifier, items))
    }

    func deleteDomains(_ domainIdentifiers: [String]) async {
        deletedDomains.append(domainIdentifiers)
    }

    func deleteIdentifiers(_ identifiers: [String]) async {
        deletedIdentifiers.append(identifiers)
    }

    func deleteAll() async {
        didDeleteAll = true
    }
}

@Suite("Moro 1.9 Apple OS Deep Integration")
struct Moro19SystemIntegrationTests {

    private func makeAccount(
        id: String = "acc-1",
        username: String = "moro",
        acct: String = "moro@mastodon.social",
        displayName: String = "Moro User"
    ) -> Account {
        Account(
            id: id,
            username: username,
            acct: acct,
            displayName: displayName,
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 10,
            followingCount: 5,
            statusesCount: 42
        )
    }

    private func makeStatus(id: String = "status-100", content: String = "<p>Hello #Fediverse</p>") -> Status {
        Status(
            id: id,
            content: content,
            createdAt: Date(timeIntervalSinceReferenceDate: 1_000),
            account: makeAccount(),
            mediaAttachments: [],
            favouritesCount: 1,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: true,
            favourited: false,
            reblogged: false,
            tags: [Status.Tag(name: "Fediverse", url: URL(string: "https://mastodon.social/tags/fediverse")!)]
        )
    }

    // MARK: - Live Activities

    @Test @MainActor func liveActivityTracksUploadAndPublishLifecycle() async {
        let backend = MockLiveActivityBackend()
        let controller = ComposeLiveActivityController(backend: backend)

        controller.syncMediaUploadProgress(
            uploadingProgressSum: 0.4,
            uploadingCount: 1,
            uploadedCount: 0,
            failedCount: 0,
            totalCount: 2,
            accountHandle: "@moro@mastodon.social",
            accent: .default
        )

        #expect(controller.isActive == true)
        #expect(backend.startedEvents.count == 1)
        #expect(backend.startedEvents[0].1.phase == .uploading)
        #expect(backend.startedEvents[0].1.totalCount == 2)
        #expect(backend.startedEvents[0].1.tapDestination == .compose)

        // Transition to publishing with media attached.
        controller.beginPublishing(
            mediaCount: 2,
            isScheduled: false,
            accountHandle: "@moro@mastodon.social",
            accent: .default
        )
        #expect(controller.lastState?.phase == .publishing)

        // Finish publishing cleanly.
        controller.finishPublishing(succeeded: true, mediaCount: 2, isScheduled: false)
        await Task.yield()

        #expect(controller.isActive == false)
        #expect(controller.lastState?.phase == .completed)
        #expect(controller.lastState?.tapDestination == .home)
    }

    @Test @MainActor func liveActivityStaysQuietForPlainTextPost() {
        let backend = MockLiveActivityBackend()
        let controller = ComposeLiveActivityController(backend: backend)

        controller.beginPublishing(
            mediaCount: 0,
            isScheduled: false,
            accountHandle: "@moro@mastodon.social",
            accent: .default
        )

        #expect(controller.isActive == false)
        #expect(backend.startedEvents.isEmpty)
    }

    @Test @MainActor func liveActivityRespectsDisabledAuthorization() {
        let backend = MockLiveActivityBackend()
        backend.areActivitiesEnabled = false
        let controller = ComposeLiveActivityController(backend: backend)

        controller.beginPublishing(
            mediaCount: 1,
            isScheduled: true,
            accountHandle: "@moro@mastodon.social",
            accent: .default
        )

        #expect(controller.isActive == false)
        #expect(backend.startedEvents.isEmpty)
    }

    // MARK: - Shortcuts & Remote Deep Links

    @Test func remoteDomainNormalizerHandlesURLsAndRejectsInvalidInput() {
        #expect(MoroRemoteDomainNormalizer.normalize("https://Mastodon.Social/explore") == "mastodon.social")
        #expect(MoroRemoteDomainNormalizer.normalize("  @m.cmx.im  ") == "m.cmx.im")
        #expect(MoroRemoteDomainNormalizer.normalize("fosstodon.org:443/public") == "fosstodon.org")
        #expect(MoroRemoteDomainNormalizer.normalize("localhost") == nil)
        #expect(MoroRemoteDomainNormalizer.normalize("bad host.com") == nil)
        #expect(MoroRemoteDomainNormalizer.normalize("") == nil)
    }

    @Test func shortcutHandoffStoreRoundTripsAndExpires() throws {
        let suite = "Moro19SystemIntegrationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = Date(timeIntervalSinceReferenceDate: 2_000)
        MoroShortcutHandoffStore.write(
            action: .compose(initialText: "Hello from Shortcuts"),
            now: now,
            to: defaults,
            notificationCenter: nil
        )
        let consumed = MoroShortcutHandoffStore.consume(from: defaults, now: now)
        #expect(consumed?.action == .compose(initialText: "Hello from Shortcuts"))
        #expect(MoroShortcutHandoffStore.consume(from: defaults, now: now) == nil)

        MoroShortcutHandoffStore.write(
            action: .openRemoteInstance(domain: "m.cmx.im"),
            now: now,
            to: defaults,
            notificationCenter: nil
        )
        #expect(
            MoroShortcutHandoffStore.consume(
                from: defaults,
                now: now.addingTimeInterval(601),
                maximumAge: 600
            ) == nil
        )
    }

    @Test @MainActor func quickActionCenterParsesRemoteDeepLinkAndSpotlightActivities() throws {
        let center = AppQuickActionCenter(notificationCenter: NotificationCenter())

        let remoteURL = try #require(URL(string: "moro://remote/mastodon.social"))
        #expect(center.receive(url: remoteURL) == true)
        #expect(center.consumePendingShortcutAction(handoffDefaults: nil) == .openRemoteInstance(domain: "mastodon.social"))

        let invalidRemote = try #require(URL(string: "moro://remote/notadomain"))
        #expect(center.receive(url: invalidRemote) == false)

        let target = MoroSpotlightTarget.bookmark(accountKey: "https://mastodon.social:user1", statusID: "98765")
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: target.uniqueIdentifier]

        #expect(center.handleSpotlightActivity(activity) == true)
        #expect(center.consumePendingSpotlightTarget() == target)
        #expect(center.consumePendingSpotlightTarget() == nil)
    }

    @Test @MainActor func coordinatorRoutesShortcutActionsCleanly() {
        @MainActor
        final class SpyNavigator: AppRouterNavigator {
            nonisolated deinit {}
            var navigatedRoutes: [Route] = []
            func navigate(to route: Route) { navigatedRoutes.append(route) }
            func pop() {}
            func popToRoot() { navigatedRoutes.removeAll() }
            func replace(with route: Route) { navigatedRoutes = [route] }
            func replaceTop(with route: Route) {
                if !navigatedRoutes.isEmpty { navigatedRoutes.removeLast() }
                navigatedRoutes.append(route)
            }
        }

        let account = makeAccount()
        let coordinator = RootTabCoordinator()
        let spy = SpyNavigator()
        coordinator.homeRouter.navigator = spy

        coordinator.openShortcutAction(.compose(initialText: "Draft from Siri"), account: account, activeSessionID: "active")
        #expect(coordinator.composeContext?.draft?.payload.content == "Draft from Siri")
        #expect(coordinator.composeContext?.draft?.sessionID == "active")

        coordinator.openShortcutAction(
            .openRemoteInstance(domain: "mastodon.social"), account: account, activeSessionID: "active"
        )
        #expect(coordinator.composeContext == nil)
        #expect(spy.navigatedRoutes.last == .remoteInstanceTimeline(domain: "mastodon.social"))
    }

    // MARK: - CoreSpotlight Indexer

    @Test func spotlightTargetIdentifiersRoundTripWithSpecialCharacters() {
        let cases: [MoroSpotlightTarget] = [
            .bookmark(accountKey: "https://m.cmx.im|12345", statusID: "status-abc-99"),
            .list(accountKey: "acct:nagi@mastodon.social", listID: "list-42"),
            .remoteInstance(domain: "fosstodon.org"),
        ]

        for target in cases {
            #expect(MoroSpotlightTarget(uniqueIdentifier: target.uniqueIdentifier) == target)
        }

        #expect(MoroSpotlightTarget(uniqueIdentifier: "com.other.item") == nil)
        #expect(MoroSpotlightTarget(uniqueIdentifier: "com.somincola.moro.spotlight.remote.invalid") == nil)
    }

    @Test @MainActor func spotlightIndexerBuildsAndIndexesBookmarksListsAndRemotes() async {
        let backend = MockSpotlightBackend()
        let indexer = MoroSpotlightIndexer(backend: backend)

        let status = makeStatus()
        let bookmarkItems = MoroSpotlightIndexer.makeBookmarkItems(from: [status], accountKey: "session-1")
        #expect(bookmarkItems.count == 1)
        #expect(bookmarkItems[0].attributeSet.contentDescription == "Hello #Fediverse")
        #expect(bookmarkItems[0].attributeSet.keywords?.contains("Fediverse") == true)

        let list = MastodonList(id: "7", title: "Swift Dev", repliesPolicy: .list, exclusive: false)
        let listItems = MoroSpotlightIndexer.makeListItems(from: [list], accountKey: "session-1")
        #expect(listItems.count == 1)
        #expect(listItems[0].attributeSet.title == "Swift Dev")

        let remoteItems = MoroSpotlightIndexer.makeRemoteInstanceItems(
            from: ["https://mastodon.social", "mastodon.social", "m.cmx.im"]
        )
        #expect(remoteItems.count == 2)
        #expect(remoteItems.map { $0.attributeSet.title } == ["mastodon.social", "m.cmx.im"])

        indexer.indexBookmarks([status], accountKey: "session-1")
        indexer.indexLists([list], accountKey: "session-1")
        indexer.indexRemoteInstances(["mastodon.social"])
        indexer.clearAccountIndex(accountKey: "session-1")
        try? await Task.sleep(for: .milliseconds(50))

        #expect(backend.replacedDomains.count == 3)
        #expect(backend.deletedDomains.count == 1)
        #expect(backend.deletedDomains[0] == MoroSpotlightTarget.accountDomains(accountKey: "session-1"))
    }

    // MARK: - Multi-Window & iPadOS Adaptive Layout

    @Test @MainActor func sceneRoutingBridgesIsolateDeepLinksAndSpotlightPerWindow() throws {
        let windowA = MoroSceneRoutingBridge()
        let windowB = MoroSceneRoutingBridge()

        let composeURL = try #require(URL(string: "moro://open/compose"))
        #expect(windowA.receive(url: composeURL) == true)
        #expect(windowA.revision == 1)
        #expect(windowB.revision == 0)
        #expect(windowB.consumePendingDestination() == nil)
        #expect(windowA.consumePendingDestination() == .compose)
        #expect(windowA.consumePendingDestination() == nil)

        let remoteURL = try #require(URL(string: "moro://remote/m.cmx.im"))
        #expect(windowB.receive(url: remoteURL) == true)
        #expect(windowA.consumePendingShortcutAction() == nil)
        #expect(windowB.consumePendingShortcutAction() == .openRemoteInstance(domain: "m.cmx.im"))

        let target = MoroSpotlightTarget.remoteInstance(domain: "mastodon.social")
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: target.uniqueIdentifier]
        #expect(windowA.handleSpotlightActivity(activity) == true)
        #expect(windowB.consumePendingSpotlightTarget() == nil)
        #expect(windowA.consumePendingSpotlightTarget() == target)
    }

    @Test @MainActor func threadSplitSelectionIsIndependentAcrossWindows() {
        let windowASelection = ThreadSplitSelection()
        let windowBSelection = ThreadSplitSelection()

        windowASelection.set("status-1", for: .home)
        #expect(windowASelection.contains("status-1") == true)
        #expect(windowBSelection.contains("status-1") == false)

        windowBSelection.set("status-2", for: .home)
        #expect(windowASelection.contains("status-2") == false)
        #expect(windowBSelection.contains("status-2") == true)
    }

    @Test func threadSplitSupportsWideIPadAndHingedDisplays() {
        #expect(ThreadSplitLayout.supportsSplit(rootWidth: 1024, usesSystemHomeBar: false, userInterfaceIdiom: .pad) == true)
        #expect(ThreadSplitLayout.supportsSplit(rootWidth: 700, usesSystemHomeBar: false, userInterfaceIdiom: .pad) == false)
        #expect(ThreadSplitLayout.supportsSplit(rootWidth: 951, usesSystemHomeBar: true, userInterfaceIdiom: .phone) == true)
        #expect(ThreadSplitLayout.supportsSplit(rootWidth: 951, usesSystemHomeBar: false, userInterfaceIdiom: .phone) == false)
    }

    @Test @MainActor func bottomTabBarHeightIgnoresSideAndTopIPadBars() {
        let phoneBounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let phoneBottomBar = CGRect(x: 0, y: 769, width: 393, height: 83)
        #expect(
            MainShellViewController.resolvedBottomTabBarHeight(
                tabBarFrame: phoneBottomBar,
                containerBounds: phoneBounds
            ) == 83
        )

        let duoBounds = CGRect(x: 0, y: 0, width: 951, height: 700)
        let duoSideBar = CGRect(x: 0, y: 0, width: 72, height: 700)
        #expect(
            MainShellViewController.resolvedBottomTabBarHeight(
                tabBarFrame: duoSideBar,
                containerBounds: duoBounds
            ) == 0
        )

        let iPadBounds = CGRect(x: 0, y: 0, width: 1194, height: 834)
        let iPadTopFloatingBar = CGRect(x: 340, y: 24, width: 514, height: 52)
        #expect(
            MainShellViewController.resolvedBottomTabBarHeight(
                tabBarFrame: iPadTopFloatingBar,
                containerBounds: iPadBounds
            ) == 0
        )
    }
}
