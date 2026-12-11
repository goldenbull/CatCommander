// swift-tools-version: 6.0

import PackageDescription

// Platform-agnostic core of CatCommander: models, file-system providers, listings, keymap and
// configuration. Must not depend on AppKit - UI types live in the app target only.
//
// Container formats are separate targets that depend only on CatCore's plugin protocol and are
// registered at compile time by the app (decision H).
let package = Package(
    name: "CatCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CatCore", targets: ["CatCore"]),
        .library(name: "CatArchiveZip", targets: ["CatArchiveZip"]),
        .library(name: "CatArchive7z", targets: ["CatArchive7z"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.3.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.21"),
        // Pinned by revision (tag 1.6.2): the package uses unsafeFlags, which SwiftPM refuses in
        // version-based dependencies.
        .package(url: "https://github.com/OlehKulykov/PLzmaSDK.git", revision: "4dbac7ac03ffd7f69ea5b03ec149683a351c37a9"),
    ],
    targets: [
        .target(
            name: "CatCore",
            dependencies: [
                .product(name: "Yams", package: "Yams"),
            ]
        ),
        .target(
            name: "CatArchiveZip",
            dependencies: [
                "CatCore",
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ]
        ),
        .target(
            name: "CatArchive7z",
            dependencies: [
                "CatCore",
                .product(name: "PLzmaSDK", package: "PLzmaSDK"),
            ]
        ),
        .testTarget(
            name: "CatCoreTests",
            dependencies: ["CatCore"]
        ),
        .testTarget(
            name: "CatArchiveTests",
            dependencies: [
                "CatCore", "CatArchiveZip", "CatArchive7z",
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "PLzmaSDK", package: "PLzmaSDK"),
            ]
        ),
    ]
)
