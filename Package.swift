// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Cairn",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Cairn", resources: [.process("Localization")]),
        .testTarget(name: "CairnTests", dependencies: ["Cairn"])
    ]
)
