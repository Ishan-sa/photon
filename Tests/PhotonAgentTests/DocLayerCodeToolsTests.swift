import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc code`, `doc mask-objects` and the layer-based slices of `doc slice`.
@Suite struct DocLayerCodeToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func newDoc() async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("c.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "200", "--height", "100", "--background", "transparent"])
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "rect:20,20,60,40", "--fill", "#3366cc", "--name", "Box"])
        return url
    }

    @Test func cssAndSVG() async throws {
        let url = try await newDoc()
        let css = try await cli(["doc", "code", url.path, "css", "Box"])["code"]?.string ?? ""
        #expect(css.contains(".Box {") && css.contains("background-color: rgb(51, 102, 204);") && css.contains("left: 20px;"))
        let out = url.deletingLastPathComponent().appendingPathComponent("box.svg")
        let r = try await cli(["doc", "code", url.path, "svg", "Box", "--out", out.path])
        #expect(r["code"] == nil && r["path"]?.string == out.path)
        let text = try String(contentsOf: out, encoding: .utf8)
        #expect(text.contains("viewBox=\"20 20 60 40\"") && text.contains("fill=\"#3366cc\""))
        await #expect(throws: AgentError.self) { try await cli(["doc", "code", url.path, "html", "Box"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "code", url.path, "css", "Nobody"]) }
    }

    @Test func layerBasedSlices() async throws {
        let url = try await newDoc()
        func user(_ j: JSON) -> [JSON] { (j["slices"]?.array ?? []).filter { $0["kind"]?.string != "auto" } }
        let made = user(try await cli(["doc", "slice", "add", url.path, "--layer", "Box", "--name", "card"]))
        #expect(made.count == 1 && made.first?["kind"]?.string == "layer" && made.first?["layer"]?.string == "Box")
        await #expect(throws: AgentError.self) { try await cli(["doc", "slice", "set", url.path, "--slices", "card", "--rect", "0,0,10,10"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "slice", "divide", url.path, "--slices", "card", "--rows", "2"]) }
        // it follows the layer
        _ = try await cli(["doc", "set", url.path, "Box", "transform.x=120"])
        let moved = try DocumentPackage(directory: url).read()
        #expect(moved.slices.first?.rect.midX == 120)
        let kept = user(try await cli(["doc", "slice", "promote", url.path, "--slices", "card"]))
        #expect(kept.first?["kind"]?.string == "user")
        #expect(user(try await cli(["doc", "slice", "divide", url.path, "--slices", "card", "--rows", "2"])).count == 2)
        await #expect(throws: AgentError.self) { try await cli(["doc", "slice", "add", url.path, "--layer", "Box", "--rect", "0,0,9,9"]) }
    }

    @Test func maskObjectsSaysWhenThereAreNone() async throws {
        let url = try await newDoc()
        _ = try await cli(["doc", "add-layer", url.path, "--text", "Hi", "--name", "Word"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask-objects", url.path, "Word"]) }       // type isn't a picture
        #expect(try DocumentPackage(directory: url).read().allLayers.allSatisfy { !$0.isGroup })
    }
}
