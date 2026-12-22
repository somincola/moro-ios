import SwiftUI

/// The presenting screen owns these sheets even when the source post scrolls offscreen.
struct PostInteractionSheets: ViewModifier {
    @ObservedObject var actionSurface: PostActionSurfaceCenter
    @ObservedObject var interactionService: PostInteractionService
    let apiClient: MastodonAPI
    var composeAsSheet = false
    var onBeforeForwardCompose: (() -> Void)?
    var onComposeDismiss: (() -> Void)?
    var dismissOverlyingModalForCompose: ((@escaping () -> Void) -> Void)?
    var onConfirmDelete: ((Status, Bool) -> Void)?
    @EnvironmentObject private var appState: AppState
    @Environment(\.settingsContext) private var settingsContext

    func body(content: Content) -> some View {
        withComposer(content)
            .multiAccountActionSheet(actionSurface: actionSurface)
            .sheet(item: $actionSurface.boostDialogStatus) { status in
                let quoteInfo = QuoteButtonInfo.forStatus(
                    status,
                    currentUserID: appState.currentAccount?.id
                )
                BoostOrQuoteDialog(
                    status: status,
                    isBoosted: status.reblogged,
                    canQuote: quoteInfo.isEnabled,
                    quoteButtonTitle: quoteInfo.title,
                    quoteButtonSubtitle: quoteInfo.subtitle,
                    onBoost: {
                        Task {
                            await interactionService.toggleBoost(status, askFirst: false)
                        }
                    },
                    onUnboost: {
                        Task {
                            await interactionService.toggleBoost(status, askFirst: false)
                        }
                    },
                    onQuote: {
                        actionSurface.startQuote(from: status)
                    },
                    onDismiss: {
                        actionSurface.dismissBoostDialog()
                    }
                )
            }
            .alert(item: Binding(
                get: { interactionService.activeAlert },
                set: { _ in interactionService.activeAlert = nil }
            )) { alert in
                switch alert {
                case .confirmBoost(let didConfirm):
                    return Alert(
                        title: Text(MoroL10n.StatusDetail.confirmBoostTitle),
                        message: Text(MoroL10n.StatusDetail.confirmBoostMessage),
                        primaryButton: .default(Text(MoroL10n.StatusDetail.boost)) {
                            didConfirm(true)
                        },
                        secondaryButton: .cancel(Text(MoroL10n.StatusDetail.cancel)) {
                            didConfirm(false)
                        }
                    )
                }
            }
            .alert(MoroL10n.ComposeDrafts.deleteConfirmTitle, isPresented: Binding(
                get: { onConfirmDelete != nil && actionSurface.deleteRequest != nil },
                set: {
                    if !$0 { actionSurface.clearDeleteRequest() }
                }
            )) {
                Button(
                    actionSurface.deleteRequest?.shouldRedraft == true
                        ? MoroL10n.ComposeDrafts.deleteAndRedraftAction
                        : MoroL10n.ComposeDrafts.deleteAction,
                    role: .destructive
                ) {
                    if let request = actionSurface.deleteRequest {
                        onConfirmDelete?(request.status, request.shouldRedraft)
                    }
                    actionSurface.clearDeleteRequest()
                }
                Button(MoroL10n.Common.cancel, role: .cancel) {
                    actionSurface.clearDeleteRequest()
                }
            } message: {
                Text(MoroL10n.ComposeDrafts.deleteConfirmMessage)
            }
            .sheet(item: $actionSurface.reportStatus) { status in
                ReportView(
                    status: status,
                    apiClient: apiClient,
                    onDismiss: { actionSurface.dismissReport() }
                )
            }
    }

    @ViewBuilder private func withComposer(_ content: Content) -> some View {
        content.routedComposePresentation(
            actionSurface: actionSurface,
            apiClient: apiClient,
            composeAsSheet: composeAsSheet,
            onBeforeForward: onBeforeForwardCompose,
            onComposeDismiss: onComposeDismiss,
            dismissOverlyingModal: dismissOverlyingModalForCompose
        )
    }
}

extension View {
    /// Routes `actionSurface.composeContext` to the scene-scoped `ComposeSessionCoordinator`
    /// when hosted inside `MainTabView`, preserving standalone modal presentation in harnesses.
    func routedComposePresentation(
        actionSurface: PostActionSurfaceCenter,
        apiClient: MastodonAPI,
        composeAsSheet: Bool = false,
        onBeforeForward: (() -> Void)? = nil,
        onComposeDismiss: (() -> Void)? = nil,
        onPublish: ((ComposeContextWrapper, String) -> Void)? = nil,
        dismissOverlyingModal: ((@escaping () -> Void) -> Void)? = nil
    ) -> some View {
        modifier(
            RoutedComposePresentationModifier(
                actionSurface: actionSurface,
                apiClient: apiClient,
                composeAsSheet: composeAsSheet,
                onBeforeForward: onBeforeForward,
                onComposeDismiss: onComposeDismiss,
                onPublish: onPublish,
                dismissOverlyingModal: dismissOverlyingModal
            )
        )
    }

