import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// Track 3's agent tools: doc link-layers, doc rasterize, doc define-shape / custom shapes,
/// doc warp split, doc puppet-warp.
@Suite struct DocTrack3ToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    func layer(_ url: URL, _ name: String) throws -> DocLayer {
        try #require(try read(url).allLayers.first { $0.name == name })
    }

    func shapes(_ url: URL) async throws {
        _ = try await cli(["doc", "new", url.path, "--width", "200", "--height", "120", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "rect:10,10,40,30", "--fill", "#ff0000", "--name", "A"])
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "ellipse:80,20,40,40", "--fill", "#00ff00", "--name", "B"])
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "rect:150,60,30,30", "--fill", "#0000ff", "--name", "C"])
    }

    @Test func linkLayers() async throws {
        let url = Sandbox.dir().appendingPathComponent("links.photon")
        try await shapes(url)
        var r = try await cli(["doc", "link-layers", url.path, "A", "B"])
        #expect(r["links"]?.array?.count == 1)
        #expect(try layer(url, "A").link == layer(url, "B").link && layer(url, "A").link != nil)
        r = try await cli(["doc", "link-layers", url.path, "A", "--select"])
        #expect(r["selected"]?.array?.count == 2)
        // flipping A turns B with it
        let bx = try #require(try layer(url, "B").content.transform?.x)
        _ = try await cli(["doc", "transform", url.path, "A", "flip-h"])
        #expect(try layer(url, "B").content.transform?.x != bx)
        _ = try await cli(["doc", "link-layers", url.path, "B", "--disable"])
        #expect(try layer(url, "B").linkDisabled)
        r = try await Sandbox.call("photon_doc_link_layers", ["doc": .string(url.path), "layers": ["A", "B"], "unlink": true])
        #expect(r["links"]?.array?.isEmpty == true)
        await #expect(throws: AgentError.self) { try await cli(["doc", "link-layers", url.path, "A"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "link-layers", url.path, "C", "--disable"]) }
    }

    @Test func rasterize() async throws {
        let url = Sandbox.dir().appendingPathComponent("raster.photon")
        try await shapes(url)
        _ = try await cli(["doc", "style", url.path, "A", "add", "stroke", "size=4", "color=#000000"])
        var r = try await cli(["doc", "rasterize", url.path, "A", "--style"])
        #expect(r["kind"] == "layer-style")
        var a = try layer(url, "A")
        #expect(a.styles.isEmpty)
        if case .paint = a.content {} else { Issue.record("A isn't pixels") }
        r = try await Sandbox.call("photon_doc_rasterize", ["doc": .string(url.path), "layer": "B"])
        if case .paint = try layer(url, "B").content {} else { Issue.record("B isn't pixels") }
        r = try await cli(["doc", "rasterize", url.path, "all-layers"])
        #expect((r["rasterized"]?.array?.count ?? 0) >= 1)
        await #expect(throws: AgentError.self) { try await cli(["doc", "rasterize", url.path, "A", "--style"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "rasterize", url.path, "A", "wobble"]) }
        a = try layer(url, "A")
        #expect(a.name == "A")
    }
}

extension DocTrack3ToolsTests {
    @Test func customShapesAndTriangle() async throws {
        let url = Sandbox.dir().appendingPathComponent("shapes.photon")
        try await shapes(url)
        var r = try await cli(["doc", "shapes"])
        #expect((r["shapes"]?.array?.count ?? 0) >= 20)
        _ = try await cli(["doc", "custom-shape", url.path, "heart", "10,10,60,40", "--fill", "#ff0000"])
        let heart = try layer(url, "Heart")
        guard case .shape(let s) = heart.content else { Issue.record("not a shape"); return }
        #expect(s.live == nil && abs(s.path.bounds.width - 60) < 0.5 && abs(s.path.bounds.height - 40) < 0.5)
        // define from a layer, then draw it
        r = try await cli(["doc", "define-shape", url.path, "B", "Blob"])
        #expect(r["defined"]?["name"] == "Blob")
        _ = try await Sandbox.call("photon_doc_custom_shape", ["doc": .string(url.path), "shape": "Blob", "box": "100,10,80,40",
                                                              "keep_proportions": true, "name": "Mine"])
        guard case .shape(let m) = try layer(url, "Mine").content else { Issue.record("Mine"); return }
        #expect(abs(m.path.bounds.width - 40) < 0.5 && abs(m.path.bounds.height - 40) < 0.5)
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "triangle:20,60,60,40", "--radius", "4", "--name", "Tri"])
        guard case .shape(let t) = try layer(url, "Tri").content else { Issue.record("Tri"); return }
        #expect(t.live == .triangle(width: 60, height: 40, cornerRadius: 4))
        await #expect(throws: AgentError.self) { try await cli(["doc", "custom-shape", url.path, "nope", "0,0,10,10"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "define-shape", url.path, "work-path"]) }
    }
}
