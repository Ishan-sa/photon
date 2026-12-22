import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc comp`: Photoshop's layer comps from the command line and MCP.
@Suite struct DocLayerCompToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func fromMakingToExporting() async throws {
        let dir = Sandbox.dir(), p = DocumentPackage(directory: dir.appendingPathComponent("look.photon"))
        try p.ensureFolders()
        let red = DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Red")
        try p.write(PhotonDocument(canvas: DocCanvas(width: 60, height: 40), layers: [DocLayer(.fill(FillContent(.solid(.white))), name: "White"), red]), preview: nil)
        let doc = p.directory.path
        func change(_ f: (inout DocLayer) -> Void) throws { var d = try p.read(); d.update(red.id, f); try p.write(d, preview: nil) }

        var r = try await cli(["doc", "comp", "add", doc, "--name", "A", "--comment", "first"])
        #expect(r["comp"]?["name"] == "A" && r["comp"]?["shown"] == true && r["comp"]?["parts"]?.array?.count == 3)
        try change { $0.visible = false; $0.opacity = 0.5 }
        r = try await cli(["doc", "comp", "add", doc, "--parts", "visibility"])
        #expect(r["comp"]?["name"] == "Layer Comp 1" && r["comp"]?["parts"]?.array?.count == 1)
        await #expect(throws: AgentError.self) { try await cli(["doc", "comp", "restore", doc]) }
        _ = try await cli(["doc", "comp", "apply", doc, "A"])
        #expect(try p.read().layer(red.id)?.visible == true && p.read().layer(red.id)?.opacity == 1)
        r = try await cli(["doc", "comp", "next", doc])
        #expect(r["comp"]?["name"] == "Layer Comp 1")
        #expect(try p.read().layer(red.id)?.visible == false && p.read().layer(red.id)?.opacity == 1)

        try change { $0.opacity = 0.25; $0.visible = true }
        _ = try await cli(["doc", "comp", "update", doc, "#2"])
        _ = try await cli(["doc", "comp", "set", doc, "#2", "--name", "B", "--parts", "visibility,appearance"])
        _ = try await cli(["doc", "comp", "apply", doc, "A"])
        r = try await cli(["doc", "comp", "apply", doc, "B"])
        #expect(try p.read().layer(red.id)?.opacity == 0.25)
        try change { $0.opacity = 0.75 }
        _ = try await cli(["doc", "comp", "apply", doc, "A"])
        _ = try await cli(["doc", "comp", "restore", doc])
        #expect(try p.read().layer(red.id)?.opacity == 0.75)

        _ = try await cli(["doc", "comp", "duplicate", doc, "B"])
        r = try await cli(["doc", "comp", "move", doc, "B copy", "--to", "1"])
        #expect(r["comps"]?.array?.compactMap { $0["name"]?.string } == ["B copy", "A", "B"])
        r = try await cli(["doc", "comp", "delete", doc, "B copy"])
        #expect(r["comps"]?.array?.count == 2)

        let out = dir.appendingPathComponent("out").path
        r = try await cli(["doc", "comp", "export", doc, "--folder", out])
        #expect(r["files"]?.array?.compactMap { $0.string.map { URL(fileURLWithPath: $0).lastPathComponent } } == ["look_0000_A.jpg", "look_0001_B.jpg"])
        r = try await cli(["doc", "comp", "export", doc, "B", "--folder", out + "/b.pdf", "--format", "pdf"])
        #expect(r["files"]?.array?.first?.string?.hasSuffix("/out/b.pdf") == true && FileManager.default.fileExists(atPath: out + "/b.pdf"))
        for bad in [["apply", doc, "nope"], ["apply", doc], ["delete", doc], ["set", doc, "A"], ["set", doc, "A", "--name", " "], ["move", doc, "A", "--to", "9"],
                    ["export", doc, "--folder", out, "--format", "gif"], ["add", doc, "--parts", "colour"], ["apply", doc, "#0"]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "comp"] + bad) }
        }
    }
}
