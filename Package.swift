// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Cairn",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6")
    ],
    targets: [
        .executableTarget(name: "Cairn", dependencies: ["SwiftTerm"], resources: [.process("Localization")]),
        .testTarget(name: "CairnTests", dependencies: ["Cairn"])
    ]
)
