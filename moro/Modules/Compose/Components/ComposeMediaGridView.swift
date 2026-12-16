//
//  ComposeMediaGridView.swift
//  moro
//
//  Media grid view for compose screen with upload states and layout matching timeline posts.
//

import SwiftUI

struct ComposeMediaGridView: View {
    let attachments: [MediaAttachment]
    let onRemove: (String) -> Void
    let onEditAlt: (String) -> Void
    let onRetry: (String) -> Void
    var showsEditingControls = true
    @State private var preview: ComposeMediaPreview?
    
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var failureTextHeight: CGFloat = 88
    @ScaledMetric(relativeTo: .footnote) private var altBandHeight: CGFloat = 20

    /// Reserve a separate band for removal, plus room for a wrapped message and retry.
    private func rowHeight(_ row: ArraySlice<MediaAttachment>, minimum: CGFloat) -> CGFloat {
        guard showsEditingControls else { return minimum }
        let height = row.contains { $0.playbackKind != nil } ? max(minimum, 46 + 2 * (altBandHeight + 2)) : minimum
        guard row.contains(where: {
            if case .failed = $0.uploadState { return true }
            return false
        }) else { return height }
        return max(height, 2 * MoroUtilityButtonMetrics.hitTargetSize + failureTextHeight)
    }

    var body: some View {
        if attachments.isEmpty {
            EmptyView()
        } else {
            gridLayout(for: attachments)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
                .clipped()
                .fullScreenCover(item: $preview) { item in
                    if let index = item.photoIndex {
                        ImagePreviewView(attachments: item.photos, initialIndex: index)
                    } else {
                        RoutedVideoPreview(attachment: item.target)
                    }
                }
        }
    }
    
    @ViewBuilder
    private func gridLayout(for items: [MediaAttachment]) -> some View {
        switch items.count {
        case 1:
            singleItemLayout(items)
        case 2:
            twoItemLayout(items)
        case 3:
            threeItemLayout(items)
        case 4:
            fourPlusItemLayout(items)
        default:
            // Instances that allow more than 4 attachments: every tile stays visible so each
            // one can still be removed, retried or given ALT text (no "+N" overflow).
            manyItemLayout(items)
        }
    }

    @ViewBuilder
    private func manyItemLayout(_ items: [MediaAttachment]) -> some View {
        let columns = dynamicTypeSize.isAccessibilitySize ? 2 : 3
        let rows = stride(from: 0, to: items.count, by: columns).map {
            Array(items[$0..<min($0 + columns, items.count)])
        }
        VStack(spacing: 2) {
            ForEach(rows.indices, id: \.self) { rowIndex in
                let row = rows[rowIndex]
                HStack(spacing: 2) {
                    ForEach(row) { mediaTile($0) }
                    // Keep tiles the same width in a short last row.
                    ForEach(0..<(columns - row.count), id: \.self) { _ in
                        Color.clear
                    }
                }
                .frame(height: rowHeight(row[...], minimum: row.contains { $0.playbackKind != nil } ? 140 : 120))
            }
        }
    }
    
    // MARK: - Single Item Layout
    
    @ViewBuilder
    private func singleItemLayout(_ items: [MediaAttachment]) -> some View {
        mediaTile(items[0])
            .frame(height: rowHeight(items[...], minimum: 280))
    }
    
    // MARK: - Two Item Layout
    
    @ViewBuilder
    private func twoItemLayout(_ items: [MediaAttachment]) -> some View {
        HStack(spacing: 2) {
            mediaTile(items[0])
            
            mediaTile(items[1])
        }
        .frame(height: rowHeight(items[...], minimum: 200))
    }
    
    // MARK: - Three Item Layout
    
    @ViewBuilder
    private func threeItemLayout(_ items: [MediaAttachment]) -> some View {
        let minimum: CGFloat = items.dropFirst().contains { $0.playbackKind != nil } ? 140 : 99
        let top = rowHeight(items[1...1], minimum: minimum)
        let bottom = rowHeight(items[2...2], minimum: minimum)
        let height = rowHeight(items.prefix(1), minimum: top + bottom + 2)
        HStack(spacing: 2) {
            // Left: first item takes half width
            mediaTile(items[0])
            
            // Right: two items stacked
            VStack(spacing: 2) {
                mediaTile(items[1]).frame(height: top)
                mediaTile(items[2]).frame(height: height - top - 2)
            }
        }
        // Keep the center playable between the top remove control and bottom ALT target.
        .frame(height: height)
    }
    
    // MARK: - Four+ Item Layout
    
