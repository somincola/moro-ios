//
//  InteractionsCustomizationSettingsView.swift
//  moro
//
//  Centralized settings for gestures, long-press quick actions, navigation layout,
//  and device-local system notification customization.
//

import SwiftUI

struct InteractionsCustomizationSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.moroTheme) private var theme
    @Environment(\.settingsContext) private var settingsContext

    var body: some View {
        MoroSettingsList {
            Section {
                Toggle(
                    MoroL10n.InteractionsCustomization.toolbarLongPressTitle,
                    isOn: $settings.postToolbarLongPressEnabled
                )
                .accessibilityIdentifier("settings.interactions.toolbarLongPress")

                NavigationLink {
                    PostSwipeGesturesSettingsView()
                } label: {
                    LabeledContent {
                        Text(settings.postSwipeSummary)
                            .foregroundStyle(theme.colors.textSecondary)
                    } label: {
                        Text(MoroL10n.PostSwipe.settingsTitle)
                            .foregroundStyle(theme.colors.textPrimary)
                    }
                }
                .accessibilityIdentifier("settings.reading.postSwipeGestures")

                NavigationLink {
                    NotificationSwipeSettingsView()
                } label: {
                    LabeledContent {
                        Text(
                            settings.notificationSwipes.enabled
                                ? MoroL10n.SettingsSwitch.on
                                : MoroL10n.SettingsSwitch.off
                        )
                        .foregroundStyle(theme.colors.textSecondary)
                    } label: {
                        Text(MoroL10n.NotificationSwipe.title)
                            .foregroundStyle(theme.colors.textPrimary)
                    }
                }
                .accessibilityIdentifier("notificationSettings.swipes")
            } header: {
                MoroSettingsSectionHeader(title: MoroL10n.InteractionsCustomization.gesturesActionsSection)
            } footer: {
                Text(MoroL10n.InteractionsCustomization.toolbarLongPressFooter)
            }

            if let coordinator = settingsContext.tabCoordinator {
                Section {
                    navigationCustomizationLink(coordinator)
                } header: {
                    MoroSettingsSectionHeader(title: MoroL10n.InteractionsCustomization.navigationInterfaceSection)
                } footer: {
                    Text(MoroL10n.InteractionsCustomization.navigationFooter)
                }
            }

            if PushRegistrationCenter.isPushCapabilityEnabled {
                Section {
                    NavigationLink(MoroL10n.PushLayout.settingsTitle) {
                        PushNotificationLayoutSettingsView()
                    }
                    .accessibilityIdentifier("settings.interactions.pushLayout")

                    NavigationLink {
                        PushQuickActionsSettingsView()
                    } label: {
                        LabeledContent {
                            PushQuickActionsSummaryText()
                        } label: {
                            Text(MoroL10n.PushQuickActions.settingsTitle)
                                .foregroundStyle(theme.colors.textPrimary)
                        }
                    }
                    .accessibilityIdentifier("settings.interactions.pushQuickActions")
                } header: {
                    MoroSettingsSectionHeader(title: MoroL10n.InteractionsCustomization.systemNotificationsSection)
                }
            }
        }
        .moroSettingsSwitchStyle()
        .moroSettingsListChrome()
        .textCase(nil)
        .navigationTitle(MoroL10n.Settings.interactionsCustomization)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func navigationCustomizationLink(_ coordinator: RootTabCoordinator) -> some View {
        let label = Text(MoroL10n.NavigationCustomization.title)
            .foregroundStyle(theme.colors.textPrimary)
        if settingsContext.isSettingsTab {
            Button(action: coordinator.presentNavigationCustomization) {
                HStack {
                    label
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.colors.textTertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.navigationCustomization")
        } else {
            NavigationLink {
                NavigationCustomizationView(
                    coordinator: coordinator,
                    accountHandle: settingsContext.activeAccountHandle
                )
            } label: {
                label
            }
            .accessibilityIdentifier("settings.navigationCustomization")
        }
    }
}
