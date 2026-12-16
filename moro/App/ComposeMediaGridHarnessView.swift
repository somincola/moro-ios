//
//  ComposeMediaGridHarnessView.swift
//  moro
//
//  Deterministic UI-test harness for attachment identity and repeated deletion.
//

#if DEBUG
import SwiftUI

struct ComposeMediaGridHarnessView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var attachments = Self.makeAttachments()

    var body: some View {
        Group {
            if ProcessInfo.processInfo.environment["UITEST_GRID_FAILURE"] == "1" {
                ScrollView { grid }
            } else {
                VStack(spacing: 16) {
                    Text(attachments.map(\.id).joined(separator: ","))
                        .font(.caption.monospaced())
                        .frame(minWidth: 1, minHeight: 1)
                        .accessibilityIdentifier("compose.media.ids")

                    grid

                    Button("Reset") {
                        attachments = Self.makeAttachments()
                    }
                    .accessibilityIdentifier("compose.media.reset")
                }
            }
        }
        .moroTheme(MoroTheme(colorScheme: colorScheme, accent: .monochrome))
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(.systemBackground))
    }

    private var grid: some View {
        ComposeMediaGridView(
            attachments: attachments,
            onRemove: { attachmentID in
                attachments.removeAll { $0.id == attachmentID }
            },
            onEditAlt: { id in
                if let i = attachments.firstIndex(where: { $0.id == id }) {
                    attachments[i].description = "Edited"
                }
            },
            onRetry: { id in
                if let i = attachments.firstIndex(where: { $0.id == id }) {
                    attachments[i].uploadState = .uploaded
                }
            }
        )
    }

    private static func makeAttachments() -> [MediaAttachment] {
        // Instances may allow more than 4 attachments; UITEST_COMPOSE_MEDIA_COUNT exercises that grid.
        let count = Int(ProcessInfo.processInfo.environment["UITEST_COMPOSE_MEDIA_COUNT"] ?? "") ?? 4
        if ProcessInfo.processInfo.environment["UITEST_GRID_FAILURE"] == "1" {
            ProfileMediaFixture.prepare()
            return (1...count).map { index in
                let animated = count > 3 && index == 3
                return MediaAttachment(id: "media-\(index)",
                    url: animated ? ProfileMediaFixture.avatarURL : ProfileMediaFixture.staticAvatarURL,
                    previewURL: ProfileMediaFixture.staticAvatarURL, type: "image",
                    uploadState: index == 2 ? .failed(error: nil) : .uploaded,
                    hasAnimatedGIFSource: animated)
            }
        }
        return (1...max(1, count)).map { index in
            ("media-\(index)", index == 2 ? "video" : "image")
        }.map { id, type in
            MediaAttachment(
                id: id,
                url: URL(string: "about:blank#\(id)")!,
                previewURL: nil,
                type: type,
                description: nil,
                focus: nil,
                uploadState: .uploaded
            )
        }
    }
}
#endif
