import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc trap`.
@Suite struct DocTrapToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func trap() async throws {
        let dir = Sandbox.dir(), doc = dir.appendingPathComponent("t.photon").path
        _ = try await cli(["doc", "new", doc, "--width", "300", "--height", "200", "--ppi", "300"])
        _ = try await cli(["doc", "add-layer", doc, "--text", "Trap", "--size", "24", "--color", "#ffff00"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "trap", doc]) }                    // RGB
        _ = try await cli(["doc", "mode", doc, "--mode", "cmyk"])
        for bad in [["0"], ["11"], ["1", "--units", "miles"], ["5", "--units", "millimeters"]] { await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "trap", doc] + bad) } }
        let r = try await cli(["doc", "trap", doc, "0.2", "--units", "mm"])
        #expect(r["widthPixels"] == 2 && r["changedPixels"]?.number != nil && r["stack"]?.array?.count == 1)
    }
}
