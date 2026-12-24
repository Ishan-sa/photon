import CoreGraphics
import CoreImage
import Foundation
import simd
import Testing
@testable import PhotonCore

struct VanishingPointTests {
    /// A made-up room: a camera, and two walls square to each other that meet at a corner, 400 × 300.
    /// A wall point is the corner plus `a` along the wall and `b` down.
    enum Room {
        static let W = 400, H = 300, f = 380.0, height = 240.0
        static let corner = SIMD3(-10.0, -110, 520)
        static let left = simd_normalize(SIMD3(-0.75, 0, -0.66)), right = SIMD3(-left.z, 0, left.x)
        static func see(_ p: SIMD3<Double>) -> CGPoint { CGPoint(x: p.x / p.z * f + 200, y: p.y / p.z * f + 150) }
        static func wall(_ right: Bool, _ a: Double, _ b: Double) -> CGPoint { see(corner + (right ? self.right : left) * a + SIMD3(0, b, 0)) }
        /// Which wall is seen at a pixel, and where on it.
        static func hit(_ x: Double, _ y: Double) -> (right: Bool, a: Double, b: Double)? {
            let ray = SIMD3((x - 200) / f, (y - 150) / f, 1)
            var best: (Bool, Double, Double)?, near = Double.infinity
            for r in [false, true] {
                let d = r ? right : left, n = SIMD3(-d.z, 0, d.x), k = simd_dot(n, corner) / simd_dot(n, ray)
                let q = ray * k - corner, a = simd_dot(q, d)
                if k > 0, k < near, a >= 0 { best = (r, a, q.y); near = k }
            }
            return best
        }
        /// Checks, a colour for each wall, and a mark at (60, 80) of the right one.
        static func paint(_ right: Bool, _ a: Double, _ b: Double, mark: Bool) -> SIMD3<Double> {
            if mark, right, abs(a - 60) < 18, abs(b - 80) < 18 { return SIMD3(0.9, 0.1, 0.1) }
            let on = (Int((a / 24).rounded(.down)) + Int((b / 24).rounded(.down))) % 2 == 0
            return on ? SIMD3(0.7, 0.7, right ? 0.5 : 0.7) : SIMD3(0.35, 0.4, 0.4)
        }
        static func picture(mark: Bool = true, light: Double = 0, _ paint: ((Bool, Double, Double) -> SIMD3<Double>)? = nil) -> CIImage {
            var px = [UInt8](repeating: 255, count: W * H * 4)
            for y in 0..<H { for x in 0..<W {
                var c = SIMD3<Double>.zero
                for j in 0..<3 { for i in 0..<3 {
                    guard let h = hit(Double(x) + (Double(i) + 0.5) / 3, Double(y) + (Double(j) + 0.5) / 3) else { c += SIMD3(repeating: 0.2); continue }
                    c += (paint?(h.right, h.a, h.b) ?? Self.paint(h.right, h.a, h.b, mark: mark)) + light * h.a / 400
                } }
                for k in 0..<3 { px[(y * W + x) * 4 + k] = UInt8(max(0, min(255, (c[k] / 9 * 255).rounded()))) }
            } }
            return CIImage(bitmapData: Data(px), bytesPerRow: W * 4, size: CGSize(width: W, height: H), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }
        static var canvas: DocCanvas { DocCanvas(width: W, height: H) }
        /// The right wall's plane, corner side first: 0–200 along, 20–220 down.
        static var plane: PerspectivePlane {
            var p = PerspectivePlane([wall(true, 0, 20), wall(true, 200, 20), wall(true, 200, 220), wall(true, 0, 220)])
            p.lens = f                                                            // its uprights are upright: the corners can't tell
            return p
        }
    }

    func colour(_ v: VanishingPoint, _ p: CGPoint) -> SIMD3<Double> { v.color(at: p).map { SIMD3($0.r, $0.g, $0.b) } ?? .zero }

