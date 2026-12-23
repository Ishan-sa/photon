import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc note` and `doc count`, from the command line and MCP.
@Suite struct DocNoteToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func document() throws -> DocumentPackage {
        let p = DocumentPackage(directory: Sandbox.dir().appendingPathComponent("n.photon"))
        try p.ensureFolders()
        try p.write(PhotonDocument(canvas: DocCanvas(width: 100, height: 80), layers: [DocLayer(.fill(FillContent(.solid(.white))), name: "White")]), preview: nil)
        return p
    }

    @Test func notes() async throws {
        let p = try document(), doc = p.directory.path
        var r = try await cli(["doc", "note", "add", doc, "--at", "10,20", "--text", "Fix, then crop / warm", "--author", "Client", "--color", "#ff0000"])
        #expect(r["notes"]?.array?.count == 1 && r["notes"]?.array?[0]["text"] == "Fix, then crop / warm" && r["notes"]?.array?[0]["color"] == "#ff0000")
        r = try await Sandbox.call("photon_doc_note", ["action": "add", "doc": .string(doc), "at": [30, 40], "text": "Two"])
        #expect(try p.read().notes.map(\.point) == [CGPoint(x: 10, y: 20), CGPoint(x: 30, y: 40)])
        _ = try await cli(["doc", "note", "set", doc, "2", "--at", "5,6"])
        #expect(try p.read().notes[1].point == CGPoint(x: 5, y: 6) && p.read().notes[1].text == "Two")
        for bad in [["add", doc], ["add", doc, "--at", "500,1"], ["add", doc, "--at", "x"], ["add", doc, "--at", "1,2/3,4"], ["set", doc, "2"], ["set", doc, "9", "--text", "a"], ["delete", doc], ["delete", doc, "0"], ["fly", doc]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "note"] + bad) }
        }
        #expect(try p.read().notes.count == 2)
        _ = try await cli(["doc", "note", "delete", doc, "1"])
        #expect(try p.read().notes.map(\.text) == ["Two"])
        _ = try await cli(["doc", "note", "clear", doc])
        #expect(try p.read().notes.isEmpty)
    }

    @Test func counts() async throws {
        let p = try document(), doc = p.directory.path
        var r = try await cli(["doc", "count", "add", doc, "10,10/20,20/30,30"])
        #expect(r["total"] == 3 && r["groups"]?.array?[0]["name"] == "Count Group 1")
        _ = try await cli(["doc", "count", "add-group", doc, "--name", "Lamps", "--color", "#00ff00", "--marker-size", "4"])
        r = try await Sandbox.call("photon_doc_count", ["action": "add", "doc": .string(doc), "at": [[40, 40], [50, 50]]])
        #expect(try p.read().counts.map(\.markers.count) == [3, 2] && p.read().counts[1].markerSize == 4)
        _ = try await cli(["doc", "count", "delete", doc, "--marker", "2", "--group", "#1"])
        _ = try await cli(["doc", "count", "move", doc, "1,2", "--marker", "1", "--group", "Count Group 1"])
        #expect(try p.read().counts[0].markers.map(\.point) == [CGPoint(x: 1, y: 2), CGPoint(x: 30, y: 30)])
        _ = try await cli(["doc", "count", "set-group", doc, "--group", "Lamps", "--visible", "false", "--label-size", "20"])
        #expect(try !p.read().counts[1].visible && p.read().counts[1].labelSize == 20)
        for bad in [["add", doc], ["add", doc, "200,1"], ["add", doc, "1,1", "--group", "nope"], ["delete", doc], ["delete", doc, "--marker", "9"], ["set-group", doc], ["set-group", doc, "--marker-size", "50"], ["set-group", doc, "--name", " "]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "count"] + bad) }
        }
        _ = try await cli(["doc", "count", "clear", doc, "--group", "#1"])
        r = try await cli(["doc", "count", "delete-group", doc, "--group", "Lamps"])
        #expect(r["total"] == 0 && r["groups"]?.array?.count == 1)
        r = try await cli(["doc", "count", "list", doc])
        #expect(r["groups"]?.array?.count == 1)
    }
}
