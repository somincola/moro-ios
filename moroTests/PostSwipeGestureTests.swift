//
//  PostSwipeGestureTests.swift
//  moroTests
//
//  Unit tests for post swipe gesture state machine, conflict arbitration,
//  toggle state resolution, settings persistence, cloud sync, and thread neighbor linkage.
//

import Combine
import CoreGraphics
import Foundation
import Testing
@testable import moro

@MainActor
struct PostSwipeGestureTests {

    // MARK: - Helpers

    private func makeAccount(id: String = "acct-1") -> Account {
        Account(
            id: id,
            username: "tester",
            acct: "tester@mastodon.social",
            displayName: "Tester",
            note: "",
            avatar: "",
            avatarStatic: "",
            header: "",
            headerStatic: "",
            followersCount: 10,
            followingCount: 10,
            statusesCount: 5
        )
    }

    private func makeStatus(
        id: String = "status-1",
        content: String = "<p>Hello Mastodon</p>",
        visibility: String = "public",
        favourited: Bool = false,
        reblogged: Bool = false,
        bookmarked: Bool = false,
        url: URL? = URL(string: "https://mastodon.social/@tester/1"),
        inReplyToID: String? = nil
    ) -> Status {
        Status(
            id: id,
            content: content,
            createdAt: Date(timeIntervalSince1970: 1_788_631_200),
            account: makeAccount(),
            mediaAttachments: [],
            favouritesCount: favourited ? 1 : 0,
            reblogsCount: reblogged ? 1 : 0,
            repliesCount: 0,
            bookmarked: bookmarked,
            favourited: favourited,
            reblogged: reblogged,
            inReplyToID: inReplyToID,
            visibility: visibility,
            url: url
        )
    }

