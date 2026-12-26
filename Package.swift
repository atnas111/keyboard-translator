// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KeyboardTranslator",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LayoutCore", targets: ["LayoutCore"])
    ],
    targets: [
        .target(name: "LayoutCore"),
        .testTarget(name: "LayoutCoreTests", dependencies: ["LayoutCore"])
    ]
)
