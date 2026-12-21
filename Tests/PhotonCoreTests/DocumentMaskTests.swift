import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

struct DocumentMaskTests {
    let canvas = DocCanvas(width: 600, height: 400)

    /// A 200×100 image layer, doubled and turned 90° clockwise, centred at (300, 200).
    func imageLayer(rotation: Double = 90, scale: Double = 2) -> DocLayer {
        DocLayer(.image(ImageContent(assetID: "a.png", pixelWidth: 200, pixelHeight: 100,
                                     transform: LayerTransform(x: 300, y: 200, scaleX: scale, scaleY: scale, rotation: rotation))))
    }

    func close(_ a: CGPoint, _ b: CGPoint, _ tol: CGFloat = 1e-6) -> Bool { abs(a.x - b.x) < tol && abs(a.y - b.y) < tol }

    /// Red value of a CI mask (y-up) at a canvas px (top-left origin).
    func sample(_ img: CIImage, _ p: CGPoint, canvasHeight: CGFloat) -> Double {
        var px = [UInt8](repeating: 0, count: 4)
        let ci = CGRect(x: floor(p.x), y: floor(canvasHeight - p.y - 1), width: 1, height: 1)
        MaskRaster.ctx.render(img, toBitmap: &px, rowBytes: 4, bounds: ci, format: .RGBA8, colorSpace: nil)
        return Double(px[0]) / 255
    }

    @Test func linkedMaskLivesInTheLayersContent() {
        let space = DocumentMaskSpace(layer: imageLayer(), canvas: canvas)
        #expect(!space.isCanvas)
        #expect(space.size == CGSize(width: 200, height: 100))
        // the content's centre is the transform's centre
        #expect(close(space.normalised(CGPoint(x: 300, y: 200)), CGPoint(x: 0.5, y: 0.5)))
        // turned 90° clockwise and doubled: the content's top-left lands at (400, 0)
        #expect(close(space.canvasPoint(CGPoint(x: 0, y: 0)), CGPoint(x: 400, y: 0)))
        #expect(close(space.normalised(CGPoint(x: 400, y: 0)), .zero))
        // right along the content's top edge goes down the canvas
        #expect(close(space.canvasPoint(CGPoint(x: 1, y: 0)), CGPoint(x: 400, y: 400)))
    }

    @Test func strokesMapFromCanvasToLayerSpaceAndBack() {
        let space = DocumentMaskSpace(layer: imageLayer(rotation: 30, scale: 1.5), canvas: canvas)
        let pts = [CGPoint(x: 280, y: 190), CGPoint(x: 310, y: 215), CGPoint(x: 340, y: 160)]
        let s = space.stroke(pts, diameter: 30, hardness: 0.8, opacity: 0.5)
        // 30 canvas px at 1.5× is 20 content px, a tenth of the 200 px width
        #expect(abs(s.size - 0.1) < 1e-9)
        #expect(s.hardness == 0.8 && s.opacity == 0.5)
        for (p, q) in zip(pts, s.points) {
            #expect(close(space.canvasPoint(CGPoint(x: q.x, y: q.y)), p, 1e-6))
        }
        // an unlinked mask uses the canvas
        var l = imageLayer()
        l.mask = LayerMask(Mask(), linked: false)
        let c = DocumentMaskSpace(layer: l, canvas: canvas)
        #expect(c.isCanvas)
        #expect(close(c.normalised(CGPoint(x: 300, y: 100)), CGPoint(x: 0.5, y: 0.25)))
        #expect(abs(c.strokeSize(diameter: 60) - 0.1) < 1e-9)
        // full-canvas kinds always use the canvas
        #expect(DocumentMaskSpace(layer: DocLayer(.adjustment(.invert)), canvas: canvas).isCanvas)
    }

