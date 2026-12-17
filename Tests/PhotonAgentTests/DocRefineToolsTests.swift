import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc refine-mask` / photon_doc_refine_mask: Select and Mask's refinement on a layer mask.
@Suite struct DocRefineToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func layer(_ url: URL, _ name: String) throws -> DocLayer {
        try #require(try DocumentPackage(directory: url).read().allLayers.first { $0.name == name })
    }

    /// The layer's mask on the canvas, full size.
    func maskMatte(_ url: URL, _ name: String) throws -> SelectionMatte {
        let p = DocumentPackage(directory: url)
        let d = try p.read()
        let l = try #require(d.allLayers.first { $0.name == name })
        return try #require(RefineEdgeDocument.matte(maskOf: l.id, in: d, renderer: DocumentRenderer(package: p), width: d.canvas.width, height: d.canvas.height))
    }

    @Test func parsesKeysFlagsAndAliases() throws {
        let (t, a) = try CLI.parse(["doc", "refine-mask", "a.photon", "#1", "radius=10", "smooth=2", "feather=1", "contrast=0", "shift=-20", "--smart"])
        #expect(t.name == "photon_doc_refine_mask")
        let s = try DocRefineTools.settings(Arguments(a))
        #expect(s.radius == 10 && s.smooth == 2 && s.feather == 1 && s.contrast == 0 && s.shiftEdge == -20 && s.smartRadius)
        let (_, b) = try CLI.parse(["doc", "refine-mask", "a.photon", "#1", "radius=500px,contrast=40%", "--shift-edge", "30"])
        let s2 = try DocRefineTools.settings(Arguments(b))
        #expect(s2.radius == 250 && s2.contrast == 40 && s2.shiftEdge == 30 && !s2.smartRadius)
        #expect(throws: AgentError.self) { try DocRefineTools.settings(Arguments(try CLI.parse(["doc", "refine-mask", "a", "b", "wobble=3"]).1)) }
        #expect(throws: AgentError.self) { try DocRefineTools.settings(Arguments(try CLI.parse(["doc", "refine-mask", "a", "b", "radius=big"]).1)) }
    }

    @Test func refinesALayerMaskOntoThePicturesEdge() async throws {
        let dir = Sandbox.dir()
        // a dark square at x 37…59, y 22…42 on a grey gradient
        let photo = Sandbox.photo(dir, "p.png", w: 96, h: 64)
        let url = dir.appendingPathComponent("refine.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "96", "--height", "64"])
        _ = try await cli(["doc", "add-layer", url.path, "--image", photo.path])
        let name = try #require(try DocumentPackage(directory: url).read().layers.last?.name)
        // a mask that's a little off: 34…55 across, 20…43 down
        _ = try await cli(["doc", "mask", url.path, name, "selection:rect:34,20,22,24"])
        let before = try maskMatte(url, name)
        #expect(before[35, 32] > 0.9 && before[58, 32] < 0.1)

        let r = try await cli(["doc", "refine-mask", url.path, name, "radius=6"])
        #expect(r["refined"] == true)
        #expect(r["settings"]?["radius"] == 6)
        let l = try layer(url, name)
        let m = try #require(l.mask)
        guard case .raster? = m.mask.items.first?.shape else { Issue.record("not frozen: \(m.mask.items)"); return }
        #expect(m.feather == 0 && m.enabled)
        let after = try maskMatte(url, name)
        #expect(after[35, 32] < 0.2, "outside the square: \(after[35, 32])")
        #expect(after[58, 32] > 0.8, "inside the square: \(after[58, 32])")
        #expect(after[48, 32] > 0.95 && after[5, 5] < 0.05)

        // MCP: contrast and shift on the result
        _ = try await Sandbox.call("photon_doc_refine_mask", ["doc": .string(url.path), "layer": .string(name), "shift": 100, "contrast": 100])
        let shifted = try maskMatte(url, name)
        #expect(shifted[61, 32] > 0.5)        // moved out by about 3 px

        // a layer without a mask
        _ = try await cli(["doc", "add-layer", url.path, "--paint"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "refine-mask", url.path, "#1", "radius=4"]) }
    }
}
