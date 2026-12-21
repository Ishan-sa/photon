import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Skew / Distort / Perspective: projective placements land exactly, invert, survive the file
/// format and render.
struct DocumentTransformQuadTests {
    func close(_ a: CGPoint, _ b: CGPoint, _ tol: CGFloat = 1e-6) -> Bool { abs(a.x - b.x) < tol && abs(a.y - b.y) < tol }

    let size = CGSize(width: 200, height: 100)
    let trapezoid = [CGPoint(x: 140, y: 60), CGPoint(x: 260, y: 60), CGPoint(x: 320, y: 220), CGPoint(x: 80, y: 220)]

    // MARK: Maths

    @Test func squareToQuadSendsTheCornersExactly() throws {
        let q = [CGPoint(x: 10, y: 20), CGPoint(x: 300, y: 5), CGPoint(x: 280, y: 250), CGPoint(x: -15, y: 200)]
        let H = try #require(Matrix3.squareToQuad(q))
        for (u, p) in zip([CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)], q) {
            #expect(close(H.map(u)!, p, 1e-9))
        }
        // and the inverse sends them back
        for p in q { #expect(H.inverse().map(p) != nil) }
        #expect(close(H.inverse().map(q[2])!, CGPoint(x: 1, y: 1), 1e-9))
    }

    @Test func distortedCornersLandExactly() throws {
        let t = try #require(LayerTransform(x: 200, y: 140, scaleX: 1.2, scaleY: 0.8, rotation: 20).settingCorners(trapezoid, content: size))
        #expect(t.isDistorted)
        // the scale / rotation / centre are untouched; only the offsets carry the quad
        #expect(t.x == 200 && t.y == 140 && t.rotation == 20)
        for (a, b) in zip(t.corners(content: size), trapezoid) { #expect(close(a, b, 1e-9)) }
        let H = t.homography(content: size)
        for (c, p) in zip([CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 0), CGPoint(x: 200, y: 100), CGPoint(x: 0, y: 100)], trapezoid) {
            #expect(close(H.map(c)!, p, 1e-9))
        }
        #expect(t.bounds(content: size).insetBy(dx: 0.001, dy: 0.001).integral == CGRect(x: 80, y: 60, width: 240, height: 160))
    }

    @Test func inverseMappingRoundTrips() throws {
        let t = try #require(LayerTransform(x: 0, y: 0).settingCorners(trapezoid, content: size))
        for p in [CGPoint(x: 37, y: 12), CGPoint(x: 100, y: 50), CGPoint(x: 199, y: 99), CGPoint(x: 0, y: 0)] {
            let c = t.toCanvas(p, content: size)
            #expect(close(try #require(t.toContent(c, content: size)), p, 1e-7))
        }
        // the content's centre goes to where the diagonals of the quad meet (a projective map keeps lines)
        let centre = t.toCanvas(CGPoint(x: 100, y: 50), content: size)
        let d1 = (trapezoid[0], trapezoid[2]), d2 = (trapezoid[1], trapezoid[3])
        func onLine(_ p: CGPoint, _ l: (CGPoint, CGPoint)) -> Bool {
            abs((l.1.x - l.0.x) * (p.y - l.0.y) - (l.1.y - l.0.y) * (p.x - l.0.x)) < 1e-6
        }
        #expect(onLine(centre, d1) && onLine(centre, d2))
    }

    @Test func foldedQuadsAreRefused() {
        let bowtie = [trapezoid[0], trapezoid[1], trapezoid[3], trapezoid[2]]
        #expect(LayerTransform(x: 0, y: 0).settingCorners(bowtie, content: size) == nil)
        #expect(!Quad.isConvex([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 2, y: 2), CGPoint(x: 0, y: 10)]))
        #expect(Quad.isConvex(trapezoid))
    }

