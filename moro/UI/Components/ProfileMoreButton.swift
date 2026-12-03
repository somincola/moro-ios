//
//  ProfileMoreButton.swift
//  moro
//
//  More menu button for user profile actions (Share, Mute, Block, Report).
//

import SwiftUI

/// Circular backed icon for floating controls shown over full-screen media.
struct FloatingNavIconLabel: View {
    let systemName: String
    var isLoading = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if #available(iOS 26, *), !reduceTransparency, contrast != .increased {
                glyph.glassEffect(.regular.tint(.black.opacity(0.28)).interactive(), in: .circle)
                    .environment(\.colorScheme, .dark)
            } else {
                glyph.background(Color(white: 0.16).opacity(reduceTransparency || contrast == .increased ? 1 : 0.82), in: Circle())
                    .overlay { Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1) }
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }

    private var glyph: some View {
        ZStack {
            if isLoading { ProgressView().tint(.white) }
            else { Image(systemName: systemName).moroScaledFont(size: 16, weight: .semibold) }
        }
        .foregroundStyle(.white)
        .frame(width: 40, height: 40)
    }
}

struct ProfileMoreButton: View {
    let account: Account?
    let relationship: Relationship?
    /// Explicit icon color; nil inherits the bar tint.
    var iconColor: Color? = nil
    var onShare: () -> Void
    var onEditProfile: (() -> Void)? = nil
    var onSettings: (() -> Void)? = nil
    var onBookmarks: (() -> Void)? = nil
    var onFavourites: (() -> Void)? = nil
    var onExplore: (() -> Void)? = nil
    var onCopyLink: (() -> Void)? = nil
    var onOpenInBrowser: (() -> Void)? = nil
    var onAddToList: (() -> Void)? = nil
    var onEditNote: (() -> Void)? = nil
    var onMute: (() -> Void)? = nil
    var onBlock: (() -> Void)? = nil
    var onReport: (() -> Void)? = nil

    init(
        account: Account?,
        relationship: Relationship?,
        iconColor: Color? = nil,
        onShare: @escaping () -> Void,
        onEditProfile: (() -> Void)? = nil,
        onSettings: (() -> Void)? = nil,
        onBookmarks: (() -> Void)? = nil,
        onFavourites: (() -> Void)? = nil,
        onExplore: (() -> Void)? = nil,
        onCopyLink: (() -> Void)? = nil,
        onOpenInBrowser: (() -> Void)? = nil,
        onAddToList: (() -> Void)? = nil,
        onEditNote: (() -> Void)? = nil,
        onMute: (() -> Void)? = nil,
        onBlock: (() -> Void)? = nil,
        onReport: (() -> Void)? = nil
    ) {
        self.account = account
        self.relationship = relationship
        self.iconColor = iconColor
        self.onShare = onShare
        self.onEditProfile = onEditProfile
        self.onSettings = onSettings
        self.onBookmarks = onBookmarks
        self.onFavourites = onFavourites
        self.onExplore = onExplore
        self.onCopyLink = onCopyLink
        self.onOpenInBrowser = onOpenInBrowser
        self.onAddToList = onAddToList
        self.onEditNote = onEditNote
        self.onMute = onMute
        self.onBlock = onBlock
        self.onReport = onReport
    }

    var body: some View {
        Menu {
            if let onEditProfile {
                Button(action: onEditProfile) {
                    MoroMenuItemLabel(
                        title: MoroL10n.AccountMgmt.editProfile,
                        systemImage: "pencil"
                    )
                }
            }

            if onBookmarks != nil || onFavourites != nil || onExplore != nil {
                if onEditProfile != nil {
                    Divider()
                }

                if let onBookmarks {
                    Button(action: onBookmarks) {
                        MoroMenuItemLabel(
                            title: MoroL10n.Navigation.bookmarks,
                            systemImage: "bookmark"
                        )
                    }
                }

                if let onFavourites {
                    Button(action: onFavourites) {
                        MoroMenuItemLabel(
                            title: MoroL10n.Navigation.favourites,
                            systemImage: "heart"
                        )
                    }
                }

                if let onExplore {
                    Button(action: onExplore) {
                        MoroMenuItemLabel(title: MoroL10n.Navigation.explore, systemImage: MainTab.explore.icon)
                    }
                    .accessibilityIdentifier("profile.menu.explore")
                }
            }

            if onEditProfile != nil || onBookmarks != nil
                || onFavourites != nil || onExplore != nil
            {
                Divider()
            }

            // Share
            Button(action: onShare) {
                MoroMenuItemLabel(title: MoroL10n.Profile.share, systemImage: "square.and.arrow.up")
            }

            if let onCopyLink {
                Button(action: onCopyLink) {
                    MoroMenuItemLabel(title: MoroL10n.Profile.copyLink, systemImage: "link")
                }
            }

            if let onOpenInBrowser {
                Button(action: onOpenInBrowser) {
                    MoroMenuItemLabel(title: MoroL10n.Profile.openInBrowser, systemImage: "safari")
                }
            }

            if let onAddToList {
                Button(action: onAddToList) {
                    MoroMenuItemLabel(
                        title: MoroL10n.Profile.addToList, systemImage: "text.badge.plus")
                }
            }

            if let onEditNote {
                let hasNote = relationship?.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                Button(action: onEditNote) {
                    MoroMenuItemLabel(
                        title: hasNote ? MoroL10n.AccountNote.editAction : MoroL10n.AccountNote.addAction,
                        systemImage: "note.text"
                    )
                }
                .accessibilityIdentifier("profile.menu.editNote")
            }

            if onMute != nil || onBlock != nil {
                Divider()
            }

            if let onMute {
                Button(action: onMute) {
                    MoroMenuItemLabel(
                        title: relationship?.muting == true
                            ? MoroL10n.Profile.unmute
                            : MoroL10n.PostMenu.actionMute,
                        systemImage: relationship?.muting == true ? "bell" : "bell.slash"
                    )
                }
            }

            if let onBlock {
                Button(role: relationship?.blocking == true ? nil : .destructive, action: onBlock) {
                    MoroMenuItemLabel(
                        title: relationship?.blocking == true
                            ? MoroL10n.Profile.unblock
                            : MoroL10n.PostMenu.actionBlock,
                        systemImage: relationship?.blocking == true
                            ? "hand.raised.slash"
                            : "hand.raised",
                        isDestructive: relationship?.blocking != true
                    )
                }
            }

            if let onReport {
                Divider()
                Button(role: .destructive, action: onReport) {
                    MoroMenuItemLabel(
                        title: MoroL10n.Profile.report,
                        systemImage: "flag",
                        isDestructive: true
                    )
                }
            }

            if let onSettings {
                Divider()
                Button(action: onSettings) {
                    MoroMenuItemLabel(
                        title: MoroL10n.Settings.title,
                        systemImage: "gearshape"
                    )
                }
                .accessibilityIdentifier("profile.settings")
            }
        } label: {
            Image(systemName: "ellipsis")
                .moroScaledFont(size: 17, weight: .semibold)
                .foregroundStyle(iconColor.map(AnyShapeStyle.init) ?? AnyShapeStyle(.tint))
                .animation(.easeOut(duration: 0.15), value: iconColor)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(MoroL10n.Profile.moreActions))
        .accessibilityIdentifier("profile.moreButton")
    }
}