    private func makeFreshDefaults(name: String = UUID().uuidString) -> UserDefaults {
        let suite = "com.moro.tests.postSwipe.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // MARK: - Settings Defaults, Persistence & Cloud Sync

    @Test func appSettingsDefaultsAndPersistence() {
        let suiteName = "com.moro.tests.postSwipe.persistence.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        #expect(settings.postSwipeLeftAction == .like)
        #expect(settings.postSwipeRightAction == .none)

        settings.postSwipeLeftAction = .bookmark
        settings.postSwipeRightAction = .copyText

        let reloaded = AppSettings(userDefaults: defaults)
        #expect(reloaded.postSwipeLeftAction == .bookmark)
        #expect(reloaded.postSwipeRightAction == .copyText)
    }

    @Test func cloudSettingsSyncPropagatesPostSwipeActions() {
        final class MemorySyncBackend: KeyValueSyncBackend {
            var storage: [String: Data] = [:]
            func data(forKey key: String) -> Data? { storage[key] }
            func set(_ value: Data?, forKey key: String) { storage[key] = value }
            func synchronize() -> Bool { true }
        }

        let defaultsA = makeFreshDefaults(name: "syncA")
        let defaultsB = makeFreshDefaults(name: "syncB")
        let backend = MemorySyncBackend()

        let settingsA = AppSettings(userDefaults: defaultsA)
        let settingsB = AppSettings(userDefaults: defaultsB)

        settingsA.postSwipeLeftAction = .boost
        settingsA.postSwipeRightAction = .quote

        let t1 = Date(timeIntervalSince1970: 1_900_000_000)
        let syncA = CloudSettingsSync(settings: settingsA, userDefaults: defaultsA, backend: backend, nowProvider: { t1 })
        let syncB = CloudSettingsSync(settings: settingsB, userDefaults: defaultsB, backend: backend, nowProvider: { t1.addingTimeInterval(5) })

        #expect(syncA.pushLocalState(force: true) == true)
        #expect(syncB.pullAndMergeIfNeeded() == true)
        #expect(settingsB.postSwipeLeftAction == .boost)
        #expect(settingsB.postSwipeRightAction == .quote)

        // Repeated pull of the same snapshot (including timestamps subject to
        // reference-date vs 1970 Double precision rounding) must not overwrite local edits.
        let precisionSensitiveDate = Date(
            timeIntervalSinceReferenceDate: t1.timeIntervalSinceReferenceDate + 60.0 + (1.0 / Double(1 << 23))
        )
        let syncAPrecision = CloudSettingsSync(
            settings: settingsA,
            userDefaults: defaultsA,
            backend: backend,
            nowProvider: { precisionSensitiveDate }
        )
        #expect(syncAPrecision.pushLocalState(force: true) == true)
        #expect(syncB.pullAndMergeIfNeeded() == true)
        settingsB.postSwipeLeftAction = .copyText
        #expect(syncB.pullAndMergeIfNeeded() == false)
        #expect(settingsB.postSwipeLeftAction == .copyText)
    }

    // MARK: - Gesture Engine: Direction, Disabled & System Pop Reservation

    @Test func shouldBeginRejectsDisabledDirectionAndVerticalDrag() {
        // Right is .none -> right drag is rejected completely (zero displacement).
        let rightResult = PostSwipeGestureEngine.shouldBegin(
            translation: CGPoint(x: 24, y: 2),
            velocity: CGPoint(x: 180, y: 0),
            startLocationInWindow: CGPoint(x: 160, y: 200),
            windowWidth: 393,
            isRTL: false,
            reservesLeadingEdgeForSystemPop: false,
            leftAction: .like,
            rightAction: .none
        )
        #expect(rightResult == nil)

        // Left is .like -> horizontal left drag is accepted.
        let leftResult = PostSwipeGestureEngine.shouldBegin(
            translation: CGPoint(x: -24, y: 4),
            velocity: CGPoint(x: -180, y: 0),
            startLocationInWindow: CGPoint(x: 160, y: 200),
            windowWidth: 393,
            isRTL: false,
            reservesLeadingEdgeForSystemPop: false,
            leftAction: .like,
            rightAction: .none
        )
        #expect(leftResult == .left)

        // Vertical-dominant drag (|dx| <= |dy| * 1.25) yields to vertical ScrollView.
        let verticalResult = PostSwipeGestureEngine.shouldBegin(
            translation: CGPoint(x: -14, y: 12),
            velocity: CGPoint(x: -80, y: 120),
            startLocationInWindow: CGPoint(x: 160, y: 200),
            windowWidth: 393,
            isRTL: false,
            reservesLeadingEdgeForSystemPop: false,
            leftAction: .like,
            rightAction: .bookmark
        )
        #expect(verticalResult == nil)
    }

    @Test func shouldBeginReservesLeadingEdgeForSystemPopOnPushedPages() {
        // Inside 0...32pt (inclusive boundary) on a pushed page -> yields to system interactive pop.
        for edgeX: CGFloat in [12, 24, 32] {
            let edgePop = PostSwipeGestureEngine.shouldBegin(
                translation: CGPoint(x: 24, y: 0),
                velocity: CGPoint(x: 160, y: 0),
                startLocationInWindow: CGPoint(x: edgeX, y: 200),
                windowWidth: 393,
                isRTL: false,
                reservesLeadingEdgeForSystemPop: true,
                leftAction: .like,
                rightAction: .bookmark
            )
            #expect(edgePop == nil)
        }

        // Just past 32pt (> 32pt) on a pushed page -> allows configured right swipe action.
        for midX: CGFloat in [33, 60, 180] {
            let midScreenRight = PostSwipeGestureEngine.shouldBegin(
                translation: CGPoint(x: 24, y: 0),
                velocity: CGPoint(x: 160, y: 0),
                startLocationInWindow: CGPoint(x: midX, y: 200),
                windowWidth: 393,
                isRTL: false,
                reservesLeadingEdgeForSystemPop: true,
                leftAction: .like,
                rightAction: .bookmark
            )
            #expect(midScreenRight == .right)
        }

        // RTL mirrors the 32pt leading edge to the right side of the window.
        let rtlEdgePop = PostSwipeGestureEngine.shouldBegin(
            translation: CGPoint(x: -24, y: 0),
            velocity: CGPoint(x: -160, y: 0),
            startLocationInWindow: CGPoint(x: 393 - 28, y: 200),
            windowWidth: 393,
            isRTL: true,
            reservesLeadingEdgeForSystemPop: true,
            leftAction: .bookmark,
            rightAction: .like
        )
        #expect(rtlEdgePop == nil)

        let rtlMidScreen = PostSwipeGestureEngine.shouldBegin(
            translation: CGPoint(x: -24, y: 0),
            velocity: CGPoint(x: -160, y: 0),
            startLocationInWindow: CGPoint(x: 393 - 40, y: 200),
            windowWidth: 393,
            isRTL: true,
            reservesLeadingEdgeForSystemPop: true,
            leftAction: .bookmark,
            rightAction: .like
        )
        #expect(rtlMidScreen == .left)

        // On Home root (reservesLeadingEdgeForSystemPop == false), near-edge right swipe is allowed when configured.
        let homeRootRight = PostSwipeGestureEngine.shouldBegin(
            translation: CGPoint(x: 24, y: 0),
            velocity: CGPoint(x: 160, y: 0),
            startLocationInWindow: CGPoint(x: 16, y: 200),
            windowWidth: 393,
            isRTL: false,
            reservesLeadingEdgeForSystemPop: false,
            leftAction: .like,
            rightAction: .bookmark
        )
        #expect(homeRootRight == .right)
    }

    // MARK: - Gesture Engine: Arming, Hysteresis Cancel, Over-Drag Commit & Unavailable Damping

    @Test func armingHysteresisCancelsWhenDraggedBackBeforeRelease() {
        var engine = PostSwipeGestureEngine()
        engine.begin(direction: .left, action: .like, isAvailable: true)

        // Below arm threshold (68pt): not armed, morphProgress at 36pt reaches 1.0.
        #expect(engine.update(rawTranslationX: -36) == .none)
        #expect(engine.state.isArmed == false)
        #expect(engine.state.morphProgress == 1.0)
        #expect(engine.state.visualOffset == -36)

        // Crossing 68pt arms and emits single arm haptic.
        #expect(engine.update(rawTranslationX: -70) == .armed)
        #expect(engine.state.isArmed == true)

        // Slight jitter to 60pt stays armed (>= 56pt disarm hysteresis).
        #expect(engine.update(rawTranslationX: -60) == .none)
        #expect(engine.state.isArmed == true)

        // Dragging back below 56pt disarms without executing.
        #expect(engine.update(rawTranslationX: -50) == .none)
        #expect(engine.state.isArmed == false)

        // Releasing after dragging back cancels with zero side effect.
        let outcome = engine.end()
        #expect(outcome.shouldExecute == false)
        #expect(outcome.feedback == .none)
        #expect(engine.state == .idle)
    }

    @Test func continuingPastThresholdStaysDampedAndCommitsOnRelease() {
        var engine = PostSwipeGestureEngine()
        engine.begin(direction: .left, action: .like, isAvailable: true)

        #expect(engine.update(rawTranslationX: -68) == .armed)
        #expect(engine.state.visualOffset == -68)

        // Continuing to drag far past threshold enters damping zone (< 116pt) and stays armed.
        #expect(engine.update(rawTranslationX: -240) == .none)
        #expect(engine.state.isArmed == true)
        #expect(abs(engine.state.visualOffset) > 68)
        #expect(abs(engine.state.visualOffset) < PostSwipeGestureMetrics.maxOffset)

        let outcome = engine.end()
        #expect(outcome.shouldExecute == true)
        #expect(outcome.action == .like)
        #expect(outcome.feedback == .committed)
    }

    @Test func oppositeDragClampsAtZeroToPreventAccidentalOppositeAction() {
        var engine = PostSwipeGestureEngine()
        engine.begin(direction: .left, action: .like, isAvailable: true)

        _ = engine.update(rawTranslationX: -40)
        #expect(engine.state.visualOffset == -40)

        // User flicks right past zero while cancelling left swipe -> clamps at 0, never positive.
        _ = engine.update(rawTranslationX: 80)
        #expect(engine.state.visualOffset == 0)
        #expect(engine.state.morphProgress == 0)
        #expect(engine.state.isArmed == false)
    }

    @Test func unavailableActionIsStrictlyDampedAndNeverCommits() {
        var engine = PostSwipeGestureEngine()
        engine.begin(direction: .left, action: .boost, isAvailable: false)

        #expect(engine.update(rawTranslationX: -12) == .none)
        #expect(abs(engine.state.visualOffset) < PostSwipeGestureMetrics.maxUnavailableOffset)

        // Crossing unavailableHapticThreshold emits one reject haptic, never repeats, never arms.
        #expect(engine.update(rawTranslationX: -30) == .unavailableRejected)
        #expect(engine.update(rawTranslationX: -180) == .none)
        #expect(engine.state.isArmed == false)
        #expect(abs(engine.state.visualOffset) < PostSwipeGestureMetrics.maxUnavailableOffset)

        let outcome = engine.end()
        #expect(outcome.shouldExecute == false)
        #expect(outcome.feedback == .none)
    }

    // MARK: - Action Resolution, Mutual-Exclusion Toggle & Direct Boost Bypass

    @Test func resolverReflectsLiveToggleStatesAndUnavailablePosts() {
        var directBoostCalled = false
        var confirmBoostCalled = false
        var likeCalled = false

        let publicStatus = makeStatus(visibility: "public", favourited: true, reblogged: false, bookmarked: true)
        let actions = PostActions(
            menu: PostMenuActionCenter.Handlers(
                onShare: {},
                onCopyLink: {},
                onCopyText: {},
                onOpenInBrowser: {},
                onMuteUser: {},
                onBlockUser: {},
                onBlockAndReport: {},
                onReport: {},
                isMutingUser: nil,
                isBlockingUser: nil
            ),
            onLike: { likeCalled = true },
            onBoost: { confirmBoostCalled = true },
            onDirectBoost: { directBoostCalled = true },
            onQuote: {},
            onBookmark: {},
            onReply: {}
        )

        // Already favourited -> resolver reports active toggle state (cancel/unlike).
        let likeResolved = PostSwipeActionResolver.resolve(.like, status: publicStatus, actions: actions)
        #expect(likeResolved.isAvailable == true)
        #expect(likeResolved.isActiveToggleState == true)
        likeResolved.execute?()
        #expect(likeCalled == true)

        // Already bookmarked -> resolver reports active toggle state (unbookmark).
        let bookmarkResolved = PostSwipeActionResolver.resolve(.bookmark, status: publicStatus, actions: actions)
        #expect(bookmarkResolved.isAvailable == true)
        #expect(bookmarkResolved.isActiveToggleState == true)

        // Swipe boost prefers onDirectBoost over onBoost (skipping askBeforeBoostingAPost dialog).
        let boostResolved = PostSwipeActionResolver.resolve(.boost, status: publicStatus, actions: actions)
        #expect(boostResolved.isAvailable == true)
        #expect(boostResolved.isActiveToggleState == false)
        boostResolved.execute?()
        #expect(directBoostCalled == true)
        #expect(confirmBoostCalled == false)

        // Private post -> boost and quote unavailable; media-only post -> copyText unavailable.
        let privateEmptyStatus = makeStatus(content: "<p>   </p>", visibility: "private", url: nil)
        let privateActions = PostActions(
            menu: actions.menu,
            onLike: {},
            onBoost: {},
            onDirectBoost: {},
            onQuote: nil,
            onBookmark: {},
            onReply: {}
        )
        #expect(PostSwipeActionResolver.resolve(.boost, status: privateEmptyStatus, actions: privateActions).isAvailable == false)
        #expect(PostSwipeActionResolver.resolve(.quote, status: privateEmptyStatus, actions: privateActions).isAvailable == false)
        #expect(PostSwipeActionResolver.resolve(.copyText, status: privateEmptyStatus, actions: privateActions).isAvailable == false)
        #expect(PostSwipeActionResolver.resolve(.share, status: privateEmptyStatus, actions: privateActions).isAvailable == false)
    }

    @Test func swipeDirectBoostSkipsAskBeforeBoostingConfirmation() async {
        let mockAPI = MockMastodonAPI()
        var rebloggedIDs: [String] = []
        let status = makeStatus(id: "boost-skip-1", visibility: "public", reblogged: false)
        mockAPI.reblogStatusHandler = { id in
            rebloggedIDs.append(id)
            return status.updating(reblogsCount: 1, reblogged: true)
        }
        let service = PostInteractionService(apiClient: mockAPI)

        let previousAsk = AppSettings.shared.askBeforeBoostingAPost
        AppSettings.shared.askBeforeBoostingAPost = true
        defer { AppSettings.shared.askBeforeBoostingAPost = previousAsk }

        let handlers = PostInteractionHandlers(
            interactionService: service,
            actionSurface: PostActionSurfaceCenter(),
            postMenuActionCenter: PostMenuActionCenter(apiClient: mockAPI),
            apiClient: mockAPI,
            appState: AppState(),
            router: AppRouter(),
            onRemoveStatus: nil
        )

        let postActions = handlers.buildPostActions(for: status)
        let resolved = PostSwipeActionResolver.resolve(.boost, status: status, actions: postActions)
        #expect(resolved.isAvailable == true)

        await service.toggleBoost(status, askFirst: false)
        #expect(service.activeAlert == nil)
        #expect(rebloggedIDs.contains("boost-skip-1"))
    }

    // MARK: - Drawer Conflict Arbitration & Single-Row Coordinator

    @Test func drawerArbitrationOnlyAllowsHomeRootWhenRightSwipeIsNone() {
        let coordinator = RootTabCoordinator(selectedTab: .home)

        // Home root + right swipe = .none -> drawer swipe allowed.
        #expect(coordinator.canOpenDrawerBySwipe(isRTL: false, leftSwipeAction: .like, rightSwipeAction: PostSwipeAction.none) == true)

        // Home root + right swipe != .none -> post right-swipe replaces drawer swipe.
        #expect(coordinator.canOpenDrawerBySwipe(isRTL: false, leftSwipeAction: .like, rightSwipeAction: .bookmark) == false)

        // Pushed screen on Home -> drawer swipe disabled.
        coordinator.setIsAtRoot(false, for: .home)
        #expect(coordinator.canOpenDrawerBySwipe(isRTL: false, leftSwipeAction: .like, rightSwipeAction: PostSwipeAction.none) == false)
        coordinator.setIsAtRoot(true, for: .home)

        // Non-Home tab -> drawer swipe disabled.
        coordinator.selectTab(.explore)
        #expect(coordinator.canOpenDrawerBySwipe(isRTL: false, leftSwipeAction: .like, rightSwipeAction: PostSwipeAction.none) == false)
        coordinator.selectTab(.home)

        // Opening drawer activates this window's own drawerGate; closing restores it.
        coordinator.openDrawer()
        #expect(coordinator.drawerGate.isDrawerActive == true)
        #expect(coordinator.canOpenDrawerBySwipe(isRTL: false, leftSwipeAction: .like, rightSwipeAction: PostSwipeAction.none) == false)

        coordinator.closeDrawer()
        #expect(coordinator.drawerGate.isDrawerActive == false)
        #expect(coordinator.canOpenDrawerBySwipe(isRTL: false, leftSwipeAction: .like, rightSwipeAction: PostSwipeAction.none) == true)
    }

    @Test func listCoordinatorEnforcesSingleRowLockAndUpdatesImmediateNeighborsOnly() {
        let coordinator = PostSwipeListCoordinator()
        let sub1 = coordinator.subject(for: "row-1")
        let sub2 = coordinator.subject(for: "row-2")
        let sub3 = coordinator.subject(for: "row-3")
        let sub4 = coordinator.subject(for: "row-4")

        #expect(coordinator.beginSwipe(for: "row-2", aboveID: "row-1", belowID: "row-3") == true)
        // Another row cannot start swiping while row-2 holds the active drag.
        #expect(coordinator.canBeginSwipe(for: "row-3") == false)
        #expect(coordinator.beginSwipe(for: "row-3", aboveID: "row-2", belowID: "row-4") == false)

        coordinator.updateSwipe(for: "row-2", aboveID: "row-1", belowID: "row-3", progress: 0.75)
        #expect(sub1.value.morph == PostSwipeListCoordinator.NeighborMorph(
            topCornerProgress: 0,
            bottomCornerProgress: 0.75,
            bottomDividerFade: 0.75
        ))
        #expect(sub2.value.morph == .zero)
        #expect(sub3.value.morph == PostSwipeListCoordinator.NeighborMorph(
            topCornerProgress: 0.75,
            bottomCornerProgress: 0,
            bottomDividerFade: 0
        ))
        #expect(sub4.value.morph == .zero)

        coordinator.endSwipe(for: "row-2", animation: nil)
        #expect(sub1.value.morph == .zero)
        #expect(sub3.value.morph == .zero)
        #expect(coordinator.canBeginSwipe(for: "row-3") == true)
    }

    @Test func listCoordinatorReRegistersAfterDisappearAndGuardsIdentity() {
        let coordinator = PostSwipeListCoordinator()
        let sub1 = CurrentValueSubject<PostSwipeListCoordinator.NeighborMorphUpdate, Never>(.zero)
        let sub2 = CurrentValueSubject<PostSwipeListCoordinator.NeighborMorphUpdate, Never>(.zero)
        let sub3 = CurrentValueSubject<PostSwipeListCoordinator.NeighborMorphUpdate, Never>(.zero)

        coordinator.register(subject: sub1, for: "row-1")
        coordinator.register(subject: sub2, for: "row-2")
        coordinator.register(subject: sub3, for: "row-3")

        // Simulate push/pop navigation: rows disappear, then reappear with the same subjects.
        coordinator.unregister(rowID: "row-1", subject: sub1)
        coordinator.unregister(rowID: "row-2", subject: sub2)
        coordinator.unregister(rowID: "row-3", subject: sub3)

        coordinator.register(subject: sub1, for: "row-1")
        coordinator.register(subject: sub2, for: "row-2")
        coordinator.register(subject: sub3, for: "row-3")

        // Late onDisappear from a stale cell sharing "row-1" must not evict the new subject.
        let staleSub1 = CurrentValueSubject<PostSwipeListCoordinator.NeighborMorphUpdate, Never>(.zero)
        coordinator.unregister(rowID: "row-1", subject: staleSub1)

        #expect(coordinator.beginSwipe(for: "row-2", aboveID: "row-1", belowID: "row-3") == true)
        coordinator.updateSwipe(for: "row-2", aboveID: "row-1", belowID: "row-3", progress: 1.0)
        #expect(sub1.value.morph.bottomCornerProgress == 1.0)
        #expect(sub3.value.morph.topCornerProgress == 1.0)

        // Unregistering a visually active/settling row clears neighbors and visualRowID cleanly.
        coordinator.unregister(rowID: "row-2", subject: sub2)
        #expect(sub1.value.morph == .zero)
        #expect(sub3.value.morph == .zero)
        #expect(coordinator.activeRowID == nil)
        #expect(coordinator.visualRowID == nil)
    }

    @Test func drawerGateRemainsIsolatedAcrossIndependentWindowCoordinators() {
        let windowA = RootTabCoordinator(selectedTab: .home)
        let windowB = RootTabCoordinator(selectedTab: .home)

        windowA.openDrawer()
        #expect(windowA.drawerGate.isDrawerActive == true)
        #expect(windowB.drawerGate.isDrawerActive == false)

        // Creating a third window must never reset Window A's open drawer gate.
        let windowC = RootTabCoordinator(selectedTab: .home)
        #expect(windowA.drawerGate.isDrawerActive == true)
        #expect(windowB.drawerGate.isDrawerActive == false)
        #expect(windowC.drawerGate.isDrawerActive == false)

        windowA.closeDrawer()
        #expect(windowA.drawerGate.isDrawerActive == false)
    }

    @Test func postInteractionServiceAllowsConcurrentDistinctPostsWhileSerializingSameCanonicalPost() async {
        let mockAPI = MockMastodonAPI()
        let coordinator = FeedCoordinator()
        var publishedUpdates: [Status] = []
        let cancellable = coordinator.updates.sink { update in
            if case .post(let status) = update {
                publishedUpdates.append(status)
            }
        }
        defer { cancellable.cancel() }

        let statusA = makeStatus(id: "post-A", favourited: false)
        let statusB = makeStatus(id: "post-B", favourited: false)
        let boostWrapperOfA = Status(
            id: "wrapper-A",
            content: "",
            createdAt: statusA.createdAt,
            account: statusA.account,
            mediaAttachments: [],
            favouritesCount: 0,
            reblogsCount: 0,
            repliesCount: 0,
            bookmarked: false,
            favourited: false,
            reblogged: false,
            reblog: Indirect(statusA)
        )

        var pendingA: CheckedContinuation<Status, Error>?
        var pendingB: CheckedContinuation<Status, Error>?
        var calledIDs: [String] = []
        var aAttempts = 0

        mockAPI.favouriteStatusHandler = { id in
            calledIDs.append(id)
            if id == "post-A" {
                aAttempts += 1
                if aAttempts == 1 {
                    return try await withCheckedThrowingContinuation { cont in
                        pendingA = cont
                    }
                }
                return statusA.updating(favouritesCount: 1, favourited: true)
            }
            if id == "post-B" {
                return try await withCheckedThrowingContinuation { cont in
                    pendingB = cont
                }
            }
            throw MockMastodonAPI.MockError.forcedFailure
        }

        let service = PostInteractionService(apiClient: mockAPI, feedCoordinator: coordinator)

        // 1. Start A and hold its network call open.
        let taskA = Task { await service.toggleFavourite(statusA) }
        while pendingA == nil { await Task.yield() }
        #expect(service.isPerformingAction(for: "post-A") == true)

        // 2. Same canonical post (via boost wrapper sharing displayStatus.id == "post-A") is rejected.
        let duplicateWrapperAccepted = await service.toggleFavourite(boostWrapperOfA)
        #expect(duplicateWrapperAccepted == false)
        #expect(calledIDs == ["post-A"])

        // 3. Distinct post B fires concurrently while A is still pending!
        let taskB = Task { await service.toggleFavourite(statusB) }
        while pendingB == nil { await Task.yield() }
        #expect(service.isPerformingAction(for: "post-B") == true)
        #expect(calledIDs == ["post-A", "post-B"])

        // 4. B finishes successfully BEFORE A, then A fails and rolls back ONLY A.
        pendingB?.resume(returning: statusB.updating(favouritesCount: 1, favourited: true))
        let bAccepted = await taskB.value
        #expect(bAccepted == true)
        #expect(service.isPerformingAction(for: "post-B") == false)

        pendingA?.resume(throwing: MockMastodonAPI.MockError.forcedFailure)
        let aAccepted = await taskA.value
        #expect(aAccepted == true)
        #expect(service.isPerformingAction(for: "post-A") == false)

        let lastA = publishedUpdates.last { $0.displayStatus.id == "post-A" }
        let lastB = publishedUpdates.last { $0.displayStatus.id == "post-B" }
        #expect(lastA?.displayStatus.favourited == false)
        #expect(lastB?.displayStatus.favourited == true)

        // 5. After A's failure rollback, retrying A succeeds immediately.
        let retryAccepted = await service.toggleFavourite(statusA)
        #expect(retryAccepted == true)
        #expect(publishedUpdates.last { $0.displayStatus.id == "post-A" }?.displayStatus.favourited == true)
    }

    @Test func boostConfirmationDoesNotLockStatusBeforeConfirmAndLateTaskCannotClearNewerLock() async {
        let mockAPI = MockMastodonAPI()
        let coordinator = FeedCoordinator()
        let status = makeStatus(id: "boost-lock-1", visibility: "public", reblogged: false)

        var firstContinuation: CheckedContinuation<Status, Error>?
        var secondContinuation: CheckedContinuation<Status, Error>?
        var callCount = 0

        mockAPI.reblogStatusHandler = { _ in
            callCount += 1
            if callCount == 1 {
                return try await withCheckedThrowingContinuation { cont in
                    firstContinuation = cont
                }
            }
            return try await withCheckedThrowingContinuation { cont in
                secondContinuation = cont
            }
        }

        let service = PostInteractionService(apiClient: mockAPI, feedCoordinator: coordinator)

        // Confirmation dialog must NOT occupy the per-status lock before user confirms.
        let presented = await service.toggleBoost(status, askFirst: true)
        #expect(presented == true)
        #expect(service.activeAlert != nil)
        #expect(service.isPerformingAction(for: "boost-lock-1") == false)
        service.activeAlert = nil

        // Start request #1, call clearPendingActions(), then start request #2 on the same post.
        // Finishing request #1 later must NOT release request #2's token-protected lock.
        let firstTask = Task { await service.toggleBoost(status, askFirst: false) }
        while firstContinuation == nil { await Task.yield() }
        #expect(service.isPerformingAction(for: "boost-lock-1") == true)

        service.clearPendingActions()
        #expect(service.isPerformingAction(for: "boost-lock-1") == false)

        let secondTask = Task { await service.toggleBoost(status, askFirst: false) }
        while secondContinuation == nil { await Task.yield() }
        #expect(service.isPerformingAction(for: "boost-lock-1") == true)

        firstContinuation?.resume(returning: status.updating(reblogsCount: 1, reblogged: true))
        _ = await firstTask.value
        #expect(service.isPerformingAction(for: "boost-lock-1") == true)

        secondContinuation?.resume(returning: status.updating(reblogsCount: 1, reblogged: true))
        _ = await secondTask.value
        #expect(service.isPerformingAction(for: "boost-lock-1") == false)
    }

    // MARK: - Thread Comment Neighbor Boundaries

    @Test func threadSwipeNeighborsRespectGroupDividersAndBranchControls() {
        let s1 = makeStatus(id: "r1", inReplyToID: "focus")
        let s2 = makeStatus(id: "r2", inReplyToID: "r1")
        let s3 = makeStatus(id: "r3", inReplyToID: "r2")
        let s4 = makeStatus(id: "r4", inReplyToID: "focus")

        let rows: [ThreadReadingRow] = [
            // Row 0 has a visible branch toggle below it (replyCount >= 3)
            ThreadReadingRow(
                item: ThreadItem(status: s1, position: .branchStart(connectedBelow: true), replyDepth: 1, replyGroup: .discussion(rootID: "r1")),
                replyCount: 5
            ),
            // Row 1 is directly followed by Row 2 in the same group with no branch button between them
            ThreadReadingRow(
                item: ThreadItem(status: s2, position: .continuation, replyDepth: 2, replyGroup: .discussion(rootID: "r1")),
                replyCount: 0
            ),
            ThreadReadingRow(
                item: ThreadItem(status: s3, position: .branchEnd, replyDepth: 3, replyGroup: .discussion(rootID: "r1")),
                replyCount: 0
            ),
            // Row 3 starts a new reply group separated by ThreadGroupDivider
            ThreadReadingRow(
                item: ThreadItem(status: s4, position: .standalone, replyDepth: 1, replyGroup: .discussion(rootID: "r4")),
                replyCount: 0
            ),
        ]

        // Row 0 has a branch control below it -> does NOT link to Row 1 below.
        let n0 = ThreadSwipeNeighbors.neighborIDs(at: 0, in: rows, collapsedIDs: [])
        #expect(n0 == .init(previousID: nil, nextID: nil))

        // Row 1 sits below Row 0's branch control -> no previous link, DOES link to Row 2 below.
        let n1 = ThreadSwipeNeighbors.neighborIDs(at: 1, in: rows, collapsedIDs: [])
        #expect(n1 == .init(previousID: nil, nextID: "r3"))

        // Row 2 links to Row 1 above, does NOT cross group divider to Row 3 below.
        let n2 = ThreadSwipeNeighbors.neighborIDs(at: 2, in: rows, collapsedIDs: [])
        #expect(n2 == .init(previousID: "r2", nextID: nil))

        // Row 3 starts a new group -> isolated from Row 2 above.
        let n3 = ThreadSwipeNeighbors.neighborIDs(at: 3, in: rows, collapsedIDs: [])
        #expect(n3 == .init(previousID: nil, nextID: nil))
    }

    // MARK: - Badge Micro-Motion & Threshold Armed Effect Timelines

    @Test func badgeMotionScrubsActionPersonalitiesAtConstantSizeAndRespectsReduceMotion() {
        // Reveal opacity grows smoothly across drag while icons keep constant natural size (no scaling).
        let likeEarly = PostSwipeBadgeMotion.compute(
            slotWidth: 16,
            direction: .left,
            action: .like,
            isAvailable: true,
            isActiveToggleState: false,
            isArmed: false,
            reduceMotion: false
        )
        let likeRevealed = PostSwipeBadgeMotion.compute(
            slotWidth: 64,
            direction: .left,
            action: .like,
            isAvailable: true,
            isActiveToggleState: false,
            isArmed: false,
            reduceMotion: false
        )
        #expect(likeRevealed.revealOpacity > likeEarly.revealOpacity)
        #expect(likeRevealed.iconOffsetX == 0)
        #expect(likeRevealed.iconOffsetY == 0)

        // Boost smoothly pre-rotates 0° -> 180° with drag and settles at 360° once armed;
        // unboost rotates subtly in reverse.
        let boostMid = PostSwipeBadgeMotion.compute(
            slotWidth: 34,
            direction: .left,
            action: .boost,
            isAvailable: true,
            isActiveToggleState: false,
            isArmed: false,
            reduceMotion: false
        )
        #expect(boostMid.armProgress == 0.5)
        #expect(abs(boostMid.iconRotationDegrees - 90.0) < 0.01)

        let boostArmed = PostSwipeBadgeMotion.compute(
            slotWidth: 92,
            direction: .left,
            action: .boost,
            isAvailable: true,
            isActiveToggleState: false,
            isArmed: true,
            reduceMotion: false
        )
        #expect(boostArmed.iconRotationDegrees == 360.0)

        let unboostArmed = PostSwipeBadgeMotion.compute(
            slotWidth: 72,
            direction: .left,
            action: .boost,
            isAvailable: true,
            isActiveToggleState: true,
            isArmed: true,
            reduceMotion: false
        )
        #expect(unboostArmed.iconRotationDegrees == -180.0)

        // Bookmark lifts upward while dragging, then settles at 0 when armed.
        let bookmarkDrag = PostSwipeBadgeMotion.compute(
            slotWidth: 51,
            direction: .right,
            action: .bookmark,
            isAvailable: true,
            isActiveToggleState: false,
            isArmed: false,
            reduceMotion: false
        )
        let bookmarkArmed = PostSwipeBadgeMotion.compute(
            slotWidth: 72,
            direction: .right,
            action: .bookmark,
            isAvailable: true,
            isActiveToggleState: false,
            isArmed: true,
            reduceMotion: false
        )
        #expect(bookmarkDrag.iconOffsetY < 0)
        #expect(bookmarkArmed.iconOffsetY == 0)

        // Reply leans toward the drag direction.
        let replyLeft = PostSwipeBadgeMotion.compute(
            slotWidth: 50,
            direction: .left,
            action: .reply,
            isAvailable: true,
            isActiveToggleState: false,
            isArmed: false,
            reduceMotion: false
        )
        let replyRight = PostSwipeBadgeMotion.compute(
            slotWidth: 50,
            direction: .right,
            action: .reply,
            isAvailable: true,
            isActiveToggleState: false,
            isArmed: false,
            reduceMotion: false
        )
        #expect(replyLeft.iconOffsetX < 0)
        #expect(replyRight.iconOffsetX > 0)

        // Reduce Motion disables scrubbed rotation and offsets.
        let reduced = PostSwipeBadgeMotion.compute(
            slotWidth: 92,
            direction: .left,
            action: .boost,
            isAvailable: true,
            isActiveToggleState: false,
            isArmed: true,
            reduceMotion: true
        )
        #expect(reduced.iconRotationDegrees == 0)
        #expect(reduced.iconOffsetX == 0)
        #expect(reduced.iconOffsetY == 0)
    }

    @Test func armedThresholdTimelinesSettleIntoSteadyIconWithZeroResidualDecoration() {
        // Boost Orbit hands off seamlessly from drag 180° to steady 360° while arcs & ring dissolve cleanly.
        let boostStart = BoostOrbitTimeline.frame(at: 0)
        let boostMid = BoostOrbitTimeline.frame(at: 0.4)
        let boostEnd = BoostOrbitTimeline.frame(at: 1)
        #expect(boostStart.iconRotationDegrees == 180)
        #expect(boostMid.arcOpacity > 0)
        #expect(boostMid.arcTrimEnd > boostMid.arcTrimStart)
        #expect(boostEnd.iconRotationDegrees == 360)
        #expect(boostEnd.ringOpacity == 0)
        #expect(boostEnd.arcOpacity == 0)

        // Bookmark Drop bounces vertically then settles at offset 0 with ring dissolved (no particles/scaling).
        let bookmarkStart = BookmarkDropTimeline.frame(at: 0)
        let bookmarkDrop = BookmarkDropTimeline.frame(at: 0.28)
        let bookmarkEnd = BookmarkDropTimeline.frame(at: 1)
        #expect(bookmarkStart.iconOffsetY < 0)
        #expect(bookmarkDrop.iconOffsetY > 0)
        #expect(bookmarkEnd.iconOffsetY == 0)
        #expect(bookmarkEnd.ringOpacity == 0)
    }

    @Test func actionBarTriggerBehaviorPlaysHeartBloomOnActivatingLikeOnly() {
        #expect(
            AnimatedActionButton.triggerBehavior(for: .heartBloom(.standard), isActivating: true)
                == .playEffectOverlay
        )
        #expect(
            AnimatedActionButton.triggerBehavior(for: .heartBloom(.standard), isActivating: false)
                == .triggerSymbolEffect
        )
        #expect(
            AnimatedActionButton.triggerBehavior(for: .boostSpin, isActivating: true)
                == .triggerSymbolEffect
        )
        #expect(
            AnimatedActionButton.triggerBehavior(for: .boostSpin, isActivating: false)
                == .none
        )
        #expect(
            AnimatedActionButton.triggerBehavior(for: .bookmarkDrop, isActivating: true)
                == .triggerSymbolEffect
        )
        #expect(
            AnimatedActionButton.triggerBehavior(for: .bookmarkDrop, isActivating: false)
                == .none
        )
    }
}
