import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc timeline`: a frame animation from the command line and MCP.
@Suite struct DocTimelineToolsTests {
    init() { _ = Sandbox.ready }

    private func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    private func document() throws -> (DocumentPackage, red: UUID) {
        let p = DocumentPackage(directory: Sandbox.dir().appendingPathComponent("move.photon"))
        try p.ensureFolders()
        var d = PhotonDocument(canvas: DocCanvas(width: 80, height: 40), layers: [DocLayer(.fill(FillContent(.solid(.white))), name: "White")])
        var px = [UInt8](repeating: 0, count: 80 * 40 * 4)
        for y in 10..<30 { for x in 10..<30 { px[(y * 80 + x) * 4] = 255; px[(y * 80 + x) * 4 + 3] = 255 } }
        let red = try RefineEdgeDocument.newPixelLayer(RGBABitmap(width: 80, height: 40, pixels: px), matte: SelectionMatte(width: 80, height: 40, fill: 1), asMask: false, name: "Red", above: nil, in: &d, package: p)
        try p.write(d, preview: nil)
        return (p, red)
    }

    @Test func fromTheFirstFrameToTheFile() async throws {
        let (p, red) = try document(), doc = p.directory.path
        await #expect(throws: AgentError.self) { try await cli(["doc", "timeline", "new", doc]) }
        #expect(try await cli(["doc", "timeline", "list", doc])["frames"]?.array?.isEmpty == true)
        _ = try await cli(["doc", "timeline", "create", doc])
        await #expect(throws: AgentError.self) { try await cli(["doc", "timeline", "create", doc]) }
        var r = try await cli(["doc", "timeline", "new", doc, "--delay", "0.2"])
        #expect(r["current"]?.number == 2 && r["frames"]?.array?.last?["delay"]?.number == 0.2)
        // an edit by another command goes into the current frame
        _ = try await cli(["doc", "set", doc, "Red", "opacity=0.5"])
        var d = try p.read()
        #expect(d.animation?.frames[1][red]?.opacity == 0.5 && d.animation?.frames[0][red]?.opacity == 1)
        r = try await cli(["doc", "timeline", "tween", doc, "all", "--count", "3", "--parameters", "opacity"])
        #expect(r["tweened"]?.array?.map(\.number) == [2, 3, 4])
        d = try p.read()
        #expect(d.animation?.frames.map { $0[red]!.opacity } == [1, 0.875, 0.75, 0.625, 0.5])
        _ = try await cli(["doc", "timeline", "set", doc, "2-4", "--delay", "0.1", "--disposal", "dispose"])
        r = try await cli(["doc", "timeline", "options", doc, "--loops", "0"])
        #expect(r["looping"]?.string == "Forever" && r["seconds"]?.number.map { abs($0 - 0.5) < 1e-9 } == true)
        _ = try await cli(["doc", "timeline", "move", doc, "1", "--to", "5"])
        #expect(try p.read().animation?.frames.map { $0[red]!.opacity } == [0.875, 0.75, 0.625, 0.5, 1])
        _ = try await cli(["doc", "timeline", "reverse", doc])
        _ = try await cli(["doc", "timeline", "select", doc, "1"])
        #expect(try p.read().layer(red)?.opacity == 1)
        _ = try await cli(["doc", "timeline", "copy", doc, "1", "--at", "5"])
        #expect(try p.read().animation?.frames.map { $0[red]!.opacity } == [1, 0.5, 0.625, 0.75, 0.875, 1])
        _ = try await cli(["doc", "timeline", "delete", doc, "6"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "timeline", "delete", doc, "all"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "timeline", "select", doc, "9"]) }

        let out = Sandbox.dir()
        for f in ["gif", "png", "heics"] {
            r = try await cli(["doc", "timeline", "export", doc, "--out", out.appendingPathComponent("move.\(f)").path])
            let n = WebOptimize.decodeFrames(try Data(contentsOf: URL(fileURLWithPath: r["path"]?.string ?? ""))).count
            #expect(n >= 5 && n <= 6, "\(f): \(n)")
        }
        r = try await cli(["doc", "save-for-web", doc, out.appendingPathComponent("web.gif").path, "--format", "gif"])
        #expect(r["files"]?.array?.first?["frames"]?.number == 5)
        r = try await cli(["doc", "save-for-web", doc, out.appendingPathComponent("web.png").path, "--format", "png24"])
        #expect(r["files"]?.array?.first?["frames"] == nil)
        r = try await cli(["doc", "save-for-web", doc, out.appendingPathComponent("web2.png").path, "--format", "png24", "--animated"])
        #expect(r["files"]?.array?.first?["frames"]?.number == 5)
        await #expect(throws: AgentError.self) { try await cli(["doc", "save-for-web", doc, out.appendingPathComponent("x.jpg").path, "--format", "jpg", "--animated"]) }
        _ = try await cli(["doc", "timeline", "delete-animation", doc])
        #expect(try p.read().animation == nil)
    }

    @Test func framesFromLayers() async throws {
        let (p, red) = try document(), doc = p.directory.path
        let r = try await cli(["doc", "timeline", "from-layers", doc, "--delay", "0.5"])
        #expect(r["frames"]?.array?.count == 2 && r["frames"]?.array?.first?["hiddenLayers"]?.array?.first == "Red" && r["seconds"]?.number == 1)
        _ = try await cli(["doc", "timeline", "match", doc, "--layers", "Red", "--parameters", "visibility"])
        #expect(try p.read().animation?.frames.allSatisfy { $0[red]?.visible == false } == true)
        let layers = try p.read().layers.count
        _ = try await cli(["doc", "timeline", "to-layers", doc])
        #expect(try p.read().layers.count == layers + 2)
        // over MCP the numbers come as numbers
        let tool = try #require(Tools.all.first { $0.name == "photon_doc_timeline" })
        #expect(try await tool.call(["action": "select", "doc": .string(doc), "frames": 2]).json["current"]?.number == 2)
        #expect(try await tool.call(["action": "set", "doc": .string(doc), "frames": [1, 2], "delay": 0.3]).json["seconds"]?.number == 0.6)
    }
}
