import SwiftUI

enum MoroFeedbackDraft {
    static let author = "@\(MoroBrand.officialMastodonAcct)"

    static func make(accountID: String?, sessionID: String? = nil) -> ComposeDraft {
        let now = Date()
        return ComposeDraft(
            id: UUID().uuidString, accountID: accountID, sessionID: sessionID, category: .manual,
            target: ComposeDraftTarget(kind: .newPost),
            payload: ComposeDraftPayload(
                content: "\(author) #Moro\n\n", contentWarning: "", isContentWarningActive: false,
                visibility: .public, mediaAttachments: [], isPollActive: false,
                pollOptions: ["", ""], pollMultiple: false, pollExpiresIn: 86_400,
                isSchedulingEnabled: false, scheduledAt: nil, selectedLanguageCode: "",
                quotePolicyRawValue: ComposeViewModel.QuotePolicy.anyone.rawValue
            ), createdAt: now, updatedAt: now
        )
    }
}

struct FeedbackView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.moroTheme) private var theme
    @Environment(\.settingsContext) private var settingsContext
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .body) private var iconColumnWidth = MoroSettingsMetrics.iconColumnWidth
    let apiClient: MastodonAPI?
    @State private var draft: ComposeDraft?

    var body: some View {
        MoroSettingsList {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(MoroL10n.AppSupport.invitation).font(.headline)
                    Text(MoroL10n.AppSupport.invitationDetail).font(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                .padding(.vertical, 8)
            }
            Section {
                FeedbackEmailButton {
                    Label(MoroL10n.About.feedbackEmail, systemImage: "envelope")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("feedback.email")
                if apiClient != nil, appState.currentAccount != nil {
                    Button {
                        let feedbackDraft = MoroFeedbackDraft.make(
                            accountID: appState.currentAccount?.id, sessionID: settingsContext.activeSessionID)
                        if let compose = settingsContext.composeCoordinator {
                            compose.open(
                                ComposeLaunchRequest(
                                    wrapper: ComposeContextWrapper(context: .newPost, draft: feedbackDraft)
                                )
                            )
                        } else {
                            draft = feedbackDraft
                        }
                    } label: {
                        Label(MoroL10n.AppSupport.mastodonFeedback, systemImage: "at")
                    }
                    .accessibilityIdentifier("feedback.mastodon")
                }
            } footer: {
                Text(MoroL10n.AppSupport.feedbackPrivacy)
            }
            Section {
                Button {
                    if let openAccount = settingsContext.onOpenAccount {
                        openAccount(MoroBrand.officialMastodonAcct)
                    } else {
                        openURL(MoroBrand.officialMastodonURL)
                    }
                } label: {
                    channelRow(
                        title: "Mastodon",
                        value: "@moro",
                        accessory: settingsContext.onOpenAccount != nil ? "chevron.right" : "arrow.up.right"
                    ) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .moroScaledFont(size: MoroSettingsMetrics.iconPointSize, weight: .regular)
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(theme.colors.textPrimary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("feedback.officialMastodon")

                Link(destination: MoroBrand.officialXURL) {
                    channelRow(
                        title: "𝕏",
                        value: MoroBrand.officialXHandle,
                        accessory: "arrow.up.right"
                    ) {
                        Text(verbatim: "𝕏")
                            .moroScaledFont(size: MoroSettingsMetrics.iconPointSize, weight: .semibold)
                            .foregroundStyle(theme.colors.textPrimary)
                    }
                }
                .accessibilityIdentifier("feedback.officialX")
            } header: {
                MoroSettingsSectionHeader(title: MoroL10n.AppSupport.officialChannels)
            } footer: {
                Text(MoroL10n.AppSupport.officialChannelsFooter)
            }
        }
        .moroSettingsListChrome()
        .navigationTitle(MoroL10n.AppSupport.feedback)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $draft) { draft in
            if let apiClient {
                ComposeView(
                    context: .newPost,
                    apiClient: apiClient,
                    currentUserID: appState.currentAccount?.id,
                    accountSwitching: ComposeAccountSwitching.live(
                        sessions: settingsContext.accountSessions,
                        activeSessionID: settingsContext.activeSessionID
                    ),
                    initialDraft: draft,
                    onDismiss: { self.draft = nil }
                )
                    .environmentObject(appState)
                    .moroNavigationSheetSurface(detents: [.large])
            }
        }
    }

    private func channelRow<Icon: View>(
        title: String,
        value: String,
        accessory: String,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        HStack(spacing: MoroSettingsMetrics.iconTitleSpacing) {
            icon()
                .frame(width: iconColumnWidth)
                .accessibilityHidden(true)

            Text(verbatim: title)
                .font(.body)
                .foregroundStyle(theme.colors.textPrimary)

            Spacer(minLength: 8)

            Text(verbatim: value)
                .font(.body)
                .foregroundStyle(theme.colors.textSecondary)
                .lineLimit(1)

            Image(systemName: accessory)
                .moroScaledFont(size: 13, weight: .semibold)
                .foregroundStyle(theme.colors.textTertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .alignmentGuide(.listRowSeparatorLeading) { dimensions in
            dimensions[.leading] + iconColumnWidth + MoroSettingsMetrics.iconTitleSpacing
        }
    }
}
