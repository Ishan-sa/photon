// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "InfocusStudio",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "InfocusStudio", targets: ["InfocusStudio"]),
        .executable(name: "studio-cli", targets: ["studio-cli"]),
    ],
    targets: [
        .target(name: "StudioCore"),
        .executableTarget(name: "InfocusStudio", dependencies: ["StudioCore"]),
        .executableTarget(name: "studio-cli", dependencies: ["StudioCore"]),
        .testTarget(name: "StudioCoreTests", dependencies: ["StudioCore"]),
    ],
    swiftLanguageModes: [.v5]
)
