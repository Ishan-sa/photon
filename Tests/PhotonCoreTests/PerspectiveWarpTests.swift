import CoreGraphics
import CoreImage
import Foundation
import simd
import Testing
@testable import PhotonCore

/// Edit ▸ Perspective Warp: the planes, the warp between them, and what is drawn.
@Suite struct PerspectiveWarpTests {
    static let left = [CGPoint(x: 250, y: 330), CGPoint(x: 700, y: 180), CGPoint(x: 700, y: 860), CGPoint(x: 250, y: 760)]
    static let right = [CGPoint(x: 704, y: 183), CGPoint(x: 1250, y: 350), CGPoint(x: 1250, y: 740), CGPoint(x: 703, y: 857)]
    private let around = (0..<4).map { ($0, ($0 + 1) % 4) }

    /// For edits, which #expect can't make itself.
    func must(_ ok: Bool, _ at: SourceLocation = #_sourceLocation) { #expect(ok, sourceLocation: at) }

    /// Two faces of a building, joined at its corner.
    func building() throws -> PerspectiveWarp {
        var w = PerspectiveWarp(width: 1500, height: 1000)
        must(w.addPlane(Self.left) != nil)
        let joins = w.joins(Self.right, sides: around, except: [], within: 12)
        #expect(joins.count == 2)
        must(w.addPlane(Self.right, joins: joins) != nil)
        return w
    }

    /// The left face pulled askew: the planes no longer agree about the side they share.
    func lopsided() throws -> PerspectiveWarp {
        var w = try building()
        let p = w.planes[0].pins
        must(w.put(p[0], at: CGPoint(x: 200, y: 120)))
        must(w.put(p[3], at: CGPoint(x: 330, y: 900)))
        return w
    }

    func away(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }
    /// How far the middle points are from the line between the first and the last.
    func bend(_ p: [CGPoint]) -> Double {
        let a = p[0], b = p.last!, l = away(a, b)
        return p.map { abs(PerspectiveWarp.cross(a, b, $0)) / l }.max()!
    }
    func inside(_ w: PerspectiveWarp, _ i: Int, _ u: Double, _ v: Double) throws -> CGPoint {
        let p = try #require(PerspectiveSet.square(to: w.corners(w.planes[i], .layout))).apply(u, v)
        return CGPoint(x: p.x, y: p.y)
    }

    // MARK: The planes

    @Test func planesJoinAlongASide() throws {
        var w = try building()
        #expect(w.planes.count == 2 && w.pins.count == 6 && w.joints.count == 1)
        #expect(Set(w.planes[0].pins).intersection(w.planes[1].pins).count == 2)
        #expect(w.summary == "2 planes, not warped" && w.isIdentity)
        // a corner of the joint moves in both
        let shared = w.planes[0].pins[1]
        must(w.lay([shared: CGPoint(x: 690, y: 170)]))
        #expect(w.corners(w.planes[1], .layout)[0] == CGPoint(x: 690, y: 170))
        // a plane over another isn't one, nor is one inside out
        must(w.addPlane([CGPoint(x: 300, y: 400), CGPoint(x: 500, y: 400), CGPoint(x: 500, y: 600), CGPoint(x: 300, y: 600)]) == nil)
        must(!w.lay([w.planes[0].pins[0]: CGPoint(x: 900, y: 600)]))
        w.removePlane(w.planes[0].id)
        #expect(w.planes.count == 1 && w.pins.count == 4 && w.joints.isEmpty)
    }

    @Test func planesLaidApartJoinWhenLetGoNearEachOther() throws {
        var w = PerspectiveWarp(width: 1000, height: 600)
        func box(_ x: Double, _ y: Double, _ h: Double) -> [CGPoint] { [CGPoint(x: x, y: y), CGPoint(x: x + 200, y: y), CGPoint(x: x + 200, y: y + h), CGPoint(x: x, y: y + h)] }
        w.addPlane(box(100, 100, 300)); w.addPlane(box(500, 140, 220))
        #expect(w.joints.isEmpty && w.pins.count == 8)
        // the second dragged beside the first: its side is shorter, and still takes both ends
        let ids = w.planes[1].pins, places = Dictionary(uniqueKeysWithValues: ids.map { ($0, CGPoint(x: w.place($0, .layout).x - 194, y: w.place($0, .layout).y)) })
        let found = w.joins(ids.map { places[$0]! }, sides: around, except: Set(ids), within: 10)
        #expect(found == [0: w.planes[0].pins[1], 3: w.planes[0].pins[2]])
        must(w.join(Dictionary(uniqueKeysWithValues: found.map { (ids[$0.key], $0.value) }), laying: places))
        #expect(w.joints.count == 1 && w.pins.count == 6)
        #expect(w.corners(w.planes[1], .layout) == [CGPoint(x: 300, y: 100), CGPoint(x: 506, y: 140), CGPoint(x: 506, y: 360), CGPoint(x: 300, y: 400)])
        #expect(w.joined(to: w.planes[0]).count == 6)
    }

    @Test func aStretchedPlaneKeepsItsPerspective() throws {
        var w = PerspectiveWarp(width: 1500, height: 1000)
        w.addPlane(Self.left)
        let p = w.planes[0], was = w.corners(p, .layout)
        let to = try #require(w.stretched(p, side: 1, to: CGPoint(x: 850, y: 500)))
        must(w.lay(to))
        let now = w.corners(p, .layout)
        #expect(now[0] == was[0] && now[3] == was[3] && now[1].x > 800)
        // the top and the bottom run on along themselves
        #expect(bend([was[0], was[1], now[1]]) < 1e-6 && bend([was[3], was[2], now[2]]) < 1e-6)
    }

    @Test func pinsStopBeforeAPlaneFolds() throws {
        var w = try building()
        w.move([w.planes[0].pins[0]], by: CGPoint(x: 900, y: 500))
        #expect(w.isGood(.warp) && w.movedPins == 1)
    }

    // MARK: The warp

    @Test func unmovedPinsWarpNothing() throws {
        let w = try building(), s = PerspectiveWarpSolution.of(w)
        for (a, b) in zip(s.mesh.vertices, s.placed) { #expect(simd_length(a - b) < 1e-6) }
        #expect(s.folded == 0)
        let img = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 150, height: 100))
        #expect(PerspectiveWarpRender.apply(w, to: img, frame: img.extent, extent: img.extent) === img)
    }

