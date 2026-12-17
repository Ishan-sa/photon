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

    @Test func blendingOptionsFromTheCommandLine() async throws {
        let url = Sandbox.dir().appendingPathComponent("blending.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "100", "--height", "80", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#3366cc", "--name", "Box"])
        // every option, in both spellings
        _ = try await cli(["doc", "set", url.path, "Box", "knockout=deep", "channels=rg", "blend-interior=on", "blend-clipped=off",
                           "transparency-shapes=off", "mask-hides-effects=on", "blending.vectorMaskHidesEffects=true", "fill=40%"])
        let b = try layer(url, "Box").blending
        #expect(b.knockout == .deep && b.red && b.green && !b.blue)
        #expect(b.blendInteriorAsGroup && !b.blendClippedAsGroup && !b.transparencyShapesLayer && b.layerMaskHidesEffects && b.vectorMaskHidesEffects)
        #expect(abs(try layer(url, "Box").fill - 0.4) < 1e-9, "plain keys still apply alongside")
        // doc info shows them
        let info = try await cli(["doc", "info", url.path, "Box"])
        let shown = info["layer"]?["blending"] ?? info["blending"]
        #expect(shown?["knockout"] == "deep" && shown?["channels"] == "rg" && shown?["blend-clipped"] == "off", "\(info)")
        // the MCP tool: an object of options
        _ = try await Sandbox.call("photon_doc_set", ["doc": .string(url.path), "layer": "Box",
                                                       "set": ["knockout": "none", "channels": "rgb", "blend_interior": false, "blendClipped": true,
                                                               "transparency-shapes": "on", "mask-hides-effects": "off", "vector-mask-hides-effects": "off"]])
        #expect(try layer(url, "Box").advancedBlending == nil, "all back to Photoshop's defaults")
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Box", "knockout=sideways"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Box", "channels=rgbx"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Box", "blend-interior=maybe"]) }
        // clear resets them with the styles
        _ = try await cli(["doc", "set", url.path, "Box", "knockout=shallow"])
        _ = try await cli(["doc", "style", url.path, "Box", "clear"])
        #expect(try layer(url, "Box").advancedBlending == nil)
    }

    @Test func copyAndMoveStylesBetweenLayers() async throws {
        let url = Sandbox.dir().appendingPathComponent("transfer.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "100", "--height", "80", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#3366cc", "--name", "A"])
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#cc6633", "--name", "B"])
        _ = try await cli(["doc", "style", url.path, "A", "add", "drop-shadow"])
        _ = try await cli(["doc", "style", url.path, "A", "add", "stroke"])
        _ = try await cli(["doc", "style", url.path, "B", "add", "outer-glow"])
        // copy all: they replace B's, A keeps them
        var r = try await cli(["doc", "style", url.path, "A", "copy-to", "B"])
        #expect(r["did"] == "Copy Effects" && r["targetStyles"]?.array?.count == 2)
        var a = try layer(url, "A"), b = try layer(url, "B")
        #expect(a.styles.count == 2 && b.styles.map(\.kind) == [.dropShadow, .stroke])
        // move one: added to B, gone from A
        _ = try await cli(["doc", "style", url.path, "B", "clear"])
        r = try await cli(["doc", "style", url.path, "A", "move-to", "B", "--effect", "stroke"])
        #expect(r["did"] == "Move Effect")
        a = try layer(url, "A"); b = try layer(url, "B")
        #expect(a.styles.map(\.kind) == [.dropShadow] && b.styles.map(\.kind) == [.stroke])
        // effect=… after the target works too
        r = try await cli(["doc", "style", url.path, "A", "move-to", "B", "effect=1"])
        a = try layer(url, "A"); b = try layer(url, "B")
        #expect(a.styles.isEmpty && b.styles.count == 2)
        // MCP, and the errors
        r = try await Sandbox.call("photon_doc_style", ["doc": .string(url.path), "layer": "B", "action": "copy-to", "to": "A"])
        #expect(try layer(url, "A").styles.count == 2)
        await #expect(throws: AgentError.self) { try await cli(["doc", "style", url.path, "B", "copy-to", "B"]) }
        _ = try await cli(["doc", "add-layer", url.path, "--adjustment", "invert", "--name", "Inv"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "style", url.path, "B", "copy-to", "Inv"]) }
    }
}