    /// The mean difference between two pictures of the room over part of a wall.
    func difference(_ v: VanishingPoint, _ truth: VanishingPoint, right: Bool, _ r: CGRect) -> Double {
        var sum = 0.0, n = 0.0
        for y in 0..<Room.H { for x in 0..<Room.W {
            guard let h = Room.hit(Double(x) + 0.5, Double(y) + 0.5), h.right == right, r.contains(CGPoint(x: h.a, y: h.b)) else { continue }
            let d = simd_abs(colour(v, CGPoint(x: x, y: y)) - colour(truth, CGPoint(x: x, y: y)))
            sum += (d.x + d.y + d.z) / 3; n += 1
        } }
        return sum / n
    }

    @Test func findsTheCameraAndTheProportions() throws {
        let s = try #require(PerspectiveSet(Room.plane, with: [Room.plane], canvas: CGSize(width: Room.W, height: Room.H)))
        #expect(s.quality == .good)
        #expect(abs(s.focal - Room.f) < 1)
        #expect(abs(s.faces[0].width / s.faces[0].height - 1) < 0.005)              // 200 × 200 on the wall
        // the camera tipped down: the corners say what the lens is
        let c = cos(0.35), n = sin(0.35)
        let tipped = PerspectivePlane([(0.0, 20.0), (200, 20), (200, 220), (0, 220)].map { a, b in
            let p = Room.corner + Room.right * a + SIMD3(0, b, 0)
            return Room.see(SIMD3(p.x, p.y * c - p.z * n + 180, p.y * n + p.z * c))
        })
        let t = try #require(PerspectiveSet(tipped, with: [tipped], canvas: CGSize(width: Room.W, height: Room.H)))
        #expect(t.quality == .good && abs(t.focal - Room.f) < 1 && abs(t.faces[0].width / t.faces[0].height - 1) < 0.005)
        // where a point of the wall is on it
        let w = try #require(s.flat(Room.wall(true, 50, 120)))
        #expect(abs(w.x / s.faces[0].width - 0.25) < 1e-3 && abs(w.y / s.faces[0].height - 0.5) < 1e-3)
    }

