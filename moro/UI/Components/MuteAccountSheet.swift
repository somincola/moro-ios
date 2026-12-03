//
//  MuteAccountSheet.swift
//  moro
//
//  Duration and notification options when muting a Mastodon account.
//

import SwiftUI
import UIKit

enum MuteDuration: Int, CaseIterable, Identifiable, Hashable {
    case thirtyMinutes = 1_800
    case oneHour = 3_600
    case sixHours = 21_600
    case oneDay = 86_400
    case sevenDays = 604_800
    case indefinite = 0

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .thirtyMinutes: return MoroL10n.TimedMute.duration30Minutes
        case .oneHour: return MoroL10n.TimedMute.duration1Hour
        case .sixHours: return MoroL10n.TimedMute.duration6Hours
        case .oneDay: return MoroL10n.TimedMute.duration24Hours
        case .sevenDays: return MoroL10n.TimedMute.duration7Days
        case .indefinite: return MoroL10n.TimedMute.durationIndefinite
        }
    }
}

struct MuteAccountSheet: View {
    let account: Account
    let onCancel: () -> Void
    let onConfirm: (_ muteNotifications: Bool, _ duration: MuteDuration) async -> Bool

    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedDuration: MuteDuration = .indefinite
    @State private var muteNotifications = true
    @State private var isSubmitting = false

    var body: some View {
        NavigationStack {
            MoroSettingsList {
                Section {
                    ForEach(MuteDuration.allCases) { duration in
                        MoroChoiceRow(
                            title: duration.title,
                            detail: nil,
                            isSelected: selectedDuration == duration
                        ) {
                            guard selectedDuration != duration else { return }
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(reduceMotion ? nil : AnimationTokens.easing.springFirm) {
                                selectedDuration = duration
                            }
                        }
                        .accessibilityIdentifier("muteSheet.duration.\(duration.rawValue)")
                    }
                } header: {
                    MoroSettingsSectionHeader(title: MoroL10n.TimedMute.durationSection)
                }

                Section {
                    Toggle(MoroL10n.TimedMute.hideNotifications, isOn: $muteNotifications)
                        .accessibilityIdentifier("muteSheet.hideNotifications")
                } footer: {
                    Text(MoroL10n.TimedMute.hideNotificationsFooter)
                }
            }
            .moroSettingsSwitchStyle()
            .moroSettingsListChrome()
            .disabled(isSubmitting)
            .overlay {
                if isSubmitting {
                    ZStack {
                        theme.colors.textPrimary.opacity(0.10).ignoresSafeArea()
                        ProgressView()
                            .padding(20)
                            .background(.ultraThinMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
            .navigationTitle(MoroL10n.TimedMute.heading(account.username))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    MoroToolbarButton(MoroL10n.Common.cancel, kind: .close) {
                        onCancel()
                    }
                    .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    MoroToolbarButton(MoroL10n.PostMenu.actionMute, kind: .confirm, identifier: "muteSheet.confirm") {
                        Task {
                            isSubmitting = true
                            let succeeded = await onConfirm(muteNotifications, selectedDuration)
                            isSubmitting = false
                            if succeeded { onCancel() }
                        }
                    }
                    .disabled(isSubmitting)
                }
            }
        }
        .interactiveDismissDisabled(isSubmitting)
    }
}
