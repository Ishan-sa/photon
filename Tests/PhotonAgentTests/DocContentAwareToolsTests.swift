import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc content-aware-fill`.
@Suite struct DocContentAwareToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    /// The composite's 8-bit red at (x, y).
    func red(_ url: URL, _ x: Int, _ y: Int) throws -> Int {
        let p = DocumentPackage(directory: url)
        let d = try p.read()
        let r = DocumentRenderer(package: p)
        let cg = try #require(r.cgImage(r.render(d, scale: 1), colorSpace: .sRGB))
        let data = try #require(cg.dataProvider?.data as Data?)
        return Int(data[y * cg.bytesPerRow + x * 4])
    }

    @Test func fillsTheSelectionFromItsSurroundings() async throws {
        let dir = Sandbox.dir()
        // a vertical gradient (80…200) with a dark square (30) at 36…60 × 22…42
        let photo = Sandbox.photo(dir, "a.png")
        let url = dir.appendingPathComponent("fill.photon")
        _ = try await cli(["doc", "new", url.path, "--from", photo.path, "--replace"])
        #expect(try red(url, 48, 32) < 50)
        let corner = try red(url, 5, 5)

        let r = try await cli(["doc", "content-aware-fill", url.path, "--rect", "33,19,30,26"])
        #expect(r["filled"] == true && r["output"] == "newLayer")
        let d = try DocumentPackage(directory: url).read()
        #expect(d.layers.count == 2 && d.layers[1].mask != nil, "a new layer, masked by the selection")
        // the square is gone: the gradient's value for that row instead (80 + 32 × 120 / 64 = 140)
        let v = try red(url, 48, 32)
        #expect(abs(v - 140) < 20, "filled with \(v)")
        #expect(try red(url, 5, 5) == corner, "outside the selection nothing changes")

        // the MCP tool, with the workspace's other settings
        let r2 = try await Sandbox.call("photon_doc_content_aware_fill", ["doc": .string(url.path), "ellipse": "40,25,16,12",
                                                                          "sampling": "rectangular", "color": "high", "rotation": "low",
                                                                          "mirror": true, "output": "duplicateLayer"])
        #expect(r2["output"] == "duplicateLayer")
        #expect(try DocumentPackage(directory: url).read().layers.count == 3)

        await #expect(throws: AgentError.self) { try await cli(["doc", "content-aware-fill", url.path]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "content-aware-fill", url.path, "--rect", "1,1,5,5", "--rotation", "sideways"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "content-aware-fill", url.path, "--polygon", "1,1,5,5"]) }
    }
}
