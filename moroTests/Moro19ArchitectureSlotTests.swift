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

    // MARK: - ServerCapabilityProfile & Store

    @Test func serverFlavorAndVersionParseRealFediverseStrings() {
        #expect(ServerFlavor.detect(versionString: "4.3.2") == .mastodon)
        #expect(ServerFlavor.detect(versionString: "4.3.0+glitch") == .glitchSoc)
        #expect(ServerFlavor.detect(versionString: "4.2.8+hometown-1.1.1") == .hometown)
        #expect(ServerFlavor.detect(versionString: "2.7.2 (compatible; Pleroma 2.6.0)") == .pleroma)
        #expect(ServerFlavor.detect(versionString: "2.7.2 (compatible; Akkoma 3.13.2)") == .akkoma)
        #expect(ServerFlavor.detect(versionString: "0.17.0 (compatible; GoToSocial 0.17.0)") == .gotosocial)
        #expect(ServerFlavor.detect(versionString: "2024.11 (compatible; Sharkey)") == .sharkey)
        #expect(ServerFlavor.detect(versionString: "2.7.2 (compatible; Iceshrimp)") == .iceshrimp)

        #expect(ServerSemanticVersion.parse(from: "4.3.0+glitch") == ServerSemanticVersion(major: 4, minor: 3, patch: 0))
        #expect(ServerSemanticVersion.parse(from: "4.5.1")! > ServerSemanticVersion.parse(from: "4.3.9")!)
    }

    @Test func serverCapabilityProfileInfersExpectedCapabilitiesByFlavorAndVersion() {
        let mastodon42 = ServerCapabilityProfile.infer(domain: "old.social", versionString: "4.2.10")
        #expect(mastodon42.flavor == .mastodon)
        #expect(mastodon42.supportsGroupedNotifications == false)
        #expect(mastodon42.supportsQuotePosts == false)
        #expect(mastodon42.supportsServerTranslation == true)
        #expect(mastodon42.supportsEditHistory == true)

        let mastodon45 = ServerCapabilityProfile.infer(domain: "mastodon.social", versionString: "4.5.0")
        #expect(mastodon45.supportsGroupedNotifications == true)
        #expect(mastodon45.supportsNotificationPolicyV2 == true)
        #expect(mastodon45.supportsQuotePosts == true)

        let gts = ServerCapabilityProfile.infer(domain: "gts.example", versionString: "0.17.0 (compatible; GoToSocial 0.17.0)")
        #expect(gts.flavor == .gotosocial)
        #expect(gts.supportsScheduledStatuses == false)
        #expect(gts.supportsGroupedNotifications == false)

        let akkoma = ServerCapabilityProfile.infer(domain: "akkoma.example", versionString: "2.7.2 (compatible; Akkoma 3.13.0)")
        #expect(akkoma.flavor == .akkoma)
        #expect(akkoma.supportsQuotePosts == true)
        #expect(akkoma.supportsEditHistory == true)
    }

    @Test @MainActor func serverCapabilityStorePreservesRuntimeRestrictionsAcrossRefreshes() {
        let store = ServerCapabilityStore()
        let instance = MastodonInstanceV2(
            domain: "m.cmx.im",
            title: "CMX",
            description: "",
            thumbnail: nil,
            contact: nil,
            registrations: nil,
            rules: nil,
            languages: nil,
            configuration: nil,
            version: "4.3.2"
        )

        let initial = store.update(from: instance, cacheKey: "https://m.cmx.im")
        #expect(initial.supportsGroupedNotifications == true)
        #expect(initial.supportsPublicLocalTimeline == true)

        // Simulate runtime 422 fallback on public local timeline and 404 fallback on v2 notifications.
        store.recordPublicLocalTimelineSupported(false, for: "https://m.cmx.im")
        store.recordGroupedNotificationsSupported(false, for: "m.cmx.im")
        #expect(store.profile(for: "m.cmx.im")?.supportsPublicLocalTimeline == false)
        #expect(store.profile(for: "m.cmx.im")?.supportsGroupedNotifications == false)

        // Re-ingesting the same server version must retain the runtime-observed restrictions.
        let refreshed = store.update(from: instance, cacheKey: "https://m.cmx.im")
        #expect(refreshed.supportsPublicLocalTimeline == false)
        #expect(refreshed.supportsGroupedNotifications == false)
    }

    @Test @MainActor func mastodonClientConformsToEveryDomainAPIProtocol() {
        let client: any MastodonAPI = MastodonClient(authInterceptor: AuthInterceptor(tokenProvider: AppState()))
        #expect(client is any MastodonInstanceAPI)
        #expect(client is any MastodonAccountAPI)
        #expect(client is any MastodonTimelineAPI)
        #expect(client is any MastodonStatusInteractionAPI)
        #expect(client is any MastodonComposeAPI)
        #expect(client is any MastodonNotificationAPI)
        #expect(client is any MastodonDirectMessageAPI)
        #expect(client is any MastodonListsAPI)
        #expect(client is any MastodonSearchAPI)
    }
}