    @Test func linkedMaskRendersWhereItWasPainted() throws {
        var layer = imageLayer()
        let space = DocumentMaskSpace(layer: layer, canvas: canvas)
        // hide the whole layer, then paint back a dot at canvas (300, 120)
        let dot = space.stroke([CGPoint(x: 300, y: 120)], diameter: 40, hardness: 1)
        layer.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .stroke(dot))]))
        let img = DocumentMasks.render(layer.mask!, layer: layer, canvas: canvas, scale: 1, base: nil, package: nil)
        #expect(img.extent == CGRect(x: 0, y: 0, width: 600, height: 400))
        #expect(sample(img, CGPoint(x: 300, y: 120), canvasHeight: 400) > 0.9)       // painted
        #expect(sample(img, CGPoint(x: 300, y: 260), canvasHeight: 400) < 0.1)       // inside the layer, hidden
        #expect(sample(img, CGPoint(x: 50, y: 200), canvasHeight: 400) > 0.9)        // outside the layer: reveals
        // rendered whole (not pixel by pixel), outside the layer still reveals: Core Image moves
        // the transform into the mask's kernels, which are opaque black outside their extent
        let cg = try #require(MaskRaster.cgImage(img))
        let whole = MaskRaster.ciImage(cg)
        #expect(sample(whole, CGPoint(x: 5, y: 5), canvasHeight: 400) > 0.9)
        #expect(sample(whole, CGPoint(x: 595, y: 395), canvasHeight: 400) > 0.9)
        #expect(sample(whole, CGPoint(x: 300, y: 120), canvasHeight: 400) > 0.9)
        #expect(sample(whole, CGPoint(x: 300, y: 260), canvasHeight: 400) < 0.1)
        // at half scale the dot is still in the same place on the canvas
        let half = DocumentMasks.render(layer.mask!, layer: layer, canvas: canvas, scale: 0.5, base: nil, package: nil)
        #expect(sample(half, CGPoint(x: 150, y: 60), canvasHeight: 200) > 0.9)
        #expect(sample(half, CGPoint(x: 150, y: 130), canvasHeight: 200) < 0.1)
    }

    @Test func frozenRasterRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mask-\(UUID().uuidString).photon")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pkg = DocumentPackage(directory: dir)
        // a left-to-right ramp, 256 px wide
        let ramp = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 255, y: 0),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0), "inputColor1": CIColor(red: 1, green: 1, blue: 1),
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 256, height: 64))
        let id = try pkg.freezeMask(ramp)
        #expect(FileManager.default.fileExists(atPath: pkg.maskURL(id).path))
        let back = try #require(pkg.maskImage(id))
        #expect(back.extent.size == CGSize(width: 256, height: 64))
        for x in [10, 64, 128, 200, 250] {
            let a = sample(ramp, CGPoint(x: x, y: 10), canvasHeight: 64), b = sample(back, CGPoint(x: x, y: 10), canvasHeight: 64)
            #expect(abs(a - b) < 2.0 / 255, "x \(x): \(a) vs \(b)")
        }
        // a .raster item renders the stored values, stretched over the mask's extent
        let m = Mask(base: 0, items: [MaskItem(.add, .raster(id: id))])
        let base = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 512, height: 128))
        let r = MaskRenderer.render(m, base: base, subject: nil, rasters: { pkg.maskImage($0) })
        #expect(abs(sample(r, CGPoint(x: 256, y: 64), canvasHeight: 128) - 0.5) < 0.03)
        // the document keeps it, with its recipe, through JSON and garbage collection
        var layer = DocLayer(.adjustment(.invert))
        var lm = LayerMask(m)
        lm.recipes[id] = .object(x: 0.1, y: 0.2, w: 0.3, h: 0.4)
        layer.mask = lm
        let doc = PhotonDocument(canvas: canvas, layers: [layer])
        let decoded = try JSONDecoder().decode(PhotonDocument.self, from: DocumentPackage.encode(doc))
        #expect(decoded == doc)
        #expect(decoded.layers[0].mask?.recipes[id] == .object(x: 0.1, y: 0.2, w: 0.3, h: 0.4))
        pkg.collectGarbage(keeping: doc)
        #expect(FileManager.default.fileExists(atPath: pkg.maskURL(id).path))
    }

    @Test func layerMaskDecodesLeniently() throws {
        let json = #"{"mask":{"base":0,"items":[],"invert":false,"density":1}}"#
        let lm = try JSONDecoder().decode(LayerMask.self, from: Data(json.utf8))
        #expect(lm.enabled && lm.linked && lm.feather == 0 && lm.recipes.isEmpty && lm.mask.base == 0)
    }

    @Test func brushColoursPaintGrey() {
        #expect(DocumentMasks.paint(.white) == (.add, 1))
        #expect(DocumentMasks.paint(.black) == (.subtract, 1))
        let g = DocumentMasks.paint(RGB(0.25, 0.25, 0.25))
        #expect(g.op == .subtract && abs(g.strength - 0.75) < 1e-9)
    }

    @Test func gradientRunsForegroundToBackground() {
        // black → white on a fresh mask: hidden at the start, revealed at the end, like Photoshop
        var m = Mask()
        let space = DocumentMaskSpace(canvas: canvas)
        DocumentMasks.appendGradient(space.linear(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 600, y: 0)),
                                     foreground: .black, background: .white, to: &m)
        let base = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 600, height: 400))
        let img = MaskRenderer.render(m, base: base, subject: nil)
        #expect(sample(img, CGPoint(x: 2, y: 200), canvasHeight: 400) < 0.05)
        #expect(sample(img, CGPoint(x: 597, y: 200), canvasHeight: 400) > 0.95)
        // white → black: the other way round
        var w = Mask()
        DocumentMasks.appendGradient(space.linear(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 600, y: 0)),
                                     foreground: .white, background: .black, to: &w)
        let img2 = MaskRenderer.render(w, base: base, subject: nil)
        #expect(sample(img2, CGPoint(x: 2, y: 200), canvasHeight: 400) > 0.95)
        #expect(sample(img2, CGPoint(x: 597, y: 200), canvasHeight: 400) < 0.05)
    }

    @Test func frozenMasksAndRemoveFillsRenderThroughTheCompositor() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fill-\(UUID().uuidString).photon")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pkg = DocumentPackage(directory: dir)
        let canvas = DocCanvas(width: 100, height: 100)
        // a frozen mask: the left half revealed
        let half = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
            .composited(over: CIImage(color: .black)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let id = try pkg.freezeMask(half)
        var inv = DocLayer(.adjustment(.invert))
        inv.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: id))]))
        // a Remove fill in the top right
        let red = TestImages.cgImage(10, 10) { _, _ in (255, 0, 0) }
        let file = try pkg.addAsset(image: red, format: .legacy)
        let retouch = DocLayer(.adjustment(.retouch(Retouch(strokes: [], fills: [FillPatch(file: file, x: 0.5, y: 0, w: 0.5, h: 0.5, engine: "test")]))))
        let doc = PhotonDocument(canvas: canvas, layers: [DocLayer(.fill(FillContent(.solid(RGB(0, 0, 0))))), inv, retouch])
        let r = DocumentRenderer(package: pkg)
        let m = try #require(r.maskImage(inv.id, in: doc, scale: 1))
        #expect(sample(m, CGPoint(x: 20, y: 50), canvasHeight: 100) > 0.95)
        #expect(sample(m, CGPoint(x: 80, y: 50), canvasHeight: 100) < 0.05)
        let out = r.render(doc, scale: 1)
        var px = [UInt8](repeating: 0, count: 4)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        func at(_ x: CGFloat, _ y: CGFloat) -> [UInt8] {
            DocumentRenderer.context.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: 100 - y - 1, width: 1, height: 1),
                                            format: .RGBA8, colorSpace: srgb)
            return px
        }
        #expect(at(20, 80)[0] > 240)                          // inverted black, where the mask reveals
        #expect(at(80, 80)[0] < 15)                           // left black where it hides
        #expect(at(75, 25)[0] > 200 && at(75, 25)[1] < 50)    // the fill
    }
}
