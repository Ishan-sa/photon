import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Filter ▸ Liquify: the mesh's brush tools, its codec and the smart filter in the compositor.
/// The usual subject is a 200×200 photo layer filling a 200×200 canvas, black for x < 100 and
/// white from 100 on.
struct LiquifyTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Liquify.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func split(size: Int = 200) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(size, size) { x, _ in x < size / 2 ? (0, 0, 0) : (255, 255, 255) }, format: .legacy)
        return DocLayer(.image(ImageContent(assetID: id, pixelWidth: size, pixelHeight: size,
                                            transform: LayerTransform(x: Double(size) / 2, y: Double(size) / 2))), name: "Photo")
    }

    func doc(_ layers: [DocLayer], _ w: Int = 200, _ h: Int = 200) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: w, height: h), layers: layers)
    }

    /// Red channel, 8-bit sRGB, at (x, y) top-left origin.
    func red(_ img: CIImage, _ x: Int, _ y: Int) -> Int {
        let p = TestImages.pixels(img)
        let i = (y * p.w + x) * 4
        let a = Double(p.p[i + 3])
        let c = a > 0 ? Double(p.p[i]) / a : 0
        let s = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
        return Int((min(max(s, 0), 1) * 255).rounded())
    }

    func liquified(_ mesh: LiquifyMesh) -> SmartFilter {
        var f = SmartFilter(.liquify)
        f.liquify = mesh
        return f
    }

    // MARK: Mesh

    @Test func meshIsAtMost256NodesASide() {
        let big = LiquifyMesh(width: 6000, height: 4000)
        #expect(big.cols == 256 && big.rows <= 256 && big.rows > 100)
        let small = LiquifyMesh(width: 40, height: 10)
        #expect(small.cols >= 2 && small.rows >= 2 && small.isIdentity)
    }

    @Test func identityMeshChangesNothing() throws {
        var l = try split()
        let plain = renderer.render(doc([l]), scale: 1)
        l.filters = [liquified(LiquifyMesh(width: 200, height: 200))]
        let out = renderer.render(doc([l]), scale: 1)
        for (x, y) in [(10, 10), (99, 50), (100, 50), (150, 190)] {
            #expect(red(out, x, y) == red(plain, x, y), "(\(x), \(y))")
        }
        // and a Liquify without a mesh at all
        l.filters = [SmartFilter(.liquify)]
        #expect(red(renderer.render(doc([l]), scale: 1), 99, 50) == red(plain, 99, 50))
    }

    @Test func forwardWarpMovesPixelsInTheDragDirection() throws {
        var m = LiquifyMesh(width: 200, height: 200)
        // drag the black/white edge at x = 100 to the right by 30 px with a big brush
        m.stroke(.forwardWarp, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 130, y: 100), brush: LiquifyBrush(size: 160, density: 100, pressure: 100))
        // the content shown at (115, 100) now comes from the left of it: black
        let s = m.source(of: CGPoint(x: 115, y: 100))
        #expect(s.x < 100, "source \(s)")
        #expect(abs(s.y - 100) < 1)
        var l = try split()
        l.filters = [liquified(m)]
        let out = renderer.render(doc([l]), scale: 1)
        #expect(red(out, 115, 100) < 30, "black moved right: \(red(out, 115, 100))")
        #expect(red(out, 115, 5) > 225, "far from the brush stays white")
        #expect(red(out, 60, 100) < 30, "left stays black")
    }

    @Test func reconstructReturnsTowardIdentity() {
        var m = LiquifyMesh(width: 200, height: 200)
        let brush = LiquifyBrush(size: 120, density: 100, pressure: 100, rate: 100)
        m.stroke(.forwardWarp, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 130, y: 100), brush: brush)
        let before = m.maxOffset
        #expect(before > 10)
        var brushed = m
        var wide = brush
        wide.size = 240
        for _ in 0..<10 { brushed.dab(.reconstruct, at: CGPoint(x: 100, y: 100), brush: wide) }
        #expect(brushed.maxOffset < before * 0.5, "\(brushed.maxOffset) vs \(before)")
        var half = m
        half.reconstruct(amount: 50)
        #expect(abs(half.maxOffset - before / 2) < 0.01)
        half.reconstruct(amount: 100)
        #expect(half.isIdentity)
        m.restoreAll()
        #expect(m.isIdentity)
    }

    @Test func freezeMaskBlocksDeformation() {
        var m = LiquifyMesh(width: 200, height: 200)
        m.freezeAll()
        let brush = LiquifyBrush(size: 120, density: 100)
        for t in [LiquifyTool.forwardWarp, .twirlClockwise, .pucker, .bloat, .pushLeft] {
            m.stroke(t, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 130, y: 110), brush: brush)
        }
        #expect(m.isIdentity)
        // thaw the left half only: a warp there moves, the right half stays put
        m.dab(.thawMask, at: CGPoint(x: 0, y: 100), brush: LiquifyBrush(size: 180, density: 100))
        #expect(m.frozen(at: CGPoint(x: 10, y: 100)) < 0.01 && m.frozen(at: CGPoint(x: 190, y: 100)) > 0.99)
        m.stroke(.forwardWarp, from: CGPoint(x: 40, y: 100), to: CGPoint(x: 40, y: 130), brush: LiquifyBrush(size: 300, density: 100))
        #expect(m.displacement(at: CGPoint(x: 20, y: 100)).dy < -5)
        #expect(m.displacement(at: CGPoint(x: 190, y: 100)) == .zero)
        // invert and Restore All ignores the freeze
        m.invertFreeze()
        #expect(m.frozen(at: CGPoint(x: 10, y: 100)) > 0.99)
        m.restoreAll()
        #expect(m.isIdentity)
    }

    @Test func twirlPuckerBloatAndPinEdges() {
        let brush = LiquifyBrush(size: 100, density: 50, rate: 100)
        let c = CGPoint(x: 100, y: 100)
        var pucker = LiquifyMesh(width: 200, height: 200)
        for _ in 0..<5 { pucker.dab(.pucker, at: c, brush: brush) }
        // pucker shows content from farther out: the source of a point right of centre is further right
        #expect(pucker.source(of: CGPoint(x: 120, y: 100)).x > 121)
        var bloat = LiquifyMesh(width: 200, height: 200)
        for _ in 0..<5 { bloat.dab(.bloat, at: c, brush: brush) }
        #expect(bloat.source(of: CGPoint(x: 120, y: 100)).x < 119)
        var twirl = LiquifyMesh(width: 200, height: 200)
        for _ in 0..<5 { twirl.dab(.twirlClockwise, at: c, brush: brush) }
        // clockwise (y down): the point right of centre shows what was above it
        #expect(twirl.source(of: CGPoint(x: 120, y: 100)).y < 99.5)
        var ccw = LiquifyMesh(width: 200, height: 200)
        for _ in 0..<5 { ccw.dab(.twirlClockwise, at: c, brush: brush, alt: true) }
        #expect(ccw.source(of: CGPoint(x: 120, y: 100)).y > 100.5)
        var pinned = LiquifyMesh(width: 200, height: 200)
        pinned.stroke(.forwardWarp, from: CGPoint(x: 0, y: 100), to: CGPoint(x: 0, y: 140),
                      brush: LiquifyBrush(size: 100, density: 100, pinEdges: true))
        #expect(pinned.displacement(at: CGPoint(x: 0, y: 100)) == .zero)
        #expect(!pinned.isIdentity)
    }

    // MARK: Codec

    @Test func serializationRoundTrip() throws {
        var m = LiquifyMesh(width: 300, height: 180)
        m.stroke(.forwardWarp, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 90, y: 70), brush: LiquifyBrush(size: 80))
        m.dab(.freezeMask, at: CGPoint(x: 250, y: 150), brush: LiquifyBrush(size: 60))
        var l = try split()
        l.filters = [liquified(m), SmartFilter(.gaussianBlur, ["radius": 2])]
        let d = doc([l])
        let data = try JSONEncoder().encode(d)
        let back = try JSONDecoder().decode(PhotonDocument.self, from: data)
        #expect(back == d)
        #expect(back.layers[0].filters[0].liquify == m)
        // compact: a 300×180 mesh with one stroke is a few KB, not the raw floats
        let json = String(decoding: try JSONEncoder().encode(m), as: UTF8.self)
        #expect(json.count < m.nodeCount * 8 / 4, "\(json.count) bytes")
        // identity meshes carry no offsets; bad data decodes as identity
        let id = try JSONDecoder().decode(LiquifyMesh.self, from: JSONEncoder().encode(LiquifyMesh(width: 10, height: 10)))
        #expect(id.isIdentity)
        let bad = try JSONDecoder().decode(LiquifyMesh.self, from: Data(#"{"cols": 4, "rows": 4, "width": 10, "height": 10, "offsets": "garbage"}"#.utf8))
        #expect(bad.isIdentity && bad.cols == 4)
        let huge = try JSONDecoder().decode(LiquifyMesh.self, from: Data(#"{"cols": 9000, "rows": 4, "width": 10, "height": 10}"#.utf8))
        #expect(huge.cols <= 256)
        // older files: a Liquify filter without a mesh, other kinds never carry one
        var obj = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(SmartFilter(.gaussianBlur))) as? [String: Any])
        obj["liquify"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(m))
        #expect(try JSONDecoder().decode(SmartFilter.self, from: JSONSerialization.data(withJSONObject: obj)).liquify == nil)
        #expect(SmartFilterKind.named("liquify") == .liquify && SmartFilterKind.liquify.hasDialog)
        #expect(!SmartFilterKind.menus.contains { $0.1.contains(.liquify) })
    }

    // MARK: Rendering

    @Test func renderScaleInvariance() throws {
        var m = LiquifyMesh(width: 200, height: 200)
        m.stroke(.forwardWarp, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 130, y: 100), brush: LiquifyBrush(size: 160, density: 100))
        var l = try split()
        l.filters = [liquified(m)]
        let full = renderer.render(doc([l]), scale: 1)
        let half = renderer.render(doc([l]), scale: 0.5)
        // the same document spots at 100% and 50% show the same thing
        for x in stride(from: 80, through: 150, by: 10) {
            let a = red(full, x, 100), b = red(half, x / 2, 50)
            #expect(abs(a - b) <= 40, "x \(x): \(a) vs \(b)")
        }
        #expect(red(full, 115, 100) < 30 && red(half, 57, 50) < 40)
    }

    @Test func meshFollowsTheLayer() throws {
        // a 100×100 layer at the canvas centre: the mesh spans its bounds, not the canvas
        let id = try package.addAsset(image: TestImages.cgImage(100, 100) { x, _ in x < 50 ? (0, 0, 0) : (255, 255, 255) }, format: .legacy)
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 100, pixelHeight: 100, transform: LayerTransform(x: 100, y: 100))))
        let d0 = doc([l])
        #expect(LiquifyRender.meshRect(of: l, in: d0) == CGRect(x: 50, y: 50, width: 100, height: 100))
        var m = LiquifyRender.newMesh(for: l, in: d0)
        let rect = LiquifyRender.meshRect(of: l, in: d0)
        m.stroke(.forwardWarp, from: LiquifyRender.toMesh(CGPoint(x: 100, y: 100), m, rect: rect),
                 to: LiquifyRender.toMesh(CGPoint(x: 120, y: 100), m, rect: rect), brush: LiquifyBrush(size: 80, density: 100))
        l.filters = [liquified(m)]
        #expect(red(renderer.render(doc([l]), scale: 1), 110, 100) < 40)
        // moved 20 px down: the distortion moves with it
        if case .image(var c) = l.content { c.transform.y += 20; l.content = .image(c) }
        let moved = renderer.render(doc([l]), scale: 1)
        #expect(red(moved, 110, 120) < 40, "\(red(moved, 110, 120))")
    }
}
