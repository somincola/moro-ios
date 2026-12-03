//
//  CloudSyncSettingsView.swift
//  moro
//
//  Settings screen for iCloud Key-Value Storage cross-device sync.
//

import SwiftUI

struct CloudSyncSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var cloudSync = CloudSettingsSync.shared
    @Environment(\.moroTheme) private var theme

    var body: some View {
        MoroSettingsList {
            Section {
                Toggle(MoroL10n.CloudSync.enableToggle, isOn: $settings.iCloudSyncEnabled)
                    .accessibilityIdentifier("settings.cloudSync.toggle")
                    .onChange(of: settings.iCloudSyncEnabled) { _, enabled in
                        if enabled {
                            _ = cloudSync.syncNow()
                        }
                    }
            } header: {
                MoroSettingsSectionHeader(title: MoroL10n.CloudSync.sectionTitle)
            } footer: {
                Text(MoroL10n.CloudSync.enableFooter)
            }

            if settings.iCloudSyncEnabled {
                Section {
                    Button {
                        _ = cloudSync.syncNow()
                        AppFeedbackCenter.shared.showSuccess(MoroL10n.CloudSync.syncedToast)
                    } label: {
                        Label(MoroL10n.CloudSync.syncNow, systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(theme.colors.themeTint)
                    }
                    .accessibilityIdentifier("settings.cloudSync.syncNow")
                } footer: {
                    if let lastSyncedAt = cloudSync.lastSyncedAt {
                        Text(
                            MoroL10n.CloudSync.lastSynced(
                                lastSyncedAt.formatted(.dateTime.month().day().hour().minute())
                            )
                        )
                    } else {
                        Text(MoroL10n.CloudSync.notSyncedYet)
                    }
                }
            }

            Section {
                syncScopeRow(MoroL10n.CloudSync.scopeAppearance, icon: "circle.lefthalf.filled")
                syncScopeRow(MoroL10n.CloudSync.scopeReading, icon: "text.book.closed")
                syncScopeRow(MoroL10n.CloudSync.scopeLists, icon: "list.bullet.rectangle.portrait")
                syncScopeRow(MoroL10n.CloudSync.scopeRemoteInstances, icon: "globe.americas")
            } header: {
                MoroSettingsSectionHeader(title: MoroL10n.CloudSync.scopeSectionTitle)
            }
        }
        .moroSettingsSwitchStyle()
        .moroSettingsListChrome()
        .navigationTitle(MoroL10n.CloudSync.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func syncScopeRow(_ title: String, icon: String) -> some View {
        HStack(spacing: MoroSettingsMetrics.iconTitleSpacing) {
            Image(systemName: icon)
                .moroScaledFont(size: MoroSettingsMetrics.iconPointSize, weight: .regular)
                .foregroundStyle(theme.colors.textSecondary)
                .frame(width: MoroSettingsMetrics.iconColumnWidth)
            Text(title)
                .font(theme.typography.body)
                .foregroundStyle(theme.colors.textPrimary)
        }
    }
}
