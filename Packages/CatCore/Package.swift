// swift-tools-version: 6.0

import PackageDescription

// Platform-agnostic core of CatCommander: models, file-system providers, listings, keymap and
// configuration. Must not depend on AppKit - UI types live in the app target only.
let package = Package(
    name: "CatCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CatCore", targets: ["CatCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.3.0"),
    ],
    targets: [
        .target(
            name: "CatCore",
            dependencies: [
                .product(name: "Yams", package: "Yams"),
            ]
        ),
        .testTarget(
            name: "CatCoreTests",
            dependencies: ["CatCore"]
        ),
    ]
)
