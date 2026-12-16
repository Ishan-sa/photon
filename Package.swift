// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Photon",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Photon", targets: ["Photon"]),
        .executable(name: "photon-cli", targets: ["photon-cli"]),
    ],
    targets: [
        .target(name: "PhotonCore"),
        .executableTarget(name: "Photon", dependencies: ["PhotonCore"]),
        .executableTarget(name: "photon-cli", dependencies: ["PhotonCore"]),
        .testTarget(name: "PhotonCoreTests", dependencies: ["PhotonCore"]),
    ],
    swiftLanguageModes: [.v5]
)
