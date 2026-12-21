import Combine
import Foundation
import SwiftUI
import Testing
@testable import moro

@MainActor
struct ComposeSessionCoordinatorTests {
    @Test func inlineLayoutPolicyDegradesOnCompactHeightAndAccessibilityText() {
        #expect(ComposeInlineLayoutPolicy.supportsInlineDock(verticalSizeClass: .regular, dynamicTypeSize: .large))
        #expect(ComposeInlineLayoutPolicy.supportsInlineDock(verticalSizeClass: .regular, dynamicTypeSize: .accessibility2))
        #expect(!ComposeInlineLayoutPolicy.supportsInlineDock(verticalSizeClass: .regular, dynamicTypeSize: .accessibility3))
        #expect(!ComposeInlineLayoutPolicy.supportsInlineDock(verticalSizeClass: .regular, dynamicTypeSize: .accessibility5))
        #expect(!ComposeInlineLayoutPolicy.supportsInlineDock(verticalSizeClass: .compact, dynamicTypeSize: .large))
    }

    @Test func layoutChangesPromoteAnExistingDockWithoutLosingInput() throws {
        let harness = Harness()
        let coordinator = harness.coordinator
        coordinator.open(.init(wrapper: ComposeContextWrapper(context: .newPost), preferredMode: .inlineDock))
        let session = try #require(coordinator.activeSession)
        session.viewModel.content = "Keep this text"
        session.textSelection = NSRange(location: 3, length: 2)
        coordinator.configure(dismissOverlyingRootSheet: { $0() }, inlineDockAllowed: { false }) { _ in session }
        #expect(coordinator.presentedSheetSession === session && coordinator.isFullSheetPresented)
        #expect(session.viewModel.content == "Keep this text" && session.textSelection.location == 3)
        coordinator.finishSession(session)
    }

    @Test func dockHeightOnlyBelongsToTheVisibleSession() throws {
        let harness = Harness()
        let coordinator = harness.coordinator
        let request = ComposeLaunchRequest(wrapper: .init(context: .newPost), preferredMode: .inlineDock)
        coordinator.open(request)
        let first = try #require(coordinator.activeSession)
        first.viewModel.content = "Keep this text"
        first.textSelection = NSRange(location: 5, length: 4)
        coordinator.updateInlineDockHeight(142, for: first)
        #expect(coordinator.inlineDockHeight == 142)
        coordinator.expandToFullSheet()
        coordinator.updateInlineDockHeight(151, for: first)
        #expect(coordinator.inlineDockHeight == 0)
        #expect(coordinator.presentedSheetSession?.textSelection == NSRange(location: 5, length: 4))
        coordinator.switchToInlineDock()
        coordinator.updateInlineDockHeight(160, for: first)
        coordinator.minimize()
        #expect(coordinator.inlineDockHeight == 0)
        coordinator.restore()
        coordinator.updateInlineDockHeight(180, for: first)
        coordinator.closeActiveSession(discardDraft: true)
        #expect(coordinator.inlineDockHeight == 0)

        coordinator.open(request)
        let second = try #require(coordinator.activeSession)
        coordinator.updateInlineDockHeight(120, for: second)
        coordinator.updateInlineDockHeight(190, for: first)
        #expect(coordinator.inlineDockHeight == 120)
        coordinator.finishSession(second)
    }

    @Test func multipleRequestsWaitForActualRootDismissal() {
        let root = RootTabCoordinator(presentedSheet: .settings)
        var events: [Int] = []
        root.dismissPresentedSheet { events.append(1) }
        root.dismissPresentedSheet { events.append(2) }
        #expect(events.isEmpty)
        root.runActionsAfterSheetDismiss()
        #expect(events == [1, 2])
    }

