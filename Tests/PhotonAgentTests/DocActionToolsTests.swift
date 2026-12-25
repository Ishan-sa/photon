import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// To find the folder the tests are built in.
private final class Here {}

/// `doc action` / photon_doc_action: the app's Actions from the command line and MCP.
@Suite struct DocActionToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func batchOptionsAndDroplets() async throws {
        let fm = FileManager.default, dir = Sandbox.dir(), store = dir.appendingPathComponent("Actions.json").path
        _ = try await cli(["doc", "action", "save", "Small", "--steps", "image-size 24", "--actions", store])
        let src = dir.appendingPathComponent("in"), inner = src.appendingPathComponent("inner"), out = dir.appendingPathComponent("out")
        try fm.createDirectory(at: inner, withIntermediateDirectories: true)
        _ = Sandbox.photo(src, "a.jpg"); _ = Sandbox.photo(inner, "b.jpg")
        var r = try await cli(["doc", "action", "run", "Small", src.path, "--out", out.path, "--subfolders", "--naming", "Lot ", "--naming", "3 digit serial", "--serial", "5", "--actions", store])
        #expect(r["done"] == 2 && r["left"] == 0)
        #expect(try fm.contentsOfDirectory(atPath: out.path).sorted() == ["Lot 005.jpg", "Lot 006.jpg"])
        try Data("x".utf8).write(to: src.appendingPathComponent("0.jpg"))
        r = try await cli(["doc", "action", "run", "Small", src.path, "--out", out.path, "--stop", "--log", dir.appendingPathComponent("log.txt").path, "--actions", store])
        #expect(r["failed"] == 1 && r["left"] == 1 && fm.fileExists(atPath: dir.appendingPathComponent("log.txt").path))
        await #expect(throws: AgentError.self) { try await cli(["doc", "action", "run", "Small", src.path, "--out", out.path, "--serial", "-1", "--actions", store]) }

        // a droplet keeps its own copy of the action, and runs from here too
        Droplet.helperOverride = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appendingPathComponent("photon-droplet")
        defer { Droplet.helperOverride = nil }
        r = try await cli(["doc", "action", "droplet", "Small", dir.appendingPathComponent("Web").path, "--out", dir.appendingPathComponent("web").path, "--format", "png", "--naming", "document name", "--naming", "-web", "--actions", store])
        let app = try #require(r["droplet"]?.string)
        #expect(app.hasSuffix("Web.app"))
        _ = try await cli(["doc", "action", "delete", "Small", "--actions", store])
        r = try await cli(["doc", "action", "run", app, inner.path, "--actions", store])
        #expect(r["done"] == 1 && r["results"]?.array?[0]["outputs"]?.array?[0].string?.hasSuffix("web/b-web.png") == true)
        r = try await cli(["doc", "action", "run", app, inner.path, "--format", "jpeg", "--actions", store])
        #expect(r["results"]?.array?[0]["outputs"]?.array?[0].string?.hasSuffix("web/b-web.jpg") == true)
        await #expect(throws: AgentError.self) { try await cli(["doc", "action", "droplet", "Small", app, "--actions", store]) }
    }

    @Test func listSaveShowRunAndDelete() async throws {
        let dir = Sandbox.dir()
        let store = dir.appendingPathComponent("Actions.json")
        // the defaults until something is saved
        var r = try await cli(["doc", "action", "list", "--actions", store.path])
        #expect(r["actions"]?.array?.contains { $0["name"] == "Gradient Map" } == true)

        // an action made by an agent: a Black & White layer at 60%, then Image Size 48 px wide
        r = try await cli(["doc", "action", "save", "Mono", "--steps", "adjust blackWhite; set opacity=60", "--steps", "image-size 48",
                           "--actions", store.path])
        #expect(r["stepCount"] == 3)
        // the JSON show prints saves back the same
        let shown = try await cli(["doc", "action", "show", "Mono", "--actions", store.path])
        let text = String(decoding: try JSONEncoder().encode(shown["steps"]!), as: UTF8.self)
        r = try await cli(["doc", "action", "save", "Mono 2", "--steps", text, "--actions", store.path])
        #expect(r["stepCount"] == 3)
        #expect(r["steps"]?.array?.map { $0["command"] } == shown["steps"]?.array?.map { $0["command"] })
        await #expect(throws: AgentError.self) { try await cli(["doc", "action", "save", "Bad", "--steps", "wobble", "--actions", store.path]) }
        r = try await cli(["doc", "action", "show", "Mono", "--actions", store.path])
        #expect(r["steps"]?.array?[2]["summary"] == "Image Size 48 px wide")

        // run it on a document (saved in place) and on a photo (exported to out)
        let doc = dir.appendingPathComponent("d.photon")
        _ = try await cli(["doc", "new", doc.path, "--width", "96", "--height", "64", "--replace"])
        let photo = Sandbox.photo(dir, "p.jpg")
        let out = dir.appendingPathComponent("out")
        r = try await Sandbox.call("photon_doc_action", ["verb": "run", "name": "mono", "inputs": [.string(doc.path)],
                                                          "actions": .string(store.path)])
        #expect(r["done"] == 1 && r["failed"] == 0)
        let d = try DocumentPackage(directory: doc).read()
        #expect(d.canvas.width == 48 && d.canvas.height == 32)
        #expect(d.layers.last?.name == "Black & White 1" && d.layers.last?.opacity == 0.6)

        r = try await cli(["doc", "action", "run", "Mono", photo.path, "--out", out.path, "--format", "png", "--actions", store.path])
        #expect(r["results"]?.array?[0]["outputs"]?.array?[0].string?.hasSuffix("out/p.png") == true)
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("p.png").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("p.photon").path))

        r = try await cli(["doc", "action", "delete", "Mono", "--actions", store.path])
        #expect(r["deleted"] == "Mono")
        await #expect(throws: AgentError.self) { try await cli(["doc", "action", "show", "Mono", "--actions", store.path]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "action", "run", "Gradient Map", "--actions", store.path]) }
    }
}
