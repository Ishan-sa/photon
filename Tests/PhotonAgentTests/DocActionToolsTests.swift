import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc action` / photon_doc_action: the app's Actions from the command line and MCP.
@Suite struct DocActionToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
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