    @ViewBuilder
    private func fourPlusItemLayout(_ items: [MediaAttachment]) -> some View {
        let displayedItems = Array(items.prefix(4))
        let hasMore = items.count > 4
        let moreCount = items.count - 4
        
        VStack(spacing: 2) {
            // First row: 2 items
            HStack(spacing: 2) {
                mediaTile(displayedItems[0])
                
                mediaTile(displayedItems[1])
            }
            .frame(height: rowHeight(items.prefix(2), minimum: 139))

            // Second row: 2 items (with potential "more" overlay)
            HStack(spacing: 2) {
                if displayedItems.count > 2 {
                    mediaTile(displayedItems[2])
                }
                
                if displayedItems.count > 3 {
                    ZStack {
                        mediaTile(displayedItems[3])
                        
                        // "More" overlay if there are additional images
                        if hasMore {
                            Rectangle()
                                .fill(Color.black.opacity(0.6))
                            
                            Text("+\(moreCount)")
                                .moroScaledFont(size: 28, weight: .bold)
                                .foregroundStyle(.white)
                        }
                    }
                }
            }
            .frame(height: rowHeight(items.suffix(2), minimum: 139))
        }
    }

    private func mediaTile(_ attachment: MediaAttachment) -> some View {
        ComposeMediaTileView(
            attachment: attachment,
            showsEditingControls: showsEditingControls,
            position: (attachments.firstIndex { $0.id == attachment.id } ?? 0) + 1,
            onPreview: { preview = ComposeMediaPreview(selected: attachment.id, in: attachments) },
            onRemove: { onRemove(attachment.id) },
            onEditAlt: { onEditAlt(attachment.id) },
            onRetry: { onRetry(attachment.id) }
        )
        .id(attachment.id)
    }
}

/// Freeze order and identity when opening. Earlier placeholders can still finish uploading.
struct ComposeMediaPreview: Identifiable {
    let target: Status.Attachment
    let photos: [Status.Attachment]
    let photoIndex: Int?
    var id: String { target.id }

    init?(selected: String, in attachments: [MediaAttachment]) {
        let available = attachments.compactMap(\.previewAttachment)
        guard let target = available.first(where: { $0.id == selected }) else { return nil }
        self.target = target
        photos = available.filter { $0.type == "image" }
        photoIndex = photos.firstIndex { $0.id == selected }
    }
}

extension MediaAttachment {
    enum PlaybackKind { case video, gif }

    var playbackKind: PlaybackKind? {
        guard previewAttachment != nil else { return nil }
        switch type {
        case "video": return .video
        case "gifv": return .gif
        case "image" where hasAnimatedGIFSource && ["", "gif"].contains(url.pathExtension.lowercased()): return .gif
        default: return nil
        }
    }

    var thumbnailURL: URL? { previewURL ?? (type == "image" ? url : nil) }

    var previewAttachment: Status.Attachment? {
        guard isVisual, uploadState.isUploaded,
              url.isFileURL || (["https", "http"].contains(url.scheme?.lowercased()) && url.host?.isEmpty == false)
        else { return nil }
        return Status.Attachment(id: id, type: type, url: url, previewURL: previewURL, description: description)
    }
}

// MARK: - Compose Media Tile View

