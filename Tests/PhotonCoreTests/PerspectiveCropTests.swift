import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Perspective Crop: the corners, the size, and what happens to every kind of layer.
struct PerspectiveCropTests {
    /// A tilted painting on a 600 × 400 canvas.
    let quad = [CGPoint(x: 150, y: 80), CGPoint(x: 460, y: 130), CGPoint(x: 440, y: 330), CGPoint(x: 170, y: 350)]

    // MARK: Corners

    @Test func cornersInAnyOrder() throws {
        for order in [[0, 1, 2, 3], [2, 0, 3, 1], [3, 2, 1, 0], [1, 3, 0, 2]] {
            #expect(PerspectiveCrop.ordered(order.map { quad[$0] }) == quad)
        }
        #expect(PerspectiveCrop.ordered([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 3, y: 3), CGPoint(x: 0, y: 10)]) == nil)   // a dent
        #expect(PerspectiveCrop.ordered([.zero, .zero, CGPoint(x: 9, y: 9), CGPoint(x: 0, y: 9)]) == nil)
        #expect(PerspectiveCrop.ordered([CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 0), CGPoint(x: 9, y: 0), CGPoint(x: 20, y: 0)]) == nil)
        #expect(!PerspectiveCrop.isUsable([.zero, CGPoint(x: CGFloat.nan, y: 0), CGPoint(x: 9, y: 9), CGPoint(x: 0, y: 9)]))
    }

    @Test func theCornersLandOnTheCanvassCorners() throws {
        let n = PerspectiveCrop.naturalSize(quad)
        #expect(n.width == 314 && n.height == 271)
        let H = try #require(PerspectiveCrop.map(quad, to: n))
        for (p, c) in zip(quad, [CGPoint(x: 0, y: 0), CGPoint(x: n.width, y: 0), CGPoint(x: n.width, y: n.height), CGPoint(x: 0, y: n.height)]) {
            let q = try #require(H.map(p))
            #expect(hypot(q.x - c.x, q.y - c.y) < 1e-6)
        }
    }

