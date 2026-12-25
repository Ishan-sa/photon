import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc photomerge`: File ▸ Automate ▸ Photomerge from the command line and MCP.
@Suite struct DocPhotomergeToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func photomergeOptionsAndReplace() async throws {
        let dir = Sandbox.dir(), files = try DocAutoAlignToolsTests.shots(dir.appendingPathComponent("shots"))
        let doc = dir.appendingPathComponent("pano.photon").path
        var r = try await cli(["doc", "photomerge", doc] + files + ["--layout", "reposition", "--fill"])
        #expect(r["projection"] == "reposition" && r["canvas"]?["width"] == 680 && r["canvas"]?["height"] == 332)
        #expect(r["layers"]?.array?.count == 4)
        r = try await cli(["doc", "photomerge", doc] + files + ["--layout", "collage", "--no-blend", "--replace"])
        #expect(r["layers"]?.array?.count == 3)
        #expect(try DocumentPackage(directory: URL(fileURLWithPath: doc)).read().layers.allSatisfy { $0.mask == nil })
        await #expect(throws: AgentError.self) { try await cli(["doc", "photomerge", dir.appendingPathComponent("x").path, files[0]]) }
    }
}
