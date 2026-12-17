import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc blend-modes`, and the new modes through doc set / add-layer / styles / smart filters.
@Suite struct DocBlendToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func listsTheModesInPhotoshopsGroups() async throws {
        let r = try await cli(["doc", "blend-modes"])
        #expect(r["count"]?.number == 27)
        guard case .array(let groups)? = r["groups"] else { Issue.record("no groups"); return }
        #expect(groups.count == 6)
        guard case .array(let first) = groups[0], case .array(let fourth) = groups[3] else { Issue.record("shape"); return }
        #expect(first.map { $0["name"]?.string } == ["normal", "dissolve"])
        #expect(first[1]["key"]?.string == "⇧⌥I" && first[1]["psd"]?.string == "diss")
        #expect(fourth.map { $0["name"]?.string } == ["overlay", "softLight", "hardLight", "vividLight", "linearLight", "pinLight", "hardMix"])
        #expect(fourth.last?["key"]?.string == "⇧⌥L")
        let mcp = try await Sandbox.call("photon_doc_blend_modes", [:])
        #expect(mcp["count"]?.number == 27)
    }

    @Test func setsTheNewModesByNameOrLabel() async throws {
        let dir = Sandbox.dir()
        let doc = dir.appendingPathComponent("b.photon")
        _ = try await cli(["doc", "new", doc.path, "--width", "40", "--height", "30"])
        _ = try await cli(["doc", "add-layer", doc.path, "--fill", "#808080", "--name", "Grey", "--blend", "Hard Mix"])
        _ = try await cli(["doc", "add-layer", doc.path, "--fill", "#ff0000", "--name", "Red"])
        _ = try await cli(["doc", "set", doc.path, "Red", "blend=Linear Dodge (Add)"])
        var d = try DocumentPackage(directory: doc).read()
        #expect(d.layers.first { $0.name == "Grey" }?.blend == .hardMix)
        #expect(d.layers.first { $0.name == "Red" }?.blend == .linearDodge)
        _ = try await cli(["doc", "set", doc.path, "Red", "blend=dissolve"])
        d = try DocumentPackage(directory: doc).read()
        #expect(d.layers.first { $0.name == "Red" }?.blend == .dissolve)
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "set", doc.path, "Red", "blend=sparkle"]) }
        // layer styles and smart filters take them too
        #expect(try LayerStyleParams.blend("vivid-light") == .vividLight)
    }
}
