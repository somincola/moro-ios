//
//  MoroIconography.swift
//  moro
//
//  Semantic icon & surface token extension slots on `MoroTheme`.
//  Allows future visual redesigns (such as Moro 2.0 custom vector/image icon packs
//  and alternate card surface styles) to swap artwork from a single registry without
//  rewriting feature views.
//

import SwiftUI

/// Semantic iconography identifiers used across navigation, timelines, post chrome, and compose.
nonisolated enum MoroSymbol: String, CaseIterable, Hashable, Sendable {
    // Navigation tabs & drawer destinations
    case tabHome
    case tabExplore
    case tabInbox
    case tabMe
    case tabLists
    case tabBookmarks
    case tabFavourites
    case tabSettings

    // Timeline sources
    case timelineHome
    case timelineLocal
    case timelineFederated
    case timelineList
    case timelineRemote

    // Post actions
    case postReply
    case postBoost
    case postLike
    case postBookmark
    case postQuote
    case postMore
    case postShare
    case postTranslate

    // Compose & utilities
    case compose
    case composeMedia
    case composePoll
    case composeSchedule
    case composeWarning
    case search
    case announcements
    case scheduled
    case cloudSync
    case close
    case confirm
    case back
}

/// Concrete renderable artwork for a `MoroSymbol` — either an SF Symbol or a custom Asset Catalog resource.
nonisolated enum MoroIconAsset: Equatable, Hashable, Sendable {
    case system(String)
    case asset(String)

    var name: String {
        switch self {
        case .system(let name), .asset(let name):
            return name
        }
    }

    var swiftUIImage: Image {
        switch self {
        case .system(let name):
            return Image(systemName: name)
        case .asset(let name):
            return Image(name)
        }
    }
}

/// Extensible iconography provider plugged into `MoroTheme`.
/// Custom 2.0 icon packs can implement this protocol to supply custom Asset Catalog
/// artwork or alternative SF Symbols per semantic slot.
nonisolated protocol MoroIconPack: Sendable {
    var id: String { get }
    func asset(for symbol: MoroSymbol, active: Bool) -> MoroIconAsset
}

nonisolated extension MoroIconPack {
    func image(for symbol: MoroSymbol, active: Bool = false) -> Image {
        asset(for: symbol, active: active).swiftUIImage
    }

    /// Resolves an SF Symbol name (or falls back to the system pack when a custom pack uses an asset).
    func systemName(for symbol: MoroSymbol, active: Bool = false) -> String {
        switch asset(for: symbol, active: active) {
        case .system(let name):
            return name
        case .asset:
            return MoroSystemIconPack.shared.asset(for: symbol, active: active).name
        }
    }
}

/// Default SF Symbol icon pack matching Moro 1.x's baseline iconography.
nonisolated struct MoroSystemIconPack: MoroIconPack {
    static let shared = MoroSystemIconPack()

    let id = "system"

    func asset(for symbol: MoroSymbol, active: Bool) -> MoroIconAsset {
        switch symbol {
        case .tabHome:
            return .system(active ? "house.fill" : "house")
        case .tabExplore:
            return .system("magnifyingglass")
        case .tabInbox:
            return .system(active ? "bell.fill" : "bell")
        case .tabMe:
            return .system(active ? "person.fill" : "person")
        case .tabLists:
            return .system(active ? "list.bullet.rectangle.portrait.fill" : "list.bullet.rectangle.portrait")
        case .tabBookmarks:
            return .system(active ? "bookmark.fill" : "bookmark")
        case .tabFavourites:
            return .system(active ? "heart.fill" : "heart")
        case .tabSettings:
            return .system(active ? "gearshape.fill" : "gearshape")

        case .timelineHome:
            return .system("house")
        case .timelineLocal:
            return .system("building.2")
        case .timelineFederated:
            return .system("globe")
        case .timelineList:
            return .system("list.bullet.rectangle.portrait")
        case .timelineRemote:
            return .system("globe.americas")

        case .postReply:
            return .system(active ? "arrowshape.turn.up.left.fill" : "arrowshape.turn.up.left")
        case .postBoost:
            return .system("arrow.2.squarepath")
        case .postLike:
            return .system(active ? "heart.fill" : "heart")
        case .postBookmark:
            return .system(active ? "bookmark.fill" : "bookmark")
        case .postQuote:
            return .system("quote.bubble")
        case .postMore:
            return .system("ellipsis")
        case .postShare:
            return .system("square.and.arrow.up")
        case .postTranslate:
            return .system("translate")

        case .compose:
            return .system("square.and.pencil")
        case .composeMedia:
            return .system("photo.on.rectangle.angled")
        case .composePoll:
            return .system("chart.bar.xaxis")
        case .composeSchedule:
            return .system("calendar.badge.clock")
        case .composeWarning:
            return .system("exclamationmark.triangle")
        case .search:
            return .system("magnifyingglass")
        case .announcements:
            return .system("megaphone")
        case .scheduled:
            return .system("calendar.badge.clock")
        case .cloudSync:
            return .system("icloud")
        case .close:
            return .system("xmark")
        case .confirm:
            return .system("checkmark")
        case .back:
            return .system("chevron.left")
        }
    }
}

/// Alternate modern SF Symbol pack for navigation surfaces.
nonisolated struct MoroModernIconPack: MoroIconPack {
    static let shared = MoroModernIconPack()

    let id = "modern"

    func asset(for symbol: MoroSymbol, active: Bool) -> MoroIconAsset {
        switch symbol {
        case .tabHome:
            return .system(active ? "rectangle.stack.fill" : "rectangle.stack")
        case .tabExplore:
            return .system(active ? "safari.fill" : "safari")
        case .tabMe:
            return .system(active ? "person.crop.circle.fill" : "person.crop.circle")
        default:
            return MoroSystemIconPack.shared.asset(for: symbol, active: active)
        }
    }
}

/// Central registry for available icon packs; 2.0 custom packs register here without modifying callers.
nonisolated enum MoroIconPackRegistry {
    static let builtIn: [any MoroIconPack] = [
        MoroSystemIconPack.shared,
        MoroModernIconPack.shared,
    ]

    static func pack(id: String, additionalPacks: [any MoroIconPack] = []) -> any MoroIconPack {
        let all = additionalPacks + builtIn
        return all.first { $0.id == id } ?? MoroSystemIconPack.shared
    }
}

/// Visual surface geometry tokens on `MoroTheme`, enabling cohesive 2.0 surface restyling.
nonisolated struct MoroSurfaceTokens: Equatable, Sendable {
    let cardCornerRadius: CGFloat
    let mediaCornerRadius: CGFloat
    let controlCornerRadius: CGFloat
    let borderWidth: CGFloat
    let rowHorizontalPadding: CGFloat
    let rowVerticalPadding: CGFloat

    static let editorial = MoroSurfaceTokens(
        cardCornerRadius: 14,
        mediaCornerRadius: 12,
        controlCornerRadius: 12,
        borderWidth: 0.75,
        rowHorizontalPadding: 16,
        rowVerticalPadding: 12
    )
}

/// Renders a semantic `MoroSymbol` using the current environment's `MoroTheme.icons` pack.
struct MoroSymbolImage: View {
    @Environment(\.moroTheme) private var theme
    let symbol: MoroSymbol
    var active: Bool = false

    var body: some View {
        theme.icons.image(for: symbol, active: active)
    }
}
