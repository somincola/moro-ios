import SwiftUI
import UIKit

/// Equal-width page tabs with a short accent underline under the selected title.
struct MoroSectionTabBar<Tab: Hashable>: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var indicatorNamespace

    let tabs: [Tab]
    let selection: Tab
    var usesReadingSize = false
    let title: (Tab) -> String
    let accessibilityIdentifier: (Tab) -> String
    let onSelect: (Tab) -> Void

    private var transitionAnimation: Animation? {
        reduceMotion ? nil : AnimationTokens.easing.springFirm
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(tabs, id: \.self) { tab in
                let selected = selection == tab
                Button {
                    guard selection != tab else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(transitionAnimation) {
                        onSelect(tab)
                    }
                } label: {
                    VStack(spacing: 0) {
                        Text(verbatim: title(tab))
                            .font(usesReadingSize ? Font(theme.postReadingMetrics.sectionTabUIFont) : theme.typography.body)
                            .fontWeight(selected ? .semibold : .regular)
                            .foregroundStyle(selected ? theme.colors.textPrimary : theme.colors.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, usesReadingSize ? theme.postReadingMetrics.previewHeaderSpacing : theme.spacing.sm)

                        ZStack {
                            Color.clear.frame(width: 36, height: 2.5)
                            if selected {
                                Capsule()
                                    .fill(theme.colors.primary500)
                                    .frame(width: 36, height: 2.5)
                                    .matchedGeometryEffect(id: "indicator", in: indicatorNamespace)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .bottom)
                    .padding(.top, usesReadingSize && theme.dynamicTypeSize.isAccessibilitySize ? theme.spacing.xs : theme.spacing.m)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(accessibilityIdentifier(tab))
            }
        }
        .animation(transitionAnimation, value: selection)
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
        .background(theme.colors.surfaceBase)
    }
}
