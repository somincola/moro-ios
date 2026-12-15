import SwiftUI
import UIKit

struct ProfileFeaturedTagBar: View {
    @Environment(\.moroTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tags: [FeaturedTag]
    let selection: String?
    let onSelect: (String?) -> Void

    private var transitionAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: AnimationTokens.duration.sm)
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(tags, id: \.id) { (tag: FeaturedTag) in
                    let selected = selection == tag.name
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(transitionAnimation) {
                            onSelect(selected ? nil : tag.name)
                        }
                    } label: {
                        Text("#\(tag.name)")
                            .font(theme.postReadingMetrics.metadataMediumFont)
                            .foregroundStyle(selected ? theme.colors.primaryForeground : theme.colors.textSecondary)
                            .fixedSize()
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .frame(minHeight: 30)
                            .background(selected ? theme.colors.primary500 : theme.colors.primary50, in: Capsule())
                            // Keep the compact capsule inside a comfortable tap target.
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("profile.featuredTag.\(tag.name)")
                }
            }
            .animation(transitionAnimation, value: selection)
            .padding(.horizontal, theme.spacing.contentHorizontalInset)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("profile.featuredTags.filters")
    }
}
