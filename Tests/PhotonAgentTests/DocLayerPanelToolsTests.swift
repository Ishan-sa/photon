import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// The Layers-panel gestures that are document operations: ⌘-click New Layer (add-layer --below)
/// and ⌥-drag a row (duplicate with a place).
@Suite struct DocLayerPanelToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func newDoc() async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("t.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "200", "--height", "100", "--background", "transparent"])
        let pkg = DocumentPackage(directory: url)
        var doc = try pkg.read()
        doc.layers = []
        try pkg.write(doc)
        for c in ["#111111", "#222222", "#333333"] { _ = try await cli(["doc", "add-layer", url.path, "--fill", c]) }
        return url
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }
    func names(_ url: URL) throws -> [String] { DocOperations.rows(try read(url)).map(\.layer.name) }

    @Test func addLayerBelow() async throws {
        let url = try await newDoc()
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--below", "Color Fill 2"])
        #expect(try names(url) == ["Color Fill 3", "Color Fill 2", "Layer 1", "Color Fill 1"])
        // under a clipped layer it joins the clipping mask
        _ = try await cli(["doc", "set", url.path, "Color Fill 3", "clipped=true"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "Inside", "--below", "Color Fill 3"])
        let doc = try read(url)
        #expect(doc.allLayers.first { $0.name == "Inside" }?.clipped == true)
        await #expect(throws: AgentError.self) {
            try await cli(["doc", "add-layer", url.path, "--paint", "--below", "#1", "--above", "#2"])
        }
    }

    @Test func duplicateToAPlace() async throws {
        let url = try await newDoc()
        _ = try await cli(["doc", "duplicate-layer", url.path, "Color Fill 3", "--below", "Color Fill 1"])
        #expect(try names(url) == ["Color Fill 3", "Color Fill 2", "Color Fill 1", "Color Fill 3 copy"])
        _ = try await cli(["doc", "group", url.path, "Color Fill 2", "--name", "G"])
        let r = try await Sandbox.call("photon_doc_arrange", ["doc": .string(url.path), "action": "duplicate", "layers": ["Color Fill 1"],
                                                              "into": "G", "bottom": true])
        #expect(r["duplicated"]?.array?.count == 1)
        #expect(try names(url) == ["Color Fill 3", "G", "Color Fill 2", "Color Fill 1 copy", "Color Fill 1", "Color Fill 3 copy"])
        // just above itself is a plain copy; into itself is refused
        _ = try await cli(["doc", "duplicate-layer", url.path, "Color Fill 2", "--above", "Color Fill 2"])
        #expect(try names(url).prefix(4) == ["Color Fill 3", "G", "Color Fill 2 copy", "Color Fill 2"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "duplicate-layer", url.path, "G", "--into", "G"]) }
        // without a place: ⌘J, just above
        _ = try await cli(["doc", "duplicate-layer", url.path, "Color Fill 3"])
        #expect(try names(url).prefix(2) == ["Color Fill 3 copy 2", "Color Fill 3"])
    }

    /// Artboards stay at the top level: going into a group is refused, and says so.
    @Test func artboardsStayOutOfGroups() async throws {
        let url = try await newDoc()
        _ = try await cli(["doc", "group", url.path, "Color Fill 2", "--name", "G"])
        var doc = try read(url)
        ArtboardOps.add(CGRect(x: 0, y: 0, width: 50, height: 40), name: "Board", to: &doc)
        try DocumentPackage(directory: url).write(doc)
        for args: [String: JSON] in [["action": "group", "layers": ["Board", "Color Fill 1"]], ["action": "move", "layers": ["Board"], "into": "G"],
                                     ["action": "duplicate", "layers": ["Board"], "into": "G"], ["action": "duplicate", "layers": ["Color Fill 1", "Board"], "into": "G"]] {
            let all = args.merging(["doc": .string(url.path)]) { a, _ in a }
            await #expect(throws: AgentError.self) { try await Sandbox.call("photon_doc_arrange", .object(all)) }
        }
        #expect(try read(url) == doc)
    }

    /// Convert to Shape leaves a linked mask where it is on the canvas (the shape's box is smaller than the text's).
    @Test func typeToShapeKeepsTheMaskInPlace() async throws {
        let url = try await newDoc()
        var doc = try read(url)
        var run = TextRun("Photon"); run.size = 40
        var l = DocLayer(.text(TextContent(runs: [run], transform: LayerTransform(x: 100, y: 50))), name: "Type")
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0.3, width: 1, height: 0.7))))]), linked: true)
        doc.layers = [l]
        try DocumentPackage(directory: url).write(doc)
        func covered(_ d: PhotonDocument) throws -> CGRect {
            let m = try #require(DocumentRenderer(package: DocumentPackage(directory: url)).maskImage(l.id, in: d, scale: 1))
            return try #require(DocumentSelection.bounds(DocumentSelection.frozenSelection(m, into: DocumentPackage(directory: url)), canvas: d.size,
                                                         rasters: DocumentSelection.rasters(DocumentPackage(directory: url))))
        }
        let before = try covered(doc)
        _ = try await Sandbox.call("photon_doc_type", ["doc": .string(url.path), "layer": "Type", "action": "to-shape"])
        let after = try read(url)
        guard case .shape = try #require(after.layers.first).content else { Issue.record("not a shape"); return }
        let now = try covered(after)
        #expect(abs(now.minY - before.minY) < 2.5, "\(before) → \(now)")
    }
}
