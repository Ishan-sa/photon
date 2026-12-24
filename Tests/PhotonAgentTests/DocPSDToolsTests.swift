import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc export-psd` / `doc import-psd` and their MCP tools.
@Suite struct DocPSDToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func exportThenImportFromTheCommandLine() async throws {
        let dir = Sandbox.dir()
        let doc = dir.appendingPathComponent("poster.photon")
        _ = try await cli(["doc", "new", doc.path, "--width", "120", "--height", "80"])
        _ = try await cli(["doc", "add-layer", doc.path, "--image", Sandbox.photo(dir).path, "--name", "Photo"])
        _ = try await cli(["doc", "add-layer", doc.path, "--adjustment", "levels", "--params", #"{"rgb": {"gamma": 1.5}}"#])
        _ = try await cli(["doc", "add-layer", doc.path, "--group", "--name", "Things"])
        _ = try await cli(["doc", "add-layer", doc.path, "--shape", "ellipse:10,10,40,30", "--fill", "#ff0000", "--in-group", "Things"])
        _ = try await cli(["doc", "set", doc.path, "Photo", "blend=multiply", "opacity=50%"])

        // default: beside the document
        let r = try await cli(["doc", "export-psd", doc.path])
        let psd = try #require(r["path"]?.string)
        #expect(psd == dir.appendingPathComponent("poster.psd").path)
        #expect(r["layers"]?.number == 5)   // group counts once
        let src = try #require(CGImageSourceCreateWithURL(URL(fileURLWithPath: psd) as CFURL, nil))
        #expect(CGImageSourceCreateImageAtIndex(src, 0, nil)?.width == 120)
        // a second export doesn't overwrite
        let r2 = try await cli(["doc", "export-psd", doc.path])
        #expect(r2["path"]?.string == dir.appendingPathComponent("poster-2.psd").path)
        await #expect(throws: AgentError.self) { _ = try await cli(["doc", "export-psd", doc.path, "--out", psd]) }

        let back = dir.appendingPathComponent("back.photon")
        let i = try await cli(["doc", "import-psd", psd, "--out", back.path])
        #expect(i["warnings"] == nil)
        let d = try DocumentPackage(directory: back).read()
        #expect(d.layers.map(\.name) == ["Background", "Photo", "Levels 1", "Things"])
        #expect(d.layers[1].blend == .multiply && abs(d.layers[1].opacity - 0.5) < 0.01)
        guard case .adjustment(.levels(let lv)) = d.layers[2].content else { Issue.record("levels"); return }
        #expect(abs(lv.rgb.gamma - 1.5) < 0.001)
        #expect(d.layers[3].children.count == 1)
        #expect(FileManager.default.fileExists(atPath: back.appendingPathComponent("preview.jpg").path))
    }

    @Test func aPSBGoesOutAndComesIn() async throws {
        let dir = Sandbox.dir()
        let doc = dir.appendingPathComponent("wall.photon")
        _ = try await cli(["doc", "new", doc.path, "--width", "60", "--height", "40"])
        _ = try await cli(["doc", "add-layer", doc.path, "--shape", "ellipse:10,10,30,20", "--fill", "#ff0000", "--name", "Dot"])
        let out = dir.appendingPathComponent("wall.psb")
        let r = try await cli(["doc", "export-psd", doc.path, "--out", out.path])
        #expect(r["path"]?.string == out.path)
        let bytes = try Data(contentsOf: out)
        #expect(bytes[5] == 2 && r["bytes"]?.number == Double(bytes.count))
        let i = try await cli(["doc", "import-psd", out.path, "--out", dir.appendingPathComponent("back.photon").path])
        #expect(i["warnings"] == nil)
        #expect(try DocumentPackage(directory: dir.appendingPathComponent("back.photon")).read().layers.map(\.name) == ["Background", "Dot"])
    }

    @Test func importDefaultsBesideThePSDAndMCPWorks() async throws {
        let dir = Sandbox.dir()
        let doc = dir.appendingPathComponent("a.photon")
        _ = try await cli(["doc", "new", doc.path, "--width", "40", "--height", "30", "--background", "transparent"])
        let out = dir.appendingPathComponent("x.psd")
        _ = try await Sandbox.call("photon_doc_export_psd", ["doc": .string(doc.path), "out": .string(out.path)])
        let r = try await Sandbox.call("photon_doc_import_psd", ["psd": .string(out.path)])
        #expect(r["doc"]?.string == dir.appendingPathComponent("x.photon").path)
        #expect(DocumentPackage.isDocument(dir.appendingPathComponent("x.photon")))
        // taken: needs replace
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("photon_doc_import_psd", ["psd": .string(out.path), "out": .string(dir.appendingPathComponent("x.photon").path)]) }
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("photon_doc_import_psd", ["psd": .string(doc.appendingPathComponent("document.json").path)]) }
    }
}
