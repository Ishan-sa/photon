import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc add-layer --pattern`, `doc patterns`, `doc place-linked`, `doc relink`, `doc embed`,
/// `doc smart-object` and `doc linked`.
@Suite(.serialized) struct DocPatternToolsTests {
    init() {
        _ = Sandbox.ready
        // never the user's library
        PatternLibrary.shared = PatternLibrary(folder: Sandbox.dir().appendingPathComponent("Patterns"))
    }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    @Test func patternLayersFromBuiltInsLibraryAndFiles() async throws {
        let dir = Sandbox.dir()
        let url = dir.appendingPathComponent("p.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "120", "--height", "80", "--replace"])
        var r = try await cli(["doc", "add-layer", url.path, "--pattern", "checker", "--scale", "50", "--angle", "30"])
        var l = try #require(try read(url).allLayers.last)
        guard case .fill(let f) = l.content, case .pattern(let p) = f.kind else { Issue.record("not a pattern fill: \(l.content)"); return }
        #expect(p.patternID == BuiltInPattern.checker.id && p.scale == 50 && p.angle == 30 && l.name == "Pattern Fill 1")
        #expect(r["layer"]?["pattern"]?["scale"] == 50)

        // define one in the (sandboxed) library from a photo's corner, then use it by name
        let photo = Sandbox.photo(dir, "tile.png", w: 40, h: 30)
        r = try await cli(["doc", "patterns", photo.path, "--name", "Corner", "--rect", "0,0,16,12"])
        #expect(r["defined"]?["width"] == 16 && r["defined"]?["height"] == 12)
        #expect(r["patterns"]?.array?.contains { $0["name"] == "Corner" } == true)
        _ = try await cli(["doc", "add-layer", url.path, "--pattern", "Corner"])
        l = try #require(try read(url).allLayers.last)
        guard case .fill(let f2) = l.content, case .pattern(let p2) = f2.kind else { Issue.record("kind"); return }
        let asset = try #require(p2.assetID)
        #expect(FileManager.default.fileExists(atPath: DocumentPackage(directory: url).assetURL(asset).path))

        // an image file tiles without going into the library
        _ = try await cli(["doc", "add-layer", url.path, "--pattern", photo.path, "--scale", "200"])
        #expect(PatternLibrary.shared.entries.count == 1)
        let png = dir.appendingPathComponent("out.png")
        _ = try await cli(["doc", "render", url.path, "--out", png.path, "--format", "png"])
        #expect(FileManager.default.fileExists(atPath: png.path))

        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--pattern", "nope-pattern"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--fill", "#ff0000", "--scale", "50"]) }
    }

    @Test func placeLinkedRelinkEmbedAndSmartObject() async throws {
        let dir = Sandbox.dir()
        let url = dir.appendingPathComponent("l.photon")
        let a = Sandbox.photo(dir, "a.png", w: 60, h: 40, tint: (100, 0, 0))
        let b = Sandbox.photo(dir, "b.png", w: 30, h: 20, tint: (0, 0, 100))
        _ = try await cli(["doc", "new", url.path, "--width", "120", "--height", "80", "--replace"])

        var r = try await cli(["doc", "place-linked", url.path, a.path, "--name", "Linked A"])
        #expect(r["layer"]?["linked"]?.string == a.path)
        var doc = try read(url)
        guard case .image(let i)? = doc.allLayers.last?.content else { Issue.record("no image layer"); return }
        #expect(i.linkedPath == a.path && i.pixelWidth == 60)
        #expect(!FileManager.default.fileExists(atPath: DocumentPackage(directory: url).assetURL("a.png").path))

        r = try await cli(["doc", "linked", url.path])
        #expect(r["smartObjects"]?.array?.first?["state"] == "linked")

        r = try await cli(["doc", "relink", url.path, "Linked A", b.path])
        doc = try read(url)
        guard case .image(let j)? = doc.allLayers.last?.content else { return }
        #expect(j.linkedPath == b.path && j.pixelWidth == 30)

        try FileManager.default.removeItem(at: a)
        r = try await cli(["doc", "embed", url.path, "Linked A"])
        doc = try read(url)
        guard case .image(let e)? = doc.allLayers.last?.content else { return }
        #expect(e.linkedPath == nil)
        await #expect(throws: AgentError.self) { try await cli(["doc", "embed", url.path, "Linked A"]) }

        // Convert to Smart Object: the background and the image into one nested document
        _ = try await cli(["doc", "add-layer", url.path, "--text", "Hi", "--size", "20"])
        r = try await cli(["doc", "smart-object", url.path, "Linked A", "Hi"])
        doc = try read(url)
        #expect(doc.layers.count == 2)
        guard case .image(let so)? = doc.layers.last?.content else { Issue.record("no smart object"); return }
        #expect(LinkedAssets.holdsDocument(so))
        #expect(r["layer"]?["smartObject"] == "document")
        let inner = try DocumentPackage(directory: DocumentPackage(directory: url).assetURL(so.assetID)).read()
        #expect(inner.layers.map(\.name) == ["Linked A", "Hi"])

        // a linked document that changes updates with doc linked --update
        let other = dir.appendingPathComponent("other.photon")
        _ = try await cli(["doc", "new", other.path, "--width", "50", "--height", "50", "--replace"])
        _ = try await cli(["doc", "place-linked", url.path, other.path])
        _ = try await cli(["doc", "add-layer", other.path, "--fill", "#00ff00"])
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)],
                                              ofItemAtPath: other.appendingPathComponent("document.json").path)
        r = try await cli(["doc", "linked", url.path])
        #expect(r["smartObjects"]?.array?.contains { $0["state"] == "modified" } == true)
        r = try await cli(["doc", "linked", url.path, "--update"])
        #expect(r["updated"]?.array?.count == 1)
        #expect(r["smartObjects"]?.array?.allSatisfy { $0["state"] != "modified" } == true)
    }
}