    @Test func aKnownHomographyIsRecovered() throws {
        // seen from further left: x' = (1.1 x + 0.05 y + 20) / (1 + 0.0002 x)…
        let H = Matrix3([1.1, 0.05, 20, 0.04, 1.05, -30, 0.0002, 0.0001, 1])
        func to(_ p: CGPoint) -> CGPoint { let q = H.apply(p.x, p.y); return CGPoint(x: q.x, y: q.y) }
        var w = PerspectiveWarp(width: 1500, height: 1000)
        w.addPlane(Self.left)
        must(w.send(Dictionary(uniqueKeysWithValues: w.pins.map { ($0.id, to($0.at)) })))
        let s = PerspectiveWarpSolution.of(w)
        #expect(s.offHomography(0) < 1e-8)
        for j in 0...10 { for i in 0...10 {
            let p = try inside(w, 0, 0.001 + 0.998 * Double(i) / 10, 0.001 + 0.998 * Double(j) / 10)
            #expect(away(s.forward(p), to(p)) < 1e-6)
            #expect(away(s.back(to(p)), p) < 1e-6)
        } }
        // the two faces moved by one homography keep it too, joint and all
        var b = try building()
        must(b.send(Dictionary(uniqueKeysWithValues: b.pins.map { ($0.id, to($0.at)) })))
        let t = PerspectiveWarpSolution.of(b)
        #expect(t.offHomography(0) < 1e-8 && t.offHomography(1) < 1e-8)
    }

