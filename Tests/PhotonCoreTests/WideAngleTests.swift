import CoreGraphics
import CoreImage
import Foundation
import simd
import Testing
@testable import PhotonCore

/// Filter ▸ Adaptive Wide Angle: a room whose edges are known in space, seen through a known lens, has to come back
/// with its edges straight.
struct WideAngleTests {
    /// A room 5 × 2.8 m, its back wall 3 m away: the ends of its edges.
    static let X = 2.5, Y = 1.4, Z = 3.0
    static let level = [(SIMD3(-X, -Y, Z), SIMD3(X, -Y, Z)), (SIMD3(-X, Y, Z), SIMD3(X, Y, Z))]
    static let plumb = [(SIMD3(-X, -Y, Z), SIMD3(-X, Y, Z)), (SIMD3(X, -Y, Z), SIMD3(X, Y, Z))]
    static let deep = [(SIMD3(-X, -Y, Z), SIMD3(-X, -Y, 1.2)), (SIMD3(X, Y, Z), SIMD3(X, Y, 1.2))]

    /// The part of an edge the picture shows.
    static func seen(_ e: (SIMD3<Double>, SIMD3<Double>), _ l: WideAngleLens) -> (SIMD3<Double>, SIMD3<Double>) {
        var t = 1.0
        while t > 0.1 {
            let p = point(e.0 + (e.1 - e.0) * t, l)
            if (0.005...0.995).contains(p.x), (0.005...0.995).contains(p.y) { break }
            t -= 0.01
        }
        return (e.0, e.0 + (e.1 - e.0) * t)
    }

    static func point(_ d: SIMD3<Double>, _ l: WideAngleLens) -> WideAngle.Point {
        let p = l.place(simd_normalize(d))!
        return WideAngle.Point((p.x / l.w + 1) / 2, (p.y / l.h + 1) / 2)
    }

    static func room(_ values: [String: Double], aspect: Double = 2.0 / 3) -> (SmartFilter, WideAngleLens) {
        var f = SmartFilter(.adaptiveWideAngle, values)
        let l = WideAngleLens.of(f, aspect: aspect)
        var g = WideAngle()
        for (a, b) in level { g.lines.append(.init(point(a, l), point(b, l), .horizontal)) }
        for (a, b) in plumb { g.lines.append(.init(point(a, l), point(b, l), .vertical)) }
        for (a, b) in deep.map({ seen($0, l) }) { g.lines.append(.init(point(a, l), point(b, l))) }
        f.wideAngle = g
        return (f, l)
    }

    /// How far the places of an edge stray from a straight line in the result, px of a picture 6000 wide.
    static func stray(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ r: WideAngleResult, _ l: WideAngleLens, aspect: Double = 2.0 / 3) -> (off: Double, angle: Double) {
        let q = (0...200).map { i -> SIMD2<Double> in
            let p = r.forward(point(a + (b - a) * (Double(i) / 200), l))
            return SIMD2(p.x * 6000, p.y * 6000 * aspect)
        }
        let e = q.last! - q[0]
        return (WideAngleResult.stray(q), atan2(e.y, e.x) * 180 / .pi)
    }

