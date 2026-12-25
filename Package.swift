// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentDeck",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "AgentDeckDomain",
            targets: ["AgentDeckDomain"]
        ),
        .library(
            name: "AgentDeckRuntime",
            targets: ["AgentDeckRuntime"]
        ),
        .library(
            name: "AgentDeckUI",
            targets: ["AgentDeckUI"]
        ),
        .executable(
            name: "AgentDeck",
            targets: ["AgentDeck"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/TsichiChang/swift-melgeek-made90.git", from: "0.1.3")
    ],
    targets: [
        .target(
            name: "AgentDeckDomain",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "AgentDeckRuntime",
            dependencies: [
                "AgentDeckDomain",
                .product(name: "Made90Lighting", package: "swift-melgeek-made90")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "AgentDeckUI",
            dependencies: [
                "AgentDeckDomain",
                "AgentDeckRuntime"
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "AgentDeck",
            dependencies: [
                "AgentDeckDomain",
                "AgentDeckRuntime",
                "AgentDeckUI"
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "AgentDeckTests",
            dependencies: [
                "AgentDeckDomain",
                "AgentDeckRuntime",
                "AgentDeckUI",
                .product(name: "Made90Lighting", package: "swift-melgeek-made90")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