    @Test func nothingTearsWhereTwoPlanesMeet() throws {
        let w = try lopsided(), s = PerspectiveWarpSolution.of(w)
        let side = try #require(w.joints.first), (a, b) = w.ends(side, .layout)
        for k in 0...100 {
            let t = Double(k) / 100, p = SIMD2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
            #expect(simd_length(s.faces[0].forward(p) - s.faces[1].forward(p)) < 1e-8)
        }
        // with each its own homography they would
        let own = try w.planes.map { p in
            let k = try #require(PerspectiveWarpFace.runs(w.corners(p, .layout), w.corners(p, .warp)))
            return try #require(PerspectiveWarpFace(w.corners(p, .layout), w.corners(p, .warp), runs: k))
        }
        let m = SIMD2(Double(a.x + b.x) / 2, Double(a.y + b.y) / 2)
        #expect(simd_length(own[0].forward(m) - own[1].forward(m)) > 5)
    }

    @Test func straightLinesInAPlaneStayStraight() throws {
        // on its own a plane keeps every line
        var one = PerspectiveWarp(width: 1500, height: 1000)
        one.addPlane(Self.left)
        must(one.put(one.planes[0].pins[0], at: CGPoint(x: 180, y: 200)))
        let o = PerspectiveWarpSolution.of(one)
        for (a, b) in [((0.1, 0.05), (0.9, 0.95)), ((0.05, 0.9), (0.95, 0.2)), ((0.3, 0.01), (0.35, 0.99))] {
            #expect(bend(try (0...20).map { k in let t = Double(k) / 20; return o.forward(try inside(one, 0, a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t)) }) < 1e-6)
        }
        // joined to one seen another way, its uprights and levels
        let w = try lopsided(), s = PerspectiveWarpSolution.of(w)
        for i in 0..<2 { for k in 1..<8 {
            let c = Double(k) / 8
            #expect(bend(try (1..<20).map { s.forward(try inside(w, i, c, Double($0) / 20)) }) < 1e-6)
            #expect(bend(try (1..<20).map { s.forward(try inside(w, i, Double($0) / 20, c)) }) < 1e-6)
        } }
    }

