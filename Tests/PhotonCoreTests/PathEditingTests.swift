import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Pen-tool path maths: anchors in and out, conversions, curve fitting, hit testing, contours.
struct PathEditingTests {

    /// An S-shaped open path of two curved segments.
    func sCurve() -> VectorPath {
        VectorPath(subpaths: [.init(nodes: [
            PathNode(CGPoint(x: 0, y: 0), out: CGPoint(x: 40, y: -60)),
            PathNode(CGPoint(x: 100, y: 0), in: CGPoint(x: 60, y: -60), out: CGPoint(x: 140, y: 60), kind: .smooth),
            PathNode(CGPoint(x: 200, y: 0), in: CGPoint(x: 160, y: 60)),
        ], closed: false)])
    }

    /// Largest distance from points along `a` to the outline of `b`.
    func deviation(_ a: VectorPath, from b: VectorPath) -> CGFloat {
        let pts = a.subpaths.flatMap { PathEditing.flattened($0, spacing: 1) }
        let segs = b.subpaths.flatMap { PathEditing.segments($0) }
        return pts.map { p in segs.map { $0.nearest(to: p).distance }.min() ?? .infinity }.max() ?? 0
    }

    @Test func insertAnchorKeepsTheCurve() throws {
        var p = sCurve()
        let original = PathEditing.segment(p.subpaths[0], 0)
        let r = try #require(PathEditing.insertAnchor(&p, subpath: 0, segment: 0, t: 0.37))
        #expect(r == PathAnchorRef(0, 1))
        #expect(p.subpaths[0].nodes.count == 4)
        #expect(p.subpaths[0].nodes[1].kind == .smooth)
        // the halves trace the original exactly
        let l = PathEditing.segment(p.subpaths[0], 0), rr = PathEditing.segment(p.subpaths[0], 1)
        for i in 0...20 {
            let u = CGFloat(i) / 20
            #expect(l.point(at: u).distance(to: original.point(at: 0.37 * u)) < 1e-6)
            #expect(rr.point(at: u).distance(to: original.point(at: 0.37 + 0.63 * u)) < 1e-6)
        }
        #expect(deviation(p, from: sCurve()) < 0.01)
        // straight segments get a corner with no handles
        var tri = VectorPath.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 50, y: 80)])
        PathEditing.insertAnchor(&tri, subpath: 0, segment: 2, t: 0.5)   // the closing segment
        #expect(tri.subpaths[0].nodes.count == 4)
        #expect(tri.subpaths[0].nodes[3].anchor == CGPoint(x: 25, y: 40))
        #expect(!PathEditing.hasHandles(tri.subpaths[0].nodes[3]))
    }

    @Test func deleteAnchorRejoinsNeighbours() {
        // inserting then deleting gives back (nearly) the same curve
        var p = sCurve()
        PathEditing.insertAnchor(&p, subpath: 0, segment: 1, t: 0.5)
        PathEditing.deleteAnchor(&p, PathAnchorRef(0, 2))
        #expect(p.subpaths[0].nodes.count == 3)
        #expect(deviation(p, from: sCurve()) < 0.5)
        #expect(deviation(sCurve(), from: p) < 0.5)
        // deleting the middle of the S keeps both ends and their handle directions
        var q = sCurve()
        PathEditing.deleteAnchor(&q, PathAnchorRef(0, 1))
        #expect(q.subpaths[0].nodes.count == 2)
        let h = q.subpaths[0].nodes[0].outHandle
        #expect(abs(atan2(h.y, h.x) - atan2(-60, 40)) < 1e-6)
        // an endpoint just goes; a lone anchor's subpath goes when it's deleted
        var r = sCurve()
        PathEditing.deleteAnchor(&r, PathAnchorRef(0, 2))
        #expect(r.subpaths[0].nodes.map(\.anchor) == [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)])
        var one = VectorPath(subpaths: [.init(nodes: [PathNode(.zero)], closed: false)])
        PathEditing.deleteAnchor(&one, PathAnchorRef(0, 0))
        #expect(one.subpaths.isEmpty)
        // a closed square stays closed with three corners
        var sq = VectorPath.rectangle(CGRect(x: 0, y: 0, width: 10, height: 10))
        PathEditing.deleteAnchor(&sq, PathAnchorRef(0, 1))
        #expect(sq.subpaths[0].closed && sq.subpaths[0].nodes.count == 3)
    }

    @Test func removeAnchorsBreaksThePath() {
        var sq = VectorPath.rectangle(CGRect(x: 0, y: 0, width: 10, height: 10))
        PathEditing.removeAnchorsAndSegments(&sq, [PathAnchorRef(0, 0)])
        #expect(sq.subpaths.count == 1)
        #expect(!sq.subpaths[0].closed)
        #expect(sq.subpaths[0].nodes.map(\.anchor) == [CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10)])
        var line = VectorPath.polygon((0..<5).map { CGPoint(x: Double($0) * 10, y: 0) }, closed: false)
        PathEditing.removeAnchorsAndSegments(&line, [PathAnchorRef(0, 2)])
        #expect(line.subpaths.map(\.nodes.count) == [2, 2])
    }

    @Test func convertPointTogglesCornerAndSmooth() {
        var tri = VectorPath.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 90, y: 0), CGPoint(x: 90, y: 60)])
        let r = PathAnchorRef(0, 1)
        PathEditing.makeSmooth(&tri, r)
        let n = tri.subpaths[0].nodes[1]
        #expect(n.kind == .smooth)
        // handles in line through the anchor, along prev → next, a third of the way to each
        let a = n.inHandle - n.anchor, b = n.outHandle - n.anchor
        #expect(abs(a.x * b.y - a.y * b.x) < 1e-6 && a.dot(b) < 0)
        #expect(abs(a.length - 30) < 1e-6 && abs(b.length - 20) < 1e-6)
        #expect(abs(atan2(b.y, b.x) - atan2(60, 90)) < 1e-6)
        PathEditing.makeCorner(&tri, r)
        #expect(!PathEditing.hasHandles(tri.subpaths[0].nodes[1]) && tri.subpaths[0].nodes[1].kind == .corner)
    }

    @Test func handleModes() {
        var p = sCurve()
        let r = PathAnchorRef(0, 1)
        // smooth: the other handle turns but keeps its length
        PathEditing.setHandle(&p, r, out: true, to: CGPoint(x: 100, y: 50), mode: .keepAngle)
        var n = p.subpaths[0].nodes[1]
        #expect(n.outHandle == CGPoint(x: 100, y: 50))
        #expect(abs(n.inHandle.distance(to: n.anchor) - CGPoint(x: -40, y: -60).length) < 1e-6)
        #expect(abs(n.inHandle.x - 100) < 1e-6 && n.inHandle.y < 0)
        // symmetric mirrors; independent breaks to a corner
        PathEditing.setHandle(&p, r, out: true, to: CGPoint(x: 130, y: 10), mode: .symmetric)
        n = p.subpaths[0].nodes[1]
        #expect(n.inHandle == CGPoint(x: 70, y: -10))
        PathEditing.setHandle(&p, r, out: false, to: CGPoint(x: 100, y: -40), mode: .independent)
        n = p.subpaths[0].nodes[1]
        #expect(n.kind == .corner && n.outHandle == CGPoint(x: 130, y: 10))
    }

    @Test func dragSegmentMovesTheCurvePoint() {
        var p = VectorPath(subpaths: [.init(nodes: [
            PathNode(CGPoint(x: 0, y: 0), out: CGPoint(x: 30, y: 0)),
            PathNode(CGPoint(x: 90, y: 0), in: CGPoint(x: 60, y: 0)),
        ], closed: false)])
        let before = PathEditing.segment(p.subpaths[0], 0).point(at: 0.5)
        PathEditing.dragSegment(&p, subpath: 0, segment: 0, t: 0.5, by: CGPoint(x: 0, y: 20))
        let after = PathEditing.segment(p.subpaths[0], 0).point(at: 0.5)
        #expect(abs(after.y - before.y - 20) < 1e-6 && abs(after.x - before.x) < 1e-6)
        #expect(p.subpaths[0].nodes[0].anchor == .zero)
    }

    @Test func freeformFitStaysWithinTheError() {
        // a noisy-free circle arc and a wiggle
        let circle = (0...200).map { i -> CGPoint in
            let a = CGFloat(i) / 200 * 1.5 * .pi
            return CGPoint(x: 150 + 100 * cos(a), y: 150 + 100 * sin(a))
        }
        let wiggle = (0...300).map { i -> CGPoint in
            let x = CGFloat(i)
            return CGPoint(x: x, y: 40 * sin(x / 25) + 10 * sin(x / 7))
        }
        for (pts, err) in [(circle, CGFloat(1)), (wiggle, CGFloat(2)), (wiggle, CGFloat(0.5))] {
            let segs = CurveFitting.fit(pts, error: err)
            #expect(!segs.isEmpty)
            // joined end to end, starting and ending on the input
            #expect(segs.first!.p0 == pts.first! && segs.last!.p3 == pts.last!)
            for i in 1..<segs.count { #expect(segs[i].p0 == segs[i - 1].p3) }
            let worst = pts.map { p in segs.map { $0.nearest(to: p).distance }.min()! }.max()!
            #expect(worst <= err * 1.05, "max error \(worst) for \(err)")
            // far fewer anchors than points
            #expect(segs.count < pts.count / 8)
        }
        // as nodes: smooth joins, corners at the ends
        let nodes = CurveFitting.nodes(wiggle, error: 2, closed: false)
        #expect(nodes.first?.kind == .corner && nodes.last?.kind == .corner)
        #expect(nodes.dropFirst().dropLast().allSatisfy { $0.kind == .smooth })
    }

    @Test func hitTesting() {
        let p = sCurve()
        let all = PathEditing.allAnchors(p)
        #expect(PathEditing.hitTest(p, at: CGPoint(x: 101, y: 2), tolerance: 4) == .anchor(PathAnchorRef(0, 1)))
        // handles only count for the anchors asked about, and win over anchors
        #expect(PathEditing.hitTest(p, at: CGPoint(x: 141, y: 59), tolerance: 4) != .handle(PathAnchorRef(0, 1), out: true))
        #expect(PathEditing.hitTest(p, at: CGPoint(x: 141, y: 59), tolerance: 4, handlesOf: all) == .handle(PathAnchorRef(0, 1), out: true))
        // on the curve
        let mid = PathEditing.segment(p.subpaths[0], 0).point(at: 0.5)
        if case .segment(let s, let i, let t)? = PathEditing.hitTest(p, at: CGPoint(x: mid.x, y: mid.y + 2), tolerance: 4) {
            #expect(s == 0 && i == 0 && abs(t - 0.5) < 0.05)
        } else {
            Issue.record("expected a segment hit")
        }
        #expect(PathEditing.hitTest(p, at: CGPoint(x: 100, y: 90), tolerance: 4) == nil)
        // inside a closed shape
        let sq = VectorPath.rectangle(CGRect(x: 0, y: 0, width: 50, height: 50))
        #expect(PathEditing.hitTest(sq, at: CGPoint(x: 25, y: 25), tolerance: 3) == nil)
        #expect(PathEditing.hitTest(sq, at: CGPoint(x: 25, y: 25), tolerance: 3, fill: true) == .fill(subpath: 0))
        #expect(PathEditing.subpaths(in: CGRect(x: 40, y: 40, width: 20, height: 20), of: sq) == [0])
        #expect(PathEditing.anchors(in: CGRect(x: 40, y: -5, width: 20, height: 20), of: sq) == [PathAnchorRef(0, 1)])
    }

    @Test func constrainSnapsTo45() {
        let q = PathEditing.constrain45(from: .zero, to: CGPoint(x: 100, y: 8))
        #expect(abs(q.y) < 1e-9 && q.x > 99)
        let d = PathEditing.constrain45(from: .zero, to: CGPoint(x: 50, y: 46))
        #expect(abs(d.x - d.y) < 1e-9)
    }

    // MARK: Contours and masks

    func bitmap(_ w: Int, _ h: Int, _ on: (Int, Int) -> Bool) -> [UInt8] {
        (0..<(w * h)).map { on($0 % w, $0 / w) ? 255 : 0 }
    }

    @Test func contoursOfARingMakeAPathWithAHole() {
        let w = 60, h = 60
        let grey = bitmap(w, h) { x, y in
            let inOuter = x >= 10 && x < 50 && y >= 10 && y < 50
            let inHole = x >= 25 && x < 35 && y >= 25 && y < 35
            return inOuter && !inHole
        }
        let loops = CurveFitting.contours(grey, w: w, h: h)
        #expect(loops.count == 2)
        let areas = loops.map { abs(CurveFitting.area($0)) }.sorted()
        #expect(abs(areas[0] - 100) < 4 && abs(areas[1] - 1600) < 6)
        let path = CurveFitting.path(fromLoops: loops, fit: 0, simplify: 0.1)
        #expect(path.subpaths.map(\.operation) == [.combine, .subtract])
        #expect(path.subpaths.allSatisfy { $0.nodes.count <= 8 })   // straight sides collapse to corners
        // the rebuilt area as a mask: inside the ring on, the hole off
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let mask = Mask(base: 0, items: PathEditing.maskItems(for: path, size: rect.size))
        let img = MaskRenderer.render(mask, base: CIImage(color: .black).cropped(to: rect), subject: nil)
        let px = TestImages.pixels(img)
        func v(_ x: Int, _ y: Int) -> Float { px.p[(y * px.w + x) * 4] }
        #expect(v(15, 15) > 0.9 && v(30, 30) < 0.1 && v(5, 5) < 0.1)
    }

    @Test func pathAsSelectionHonoursOperations() {
        // outer square minus inner square, combine/subtract → plain items
        var p = VectorPath.rectangle(CGRect(x: 0, y: 0, width: 100, height: 100))
        var hole = VectorPath.rectangle(CGRect(x: 25, y: 25, width: 50, height: 50)).subpaths[0]
        hole.operation = .subtract
        p.subpaths.append(hole)
        let m = PathEditing.selectionMask(p, canvas: CGSize(width: 200, height: 100))
        #expect(m.base == 0)
        #expect(m.items.map(\.op) == [.add, .subtract])
        if case .path(let v) = m.items[0].shape { #expect(v.bounds == CGRect(x: 0, y: 0, width: 0.5, height: 1)) }
        // intersect needs pixels: traced to polygons
        var both = VectorPath.rectangle(CGRect(x: 0, y: 0, width: 60, height: 60))
        var other = VectorPath.rectangle(CGRect(x: 40, y: 40, width: 60, height: 60)).subpaths[0]
        other.operation = .intersect
        both.subpaths.append(other)
        let mi = PathEditing.selectionMask(both, canvas: CGSize(width: 100, height: 100))
        #expect(mi.items.count == 1)
        if case .path(let v) = mi.items[0].shape {
            let b = v.bounds
            #expect(abs(b.minX - 0.4) < 0.02 && abs(b.maxX - 0.6) < 0.02 && abs(b.minY - 0.4) < 0.02)
        }
    }

    @Test func selectionOutlineBecomesAPath() {
        let sel = Mask(base: 0, items: [MaskItem(.add, .path(.ellipse(in: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6))))])
        let path = PathEditing.path(fromSelection: sel, canvas: CGSize(width: 400, height: 200))
        #expect(path.subpaths.count == 1)
        let b = path.bounds
        #expect(abs(b.minX - 80) < 3 && abs(b.maxX - 320) < 3 && abs(b.minY - 40) < 3 && abs(b.maxY - 160) < 3)
        #expect(path.subpaths[0].nodes.count < 20)
        let truth = VectorPath.ellipse(in: CGRect(x: 80, y: 40, width: 240, height: 120))
        let pts = PathEditing.flattened(path.subpaths[0], spacing: 2)
        let segs = PathEditing.segments(truth.subpaths[0])
        let worst = pts.map { p in segs.map { $0.nearest(to: p).distance }.min()! }.max()!
        #expect(worst < 3, "outline off by \(worst)")
        // a rectangle keeps its corners and straight sides
        let rect = Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))))])
        let rp = PathEditing.path(fromSelection: rect, canvas: CGSize(width: 400, height: 400))
        #expect(rp.subpaths.count == 1)
        #expect(rp.subpaths[0].nodes.count == 4, "\(rp.subpaths[0].nodes.count) nodes")
        #expect(rp.subpaths[0].nodes.allSatisfy { !PathEditing.hasHandles($0) })
        let rb = rp.bounds
        #expect(abs(rb.minX - 100) < 1.5 && abs(rb.maxX - 300) < 1.5 && abs(rb.minY - 100) < 1.5 && abs(rb.maxY - 300) < 1.5)
    }
}

