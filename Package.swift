// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Photon",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Photon", targets: ["Photon"]),
        .executable(name: "photon-cli", targets: ["photon-cli"]),
        .executable(name: "photon-mcp", targets: ["photon-mcp"]),
        .executable(name: "photon-droplet", targets: ["photon-droplet"]),
    ],
    targets: [
        .target(name: "PhotonCore"),
        // Photon's operations for agents: shared by photon-cli and the MCP server
        .target(name: "PhotonAgent", dependencies: ["PhotonCore"]),
        .executableTarget(name: "Photon", dependencies: ["PhotonCore"]),
        .executableTarget(name: "photon-cli", dependencies: ["PhotonCore", "PhotonAgent"]),
        .executableTarget(name: "photon-mcp", dependencies: ["PhotonAgent", "PhotonCore"]),
        // the program inside the droplets that File ▸ Automate ▸ Create Droplet makes
        .executableTarget(name: "photon-droplet"),
        .testTarget(name: "PhotonCoreTests", dependencies: ["PhotonCore"]),
        .testTarget(name: "PhotonAgentTests", dependencies: ["PhotonAgent", "PhotonCore"]),
    ],
    swiftLanguageModes: [.v5]
)