    @Test func emptyComposerClosesInsteadOfMinimizing() {
        let harness = Harness()
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .newPost)))
        #expect(harness.coordinator.isFullSheetPresented)

        harness.coordinator.minimize()
        #expect(!harness.coordinator.hasActiveSession)
        #expect(harness.coordinator.presentedSheetSession == nil)
        #expect(!harness.coordinator.isMinimizedPillVisible)

        // Interactive sheet dismiss on an empty composer also closes without leaving a pill.
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .newPost)))
        harness.coordinator.sheetDidAppear(harness.coordinator.activeSession!)
        harness.coordinator.presentedSheetSession = nil
        harness.coordinator.handleSheetDismissed()
        #expect(!harness.coordinator.hasActiveSession)
    }

    @Test func threeStateTransitionsPreserveSessionAndRestoreLastExpandedMode() {
        let harness = Harness()
        let status = harness.makeStatus(id: "s-1", username: "charlie")

        harness.coordinator.open(
            ComposeLaunchRequest(
                wrapper: ComposeContextWrapper(context: .reply(to: status)),
                preferredMode: .inlineDock
            )
        )
        #expect(harness.coordinator.isInlineDockVisible)
        #expect(harness.coordinator.presentedSheetSession == nil)

        guard let session = harness.coordinator.activeSession else {
            Issue.record("Expected active compose session")
            return
        }
        session.viewModel.content = "@charlie Working on a reply"

        // Minimize from inline dock -> remembers .inlineDock as lastExpandedMode.
        harness.coordinator.minimize()
        #expect(harness.coordinator.isMinimizedPillVisible)
        #expect(harness.coordinator.lastExpandedMode == .inlineDock)
        #expect(harness.coordinator.activeSession?.id == session.id)
        #expect(harness.coordinator.minimizedOverlayClearance == 62)

        // Restore defaults to lastExpandedMode (.inlineDock).
        harness.coordinator.restore()
        #expect(harness.coordinator.isInlineDockVisible)
        #expect(harness.coordinator.minimizedOverlayClearance == 0)

        // Expand bidirectionally from inline dock -> full sheet.
        harness.coordinator.expandToFullSheet()
        #expect(harness.coordinator.isFullSheetPresented)
        #expect(harness.coordinator.presentedSheetSession?.id == session.id)

        // Switch back from full sheet -> inline dock without triggering minimize on sheet dismiss.
        harness.coordinator.sheetDidAppear(session)
        harness.coordinator.switchToInlineDock()
        #expect(!harness.coordinator.isInlineDockVisible)
        #expect(harness.coordinator.presentedSheetSession == nil)
        harness.coordinator.handleSheetDismissed()
        #expect(harness.coordinator.isInlineDockVisible)
        #expect(harness.coordinator.activeSession?.id == session.id)
        #expect(session.viewModel.content == "@charlie Working on a reply")
    }

    @Test func interactiveSwipeDownMinimizesAndAutosavesNonEmptyDraft() {
        let harness = Harness()
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .newPost)))
        let session = harness.coordinator.activeSession!
        session.viewModel.content = "Keep this thought safe"

        // Simulate SwiftUI clearing presentedSheetSession and invoking onDismiss after drag-down.
        harness.coordinator.sheetDidAppear(session)
        harness.coordinator.presentedSheetSession = nil
        var afterDismissCalled = false
        harness.coordinator.handleSheetDismissed {
            afterDismissCalled = true
        }

        #expect(afterDismissCalled)
        #expect(harness.coordinator.isMinimizedPillVisible)
        #expect(harness.coordinator.activeSession?.id == session.id)
        #expect(harness.draftStore.drafts(for: "user-1").count == 1)
    }

    @Test func explicitFinishDoesNotMinimizeOnSheetDismiss() {
        let harness = Harness()
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .newPost)))
        let session = harness.coordinator.activeSession!
        session.viewModel.content = "Discard me explicitly"
        harness.coordinator.sheetDidAppear(session)

        harness.coordinator.finishSession(session, discardDraft: true)
        #expect(!harness.coordinator.hasActiveSession)
        #expect(harness.coordinator.presentedSheetSession == nil)
        harness.coordinator.handleSheetDismissed()
        #expect(!harness.coordinator.hasActiveSession)
    }

    @Test func repliesArrivingDuringDismissalWaitTheirTurnAndIgnoreLateCallbacks() throws {
        let harness = Harness()
        let coordinator = harness.coordinator
        coordinator.open(.init(wrapper: .init(context: .newPost)))
        let first = try #require(coordinator.activeSession)
        coordinator.sheetDidAppear(first)
        coordinator.minimize()

        for id in ["b", "c"] {
            let status = harness.makeStatus(id: id, username: id)
            coordinator.open(.init(wrapper: .init(context: .reply(to: status))))
        }
        #expect(!coordinator.hasActiveSession && coordinator.presentedSheetSession == nil)
        var afterDismissCount = 0
        coordinator.handleSheetDismissed { afterDismissCount += 1 }
        let second = try #require(coordinator.activeSession)
        #expect(second.targetIdentityKey == "reply:b")
        #expect(coordinator.presentedSheetSession === second)
        coordinator.sheetDidAppear(second)
        second.viewModel.content = "@b Keep this"
        coordinator.handleSheetDismissed { afterDismissCount += 1 }
        #expect(afterDismissCount == 1)
        #expect(coordinator.activeSession === second && coordinator.isFullSheetPresented)
        #expect(second.viewModel.content == "@b Keep this")

        coordinator.finishSession(second, discardDraft: true)
        #expect(coordinator.presentedSheetSession == nil)
        coordinator.handleSheetDismissed()
        #expect(coordinator.presentedSheetSession?.targetIdentityKey == "reply:c")
    }

    @Test func incomingReplyDuringInteractiveDismissalPreservesExistingDraft() throws {
        let harness = Harness()
        let coordinator = harness.coordinator
        coordinator.open(.init(wrapper: .init(context: .newPost)))
        let original = try #require(coordinator.activeSession)
        original.viewModel.content = "Keep me"
        coordinator.sheetDidAppear(original)
        coordinator.presentedSheetSession = nil
        let target = harness.makeStatus(id: "b", username: "dana")
        coordinator.open(.init(wrapper: .init(context: .reply(to: target))))
        #expect(coordinator.pendingConflict == nil)
        coordinator.handleSheetDismissed()
        #expect(coordinator.pendingConflict?.incoming.targetIdentityKey == "reply:b")
        #expect(coordinator.isMinimizedPillVisible && coordinator.activeSession === original)
        coordinator.resolveConflictResumeCurrent()
        #expect(coordinator.presentedSheetSession === original && original.viewModel.content == "Keep me")
    }

    @Test func accountChangeInvalidatesQueuedLaunchAndRootDismissalCallback() throws {
        let harness = Harness()
        let coordinator = harness.coordinator
        coordinator.open(.init(wrapper: .init(context: .newPost)))
        coordinator.sheetDidAppear(try #require(coordinator.activeSession))
        coordinator.minimize()
        coordinator.open(.init(wrapper: .init(context: .newPost)))
        var completeModal: (() -> Void)?
        coordinator.open(.init(wrapper: .init(context: .newPost), dismissOverlyingModal: { completeModal = $0 }))
        let client = harness.client
        coordinator.configure(accountSessionID: "other", dismissOverlyingRootSheet: { $0() }) { request in
            Issue.record("Launched a request from another account")
            return ComposeLiveSession(context: request.wrapper.context, apiClient: client)
        }
        completeModal?()
        coordinator.handleSheetDismissed()
        #expect(!coordinator.hasActiveSession)
    }

    @Test func dismissedEditorDoesNotReopenForDuplicateTapOrOutgoingAccount() throws {
        let harness = Harness()
        let coordinator = harness.coordinator
        let request = ComposeLaunchRequest(wrapper: .init(context: .newPost))
        coordinator.open(request)
        coordinator.sheetDidAppear(try #require(coordinator.activeSession))
        coordinator.open(request)
        coordinator.minimize()
        coordinator.handleSheetDismissed()
        #expect(!coordinator.hasActiveSession)

        coordinator.open(request)
        coordinator.sheetDidAppear(try #require(coordinator.activeSession))
        coordinator.minimize()
        coordinator.open(request)
        var switched = false
        coordinator.confirmBeforeAccountChange { switched = true }
        coordinator.handleSheetDismissed()
        #expect(switched && !coordinator.hasActiveSession)
    }

    @Test func restoreBeforeDismissalWaitsAndDockRechecksLayout() throws {
        let harness = Harness()
        let coordinator = harness.coordinator
        coordinator.open(.init(wrapper: .init(context: .newPost)))
        let session = try #require(coordinator.activeSession)
        session.viewModel.content = "Continue"
        coordinator.sheetDidAppear(session)
        coordinator.minimize()
        coordinator.restore()
        #expect(coordinator.presentedSheetSession == nil)
        coordinator.handleSheetDismissed()
        #expect(coordinator.presentedSheetSession === session)
        coordinator.sheetDidAppear(session)
        coordinator.switchToInlineDock()
        coordinator.configure(dismissOverlyingRootSheet: { $0() }, inlineDockAllowed: { false }) { _ in session }
        coordinator.handleSheetDismissed()
        #expect(coordinator.isFullSheetPresented && coordinator.presentedSheetSession === session)
        #expect(session.viewModel.content == "Continue")
    }

    @Test func editContextStaysMinimizableAndDisallowsDraftSave() {
        let harness = Harness()
        let status = harness.makeStatus(id: "edit-1", username: "alice")
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .edit(status: status))))
        let session = harness.coordinator.activeSession!

        #expect(session.hasMinimizableContent)
        #expect(!session.canSaveAsDraft)

        harness.coordinator.minimize()
        #expect(harness.coordinator.isMinimizedPillVisible)
        #expect(harness.draftStore.drafts(for: "user-1").isEmpty)
    }

    @Test func reopenSameTargetRestoresAndDifferentTargetTriggersConflict() {
        let harness = Harness()
        let statusA = harness.makeStatus(id: "a", username: "alice")
        let statusB = harness.makeStatus(id: "b", username: "bob")

        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .reply(to: statusA))))
        let sessionA = harness.coordinator.activeSession!
        sessionA.viewModel.content = "@alice Reply A body"
        harness.coordinator.minimize()
        #expect(harness.coordinator.isMinimizedPillVisible)

        // Same target reopens the existing live session without prompting.
        harness.coordinator.open(
            ComposeLaunchRequest(
                wrapper: ComposeContextWrapper(context: .reply(to: statusA)),
                preferredMode: .inlineDock
            )
        )
        #expect(harness.coordinator.pendingConflict == nil)
        #expect(harness.coordinator.activeSession?.id == sessionA.id)
        #expect(harness.coordinator.isInlineDockVisible)

        // Different target while non-empty raises conflict.
        harness.coordinator.minimize()
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .reply(to: statusB))))
        #expect(harness.coordinator.pendingConflict != nil)

        // Resume keeps session A.
        harness.coordinator.resolveConflictResumeCurrent()
        #expect(harness.coordinator.pendingConflict == nil)
        #expect(harness.coordinator.activeSession?.id == sessionA.id)

        // Save & start new saves session A as manual draft and opens session B.
        harness.coordinator.minimize()
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .reply(to: statusB))))
        harness.coordinator.resolveConflictSaveAndStartNew()
        #expect(harness.coordinator.pendingConflict == nil)
        #expect(harness.coordinator.activeSession?.id != sessionA.id)
        #expect(harness.coordinator.activeSession?.targetIdentityKey == "reply:b")
        #expect(harness.draftStore.drafts(for: "user-1").contains(where: { $0.category == .manual }))

        // Discard & start new discards session B without saving it and opens newPost.
        let sessionB = harness.coordinator.activeSession!
        sessionB.viewModel.content = "Temporary B"
        harness.coordinator.minimize()
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .newPost)))
        harness.coordinator.resolveConflictDiscardAndStartNew()
        #expect(harness.coordinator.activeSession?.targetIdentityKey == "newPost")
        #expect(sessionB.isTornDown)
    }

    @Test func oldConflictAndDiscardBindingsCannotRepublishOrDismissNewAlerts() throws {
        let harness = Harness()
        let coordinator = harness.coordinator
        coordinator.open(.init(wrapper: .init(context: .newPost)))
        let session = try #require(coordinator.activeSession)
        session.viewModel.content = "Original"
        coordinator.minimize()
        let target = harness.makeStatus(id: "reply", username: "dana")
        let reply = ComposeLaunchRequest(wrapper: .init(context: .reply(to: target)))
        var changes = 0
        let observation = coordinator.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }

        coordinator.open(reply)
        let conflict = coordinator.conflictAlertBinding
        coordinator.cancelConflict()
        coordinator.open(reply)
        let nextID = try #require(coordinator.pendingConflict?.id)
        changes = 0
        conflict.wrappedValue = false
        #expect(changes == 0 && coordinator.pendingConflict?.id == nextID)
        let resume = coordinator.conflictAlertBinding
        coordinator.resolveConflictResumeCurrent()
        changes = 0
        resume.wrappedValue = false
        resume.wrappedValue = false
        #expect(changes == 0 && coordinator.presentedSheetSession === session)

        coordinator.minimize()
        coordinator.requestCloseMinimized()
        let cancel = coordinator.discardAlertBinding
        cancel.wrappedValue = false
        #expect(!coordinator.showsMinimizedDiscardConfirmation && coordinator.activeSession === session)
        coordinator.requestCloseMinimized()
        changes = 0
        cancel.wrappedValue = false
        #expect(changes == 0 && coordinator.showsMinimizedDiscardConfirmation)
        let discard = coordinator.discardAlertBinding
        coordinator.discardMinimizedAndClose()
        changes = 0
        discard.wrappedValue = false
        discard.wrappedValue = false
        #expect(changes == 0 && !coordinator.hasActiveSession)
    }

    @Test func accountAlertDismissalIsIdempotentAndBoundToItsOwnRequest() {
        let harness = Harness()
        let coordinator = harness.coordinator
        let status = harness.makeStatus(id: "edit", username: "alice")
        coordinator.open(.init(wrapper: .init(context: .edit(status: status))))
        coordinator.minimize()
        var switches = 0
        var cancellations = 0
        coordinator.confirmBeforeAccountChange(onCancel: { cancellations += 1 }) { switches += 1 }
        let old = coordinator.accountSwitchAlertBinding
        coordinator.cancelAccountChange()
        coordinator.confirmBeforeAccountChange(onCancel: { cancellations += 1 }) { switches += 1 }
        var changes = 0
        let observation = coordinator.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        old.wrappedValue = false
        #expect(changes == 0 && coordinator.pendingAccountSwitchAlertPresented)
        let current = coordinator.accountSwitchAlertBinding
        coordinator.confirmDiscardAndProceedAccountChange()
        changes = 0
        current.wrappedValue = false
        current.wrappedValue = false
        #expect(changes == 0 && !coordinator.pendingAccountSwitchAlertPresented)
        #expect(switches == 1 && cancellations == 1)
    }

    @Test func accountChangeAutosavesRegularDraftAndPromptsForEdit() {
        let harness = Harness()
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .newPost)))
        harness.coordinator.activeSession?.viewModel.content = "Autosave before switching"
        harness.coordinator.minimize()

        var switched = false
        harness.coordinator.confirmBeforeAccountChange {
            switched = true
        }
        #expect(switched)
        #expect(!harness.coordinator.hasActiveSession)
        #expect(!harness.coordinator.pendingAccountSwitchAlertPresented)
        #expect(harness.draftStore.drafts(for: "user-1").count == 1)

        // Editing cannot be saved as a draft -> requires explicit confirmation.
        let status = harness.makeStatus(id: "edit-2", username: "alice")
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .edit(status: status))))
        harness.coordinator.minimize()

        var editSwitched = false
        harness.coordinator.confirmBeforeAccountChange {
            editSwitched = true
        }
        #expect(!editSwitched)
        #expect(harness.coordinator.pendingAccountSwitchAlertPresented)

        harness.coordinator.cancelAccountChange()
        #expect(!editSwitched)
        #expect(harness.coordinator.hasActiveSession)

        harness.coordinator.confirmBeforeAccountChange {
            editSwitched = true
        }
        harness.coordinator.confirmDiscardAndProceedAccountChange()
        #expect(editSwitched)
        #expect(!harness.coordinator.hasActiveSession)
    }

    @Test func replacedPushNeverDiscardsTheEditAwaitingConfirmation() throws {
        let harness = Harness()
        let status = harness.makeStatus(id: "keep", username: "alice")
        let coordinator = harness.coordinator
        coordinator.open(.init(wrapper: .init(context: .edit(status: status))))
        coordinator.minimize()
        let editing = try #require(coordinator.activeSession)
        let requestID = UUID()
        var currentID = requestID
        var cancelled = false
        coordinator.confirmBeforeAccountChange(isCurrent: { currentID == requestID }, onCancel: {
            cancelled = true
        }) { Issue.record("A superseded notification switched accounts") }
        try #require(coordinator.pendingAccountSwitchAlertPresented)
        currentID = UUID()
        coordinator.confirmDiscardAndProceedAccountChange()
        #expect(cancelled && !editing.isTornDown)
        #expect(coordinator.activeSession === editing)
        coordinator.cancelAccountChange()
        coordinator.confirmDiscardAndProceedAccountChange()
        #expect(coordinator.activeSession === editing)
        coordinator.closeActiveSession(discardDraft: true)
    }

    @Test func scenePhaseBackgroundAutosavesAndIncomingSharedHandoffExpands() {
        let harness = Harness()
        #expect(!harness.coordinator.handleIncomingSharedHandoffIfMinimized())

        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .newPost)))
        let session = harness.coordinator.activeSession!
        session.viewModel.content = "Save on background"
        harness.coordinator.minimize()

        // Clear any draft saved at minimize time so we specifically assert background autosave.
        if let id = session.viewModel.activeDraftID {
            _ = harness.draftStore.removeDraft(id: id)
            session.viewModel.clearActiveDraftReference()
        }
        harness.coordinator.handleScenePhaseChange(.background)
        #expect(session.isSceneActive == false)
        #expect(harness.draftStore.drafts(for: "user-1").count == 1)

        harness.coordinator.handleScenePhaseChange(.active)
        #expect(session.isSceneActive == true)

        #expect(harness.coordinator.handleIncomingSharedHandoffIfMinimized())
        #expect(harness.coordinator.isFullSheetPresented)
        #expect(harness.coordinator.presentedSheetSession?.id == session.id)
    }

    @Test func backgroundDuringFullSheetToDockDismissalAutosavesAndSharedHandoffCancelsDock() throws {
        let harness = Harness()
        let coordinator = harness.coordinator
        coordinator.open(.init(wrapper: .init(context: .newPost)))
        let session = try #require(coordinator.activeSession)
        session.viewModel.content = "Mid-transition draft"
        coordinator.sheetDidAppear(session)

        coordinator.switchToInlineDock()
        #expect(coordinator.presentedSheetSession == nil)
        #expect(coordinator.mode == .fullSheet)
        #expect(harness.draftStore.drafts(for: "user-1").isEmpty)

        coordinator.handleScenePhaseChange(.background)
        #expect(harness.draftStore.drafts(for: "user-1").count == 1)

        coordinator.handleScenePhaseChange(.active)
        #expect(coordinator.handleIncomingSharedHandoffIfMinimized())
        coordinator.handleSheetDismissed()
        #expect(coordinator.isFullSheetPresented)
        #expect(coordinator.presentedSheetSession === session)
    }

    @Test func inlineDockFallsBackToFullSheetWhenDisallowed() {
        let harness = Harness(allowInlineDock: false)
        let status = harness.makeStatus(id: "s-compact", username: "charlie")
        harness.coordinator.open(
            ComposeLaunchRequest(
                wrapper: ComposeContextWrapper(context: .reply(to: status)),
                preferredMode: .inlineDock
            )
        )
        #expect(harness.coordinator.isFullSheetPresented)
        harness.coordinator.switchToInlineDock()
        #expect(harness.coordinator.isFullSheetPresented)
    }

    @Test func pillSummaryTextReflectsReplyBodyAndStripsAutoMentionPrefix() {
        let harness = Harness()
        let status = harness.makeStatus(id: "s-9", username: "charlie")
        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .reply(to: status))))
        let session = harness.coordinator.activeSession!
        session.viewModel.content = "\(session.viewModel.autoGeneratedReplyPrefix)Hello   world\nline two"

        #expect(session.pillSummaryText.contains("@charlie"))
        #expect(session.pillSummaryText.contains("Hello world line two"))
    }

    @Test func rootTabCoordinatorSeparatesFullComposerFromMinimizedPill() {
        let harness = Harness()
        let root = RootTabCoordinator()
        root.composeSessionCoordinator = harness.coordinator

        #expect(!root.isFullComposerPresented)
        #expect(root.canOpenDrawerBySwipe(isRTL: false, leftSwipeAction: PostSwipeAction.none, rightSwipeAction: PostSwipeAction.none))

        harness.coordinator.open(ComposeLaunchRequest(wrapper: ComposeContextWrapper(context: .newPost)))
        harness.coordinator.activeSession?.viewModel.content = "Draft text"
        #expect(root.isFullComposerPresented)
        #expect(!root.canOpenDrawerBySwipe(isRTL: false, leftSwipeAction: PostSwipeAction.none, rightSwipeAction: PostSwipeAction.none))

        harness.coordinator.minimize()
        #expect(!root.isFullComposerPresented)
        #expect(root.canOpenDrawerBySwipe(isRTL: false, leftSwipeAction: PostSwipeAction.none, rightSwipeAction: PostSwipeAction.none))

        root.presentSettings()
        #expect(root.presentedSheet == .settings)
    }

    // MARK: - Test Harness

    @MainActor
    private final class Harness {
        let coordinator = ComposeSessionCoordinator()
        let draftStore: ComposeDraftStore
        let client: MastodonClient
        private let suiteName: String

        init(allowInlineDock: Bool = true) {
            let suite = "compose-session-coordinator-tests-\(UUID().uuidString)"
            self.suiteName = suite
            let defaults = UserDefaults(suiteName: suite)!
            let store = ComposeDraftStore(userDefaults: defaults)
            self.draftStore = store

            let config = URLSessionConfiguration.ephemeral
            let client = MastodonClient(
                baseURL: URL(string: "https://example.invalid")!,
                session: URLSession(configuration: config),
                authInterceptor: .staticToken("test-token")
            )
            self.client = client

            coordinator.configure(
                dismissOverlyingRootSheet: { $0() },
                inlineDockAllowed: { allowInlineDock },
                sessionFactory: { request in
                    ComposeLiveSession(
                        context: request.wrapper.context,
                        apiClient: client,
                        currentUserID: "user-1",
                        draftStore: store,
                        initialDraft: request.wrapper.draft,
                        sharedImport: request.wrapper.sharedImport,
                        onPublish: request.onPublish
                    )
                }
            )
        }

        nonisolated deinit {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }

        func makeStatus(id: String, username: String) -> Status {
            let author = Account(
                id: "author-\(username)",
                username: username,
                acct: username,
                displayName: username.capitalized,
                note: "",
                avatar: "",
                avatarStatic: "",
                header: "",
                headerStatic: "",
                followersCount: 1,
                followingCount: 1,
                statusesCount: 1,
                url: "https://example.invalid/@\(username)"
            )
            return Status(
                id: id,
                content: "<p>Sample status \(id)</p>",
                createdAt: Date(),
                account: author,
                mediaAttachments: [],
                favouritesCount: 0,
                reblogsCount: 0,
                repliesCount: 0,
                bookmarked: false,
                favourited: false,
                reblogged: false,
                visibility: "public",
                uri: "https://example.invalid/statuses/\(id)",
                url: URL(string: "https://example.invalid/@\(username)/\(id)")
            )
        }
    }
}
