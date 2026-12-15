import SwiftUI

struct NotificationSwipeSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        MoroSettingsList {
            Section {
                Toggle(MoroL10n.NotificationSwipe.enable, isOn: $settings.notificationSwipes.enabled)
                    .accessibilityIdentifier("notificationSwipes.enabled")
            } footer: {
                Text(MoroL10n.NotificationSwipe.scope)
            }
            if settings.notificationSwipes.enabled {
                ForEach(NotificationSwipeCategory.allCases, id: \.self) { category in
                    Section {
                        picker(category, .left)
                        picker(category, .right)
                    } header: {
                        MoroSettingsSectionHeader(title: category.title)
                    }
                }
            }
        }
        .moroSettingsSwitchStyle()
        .moroSettingsListChrome()
        .textCase(nil)
        .navigationTitle(MoroL10n.NotificationSwipe.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func picker(_ category: NotificationSwipeCategory, _ direction: PostSwipeDirection) -> some View {
        let isLeft = direction == .left
        let title = isLeft ? MoroL10n.PostSwipe.swipeLeft : MoroL10n.PostSwipe.swipeRight
        let selection = Binding(
            get: { settings.notificationSwipes[category, direction] },
            set: { settings.notificationSwipes[category, direction] = $0 }
        )
        return Picker(title, selection: selection) {
            ForEach(category.options, id: \.self) { action in
                Text(action.title).tag(action)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("notificationSwipes.\(category.rawValue).\(isLeft ? "left" : "right")")
    }
}
