import SwiftUI

/// The presenting screen owns these sheets even when the source post scrolls offscreen.
struct PostInteractionSheets: ViewModifier {
    @ObservedObject var actionSurface: PostActionSurfaceCenter
    @ObservedObject var interactionService: PostInteractionService
    let apiClient: MastodonAPI
    var composeAsSheet = false
    var onComposeDismiss: (() -> Void)?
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
        if composeAsSheet {
            content.sheet(item: $actionSurface.composeContext, onDismiss: onComposeDismiss) { wrapper in
                composer(wrapper)
                    .moroNavigationSheetSurface(detents: [.large])
            }
        } else {
            content.fullScreenCover(item: $actionSurface.composeContext, content: composer)
        }
    }

    private func composer(_ wrapper: ComposeContextWrapper) -> some View {
        ComposeView(
            context: wrapper.context,
            apiClient: apiClient,
            currentUserID: appState.currentAccount?.id,
            accountSwitching: ComposeAccountSwitching.live(
                sessions: settingsContext.accountSessions,
                activeSessionID: settingsContext.activeSessionID
            ),
            initialDraft: wrapper.draft,
            onDismiss: { actionSurface.composeContext = nil }
        ) { status in
            FeedCoordinator.shared.publishUpdate(.post(status))
        }
        .environmentObject(appState)
    }
}

extension View {
    func multiAccountActionSheet(
        actionSurface: PostActionSurfaceCenter,
        service: CrossAccountPostInteractionService = .shared
    ) -> some View {
        modifier(MultiAccountActionSheetHost(actionSurface: actionSurface, service: service))
    }
}

private struct MultiAccountActionSheetHost: ViewModifier {
    @ObservedObject var actionSurface: PostActionSurfaceCenter
    let service: CrossAccountPostInteractionService
    @Environment(\.settingsContext) private var settingsContext

    func body(content: Content) -> some View {
        content.sheet(item: $actionSurface.multiAccountActionRequest) { request in
            MultiAccountActionSheet(
                request: request,
                sessions: settingsContext.accountSessions,
                activeSessionID: settingsContext.activeSessionID,
                service: service
            )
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
