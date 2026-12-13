// swift-tools-version: 6.0
// Writes BrotherGoldenPTouchKit.swift: PTouchKit's bytes for the PT-P710BT, which ptouch encodes against Brother's
// manual (it sends ESC i A). A test oracle only. Build and run it outside the repo:
//   cp -R Tests/LabelKitTests/Oracle/ptouchkit /tmp/ptk && cd /tmp/ptk && swift run -c release > BrotherGoldenPTouchKit.swift
import PackageDescription

let package = Package(
    name: "ptouchkit-golden",
    platforms: [.macOS(.v15)],
    dependencies: [.package(url: "https://github.com/realtomkwok/ptouch-swift", revision: "752c0fda334a2c5cf9717dd789738ea42600c002")],
    targets: [.executableTarget(name: "ptouchkit-golden", dependencies: [.product(name: "PTouchKit", package: "ptouch-swift")])]
)
