import SwiftUI
import UIKit

struct DisplaySettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.settingsContext) private var settingsContext
    @State private var fontSizeStep: Double

    init() {
        _fontSizeStep = State(initialValue: Double(AppSettings.shared.postFontSize.stepIndex))
    }

    var body: some View {
        MoroSettingsList {
            Section {
                appearanceTiles
                    .padding(.vertical, 6)
            } header: {
                MoroSettingsSectionHeader(title: MoroL10n.Settings.appearance)
                    .accessibilityIdentifier("display.section.appearance")
            }

            Section {
                fontSizeControls
                    .padding(.vertical, 8)
            } header: {
                fontSizeSectionHeader
            } footer: {
                Text(MoroL10n.Display.fontSizeHint)
            }

            Section {
                themeColorOptions
                    .padding(.vertical, 6)
            } header: {
                MoroSettingsSectionHeader(title: MoroL10n.Display.themeColor)
                    .accessibilityIdentifier("display.section.theme-color")
            } footer: {
                Text(settings.themeColor == .custom
                    ? "\(MoroL10n.Display.themeColorHint)\n\(MoroL10n.Display.customColorHint)"
                    : MoroL10n.Display.themeColorHint)
            }

            Section {
                if let coordinator = settingsContext.tabCoordinator {
                    navigationCustomizationLink(coordinator)
                }
                appIconLink
            } footer: {
                Text(settingsContext.tabCoordinator == nil ? MoroL10n.Display.footer : MoroL10n.Display.footerWithNavigation)
            }
        }
        .moroSettingsListChrome()
        .navigationTitle(MoroL10n.Settings.appearanceDisplay)
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: settings.themeColor)
        .onChange(of: previewFontSize) { _, _ in
            UISelectionFeedbackGenerator().selectionChanged()
        }
        .onChange(of: settings.postFontSize) { _, size in
            fontSizeStep = Double(size.stepIndex)
        }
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
                NavigationCustomizationView(coordinator: coordinator, accountHandle: settingsContext.activeAccountHandle)
            } label: {
                label
            }
            .accessibilityIdentifier("settings.navigationCustomization")
        }
    }

    private var appIconLink: some View {
        NavigationLink {
            MoroSettingsList { AppIconSettingsView() }
                .moroSettingsListChrome()
                .navigationTitle(MoroL10n.GeneralSettings.appIconSection)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack(spacing: 12) {
                Text(MoroL10n.GeneralSettings.appIconSection)
                    .foregroundStyle(theme.colors.textPrimary)
                Spacer(minLength: 8)
                Image(settings.appIcon.previewAssetName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(MoroL10n.GeneralSettings.appIconSection)
        .accessibilityValue(settings.appIcon.title)
        .accessibilityIdentifier("settings.appIcon")
    }

    @ViewBuilder
    private var fontSizeSectionHeader: some View {
        let valueLabel = Text(previewFontSize.title)
            .font(theme.typography.caption)
            .foregroundStyle(theme.colors.textSecondary)
            .textCase(nil)
            .contentTransition(.opacity)
            .animation(
                reduceMotion ? nil : .easeOut(duration: AnimationTokens.duration.sm),
                value: previewFontSize
            )

        // Stay on one compact row whenever title and current detent fit (even at AX5 Chinese)
        // so the preview section remains on screen, wrapping to two lines only on overflow.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                MoroSettingsSectionHeader(title: MoroL10n.Display.fontSize)
                    .fixedSize()
                Spacer(minLength: 8)
                valueLabel
                    .fixedSize()
            }

            VStack(alignment: .leading, spacing: 2) {
                MoroSettingsSectionHeader(title: MoroL10n.Display.fontSize)
                valueLabel
            }
        }
    }

    private var fontSizeControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            postPreview

            Rectangle()
                .fill(theme.colors.divider)
                .frame(height: 0.5)
                .accessibilityHidden(true)

            HStack(spacing: 12) {
                // Keep the decorative scale endpoints visually fixed like iOS Settings' Text Size
                // slider so Accessibility Dynamic Type never crushes the 7-detent track width.
                Text(verbatim: "Aa")
                    .font(.system(size: 11, weight: .regular))
                    .fixedSize()
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    PostFontSizeSlider(
                        value: $fontSizeStep, tint: UIColor(theme.colors.themeTint),
                        onCommit: saveFontSize
                    )
                    .frame(maxWidth: .infinity, minHeight: 44)
                    if #unavailable(iOS 26.0) {
                        HStack {
                            ForEach(Array(MoroPostFontSize.allCases.enumerated()), id: \.element) { index, size in
                                if index > 0 { Spacer() }
                                Circle()
                                    .fill(size == previewFontSize ? theme.colors.textPrimary : theme.colors.textTertiary)
                                    .frame(width: 4, height: 4)
                            }
                        }
                        .padding(.horizontal, 14)
                        .animation(reduceMotion ? nil : AnimationTokens.easing.springFirm, value: previewFontSize)
                        .accessibilityHidden(true)
                    }
                }
                Text(verbatim: "Aa")
                    .font(.system(size: 22, weight: .regular))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .foregroundStyle(theme.colors.textSecondary)
        }
    }

    private var previewFontSize: MoroPostFontSize {
        let index = min(max(Int(fontSizeStep.rounded()), 0), MoroPostFontSize.allCases.count - 1)
        return MoroPostFontSize.allCases[index]
    }

    private func saveFontSize() {
        let size = previewFontSize
        if settings.postFontSize != size { settings.postFontSize = size }
    }

    private var appearanceTiles: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: 10),
                count: dynamicTypeSize.isAccessibilitySize ? 1 : 3
            ),
            spacing: 10
        ) {
            ForEach(AppSettings.Appearance.allCases, id: \.rawValue) { appearance in
                appearanceCard(appearance)
            }
        }
    }

    private func appearanceCard(_ appearance: AppSettings.Appearance) -> some View {
        let selected = settings.appearance == appearance
        return Button {
            guard settings.appearance != appearance else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(reduceMotion ? nil : AnimationTokens.easing.springFirm) {
                settings.appearance = appearance
            }
        } label: {
            // A miniature of the app in that mode, with the name underneath, the way the
            // system's own appearance picker reads.
            VStack(spacing: 10) {
                AppearanceThumbnail(
                    appearance: appearance,
                    themeColor: settings.themeColor,
                    customThemeColor: settings.customThemeColor,
                    contrast: theme.colorSchemeContrast
                )
                .frame(maxWidth: .infinity)
                .frame(height: 76)
                .overlay {
                    RoundedRectangle(cornerRadius: AppearanceThumbnail.cornerRadius, style: .continuous)
                        .strokeBorder(theme.colors.borderSubtle, lineWidth: 0.5)
                }
                .overlay {
                    if selected {
                        // The same ring-with-a-gap the Me tab and account switcher use.
                        RoundedRectangle(cornerRadius: AppearanceThumbnail.cornerRadius + 4, style: .continuous)
                            .strokeBorder(theme.colors.textPrimary, lineWidth: 2)
                            .padding(-4)
                    }
                }
                .padding(4)

                Text(appearance.title)
                    .font(theme.typography.body)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected ? theme.colors.textPrimary : theme.colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : AnimationTokens.easing.springFirm, value: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(appearance.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("display.appearance.\(appearance.rawValue)")
    }

    private var themeColorOptions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                colorOptions
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4),
                spacing: 16
            ) {
                colorOptions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var colorOptions: some View {
        ForEach(MoroThemeColor.allCases.filter { $0 != .custom }, id: \.rawValue) { color in
            colorButton(color)
        }
        ColorPicker(MoroL10n.Display.customColor, selection: customColor, supportsOpacity: false)
            .labelsHidden()
            .scaleEffect(44.0 / 28)
            .frame(width: 44, height: 44)
            // Traits and identifier belong to the well alone; applied after the
            // overlay they would also expose the decorative checkmark to VoiceOver.
            .accessibilityAddTraits(settings.themeColor == .custom ? .isSelected : [])
            .accessibilityIdentifier("display.color.custom")
            .overlay(alignment: .topTrailing) {
                if settings.themeColor == .custom {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.colors.textPrimary)
                        .background(theme.colors.surfaceBase, in: Circle())
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
    }

    private var customColor: Binding<Color> {
        Binding {
            Color(hex: settings.customThemeColor)
        } set: { color in
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return }
            func byte(_ component: CGFloat) -> UInt32 {
                UInt32((min(max(component, 0), 1) * 255).rounded())
            }
            settings.customThemeColor = byte(red) << 16 | byte(green) << 8 | byte(blue)
            settings.themeColor = .custom
        }
    }

    private func colorButton(_ color: MoroThemeColor) -> some View {
        let selected = settings.themeColor == color
        let palette = MoroColors(
            colorScheme: theme.colorScheme, themeColor: color,
            colorSchemeContrast: theme.colorSchemeContrast
        )
        return Button {
            settings.themeColor = color
        } label: {
            Circle()
                .fill(palette.themeTint)
                .frame(width: 36, height: 36)
                .overlay {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(palette.themeTintForeground)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("display.color.\(color.rawValue)")
    }

    private var postPreview: some View {
        // This fixed example is rendered locally; preview links never navigate. It sits
        // straight on the section's surface, like a post in the timeline, with no card
        // of its own, so the section doesn't read as a card inside a card.
        ZStack(alignment: .topLeading) {
            // Reserve the tallest layout across every font stop (including the scaled
            // author header and body) so dragging the slider cannot shift its track.
            ForEach(MoroPostFontSize.allCases, id: \.self) { size in
                previewCard(for: size)
                    .hidden()
                    .accessibilityHidden(true)
            }
            previewCard(for: previewFontSize)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Without a card behind it, the accessibility frame would shrink to the visible
        // text and change with every size. An imperceptible fill keeps the element's
        // frame equal to the reserved layout.
        .background(Color.primary.opacity(0.001))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Moro, @moro@example.com. " + [
            MoroL10n.Display.previewLead, "@moro", MoroL10n.Display.previewMiddle,
            "example.com", MoroL10n.Display.previewTail, "#Moro",
        ].joined()))
        .accessibilityIdentifier("display.preview")
    }

    private func previewCard(for size: MoroPostFontSize) -> some View {
        let metrics = theme.postReadingMetrics(for: size)
        let bodyFont = theme.postUIFont(for: size)
        return VStack(alignment: .leading, spacing: metrics.previewHeaderSpacing) {
            HStack(alignment: .center, spacing: metrics.previewHeaderSpacing) {
                Image(settings.appIcon.previewAssetName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: metrics.previewAvatarSize, height: metrics.previewAvatarSize)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(theme.colors.borderSubtle, lineWidth: 0.5))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: metrics.bylineLineSpacing) {
                    Text(verbatim: "Moro")
                        .font(metrics.displayNameFont)
                        .foregroundStyle(theme.colors.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: "@moro@example.com")
                        .font(metrics.handleFont)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.middle)
                }
            }
            previewText(font: bodyFont)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func previewText(font bodyFont: UIFont) -> some View {
        let url = URL(string: "https://example.com")!
        return RichTextContentView(
            elements: [
                .text(MoroL10n.Display.previewLead),
                .mention(username: "@moro", url: url),
                .text(MoroL10n.Display.previewMiddle),
                .link(text: "example.com", url: url),
                .text(MoroL10n.Display.previewTail),
                .hashtag(tag: "#Moro", url: url),
            ],
            emojiSize: bodyFont.pointSize * 1.25,
            isSelectable: false,
            fontOverride: Font(bodyFont),
            uiFontOverride: bodyFont,
            lineSpacing: theme.postLineSpacing(base: 4, font: bodyFont),
            onLinkTap: { _ in }
        )
        .allowsHitTesting(false)
    }
}