    @Test func aSideMovesInPerspective() throws {
        let n = try #require(PerspectiveCrop.movingSide(1, of: quad, through: CGPoint(x: 500, y: 220)))
        #expect(n[0] == quad[0] && n[3] == quad[3] && PerspectiveCrop.isUsable(n))
        func off(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { abs((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / hypot(b.x - a.x, b.y - a.y) }
        #expect(off(n[1], quad[0], quad[1]) < 1e-6 && off(n[2], quad[3], quad[2]) < 1e-6)      // along the sides beside it
        #expect(off(CGPoint(x: 500, y: 220), n[1], n[2]) < 1e-6)
        #expect(PerspectiveCrop.movingSide(1, of: quad, through: CGPoint(x: 100, y: 220)) == nil)  // past the side across from it
    }

    // MARK: Pictures

    private func package() throws -> DocumentPackage {
        let d = TestImages.dir().appendingPathComponent("persp-\(UUID().uuidString).photondoc")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return DocumentPackage(directory: d)
    }

    /// Smooth colour everywhere, so a place can be told from its colour.
    private func pixels(_ pkg: DocumentPackage, _ w: Int = 600, _ h: Int = 400) throws -> DocLayer {
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let p = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<h { for x in 0..<w {
            let i = y * w * 4 + x * 4
            p[i] = UInt8(30 + 190 * x / w); p[i + 1] = UInt8(30 + 190 * y / h); p[i + 2] = UInt8(120 + 60 * (x + y) / (w + h)); p[i + 3] = 255
        } }
        let img = try #require(ctx.makeImage())
        return DocLayer(LayerBaking.content(try pkg.addAsset(image: img, format: DocCanvas(width: w, height: h).pixelFormat), CGRect(x: 0, y: 0, width: w, height: h)), name: "Px")
    }

    private func colour(_ doc: PhotonDocument, _ pkg: DocumentPackage, at p: CGPoint) -> [Double] {
        let img = DocumentRenderer(package: pkg).render(doc, scale: 1)
        var px = [Float](repeating: 0, count: 4)
        DocumentRenderer.context.render(img, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: floor(p.x), y: doc.size.height - floor(p.y) - 1, width: 1, height: 1),
                                        format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return px.map(Double.init)
    }

    /// The same places of the picture have the same colours before and after.
    private func compare(_ old: PhotonDocument, _ r: PerspectiveCrop.Result, _ pkg: DocumentPackage, within e: Double = 0.02, _ note: String = "") throws {
        let back = r.map.inverse()
        for u in [0.12, 0.35, 0.5, 0.72, 0.9] { for v in [0.1, 0.4, 0.63, 0.88] {
            let q = CGPoint(x: (r.doc.size.width * u).rounded() + 0.5, y: (r.doc.size.height * v).rounded() + 0.5), p = try #require(back.map(q))
            let a = colour(old, pkg, at: p), b = colour(r.doc, pkg, at: q)
            #expect(zip(a, b).allSatisfy { abs($0 - $1) <= e }, "\(note) \(u),\(v): \(a) → \(b)")
        } }
    }

    @Test func whatsInsideFillsTheCanvasAndTheRestIsStillThere() throws {
        let pkg = try package()
        var d = PhotonDocument(canvas: DocCanvas(width: 600, height: 400, ppi: 300))
        d.layers = [try pixels(pkg)]
        let r = try PerspectiveCrop(quad).apply(to: d, renderer: DocumentRenderer(package: pkg))
        #expect(r.doc.canvas.width == 314 && r.doc.canvas.height == 271 && r.doc.canvas.ppi == 300 && r.rasterized.isEmpty)
        try compare(d, r, pkg)
        // nothing was thrown away: the whole picture is still in the layer
        let l = r.doc.layers[0], b = try #require(DocumentRenderer.bounds(of: l, in: r.doc))
        #expect(b.minX < -50 && b.maxX > 364 && b.minY < -50 && b.maxY > 321)
    }

    @Test func aSizeAndAResolutionResample() throws {
        let pkg = try package()
        var d = PhotonDocument(canvas: DocCanvas(width: 600, height: 400, ppi: 72))
        d.layers = [try pixels(pkg)]
        let r = try PerspectiveCrop(quad, spec: .size(CropLength(2, .inch), CropLength(1, .inch), ppi: 200)).apply(to: d, renderer: DocumentRenderer(package: pkg))
        #expect(r.doc.canvas.width == 400 && r.doc.canvas.height == 200 && r.doc.canvas.ppi == 200)
        try compare(d, r, pkg)
    }

    @Test func masksShapesGroupsAndAdjustmentsKeepTheirPlace() throws {
        let pkg = try package(), renderer = DocumentRenderer(package: pkg)
        var d = PhotonDocument(canvas: DocCanvas(width: 600, height: 400, ppi: 72))
        let red = DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Red")
        // unlinked mask over half the picture, a vector mask, and a linked one on a pixel layer
        var masked = red
        masked.mask = LayerMask(DocumentSelection.path(.rectangle(CGRect(x: 300, y: 0, width: 300, height: 400)), canvas: d.size), linked: false)
        var vector = red
        vector.id = UUID(); vector.opacity = 0.5
        vector.vectorMask = VectorMask(path: .rectangle(CGRect(x: 0, y: 220, width: 600, height: 180)))
        var top = try pixels(pkg, 300, 200)
        top.id = UUID(); top.opacity = 0.6
        top.mask = LayerMask(DocumentSelection.path(.rectangle(CGRect(x: 0, y: 0, width: 150, height: 200)), canvas: CGSize(width: 300, height: 200)), linked: true)
        d.layers = [try pixels(pkg), masked, DocLayer(.group(GroupContent(children: [vector, top])), name: "G")]
        d.savedSelections = [NamedSelection(name: "S", mask: DocumentSelection.rect(CGRect(x: 200, y: 150, width: 100, height: 100), canvas: d.size))]
        d.workPath = .rectangle(CGRect(x: 200, y: 150, width: 100, height: 100))
        let r = try PerspectiveCrop(quad).apply(to: d, renderer: renderer)
        // off the masks' own edges the colours are the same
        let back = r.map.inverse()
        var tried = 0
        for x in stride(from: 12.5, to: 310, by: 27) { for y in stride(from: 12.5, to: 265, by: 23) {
            let q = CGPoint(x: x, y: y), p = try #require(back.map(q))
            guard [150.0, 300].allSatisfy({ abs($0 - p.x) > 5 }), [200.0, 220].allSatisfy({ abs($0 - p.y) > 5 }) else { continue }
            let a = colour(d, pkg, at: p), b = colour(r.doc, pkg, at: q)
            tried += 1
            #expect(zip(a, b).allSatisfy { abs($0 - $1) <= 0.03 }, "\(p) → \(q): \(a) \(b)")
        } }
        #expect(tried > 60)
        #expect(r.rasterized.isEmpty)
        // the saved selection and the work path went along
        let corner = try #require(r.map.map(CGPoint(x: 200, y: 150)))
        let s = try #require(DocumentSelection.bounds(r.doc.savedSelections[0].mask, canvas: r.doc.size, rasters: DocumentSelection.rasters(pkg)))
        #expect(abs(s.minX - corner.x) < 12 && abs(s.minY - corner.y) < 12, "\(s) \(corner)")
        let path = try #require(r.doc.workPath)
        #expect(path.subpaths[0].nodes.contains { hypot($0.anchor.x - corner.x, $0.anchor.y - corner.y) < 0.01 })
    }

    @Test func theSelectionGoesAlongAndIsDroppedWhenItsGone() throws {
        let pkg = try package()
        var d = PhotonDocument(canvas: DocCanvas(width: 600, height: 400, ppi: 72))
        d.layers = [try pixels(pkg)]
        let r = try PerspectiveCrop(quad).apply(to: d, renderer: DocumentRenderer(package: pkg))
        let inside = try #require(try r.selection(DocumentSelection.rect(CGRect(x: 250, y: 200, width: 60, height: 50), canvas: d.size), package: pkg))
        let b = try #require(DocumentSelection.bounds(inside, canvas: r.doc.size, rasters: DocumentSelection.rasters(pkg)))
        let m = try #require(r.map.map(CGPoint(x: 280, y: 225)))
        #expect(b.contains(m) && b.width < 100)
        #expect(try r.selection(DocumentSelection.rect(CGRect(x: 560, y: 370, width: 20, height: 20), canvas: d.size), package: pkg) == nil)
    }

    @Test func aLayerReachingPastTheHorizonBecomesPixels() throws {
        let pkg = try package()
        var d = PhotonDocument(canvas: DocCanvas(width: 600, height: 400, ppi: 72))
        d.layers = [try pixels(pkg)]
        // a floor: its sides meet well inside the picture
        let floor = [CGPoint(x: 260, y: 200), CGPoint(x: 340, y: 200), CGPoint(x: 560, y: 390), CGPoint(x: 40, y: 390)]
        let r = try PerspectiveCrop(floor).apply(to: d, renderer: DocumentRenderer(package: pkg))
        #expect(r.rasterized == [d.layers[0].id] && r.doc.layers[0].id == d.layers[0].id)
        try compare(d, r, pkg, within: 0.03, "floor")
    }

    @Test func healingBecomesPixels() throws {
        let pkg = try package()
        var d = PhotonDocument(canvas: DocCanvas(width: 600, height: 400, ppi: 72))
        let s = BrushStroke(points: [CurvePoint(0.5, 0.5), CurvePoint(0.55, 0.5)], size: 0.1)
        d.layers = [try pixels(pkg), DocLayer(.adjustment(.retouch(Retouch(strokes: [RetouchStroke(heal: false, stroke: s, dx: -0.2, dy: 0.1)]))), name: "Retouch")]
        let r = try PerspectiveCrop(quad).apply(to: d, renderer: DocumentRenderer(package: pkg))
        #expect(r.rasterized == [d.layers[1].id])
        let at = try #require(r.map.map(CGPoint(x: 310, y: 200)))
        let a = colour(d, pkg, at: CGPoint(x: 310, y: 200)), b = colour(r.doc, pkg, at: at)
        #expect(zip(a, b).allSatisfy { abs($0 - $1) < 0.03 }, "\(a) \(b)")
        var plain = d
        plain.layers.removeLast()
        #expect(zip(a, colour(plain, pkg, at: CGPoint(x: 310, y: 200))).contains { abs($0 - $1) > 0.05 })   // there was something to keep
    }

    @Test func whatItRefuses() throws {
        let pkg = try package(), renderer = DocumentRenderer(package: pkg)
        var d = PhotonDocument(canvas: DocCanvas(width: 600, height: 400, ppi: 72))
        #expect(throws: PerspectiveCrop.Failure.shape) { try PerspectiveCrop([quad[0], quad[2], quad[1], quad[3]]).apply(to: d, renderer: renderer) }
        d.layers = [DocLayer(.group(GroupContent()), name: "A")]
        d.layers[0].content = { var g = GroupContent(); g.artboard = Artboard(rect: CGRect(x: 0, y: 0, width: 50, height: 50)); return .group(g) }()
        #expect(throws: PerspectiveCrop.Failure.artboards) { try PerspectiveCrop(quad).apply(to: d, renderer: renderer) }
    }
}