    @Test func aPlaneTornOffFollowsTheOtherWall() throws {
        let size = CGSize(width: Room.W, height: Room.H), s = try #require(PerspectiveSet(Room.plane, with: [Room.plane], canvas: size))
        // pulled out of the edge at the corner (from corner 3 to corner 0) to 150 along the left wall
        let fold = try #require(s.fold(from: Room.plane.id == s.root ? Room.plane.id : s.root!, edge: 3, to: Room.wall(false, 150, 120)))
        #expect(abs(fold.depth - 0.75) < 0.01)
        let p = Room.plane, both = [p, PerspectivePlane(PerspectivePlane.Fold(parent: p.id, edge: 3, depth: fold.depth, angle: fold.angle))]
        let t = try #require(PerspectiveSet(p, with: both, canvas: size))
        #expect(t.faces.count == 2)
        let far = [Room.wall(false, 150, 220), Room.wall(false, 150, 20)], q = t.faces[1].quad
        for c in far { #expect(q.map { hypot($0.x - c.x, $0.y - c.y) }.min()! < 1.5) }
        // and unfolds next to it: the same distance along both walls
        let a = try #require(t.flat(Room.wall(true, 40, 120))), b = try #require(t.flat(Room.wall(false, 40, 120))), mid = try #require(t.flat(Room.wall(true, 0.01, 120)))
        #expect(abs(hypot(a.x - mid.x, a.y - mid.y) - hypot(b.x - mid.x, b.y - mid.y)) < 0.5)
        #expect(abs(a.y - b.y) < 0.5)
        // there and back
        #expect(hypot(t.canvas(b)!.x - Room.wall(false, 40, 120).x, t.canvas(b)!.y - Room.wall(false, 40, 120).y) < 0.01)
    }

    @Test func badCornersAreNoPlane() {
        let size = CGSize(width: 400, height: 300)
        func q(_ c: [(Double, Double)]) -> PerspectiveSet? { let p = PerspectivePlane(c.map { CGPoint(x: $0.0, y: $0.1) }); return PerspectiveSet(p, with: [p], canvas: size) }
        #expect(q([(10, 10), (100, 100), (100, 10), (10, 100)]) == nil)              // crossed
        #expect(q([(10, 10), (100, 10), (30, 30), (10, 100)]) == nil)                // dented
        #expect(q([(10, 10), (10, 10), (100, 100), (10, 100)]) == nil)
        #expect(q([(10, 10), (100, 10), (100, 100), (10, 100)])?.quality == .good)   // seen straight on
        #expect(q([(150, 100), (250, 100), (330, 260), (240, 130)])?.quality ?? .invalid != .good)
    }

    /// The mark stamped over with the checks beside it: as if it had never been there.
    @Test func stampingFollowsThePerspective() throws {
        let v = VanishingPoint(Room.picture(), canvas: Room.canvas, planes: [Room.plane]), clean = VanishingPoint(Room.picture(mark: false), canvas: Room.canvas)
        let area = CGRect(x: 38, y: 58, width: 44, height: 44)
        #expect(difference(v, clean, right: true, area) > 0.1)
        v.setSource(Room.wall(true, 60 + 48, 80 + 48))
        let k = v.sets[0].faces[0].width / 200
        v.beginStroke(.stamp, brush: .init(diameter: 60 * k, hardness: 100), at: Room.wall(true, 60, 80))
        v.endStroke()
        #expect(difference(v, clean, right: true, area) < 0.012)
        #expect(difference(v, clean, right: true, CGRect(x: 110, y: 30, width: 60, height: 60)) < 0.002)     // nothing else moved
        v.undo()
        #expect(difference(v, clean, right: true, area) > 0.1)
        v.redo()
        #expect(difference(v, clean, right: true, area) < 0.012)
    }

    /// A copy taken round the corner lands on the other wall in its perspective.
    @Test func aCopyGoesRoundTheCorner() throws {
        let p = Room.plane, both = [p, PerspectivePlane(PerspectivePlane.Fold(parent: p.id, edge: 3, depth: 0.75, angle: 90))]
        let v = VanishingPoint(Room.picture(), canvas: Room.canvas, planes: both)
        let v2 = v.sets[0].faces.count == 2 && v.sets[0].face(at: Room.wall(false, 60, 100)) == 1 ? v
            : VanishingPoint(Room.picture(), canvas: Room.canvas, planes: [p, PerspectivePlane(PerspectivePlane.Fold(parent: p.id, edge: 3, depth: 0.75, angle: 270))])
        v2.select(from: Room.wall(true, 36, 56), to: Room.wall(true, 84, 104))
        #expect(v2.marquee != nil)
        #expect(v2.float())
        let start = try #require(v2.piece)
        v2.movePiece(from: start, grabbed: Room.wall(true, 60, 80), to: Room.wall(false, 60, 80))
        // the mark, seen on the left wall
        let truth = VanishingPoint(Room.picture { r, a, b in
            if !r, abs(a - 60) < 24, abs(b - 80) < 24 { return Room.paint(true, 60 - (a - 60), b, mark: true) }
            return Room.paint(r, a, b, mark: true)
        }, canvas: Room.canvas)
        #expect(difference(v2, truth, right: false, CGRect(x: 38, y: 58, width: 44, height: 44)) < 0.02)
        #expect(difference(v2, truth, right: true, CGRect(x: 10, y: 30, width: 150, height: 150)) < 0.002)   // the first is still there
        // across the corner: half on each wall
        v2.movePiece(from: start, grabbed: Room.wall(true, 60, 80), to: Room.wall(true, 1, 80))
        #expect(simd_distance(colour(v2, Room.wall(true, 10, 80)), SIMD3(0.9, 0.1, 0.1)) < 0.06)
        #expect(simd_distance(colour(v2, Room.wall(false, 10, 80)), SIMD3(0.9, 0.1, 0.1)) < 0.06)
        // only one plane at a time
        v2.multi = false
        v2.refresh()
        #expect(simd_distance(colour(v2, Room.wall(false, 10, 80)), SIMD3(0.9, 0.1, 0.1)) > 0.2)
    }

    /// Undo puts a floating piece, one put down, and the planes back as they were, step by step.
    @Test func undoOfPieces() throws {
        let v = VanishingPoint(Room.picture(), canvas: Room.canvas, planes: [Room.plane]), was = VanishingPoint(Room.picture(), canvas: Room.canvas), all = CGRect(x: 0, y: 0, width: 400, height: 240)
        v.select(from: Room.wall(true, 36, 56), to: Room.wall(true, 84, 104))
        v.float()
        v.movePiece(from: v.piece!, grabbed: Room.wall(true, 60, 80), to: Room.wall(true, 130, 150))
        v.drop()
        #expect(difference(v, was, right: true, all) > 0.003)
        v.undo()
        #expect(v.piece != nil)
        v.undo()
        #expect(v.piece == nil && v.marquee != nil && !v.canUndo)
        #expect(difference(v, was, right: true, all) == 0)
        v.redo(); v.redo()
        #expect(v.piece == nil && difference(v, was, right: true, all) > 0.003)
        // a stroke now takes from what's there
        v.setSource(Room.wall(true, 130, 150))
        v.beginStroke(.stamp, brush: .init(diameter: 20, hardness: 100), at: Room.wall(true, 170, 60)); v.endStroke()
        #expect(simd_distance(colour(v, Room.wall(true, 170, 60)), SIMD3(0.9, 0.1, 0.1)) < 0.05)
    }

    /// Light that falls off along the wall: healed, the copy takes the light where it lands.
    @Test func healMatchesTheLight() throws {
        func plain(_ r: Bool, _ a: Double, _ b: Double) -> SIMD3<Double> {
            r && abs(a - 60) < 18 && abs(b - 80) < 18 ? SIMD3(0.8, 0.1, 0.1) : SIMD3(0.4, 0.45, 0.5)
        }
        let lit = Room.picture(light: 0.8, plain), clean = VanishingPoint(Room.picture(light: 0.8) { _, _, _ in SIMD3(0.4, 0.45, 0.5) }, canvas: Room.canvas), area = CGRect(x: 38, y: 58, width: 44, height: 44)
        var off: [PlaneHeal: Double] = [:]
        for h in PlaneHeal.allCases {
            let v = VanishingPoint(lit, canvas: Room.canvas, planes: [Room.plane]), k = v.sets[0].faces[0].width / 200
            v.setSource(Room.wall(true, 150, 80))
            v.beginStroke(.stamp, brush: .init(diameter: 64 * k, hardness: 90, heal: h), at: Room.wall(true, 60, 80)); v.endStroke()
            off[h] = difference(v, clean, right: true, area)
        }
        #expect(off[.off]! > 0.1)
        #expect(off[.on]! < 0.01)
        #expect(off[.luminance]! < 0.01)                                             // the light is grey here
    }

    /// The brush lays its colour, round on the wall; with Heal on it takes the surroundings' colour.
    @Test func brush() throws {
        let v = VanishingPoint(Room.picture(mark: false) { _, _, _ in SIMD3(0.5, 0.5, 0.5) }, canvas: Room.canvas, planes: [Room.plane]), k = v.sets[0].faces[0].width / 200
        v.beginStroke(.color(RGB(0, 1, 0)), brush: .init(diameter: 40 * k, hardness: 100), at: Room.wall(true, 100, 100)); v.endStroke()
        for (a, b, green) in [(100.0, 100.0, true), (117, 100, true), (100, 83, true), (124, 100, false), (100, 124, false), (83, 100, true), (76, 100, false)] {
            #expect((colour(v, Room.wall(true, a, b)).y > 0.9) == green, "\(a), \(b)")
        }
        v.beginStroke(.color(RGB(0, 1, 0)), brush: .init(diameter: 40 * k, hardness: 100, heal: .on), at: Room.wall(true, 40, 60)); v.endStroke()
        #expect(simd_distance(colour(v, Room.wall(true, 40, 60)), SIMD3(repeating: 0.5)) < 0.02)
        // off the planes it's a plain round brush; and clipped, a stroke stays on its plane
        v.beginStroke(.color(RGB(1, 0, 0)), brush: .init(diameter: 20, hardness: 100), at: CGPoint(x: 30, y: 20)); v.endStroke()
        #expect(colour(v, CGPoint(x: 38, y: 20)).x > 0.9 && colour(v, CGPoint(x: 43, y: 20)).x < 0.9)
        v.beginStroke(.color(RGB(0, 0, 1)), brush: .init(diameter: 60 * k, hardness: 100), at: Room.wall(true, 100, 215)); v.endStroke()
        #expect(colour(v, Room.wall(true, 100, 218)).z > 0.9 && colour(v, Room.wall(true, 100, 226)).z < 0.9)
        v.undo()
        v.clip = false
        v.beginStroke(.color(RGB(0, 0, 1)), brush: .init(diameter: 60 * k, hardness: 100), at: Room.wall(true, 100, 215)); v.endStroke()
        #expect(colour(v, Room.wall(true, 100, 226)).z > 0.9)
    }

    @Test func pastedPicturesAndTransform() throws {
        let ctx = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 40))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 30, y: 0, width: 30, height: 40))
        let v = VanishingPoint(Room.picture(), canvas: Room.canvas, planes: [Room.plane]), blue = SIMD3(0.0, 0, 1), yellow = SIMD3(1.0, 1, 0)
        v.paste(ctx.makeImage()!)
        #expect(simd_distance(colour(v, CGPoint(x: 5, y: 5)), blue) < 0.02 && simd_distance(colour(v, CGPoint(x: 55, y: 35)), yellow) < 0.02)
        v.movePiece(from: v.piece!, grabbed: CGPoint(x: 30, y: 20), to: Room.wall(true, 100, 100))
        #expect(v.piece?.root == v.planes[0].id)
        #expect(simd_distance(colour(v, Room.wall(true, 95, 100)), blue) < 0.02 && simd_distance(colour(v, Room.wall(true, 105, 100)), yellow) < 0.02)
        #expect(simd_distance(colour(v, CGPoint(x: 5, y: 5)), blue) > 0.3)           // no longer in the corner
        v.flip(horizontal: true)
        #expect(simd_distance(colour(v, Room.wall(true, 95, 100)), yellow) < 0.02 && simd_distance(colour(v, Room.wall(true, 105, 100)), blue) < 0.02)
        v.discardPiece()
        #expect(difference(v, VanishingPoint(Room.picture(), canvas: Room.canvas), right: true, CGRect(x: 0, y: 0, width: 400, height: 240)) == 0)
    }

    @Test func aSelectionLimitsIt() {
        let half = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 300)).composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300)))
        let v = VanishingPoint(Room.picture(), canvas: Room.canvas, selection: half)
        v.beginStroke(.color(RGB(0, 1, 0)), brush: .init(diameter: 40, hardness: 100), at: CGPoint(x: 200, y: 150)); v.endStroke()
        #expect(colour(v, CGPoint(x: 190, y: 150)).y > 0.99 && colour(v, CGPoint(x: 210, y: 150)).y < 0.8)
    }

    @Test func measures() throws {
        let v = VanishingPoint(Room.picture(), canvas: Room.canvas, planes: [Room.plane])
        let a = try #require(v.measure(Room.wall(true, 20, 40), Room.wall(true, 120, 40))), b = try #require(v.measure(Room.wall(true, 20, 40), Room.wall(true, 20, 90)))
        #expect(abs(a.length / b.length - 2) < 0.01)
        #expect(abs(abs(a.angle - b.angle) - 90) < 0.5)
        #expect(v.measure(CGPoint(x: 2, y: 2), CGPoint(x: 9, y: 9)) == nil)
    }

    // MARK: In a document

    static func scratch() throws -> DocumentPackage {
        try DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("vp-\(UUID().uuidString).photon"))
    }

    @Test func planesFollowTheCanvasAndAreKept() throws {
        var d = PhotonDocument(canvas: Room.canvas)
        let p = Room.plane
        d.planes = [p, PerspectivePlane(PerspectivePlane.Fold(parent: p.id, edge: 3, depth: 0.5))]
        let back = try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d))
        #expect(back.planes == d.planes)
        // cropped: the camera's middle is where it was on the picture, so the same planes come out
        let crop = CanvasRemap(map: CGAffineTransform(translationX: -100, y: -30), oldSize: d.size, newSize: CGSize(width: 250, height: 200)).apply(to: d)
        let a = try #require(PerspectiveSet(d.planes[0], with: d.planes, canvas: d.size)), b = try #require(PerspectiveSet(crop.planes[0], with: crop.planes, canvas: crop.size))
        #expect(abs(a.focal - b.focal) < 0.01)
        for (m, n) in zip(a.faces.flatMap(\.quad), b.faces.flatMap(\.quad)) { #expect(hypot(m.x - 100 - n.x, m.y - 30 - n.y) < 0.01) }
    }

    /// A 24 mm photo at half size, and the same one cropped: new planes start with its lens.
    @Test func readsThePhotosLens() throws {
        let pkg = try Self.scratch()
        try pkg.ensureFolders()
        defer { try? FileManager.default.removeItem(at: pkg.directory) }
        let c = try #require(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func photo(_ name: String, _ exif: [CFString: Any]) throws -> PhotonDocument {
            let url = pkg.assetURL(name)
            let out = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(out, try #require(c.makeImage()), [kCGImagePropertyExifDictionary: exif] as CFDictionary)
            #expect(CGImageDestinationFinalize(out))
            let i = ImageContent(assetID: name, pixelWidth: 600, pixelHeight: 400, transform: LayerTransform(x: 150, y: 100, scaleX: 0.5, scaleY: 0.5))
            return PhotonDocument(canvas: DocCanvas(width: 300, height: 200), layers: [DocLayer(.image(i), name: "Photo")])
        }
        var d = try photo("a.jpg", [kCGImagePropertyExifFocalLenIn35mmFilm: 24])
        let lens = try #require(d.photoLens(pkg))
        #expect(abs(lens.length - 24 / 43.267 * hypot(300, 200)) < 0.01 && lens.centre == CGPoint(x: 150, y: 100))
        let v = VanishingPoint(d, active: d.layers[0].id, renderer: DocumentRenderer(package: pkg))
        #expect(v.addPlane([CGPoint(x: 50, y: 50), CGPoint(x: 200, y: 70), CGPoint(x: 200, y: 140), CGPoint(x: 50, y: 160)]) != nil)
        #expect(v.planes[0].lens == lens.length && v.planes[0].centre == lens.centre)
        // straight verticals say nothing of the lens: the photo's is what counts
        #expect(abs((v.sets.first?.focal ?? 0) - lens.length) < 0.01)
        if case .image(var i) = d.layers[0].content {
            i.settings.crop.w = 0.5
            d.layers[0].content = .image(i)
        }
        #expect(d.photoLens(pkg)?.centre == nil)
        #expect(try photo("b.jpg", [:]).photoLens(pkg) == nil)
    }
}