/// A discrete-detent slider: the thumb never rests between sizes. While dragging it
/// clicks from detent to detent with a light selection haptic, and release commits.
/// Touch release is observed separately because iOS 26 editing callbacks can stay active.
private struct PostFontSizeSlider: UIViewRepresentable {
    @Binding var value: Double
    let tint: UIColor
    let onCommit: () -> Void

    func makeUIView(context: Context) -> FontSizeSlider {
        let slider = FontSizeSlider()
        slider.minimumValue = 0
        slider.maximumValue = Float(MoroPostFontSize.allCases.count - 1)
        if #available(iOS 26.0, *) {
            slider.trackConfiguration = UISlider.TrackConfiguration(
                allowsTickValuesOnly: true,
                neutralValue: 0,
                enabledRange: 0...1,
                numberOfTicks: MoroPostFontSize.allCases.count
            )
        }
        slider.value = Float(value.rounded())
        slider.accessibilityIdentifier = "display.font-size"
        slider.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        slider.addTarget(
            context.coordinator, action: #selector(Coordinator.commit(_:)),
            for: .editingDidEnd
        )
        let tracking = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tracked(_:)))
        tracking.minimumPressDuration = 0
        tracking.allowableMovement = .greatestFiniteMagnitude
        tracking.cancelsTouchesInView = false
        tracking.delegate = context.coordinator
        slider.addGestureRecognizer(tracking)
        context.coordinator.attach(to: slider)
        return slider
    }

    func updateUIView(_ slider: FontSizeSlider, context: Context) {
        context.coordinator.parent = self
        slider.tintColor = tint
        slider.accessibilityLabel = MoroL10n.Display.fontSize
        let step = Float(min(max(value.rounded(), 0), Double(MoroPostFontSize.allCases.count - 1)))
        slider.accessibilityValue = MoroPostFontSize.allCases[Int(step)].title
        context.coordinator.detent = step
        // Do not overwrite `slider.value` while the user is actively dragging: on iOS 26+
        // Liquid Glass sliders, mutating `value` mid-drag shifts the thumb's tracking origin
        // and causes closely spaced detents to overshoot.
        if !slider.isTracking, !context.coordinator.isTouching, slider.value != step {
            slider.setValue(step, animated: false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        // UIKit bridge released with the view; keep teardown off the main-actor
        // executor (iOS 26.0–26.2 runtime crash, see docs/IOS26_DEINIT_COMPATIBILITY.md).
        nonisolated deinit {}
        var parent: PostFontSizeSlider
        /// The detent the thumb currently rests on.
        var detent: Float = 0
        var isTouching = false
        private var touchStartX: CGFloat = 0
        private var touchStartValue: Float = 0
        private var feedback: UISelectionFeedbackGenerator?

        init(_ parent: PostFontSizeSlider) { self.parent = parent }

        func attach(to slider: UISlider) {
            detent = slider.value
            feedback = UISelectionFeedbackGenerator(view: slider)
        }

        @objc func changed(_ slider: UISlider) {
            let step = min(max(slider.value.rounded(), slider.minimumValue), slider.maximumValue)
            guard step != detent else { return }
            detent = step
            slider.accessibilityValue = MoroPostFontSize.allCases[Int(step)].title
            if #available(iOS 26.0, *) {
                // Native TrackConfiguration provides discrete Liquid Glass snapping and Taptic detents.
            } else if slider.isTracking || isTouching {
                feedback?.selectionChanged(at: thumbCenter(of: slider))
                feedback?.prepare()
            } else if slider.value != step {
                slider.setValue(step, animated: !UIAccessibility.isReduceMotionEnabled)
            }
            parent.value = Double(step)
        }

        @objc func tracked(_ gesture: UILongPressGestureRecognizer) {
            guard let slider = gesture.view as? UISlider else { return }
            switch gesture.state {
            case .began:
                isTouching = true
                touchStartX = gesture.location(in: slider).x
                touchStartValue = min(max(slider.value.rounded(), slider.minimumValue), slider.maximumValue)
                // Warm the Taptic Engine so the first detent clicks without latency.
                feedback?.prepare()
            case .ended, .cancelled, .failed:
                isTouching = false
                let endX = gesture.location(in: slider).x
                let releaseStep = resolvedReleaseStep(for: slider, startX: touchStartX, endX: endX, startValue: touchStartValue)
                // The native slider applies its final value (and on iOS 26+ flick-velocity
                // projection) later in the same touch event; pin to the exact detent where
                // the finger lifted so fast drags never overshoot an adjacent size.
                DispatchQueue.main.async { [weak self, weak slider] in
                    guard let self, let slider else { return }
                    self.commit(slider, overrideStep: releaseStep)
                }
            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func commit(_ slider: UISlider) {
            commit(slider, overrideStep: nil)
        }

        private func commit(_ slider: UISlider, overrideStep: Float?) {
            let rawStep = overrideStep ?? slider.value.rounded()
            let step = min(max(rawStep, slider.minimumValue), slider.maximumValue)
            if slider.value != step {
                slider.setValue(step, animated: !UIAccessibility.isReduceMotionEnabled)
            }
            detent = step
            slider.accessibilityValue = MoroPostFontSize.allCases[Int(step)].title
            parent.value = Double(step)
            parent.onCommit()
        }

        private func resolvedReleaseStep(
            for slider: UISlider,
            startX: CGFloat,
            endX: CGFloat,
            startValue: Float
        ) -> Float? {
            let dx = endX - startX
            guard abs(dx) > 4 else { return nil }
            let track = slider.trackRect(forBounds: slider.bounds)
            let minCenter = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.minimumValue).midX
            let maxCenter = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.maximumValue).midX
            let span = maxCenter - minCenter
            guard span > 1 else { return nil }
            let range = slider.maximumValue - slider.minimumValue
            let projected = startValue + Float(dx / span) * range
            return min(max(projected.rounded(), slider.minimumValue), slider.maximumValue)
        }

        private func thumbCenter(of slider: UISlider) -> CGPoint {
            let track = slider.trackRect(forBounds: slider.bounds)
            let thumb = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.value)
            return CGPoint(x: thumb.midX, y: thumb.midY)
        }
    }

    final class FontSizeSlider: UISlider {
        nonisolated deinit {}

        override func accessibilityIncrement() {
            value = min(value.rounded() + 1, maximumValue)
            sendActions(for: [.valueChanged, .editingDidEnd])
        }

        override func accessibilityDecrement() {
            value = max(value.rounded() - 1, minimumValue)
            sendActions(for: [.valueChanged, .editingDidEnd])
        }
    }
}

