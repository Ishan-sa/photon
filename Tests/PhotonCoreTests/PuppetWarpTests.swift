import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Puppet Warp: the mesh over the content, the as-rigid-as-possible solver, pins, rotation, depth,
/// the smart filter render and the file.
struct PuppetWarpTests {
    func d(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }

    /// A 200 × 100 bar, fully covered.
    func bar(_ pins: [PuppetPin] = [], mode: PuppetMode = .normal, density: PuppetDensity = .normal) -> PuppetWarp {
        PuppetWarp(width: 200, height: 100, shape: .full(cols: 100, rows: 50), mode: mode, density: density, pins: pins)
    }

    /// A shape from a predicate over mesh px (`n` samples a side over a `size` square).
    func shape(_ n: Int, _ size: Double, _ inside: (Double, Double) -> Bool) -> PuppetShape {
        var bits = [UInt8](repeating: 0, count: n * n)
        for j in 0..<n { for i in 0..<n where inside((Double(i) + 0.5) * size / Double(n), (Double(j) + 0.5) * size / Double(n)) { bits[j * n + i] = 1 } }
        return PuppetShape(cols: n, rows: n, bits: bits)
    }

    func triangleArea(_ m: PuppetMesh) -> Double {
        m.triangles.reduce(0) { a, t in
            let A = m.vertices[t.0], B = m.vertices[t.1], C = m.vertices[t.2]
            return a + abs(Double((B.x - A.x) * (C.y - A.y) - (B.y - A.y) * (C.x - A.x))) / 2
        }
    }

    @Test func meshFollowsTheShapeAndExpansion() {
        // an L: the left column and the bottom row of a 10 × 10 shape grid
        var bits = [UInt8](repeating: 0, count: 100)
        for j in 0..<10 { bits[j * 10] = 1; bits[j * 10 + 1] = 1 }
        for i in 0..<10 { bits[90 + i] = 1 }
        var w = PuppetWarp(width: 100, height: 100, shape: PuppetShape(cols: 10, rows: 10, bits: bits), expansion: 0)
        let m = w.mesh
        #expect(!m.triangles.isEmpty && m.outlines.count == 1 && m.holes == 0)
        #expect(m.locate(CGPoint(x: 5, y: 50)) != nil)                  // on the L
        #expect(m.locate(CGPoint(x: 70, y: 30)) == nil)                 // the empty corner has no mesh
        // the mesh is the L's area (20 % + 10 % − the shared 2 %), no more
        #expect(abs(triangleArea(m) - 2800) < 2800 * 0.06, "\(triangleArea(m))")
        // more expansion, more mesh; More Points, more triangles
        w.expansion = 20
        #expect(triangleArea(w.mesh) > triangleArea(m) * 1.4)
        let full = bar().mesh
        #expect(bar(density: .more).mesh.triangles.count > full.triangles.count && bar(density: .fewer).mesh.triangles.count < full.triangles.count)
        // a negative expansion pulls the mesh in
        w.expansion = -3
        #expect(triangleArea(w.mesh) < triangleArea(m))
    }