/// Vector masks made from canvas paths land where the path was, on layers with their own placement.
struct VectorMaskPathTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("VM.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func alpha(_ img: CIImage, _ x: Int, _ y: Int) -> Float {
        let p = TestImages.pixels(img)
        return p.p[(y * p.w + x) * 4 + 3]
    }

    /// A red 40×20 image layer drawn at 2× with its centre at (50, 40) on a 100×80 canvas.
    func setup() throws -> (PhotonDocument, DocLayer) {
        let id = try package.addAsset(image: TestImages.cgImage(40, 20) { _, _ in (255, 0, 0) }, format: .legacy)
        let l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 40, pixelHeight: 20,
                                             transform: LayerTransform(x: 50, y: 40, scaleX: 2, scaleY: 2))))
        return (PhotonDocument(canvas: DocCanvas(width: 100, height: 80), layers: [l]), l)
    }

    @Test func vectorMaskFromCanvasPathRendersInPlace() throws {
        var (doc, l) = try setup()
        // the layer covers x 10…90, y 20…60; mask the canvas rect 30…50 × 30…50
        let canvasPath = VectorPath.rectangle(CGRect(x: 30, y: 30, width: 20, height: 20))
        l.vectorMask = PathEditing.vectorMask(canvasPath: canvasPath, for: l, in: doc)
        // stored in the layer's own space (content px: the image is 40×20, drawn at 2×)
        #expect(l.vectorMask!.linked)
        #expect(l.vectorMask!.path.bounds == CGRect(x: 10, y: 5, width: 10, height: 10))
        #expect(PathEditing.canvasPath(ofVectorMaskOf: l, in: doc)!.bounds == canvasPath.bounds)
        doc.update(l.id) { $0 = l }
        let out = renderer.render(doc, scale: 1)
        #expect(alpha(out, 40, 40) > 0.99, "inside the path")
        #expect(alpha(out, 20, 40) < 0.01, "on the layer, outside the path")
        #expect(alpha(out, 60, 25) < 0.01)
        // moving the layer moves its linked mask with it
        doc.update(l.id) { $0.content.transform?.x += 10 }
        let moved = renderer.render(doc, scale: 1)
        #expect(alpha(moved, 55, 40) > 0.99)
        #expect(alpha(moved, 35, 40) < 0.01)
    }

    @Test func revealAllIsAnEmptyInvertedPath() throws {
        var (doc, l) = try setup()
        var vm = VectorMask(path: VectorPath())
        vm.invert = true
        l.vectorMask = vm
        doc.update(l.id) { $0 = l }
        #expect(alpha(renderer.render(doc, scale: 1), 50, 40) > 0.99)
        doc.update(l.id) { $0.vectorMask?.invert = false }
        #expect(alpha(renderer.render(doc, scale: 1), 50, 40) < 0.01)
    }

    @Test func rasterizeKeepsTheLook() throws {
        var (doc, l) = try setup()
        l.vectorMask = PathEditing.vectorMask(canvasPath: .ellipse(in: CGRect(x: 20, y: 22, width: 50, height: 36)), for: l, in: doc)
        doc.update(l.id) { $0 = l }
        let before = renderer.render(doc, scale: 1)
        let lm = try PathEditing.rasterizedVectorMask(l, in: doc, package: package)
        doc.update(l.id) { $0.mask = lm; $0.vectorMask = nil }
        let after = renderer.render(doc, scale: 1)
        var worst: Float = 0
        for y in stride(from: 0, to: 80, by: 3) {
            for x in stride(from: 0, to: 100, by: 3) { worst = max(worst, abs(alpha(before, x, y) - alpha(after, x, y))) }
        }
        #expect(worst < 0.2, "edge difference \(worst)")
        #expect(alpha(after, 45, 40) > 0.99 && alpha(after, 15, 40) < 0.01)
    }

    @Test func fillAreaIsInTheLayersSpace() throws {
        let (doc, l) = try setup()
        let m = PathEditing.fillArea(.rectangle(CGRect(x: 30, y: 30, width: 20, height: 20)), layer: l, in: doc)
        if case .path(let v) = m.items.first?.shape {
            let b = v.bounds
            #expect(abs(b.minX - 0.25) < 1e-9 && abs(b.width - 0.25) < 1e-9 && abs(b.minY - 0.25) < 1e-9 && abs(b.height - 0.5) < 1e-9)
        } else {
            Issue.record("expected a path item")
        }
    }
}
