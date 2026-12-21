//
//  ComposeOverlayHost.swift
//  moro
//
//  Scene-level overlay hosting the minimized pill (State 1), inline browse-while-writing
//  dock (State 2), keyboard height tracking, and conflict / discard / account-switch alerts.
//

import Combine
import SwiftUI
import UIKit

struct ComposeOverlayHost: View {
    @ObservedObject var composeCoordinator: ComposeSessionCoordinator
    @ObservedObject var tabCoordinator: RootTabCoordinator
    let fallbackAccount: Account?
    let onAfterSheetDismiss: () -> Void

    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var appState: AppState
    @State private var keyboardOverlap: CGFloat = 0

    private var isObscuredByChrome: Bool {
        tabCoordinator.isDrawerPresented
            || tabCoordinator.drawerInteractiveProgress != nil
            || tabCoordinator.isAccountSwitcherPresented
            || tabCoordinator.presentedSheet != nil
            || tabCoordinator.showAddAccountLogin
    }

    private var windowBottomSafeArea: CGFloat {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        else {
            return 0
        }
        return window.safeAreaInsets.bottom
    }

    private var minimizedPillBottomPadding: CGFloat {
        let safeBottom = windowBottomSafeArea
        let baseClearance: CGFloat
        if !tabCoordinator.isTabBarHidden && tabCoordinator.tabBarTopFromBottomEdge > 0 {
            baseClearance = tabCoordinator.tabBarTopFromBottomEdge + 10
        } else if !tabCoordinator.isTabBarHidden && tabCoordinator.tabBarHeight > 0 {
            baseClearance = max(safeBottom, tabCoordinator.tabBarHeight) + 10
        } else {
            baseClearance = safeBottom == 0 ? 22 : safeBottom + 10
        }
        return baseClearance + composeCoordinator.bottomObstructionHeight
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let session = composeCoordinator.activeSession, !isObscuredByChrome {
                if composeCoordinator.mode == .minimizedPill && !composeCoordinator.isExternalKeyboardVisible {
                    ComposeMinimizedPillView(
                        session: session,
                        viewModel: session.viewModel,
                        fallbackAccount: fallbackAccount,
                        onRestore: { composeCoordinator.restore() },
                        onClose: { composeCoordinator.requestCloseMinimized() }
                    )
                    .padding(.horizontal, theme.spacing.contentHorizontalInset)
                    .padding(.bottom, minimizedPillBottomPadding)
                    .moroReadableColumn()
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .bottom).combined(with: .opacity)
                    )
                } else if composeCoordinator.mode == .inlineDock {
                    ComposeInlineDockView(
                        session: session,
                        viewModel: session.viewModel,
                        fallbackAccount: fallbackAccount,
                        bottomSafeAreaInset: keyboardOverlap > 0 ? 0 : windowBottomSafeArea,
                        canRequestFocus: {
                            composeCoordinator.activeSession === session
                                && composeCoordinator.isInlineDockVisible && !isObscuredByChrome
                        },
                        onExpandToFull: { composeCoordinator.expandToFullSheet() },
                        onMinimize: { composeCoordinator.minimize() },
                        onDismissCompleted: { finished in
                            composeCoordinator.finishSession(finished, discardDraft: false)
                            onAfterSheetDismiss()
                        }
                    )
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height.rounded(.up)
                    } action: { height in
                        composeCoordinator.updateInlineDockHeight(height, for: session)
                    }
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .bottom).combined(with: .opacity)
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        // Respect the system keyboard safe area so the inline dock rides directly above the
        // keyboard once without double-shifting from manual keyboardOverlap padding.
        .ignoresSafeArea(.container)
        .animation(
            reduceMotion ? nil : .snappy(duration: 0.24),
            value: composeCoordinator.mode
        )
        .animation(
            reduceMotion ? nil : .snappy(duration: 0.20),
            value: isObscuredByChrome
        )
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            updateKeyboardOverlap(from: note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            updateKeyboardOverlapValue(0)
        }
        .alert(
            MoroL10n.Compose.conflictTitle,
            isPresented: composeCoordinator.conflictAlertBinding
        ) {
            Button(MoroL10n.Compose.conflictResume) {
                composeCoordinator.resolveConflictResumeCurrent()
            }
            if composeCoordinator.activeSession?.canSaveAsDraft == true {
                Button(MoroL10n.Compose.conflictSaveAndNew) {
                    composeCoordinator.resolveConflictSaveAndStartNew()
                }
            }
            Button(MoroL10n.Compose.conflictDiscardAndNew, role: .destructive) {
                composeCoordinator.resolveConflictDiscardAndStartNew()
            }
            Button(MoroL10n.Common.cancel, role: .cancel) {
                composeCoordinator.cancelConflict()
            }
        } message: {
            Text(
                composeCoordinator.activeSession?.canSaveAsDraft == true
                    ? MoroL10n.Compose.conflictMessage
                    : MoroL10n.Compose.conflictMessageNoDraft
            )
        }
        .alert(
            MoroL10n.ComposeDrafts.discardTitle,
            isPresented: composeCoordinator.discardAlertBinding
        ) {
            if composeCoordinator.activeSession?.canSaveAsDraft == true {
                Button(MoroL10n.ComposeDrafts.saveDraftAction) {
                    composeCoordinator.saveMinimizedDraftAndClose()
                }
            }
            Button(MoroL10n.ComposeDrafts.discardAction, role: .destructive) {
                composeCoordinator.discardMinimizedAndClose()
            }
            Button(MoroL10n.Common.cancel, role: .cancel) {
                composeCoordinator.cancelMinimizedDiscard()
            }
        }
        .alert(
            MoroL10n.Compose.unsavedMinimizedSwitchTitle,
            isPresented: composeCoordinator.accountSwitchAlertBinding
        ) {
            Button(MoroL10n.Compose.discardAndSwitch, role: .destructive) {
                composeCoordinator.confirmDiscardAndProceedAccountChange()
            }
            Button(MoroL10n.Common.cancel, role: .cancel) {
                composeCoordinator.cancelAccountChange()
            }
        } message: {
            Text(MoroL10n.Compose.unsavedMinimizedSwitchMessage)
        }
    }

    private func updateKeyboardOverlap(from notification: Notification) {
        guard let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            return
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let screenHeight = (
            scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        )?.screen.bounds.height else {
            return
        }
        let overlap = max(0, screenHeight - endFrame.minY)
        updateKeyboardOverlapValue(overlap > 20 ? overlap : 0)
    }

    private func updateKeyboardOverlapValue(_ next: CGFloat) {
        let externalVisible = next > 20 && composeCoordinator.mode != .inlineDock
        if composeCoordinator.isExternalKeyboardVisible != externalVisible {
            composeCoordinator.isExternalKeyboardVisible = externalVisible
        }
        guard abs(keyboardOverlap - next) > 0.5 else { return }
        if reduceMotion || !composeCoordinator.isInlineDockVisible {
            keyboardOverlap = next
        } else {
            withAnimation(.easeOut(duration: 0.22)) {
                keyboardOverlap = next
            }
        }
    }
}
