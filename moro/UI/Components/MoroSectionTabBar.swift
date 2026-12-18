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
    var compactTopSpacing = false
    let title: (Tab) -> String
    let accessibilityIdentifier: (Tab) -> String
    let onSelect: (Tab) -> Void

    private var transitionAnimation: Animation? {
        reduceMotion ? nil : AnimationTokens.easing.springFirm
    }

    private var outerTopPadding: CGFloat {
        if compactTopSpacing {
            return 0
        }
        return usesReadingSize && theme.dynamicTypeSize.isAccessibilitySize ? theme.spacing.xs : theme.spacing.m
    }

    private var textTopPadding: CGFloat {
        if compactTopSpacing {
            return max(6, theme.postReadingMetrics.previewHeaderSpacing - 4)
        }
        return usesReadingSize ? theme.postReadingMetrics.previewHeaderSpacing : theme.spacing.sm
    }

    private var textBottomPadding: CGFloat {
        usesReadingSize ? theme.postReadingMetrics.previewHeaderSpacing : theme.spacing.sm
    }

    var body: some View {
        Group {
            if usesReadingSize {
                ViewThatFits(in: .horizontal) {
                    // Fit the entire row at one size. Scrolling uses the natural word widths.
                    tabRow()
                    tabRow(scale: 0.9)
                    tabRow(scale: 0.78)
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) { tabRow().fixedSize(horizontal: true, vertical: false) }
                            .scrollIndicators(.hidden)
                            .onChange(of: selection, initial: true) { _, tab in proxy.scrollTo(tab, anchor: .center) }
                    }
                }
            } else {
                tabRow()
            }
        }
        .background(theme.colors.surfaceBase)
    }

    private func minimumTitleWidth(_ tab: Tab, size: CGFloat) -> CGFloat? {
        guard usesReadingSize else { return nil }
        let font = UIFont.systemFont(ofSize: size, weight: .semibold)
        let width = (title(tab) as NSString).size(withAttributes: [.font: font]).width
        return max(44, ceil(width) + 8)
    }

    private func tabRow(scale: CGFloat = 1) -> some View {
        let size = theme.postReadingMetrics.sectionTabUIFont.pointSize * scale
        return HStack(alignment: .bottom, spacing: 0) {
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
                            .font(usesReadingSize ? Font.system(size: size) : theme.typography.body)
                            .fontWeight(selected ? .semibold : .regular)
                            .foregroundStyle(selected ? theme.colors.textPrimary : theme.colors.textSecondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(usesReadingSize ? 1 : nil)
                            .padding(.horizontal, usesReadingSize ? 4 : 0)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, textTopPadding)
                            .padding(.bottom, textBottomPadding)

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
                    .frame(minWidth: minimumTitleWidth(tab, size: size), idealWidth: minimumTitleWidth(tab, size: size),
                           maxWidth: .infinity, minHeight: 44, maxHeight: usesReadingSize ? .infinity : nil,
                           alignment: .bottom)
                    .padding(.top, outerTopPadding)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: title(tab)))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(accessibilityIdentifier(tab))
                .id(tab)
            }
        }
        .fixedSize(horizontal: false, vertical: usesReadingSize)
        .animation(transitionAnimation, value: selection)
        .padding(.horizontal, theme.spacing.contentHorizontalInset)
    }
}