    @Test func aDiscFollowsItsOutline() {
        // a disc of radius 60 in a 200 px square, expansion 6: the outline is a circle of radius 66
        let s = shape(200, 200) { x, y in hypot(x - 100, y - 100) <= 60 }
        let w = PuppetWarp(width: 200, height: 200, shape: s, expansion: 6)
        let m = w.mesh
        #expect(m.outlines.count == 1)
        for p in m.outlines[0] { #expect(abs(Double(hypot(p.x - 100, p.y - 100)) - 66) < 1.5, "\(p)") }
        // the triangles fill the circle without overlapping (their areas add up to it)
        let disc: Double = .pi * 66 * 66
        #expect(abs(triangleArea(m) - disc) < disc * 0.03, "\(triangleArea(m))")
        // nothing reaches the square's corners, which a grid would have
        #expect(m.vertices.allSatisfy { hypot($0.x - 100, $0.y - 100) < 67.5 })
        // everything in the disc is covered
        var missed = 0
        for y in stride(from: 42.0, through: 158, by: 4) { for x in stride(from: 42.0, through: 158, by: 4) where hypot(x - 100, y - 100) < 63 {
            if m.locate(CGPoint(x: x, y: y)).map({ min($0.w.0, $0.w.1, $0.w.2) >= -1e-6 }) != true { missed += 1 }
        } }
        #expect(missed == 0)
    }

    @Test func holesStayOpenAndPiecesStayApart() {
        // a ring (outer 80, inner 40): its hole has no mesh
        let ring = PuppetWarp(width: 200, height: 200, shape: shape(200, 200) { x, y in (40...80).contains(hypot(x - 100, y - 100)) }, expansion: 2)
        let m = ring.mesh
        #expect(m.outlines.count == 2 && m.holes == 1)
        #expect(m.locate(CGPoint(x: 100, y: 100)) == nil && m.locate(CGPoint(x: 100, y: 75)) == nil)
        #expect(m.locate(CGPoint(x: 100, y: 40)) != nil)
        let ringArea: Double = .pi * Double(82 * 82 - 38 * 38)
        #expect(abs(triangleArea(m) - ringArea) < ringArea * 0.04, "\(triangleArea(m))")
        // a hole smaller than the mesh spacing is filled
        let speck = PuppetWarp(width: 200, height: 200, shape: shape(200, 200) { x, y in hypot(x - 100, y - 100) <= 80 && hypot(x - 100, y - 100) > 2 }, expansion: 0)
        #expect(speck.mesh.holes == 0)
        // two blobs: two outlines, no triangle joins them
        var twoBits = [UInt8](repeating: 0, count: 20000)
        for k in twoBits.indices {
            let x = Double(k % 200) + 0.5, y = Double(k / 200) + 0.5
            if hypot(x - 50, y - 50) < 35 || hypot(x - 150, y - 50) < 35 { twoBits[k] = 1 }
        }
        let two = PuppetWarp(width: 200, height: 100, shape: PuppetShape(cols: 200, rows: 100, bits: twoBits), expansion: 2)
        let tm = two.mesh
        #expect(tm.outlines.count == 2)
        for t in tm.triangles {
            let xs = [tm.vertices[t.0].x, tm.vertices[t.1].x, tm.vertices[t.2].x]
            #expect(xs.allSatisfy { $0 < 100 } || xs.allSatisfy { $0 > 100 })
        }
        // pins on the left blob move it; the right blob (no pins) stays
        let moved = PuppetWarp(width: 200, height: 100, shape: two.shape, expansion: 2,
                               pins: [PuppetPin(at: CGPoint(x: 30, y: 50), to: CGPoint(x: 30, y: 30)), PuppetPin(at: CGPoint(x: 70, y: 50), to: CGPoint(x: 70, y: 30)),
                                      PuppetPin(at: CGPoint(x: 150, y: 50))])
        let x = moved.solved()
        #expect(d(tm.map(CGPoint(x: 50, y: 50), deformed: x)!, CGPoint(x: 50, y: 30)) < 1)
        #expect(d(tm.map(CGPoint(x: 160, y: 60), deformed: x)!, CGPoint(x: 160, y: 60)) < 1)
    }

    @Test func densityIsMeasuredOnTheContentNotTheLayer() {
        // the same 80 px disc alone, and small in a mostly empty 400 px layer: the same point spacing
        let alone = PuppetWarp(width: 100, height: 100, shape: shape(100, 100) { x, y in hypot(x - 50, y - 50) <= 40 })
        let inBig = PuppetWarp(width: 400, height: 400, shape: shape(400, 400) { x, y in hypot(x - 300, y - 300) <= 40 })
        #expect(abs(alone.mesh.spacing - inBig.mesh.spacing) < 0.5)
        #expect(abs(alone.mesh.vertices.count - inBig.mesh.vertices.count) <= alone.mesh.vertices.count / 10)
        #expect(inBig.mesh.vertices.allSatisfy { $0.x > 250 && $0.y > 250 })
    }

    @Test func theMeshIsCachedAndDeterministic() {
        let s = shape(120, 120) { x, y in hypot(x - 60, y - 60) <= 40 }
        let a = PuppetWarp(width: 120, height: 120, shape: s)
        var b = a
        b.pins = [PuppetPin(at: CGPoint(x: 60, y: 60))]; b.mode = .rigid
        #expect(a.mesh === b.mesh)                                       // pins and mode don't rebuild it
        let fresh = PuppetMesh(a)
        #expect(fresh.vertices == a.mesh.vertices && fresh.triangles.count == a.mesh.triangles.count)
    }

    @Test func pinsHoldAndATranslationIsRigid() {
        let a = PuppetPin(at: CGPoint(x: 20, y: 50), to: CGPoint(x: 50, y: 70))
        let b = PuppetPin(at: CGPoint(x: 180, y: 50), to: CGPoint(x: 210, y: 70))
        let w = bar([a, b])
        let m = w.mesh, x = w.solved()
        #expect(d(m.map(a.rest, deformed: x)!, a.at) < 0.05 && d(m.map(b.rest, deformed: x)!, b.at) < 0.05)
        // everything moved by (30, 20)
        for (r, q) in zip(m.vertices, x) { #expect(d(CGPoint(x: r.x + 30, y: r.y + 20), q) < 0.05) }
        // no pins moved: nothing changes
        #expect(bar([PuppetPin(at: CGPoint(x: 10, y: 10)), PuppetPin(at: CGPoint(x: 100, y: 50))]).isIdentity)
    }

    @Test func turningThePinsTurnsTheBar() {
        // pins at both ends, turned 90° about the middle: a rigid bar turns with them
        let c = CGPoint(x: 100, y: 50)
        func turn(_ p: CGPoint) -> CGPoint { CGPoint(x: c.x - (p.y - c.y), y: c.y + (p.x - c.x)) }
        let pa = CGPoint(x: 20, y: 50), pb = CGPoint(x: 180, y: 50)
        let w = bar([PuppetPin(at: pa, to: turn(pa)), PuppetPin(at: pb, to: turn(pb))], mode: .rigid)
        let m = w.mesh, x = w.solved(iterations: 60)
        for p in [CGPoint(x: 100, y: 10), CGPoint(x: 60, y: 90), CGPoint(x: 150, y: 30)] {
            #expect(d(m.map(p, deformed: x)!, turn(p)) < 4, "\(p)")
        }
        #expect(abs(w.autoAngle(of: w.pins[0].id) - 90) < 3)
    }

    @Test func modesStretchDifferently() {
        // pull the ends apart: Distort stretches the middle most, Rigid least
        func middleWidth(_ mode: PuppetMode) -> Double {
            let w = bar([PuppetPin(at: CGPoint(x: 30, y: 50), to: CGPoint(x: -10, y: 50)), PuppetPin(at: CGPoint(x: 170, y: 50), to: CGPoint(x: 210, y: 50))], mode: mode)
            let m = w.mesh, x = w.solved()
            return Double(m.map(CGPoint(x: 120, y: 50), deformed: x)!.x - m.map(CGPoint(x: 80, y: 50), deformed: x)!.x)
        }
        let r = middleWidth(.rigid), n = middleWidth(.normal), dd = middleWidth(.distort)
        #expect(r < n && n < dd, "\(r) \(n) \(dd)")
        #expect(r >= 40)
    }

    @Test func aFixedAngleTurnsTheMeshAroundItsPin() {
        var p = PuppetPin(at: CGPoint(x: 100, y: 50))
        p.angle = 30
        let w = bar([p])
        let m = w.mesh, x = w.solved()
        let q = m.map(CGPoint(x: 150, y: 50), deformed: x)!
        #expect(abs(atan2(q.y - 50, q.x - 100) * 180 / .pi - 30) < 0.5)
        #expect(!w.isIdentity)
    }

    @Test func pinDepthDecidesWhatIsOnTop() {
        // fold the right end over the left: with the right pin deeper (higher), the right part shows
        func shownAt(_ depthRight: Int) -> CGPoint? {
            var l = PuppetPin(at: CGPoint(x: 30, y: 50)), r = PuppetPin(at: CGPoint(x: 170, y: 50), to: CGPoint(x: 30, y: 50))
            let mid = PuppetPin(at: CGPoint(x: 100, y: 50), to: CGPoint(x: 100, y: 50))
            l.depth = 0; r.depth = depthRight
            let w = bar([l, mid, r], mode: .distort)
            return PuppetRender.map(w).source(at: CGPoint(x: 30, y: 50))
        }
        let top = shownAt(5), bottom = shownAt(-5)
        #expect(top.map { $0.x > 120 } == true, "\(String(describing: top))")
        #expect(bottom.map { $0.x < 80 } == true, "\(String(describing: bottom))")
    }

    @Test func fileRoundTrip() throws {
        var p = PuppetPin(at: CGPoint(x: 1, y: 2), to: CGPoint(x: 3, y: 4), depth: 2)
        p.angle = 15
        let w = PuppetWarp(width: 120, height: 80, shape: PuppetShape(cols: 3, rows: 2, bits: [1, 0, 1, 0, 1, 0]), mode: .rigid,
                           density: .more, expansion: 7, pins: [p])
        var f = SmartFilter(.puppetWarp)
        f.puppet = w
        let back = try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(f))
        #expect(back.puppet == w && back.kind == .puppetWarp && back.summary.hasPrefix("1 pin"))
        #expect(SmartFilterKind.named("puppet-warp") == .puppetWarp)
    }

    @Test func theSmartFilterMovesPixels() throws {
        let pkg = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Puppet.photon", isDirectory: true))
        try pkg.ensureFolders()
        let r = DocumentRenderer(package: pkg)
        // a 100 × 100 photo: left half red, right half blue
        let id = try pkg.addAsset(image: TestImages.cgImage(100, 100) { x, _ in x < 50 ? (255, 0, 0) : (0, 0, 255) }, format: .legacy)
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 100, pixelHeight: 100, transform: LayerTransform(x: 100, y: 100))))
        var doc = PhotonDocument(canvas: DocCanvas(width: 200, height: 200), layers: [l])
        var w = try #require(PuppetRender.newPuppet(for: l.id, in: doc, renderer: r))
        #expect(w.width == 100 && w.shape.bits.allSatisfy { $0 == 1 })
        // pins on the four corners' insides; drag the right ones 30 px right (the image stretches)
        w.pins = [PuppetPin(at: CGPoint(x: 10, y: 10)), PuppetPin(at: CGPoint(x: 10, y: 90)),
                  PuppetPin(at: CGPoint(x: 90, y: 10), to: CGPoint(x: 120, y: 10)), PuppetPin(at: CGPoint(x: 90, y: 90), to: CGPoint(x: 120, y: 90))]
        w.mode = .distort
        var f = SmartFilter(.puppetWarp)
        f.puppet = w
        l.filters = [f]
        doc.layers = [l]
        let px = TestImages.pixels(r.render(doc, scale: 1))
        func rgba(_ x: Int, _ y: Int) -> (Float, Float, Float, Float) { let o = (y * px.w + x) * 4; return (px.p[o], px.p[o + 1], px.p[o + 2], px.p[o + 3]) }
        // past the old right edge (x 150) there is blue now; the left edge stays
        #expect(rgba(165, 100).2 > 0.5 && rgba(165, 100).3 > 0.9)
        // the left pins hold their spots (the middle of the free left edge is pulled in, like rubber)
        #expect(rgba(60, 60).0 > 0.5 && rgba(60, 140).0 > 0.5)
        #expect(rgba(195, 100).3 < 0.05)
    }
}