    func multiAccountActionSheet(
        actionSurface: PostActionSurfaceCenter,
        service: CrossAccountPostInteractionService? = nil
    ) -> some View {
        modifier(MultiAccountActionSheetHost(actionSurface: actionSurface, service: service ?? .shared))
    }
}

private struct RoutedComposePresentationModifier: ViewModifier {
    @ObservedObject var actionSurface: PostActionSurfaceCenter
    let apiClient: MastodonAPI
    let composeAsSheet: Bool
    let onBeforeForward: (() -> Void)?
    let onComposeDismiss: (() -> Void)?
    let onPublish: ((ComposeContextWrapper, String) -> Void)?
    let dismissOverlyingModal: ((@escaping () -> Void) -> Void)?

    @Environment(\.composeSessionCoordinator) private var composeCoordinator
    @Environment(\.settingsContext) private var settingsContext
    @EnvironmentObject private var appState: AppState

    func body(content: Content) -> some View {
        if let composeCoordinator {
            content.onChange(of: actionSurface.composeContext?.id, initial: true) { _, _ in
                guard let wrapper = actionSurface.composeContext else { return }
                actionSurface.composeContext = nil
                onBeforeForward?()
                composeCoordinator.open(
                    ComposeLaunchRequest(
                        wrapper: wrapper,
                        onPublish: { status in
                            onPublish?(wrapper, status.id)
                        },
                        dismissOverlyingModal: dismissOverlyingModal
                    )
                )
            }
        } else if composeAsSheet {
            content.sheet(item: $actionSurface.composeContext, onDismiss: onComposeDismiss) { wrapper in
                standaloneComposer(wrapper)
                    .moroNavigationSheetSurface(detents: [.large])
            }
        } else {
            content.fullScreenCover(item: $actionSurface.composeContext, onDismiss: onComposeDismiss) { wrapper in
                standaloneComposer(wrapper)
            }
        }
    }

    private func standaloneComposer(_ wrapper: ComposeContextWrapper) -> some View {
        ComposeView(
            context: wrapper.context,
            apiClient: apiClient,
            currentUserID: appState.currentAccount?.id,
            accountSwitching: ComposeAccountSwitching.live(
                sessions: settingsContext.accountSessions,
                activeSessionID: settingsContext.activeSessionID
            ),
            initialPostingSessionID: wrapper.initialPostingSessionID,
            initialDraft: wrapper.draft,
            onDismiss: {
                onBeforeForward?()
                actionSurface.composeContext = nil
            }
        ) { status in
            onPublish?(wrapper, status.id)
        }
        .environmentObject(appState)
    }
}

private struct MultiAccountActionSheetHost: ViewModifier {
    @ObservedObject var actionSurface: PostActionSurfaceCenter
    let service: CrossAccountPostInteractionService
    @Environment(\.settingsContext) private var settingsContext
    @Environment(\.moroTheme) private var theme
    @State private var pendingReplySelection: (request: MultiAccountReplyRequest, account: ComposePostingAccount)?

    func body(content: Content) -> some View {
        content
            .sheet(item: $actionSurface.multiAccountActionRequest) { request in
                MultiAccountActionSheet(
                    request: request,
                    sessions: settingsContext.accountSessions,
                    activeSessionID: settingsContext.activeSessionID,
                    service: service
                )
            }
            .sheet(
                item: $actionSurface.multiAccountReplyRequest,
                onDismiss: {
                    guard let pending = pendingReplySelection else { return }
                    pendingReplySelection = nil
                    pending.request.onSelectAccount(pending.account)
                }
            ) { request in
                let accounts = ComposeAccountSwitching.orderedAccounts(
                    from: settingsContext.accountSessions,
                    activeSessionID: settingsContext.activeSessionID
                )
                ComposeAccountPickerSheet(
                    accounts: accounts,
                    selectedSessionID: settingsContext.activeSessionID,
                    headerTitle: MoroL10n.MultiAccountAction.titleReply,
                    headerIcon: theme.icons.systemName(for: .postReply, active: true),
                    headerIconColor: theme.colors.primary500
                ) { account in
                    pendingReplySelection = (request, account)
                    actionSurface.dismissMultiAccountReply()
                }
            }
    }
}

/// Lists with navigation-only cards still offer the full set of actions when opening media.
struct MediaPreviewActionSource: ViewModifier {
    let apiClient: MastodonAPI
    @Environment(\.appRouter) private var router
    @EnvironmentObject private var appState: AppState
    @StateObject private var surface = PostActionSurfaceCenter()
    @StateObject private var interactions: PostInteractionService
    @StateObject private var menu: PostMenuActionCenter

    init(apiClient: MastodonAPI) {
        self.apiClient = apiClient
        _interactions = StateObject(wrappedValue: PostInteractionService(apiClient: apiClient))
        _menu = StateObject(wrappedValue: PostMenuActionCenter(apiClient: apiClient))
    }

    func body(content: Content) -> some View {
        content
            .environment(\.mediaPreviewHandlers, PostInteractionHandlers(
                interactionService: interactions, actionSurface: surface, postMenuActionCenter: menu,
                apiClient: apiClient, appState: appState, router: router, onRemoveStatus: nil))
            .modifier(PostInteractionSheets(actionSurface: surface, interactionService: interactions, apiClient: apiClient))
    }
}
