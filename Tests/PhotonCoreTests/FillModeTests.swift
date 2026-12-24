import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Edit ▸ Fill and Stroke's Mode (a blend mode, Behind, Clear) and Fill ▸ History, on pixel layers,
/// layer masks and alpha channels.
struct FillModeTests {
    let renderer = DocumentRenderer(package: DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("fillmode-\(UUID().uuidString)")))
    static let n = 40
    let canvas = DocCanvas(width: 40, height: 40)

    /// 40×40 px: opaque (200, 100, 50) for x < 20, clear for the rest; then `items`. Premultiplied, top-left origin.
    func raster(_ items: [PaintItem], source: CGImage? = nil) -> (Int, Int) -> [Int] {
        let ctx = LayerRaster.rgbaContext(Self.n, Self.n)!
        ctx.setFillColor(LayerRaster.color(rgb(200, 100, 50)))
        ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 40))
        PaintRaster.draw(items, in: ctx, w: Self.n, h: Self.n, source: { _ in source }) {
            DocumentSelection.bitmap($0, width: Self.n, height: Self.n, rasters: nil).cgImage
        }
        let row = ctx.bytesPerRow, p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let bytes = Array(UnsafeBufferPointer(start: p, count: row * Self.n))
        return { x, y in (0..<4).map { Int(bytes[y * row + x * 4 + $0]) } }
    }
    func rgb(_ r: Double, _ g: Double, _ b: Double) -> RGB { RGB(r / 255, g / 255, b / 255) }
    func near(_ a: [Int], _ b: [Int], _ tol: Int = 2) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= tol } }
    func fill(_ c: RGB, _ how: FillMode, area: Mask = Mask(base: 1), opacity: Double = 1, preserve: Bool = false, source: String? = nil) -> PaintItem {
        .fill(PaintFill(color: c, area: area, opacity: opacity, preserveAlpha: preserve, how: how, sourceAssetID: source))
    }
    let top = Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 1, height: 0.5))))])
    let half = RGB(128 / 255, 128 / 255, 128 / 255)

    @Test func aFillMixesInItsMode() {
        let m = raster([fill(half, .blend(.multiply), area: top)])
        #expect(near(m(5, 5), [100, 50, 25, 255]), "\(m(5, 5))")
        #expect(m(5, 30) == [200, 100, 50, 255])                     // outside the area
        #expect(near(m(30, 5), [128, 128, 128, 255]), "\(m(30, 5))")  // nothing to mix with
        let at = raster([fill(half, .blend(.multiply), opacity: 0.5)])(5, 5)
        #expect(near(at, [150, 75, 38, 255]), "\(at)")
        let lum = raster([fill(half, .blend(.luminosity))])(5, 5)
        #expect(lum[0] > lum[1] && lum[1] > lum[2] && lum[3] == 255, "\(lum)")
        // the layer's transparency kept
        for mode in [BlendMode.multiply, .luminosity, .normal] {
            let k = raster([fill(half, .blend(mode), preserve: true)])
            #expect(k(30, 5) == [0, 0, 0, 0] && k(5, 5)[3] == 255 && k(5, 5) != [200, 100, 50, 255], "\(mode) \(k(30, 5)) \(k(5, 5))")
        }
    }

    @Test func behindAndClear() {
        let b = raster([fill(rgb(10, 20, 240), .behind)])
        #expect(b(5, 5) == [200, 100, 50, 255] && near(b(30, 5), [10, 20, 240, 255]), "\(b(5, 5)) \(b(30, 5))")
        let c = raster([fill(.black, .clear, area: top)])
        #expect(c(5, 5) == [0, 0, 0, 0] && c(5, 30) == [200, 100, 50, 255])
        let h = raster([fill(.black, .clear, opacity: 0.5)])(5, 5)
        #expect(near(h, [100, 50, 25, 128]), "\(h)")
        for how in [FillMode.behind, .clear] {
            let k = raster([fill(.black, how, preserve: true)])
            #expect(k(5, 5) == [200, 100, 50, 255] && k(30, 5) == [0, 0, 0, 0])
        }
    }

    @Test func aFillFromAnEarlierPicture() {
        // clear on its left half, blue on its right
        let ctx = LayerRaster.rgbaContext(Self.n, Self.n)!
        ctx.setFillColor(LayerRaster.color(rgb(0, 0, 255)))
        ctx.fill(CGRect(x: 20, y: 0, width: 20, height: 40))
        let was = ctx.makeImage()!
        let r = raster([fill(.black, .normal, area: top, source: "was")], source: was)
        #expect(r(5, 5) == [0, 0, 0, 0] && r(30, 5) == [0, 0, 255, 255] && r(5, 30) == [200, 100, 50, 255])
        let h = raster([fill(.black, .normal, opacity: 0.5, source: "was")], source: was)
        #expect(near(h(5, 5), [100, 50, 25, 128]) && near(h(30, 5), [0, 0, 128, 128]), "\(h(5, 5)) \(h(30, 5))")
        #expect(raster([fill(.black, .normal, source: "gone")])(5, 5) == [200, 100, 50, 255])
    }

    @Test func gradientsHaveTheModesToo() throws {
        var g = GradientFill()
        g.stops = [GradientStop(0, .black), GradientStop(1, .white)]
        // black at the top to white at the bottom
        func drag(_ how: FillMode, preserve: Bool = false) -> PaintItem {
            var p = PaintGradient(gradient: g, from: CGPoint(x: 0.5, y: 0), to: CGPoint(x: 0.5, y: 1), area: nil, preserveAlpha: preserve)
            p.how = how
            return .gradient(p)
        }
        let m = raster([drag(.blend(.multiply))])
        #expect(near(m(5, 1), [8, 4, 2, 255], 8) && near(m(5, 38), [193, 97, 49, 255], 8), "\(m(5, 1)) \(m(5, 38))")
        let s = raster([drag(.blend(.screen))])
        #expect(near(s(5, 1), [202, 105, 57, 255], 8) && near(s(5, 38), [253, 249, 247, 255], 8), "\(s(5, 1)) \(s(5, 38))")
        let b = raster([drag(.behind)])
        #expect(b(5, 20) == [200, 100, 50, 255] && b(30, 20)[3] == 255 && near(b(30, 20), [128, 128, 128, 255], 6), "\(b(30, 20))")
        #expect(raster([drag(.blend(.multiply), preserve: true)])(30, 20) == [0, 0, 0, 0])
        guard case .gradient(let p) = drag(.blend(.screen)) else { return }
        #expect(try JSONDecoder().decode(PaintGradient.self, from: JSONEncoder().encode(p)).how == .blend(.screen))
    }

    @Test func savedAsBefore() throws {
        let plain = PaintFill(color: .black, area: Mask(base: 1))
        let json = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!json.contains("mode") && !json.contains("behind") && !json.contains("erase") && !json.contains("source"))
        for how in [FillMode.blend(.vividLight), .behind, .clear, .normal] {
            var f = plain
            f.how = how
            #expect(try JSONDecoder().decode(PaintFill.self, from: JSONEncoder().encode(f)).how == how)
        }
        #expect(FillMode.parse("Behind") == .behind && FillMode.parse("linearDodge") == .blend(.linearDodge) && FillMode.parse("blob") == nil)
    }

    private func document() -> (PhotonDocument, UUID) {
        var p = PaintContent(width: 40, height: 40, transform: .centred(in: canvas))
        p.items = [fill(rgb(200, 100, 50), .normal)]
        let l = DocLayer(.paint(p), name: "L")
        return (PhotonDocument(canvas: canvas, layers: [l]), l.id)
    }
    private func shown(_ d: PhotonDocument) -> (Int, Int) -> [Int] {
        let img = renderer.render(d, scale: 1)
        var b = [UInt8](repeating: 0, count: 40 * 40 * 4)
        DocumentRenderer.context.render(img, toBitmap: &b, rowBytes: 160, bounds: CGRect(x: 0, y: 0, width: 40, height: 40), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return { x, y in (0..<4).map { Int(b[(y * 40 + x) * 4 + $0]) } }
    }

    /// A layer that can't be painted gets a new one above it, which mixes with the picture instead.
    @Test func aNewLayerGetsTheMode() throws {
        var (d, id) = document()
        let area = top
        d.layers.append(DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 0.1, height: 0.1)), fill: nil, transform: .centred(in: canvas))), name: "S"))
        let shape = d.layers[1].id
        let made = try DocumentSelection.paintFill(area, color: half, opacity: 1, layer: shape, in: &d, package: renderer.package, how: .blend(.multiply))
        #expect(made != shape && made != id && d.layer(made)?.blend == .multiply)
        #expect(near(shown(d)(30, 10), [100, 50, 25, 255], 3), "\(shown(d)(30, 10))")
        #expect(throws: FillMode.Refusal.needsTransparency) { try DocumentSelection.paintFill(area, color: .black, opacity: 1, layer: shape, in: &d, package: renderer.package, how: .behind) }
        id = made
    }

    @Test func historyOnALayer() throws {
        let (was, id) = document()
        var d = was
        try DocumentSelection.paintFill(Mask(base: 1), color: .black, opacity: 1, layer: id, in: &d, package: renderer.package)
        let made = try DocHistoryBrush.fill(top, active: id, source: was, in: &d, renderer: renderer)
        #expect(made == id && near(shown(d)(20, 5), [200, 100, 50, 255]) && shown(d)(20, 35) == [0, 0, 0, 255])
        let kept = try #require(d.layer(id)?.content.paintItems.last?.sourceAssetID)
        #expect(d.referencedFiles.contains(kept))                    // not swept out of the package
        // a layer the earlier state doesn't have
        var other = d
        let new = DocLayer(.paint(PaintContent(width: 40, height: 40, transform: .centred(in: canvas))), name: "New")
        var painted = new
        if case .paint(var p) = painted.content { p.items = [fill(.white, .normal)]; painted.content = .paint(p) }
        other.layers.append(painted)
        do {
            _ = try DocHistoryBrush.fill(top, active: new.id, source: was, in: &other, renderer: renderer)
            Issue.record("it should have refused")
        } catch { #expect(error.localizedDescription.hasPrefix("Could not complete the Fill command"), "\(error.localizedDescription)") }
    }

    @Test func masksTakeModesPatternsAndHistory() throws {
        var (d, id) = document()
        let area = top
        // no mask yet: it gets a white one
        try DocumentChannels.fillMask(of: id, in: &d, renderer: renderer) { try DocumentChannels.fill($0, with: half, mode: .multiply, selection: area, in: &$1, package: renderer.package) }
        func grey(_ x: Int, _ y: Int) throws -> Int { Int(try #require(DocumentChannels.maskPicture(of: id, in: d, width: 40, height: 40, renderer: renderer)).pixels[y * 40 + x]) }
        #expect(try abs(grey(20, 5) - 128) <= 1 && grey(20, 35) == 255)
        let was = d
        try DocumentChannels.fillMask(of: id, in: &d, renderer: renderer) { try DocumentChannels.fill($0, with: half, mode: .multiply, in: &$1, package: renderer.package) }
        #expect(try abs(grey(20, 5) - 64) <= 1 && abs(grey(20, 35) - 128) <= 1)
        try DocumentChannels.onMask(of: id, in: &d, renderer: renderer) { try DocumentChannels.fill($0, from: was, selection: area, in: &$1, renderer: renderer) }
        #expect(try abs(grey(20, 5) - 128) <= 1 && abs(grey(20, 35) - 128) <= 1)
        #expect(d.layer(id)?.content == was.layer(id)?.content)
    }
}

private extension LayerContent {
    var paintItems: [PaintItem] { if case .paint(let p) = self { p.items } else { [] } }
}
