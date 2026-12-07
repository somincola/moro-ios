// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "MoroModules",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "MoroLocalization",
            targets: ["MoroLocalization"]
        ),
        .library(
            name: "MoroCore",
            targets: ["MoroCore"]
        ),
        .library(
            name: "MoroModels",
            targets: ["MoroModels"]
        ),
    ],
    targets: [
        .target(
            name: "MoroLocalization",
            path: "moro",
            sources: [
                "Core/Localization/MoroL10n.swift",
                "Core/Localization/PostLanguageSupport.swift",
                "Core/Services/TranslationService.swift",
            ],
            resources: [
                .process("Resources/Localizations/Moro.xcstrings"),
            ]
        ),
        .target(
            name: "MoroCore",
            dependencies: [
                "MoroLocalization",
            ],
            path: "moro",
            sources: [
                "Core/API/APIError.swift",
                "Core/API/MastodonServerError.swift",
                "Core/Utils/AutoRefreshSchedule.swift",
                "Core/Utils/CoalescedRefresh.swift",
                "Core/Utils/Date+Extensions.swift",
                "Core/Utils/DateFormatterCache.swift",
                "Core/Utils/HTMLParser.swift",
                "Core/Utils/IndexedCollection.swift",
                "Core/Utils/MastodonAccountDeletionURL.swift",
                "Core/Utils/MastodonTextCounter.swift",
            ]
        ),
        .target(
            name: "MoroModels",
            dependencies: [
                "MoroCore",
                "MoroLocalization",
            ],
            path: "moro",
            sources: [
                "Core/Models/Marker.swift",
                "Core/Models/MastodonList.swift",
                "Core/Models/MastodonVisibility.swift",
                "Core/Models/PushSubscription.swift",
                "Core/Models/ServerCapabilityProfile.swift",
                "Core/Models/ServerFilter.swift",
                "Core/Models/StatusSource.swift",
                "Core/Models/StatusTranslationPayload.swift",
            ]
        ),
    ]
)
