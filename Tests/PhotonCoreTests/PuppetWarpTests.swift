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

    @Test func meshFollowsTheShapeAndExpansion() {
        // an L: the left column and the bottom row of a 10 × 10 shape grid
        var bits = [UInt8](repeating: 0, count: 100)
        for j in 0..<10 { bits[j * 10] = 1; bits[j * 10 + 1] = 1 }
        for i in 0..<10 { bits[90 + i] = 1 }
        var w = PuppetWarp(width: 100, height: 100, shape: PuppetShape(cols: 10, rows: 10, bits: bits), expansion: 0)
        let m = w.mesh
        #expect(!m.triangles.isEmpty)
        #expect(m.locate(CGPoint(x: 5, y: 50)) != nil)                  // on the L
        #expect(m.locate(CGPoint(x: 70, y: 30)) == nil)                 // the empty corner has no mesh
        let full = bar().mesh
        #expect(full.triangles.count == 2 * (full.cols - 1) * (full.rows - 1))
        // more expansion, more mesh; More Points, more triangles
        w.expansion = 20
        #expect(w.mesh.triangles.count > m.triangles.count)
        #expect(bar(density: .more).mesh.triangles.count > full.triangles.count && bar(density: .fewer).mesh.triangles.count < full.triangles.count)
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
