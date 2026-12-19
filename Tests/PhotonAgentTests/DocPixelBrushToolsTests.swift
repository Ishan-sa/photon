import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc pixel-brush` / photon_doc_pixel_brush: Blur, Sharpen, Smudge and the Mixer Brush.
@Suite struct DocPixelBrushToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    /// 400×300 white, a pixel layer "P" with black over its left half.
    func newDoc(_ name: String) async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("\(name).photon")
        _ = try await cli(["doc", "new", url.path, "--width", "400", "--height", "300", "--background", "white"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "P"])
        _ = try await cli(["doc", "paint", url.path, "P", "fill", "rect:0,0,200,300", "--color", "#000000"])
        return url
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    /// The composite's red at canvas px (x, y).
    func red(_ url: URL) throws -> (Int, Int) -> Int {
        let doc = try read(url)
        let img = DocumentRenderer(package: DocumentPackage(directory: url)).render(doc, scale: 1)
        return { x, y in
            var px = [UInt8](repeating: 0, count: 4)
            CIContextHolder.ctx.render(img, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: 299 - y, width: 1, height: 1), format: .RGBA8,
                                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            return Int(px[0])
        }
    }

    @Test func blurSmudgeAndMixerChangeTheLayer() async throws {
        let url = try await newDoc("px")
        var px = try red(url)
        #expect(px(197, 100) < 10 && px(203, 100) > 245)
        // Blur across the edge softens it
        let r = try await cli(["doc", "pixel-brush", url.path, "P", "blur", "200,60,200,140", "--size", "30", "--strength", "100"])
        #expect(r["label"] == "Blur Tool")
        px = try red(url)
        #expect(px(198, 100) > 20 && px(202, 100) < 235, "\(px(198, 100)) \(px(202, 100))")
        #expect(px(198, 250) < 10)                               // away from the stroke: untouched
        // Smudge at full strength drags the black out
        _ = try await cli(["doc", "pixel-brush", url.path, "P", "smudge", "180,200,260,200", "--size", "20", "--strength", "100", "--hardness", "100"])
        px = try red(url)
        #expect(px(245, 200) < 30)
        // the Mixer Brush lays its colour (wet 0: its load only)
        _ = try await cli(["doc", "pixel-brush", url.path, "P", "mixer", "250,40,350,40", "--size", "20", "--color", "#ff0000",
                           "--wet", "0", "--load", "100"])
        let doc = try read(url)
        let img = DocumentRenderer(package: DocumentPackage(directory: url)).render(doc, scale: 1)
        var c = [UInt8](repeating: 0, count: 4)
        CIContextHolder.ctx.render(img, toBitmap: &c, rowBytes: 4, bounds: CGRect(x: 300, y: 259, width: 1, height: 1), format: .RGBA8,
                                   colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        #expect(c[0] > 240 && c[1] < 15, "\(c)")
        // three patch strokes in the layer
        guard case .paint(let p) = doc.allLayers.first(where: { $0.name == "P" })?.content else { Issue.record("no P"); return }
        #expect(p.strokes.filter { $0.sourceRect != nil && $0.sourceAssetID != nil }.count == 3)
    }

    @Test func sampleAllPaintsAnEmptyLayerFromThePicture() async throws {
        let url = try await newDoc("all")
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "Blur"])
        _ = try await cli(["doc", "pixel-brush", url.path, "Blur", "blur", "200,60,200,140", "--size", "30", "--strength", "100", "--sample-all"])
        let px = try red(url)
        #expect(px(198, 100) > 20 && px(202, 100) < 235)
        // without it the empty layer has nothing to blur
        let url2 = try await newDoc("own")
        _ = try await cli(["doc", "add-layer", url2.path, "--paint", "--name", "Blur"])
        _ = try await cli(["doc", "pixel-brush", url2.path, "Blur", "blur", "200,60,200,140", "--size", "30", "--strength", "100"])
        let q = try red(url2)
        #expect(q(198, 100) < 10 && q(202, 100) > 245)
    }

    @Test func refusals() async throws {
        let url = try await newDoc("bad")
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "pixel-brush", url.path, "P", "wobble", "1,1"]) }
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "pixel-brush", url.path, "P", "blur", "1"]) }
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "pixel-brush", url.path, "P", "blur", "1,1", "--mode", "multiply"]) }
        // the Background isn't a pixel layer here
        let bg = try #require(try read(url).allLayers.first { $0.name != "P" }?.name)
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "pixel-brush", url.path, bg, "blur", "10,10,20,20"]) }
    }
}
