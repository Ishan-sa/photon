import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Link / Unlink keep a mask where it is on the canvas; masks from canvas paths; Apply Layer Mask.
struct DocumentRenderMaskLinkTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Link.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    let canvas = DocCanvas(width: 80, height: 40)

    func white() -> DocLayer { DocLayer(.fill(FillContent(.solid(.white))), name: "Paper") }

    /// A 40×20 black pixel layer centred at (20, 20): covers x 0…40, y 10…30.
    func blackPaint(at t: LayerTransform = LayerTransform(x: 20, y: 20)) -> DocLayer {
        var p = PaintContent(width: 40, height: 20, transform: t)
        p.items = [.fill(PaintFill(color: .black, area: Mask()))]
        return DocLayer(.paint(p), name: "Black")
    }

    func grey(_ img: CIImage, _ x: Int, _ y: Int) -> Int {
        let p = TestImages.pixels(img)
        let v = Double(p.p[(y * p.w + x) * 4])
        let s = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
        return Int((min(max(s, 0), 1) * 255).rounded())
    }

    func maxDiff(_ a: CIImage, _ b: CIImage) -> Int {
        let p = TestImages.pixels(a).p, q = TestImages.pixels(b).p
        guard p.count == q.count else { return Int.max }
        return zip(p, q).map { Int((abs($0 - $1) * 255).rounded()) }.max() ?? 0
    }

    /// Share of pixels that differ by more than `tol` (edges resample differently between spaces).
    func changed(_ a: CIImage, _ b: CIImage, tol: Int = 40) -> Double {
        let p = TestImages.pixels(a).p, q = TestImages.pixels(b).p
        guard p.count == q.count else { return 1 }
        var n = 0
        for i in stride(from: 0, to: p.count, by: 4) where Int((abs(p[i] - q[i]) * 255).rounded()) > tol { n += 1 }
        return Double(n) / Double(p.count / 4)
    }

    func render(_ layers: [DocLayer]) -> CIImage {
        renderer.render(PhotonDocument(canvas: canvas, layers: layers), scale: 1)
    }

    @Test func unlinkingKeepsTheMaskInPlaceThenItStaysWhenTheLayerMoves() throws {
        var l = blackPaint(at: LayerTransform(x: 20, y: 20, scaleX: 1, scaleY: 1, rotation: 0))
        // left half of the content, a soft radial and a stroke, all in content space
        var m = Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))])
        m.items.append(MaskItem(.add, .radial(cx: 0.75, cy: 0.5, rx: 0.1, ry: 0.2, feather: 0.3)))
        m.items.append(MaskItem(.subtract, .stroke(BrushStroke(points: [CurvePoint(0.1, 0.1), CurvePoint(0.4, 0.1)], size: 0.05, hardness: 1))))
        l.mask = LayerMask(m)
        let doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        let before = render(doc.layers)
        #expect(grey(before, 5, 20) < 5 && grey(before, 35, 20) > 250)

        var u = l
        try DocumentMaskOps.setMaskLinked(false, layer: &u, in: doc, package: package)
        #expect(u.mask?.linked == false)
        let after = render([white(), u])
        #expect(maxDiff(before, after) <= 3, "\(maxDiff(before, after))")

        // moved right by 40: the unlinked mask stays over x 0…20, so nothing of the layer shows
        var moved = u
        moved.content.transform?.x = 60
        let away = render([white(), moved])
        #expect(grey(away, 45, 20) > 250 && grey(away, 75, 20) > 250, "\(grey(away, 45, 20))")

        // and linking again round-trips
        var back = u
        try DocumentMaskOps.setMaskLinked(true, layer: &back, in: doc, package: package)
        #expect(maxDiff(before, render([white(), back])) <= 3)
        // a no-op when already in that state
        var same = l
        try DocumentMaskOps.setMaskLinked(true, layer: &same, in: doc, package: package)
        #expect(same == l)
    }

    @Test func rotatedAndScaledLayersConvertToo() throws {
        var l = blackPaint(at: LayerTransform(x: 40, y: 20, scaleX: 1.5, scaleY: 1.5, rotation: 30))
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.ellipse(in: CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.8))))]))
        var vm = VectorMask(path: .rectangle(CGRect(x: 5, y: 2, width: 30, height: 14)))
        vm.feather = 0
        l.vectorMask = vm
        let doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        let before = render(doc.layers)
        var u = l
        try DocumentMaskOps.setMaskLinked(false, layer: &u, in: doc, package: package)
        try DocumentMaskOps.setVectorMaskLinked(false, layer: &u, in: doc)
        #expect(u.vectorMask?.linked == false)
        let a = render([white(), u])
        #expect(changed(before, a) < 0.02, "\(changed(before, a))")
        try DocumentMaskOps.setVectorMaskLinked(true, layer: &u, in: doc)
        let b = render([white(), u])
        #expect(changed(before, b) < 0.02, "\(changed(before, b))")
        #expect(throws: DocumentMaskOps.MaskError.self) { var x = white(); try DocumentMaskOps.setMaskLinked(false, layer: &x, in: doc, package: nil) }
    }

    @Test func frozenRastersKeepTheirPlaceInTheNewSpace() throws {
        // a 40×20 raster in content space: left half white
        let w = 40, h = 20
        var g = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<(w / 2) { g[y * w + x] = 255 } }
        let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: CGDataProvider(data: Data(g) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let id = try package.addMask(cg)
        var l = blackPaint()
        var lm = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: id))]))
        lm.recipes = [id: .object(x: 0.1, y: 0.1, w: 0.5, h: 0.5)]
        l.mask = lm
        let doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        let before = render(doc.layers)
        var u = l
        try DocumentMaskOps.setMaskLinked(false, layer: &u, in: doc, package: package)
        guard case .raster(let newID) = u.mask?.mask.items.first?.shape else { Issue.record("no raster"); return }
        #expect(newID != id)
        // the same file, placed where the layer had it: nothing is redrawn, and linking again gives the mask back
        #expect(MaskRasterPlacement.file(newID) == id)
        #expect(FileManager.default.fileExists(atPath: package.maskURL(MaskRasterPlacement.file(newID)).path))
        var again = u
        try DocumentMaskOps.setMaskLinked(true, layer: &again, in: PhotonDocument(canvas: canvas, layers: [white(), u]), package: package)
        #expect(again.mask?.mask == lm.mask)
        // the recipe followed: x 0.1 of the content (40 wide at x 0) is canvas x 4 → 4/80
        if case .object(let x, _, let ww, _)? = u.mask?.recipes[newID] {
            #expect(abs(x - 0.05) < 1e-6 && abs(ww - 0.25) < 1e-6)
        } else { Issue.record("recipe lost") }
        let after = render([white(), u])
        #expect(maxDiff(before, after) <= 8, "\(maxDiff(before, after))")
        #expect(grey(after, 5, 20) < 5 && grey(after, 35, 20) > 250)
    }

    @Test func masksFromCanvasPathsLandInTheLayersSpace() {
        let l = blackPaint(at: LayerTransform(x: 40, y: 20, scaleX: 2, scaleY: 2))   // covers the canvas
        var x = l
        x.mask = DocumentMaskOps.mask(revealing: [.rectangle(CGRect(x: 10, y: 5, width: 20, height: 10))], layer: l,
                                      in: PhotonDocument(canvas: canvas, layers: [white(), l]))
        // canvas 10,5 20×10 → content (10−0)/2… = 5,2.5 10×5 of 40×20 → normalised 0.125,0.125 0.25×0.25
        if case .path(let p)? = x.mask?.mask.items.first?.shape {
            let b = p.bounds
            #expect(abs(b.minX - 0.125) < 1e-9 && abs(b.minY - 0.125) < 1e-9 && abs(b.width - 0.25) < 1e-9)
        } else { Issue.record("no path item") }
        let out = render([white(), x])
        #expect(grey(out, 20, 10) < 5 && grey(out, 5, 10) > 250 && grey(out, 20, 20) > 250)
    }

    @Test func applyBakesThePixelLayersMask() throws {
        var l = blackPaint()
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
        l.opacity = 0.5
        var doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        let before = renderer.render(doc, scale: 1)
        try DocumentMaskOps.apply(l.id, in: &doc, renderer: renderer)
        let a = try #require(doc.layer(l.id))
        #expect(a.mask == nil && a.opacity == 0.5)
        guard case .paint(let p) = a.content else { Issue.record("not paint"); return }
        #expect(p.bitmapAssetID != nil && p.width == 40 && p.height == 20 && p.transform == l.content.transform)     // the layer's own pixels, where they were
        #expect(maxDiff(before, renderer.render(doc, scale: 1)) <= 2)

        // Photoshop's refusals
        var img = DocLayer(.image(ImageContent(assetID: "x.png", pixelWidth: 4, pixelHeight: 4, transform: .centred(in: canvas))))
        img.mask = LayerMask()
        var adj = DocLayer(.adjustment(.invert)); adj.mask = LayerMask()
        for bad in [img, adj, blackPaint()] {
            var d = PhotonDocument(canvas: canvas, layers: [bad])
            #expect(throws: DocumentMaskOps.MaskError.self) { try DocumentMaskOps.apply(bad.id, in: &d, renderer: renderer) }
        }
    }
}
