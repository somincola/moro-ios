//
//  PushQuickActionsSettingsView.swift
//  moro
//
//  Device-local configuration for long-press quick actions on system push notifications
//  (toggleable actions, display order, and lock-screen authentication for boost).
//

import SwiftUI

private typealias QuickActionCopy = MoroL10n.PushQuickActions

struct PushQuickActionsSettingsView: View {
    @AppStorage(PushQuickActionConfig.storageKey, store: PushQuickActionConfig.sharedDefaults)
    private var storedConfig = Data()
    @State private var editMode: EditMode = .inactive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.moroTheme) private var theme

    #if DEBUG
    init() {
        if ProcessInfo.processInfo.environment[UITestDefaultsIsolation.environmentKey] != nil {
            _storedConfig = AppStorage(wrappedValue: Data(), PushQuickActionConfig.storageKey, store: .standard)
        }
    }
    #endif

    private var config: PushQuickActionConfig {
        .decode(storedConfig)
    }

    private func updateConfig(_ mutate: (inout PushQuickActionConfig) -> Void) {
        var updated = config
        mutate(&updated)
        guard updated != config else { return }
        if let data = try? JSONEncoder().encode(updated) {
            storedConfig = data
        }
        PushRegistrationCenter.shared.refreshNotificationCategories(config: updated)
    }

    var body: some View {
        let current = config
        MoroSettingsList {
            Section {
                ForEach(current.orderedActions) { action in
                    actionRow(action, isOn: current.isEnabled(action))
                        .deleteDisabled(true)
                }
                .onMove { source, destination in
                    updateConfig { $0.move(fromOffsets: source, toOffset: destination) }
                }
            } header: {
                MoroSettingsSectionHeader(title: QuickActionCopy.actionsSection)
            } footer: {
                Text(QuickActionCopy.actionsFooter)
            }

            if current.isEnabled(.boost) {
                Section {
                    Toggle(
                        QuickActionCopy.boostRequireAuth,
                        isOn: Binding(
                            get: { current.boostRequiresAuthentication },
                            set: { enabled in
                                updateConfig { $0.boostRequiresAuthentication = enabled }
                            }
                        )
                    )
                    .foregroundStyle(theme.colors.textPrimary)
                    .accessibilityIdentifier("pushQuickActions.boostRequireAuth")
                } header: {
                    MoroSettingsSectionHeader(title: QuickActionCopy.securitySection)
                } footer: {
                    Text(QuickActionCopy.boostRequireAuthFooter)
                }
            }
        }
        .moroSettingsSwitchStyle()
        .moroSettingsListChrome()
        .textCase(nil)
        .environment(\.editMode, $editMode)
        .navigationTitle(QuickActionCopy.settingsTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if current != PushQuickActionConfig() {
                    Button(MoroL10n.NavigationCustomization.restore) {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                            storedConfig = Data()
                            PushRegistrationCenter.shared.refreshNotificationCategories(config: PushQuickActionConfig())
                        }
                    }
                    .accessibilityIdentifier("pushQuickActions.reset")
                }

                Button(editMode == .active ? MoroL10n.Common.done : QuickActionCopy.reorder) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        editMode = editMode == .active ? .inactive : .active
                    }
                }
                .accessibilityIdentifier("pushQuickActions.reorder")
            }
        }
        .accessibilityIdentifier("pushQuickActions.page")
    }

    private func actionRow(_ action: PushQuickAction, isOn: Bool) -> some View {
        Toggle(
            isOn: Binding(
                get: { isOn },
                set: { enabled in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                        updateConfig { $0.setEnabled(action, enabled) }
                    }
                }
            )
        ) {
            HStack(spacing: 12) {
                Image(systemName: action.systemImageName)
                    .moroScaledFont(size: MoroSettingsMetrics.iconPointSize, weight: .regular)
                    .foregroundStyle(theme.colors.textPrimary)
                    .frame(width: 24, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(action.localizedTitle)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text(action.localizedSubtitle)
                        .font(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
            }
        }
        .accessibilityIdentifier("pushQuickActions.toggle.\(action.rawValue)")
    }
}

/// Live trailing summary text for links pointing to `PushQuickActionsSettingsView`.
struct PushQuickActionsSummaryText: View {
    @AppStorage(PushQuickActionConfig.storageKey, store: PushQuickActionConfig.sharedDefaults)
    private var storedConfig = Data()
    @Environment(\.moroTheme) private var theme

    #if DEBUG
    init() {
        if ProcessInfo.processInfo.environment[UITestDefaultsIsolation.environmentKey] != nil {
            _storedConfig = AppStorage(wrappedValue: Data(), PushQuickActionConfig.storageKey, store: .standard)
        }
    }
    #endif

    var body: some View {
        Text(PushQuickActionConfig.decode(storedConfig).localizedSummary)
            .foregroundStyle(theme.colors.textSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

#Preview {
    NavigationStack { PushQuickActionsSettingsView() }
        .moroTheme(MoroTheme())
}
