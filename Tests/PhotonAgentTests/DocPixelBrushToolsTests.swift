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

    /// The composite's 8-bit RGB at canvas px (x, y).
    func rgb(_ url: URL, _ x: Int, _ y: Int) throws -> [Int] {
        let doc = try read(url)
        let img = DocumentRenderer(package: DocumentPackage(directory: url)).render(doc, scale: 1)
        var c = [UInt8](repeating: 0, count: 4)
        CIContextHolder.ctx.render(img, toBitmap: &c, rowBytes: 4, bounds: CGRect(x: x, y: doc.canvas.height - 1 - y, width: 1, height: 1),
                                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return c.prefix(3).map(Int.init)
    }

    @Test func mixerPresetsLoadingAndCleaning() async throws {
        let url = try await newDoc("mixer")
        // a preset sets Wet / Load / Mix; Dry, Heavy Load lays the colour all the way
        let r = try await cli(["doc", "pixel-brush", url.path, "P", "mixer", "220,40,380,40", "--size", "16", "--color", "#0000ff",
                               "--preset", "dry, heavy load"])
        #expect(r["preset"] == "Dry, Heavy Load")
        #expect(r["mixer"]?["wet"] == 0 && r["mixer"]?["load"] == 100)
        #expect(try rgb(url, 370, 40) == [0, 0, 255])
        // an explicit number overrides the preset: Custom
        let c = try await cli(["doc", "pixel-brush", url.path, "P", "mixer", "220,60,240,60", "--preset", "Wet", "--wet", "33"])
        #expect(c["preset"] == "Custom")
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "pixel-brush", url.path, "P", "mixer", "1,1,2,2", "--preset", "Soggy"]) }
        // load_from: ⌥-click in the black half, then paint the white with it
        _ = try await cli(["doc", "pixel-brush", url.path, "P", "mixer", "250,150,350,150", "--size", "16", "--load-from", "100,150",
                           "--preset", "Dry, Heavy Load"])
        #expect(try rgb(url, 300, 150) == [0, 0, 0])
        // a clean, dry brush lays nothing
        _ = try await cli(["doc", "pixel-brush", url.path, "P", "mixer", "250,250,350,250", "--size", "16", "--clean", "--preset", "Dry"])
        #expect(try rgb(url, 300, 250) == [255, 255, 255])
    }

    @Test func mixerStrokesCarryPaintAsTheTogglesSay() async throws {
        let url = try await newDoc("toggles")
        // two strokes, each cleaned and reloaded: full and clean after the last
        let a = try await cli(["doc", "pixel-brush", url.path, "P", "mixer", "150,40,300,40;150,80,300,80", "--color", "#ff0000",
                               "--preset", "Wet", "--size", "12"])
        #expect(a["strokes"] == 2)
        #expect(a["brush"]?["loaded"] == true && a["brush"]?["amount"] == 1 && a["brush"]?["dirty"] == false)
        // neither toggle: the brush stays dirty and drains
        let b = try await cli(["doc", "pixel-brush", url.path, "P", "mixer", "150,120,300,120;150,160,300,160", "--color", "#ff0000",
                               "--preset", "Wet", "--size", "12", "--no-load-after", "--no-clean-after"])
        #expect(b["brush"]?["dirty"] == true)
        if case .number(let n)? = b["brush"]?["amount"] { #expect(n < 1) } else { Issue.record("no amount") }
        // clean only: empty
        let e = try await cli(["doc", "pixel-brush", url.path, "P", "mixer", "150,200,300,200", "--no-load-after"])
        #expect(e["brush"]?["loaded"] == false && e["brush"]?["dirty"] == false)
        guard case .paint(let p) = try read(url).allLayers.first(where: { $0.name == "P" })?.content else { Issue.record("no P"); return }
        #expect(p.strokes.filter { $0.sourceAssetID != nil }.count == 5)
    }

    @Test func sixteenBitDocumentsGetSixteenBitStrokes() async throws {
        let url = Sandbox.dir().appendingPathComponent("deep.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "200", "--height", "100", "--background", "white", "--bits", "16",
                           "--color-space", "proPhotoRGB"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "P"])
        _ = try await cli(["doc", "paint", url.path, "P", "fill", "rect:0,0,100,100", "--color", "#204060"])
        for t in ["mixer", "smudge", "blur"] {
            _ = try await cli(["doc", "pixel-brush", url.path, "P", t, "80,50,150,50", "--size", "20", "--sample-all"])
        }
        let doc = try read(url)
        guard case .paint(let p) = doc.allLayers.first(where: { $0.name == "P" })?.content else { Issue.record("no P"); return }
        let r = DocumentRenderer(package: DocumentPackage(directory: url))
        let bits = p.strokes.compactMap { $0.sourceAssetID }.map { r.bitmap($0)?.bitsPerComponent ?? 0 }
        #expect(bits == [16, 16, 16], "\(bits)")
    }

    @Test func refusals() async throws {
        let url = try await newDoc("bad")
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "pixel-brush", url.path, "P", "wobble", "1,1"]) }
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "pixel-brush", url.path, "P", "blur", "1"]) }
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "pixel-brush", url.path, "P", "blur", "1,1", "--mode", "multiply"]) }
        // a Color Fill layer isn't pixels; a new document's Background is, as in Photoshop
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#336699", "--name", "Blue"])
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "pixel-brush", url.path, "Blue", "blur", "10,10,20,20"]) }
        let bg = try #require(try read(url).layers.first { $0.isBackground })
        _ = try await cli(["doc", "pixel-brush", url.path, bg.name, "blur", "10,10,20,20"])
        let after = try #require(try read(url).layers.first { $0.id == bg.id })
        #expect(after.isBackground && after.isPixelBackground && !after.isPlainBackground)
    }
}
