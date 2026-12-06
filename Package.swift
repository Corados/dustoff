// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dustoff",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Dustoff", resources: [.copy("ProviderIcons")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "DustoffTests", dependencies: ["Dustoff"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
