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
        harness.coordinator.switchToInlineDock()
        #expect(harness.coordinator.isInlineDockVisible)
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

        harness.coordinator.finishSession(session, discardDraft: true)
        #expect(!harness.coordinator.hasActiveSession)
        #expect(harness.coordinator.presentedSheetSession == nil)
        harness.coordinator.handleSheetDismissed()
        #expect(!harness.coordinator.hasActiveSession)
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
