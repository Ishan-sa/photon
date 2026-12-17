import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc warp` / photon_doc_warp and `doc set text.warp`: Warp from the command line and MCP.
@Suite struct DocWarpToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func layer(_ url: URL, _ name: String) throws -> DocLayer {
        try #require(try DocumentPackage(directory: url).read().allLayers.first { $0.name == name })
    }

    @Test func presetsCustomAndNone() async throws {
        let dir = Sandbox.dir()
        let photo = Sandbox.photo(dir)
        let url = dir.appendingPathComponent("warp.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "300", "--height", "200", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--image", photo.path, "--name", "Photo"])

        var r = try await cli(["doc", "warp", url.path, "Photo", "arc", "bend=50"])
        #expect(r["warp"]?["style"] == "arc" && r["warp"]?["bend"] == 50)
        var l = try layer(url, "Photo")
        #expect(l.content.transform?.warp == LayerWarp(style: .arc, bend: 50))

        _ = try await cli(["doc", "warp", url.path, "Photo", "flag,-30,20", "vertical"])
        l = try layer(url, "Photo")
        #expect(l.content.transform?.warp == LayerWarp(style: .flag, bend: -30, horizontalDistortion: 20, vertical: true))

        // custom: 16 points, the bottom-right corner pulled out
        var pts = WarpPatch.identity.numbers
        pts[30] = 1.2; pts[31] = 1.1
        _ = try await cli(["doc", "warp", url.path, "Photo", "custom"] + pts.map { String($0) })
        l = try layer(url, "Photo")
        #expect(l.content.transform?.warp?.style == .custom && l.content.transform?.warp?.points?[30] == 1.2)

        r = try await Sandbox.call("photon_doc_warp", ["doc": .string(url.path), "layer": "Photo", "style": "bulge", "set": ["bend": 40, "vertical": true]])
        #expect(r["warp"]?["style"] == "bulge" && r["warp"]?["orientation"] == "vertical")

        // no style: just shows it
        r = try await cli(["doc", "warp", url.path, "Photo"])
        #expect(r["warp"]?["bend"] == 40)

        _ = try await cli(["doc", "warp", url.path, "Photo", "none"])
        #expect(try layer(url, "Photo").content.transform?.warp == nil)

        await #expect(throws: AgentError.self) { try await cli(["doc", "warp", url.path, "Photo", "wobble"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "warp", url.path, "Photo", "arc", "bend=300"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "warp", url.path, "Photo", "custom", "1", "2", "3"]) }
    }

    @Test func warpTextStaysEditable() async throws {
        let url = Sandbox.dir().appendingPathComponent("text.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "400", "--height", "200", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--text", "WARPED", "--size", "40", "--name", "Title"])
        _ = try await cli(["doc", "set", url.path, "Title", "text.warp=arc,50"])
        var l = try layer(url, "Title")
        guard case .text(let t) = l.content else { Issue.record("not text"); return }
        #expect(t.warp == LayerWarp(style: .arc, bend: 50) && t.transform.warp == nil)
        // edit the text: the warp stays
        _ = try await cli(["doc", "set", url.path, "Title", "text.content=BENT"])
        l = try layer(url, "Title")
        guard case .text(let t2) = l.content else { Issue.record("not text"); return }
        #expect(t2.plainText == "BENT" && t2.warp?.style == .arc)
        // doc warp on a text layer is Warp Text too
        let r = try await cli(["doc", "warp", url.path, "Title", "rise", "bend=30"])
        #expect(r["warp"]?["style"] == "rise")
        if case .text(let t3) = try layer(url, "Title").content { #expect(t3.warp?.style == .rise) }
        _ = try await cli(["doc", "set", url.path, "Title", "text.warp=none"])
        if case .text(let t4) = try layer(url, "Title").content { #expect(t4.warp == nil) }
    }
}