    @Test func movingScalingAndRotatingCarryTheDistortion() throws {
        let t = try #require(LayerTransform(x: 200, y: 140, rotation: 10).settingCorners(trapezoid, content: size))
        let m = CGAffineTransform(translationX: 30, y: -12).rotated(by: 0.4).scaledBy(x: 1.5, y: 1.5)
        let u = t.applying(m)          // the plain (similarity) path keeps the offsets as they are
        for (a, b) in zip(u.corners(content: size), trapezoid.map { $0.applying(m) }) { #expect(close(a, b, 1e-6)) }
        // a non-uniform scale of the turned layer: exact through the projective path
        let s = CGAffineTransform(scaleX: 2, y: 0.5)
        let v = t.applying(s, content: size)
        for (a, b) in zip(v.corners(content: size), trapezoid.map { $0.applying(s) }) { #expect(close(a, b, 1e-6)) }
    }

    @Test func aProjectiveMapOfTheCanvasMovesTheCornersWithIt() throws {
        let t = LayerTransform(x: 150, y: 120, scaleX: 0.5, scaleY: 0.5, rotation: -30)
        let H = try #require(Matrix3.quad([CGPoint(x: 0, y: 0), CGPoint(x: 400, y: 0), CGPoint(x: 400, y: 300), CGPoint(x: 0, y: 300)],
                                          to: [CGPoint(x: 40, y: 10), CGPoint(x: 380, y: 30), CGPoint(x: 420, y: 290), CGPoint(x: -10, y: 260)]))
        let u = t.applying(H, content: size)
        #expect(u.isDistorted)
        for (a, b) in zip(u.corners(content: size), t.corners(content: size).map { H.map($0)! }) { #expect(close(a, b, 1e-6)) }
        // an affine map leaves an undistorted layer undistorted
        let w = t.applying(Matrix3(CGAffineTransform(rotationAngle: 0.3).translatedBy(x: 4, y: 5)), content: size)
        #expect(!w.isDistorted)
    }

    @Test func distortionIsOptionalInTheFile() throws {
        let old = #"{"x": 10, "y": 20, "scaleX": 2, "scaleY": 2, "rotation": 0}"#
        let t = try JSONDecoder().decode(LayerTransform.self, from: Data(old.utf8))
        #expect(!t.isDistorted && t.scaleX == 2)
        // lenient: missing scales and rotation, junk distortion
        let sparse = try JSONDecoder().decode(LayerTransform.self, from: Data(#"{"x": 1, "y": 2, "distortion": [1, 2]}"#.utf8))
        #expect(sparse.scaleX == 1 && sparse.rotation == 0 && sparse.distortion == nil)
        // round trip
        let d = try #require(LayerTransform(x: 200, y: 140).settingCorners(trapezoid, content: size))
        let back = try JSONDecoder().decode(LayerTransform.self, from: JSONEncoder().encode(d))
        #expect(back == d)
        // an undistorted transform doesn't write the key
        let json = String(decoding: try JSONEncoder().encode(t), as: UTF8.self)
        #expect(!json.contains("distortion"))
    }

    @Test func hitTestingFollowsTheQuad() throws {
        let t = try #require(LayerTransform(x: 200, y: 140).settingCorners(trapezoid, content: size))
        let l = DocLayer(.image(ImageContent(assetID: "a.jpg", pixelWidth: 200, pixelHeight: 100, transform: t)))
        let doc = PhotonDocument(canvas: DocCanvas(width: 400, height: 300), layers: [l])
        #expect(doc.hitTest(CGPoint(x: 200, y: 200)) == l.id)        // inside the trapezoid, below the old box
        #expect(doc.hitTest(CGPoint(x: 110, y: 100)) == nil)         // inside the old box, outside the trapezoid
        #expect(doc.bounds(of: l)?.insetBy(dx: 0.001, dy: 0.001).integral == CGRect(x: 80, y: 60, width: 240, height: 160))
    }

    @Test func maskSpaceGesturesGoThroughTheQuad() throws {
        let t = try #require(LayerTransform(x: 200, y: 140).settingCorners(trapezoid, content: size))
        let l = DocLayer(.paint(PaintContent(width: 200, height: 100, transform: t)))
        let sp = DocumentMaskSpace(layer: l, canvas: DocCanvas(width: 400, height: 300))
        #expect(sp.projective != nil)
        #expect(close(sp.normalised(trapezoid[2]), CGPoint(x: 1, y: 1), 1e-9))
        #expect(close(sp.canvasPoint(CGPoint(x: 0, y: 1)), trapezoid[3], 1e-9))
    }

    @Test func resizingTheImageScalesTheDistortionWithTheContent() throws {
        let t = try #require(LayerTransform(x: 200, y: 140).settingCorners(trapezoid, content: size))
        let l = DocLayer(.paint(PaintContent(width: 200, height: 100, transform: t)))
        let doc = PhotonDocument(canvas: DocCanvas(width: 400, height: 300), layers: [l])
        let big = DocumentOps.resizeImage(doc, width: 800, height: 600)
        let got = try #require(big.corners(of: big.layers[0]))
        for (a, b) in zip(got, trapezoid.map { CGPoint(x: $0.x * 2, y: $0.y * 2) }) { #expect(close(a, b, 1e-6)) }
    }

    // MARK: Free Transform gestures

    @Test func perspectiveMirrorsTheCornerAcrossTheSide() throws {
        let sq = QuadGesture.square
        // top-left dragged right: top-right comes in by as much (a symmetric taper)
        let q = try #require(QuadGesture.perspective(sq, corner: 0, by: CGPoint(x: 0.2, y: 0.01), aspect: 1))
        #expect(close(q[0], CGPoint(x: -0.3, y: -0.5)) && close(q[1], CGPoint(x: 0.3, y: -0.5)))
        #expect(q[2] == sq[2] && q[3] == sq[3])
        // bottom-right dragged down: top-right goes up
        let v = try #require(QuadGesture.perspective(sq, corner: 2, by: CGPoint(x: 0, y: 0.1), aspect: 1))
        #expect(close(v[2], CGPoint(x: 0.5, y: 0.6)) && close(v[1], CGPoint(x: 0.5, y: -0.6)))
        // past the middle it would fold
        #expect(QuadGesture.perspective(sq, corner: 0, by: CGPoint(x: 0.6, y: 0), aspect: 1) == nil)
    }

    @Test func skewSlidesASideAlongItself() throws {
        let q = try #require(QuadGesture.skew(QuadGesture.square, side: .top, by: CGPoint(x: 0.25, y: 0.4)))
        #expect(close(q[0], CGPoint(x: -0.25, y: -0.5)) && close(q[1], CGPoint(x: 0.75, y: -0.5)))
        #expect(q[2] == QuadGesture.square[2])
        let r = try #require(QuadGesture.skew(QuadGesture.square, side: .left, by: CGPoint(x: 0.3, y: -0.1)))
        #expect(close(r[3], CGPoint(x: -0.5, y: 0.4)) && close(r[0], CGPoint(x: -0.5, y: -0.6)))
        // skew angles read back what the fields set
        let k = QuadGesture.skewed(horizontal: 20, vertical: -10, aspect: 1.5)
        let a = QuadGesture.skewAngles(k, aspect: 1.5)
        #expect(abs(a.horizontal - 20) < 1e-9)
        #expect(abs(QuadGesture.skewAngles(QuadGesture.skewed(horizontal: 0, vertical: -10, aspect: 1.5), aspect: 1.5).vertical + 10) < 1e-9)
    }

    @Test func distortMovesOneCornerAndRefusesFolds() throws {
        let q = try #require(QuadGesture.distort(QuadGesture.square, corners: [2], by: CGPoint(x: 0.3, y: 0.2)))
        #expect(close(q[2], CGPoint(x: 0.8, y: 0.7)))
        #expect(QuadGesture.distort(QuadGesture.square, corners: [2], by: CGPoint(x: -0.9, y: -0.9)) == nil)
        // handles sit at the quad's corners and side midpoints
        #expect(close(QuadGesture.position(of: .right, in: q), CGPoint(x: 0.65, y: 0.1)))
        #expect(QuadGesture.handle(at: CGPoint(x: 0.79, y: 0.7), in: q, radius: 0.05) == .bottomRight)
    }

    @Test func scalingAboutTheReferencePointKeepsItStill() {
        let box = TransformBox(center: CGPoint(x: 100, y: 100), width: 200, height: 100, rotation: 30)
        let ref = CGPoint(x: -0.5, y: -0.5)                    // the top-left corner
        let pinned = box.point(ref)
        let b = box.resized(.bottomRight, to: box.point(CGPoint(x: 1.5, y: 1.5)), proportional: false, about: ref)
        #expect(close(b.point(ref), pinned, 1e-9))
        #expect(abs(b.width - 400) < 1e-9 && abs(b.height - 200) < 1e-9)
    }

    // MARK: Rendering

    func renderSetup() throws -> (DocumentPackage, DocumentRenderer) {
        let p = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Quad.photon", isDirectory: true))
        try p.ensureFolders()
        return (p, DocumentRenderer(package: p))
    }

    func alpha(_ img: CIImage, _ x: Int, _ y: Int) -> Float {
        let p = TestImages.pixels(img)
        return p.p[(y * p.w + x) * 4 + 3]
    }

    @Test func aDistortedImageFillsItsQuadAndNothingElse() throws {
        let (pkg, r) = try renderSetup()
        let id = try pkg.addAsset(image: TestImages.cgImage(200, 100) { _, _ in (255, 0, 0) }, format: .legacy)
        let t = try #require(LayerTransform(x: 200, y: 140).settingCorners(trapezoid, content: size))
        let doc = PhotonDocument(canvas: DocCanvas(width: 400, height: 300),
                                 layers: [DocLayer(.image(ImageContent(assetID: id, pixelWidth: 200, pixelHeight: 100, transform: t)))])
        let out = r.render(doc, scale: 1)
        // row 0 is the top of the canvas
        func a(_ x: Int, _ y: Int) -> Float { alpha(out, x, y) }
        #expect(a(200, 140) > 0.99)          // middle of the trapezoid
        #expect(a(95, 210) > 0.99)           // bottom-left, outside the old 200×100 box
        #expect(a(310, 210) > 0.99)          // bottom-right
        #expect(a(110, 95) < 0.01)           // top-left: inside the old box, outside the trapezoid
        #expect(a(290, 95) < 0.01)
        #expect(a(200, 40) < 0.01)           // above
        #expect(a(200, 240) < 0.01)          // below
        // its edges are where the quad says: half a pixel either side of the bottom edge (y = 220)
        #expect(a(200, 218) > 0.9 && a(200, 222) < 0.1)
    }

    @Test func aLinkedMaskFollowsTheDistortion() throws {
        let (pkg, r) = try renderSetup()
        let id = try pkg.addAsset(image: TestImages.cgImage(200, 100) { _, _ in (0, 0, 255) }, format: .legacy)
        let t = try #require(LayerTransform(x: 200, y: 140).settingCorners(trapezoid, content: size))
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 200, pixelHeight: 100, transform: t)))
        // hide the content's left half
        l.mask = LayerMask(Mask(base: 1, items: [MaskItem(.subtract, .path(VectorPath.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
        var v = l
        v.mask = nil
        v.vectorMask = VectorMask(path: VectorPath.rectangle(CGRect(x: 100, y: 0, width: 100, height: 100)))   // right half, content px
        let doc = PhotonDocument(canvas: DocCanvas(width: 400, height: 300), layers: [l])
        let docV = PhotonDocument(canvas: DocCanvas(width: 400, height: 300), layers: [v])
        for out in [r.render(doc, scale: 1), r.render(docV, scale: 1)] {
            func a(_ x: Int, _ y: Int) -> Float { alpha(out, x, y) }
            // the content's vertical centre line runs from (200, 60) to (200, 220) (the trapezoid is symmetric)
            #expect(a(150, 200) < 0.05)
            #expect(a(250, 200) > 0.95)
            #expect(a(170, 80) < 0.05 && a(230, 80) > 0.95)
        }
    }
}
