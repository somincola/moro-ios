import SwiftUI

/// Horizontally scrollable page tabs with an accent underline under the selected title.
struct MoroScrollableTabBar<Tab: Hashable>: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var indicatorNamespace

    let tabs: [Tab]
    let selection: Tab?
    let title: (Tab) -> String
    let accessibilityIdentifier: (Tab) -> String
    let onSelect: (Tab) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(alignment: .bottom, spacing: theme.spacing.l) {
                        ForEach(tabs, id: \.self) { tab in
                            let selected = selection == tab
                            Button {
                                onSelect(tab)
                            } label: {
                                VStack(spacing: 0) {
                                    Text(verbatim: title(tab))
                                        .font(theme.typography.body)
                                        .fontWeight(selected ? .semibold : .regular)
                                        .foregroundStyle(
                                            selected ? theme.colors.textPrimary : theme.colors.textSecondary
                                        )
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.vertical, theme.spacing.sm)

                                    ZStack {
                                        Color.clear.frame(height: 2.5)
                                        if selected {
                                            Capsule()
                                                .fill(theme.colors.primary500)
                                                .frame(height: 2.5)
                                                .matchedGeometryEffect(id: "indicator", in: indicatorNamespace)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                }
                                .frame(minHeight: 44, alignment: .bottom)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(tab)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier(accessibilityIdentifier(tab))
                        }
                    }
                    .padding(.horizontal, theme.spacing.contentHorizontalInset)
                }
                .scrollIndicators(.hidden)
                .onAppear {
                    guard let selection else { return }
                    proxy.scrollTo(selection, anchor: .center)
                }
                .onChange(of: selection) { _, newValue in
                    guard let newValue else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
            MoroDivider()
        }
        .background(theme.colors.surfaceBase)
    }
}