    @Test(arguments: [("rectilinear 10 mm", 1.0, 10.0, 1.0), ("rectilinear 14 mm", 1, 14, 1), ("fisheye 15 mm", 0, 15, 1), ("fisheye 10.5 mm on APS-C", 0, 10.5, 1.5)])
    func aRoomsEdgesComeBackStraight(_ name: String, _ correction: Double, _ focal: Double, _ crop: Double) {
        let (f, l) = Self.room(["correction": correction, "focal": focal, "crop": crop])
        let r = WideAngleResult.of(f, width: 6000, height: 4000)
        #expect(r.lineValid == Array(repeating: true, count: 6))
        for (a, b) in Self.level + Self.plumb + Self.deep.map({ Self.seen($0, l) }) { #expect(Self.stray(a, b, r, l).off < 0.25, "\(name)") }
        for (a, b) in Self.level { #expect(abs(Self.stray(a, b, r, l).angle) < 0.01, "\(name)") }
        for (a, b) in Self.plumb { #expect(abs(Self.stray(a, b, r, l).angle - 90) < 0.01, "\(name)") }
        // one drawn on past the picture's edge holds for as much of it as the picture has
        var past = f; past.wideAngle?.lines = [.init(Self.point(Self.deep[0].0, l), Self.point(Self.deep[0].1, l))]
        #expect(WideAngleResult.of(past, width: 6000, height: 4000).lineValid == [true])
        // without them the same edges are bent, so they are what straightens
        var none = f; none.wideAngle?.lines = []
        #expect(Self.stray(Self.level[0].0, Self.level[0].1, WideAngleResult.of(none, width: 6000, height: 4000), l).off > 40, "\(name)")
    }

    @Test func aPanoramasEdgesComeBackStraight() {
        let (f, l) = Self.room(["correction": 3], aspect: 0.5)
        let r = WideAngleResult.of(f, width: 6000, height: 3000)
        for (a, b) in Self.level + Self.plumb { #expect(Self.stray(a, b, r, l, aspect: 0.5).off < 0.5) }
        // a line over the panorama's own edge isn't one line in it
        var over = f; over.wideAngle = WideAngle(lines: [.init(.init(0.02, 0.4), .init(0.98, 0.4))])
        #expect(WideAngleResult.of(over, width: 6000, height: 3000).lineValid == [false])
    }

    /// The point of it: what is small keeps its shape wherever it stands. A ball near the corner of a 10 mm picture is drawn
    /// more than twice as long as it is wide.
    @Test func smallThingsKeepTheirShape() {
        let (full, l) = Self.room(["focal": 10])
        var f = full; f.wideAngle = WideAngle()
        func shape(_ to: (WideAngle.Point) -> WideAngle.Point) -> Double {
            let d = l.direction(SIMD2(l.w, l.h) * 0.9), (x, y) = l.frame(d)
            let q = (0..<72).map { i -> SIMD2<Double> in
                let t = Double(i) * .pi / 36, p = to(Self.point(d + (x * cos(t) + y * sin(t)) * 0.02, l))
                return SIMD2(p.x * 3, p.y * 2)
            }
            let m = q.reduce(.zero, +) / 72, r = q.map { simd_length($0 - m) }
            return r.max()! / r.min()!
        }
        #expect(shape { $0 } > 2)
        #expect(shape(WideAngleResult.of(f, width: 6000, height: 4000).forward) < 1.2)
        #expect(shape(WideAngleResult.of(full, width: 6000, height: 4000).forward) < 1.6, "and nearly so with the room's edges straight")
    }

    @Test func aLineCanBeHeldAtAnAngle() {
        let (room, l) = Self.room(["focal": 14])
        var f = room
        f.wideAngle?.lines = [.init(Self.point(Self.level[0].0, l), Self.point(Self.level[0].1, l), .fixed(12))]
        #expect(abs(Self.stray(Self.level[0].0, Self.level[0].1, WideAngleResult.of(f, width: 6000, height: 4000), l).angle - 12) < 0.01)
    }

    /// Inside a polygon the picture stays flat: lines nobody drew are straight too.
    @Test func whatsInsideAPolygonStaysFlat() {
        let (room, l) = Self.room(["correction": 0, "focal": 15])
        var f = room
        let c = [SIMD3(-Self.X, -Self.Y, Self.Z), SIMD3(Self.X, -Self.Y, Self.Z), SIMD3(Self.X, Self.Y, Self.Z), SIMD3(-Self.X, Self.Y, Self.Z)]
        let inside = (SIMD3(-2.2, -0.9, Self.Z), SIMD3(1.9, 1.1, Self.Z))
        f.wideAngle = WideAngle(lines: [.init(Self.point(c[0], l), Self.point(c[1], l)), .init(Self.point(c[2], l), Self.point(c[3], l))])
        let lines = Self.stray(inside.0, inside.1, WideAngleResult.of(f, width: 6000, height: 4000), l).off
        f.wideAngle = WideAngle(polygons: [.init(c.map { Self.point($0, l) })])
        let r = WideAngleResult.of(f, width: 6000, height: 4000)
        #expect(r.polygonValid == [true])
        for i in 0..<4 { #expect(Self.stray(c[i], c[(i + 1) % 4], r, l).off < 0.5) }
        let flat = Self.stray(inside.0, inside.1, r, l).off
        #expect(flat < 3 && flat < lines / 3, "\(flat) px, \(lines) with two sides only")
    }

    /// A lens profile's own bend: Auto takes it off with the rest.
    @Test func autoGoesByTheLensProfile() {
        var f = SmartFilter(.adaptiveWideAngle, ["correction": 2])
        var p = LensProfileCorrection()
        p.frameAspect = 1.5
        p.distortion = LensRadialModel(cx: 0.51, cy: 0.49, fx: 14.0 / 36, fy: 14.0 / 36, k1: -0.05, k2: 0.008)
        f.wideAngle = WideAngle(profile: p)
        let l = WideAngleLens.of(f, aspect: 2.0 / 3)
        #expect(l.radial != nil && abs(l.f - 14 / WideAngleLens.film) < 0.01)
        for (a, b) in Self.level + Self.plumb + Self.deep.map({ Self.seen($0, l) }) { f.wideAngle?.lines.append(.init(Self.point(a, l), Self.point(b, l))) }
        let r = WideAngleResult.of(f, width: 6000, height: 4000)
        for (a, b) in Self.level + Self.plumb + Self.deep.map({ Self.seen($0, l) }) { #expect(Self.stray(a, b, r, l).off < 0.25) }
    }

    @Test func thereAndBack() {
        var (f, _) = Self.room(["focal": 12, "scale": 130])
        f.wideAngle?.moveX = 0.05; f.wideAngle?.moveY = -0.03
        let r = WideAngleResult.of(f, width: 3000, height: 2000)
        for x in stride(from: 0.0, through: 1, by: 0.1) { for y in stride(from: 0.0, through: 1, by: 0.1) {
            let q = r.back(r.forward(.init(x, y)))
            #expect(q.map { hypot($0.x - x, $0.y - y) < 1e-6 } == true)
        } }
        let m = r.forward(.init(0.5, 0.5))
        #expect(abs(m.x - 0.55) < 1e-6 && abs(m.y - 0.47) < 1e-6, "the middle goes where Move puts it")
    }

    // MARK: Pixels

    /// The room drawn through a lens: white, its edges black, 3 px wide or more.
    static func picture(_ l: WideAngleLens, _ w: Int, _ h: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)); ctx.setLineWidth(5)
        for (a, b) in level + plumb {
            ctx.addLines(between: (0...200).map { i in
                let p = point(a + (b - a) * (Double(i) / 200), l)
                return CGPoint(x: p.x * Double(w), y: (1 - p.y) * Double(h))
            })
            ctx.strokePath()
        }
        return ctx.makeImage()!
    }

    /// The middle of the dark line in each column (or row) of the rendered picture, along an edge.
    static func traced(_ px: (w: Int, h: Int, p: [Float]), _ a: CGPoint, _ b: CGPoint) -> [SIMD2<Double>] {
        let across = abs(b.x - a.x) > abs(b.y - a.y), n = 60
        return (3...(n - 3)).compactMap { i in
            let t = CGFloat(i) / CGFloat(n), p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            var sum = 0.0, at = 0.0
            for k in -9...9 {
                let x = across ? Int(p.x) : Int(p.x) + k, y = across ? Int(p.y) + k : Int(p.y)
                guard x >= 0, y >= 0, x < px.w, y < px.h else { return nil }
                let d = 1 - Double(px.p[(y * px.w + x) * 4 + 1])
                sum += d; at += d * (Double(across ? y : x) + 0.5)
            }
            return sum > 1 ? (across ? SIMD2(Double(Int(p.x)) + 0.5, at / sum) : SIMD2(at / sum, Double(Int(p.y)) + 0.5)) : nil
        }
    }

    @Test(arguments: [(0.0, 15.0), (1, 12)]) func thePixelsAreStraight(_ correction: Double, _ focal: Double) throws {
        let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("WideAngle\(Int(focal)).photon", isDirectory: true))
        try package.ensureFolders()
        let (f, l) = Self.room(["correction": correction, "focal": focal]), w = 1200, h = 800
        let id = try package.addAsset(image: Self.picture(l, w, h), format: .legacy)
        var layer = DocLayer(.image(ImageContent(assetID: id, pixelWidth: w, pixelHeight: h, transform: LayerTransform(x: 600, y: 400))))
        layer.filters = [f]
        let doc = PhotonDocument(canvas: DocCanvas(width: w, height: h), layers: [layer])
        let r = WideAngleResult.of(f, width: Double(w), height: Double(h)), out = DocumentRenderer(package: package).render(doc, scale: 1)
        let px = TestImages.pixels(out)
        for (a, b) in Self.level + Self.plumb {
            let p = r.forward(Self.point(a, l)), q = r.forward(Self.point(b, l))
            let t = Self.traced(px, CGPoint(x: p.x * 1200, y: p.y * 800), CGPoint(x: q.x * 1200, y: q.y * 800))
            #expect(t.count > 45)
            #expect(WideAngleResult.stray(t) < 0.35, "\(WideAngleResult.stray(t)) px at 1200 × 800")
        }
        // a smaller render is the same picture, smaller
        let half = TestImages.pixels(DocumentRenderer(package: package).render(doc, scale: 0.5))
        let p = r.forward(Self.point(Self.level[0].0, l)), q = r.forward(Self.point(Self.level[0].1, l))
        let t = Self.traced(half, CGPoint(x: p.x * 600, y: p.y * 400), CGPoint(x: q.x * 600, y: q.y * 400))
        #expect(t.allSatisfy { abs($0.y - (p.y + q.y) / 2 * 400) < 0.5 })
    }

    // MARK: Saved

    @Test func savedAndReadBack() throws {
        var (f, _) = Self.room(["focal": 12.5, "crop": 1.52])
        f.wideAngle?.polygons = [.init([.init(0.1, 0.1), .init(0.4, 0.1), .init(0.4, 0.5)])]
        f.wideAngle?.lines[0].bend = 0.02
        f.wideAngle?.lines[1].orientation = .fixed(12)
        #expect(try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(f)) == f)
        let plain = try #require(String(data: JSONEncoder().encode(SmartFilter(.gaussianBlur)), encoding: .utf8))
        #expect(!plain.contains("wideAngle"), "other filters are written as before")
        // a broken constraint is left out, not the whole filter
        let odd = try JSONDecoder().decode(SmartFilter.self, from: Data(#"{"kind":"adaptiveWideAngle","values":{"focal":14},"wideAngle":{"polygons":[{"id":"6E0B1C1E-0B1C-4E5B-9C3E-2B1D4F6A7B8C","points":[{"x":0,"y":0}]}]}}"#.utf8))
        #expect(odd.value("focal") == 14 && odd.wideAngle?.isEmpty == true)
    }

    @Test func asWords() throws {
        var f = try SmartFilterParams.apply([("correction", "fisheye"), ("focal", "15"), ("line", "10:20:90:21:horizontal"), ("line", "10:20:12:90:v:bend=3"),
                                             ("line", "5:5:50:60:30"), ("polygon", "10:10:40:10:40:50:10:50"), ("move", "2:-3")], to: SmartFilter(.adaptiveWideAngle))
        let g = try #require(f.wideAngle)
        #expect(f.value("correction") == 0 && g.lines.map(\.orientation) == [.horizontal, .vertical, .fixed(30)] && g.lines[1].bend == 0.03)
        #expect(g.polygons.first?.points.count == 4 && g.moveX == 0.02 && g.moveY == -0.03)
        #expect(SmartFilterParams.describe(f)["line"] == "10:20:90:21:horizontal 10:20:12:90:vertical:bend=3 5:5:50:60:30")
        f = try SmartFilterParams.apply([("remove-line", "1")], to: f)
        #expect(f.wideAngle?.lines.count == 2)
        f = try SmartFilterParams.apply([("constraints", "none")], to: f)
        #expect(f.wideAngle?.isEmpty == true)
        #expect(throws: SmartFilterParams.BadValue.self) { try SmartFilterParams.apply([("line", "10:20")], to: f) }
        #expect(throws: SmartFilterParams.BadValue.self) { try SmartFilterParams.apply([("line", "1:1:2:2")], to: SmartFilter(.gaussianBlur)) }
    }

    @Test func theLensComesFromThePhoto() {
        let c = LensProfileContext(shot: LensShotInfo(make: "Nikon", model: "Z 6", lens: "AF Fisheye-Nikkor 16mm", focalLength: 16), layerSize: CGSize(width: 6000, height: 4000))
        let f = SmartFilter.wideAngle(for: c, library: .at([]))
        #expect(f.value("correction") == 0 && f.value("focal") == 16)
        var s = LensShotInfo(make: "Sigma", model: "fp", lens: "10-18mm", focalLength: 10); s.cropFactor = 1.53
        let g = SmartFilter.wideAngle(for: LensProfileContext(shot: s, layerSize: CGSize(width: 6000, height: 4000)), library: .at([]))
        #expect(g.value("correction") == 1 && g.value("focal") == 10 && g.value("crop") == 1.53)
        #expect(SmartFilter.wideAngle(for: LensProfileContext(layerSize: CGSize(width: 8000, height: 4000)), library: .at([])).value("correction") == 3)
        #expect(WideAngle.problem(.auto, size: .zero, profile: nil) != nil && WideAngle.problem(.spherical, size: CGSize(width: 3, height: 2), profile: nil) != nil)
        #expect(WideAngle.problem(.perspective, size: CGSize(width: 3, height: 2), profile: nil) == nil)
    }
}
