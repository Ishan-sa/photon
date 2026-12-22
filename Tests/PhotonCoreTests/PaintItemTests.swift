import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Paint layers: ordered items, migration from the old two-list format, erasing, clipping to a
/// selection, gradients and the Paint Bucket.
struct PaintItemTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer
    let canvas = DocCanvas(width: 40, height: 40)
    let cs = CGSize(width: 40, height: 40)

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Paint.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func doc(_ layers: [DocLayer]) -> PhotonDocument { PhotonDocument(canvas: canvas, layers: layers) }
    func paint(_ items: [PaintItem]) -> DocLayer {
        var p = PaintContent(width: 40, height: 40, transform: .centred(in: canvas))
        p.items = items
        return DocLayer(.paint(p), name: "Layer 1")
    }

    /// 8-bit (r, g, b, a) at (x, y), top-left origin, unpremultiplied gamma-encoded numbers.
    func px(_ img: CIImage, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let p = TestImages.pixels(img)
        let i = (y * p.w + x) * 4
        let a = Double(p.p[i + 3])
        func e(_ v: Float) -> Int {
            let c = a > 0 ? Double(v) / a : 0
            let s = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
            return Int((min(max(s, 0), 1) * 255).rounded())
        }
        return (e(p.p[i]), e(p.p[i + 1]), e(p.p[i + 2]), Int((a * 255).rounded()))
    }

    let line = BrushStroke(points: [CurvePoint(0.1, 0.5), CurvePoint(0.9, 0.5)], size: 0.2, hardness: 1)

    // MARK: Model

    @Test func oldStrokesAndFillsMigrateToItemsFillsFirst() throws {
        let json = """
        {"width": 40, "height": 40, "transform": {"x": 20, "y": 20, "scaleX": 1, "scaleY": 1, "rotation": 0},
         "strokes": [{"stroke": {"points": [{"x": 0.1, "y": 0.5}, {"x": 0.9, "y": 0.5}], "size": 0.2, "hardness": 1, "flow": 1, "opacity": 1},
                      "color": {"r": 1, "g": 0, "b": 0}, "erase": false}],
         "fills": [{"color": {"r": 0, "g": 0, "b": 1}, "area": {"base": 1, "items": [], "invert": false, "density": 1}, "opacity": 1}]}
        """
        let p = try JSONDecoder().decode(PaintContent.self, from: Data(json.utf8))
        #expect(p.items.count == 2)
        guard case .fill(let f) = p.items[0], case .stroke(let s) = p.items[1] else { Issue.record("order: \(p.items)"); return }
        #expect(f.color == RGB(0, 0, 1) && s.color == RGB(1, 0, 0) && !s.aliased && s.clip == nil)
        // it renders as before: the stroke over the fill
        let out = renderer.render(doc([DocLayer(.paint(p))]), scale: 1)
        #expect(px(out, 20, 20) == (255, 0, 0, 255))
        // saved in the new form only, and read back the same
        let data = try JSONEncoder().encode(p)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"items\"") && !text.contains("\"strokes\"") && !text.contains("\"fills\""))
        #expect(try JSONDecoder().decode(PaintContent.self, from: data) == p)
    }

    @Test func gradientItemsRoundTrip() throws {
        var g = GradientFill(); g.style = .diamond; g.reverse = true
        let item = PaintItem.gradient(PaintGradient(gradient: g, from: CGPoint(x: 0.2, y: 0.3), to: CGPoint(x: 0.8, y: 0.3), opacity: 0.5,
                                                    area: Mask(base: 0, items: [MaskItem(.add, .raster(id: "x.png"))])))
        var p = PaintContent(width: 10, height: 10, transform: .centred(in: canvas))
        p.items = [item]
        #expect(try JSONDecoder().decode(PaintContent.self, from: JSONEncoder().encode(p)) == p)
        // the area's raster is kept by garbage collection
        #expect(doc([DocLayer(.paint(p))]).referencedFiles.contains("x.png"))
    }

    // MARK: Order

    @Test func itemsRenderInTheOrderTheyWereMade() {
        let red = PaintItem.stroke(PaintStroke(stroke: line, color: RGB(1, 0, 0)))
        let blue = PaintItem.fill(PaintFill(color: RGB(0, 0, 1), area: Mask()))
        // a fill made after a stroke covers it
        let a = renderer.render(doc([paint([red, blue])]), scale: 1)
        #expect(px(a, 20, 20) == (0, 0, 255, 255), "\(px(a, 20, 20))")
        // made before, it stays under
        let b = renderer.render(doc([paint([blue, red])]), scale: 1)
        #expect(px(b, 20, 20) == (255, 0, 0, 255))
        #expect(px(b, 20, 3) == (0, 0, 255, 255))
    }

    @Test func eraseTakesAwayEverythingBelowItOnly() {
        let black = PaintItem.fill(PaintFill(color: .black, area: Mask()))
        let erase = PaintItem.stroke(PaintStroke(stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.3, hardness: 1), color: .black, erase: true))
        let red = PaintItem.stroke(PaintStroke(stroke: BrushStroke(points: [CurvePoint(0.5, 0.2), CurvePoint(0.5, 0.8)], size: 0.1, hardness: 1),
                                               color: RGB(1, 0, 0)))
        let out = renderer.render(doc([paint([black, erase, red])]), scale: 1)
        #expect(px(out, 14, 20).3 == 0, "the hole: \(px(out, 14, 20))")
        #expect(px(out, 3, 3) == (0, 0, 0, 255))
        #expect(px(out, 20, 20) == (255, 0, 0, 255), "painted after the erase, so it shows in the hole")
    }

    @Test func eraseRemovesTheEmbeddedBitmapToo() throws {
        let id = try package.addAsset(image: TestImages.cgImage(40, 40) { _, _ in (0, 255, 0) }, format: .legacy)
        var p = PaintContent(width: 40, height: 40, transform: .centred(in: canvas), bitmapAssetID: id)
        p.items = [.stroke(PaintStroke(stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.3, hardness: 1), color: .black, erase: true))]
        let out = renderer.render(doc([DocLayer(.paint(p))]), scale: 1)
        #expect(px(out, 20, 20).3 == 0)
        #expect(px(out, 2, 2) == (0, 255, 0, 255))
    }

    /// Adding a stroke starts from the picture without it: the same pixels as drawing them all.
    @Test(arguments: [8, 16], ["srgb", "p3"]) func addingAStrokeEqualsDrawingThemAll(bits: Int, space: String) throws {
        var c = canvas
        c.bitDepth = bits
        if space == "p3" { c.colorSpace = .displayP3 }
        func soft(_ y: Double, _ col: RGB, erase: Bool = false, opacity: Double = 0.6) -> PaintItem {
            var b = BrushStroke(points: [CurvePoint(0.1, y), CurvePoint(0.6, 0.4), CurvePoint(0.9, 1 - y)], size: 0.3, hardness: 0.2)
            b.opacity = opacity; b.flow = 0.4
            return .stroke(PaintStroke(stroke: b, color: col, erase: erase))
        }
        let items = [soft(0.2, RGB(0.9, 0.3, 0.1)), .fill(PaintFill(color: RGB(0.1, 0.4, 0.8), area: Mask(), opacity: 0.3)),
                     soft(0.7, .black, erase: true), soft(0.5, RGB(0.2, 0.8, 0.4))]
        func pixels(_ r: DocumentRenderer, _ n: Int) -> [Float] {
            TestImages.pixels(r.render(PhotonDocument(canvas: c, layers: [paint(Array(items.prefix(n)))]), scale: 1)).p
        }
        for n in 1...items.count { _ = pixels(renderer, n) }
        #expect(renderer.cache.paintResumes == items.count - 1)
        for n in 1...items.count {
            let fresh = DocumentRenderer(package: package)
            let off = zip(pixels(renderer, n), pixels(fresh, n)).map { abs($0 - $1) }.max() ?? 1
            #expect(off == 0, "\(n) items, \(bits)-bit \(space): out by \(off)")
        }
    }

    @Test func addingAMaskStrokeEqualsDrawingThemAll() {
        let ext = CGRect(x: 0, y: 0, width: 60, height: 40)
        func stroke(_ y: Double) -> MaskItem {
            MaskItem(.add, .stroke(BrushStroke(points: [CurvePoint(0.1, y), CurvePoint(0.9, 1 - y)], size: 0.3, hardness: 0.1, flow: 0.5, opacity: 0.7)))
        }
        for first in [stroke(0.13), MaskItem(.add, .linear(x1: 0.5, y1: 0.1, x2: 0.5, y2: 0.93))] {
            let items = [first, stroke(0.31), stroke(0.77)]
            for n in 1...3 { _ = MaskRenderer.vector(Array(items.prefix(n)), extent: ext) }
            let a = TestImages.pixels(MaskRenderer.vector(items, extent: ext)).p, b = TestImages.pixels(MaskRenderer.draw(items, w: 60, h: 40)).p
            #expect(a == b)
            let two = MaskRenderer.bitmap(Array(items.prefix(2)), w: 60, h: 40)
            let c = TestImages.pixels(CIImage(cgImage: MaskRenderer.bitmap(items, w: 60, h: 40, after: two), options: [.colorSpace: NSNull()])).p
            #expect(c == b)
            // and right, not only alike: m + a − ma, piece by piece
            let alone = items.map { TestImages.pixels(MaskRenderer.draw([$0], w: 60, h: 40)).p }
            let worst = b.indices.filter { $0 % 4 == 0 }.map { i in abs(b[i] - alone.reduce(0) { $0 + $1[i] - $0 * $1[i] }) }.max() ?? 1
            #expect(worst < 0.012, "\(worst)")
        }
    }

    /// A stroke drawn as it grows (each refresh stamps only the new dabs) ends as the same pixels
    /// as the finished stroke drawn at once.
    @Test func aStrokeDrawnAsItGrowsEqualsTheFinishedOne() throws {
        let W: CGFloat = 200, H: CGFloat = 120
        let pts = (0..<40).map { CurvePoint(0.1 + 0.02 * Double($0), 0.5 + 0.4 * sin(Double($0) / 5)) }, press = pts.indices.map { 0.2 + 0.8 * abs(sin(Double($0) / 7)) }
        func bytes(_ i: CGImage?) -> [UInt8] {
            guard let i, let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width, space: LayerRaster.gray, bitmapInfo: 0) else { return [] }
            c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
            return Array(UnsafeRawBufferPointer(start: c.data!, count: i.width * i.height))
        }
        typealias L = StrokeCoverage.Look
        let looks = [L(size: 0.13, hardness: 0.3, flow: 0.35, opacity: 0.61, W: W, H: H), L(size: 0.1, hardness: 1, flow: 1, opacity: 1, W: W, H: H),
                     L(size: 0.13, hardness: 0.3, flow: 0.35, opacity: 0.61, deep: true, W: W, H: H),
                     L(size: 0.12, hardness: 0.5, flow: 0.5, opacity: 0.8, pressureSize: true, pressureOpacity: true, pressureFlow: true, W: W, H: H),
                     L(size: 0.1, hardness: 1, flow: 0.7, opacity: 0.5, aliased: true, square: true, W: W, H: H)]
        for look in looks {
            let pr = look.pressureSize ? press : nil
            var s = PaintStroke(stroke: BrushStroke(points: pts, size: look.size), color: .black)
            let box = PaintRaster.box(s, W: W, H: H).intersection(CGRect(x: 0, y: 0, width: W, height: H))
            let once = bytes(StrokeCoverage.image(points: pts, pressures: pr, look: look, box: box))
            var grown: [UInt8] = []
            for n in stride(from: 1, through: 40, by: 3) {
                s.stroke.points = Array(pts.prefix(n))
                let b = PaintRaster.box(s, W: W, H: H).intersection(CGRect(x: 0, y: 0, width: W, height: H))
                grown = bytes(StrokeCoverage.image(points: s.stroke.points, pressures: pr.map { Array($0.prefix(n)) }, look: look, box: b))
            }
            #expect(once.contains { $0 > 100 })
            #expect(grown == once, "\(look)")
        }
    }

    // MARK: Pencil, selection

    @Test func pencilIsAliased() {
        var s = PaintStroke(stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.5, hardness: 1), color: .black, aliased: true)
        let hard = renderer.render(doc([paint([.stroke(s)])]), scale: 1)
        let alphas = (0..<40).map { px(hard, $0, 20).3 }
        #expect(alphas.allSatisfy { $0 == 0 || $0 == 255 }, "\(alphas)")
        s.aliased = false
        s.stroke.hardness = 0.5
        let soft = renderer.render(doc([paint([.stroke(s)])]), scale: 1)
        #expect((0..<40).map { px(soft, $0, 20).3 }.contains { $0 > 0 && $0 < 255 })
    }

    @Test func strokeIsClippedToItsSelection() throws {
        // a selection of the left half, on a canvas-sized layer: used as it is
        let sel = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 20, height: 40), canvas: cs)
        let layer = paint([])
        let clip = try PaintOps.clip(sel, for: layer, in: doc([layer]), package: package)
        #expect(clip == sel)
        let s = PaintOps.stroke([CGPoint(x: 4, y: 20), CGPoint(x: 36, y: 20)], layer: layer, in: doc([layer]), color: RGB(1, 0, 0),
                                diameter: 8, hardness: 1, opacity: 1, flow: 1, spacing: 0.1, aliased: false, erase: false, clip: clip)
        let out = renderer.render(doc([paint([.stroke(s)])]), scale: 1)
        #expect(px(out, 10, 20) == (255, 0, 0, 255))
        #expect(px(out, 30, 20).3 == 0, "outside the selection")
        // no selection, or Select All: no clip
        #expect(try PaintOps.clip(nil, for: layer, in: doc([layer]), package: package) == nil)
        #expect(try PaintOps.clip(DocumentSelection.all, for: layer, in: doc([layer]), package: package) == nil)
    }

    @Test func clipFollowsAMovedLayer() throws {
        // a 20×40 layer on the right half of the canvas: the left-half selection doesn't reach it
        var p = PaintContent(width: 20, height: 40, transform: LayerTransform(x: 30, y: 20))
        p.items = []
        let layer = DocLayer(.paint(p))
        let d = doc([layer])
        let sel = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 25, height: 40), canvas: cs)
        let clip = try #require(try PaintOps.clip(sel, for: layer, in: d, package: package))
        let s = PaintOps.stroke([CGPoint(x: 21, y: 20), CGPoint(x: 39, y: 20)], layer: layer, in: d, color: RGB(1, 0, 0),
                                diameter: 6, hardness: 1, opacity: 1, flow: 1, spacing: 0.1, aliased: false, erase: false, clip: clip)
        var l = layer
        p.items = [.stroke(s)]
        l.content = .paint(p)
        let out = renderer.render(doc([l]), scale: 1)
        #expect(px(out, 23, 20) == (255, 0, 0, 255))
        #expect(px(out, 33, 20).3 == 0)
    }

    // MARK: Gradients

    @Test func gradientStyles() {
        var g = GradientFill()
        g.stops = [GradientStop(0, .black), GradientStop(1, .white)]
        func render(_ style: GradientStyle, reverse: Bool = false, from a: CGPoint, to b: CGPoint) -> CIImage {
            var x = g; x.style = style; x.reverse = reverse
            return renderer.render(doc([paint([.gradient(PaintGradient(gradient: x, from: a, to: b))])]), scale: 1)
        }
        let lin = render(.linear, from: CGPoint(x: 0.25, y: 0.5), to: CGPoint(x: 0.75, y: 0.5))
        #expect(px(lin, 2, 20).0 < 5 && px(lin, 38, 20).0 > 250 && abs(px(lin, 20, 20).0 - 128) < 40)
        let rev = render(.linear, reverse: true, from: CGPoint(x: 0.25, y: 0.5), to: CGPoint(x: 0.75, y: 0.5))
        #expect(px(rev, 2, 20).0 > 250)
        let rad = render(.radial, from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.9, y: 0.5))
        #expect(px(rad, 20, 20).0 < 20 && px(rad, 0, 0).0 > 250 && px(rad, 20, 4).0 > 150)
        let refl = render(.reflected, from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.9, y: 0.5))
        #expect(px(refl, 20, 20).0 < 20 && px(refl, 1, 20).0 > 240 && px(refl, 38, 20).0 > 240 && px(refl, 20, 2).0 < 20)
        let dia = render(.diamond, from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.9, y: 0.5))
        #expect(px(dia, 20, 20).0 < 30 && px(dia, 0, 0).0 > 250)
        // along the axis and the diagonal at the same L1 distance: the same grey
        #expect(abs(px(dia, 28, 20).0 - px(dia, 24, 16).0) < 30)
        let ang = render(.angle, from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 1, y: 0.5))
        let around = [px(ang, 35, 20).0, px(ang, 20, 5).0, px(ang, 5, 20).0, px(ang, 20, 35).0]
        #expect(Set(around).count == 4, "a sweep round the centre: \(around)")
    }

    @Test func gradientIsClippedToItsAreaAndFaded() {
        var g = GradientFill()
        g.stops = [GradientStop(0, RGB(1, 0, 0)), GradientStop(1, RGB(1, 0, 0))]
        let area = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 40, height: 20), canvas: cs)
        let out = renderer.render(doc([paint([.gradient(PaintGradient(gradient: g, from: .zero, to: CGPoint(x: 1, y: 0), opacity: 0.5, area: area))])]), scale: 1)
        #expect(abs(px(out, 20, 5).3 - 128) <= 2 && px(out, 20, 5).0 == 255)
        #expect(px(out, 20, 30).3 == 0)
    }

    // MARK: Paint Bucket

    @Test func bucketAreaStopsAtEdgesAndHonoursSelection() {
        // left half white, right half black; a grey band in the middle of the white half
        var pixels = [UInt8](repeating: 255, count: 20 * 10 * 4)
        for y in 0..<10 { for x in 0..<20 {
            let i = (y * 20 + x) * 4
            let v: UInt8 = x >= 10 ? 0 : (x == 4 ? 200 : 255)
            pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v
        } }
        let src = RGBABitmap(width: 20, height: 10, pixels: pixels)
        var o = PaintBucket.Options(tolerance: 10, contiguous: true, antiAlias: false)
        let a = PaintBucket.area(src, x: 1, y: 1, options: o)
        #expect(a[1, 1] == 1 && a[3, 5] == 1 && a[4, 5] == 0 && a[6, 5] == 0, "the grey band stops it")
        o.contiguous = false
        let b = PaintBucket.area(src, x: 1, y: 1, options: o)
        #expect(b[6, 5] == 1 && b[4, 5] == 0 && b[12, 5] == 0)
        o.tolerance = 60
        let c = PaintBucket.area(src, x: 1, y: 1, options: o)
        #expect(c[4, 5] == 1 && c[12, 5] == 0)
        // limited to a selection of the top half
        var sel = SelectionMatte(width: 20, height: 10)
        for y in 0..<5 { for x in 0..<20 { sel[x, y] = 1 } }
        let d = PaintBucket.area(src, x: 1, y: 1, options: o, selection: sel)
        #expect(d[1, 1] == 1 && d[1, 7] == 0)
    }

    @Test func bucketFillsOnANewLayerAboveTheBackground() throws {
        var bg = DocLayer(.fill(FillContent(.solid(.white))), name: "Background")
        bg.isBackground = true
        var red = paint([.fill(PaintFill(color: RGB(1, 0, 0), area: DocumentSelection.rect(CGRect(x: 10, y: 10, width: 20, height: 20), canvas: cs)))])
        red.name = "Square"
        var d = doc([bg, red])
        let o = PaintBucket.Options(tolerance: 32, contiguous: true, antiAlias: false, sampleAll: true)
        // on the Background (not a paint layer): a new paint layer above it gets the fill
        let id = try #require(try PaintBucket.fill(at: CGPoint(x: 2, y: 2), color: RGB(0, 0, 1), opacity: 1, layer: bg.id, selection: nil,
                                                   options: o, in: &d, renderer: renderer, package: package))
        #expect(d.layers.count == 3 && d.layers[1].id == id)
        guard case .paint(let p) = d.layer(id)?.content, case .fill(let f) = p.items.first else { Issue.record("no fill"); return }
        #expect(f.color == RGB(0, 0, 1))
        let out = renderer.render(d, scale: 1)
        #expect(px(out, 2, 2) == (0, 0, 255, 255))
        #expect(px(out, 20, 20) == (255, 0, 0, 255), "the square is on top and wasn't sampled into the area anyway")
        // on the square's own layer, sampling that layer alone: its transparent surround is filled
        var d2 = doc([bg, red])
        let o2 = PaintBucket.Options(tolerance: 0, contiguous: true, antiAlias: false, sampleAll: false)
        let id2 = try PaintBucket.fill(at: CGPoint(x: 2, y: 2), color: RGB(0, 1, 0), opacity: 1, layer: red.id, selection: nil,
                                       options: o2, in: &d2, renderer: renderer, package: package)
        #expect(id2 == red.id)
        let out2 = renderer.render(d2, scale: 1)
        #expect(px(out2, 2, 2) == (0, 255, 0, 255) && px(out2, 20, 20) == (255, 0, 0, 255))
        // off the canvas: nothing
        #expect(try PaintBucket.fill(at: CGPoint(x: -3, y: 2), color: .black, opacity: 1, layer: red.id, selection: nil,
                                     options: o2, in: &d2, renderer: renderer, package: package) == nil)
    }
}
