//
//  Moro19ArchitectureSlotTests.swift
//  moroTests
//
//  Unit tests for Moro 1.9.0 extensibility slots:
//  - MoroIconography semantic icon packs & MoroTheme visual tokens
//  - MoroModels cross-platform types
//

import Foundation
import Testing

@testable import moro

@Suite("Moro 1.9 Extensibility Slots")
struct Moro19ArchitectureSlotTests {

    private struct CustomV2IconPack: MoroIconPack {
        let id = "moro2-custom"

        func asset(for symbol: MoroSymbol, active: Bool) -> MoroIconAsset {
            switch symbol {
            case .postLike:
                return .asset(active ? "moro2.star.filled" : "moro2.star")
            case .compose:
                return .system("feather")
            default:
                return MoroSystemIconPack.shared.asset(for: symbol, active: active)
            }
        }
    }

    @Test func everySemanticSymbolResolvesNonEmptyInBuiltInIconPacks() {
        for pack in MoroIconPackRegistry.builtIn {
            for symbol in MoroSymbol.allCases {
                let inactive = pack.asset(for: symbol, active: false)
                let active = pack.asset(for: symbol, active: true)
                #expect(!inactive.name.isEmpty)
                #expect(!active.name.isEmpty)
                #expect(!pack.systemName(for: symbol, active: false).isEmpty)
                #expect(!pack.systemName(for: symbol, active: true).isEmpty)
            }
        }
    }

    @Test func customIconPackPlugsIntoMoroThemeAndFallsBackCleanly() {
        let customPack = CustomV2IconPack()
        let resolved = MoroIconPackRegistry.pack(id: "moro2-custom", additionalPacks: [customPack])
        #expect(resolved.id == "moro2-custom")
        #expect(resolved.asset(for: .postLike, active: true) == .asset("moro2.star.filled"))
        #expect(resolved.asset(for: .compose, active: false) == .system("feather"))
        // Asset-based symbols gracefully fall back to SF Symbol names when UIKit/string APIs request one.
        #expect(resolved.systemName(for: .postLike, active: true) == "heart.fill")

        let theme = MoroTheme(icons: customPack)
        #expect(theme.icons.id == "moro2-custom")
        #expect(theme.surfaces == .editorial)

        let unknownFallback = MoroIconPackRegistry.pack(id: "nonexistent")
        #expect(unknownFallback.id == MoroSystemIconPack.shared.id)
    }

    @Test func mainTabAndTimelineTypePreserveCanonicalIconsViaIconographySlot() {
        #expect(MainTab.home.defaultIcon == "house")
        #expect(MainTab.home.defaultFilledIcon == "house.fill")
        #expect(MainTab.home.modernIcon == "rectangle.stack")
        #expect(MainTab.home.modernFilledIcon == "rectangle.stack.fill")
        #expect(MainTab.lists.defaultIcon == "list.bullet.rectangle.portrait")
        #expect(MainTab.lists.defaultFilledIcon == "list.bullet.rectangle.portrait.fill")
        #expect(TimelineType.home.icon == "house")
        #expect(TimelineType.local.icon == "building.2")
        #expect(TimelineType.federated.icon == "globe")
    }
}
