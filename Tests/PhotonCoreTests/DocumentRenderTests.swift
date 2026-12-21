import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Compositor pixel checks against hand-computed Photoshop values (8-bit sRGB numbers).
struct DocumentRenderTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Test.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    // MARK: Helpers

    func solid(_ r: Double, _ g: Double, _ b: Double, _ name: String = "Fill") -> DocLayer {
        DocLayer(.fill(FillContent(.solid(RGB(r, g, b)))), name: name)
    }

    func doc(_ w: Int, _ h: Int, _ layers: [DocLayer]) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: w, height: h), layers: layers)
    }

    /// An image layer of a flat `w`×`h` picture, embedded in the package.
    func image(_ w: Int, _ h: Int, _ rgb: (UInt8, UInt8, UInt8), at t: LayerTransform) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(w, h) { _, _ in rgb }, format: .legacy)
        return DocLayer(.image(ImageContent(assetID: id, pixelWidth: w, pixelHeight: h, transform: t)))
    }

    /// 8-bit sRGB (r, g, b, a) at (x, y), top-left origin; colour unpremultiplied.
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

    func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int), _ tol: Int = 2) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol && abs(a.3 - b.3) <= tol
    }

    func samePixels(_ a: CIImage, _ b: CIImage) -> Int {
        let p = TestImages.pixels(a).p, q = TestImages.pixels(b).p
        guard p.count == q.count else { return Int.max }
        return zip(p, q).map { Int((abs($0 - $1) * 255).rounded()) }.max() ?? 0
    }

    // MARK: Blending

    @Test func extentIsTheCanvasAtScaleAndEmptyIsTransparent() {
        let out = renderer.render(doc(40, 30, []), scale: 0.5)
        #expect(out.extent == CGRect(x: 0, y: 0, width: 20, height: 15))
        #expect(px(out, 3, 3).3 == 0)
    }

    @Test func normalOverWithOpacityBlendsEncodedValues() {
        var top = solid(0, 0, 0); top.opacity = 0.5
        let out = renderer.render(doc(8, 8, [solid(1, 1, 1), top]), scale: 1)
        // Photoshop: 50% black over white is 128 (blended on the sRGB numbers, not linear light)
        #expect(near(px(out, 4, 4), (128, 128, 128, 255), 1), "\(px(out, 4, 4))")

        var red = solid(1, 0, 0); red.opacity = 0.25
        let out2 = renderer.render(doc(8, 8, [solid(0, 0, 1), red]), scale: 1)
        #expect(near(px(out2, 1, 1), (64, 0, 191, 255), 1), "\(px(out2, 1, 1))")
    }

    @Test func halfTransparentLayerOnTransparencyKeepsItsAlpha() {
        var top = solid(1, 0, 0); top.opacity = 0.5
        let out = renderer.render(doc(4, 4, [top]), scale: 1)
        #expect(near(px(out, 1, 1), (255, 0, 0, 128), 1), "\(px(out, 1, 1))")
    }

    @Test func multiply() {
        var top = solid(128.0 / 255, 128.0 / 255, 128.0 / 255); top.blend = .multiply
        let out = renderer.render(doc(4, 4, [solid(200.0 / 255, 100.0 / 255, 50.0 / 255), top]), scale: 1)
        // a × b / 255 on the 8-bit numbers: 200·128/255 = 100.4, 100·128/255 = 50.2, 50·128/255 = 25.1
        #expect(near(px(out, 2, 2), (100, 50, 25, 255), 1), "\(px(out, 2, 2))")
    }

    @Test func screenAndDifference() {
        var scr = solid(0.5, 0.5, 0.5); scr.blend = .screen
        let a = renderer.render(doc(4, 4, [solid(0.5, 0.25, 0), scr]), scale: 1)
        // 1 − (1−a)(1−b): 0.5,0.25,0 with 0.5 → 0.75, 0.625, 0.5
        #expect(near(px(a, 1, 1), (191, 159, 128, 255), 1), "\(px(a, 1, 1))")
        var dif = solid(1, 1, 1); dif.blend = .difference
        let b = renderer.render(doc(4, 4, [solid(0.2, 0.6, 1), dif]), scale: 1)
        #expect(near(px(b, 1, 1), (204, 102, 0, 255), 1), "\(px(b, 1, 1))")
    }

    // MARK: Fill vs Opacity

    @Test func fillFadesContentButNotStylesOpacityFadesBoth() throws {
        var square = try image(10, 10, (0, 0, 0), at: LayerTransform(x: 20, y: 20))   // covers 15…25
        var shadow = StyleShadow()
        shadow.blend = .normal; shadow.opacity = 1; shadow.angle = 90; shadow.distance = 10; shadow.size = 0
        square.styles = [.dropShadow(shadow)]                                         // falls to 25…35

        square.fill = 0
        let filled0 = renderer.render(doc(40, 40, [solid(1, 1, 1), square]), scale: 1)
        #expect(near(px(filled0, 20, 18), (255, 255, 255, 255)), "content gone: \(px(filled0, 20, 18))")
        #expect(near(px(filled0, 20, 30), (0, 0, 0, 255)), "shadow kept: \(px(filled0, 20, 30))")

        square.fill = 1
        let normal = renderer.render(doc(40, 40, [solid(1, 1, 1), square]), scale: 1)
        #expect(near(px(normal, 20, 18), (0, 0, 0, 255)))
        #expect(near(px(normal, 20, 30), (0, 0, 0, 255)))

        square.opacity = 0.5
        let half = renderer.render(doc(40, 40, [solid(1, 1, 1), square]), scale: 1)
        #expect(near(px(half, 20, 18), (128, 128, 128, 255), 2), "\(px(half, 20, 18))")
        #expect(near(px(half, 20, 30), (128, 128, 128, 255), 2), "shadow faded too: \(px(half, 20, 30))")
    }

    // MARK: Groups and adjustments

    @Test func passThroughGroupAdjustsEverythingBelowNormalGroupOnlyItself() {
        var group = DocLayer(.group(GroupContent(children: [DocLayer(.adjustment(.invert))])), name: "Group")
        let pass = renderer.render(doc(4, 4, [solid(1, 0, 0), group]), scale: 1)
        #expect(near(px(pass, 1, 1), (0, 255, 255, 255)), "pass through inverts the red below: \(px(pass, 1, 1))")

        if case .group(var g) = group.content { g.passThrough = false; group.content = .group(g) }
        let iso = renderer.render(doc(4, 4, [solid(1, 0, 0), group]), scale: 1)
        #expect(near(px(iso, 1, 1), (255, 0, 0, 255)), "isolated group has nothing to invert: \(px(iso, 1, 1))")
    }

    @Test func adjustmentInsideAGroupOnlyTouchesTheGroup() throws {
        let blueLeft = try image(10, 20, (0, 0, 255), at: LayerTransform(x: 5, y: 10))   // left half of 20×20
        var g = GroupContent(children: [blueLeft, DocLayer(.adjustment(.invert))])
        g.passThrough = false
        let out = renderer.render(doc(20, 20, [solid(1, 0, 0), DocLayer(.group(g))]), scale: 1)
        #expect(near(px(out, 3, 10), (255, 255, 0, 255)), "blue inverted inside the group: \(px(out, 3, 10))")
        #expect(near(px(out, 16, 10), (255, 0, 0, 255)), "red outside untouched: \(px(out, 16, 10))")
    }

    @Test func adjustmentLayerMaskAndOpacity() {
        var inv = DocLayer(.adjustment(.invert))
        inv.opacity = 0.5
        let half = renderer.render(doc(4, 4, [solid(1, 1, 1), inv]), scale: 1)
        #expect(near(px(half, 1, 1), (128, 128, 128, 255), 1), "\(px(half, 1, 1))")

        inv.opacity = 1
        inv.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
        let masked = renderer.render(doc(20, 20, [solid(1, 1, 1), inv]), scale: 1)
        #expect(near(px(masked, 3, 10), (0, 0, 0, 255)))
        #expect(near(px(masked, 16, 10), (255, 255, 255, 255)))
    }

    // MARK: Clipping

    @Test func clippedLayersShowOnlyInsideTheBaseAlpha() throws {
        let base = try image(10, 10, (0, 255, 0), at: LayerTransform(x: 15, y: 15))   // 10…20 of 30×30
        var red = solid(1, 0, 0, "Clipped"); red.clipped = true
        let out = renderer.render(doc(30, 30, [solid(1, 1, 1), base, red]), scale: 1)
        #expect(near(px(out, 15, 15), (255, 0, 0, 255)), "inside the base: \(px(out, 15, 15))")
        #expect(near(px(out, 3, 3), (255, 255, 255, 255)), "outside the base: \(px(out, 3, 3))")

        // Fill 0 on the base hides the base but keeps its shape for the clipped layer (Photoshop's trick)
        var b0 = base; b0.fill = 0
        var green = solid(0, 0, 1, "Clipped"); green.clipped = true; green.opacity = 0.5
        let trick = renderer.render(doc(30, 30, [solid(1, 1, 1), b0, green]), scale: 1)
        #expect(near(px(trick, 15, 15), (128, 128, 255, 255), 2), "50% blue on transparent base over white: \(px(trick, 15, 15))")

        // the set blends with the base's opacity
        var b5 = base; b5.opacity = 0.5
        let faded = renderer.render(doc(30, 30, [solid(1, 1, 1), b5, red]), scale: 1)
        #expect(near(px(faded, 15, 15), (255, 128, 128, 255), 2), "\(px(faded, 15, 15))")

        // a hidden base hides the whole set
        var hidden = base; hidden.visible = false
        let none = renderer.render(doc(30, 30, [solid(1, 1, 1), hidden, red]), scale: 1)
        #expect(near(px(none, 15, 15), (255, 255, 255, 255)))
    }

    // MARK: Masks

    @Test func layerMaskTimesVectorMask() {
        var top = solid(0, 0, 0, "Top")
        // layer mask: left half (normalised); vector mask: top half (canvas px, unlinked)
        top.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
        var vm = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 10)))
        vm.linked = false
        top.vectorMask = vm
        let out = renderer.render(doc(20, 20, [solid(1, 1, 1), top]), scale: 1)
        #expect(near(px(out, 4, 4), (0, 0, 0, 255)), "both reveal")
        #expect(near(px(out, 15, 4), (255, 255, 255, 255)), "layer mask hides")
        #expect(near(px(out, 4, 15), (255, 255, 255, 255)), "vector mask hides")
        #expect(near(px(out, 15, 15), (255, 255, 255, 255)))

        // disabled masks reveal; inverted vector mask swaps
        var off = top; off.mask?.enabled = false; off.vectorMask?.invert = true
        let out2 = renderer.render(doc(20, 20, [solid(1, 1, 1), off]), scale: 1)
        #expect(near(px(out2, 15, 4), (255, 255, 255, 255)))
        #expect(near(px(out2, 15, 15), (0, 0, 0, 255)))

        // maskImage shows the layer mask even while disabled
        let m = renderer.maskImage(off.id, in: doc(20, 20, [solid(1, 1, 1), off]), scale: 1)
        #expect(m != nil)
        if let m { #expect(px(m, 3, 3).0 > 250 && px(m, 16, 3).0 < 5) }
    }

    @Test func linkedMaskMovesWithTheLayer() throws {
        var img = try image(20, 20, (0, 0, 0), at: LayerTransform(x: 10, y: 10))
        img.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
        let a = renderer.render(doc(40, 20, [solid(1, 1, 1), img]), scale: 1)
        #expect(near(px(a, 4, 10), (0, 0, 0, 255)) && near(px(a, 15, 10), (255, 255, 255, 255)))
        img.content.transform?.x = 30            // move right by 20: the mask comes along
        let b = renderer.render(doc(40, 20, [solid(1, 1, 1), img]), scale: 1)
        #expect(near(px(b, 24, 10), (0, 0, 0, 255)), "\(px(b, 24, 10))")
        #expect(near(px(b, 35, 10), (255, 255, 255, 255)), "\(px(b, 35, 10))")
        #expect(near(px(b, 4, 10), (255, 255, 255, 255)))
    }

    @Test func rasterMaskFromThePackage() throws {
        let w = 20, h = 20
        var g = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<(w / 2) { g[y * w + x] = 255 } }
        let grey = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                           provider: CGDataProvider(data: Data(g) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let id = try package.addMask(grey)
        var top = solid(0, 0, 0)
        top.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: id))]))
        let out = renderer.render(doc(40, 40, [solid(1, 1, 1), top]), scale: 1)   // the raster stretches over the canvas
        #expect(near(px(out, 8, 20), (0, 0, 0, 255)), "\(px(out, 8, 20))")
        #expect(near(px(out, 32, 20), (255, 255, 255, 255)), "\(px(out, 32, 20))")
    }

    @Test func masksReadOwnPixelsOnImagesAndTheCompositeBelowOtherwise() throws {
        // left half black, right half white
        let id = try package.addAsset(image: TestImages.cgImage(20, 20) { x, _ in x < 10 ? (0, 0, 0) : (255, 255, 255) }, format: .legacy)
        var img = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 20, pixelHeight: 20, transform: LayerTransform(x: 10, y: 10))))
        let bright = LayerMask(Mask(base: 0, items: [MaskItem(.add, .luminance(lo: 0.5, hi: 1, feather: 0))]))
        img.mask = bright
        let own = renderer.render(doc(20, 20, [solid(1, 0, 0), img]), scale: 1)
        #expect(near(px(own, 4, 10), (255, 0, 0, 255)), "dark half masked out: \(px(own, 4, 10))")
        #expect(near(px(own, 15, 10), (255, 255, 255, 255)))

        img.mask = nil
        var inv = DocLayer(.adjustment(.invert))
        inv.mask = bright                                       // reads the composite below: only the white half
        let below = renderer.render(doc(20, 20, [img, inv]), scale: 1)
        #expect(near(px(below, 4, 10), (0, 0, 0, 255)) && near(px(below, 15, 10), (0, 0, 0, 255)), "\(px(below, 4, 10)) \(px(below, 15, 10))")
    }

    // MARK: Placement

    @Test func scaledImageLandsWhereItsTransformSays() throws {
        // a 20×20 red image at 50%, centred on (10, 30): covers x 5…15, y 25…35 of a 40×40 canvas
        let img = try image(20, 20, (255, 0, 0), at: LayerTransform(x: 10, y: 30, scaleX: 0.5, scaleY: 0.5))
        let out = renderer.render(doc(40, 40, [img]), scale: 1)
        #expect(near(px(out, 10, 30), (255, 0, 0, 255)))
        #expect(near(px(out, 5, 25), (255, 0, 0, 255)) && near(px(out, 14, 34), (255, 0, 0, 255)))
        #expect(px(out, 4, 30).3 == 0 && px(out, 15, 30).3 == 0 && px(out, 10, 24).3 == 0 && px(out, 10, 35).3 == 0)
        #expect(px(out, 30, 10).3 == 0)

        // the same at half the render scale
        let small = renderer.render(doc(40, 40, [img]), scale: 0.5)
        #expect(small.extent.size == CGSize(width: 20, height: 20))
        #expect(near(px(small, 5, 15), (255, 0, 0, 255)) && px(small, 15, 5).3 == 0)
    }

    @Test func rotationAndFlip() throws {
        // a 20×10 image: left half red, right half blue; flipped horizontally the blue is on the left
        let id = try package.addAsset(image: TestImages.cgImage(20, 10) { x, _ in x < 10 ? (255, 0, 0) : (0, 0, 255) }, format: .legacy)
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 20, pixelHeight: 10, transform: LayerTransform(x: 20, y: 20, scaleX: -1))))
        let flipped = renderer.render(doc(40, 40, [l]), scale: 1)
        #expect(near(px(flipped, 13, 20), (0, 0, 255, 255)) && near(px(flipped, 26, 20), (255, 0, 0, 255)))
        // 90° clockwise: the left (red) end ends up at the top
        l.content.transform = LayerTransform(x: 20, y: 20, rotation: 90)
        let turned = renderer.render(doc(40, 40, [l]), scale: 1)
        #expect(near(px(turned, 20, 13), (255, 0, 0, 255)), "\(px(turned, 20, 13))")
        #expect(near(px(turned, 20, 26), (0, 0, 255, 255)), "\(px(turned, 20, 26))")
        #expect(px(turned, 13, 20).3 == 0)
    }

    // MARK: Drawn content

    @Test func gradientFillRunsBottomToTopAt90() {
        var g = GradientFill()            // black → white, 90°
        g.style = .linear
        let out = renderer.render(doc(10, 100, [DocLayer(.fill(FillContent(.gradient(g))))]), scale: 1)
        #expect(px(out, 5, 98).0 < 8, "bottom is the first stop")
        #expect(px(out, 5, 1).0 > 247, "top is the last stop")
        #expect(abs(px(out, 5, 50).0 - 128) <= 4, "\(px(out, 5, 50))")
        g.reverse = true
        let rev = renderer.render(doc(10, 100, [DocLayer(.fill(FillContent(.gradient(g))))]), scale: 1)
        #expect(px(rev, 5, 98).0 > 247)
    }

    @Test func paintStrokesAndErase() {
        let canvas = DocCanvas(width: 40, height: 40)
        var p = PaintContent(width: 40, height: 40, transform: .centred(in: canvas))
        let line = BrushStroke(points: [CurvePoint(0.1, 0.5), CurvePoint(0.9, 0.5)], size: 0.2, hardness: 1)
        p.items = [.stroke(PaintStroke(stroke: line, color: RGB(1, 0, 0))),
                   .stroke(PaintStroke(stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.3, hardness: 1), color: .black, erase: true))]
        let out = renderer.render(doc(40, 40, [DocLayer(.paint(p))]), scale: 1)
        #expect(near(px(out, 10, 20), (255, 0, 0, 255)), "\(px(out, 10, 20))")
        #expect(px(out, 20, 20).3 == 0, "erased in the middle")
        #expect(px(out, 10, 5).3 == 0)
    }

    @Test func shapeFillAndStroke() {
        var s = ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 20)), fill: FillContent(.solid(RGB(0, 0, 1))),
                             transform: LayerTransform(x: 20, y: 20))
        var st = ShapeStroke(); st.color = RGB(1, 0, 0); st.width = 4; st.alignment = .outside
        s.stroke = st
        let out = renderer.render(doc(40, 40, [DocLayer(.shape(s))]), scale: 1)
        #expect(near(px(out, 20, 20), (0, 0, 255, 255)))
        #expect(near(px(out, 8, 20), (255, 0, 0, 255)), "stroke outside the 10…30 box: \(px(out, 8, 20))")
        #expect(px(out, 3, 20).3 == 0)
    }

    @Test func textRenders() {
        var run = TextRun("HHHH"); run.size = 30; run.color = RGB(0, 0, 0)
        let t = TextContent(runs: [run], transform: LayerTransform(x: 100, y: 50))
        let d = PhotonDocument(canvas: DocCanvas(width: 200, height: 100, ppi: 72), layers: [solid(1, 1, 1), DocLayer(.text(t))])
        let size = DocumentRenderer.contentSize(of: d.layers[1], in: d)
        #expect(size.width > 60 && size.height > 25)
        let out = renderer.render(d, scale: 1)
        var dark = 0
        for x in stride(from: 50, to: 150, by: 1) where px(out, x, 50).0 < 60 { dark += 1 }
        #expect(dark > 10, "glyph strokes across the middle line")
        #expect(near(px(out, 5, 5), (255, 255, 255, 255)))
    }

    // MARK: Subsets and caching

    @Test func renderLayersEqualsCompositeForAllLayers() throws {
        let img = try image(20, 20, (30, 160, 90), at: LayerTransform(x: 15, y: 12, scaleX: 0.75, scaleY: 0.75, rotation: 10))
        var mul = solid(0.8, 0.5, 0.2); mul.blend = .multiply; mul.opacity = 0.7
        var clip = solid(0, 0, 1); clip.clipped = true; clip.opacity = 0.6
        var curves = Curves(); curves.rgb = [CurvePoint(0, 0), CurvePoint(128, 170), CurvePoint(255, 255)]
        let group = DocLayer(.group(GroupContent(children: [DocLayer(.adjustment(.curves(curves))), mul])))
        let d = doc(30, 24, [solid(0.9, 0.9, 0.85), img, clip, group])
        let all = Set(d.allLayers.map(\.id))
        #expect(samePixels(renderer.render(d, scale: 1), renderer.render(d, layers: all, scale: 1)) <= 1)

        // merge down of two layers equals compositing just those two
        let two = renderer.render(d, layers: [d.layers[0].id, d.layers[1].id], scale: 1)
        let manual = renderer.render(doc(30, 24, [d.layers[0], d.layers[1]]), scale: 1)
        #expect(samePixels(two, manual) <= 1)
    }

    @Test func cachedRendersMatchFreshOnes() throws {
        // an asymmetric picture, so a flipped cache would show
        let id = try package.addAsset(image: TestImages.cgImage(30, 20) { x, y in (UInt8(x * 8), UInt8(y * 12), 40) }, format: .legacy)
        let img = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 30, pixelHeight: 20, transform: LayerTransform(x: 15, y: 10))))
        var adj = DocLayer(.adjustment(.exposure(ExposureAdjust())))
        var d = doc(30, 20, [solid(1, 1, 1), img, solid(0, 0, 0), adj])
        d.layers[2].opacity = 0.2
        for ev in [0.0, 0.3, 0.6, 0.6, 0.9] {           // dragging the top layer: the composite below is reused
            adj.content = .adjustment(.exposure({ var e = ExposureAdjust(); e.exposure = ev; return e }()))
            d.layers[3] = adj
            let cached = renderer.render(d, scale: 1)
            let fresh = DocumentRenderer(package: package).render(d, scale: 1)
            #expect(samePixels(cached, fresh) <= 1, "ev \(ev)")
        }
        #expect(renderer.cache.prefixResumes >= 2, "the composite below the edited layer was reused")
        #expect(renderer.cache.developRuns == 1)
        // moving the image re-uses its developed raster and still lands right
        d.layers[1].content.transform = LayerTransform(x: 10, y: 10)
        #expect(samePixels(renderer.render(d, scale: 1), DocumentRenderer(package: package).render(d, scale: 1)) <= 1)
        #expect(renderer.cache.developRuns == 1, "moving never re-develops")
        // a scale within the same bucket doesn't either; a smaller bucket does, once
        d.layers[1].content.transform = LayerTransform(x: 10, y: 10, scaleX: 0.9, scaleY: 0.9)
        _ = renderer.render(d, scale: 1)
        #expect(renderer.cache.developRuns == 1)
        d.layers[1].content.transform = LayerTransform(x: 10, y: 10, scaleX: 0.3, scaleY: 0.3)
        _ = renderer.render(d, scale: 1); _ = renderer.render(d, scale: 1)
        #expect(renderer.cache.developRuns == 2)
    }

    /// When memory is short macOS empties NSCache and drops whatever goes in next. A drag must
    /// still not develop the photo again on every step.
    @Test func lowMemoryDoesntRedevelopThePhotoOnEveryStep() throws {
        let img = try image(30, 20, (200, 40, 40), at: LayerTransform(x: 15, y: 10))
        var adj = DocLayer(.adjustment(.exposure(ExposureAdjust())))
        var d = doc(30, 20, [solid(1, 1, 1), img, adj])
        for ev in [0.0, 0.2, 0.4, 0.6, 0.8] {
            adj.content = .adjustment(.exposure({ var e = ExposureAdjust(); e.exposure = ev; return e }()))
            d.layers[2] = adj
            _ = TestImages.pixels(renderer.render(d, scale: 1))
            renderer.cache.developed.dropLikeLowMemory()
            renderer.cache.drawn.dropLikeLowMemory()
            renderer.cache.prefixes.dropLikeLowMemory()
            renderer.cache.sources.dropLikeLowMemory()
        }
        #expect(renderer.cache.developRuns == 1)
        #expect(renderer.cache.prefixResumes >= 2)
    }

    @Test func theWorkingSetKeepsTheNewestWithinItsLimits() {
        let c = WorkingSetCache<NSString, NSNumber>(keepCount: 3, keepCost: 100)
        func has(_ k: String) -> Bool { c.object(forKey: k as NSString) != nil }
        for (k, cost) in [("a", 40), ("b", 40)] { c.setObject(1, forKey: k as NSString, cost: cost) }
        #expect(has("a"))                                        // used last, so b is the oldest
        c.setObject(1, forKey: "c", cost: 40)                     // 120 > 100
        c.dropLikeLowMemory()
        #expect(has("a") && has("c") && !has("b"))
        c.setObject(1, forKey: "huge", cost: 5000)
        c.dropLikeLowMemory()
        #expect(has("huge") && !has("a") && !has("c"), "over the limit, only the newest is kept")
        for k in ["1", "2", "3", "4"] { c.setObject(1, forKey: k as NSString) }
        c.dropLikeLowMemory()
        #expect(!has("huge") && !has("1") && has("2") && has("3") && has("4"))
        c.removeAllObjects()
        #expect(!has("4"))
    }

    @Test func rendersConcurrentlyOffTheMainThread() throws {
        let img = try image(30, 20, (200, 40, 40), at: LayerTransform(x: 20, y: 15, scaleX: 0.8, scaleY: 0.8, rotation: 5))
        var adj = DocLayer(.adjustment(.invert)); adj.opacity = 0.3
        let d = doc(40, 30, [solid(1, 1, 1), img, adj])
        let reference = DocumentRenderer(package: package).render(d, scale: 0.5)
        let r = renderer
        let results = UnsafeMutableBufferPointer<Int>.allocate(capacity: 8)
        defer { results.deallocate() }
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            results[i] = samePixels(r.render(d, scale: 0.5), reference)
        }
        #expect(results.allSatisfy { $0 <= 1 })
    }

    @Test func thumbnailsFitTheirEdge() throws {
        let img = try image(40, 20, (255, 0, 0), at: LayerTransform(x: 20, y: 10))
        let d = doc(40, 20, [solid(0, 0, 1), img, DocLayer(.adjustment(.invert))])
        let t = renderer.thumbnail(d.layers[1].id, in: d, maxEdge: 16)
        #expect(t?.width == 16 && t?.height == 8)
        #expect(renderer.thumbnail(d.layers[0].id, in: d, maxEdge: 10)?.width == 10)
        #expect(renderer.thumbnail(d.layers[2].id, in: d, maxEdge: 10) == nil)
    }

    @Test func bucketsStepBySquareRootOfTwo() {
        #expect(DocumentRenderer.bucket(1.3) == 1)
        #expect(DocumentRenderer.bucket(0.5) == 0.5)
        #expect(abs(DocumentRenderer.bucket(0.6) - 0.7071) < 0.001)
        #expect(DocumentRenderer.bucket(0.25) == 0.25)
    }
}
