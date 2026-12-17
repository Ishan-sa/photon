import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc style` / photon_doc_style: layer styles from the command line and MCP.
@Suite struct DocStyleToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func layer(_ url: URL, _ name: String) throws -> DocLayer {
        try #require(try DocumentPackage(directory: url).read().allLayers.first { $0.name == name })
    }

    @Test func addSetRemoveListAndClear() async throws {
        let url = Sandbox.dir().appendingPathComponent("styles.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "200", "--height", "100", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#3366cc", "--name", "Box"])

        var r = try await cli(["doc", "style", url.path, "Box", "add", "drop-shadow", "size=10", "distance=8", "opacity=50%"])
        #expect(r["styles"]?.array?.count == 1)
        _ = try await cli(["doc", "style", url.path, "Box", "add", "stroke", "size=4,color=#ffcc00", "position=center"])
        _ = try await cli(["doc", "style", url.path, "Box", "add", "gradient-overlay", "gradient=#000000,#ff0000", "angle=0"])
        var l = try layer(url, "Box")
        guard case .dropShadow(let d) = l.styles[0], case .stroke(let s) = l.styles[1], case .gradientOverlay(let g) = l.styles[2] else {
            Issue.record("kinds: \(l.styles)"); return
        }
        #expect(d.size == 10 && d.distance == 8 && d.opacity == 0.5 && d.useGlobalLight)
        #expect(s.width == 4 && s.position == .center && s.color == RGB(1, 0.8, 0))
        #expect(g.gradient.stops.count == 2 && g.gradient.angle == 0)

        _ = try await cli(["doc", "style", url.path, "Box", "set", "2", "size=7", "enabled=off"])
        _ = try await cli(["doc", "style", url.path, "Box", "set", "drop-shadow", "angle=45"])
        l = try layer(url, "Box")
        guard case .stroke(let s2) = l.styles[1], case .dropShadow(let d2) = l.styles[0] else { Issue.record("set"); return }
        #expect(s2.width == 7 && !s2.enabled && d2.angle == 45 && !d2.useGlobalLight)

        r = try await cli(["doc", "style", url.path, "Box", "remove", "gradient-overlay"])
        #expect(r["styles"]?.array?.count == 2)
        r = try await cli(["doc", "style", url.path, "Box", "--global_angle", "90"])
        #expect(r["globalLight"]?["angle"] == 90)
        r = try await Sandbox.call("photon_doc_style", ["doc": .string(url.path), "layer": "Box", "action": "add", "kind": "bevel",
                                                         "set": ["size": 6, "technique": "chisel-hard"]])
        #expect(r["styles"]?.array?.last?["technique"] == "chiselHard")

        r = try await cli(["doc", "style", url.path, "Box", "add", "satin"])
        #expect(r["styles"]?.array?.last?["kind"] == "satin")
        await #expect(throws: AgentError.self) { try await cli(["doc", "style", url.path, "Box", "add", "stroke", "wobble=3"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "style", url.path, "Box", "remove", "inner-glow"]) }

        _ = try await cli(["doc", "style", url.path, "Box", "clear"])
        #expect(try layer(url, "Box").styles.isEmpty)
    }
}
