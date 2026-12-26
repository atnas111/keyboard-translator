// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KeyboardTranslator",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LayoutCore", targets: ["LayoutCore"]),
        .executable(name: "KeyboardTranslator", targets: ["KeyboardTranslator"])
    ],
    targets: [
        .target(name: "LayoutCore", resources: [.process("Resources")]),
        .executableTarget(name: "KeyboardTranslator", dependencies: ["LayoutCore"]),
        .testTarget(name: "LayoutCoreTests", dependencies: ["LayoutCore"]),
        .testTarget(name: "KeyboardTranslatorTests", dependencies: ["KeyboardTranslator", "LayoutCore"])
    ]
)
