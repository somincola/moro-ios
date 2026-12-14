import SwiftUI

enum ComposePreviewContent {
    static func elements(for text: String, emojiLookup: [String: [CustomEmoji]]? = nil) -> [ContentElement] {
        let elements = ContentParser.parseToElements(html: html(for: text),
                                                     options: [.autoDetectPlainLinks, .preserveInlineWhitespace])
        guard let emojiLookup, !emojiLookup.isEmpty else { return elements }
        return elements.flatMap { element -> [ContentElement] in
            guard case .text(let body) = element else { return [element] }
            let matches = ComposeEmojiShortcodes.matches(in: body, using: emojiLookup)
            guard !matches.isEmpty else { return [element] }
            let source = body as NSString
            var runs: [ContentElement] = []
            var start = 0
            for (range, emoji) in matches {
                if start < range.location {
                    runs.append(.text(source.substring(with: NSRange(location: start, length: range.location - start))))
                }
                runs.append(.emoji(shortcode: emoji.shortcode, url: emoji.url, staticURL: emoji.staticURL))
                start = NSMaxRange(range)
            }
            if start < source.length { runs.append(.text(source.substring(from: start))) }
            return runs
        }
    }

    /// Compose accepts plain source text. Escape it before using the native HTML renderer.
    static func html(for text: String) -> String {
        "<p>" + text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>") + "</p>"
    }
}

struct ComposePreviewSheet: View {
    @ObservedObject var viewModel: ComposeViewModel
    @ObservedObject var autocomplete: ComposeAutocompleteModel
    let account: Account?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.moroTheme) private var theme

    var body: some View {
        let bodyFont = theme.postUIFont()
        let readingMetrics = theme.postReadingMetrics
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.spacing.m) {
                    if let account {
                        HStack(spacing: readingMetrics.previewHeaderSpacing) {
                            MoroAvatar(
                                imageURL: account.avatarURL,
                                initials: account.displayNameInitials,
                                seed: account.placeholderSeed,
                                size: readingMetrics.previewAvatarSize
                            )
                            VStack(alignment: .leading, spacing: readingMetrics.bylineLineSpacing) {
                                AccountDisplayNameView(
                                    account: account,
                                    typography: .bodyStrong,
                                    textColor: theme.colors.textPrimary,
                                    lineLimit: 1,
                                    isPostByline: true,
                                    fontOverride: readingMetrics.displayNameFont,
                                    uiFontOverride: readingMetrics.displayNameUIFont
                                )
                                Text("@\(account.acct)")
                                    .font(readingMetrics.handleFont)
                                    .foregroundStyle(theme.colors.textSecondary)
                                    .moroIdentityHandleLine()
                            }
                        }
                    }
                    if viewModel.isContentWarningActive, !viewModel.contentWarning.isEmpty {
                        Text(viewModel.contentWarning).font(Font(theme.postUIFont(sizeAdjustment: -1, weight: .semibold)))
                            .accessibilityIdentifier("compose.previewCW")
                        MoroDivider()
                    }
                    RichTextContentView(
                        elements: ComposePreviewContent.elements(for: viewModel.content,
                            emojiLookup: autocomplete.emojiCatalog?.emojiDict),
                        emojiSize: InlineEmojiRendering.size(for: bodyFont),
                        fontOverride: Font(bodyFont),
                        uiFontOverride: bodyFont,
                        lineSpacing: theme.postLineSpacing(base: 4, font: bodyFont),
                        onLinkTap: { action in
                            switch action {
                            case .link(let url), .mention(_, let url), .hashtag(_, let url): openURL(url)
                            }
                        }
                    )
                    .accessibilityIdentifier("compose.previewBody")
                    ComposeMediaGridView(attachments: viewModel.mediaAttachments,
                        onRemove: { _ in }, onEditAlt: { _ in }, onRetry: { _ in }, showsEditingControls: false)
                    if viewModel.isPollActive {
                        ForEach(Array(viewModel.pollOptions.enumerated()), id: \.offset) { _, option in
                            Label(option, systemImage: viewModel.pollMultiple ? "square" : "circle")
                                .font(Font(theme.postUIFont(sizeAdjustment: -3)))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                    if case .quote(let original) = viewModel.context, let original {
                        ComposeOriginalPostSection(originalStatus: original, presentationStyle: .quote)
                    }
                }
                .padding(theme.spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(theme.colors.surfaceBase)
            .navigationTitle(MoroL10n.ComposeReading.preview)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    MoroToolbarButton(MoroL10n.Common.done, kind: .confirm, identifier: "compose.previewDone") { dismiss() }
                }
            }
        }
    }
}

struct ComposeMediaOrderSheet: View {
    @ObservedObject var viewModel: ComposeViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.moroTheme) private var theme

    var body: some View {
        NavigationStack {
            MoroSettingsList {
                Section {
                    ForEach(Array(viewModel.mediaAttachments.enumerated()), id: \.element.id) { index, attachment in
                        HStack(spacing: theme.spacing.m) {
                            Text("\(index + 1)").monospacedDigit()
                                .foregroundStyle(theme.colors.textSecondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(attachment.description?.isEmpty == false ? attachment.description! : MoroL10n.ComposeReading.attachment(index + 1))
                                    .lineLimit(2)
                                if !attachment.uploadState.isUploaded {
                                    Text(MoroL10n.ComposeReading.uploadPending)
                                        .font(theme.typography.caption)
                                        .foregroundStyle(theme.colors.textSecondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("compose.order.\(attachment.id)")
                        .accessibilityAction(named: MoroL10n.ComposeReading.moveUp) {
                            if index > 0 { viewModel.moveMedia(from: IndexSet(integer: index), to: index - 1) }
                        }
                        .accessibilityAction(named: MoroL10n.ComposeReading.moveDown) {
                            if index + 1 < viewModel.mediaAttachments.count {
                                viewModel.moveMedia(from: IndexSet(integer: index), to: index + 2)
                            }
                        }
                    }
                    .onMove(perform: viewModel.moveMedia)
                } footer: {
                    Text(MoroL10n.ComposeReading.orderHint)
                }
            }
            .environment(\.editMode, .constant(.active))
            .moroSettingsListChrome()
            .navigationTitle(MoroL10n.ComposeReading.mediaOrder)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    MoroToolbarButton(MoroL10n.Common.done, kind: .confirm, identifier: "compose.orderDone") { dismiss() }
                }
            }
        }
    }
}