private struct ComposeMediaTileView: View {
    let attachment: MediaAttachment
    let showsEditingControls: Bool
    let position: Int
    let onPreview: () -> Void
    let onRemove: () -> Void
    let onEditAlt: () -> Void
    let onRetry: () -> Void
    @Environment(\.accessibilityPlayAnimatedImages) private var playAnimatedImages
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    @Environment(\.moroTheme) private var theme
    
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // Non-interactive image layer: `.scaledToFill()` extends beyond the
                // tile bounds and `.clipped()` only clips drawing, not SwiftUI hit-testing.
                // Disabling hit-testing here prevents tall photos from stealing taps from
                // the text editor directly above the media grid.
                Group {
                    if attachment.type == "video" || attachment.type == "gifv", let previewImage = attachment.previewImage {
                        Image(uiImage: previewImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    } else if attachment.previewAttachment != nil, let url = attachment.thumbnailURL {
                        CachedAsyncImage(url: url) { image in
                            image
                                .resizable()
                                .scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                        } placeholder: {
                            if let localPreview = attachment.previewImage {
                                Image(uiImage: localPreview)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: geometry.size.width, height: geometry.size.height)
                                    .clipped()
                            } else {
                                placeholderView
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    } else if let previewImage = attachment.previewImage {
                        Image(uiImage: previewImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    } else if case .failed = attachment.uploadState {
                        Rectangle().fill(theme.colors.surfaceSubtle)
                    } else {
                        placeholderView
                    }
                }
                .allowsHitTesting(false)
                
                .accessibilityHidden(true)

                // Sibling controls stay above the bounded target, including ALT and removal.
                if attachment.previewAttachment != nil {
                    // Match ZoomableImageView's motion preferences for native animated images.
                    let playback = attachment.type == "image" && (!playAnimatedImages || reduceMotion)
                        ? nil : attachment.playbackKind
                    Button(action: onPreview) {
                        Color.clear
                            .overlay {
                                if playback != nil {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 21, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .offset(x: 1)
                                        .frame(width: 46, height: 46)
                                        .background(Color(white: 0.28), in: Circle())
                                        .overlay(Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1))
                                        .accessibilityHidden(true)
                                        .allowsHitTesting(false)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(previewLabel(playback))
                    .accessibilityValue(attachment.description ?? "")
                    .accessibilityIdentifier("compose.media.preview.\(attachment.id)")
                }

                // Upload state overlay
                uploadStateOverlay
                
                // Alt text is editable once the server attachment exists.
                if showsEditingControls, case .uploaded = attachment.uploadState {
                    altTextButtonOverlay
                }

                // Removal remains available while uploading and after failures so an
                // attachment can never trap the composer in a blocked state.
                if showsEditingControls { removeButtonOverlay }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .contentShape(Rectangle())
        }
    }
    
    // MARK: - Subviews
    
    private func previewLabel(_ playback: MediaAttachment.PlaybackKind?) -> String {
        switch playback {
        case .video: MoroL10n.ComposeMedia.playVideo(position)
        case .gif: MoroL10n.ComposeMedia.playGIF(position)
        case nil: MoroL10n.ComposeMedia.preview(position)
        }
    }

    private var placeholderView: some View {
        Rectangle()
            .fill(theme.colors.surfaceSubtle)
            .overlay {
                Image(systemName: attachment.type == "video" ? "video" : "photo")
                    .moroScaledFont(size: 24)
                    .foregroundStyle(theme.colors.textSecondary)
            }
    }
    
    @ViewBuilder
    private var uploadStateOverlay: some View {
        switch attachment.uploadState {
        case .uploading(let progress):
            ZStack {
                Rectangle()
                    .fill(Color.black.opacity(0.5))
                
                VStack(spacing: theme.spacing.s) {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(1.2)
                    
                    Text(MoroL10n.ComposeMedia.uploading(Int(progress * 100)))
                        .font(theme.typography.caption)
                        .foregroundStyle(.white)
                }
            }
            
        case .failed:
            ZStack {
                Rectangle()
                    .fill(Color.black.opacity(0.6))
                
                VStack(spacing: theme.spacing.s) {
                    Text(MoroL10n.ComposeMedia.uploadFailed)
                        .font(theme.typography.caption)
                        .foregroundStyle(.white)

                    if showsEditingControls {
                        Button(action: onRetry) {
                            Text(MoroL10n.ComposeMedia.retry)
                                .font(theme.typography.caption)
                                .foregroundStyle(theme.colors.primaryForeground)
                                .padding(.horizontal, theme.spacing.s)
                                .padding(.vertical, 4)
                                .frame(minWidth: 44, minHeight: 44)
                                .background(theme.colors.primary500, in: RoundedRectangle(cornerRadius: 16))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("compose.media.retry.\(attachment.id)")
                    }
                }
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 4)
                .padding(.top, showsEditingControls ? MoroUtilityButtonMetrics.hitTargetSize + 2 : 0)
            }

        case .pendingUpload:
            Rectangle()
                .fill(Color.black.opacity(0.28))

        case .uploaded:
            EmptyView()
        }
    }
    
    private var removeButtonOverlay: some View {
        VStack {
            HStack {
                Spacer()
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.white)
                        .background(Circle().fill(.black.opacity(0.5)))
                        .frame(width: MoroUtilityButtonMetrics.hitTargetSize, height: MoroUtilityButtonMetrics.hitTargetSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(2)
                .accessibilityLabel(Text(MoroL10n.ComposeMedia.removeAttachment))
                .accessibilityIdentifier("compose.media.remove.\(attachment.id)")
            }

            Spacer()
        }
        .zIndex(2)
    }

    private var altLabel: String {
        attachment.description?.isEmpty == false ? MoroL10n.ImagePreview.altBadge : MoroL10n.ComposeMedia.addAlt
    }

    private var altTextButtonOverlay: some View {
        VStack {
            Spacer()

            HStack {
                Button(action: onEditAlt) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            Image(systemName: attachment.description?.isEmpty == false ? "text.bubble.fill" : "text.bubble")
                                .font(.system(size: 12))
                            Text(altLabel)
                        }
                        .fixedSize()
                        Text(MoroL10n.ImagePreview.altBadge)
                    }
                    .lineLimit(1)
                    .font(theme.typography.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(altLabel)
                .buttonStyle(.plain)
                .padding(.horizontal, 6)
                .accessibilityIdentifier("compose.media.alt.\(attachment.id)")
                
                Spacer()
            }
        }
        .zIndex(1)
    }
}
