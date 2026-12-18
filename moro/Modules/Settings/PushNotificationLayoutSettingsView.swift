import SwiftUI

private typealias LayoutCopy = MoroL10n.PushLayout

struct PushNotificationLayoutSettingsView: View {
    @AppStorage(PushNotificationLayout.storageKey, store: PushNotificationLayout.sharedDefaults)
    private var storedLayout = Data()
    @State private var sample = NotificationKind.favourite
    @State private var showingMoreTypes = false
    @State private var customSymbolTarget: NotificationKind?
    @State private var customSymbolDraft = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.moroTheme) private var theme
    @Environment(\.settingsContext) private var settingsContext

    #if DEBUG
    init() {
        if ProcessInfo.processInfo.environment[UITestDefaultsIsolation.environmentKey] != nil {
            _storedLayout = AppStorage(wrappedValue: Data(), PushNotificationLayout.storageKey, store: .standard)
        }
    }
    #endif

    private var preferences: Binding<PushNotificationLayout> {
        Binding(get: { .decode(storedLayout) }, set: { updated in
            if let data = try? JSONEncoder().encode(updated) { storedLayout = data }
        })
    }

    private var showingCustomSymbolAlert: Binding<Bool> {
        Binding(
            get: { customSymbolTarget != nil },
            set: { isPresented in
                if !isPresented { customSymbolTarget = nil }
            }
        )
    }

    private func additionalConfiguredCount(in layout: PushNotificationLayout) -> Int {
        NotificationKind.additionalPushSymbolKinds.reduce(into: 0) { count, kind in
            if !layout[symbolFor: kind.rawValue].isEmpty { count += 1 }
        }
    }

    private func selectPreview(_ kind: NotificationKind) {
        guard sample != kind else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            sample = kind
        }
    }

    private func beginCustomSymbol(for kind: NotificationKind) {
        customSymbolDraft = preferences.wrappedValue[symbolFor: kind.rawValue]
        customSymbolTarget = kind
    }

    private func previewDisplay(for layout: PushNotificationLayout) -> PushNotificationLayout.Presentation {
        let count = max(settingsContext.accountSessions.count, 1)
        let handle = settingsContext.activeAccountHandle ?? "@you@mastodon.social"
        return layout.render(
            sample.pushExample,
            accountHandle: handle,
            accountCount: count
        )
    }

    var body: some View {
        let layout = preferences
        Group {
            if typeSize.isAccessibilitySize {
                settingsList(layout: layout, includeInlinePreview: true)
            } else {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        PushLayoutPreviewTypeMenu(sample: $sample)
                        PushLayoutPreview(display: previewDisplay(for: layout.wrappedValue))
                    }
                    .padding(.horizontal, MoroSettingsMetrics.pageHorizontalInset)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                    .moroReadableColumn()
                    .background(theme.colors.surfaceBase)

                    MoroDivider()

                    settingsList(layout: layout, includeInlinePreview: false)
                }
            }
        }
        .background(theme.colors.surfaceBase)
        .navigationTitle(LayoutCopy.settingsTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if layout.wrappedValue != PushNotificationLayout() {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(MoroL10n.NavigationCustomization.restore) {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                            storedLayout = Data()
                        }
                    }
                    .accessibilityIdentifier("pushLayout.reset")
                }
            }
        }
        .alert(LayoutCopy.customSymbol, isPresented: showingCustomSymbolAlert) {
            TextField(LayoutCopy.symbol, text: $customSymbolDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel(LayoutCopy.symbol)
            Button(MoroL10n.Common.save) {
                if let target = customSymbolTarget {
                    layout.wrappedValue[symbolFor: target.rawValue] = customSymbolDraft
                    selectPreview(target)
                }
                customSymbolTarget = nil
            }
            .disabled(PushNotificationLayout.symbol(from: customSymbolDraft).isEmpty)
            Button(MoroL10n.Common.cancel, role: .cancel) {
                customSymbolTarget = nil
            }
        }
    }

    @ViewBuilder
    private func settingsList(
        layout: Binding<PushNotificationLayout>,
        includeInlinePreview: Bool
    ) -> some View {
        let extraCount = additionalConfiguredCount(in: layout.wrappedValue)
        MoroSettingsList {
            if includeInlinePreview {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        PushLayoutPreviewTypeMenu(sample: $sample)
                        PushLayoutPreview(display: previewDisplay(for: layout.wrappedValue))
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                Toggle(LayoutCopy.showAvatar, isOn: layout.showsAvatar)
                    .foregroundStyle(theme.colors.textPrimary)
                    .accessibilityIdentifier("pushLayout.showAvatar")

                Picker(LayoutCopy.accountSubtitleTitle, selection: layout.accountSubtitleMode) {
                    ForEach(PushNotificationLayout.AccountSubtitleMode.allCases, id: \.self) { mode in
                        Text(mode.localizedTitle).tag(mode)
                    }
                }
                .foregroundStyle(theme.colors.textPrimary)
                .accessibilityIdentifier("pushLayout.accountSubtitleMode")
            } footer: {
                Text(LayoutCopy.accountSubtitleFooter)
            }

            Section {
                ForEach(NotificationKind.frequentPushSymbolKinds, id: \.self) { kind in
                    PushLayoutSymbolPicker(
                        kind: kind,
                        layout: layout,
                        onSelectKind: selectPreview,
                        onRequestCustomSymbol: beginCustomSymbol
                    )
                }
            } header: {
                MoroSettingsSectionHeader(title: LayoutCopy.symbolsSection)
            } footer: {
                Text(LayoutCopy.symbolsFooter)
            }

            Section {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        showingMoreTypes.toggle()
                    }
                } label: {
                    HStack {
                        Text(LayoutCopy.moreTypes)
                            .foregroundStyle(theme.colors.textPrimary)
                        Spacer(minLength: 8)
                        if extraCount > 0 {
                            Text(verbatim: "\(extraCount)")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(theme.colors.textSecondary)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(showingMoreTypes ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("pushLayout.moreTypes")

                if showingMoreTypes {
                    ForEach(NotificationKind.additionalPushSymbolKinds, id: \.self) { kind in
                        PushLayoutSymbolPicker(
                            kind: kind,
                            layout: layout,
                            onSelectKind: selectPreview,
                            onRequestCustomSymbol: beginCustomSymbol
                        )
                    }
                }
            }
        }
        .moroSettingsSwitchStyle()
        .moroSettingsListChrome()
        .textCase(nil)
    }
}

private struct PushLayoutPreview: View {
    let display: PushNotificationLayout.Presentation
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.moroTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var showsAvatar: Bool { display.avatarURL != nil }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        appIcon
                        Spacer()
                        timestamp
                    }
                    titleText
                    if !display.subtitle.isEmpty {
                        subtitleText
                    }
                    if !display.body.isEmpty {
                        bodyText
                    }
                    if showsAvatar {
                        avatarBadge
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    appIcon
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            titleText.frame(maxWidth: .infinity, alignment: .leading)
                            timestamp
                        }
                        if !display.subtitle.isEmpty || !display.body.isEmpty || showsAvatar {
                            HStack(alignment: .top, spacing: 8) {
                                if !display.subtitle.isEmpty || !display.body.isEmpty {
                                    VStack(alignment: .leading, spacing: 2) {
                                        if !display.subtitle.isEmpty {
                                            subtitleText
                                        }
                                        if !display.body.isEmpty {
                                            bodyText
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                } else {
                                    Spacer(minLength: 0)
                                }
                                if showsAvatar {
                                    avatarBadge
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.colors.surfaceSubtle, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LayoutCopy.preview)
    }

    private var titleText: some View {
        Text(display.title)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .accessibilityIdentifier("pushLayout.preview.title")
    }

    private var subtitleText: some View {
        Text(display.subtitle)
            .font(.footnote.weight(.medium))
            .foregroundStyle(theme.colors.textPrimary)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityIdentifier("pushLayout.preview.subtitle")
    }

    private var bodyText: some View {
        Text(display.body)
            .font(.subheadline)
            .lineLimit(2)
            .accessibilityIdentifier("pushLayout.preview.body")
    }

    private var avatarBadge: some View {
        let tone = ProfilePlaceholderPalette.tone(for: "alice", scheme: theme.colorScheme)
        return Text(verbatim: "A")
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .foregroundStyle(tone.avatarInk)
            .frame(width: 34, height: 34)
            .background(tone.avatarFill, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LayoutCopy.avatar)
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("pushLayout.preview.avatar")
    }

    private var appIcon: some View {
        Image(settings.appIcon.previewAssetName)
            .resizable()
            .frame(width: 38, height: 38)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }

    private var timestamp: some View {
        Text(LayoutCopy.now)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
    }
}

#Preview {
    NavigationStack { PushNotificationLayoutSettingsView() }
        .moroTheme(MoroTheme())
}

extension PushNotificationLayout.AccountSubtitleMode {
    var localizedTitle: String {
        switch self {
        case .multiAccountOnly: return LayoutCopy.accountSubtitleMultiOnly
        case .always: return LayoutCopy.accountSubtitleAlways
        case .off: return LayoutCopy.accountSubtitleOff
        }
    }
}