#Preview("Display · Light") {
    NavigationStack {
        DisplaySettingsView()
            .moroTheme(MoroTheme())
    }
}

#Preview("Display · Dark / Large Text") {
    NavigationStack {
        DisplaySettingsView()
            .moroTheme(MoroTheme(colorScheme: .dark, dynamicTypeSize: .accessibility3))
            .dynamicTypeSize(.accessibility3)
    }
    .preferredColorScheme(.dark)
}

/// A miniature of a post in the given appearance. "System" shows light and dark split
/// on a diagonal.
private struct AppearanceThumbnail: View {
    static let cornerRadius: CGFloat = 12

    let appearance: AppSettings.Appearance
    let themeColor: MoroThemeColor
    let customThemeColor: UInt32
    let contrast: ColorSchemeContrast

    var body: some View {
        ZStack {
            switch appearance {
            case .light:
                mini(.light)
            case .dark:
                mini(.dark)
            case .system:
                mini(.light)
                mini(.dark).mask(DiagonalHalf())
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    private func mini(_ scheme: ColorScheme) -> some View {
        let palette = MoroColors(
            colorScheme: scheme, themeColor: themeColor,
            customThemeColor: customThemeColor, colorSchemeContrast: contrast
        )
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle()
                    .fill(palette.themeTint)
                    .frame(width: 14, height: 14)
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(palette.textPrimary.opacity(0.85)).frame(width: 30, height: 4)
                    Capsule().fill(palette.textTertiary).frame(width: 20, height: 3)
                }
            }
            Capsule().fill(palette.textSecondary.opacity(0.45)).frame(height: 4)
            Capsule().fill(palette.textSecondary.opacity(0.45)).frame(width: 38, height: 4)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // A subtle tinted canvas so the light thumbnail remains clearly framed on
        // the pure white settings surface.
        .background(palette.surfaceSubtle)
    }
}

/// The lower-right half of a rectangle, split on a gentle diagonal.
private struct DiagonalHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX + rect.width * 0.62, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.38, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
