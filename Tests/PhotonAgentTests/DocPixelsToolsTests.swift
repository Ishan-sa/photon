import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc move-pixels` and `doc fade`.
@Suite struct DocPixelsToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    /// 8-bit (r, g, b, a) of one layer at (x, y).
    func px(_ url: URL, _ name: String, _ x: Int, _ y: Int) throws -> (Int, Int, Int, Int) {
        let d = try read(url)
        let r = DocumentRenderer(package: DocumentPackage(directory: url))
        let id = try #require(d.allLayers.first { $0.name == name }?.id)
        let cg = try #require(r.cgImage(r.render(d, layers: [id], scale: 1), colorSpace: .sRGB))
        let data = try #require(cg.dataProvider?.data as Data?)
        let i = y * cg.bytesPerRow + x * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]), Int(data[i + 3]))
    }

    @Test func movePixelsAndFade() async throws {
        let url = Sandbox.dir().appendingPathComponent("pixels.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "100", "--height", "60", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "Pixels"])
        // a red 20×20 square on the pixel layer
        var d = try read(url)
        let id = try #require(d.allLayers.first { $0.name == "Pixels" }?.id)
        _ = PaintOps.append(.fill(PaintFill(color: RGB(1, 0, 0), area: DocumentSelection.rect(CGRect(x: 10, y: 10, width: 20, height: 20), canvas: d.size))),
                            to: id, in: &d)
        try DocumentPackage(directory: url).write(d, preview: nil)

        var r = try await cli(["doc", "move-pixels", url.path, "Pixels", "--rect", "10,10,20,20", "--by", "50,20"])
        #expect(r["moved"] == [50, 20])
        #expect(try px(url, "Pixels", 15, 15).3 == 0)
        #expect(try px(url, "Pixels", 65, 35) == (255, 0, 0, 255))

        r = try await Sandbox.call("photon_doc_move_pixels", ["doc": .string(url.path), "layer": "Pixels", "rect": "60,30,20,20",
                                                              "by": [-40, 0], "duplicate": true])
        #expect(r["duplicated"] == true)
        #expect(try px(url, "Pixels", 65, 35) == (255, 0, 0, 255) && px(url, "Pixels", 25, 35) == (255, 0, 0, 255))

        // the Background (a white fill): a new layer gets the moved pixels and the hole
        _ = try await cli(["doc", "move-pixels", url.path, "Background", "--rect", "0,0,10,10", "--by", "0,40", "--background", "#00ff00"])
        let layers = try read(url).layers
        #expect(layers.count == 3 && layers[0].isBackground && !layers[1].isBackground)
        #expect(try px(url, layers[1].name, 5, 5) == (0, 255, 0, 255))

        // Fade the pixel layer's last edit… there are none now (moved pixels are baked), so it refuses
        await #expect(throws: AgentError.self) { try await cli(["doc", "fade", url.path, "Pixels", "--opacity", "50"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "move-pixels", url.path, "Pixels", "--rect", "1,2,3", "--by", "1,1"]) }
    }

    @Test func fadeStrokesAndFilters() async throws {
        let url = Sandbox.dir().appendingPathComponent("fade.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "40", "--height", "40", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "Pixels"])
        var d = try read(url)
        let id = try #require(d.allLayers.first { $0.name == "Pixels" }?.id)
        _ = PaintOps.append(.fill(PaintFill(color: .black, area: DocumentSelection.all)), to: id, in: &d)
        d.update(id) { $0.filters.append(SmartFilter(.gaussianBlur, ["radius": 2])) }
        try DocumentPackage(directory: url).write(d, preview: nil)

        var r = try await cli(["doc", "fade", url.path, "Pixels", "--opacity", "50"])
        #expect(r["faded"] == "paint")
        if case .paint(let p)? = try read(url).layer(id)?.content { #expect(p.items.last?.fade == PaintFade(opacity: 0.5)) }

        r = try await Sandbox.call("photon_doc_fade", ["doc": .string(url.path), "layer": "Pixels", "what": "filter", "opacity": 30, "mode": "multiply"])
        #expect(r["faded"] == "filter")
        let f = try #require(try read(url).layer(id)?.filters.first)
        #expect(f.opacity == 0.3 && f.blend == .multiply)
        await #expect(throws: AgentError.self) { try await cli(["doc", "fade", url.path, "Pixels", "--mode", "sparkle"]) }
    }
}
