// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentDeck",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "AgentDeckCore",
            targets: ["AgentDeckCore"]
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
            name: "AgentDeckCore",
            dependencies: [
                .product(name: "Made90Lighting", package: "swift-melgeek-made90")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "AgentDeck",
            dependencies: ["AgentDeckCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "AgentDeckTests",
            dependencies: [
                "AgentDeckCore",
                .product(name: "Made90Lighting", package: "swift-melgeek-made90")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
