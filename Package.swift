// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "peelgood",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "peelgood", targets: ["peelgood"]),
        .library(name: "LabelKit", targets: ["LabelKit"]),
        .library(name: "PeelGoodCore", targets: ["PeelGoodCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Fermium/fermium-kit", .upToNextMinor(from: "0.4.3")),
        .package(url: "https://github.com/Fermium/fermium-api", .upToNextMinor(from: "0.1.0")),
    ],
    targets: [
        .systemLibrary(name: "CCups", path: "Sources/CCups"),
        .target(name: "LabelKit", dependencies: ["CCups"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "PeelGoodShared"),
        .target(name: "PeelGoodCore", dependencies: ["LabelKit", "PeelGoodShared"]),
        .target(name: "PeelGoodRemote", dependencies: ["PeelGoodShared"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "PeelGoodCLI", dependencies: ["LabelKit", "PeelGoodCore", "PeelGoodShared"]),
        .executableTarget(name: "peelgood", dependencies: ["LabelKit", "PeelGoodCLI", "PeelGoodCore", "PeelGoodShared"]),
        .executableTarget(name: "make-fixtures"),
        .executableTarget(name: "PeelGoodApp", dependencies: [
            "LabelKit",
            "PeelGoodCLI",
            "PeelGoodCore",
            "PeelGoodRemote",
            "PeelGoodShared",
            .product(name: "FermiumAPI", package: "fermium-api"),
            .product(name: "FermiumCore", package: "fermium-kit"),
            .product(name: "FermiumUI", package: "fermium-kit"),
            .product(name: "FermiumUpdates", package: "fermium-kit"),
        ]),
        .executableTarget(name: "peel-good-mcp", dependencies: ["PeelGoodShared"]),
        .testTarget(name: "LabelKitTests", dependencies: ["LabelKit", "CCups"], exclude: ["Oracle"]),
        .testTarget(name: "PeelGoodCoreTests", dependencies: ["PeelGoodCore", "LabelKit", "PeelGoodShared"], exclude: ["Fixtures"]),
        .target(name: "RemoteTestSupport", dependencies: ["PeelGoodRemote"], path: "Tests/RemoteTestSupport"),
        .testTarget(name: "PeelGoodRemoteTests", dependencies: ["PeelGoodRemote", "RemoteTestSupport"]),
        .testTarget(name: "PeelGoodCLITests", dependencies: ["PeelGoodCLI", "LabelKit", "PeelGoodCore"]),
        .testTarget(name: "CopyTests", dependencies: [.product(name: "FermiumTesting", package: "fermium-kit")]),
        .testTarget(name: "PeelGoodAppTests", dependencies: ["CCups", "PeelGoodApp", "PeelGoodCore", "PeelGoodRemote", "RemoteTestSupport", "LabelKit", .product(name: "FermiumAPI", package: "fermium-api")]),
    ],
    swiftLanguageModes: [.v5]
)