    @Test func thePictureRoundThePlanesFollowsWithoutTearsOrCreases() throws {
        var both = try building(), swing = both
        both.auto(vertical: true, horizontal: true)
        swing.move(Set([swing.planes[0].pins[1], swing.planes[0].pins[2]]), by: CGPoint(x: 200, y: 0))
        for w in [both, swing, try lopsided()] {
            let s = PerspectiveWarpSolution.of(w)
            #expect(s.folded == 0)
            for p in w.planes { for e in p.edges where !w.joints.contains(e) {
                let q = w.corners(p, .layout), i = p.edges.firstIndex(of: e)!, a = q[i], b = q[(i + 1) % 4], l = away(a, b), n = CGPoint(x: (b.y - a.y) / l, y: (a.x - b.x) / l)
                for k in 1..<40 {
                    let t = CGFloat(k) / 40, m = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                    func at(_ d: Double) -> CGPoint { s.forward(CGPoint(x: m.x + n.x * d, y: m.y + n.y * d)) }
                    // no gap at the side
                    #expect(away(at(0.001), at(-0.001)) < 0.15)
                    // and nearly the same slope either side of it, away from the corners
                    guard (5...35).contains(k) else { continue }
                    let x = at(9), y = at(1), z = at(-1), u = at(-9), turn = away(CGPoint(x: x.x - y.x, y: x.y - y.y), CGPoint(x: z.x - u.x, y: z.y - u.y)) / away(z, u)
                    #expect(turn < 0.2)
                }
            } }
            // there and back
            for y in stride(from: 5.0, to: 1000, by: 90) { for x in stride(from: 5.0, to: 1500, by: 110) { let p = CGPoint(x: x, y: y); #expect(away(s.back(s.forward(p)), p) < 1e-6) } }
        }
    }

    // MARK: Straight sides

    @Test func autoStraighten() throws {
        func uprights(_ w: PerspectiveWarp) -> [Double] { w.edges.filter { let (a, b) = w.ends($0, .layout); return abs(a.x - b.x) < abs(a.y - b.y) }.map { let (a, b) = w.ends($0, .warp); return Double(abs(a.x - b.x)) } }
        func levels(_ w: PerspectiveWarp) -> [Double] { w.edges.filter { let (a, b) = w.ends($0, .layout); return abs(a.x - b.x) > abs(a.y - b.y) }.map { let (a, b) = w.ends($0, .warp); return Double(abs(a.y - b.y)) } }
        var w = PerspectiveWarp(width: 1500, height: 1000)
        // converging uprights, as with the camera tilted up
        w.addPlane([CGPoint(x: 300, y: 300), CGPoint(x: 720, y: 150), CGPoint(x: 700, y: 860), CGPoint(x: 230, y: 760)])
        let q = [CGPoint(x: 722, y: 152), CGPoint(x: 1200, y: 320), CGPoint(x: 1260, y: 740), CGPoint(x: 703, y: 858)]
        w.addPlane(q, joins: w.joins(q, sides: around, except: [], within: 12))
        #expect(w.planes.count == 2 && uprights(w).allSatisfy { $0 > 15 })
        var v = w
        v.auto(vertical: true, horizontal: false)
        #expect(uprights(v).allSatisfy { $0 < 1e-9 } && levels(v).allSatisfy { $0 > 50 } && v.straight.count == 3 && v.straight.allSatisfy(\.vertical))
        var h = w
        h.auto(vertical: false, horizontal: true)
        #expect(levels(h).allSatisfy { $0 < 1e-9 } && uprights(h).allSatisfy { $0 > 15 })
        w.auto(vertical: true, horizontal: true)
        #expect(levels(w).allSatisfy { $0 < 1e-9 } && uprights(w).allSatisfy { $0 < 1e-9 } && w.straight.count == 7)
        w.removeWarp()
        #expect(w.isIdentity && w.straight.isEmpty && w.planes.count == 2)
    }

    @Test func aStraightSideStaysStraight() throws {
        var w = try building()
        w.move([w.planes[0].pins[0]], by: CGPoint(x: 40, y: 0))
        let e = w.planes[0].edges[3], (p0, p3) = (w.planes[0].pins[0], w.planes[0].pins[3])
        must(w.toggleStraight(e) && w.isStraight(e) && w.place(p0, .warp).x == w.place(p3, .warp).x)
        w.move([p0], by: CGPoint(x: -35, y: 12))
        #expect(w.place(p0, .warp).x == w.place(p3, .warp).x && w.place(p3, .warp).y == 760 && w.place(p0, .warp).y == 342)
        must(w.toggleStraight(e) && !w.isStraight(e))
        w.move([p0], by: CGPoint(x: 10, y: 0))
        #expect(w.place(p0, .warp).x - w.place(p3, .warp).x == 10)
    }

    // MARK: Pixels

    /// A picture whose red and green say where each pixel is.
    func places(_ w: Int, _ h: Int) -> CIImage {
        var px = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { let i = (y * w + x) * 4; px[i] = (Float(x) + 0.5) / Float(w); px[i + 1] = (Float(y) + 0.5) / Float(h); px[i + 2] = 0 } }
        return CIImage(bitmapData: px.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: nil)
    }

    @Test func whatIsDrawnIsTheWarpWorkedOut() throws {
        let W = 750, H = 500
        for w in [try lopsided(), { var b = $0; b.auto(vertical: true, horizontal: true); return b }(try building())] {
            let s = PerspectiveWarpSolution.of(w), img = places(W, H), out = PerspectiveWarpRender.apply(w, to: img, frame: img.extent, extent: img.extent)
            var buf = [Float](repeating: 0, count: W * H * 4)
            CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf.rawValue]).render(out, toBitmap: &buf, rowBytes: W * 16, bounds: img.extent, format: .RGBAf, colorSpace: nil)
            var inPlanes = 0.0, around = 0.0, seen = 0
            for y in stride(from: 3, to: H, by: 7) { for x in stride(from: 3, to: W, by: 7) {
                let i = (y * W + x) * 4, q = CGPoint(x: (Double(x) + 0.5) * 2, y: (Double(y) + 0.5) * 2), p = s.back(q)
                guard p.x > 12, p.y > 12, p.x < 1488, p.y < 988 else { continue }
                #expect(buf[i + 3] > 0.999)
                let off = away(p, CGPoint(x: Double(buf[i]) * 1500, y: Double(buf[i + 1]) * 1000))
                if s.faces.contains(where: { $0.contains(SIMD2(q.x, q.y)) }) { inPlanes = max(inPlanes, off) } else { around = max(around, off) }
                seen += 1
            } }
            #expect(seen > 3000)
            #expect(inPlanes < 0.05, "\(inPlanes) px of 1500")
            #expect(around < 0.6, "\(around) px of 1500")
        }
    }

    @Test func aPixelLayerChangesForGoodAtItsDepth() throws {
        for bits in [8, 16] {
            let pkg = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Perspective.photon", isDirectory: true))
            try pkg.ensureFolders()
            let r = DocumentRenderer(package: pkg), canvas = CGRect(x: 0, y: 0, width: 200, height: 160)
            let id = try pkg.addAsset(image: TestImages.cgImage(200, 160) { x, _ in x < 100 ? (255, 0, 0) : (0, 0, 255) }, format: .legacy)
            let l = DocLayer(.paint(PaintContent(width: 200, height: 160, transform: LayerTransform(x: 100, y: 80), bitmapAssetID: id)))
            var doc = PhotonDocument(canvas: DocCanvas(width: 200, height: 160), layers: [l])
            doc.canvas.bitDepth = bits
            var w = PerspectiveWarpRender.new(for: l, in: doc)
            #expect(w.width == 200 && w.height == 160)
            w.addPlane([CGPoint(x: 50, y: 40), CGPoint(x: 150, y: 40), CGPoint(x: 150, y: 120), CGPoint(x: 50, y: 120)])
            // the right side nearer: taller, and further right
            w.move([w.planes[0].pins[1]], by: CGPoint(x: 40, y: -10)); w.move([w.planes[0].pins[2]], by: CGPoint(x: 40, y: 10))
            var live = doc
            var f = SmartFilter(.perspectiveWarp)
            f.perspectiveWarp = w
            live.update(l.id) { $0.filters = [f] }
            let shown = TestImages.srgb8(r.render(live, scale: 1).cropped(to: canvas))
            try PerspectiveWarpRender.applyDestructively(w, to: l.id, in: &doc, renderer: r)
            let out = try #require(doc.layer(l.id)), done = TestImages.srgb8(r.render(doc, scale: 1).cropped(to: canvas))
            #expect(out.filters.isEmpty)
            guard case .paint(let p) = out.content, let asset = p.bitmapAssetID else { Issue.record("not a pixel layer"); return }
            // what went past the canvas is kept
            #expect(p.width > 200 && p.height > 160)
            let src = try #require(CGImageSourceCreateWithURL(pkg.assetURL(asset) as CFURL, nil)), cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            #expect(cg.bitsPerComponent == bits)
            // the same picture as while it was open
            let worst = zip(shown.p, done.p).map { abs(Int($0) - Int($1)) }.max()!
            #expect(worst <= 2, "\(worst)")
            // the colours' border moved with the plane, whose middle is where its diagonals cross
            let s = PerspectiveWarpSolution.of(w), m = s.forward(CGPoint(x: 100, y: 80))
            func red(_ x: Double) -> UInt8 { done.p[(80 * 200 + Int(x)) * 4] }
            #expect(red(Double(m.x) - 3) > 250 && red(Double(m.x) + 3) < 5 && abs(m.x - 100) > 5)
        }
    }

    @Test func fileRoundTrip() throws {
        var w = try lopsided()
        w.toggleStraight(try #require(w.joints.first))
        var f = SmartFilter(.perspectiveWarp)
        f.perspectiveWarp = w
        let back = try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(f))
        #expect(back.perspectiveWarp == w && back.kind == .perspectiveWarp && back.summary == "2 planes, 2 pins moved, 1 straight edge")
        #expect(SmartFilterKind.named("perspective-warp") == .perspectiveWarp && SmartFilterKind.perspectiveWarp.label == "Perspective Warp")
        // a file with planes that can't be opens without them
        let bad = try JSONDecoder().decode(PerspectiveWarp.self, from: Data(#"{"width":100,"height":80,"pins":[],"planes":[{"id":"\#(UUID().uuidString)","pins":["\#(UUID().uuidString)"]}]}"#.utf8))
        #expect(bad.planes.isEmpty && bad.isIdentity)
    }
}
