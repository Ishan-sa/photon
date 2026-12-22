import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Photos mode's masks: adding, subtracting and inverting in any order, the same place in the
/// preview and the export, and following the photo through its geometry.
struct PhotoMaskTests {
    static let W = 480, H = 320
    let dir: URL
    let src: SourceImage
    init() throws {
        dir = TestImages.dir()
        src = try PhotoColours.picture(Self.W, Self.H, dir: dir) { x, y in
            [0.15 + 0.7 * Double(x) / 480, 0.3 + 0.4 * Double(y) / 320, 0.75 - 0.5 * Double(x) / 480]
        }
    }

    static let pieces: [(String, MaskShape)] = [
        ("brush", .stroke(BrushStroke(points: [CurvePoint(0.2, 0.3), CurvePoint(0.7, 0.6)], size: 0.2, hardness: 0.3, flow: 0.6, opacity: 0.8))),
        ("gradient", .linear(x1: 0.2, y1: 0.1, x2: 0.8, y2: 0.7)),
        ("radial", .radial(cx: 0.55, cy: 0.45, rx: 0.3, ry: 0.25, feather: 0.6)),
        ("luminance", .luminance(lo: 0.4, hi: 0.6, feather: 0.4)),
        ("colour", .colorRange(color: RGB(0.7, 0.55, 0.4), range: 0.4)),
        ("subject", .subject),
        ("background", .background),
    ]

    /// The red channel of a mask.
    static func values(_ m: CIImage) -> [Float] {
        let w = Int(m.extent.width), h = Int(m.extent.height)
        var px = [Float](repeating: 0, count: w * h * 4)
        TestImages.ctx.render(m, toBitmap: &px, rowBytes: w * 16, bounds: m.extent, format: .RGBAf, colorSpace: nil)
        return stride(from: 0, to: px.count, by: 4).map { px[$0] }
    }

    func primed(_ key: String) {
        SubjectMasker.prime(key, MaskRenderer.draw([MaskItem(.add, .radial(cx: 0.5, cy: 0.5, rx: 0.25, ry: 0.4, feather: 0.3))], w: Self.W, h: Self.H))
    }

    /// Every pair of tools, both ops, both orders, with and without Invert: white paints
    /// m + a − ma, black m(1 − a), and Invert is 1 − all of it.
    @Test func addSubtractAndInvertAreExactInEveryOrder() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let base = Pipeline.develop(src, EditSettings(), maxDimension: nil), key = "mask-test-\(UUID().uuidString)"
        primed(key)
        func render(_ m: Mask) -> [Float] { Self.values(MaskRenderer.render(m, base: base, subject: { SubjectMasker.mask(for: base, key: key) }, key: key)) }
        let alone = Self.pieces.map { render(Mask(base: 0, items: [MaskItem(.add, $0.1)])) }
        for (n, a) in alone.enumerated() { #expect(a.max()! > 0.5 && a.min()! < 0.5, "\(Self.pieces[n].0) covers something") }
        for i in alone.indices { for j in alone.indices where i != j {
            for (p, q) in [(MaskOp.add, MaskOp.add), (.add, .subtract), (.subtract, .add), (.subtract, .subtract)] {
                for start in [0.0, 1] { for invert in [false, true] {
                    var m = Mask(base: start, items: [MaskItem(p, Self.pieces[i].1), MaskItem(q, Self.pieces[j].1)]); m.invert = invert; m.density = 0.75
                    let got = render(m)
                    var worst: Float = 0
                    for k in stride(from: 0, to: got.count, by: 11) {
                        var v = Float(start)
                        for (op, a) in [(p, alone[i][k]), (q, alone[j][k])] { v = op == .add ? v + a - v * a : v * (1 - a) }
                        if invert { v = 1 - v }
                        worst = max(worst, abs(got[k] - (1 - 0.75 * (1 - v))))
                    }
                    #expect(worst < 0.012, "\(Self.pieces[i].0) \(p), \(Self.pieces[j].0) \(q), from \(start), invert \(invert): \(worst)")
                } }
            }
        } }
    }

    /// A gradient is as smooth as the light it changes: hundreds of steps a pixel apart, not 256.
    @Test func gradientsDontStep() {
        let m = MaskRenderer.draw([MaskItem(.add, .linear(x1: 0, y1: 0.5, x2: 1, y2: 0.5))], w: 2000, h: 8)
        let levels = Set(Self.values(m).prefix(2000))
        #expect(levels.count > 1500, "\(levels.count) levels over 2000 px")
        let r = MaskRenderer.draw([MaskItem(.add, .radial(cx: 0.5, cy: 0.5, rx: 0.5, ry: 200, feather: 1))], w: 2000, h: 8)
        #expect(Set(Self.values(r).prefix(1000)).count > 700)
    }

    static let geometry: [PhotoColours.Stage] = [
        PhotoColours.Stage(name: "plain", set: { _ in }),
        PhotoColours.Stage(name: "crop", set: { $0.crop = CropRect(x: 0.15, y: 0.2, w: 0.6, h: 0.65) }),
        PhotoColours.Stage(name: "90°", set: { $0.quarterTurns = 1 }),
        PhotoColours.Stage(name: "270° and crop", set: { $0.quarterTurns = 3; $0.crop = CropRect(x: 0.15, y: 0.2, w: 0.6, h: 0.65) }),
        PhotoColours.Stage(name: "transform", set: { $0.transform.rotate = 4; $0.transform.vertical = 25; $0.transform.scale = 110 }),
        PhotoColours.Stage(name: "distortion", set: { $0.lens.distortion = 60 }),
        PhotoColours.Stage(name: "all", set: { $0.quarterTurns = 1; $0.lens.distortion = -50; $0.transform.horizontal = 20; $0.crop = CropRect(x: 0.1, y: 0.1, w: 0.7, h: 0.6) }),
    ]

    /// The same mask in the preview and in the export.
    @Test(arguments: geometry)
    func previewMasksMatchTheExport(_ g: PhotoColours.Stage) throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, shape) in Self.pieces where name != "subject" && name != "background" {
            var e = EditSettings(); g.set(&e)
            e.layers = [PhotoColours.layer(.solidColor(.white)) { $0.mask = Mask(base: 0, items: [MaskItem(.add, shape)]) }]
            let big = Pipeline.render(src, e, maxDimension: nil), small = Pipeline.render(src, e, maxDimension: CGFloat(Self.W / 2))
            let a = TestImages.pixels(big), b = TestImages.pixels(small)
            var worst: Float = 0
            for y in stride(from: 4, to: b.h - 4, by: 3) { for x in stride(from: 4, to: b.w - 4, by: 3) {
                let fx = Double(x) + 0.5, fy = Double(y) + 0.5
                let X = min(a.w - 2, max(0, Int(fx * Double(a.w) / Double(b.w) - 0.5))), Y = min(a.h - 2, max(0, Int(fy * Double(a.h) / Double(b.h) - 0.5)))
                func at(_ i: Int, _ j: Int) -> Float { a.p[((Y + j) * a.w + X + i) * 4 + 1] }
                worst = max(worst, abs((at(0, 0) + at(1, 0) + at(0, 1) + at(1, 1)) / 4 - b.p[(y * b.w + x) * 4 + 1]))
            } }
            #expect(worst < 0.09, "\(name) with \(g.name): \(worst)")
        }
    }

    /// What Vision finds is found again when the photo's shape changes, distortion too.
    @Test func aSubjectIsLookedForAgainAfterADistortion() {
        defer { try? FileManager.default.removeItem(at: dir) }
        var e = EditSettings()
        let plain = Pipeline.subjectKey(src, e)
        #expect(plain == SubjectKey.photo(url: src.url, quarterTurns: 0, transform: TransformParams()), "stored subjects keep their names")
        e.lens.distortion = 80
        #expect(Pipeline.subjectKey(src, e) != plain)
        e.lens.distortion = 0; e.lens.vignetting = 40; e.light.exposure = 1
        #expect(Pipeline.subjectKey(src, e) == plain)
    }

    /// White paints what shows and black hides it, however the mask got to look the way it does.
    @Test func paintingAnInvertedMaskDoesWhatItSays() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let base = Pipeline.develop(src, EditSettings(), maxDimension: nil)
        func at(_ m: Mask, _ x: Double, _ y: Double) -> Float { Self.values(MaskRenderer.render(m, base: base, subject: nil))[Int(y * 320) * 480 + Int(x * 480)] }
        let dab = MaskShape.stroke(BrushStroke(points: [CurvePoint(0.8, 0.8)], size: 0.1, hardness: 1))
        var m = Mask(base: 0, items: [MaskItem(.add, .radial(cx: 0.3, cy: 0.3, rx: 0.1, ry: 0.1, feather: 0))]); m.invert = true
        var hide = m; hide.paint(.subtract, dab)
        #expect(at(m, 0.8, 0.8) == 1 && at(hide, 0.8, 0.8) == 0 && at(hide, 0.3, 0.3) == 0 && at(hide, 0.6, 0.2) == 1)
        hide.paint(.add, dab)
        #expect(at(hide, 0.8, 0.8) == 1)
        // a range on a mask that shows everything shows only the range; on one that hides everything too
        for start in [Mask(base: 1), Mask(base: 0), { var m = Mask(base: 0); m.invert = true; return m }(), { var m = Mask(base: 1); m.invert = true; return m }()] {
            var r = start; r.addRange(.radial(cx: 0.3, cy: 0.3, rx: 0.1, ry: 0.1, feather: 0))
            #expect(at(r, 0.3, 0.3) == 1 && at(r, 0.8, 0.8) == 0, "from \(start)")
        }
    }

    // MARK: Intersect

    private static func radial(_ x: Double, _ y: Double, _ r: Double) -> MaskShape { .radial(cx: x, cy: y, rx: r, ry: r, feather: 0) }
    private static func dab(_ x: Double, _ y: Double, _ size: Double = 0.1) -> BrushStroke { BrushStroke(points: [CurvePoint(x, y)], size: size, hardness: 1) }

    /// Intersect Mask With keeps what's in both, before and after an Invert, and on top of a soft edge multiplies.
    @Test func intersectKeepsWhatIsInBoth() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let base = Pipeline.develop(src, EditSettings(), maxDimension: nil)
        func at(_ m: Mask, _ x: Double, _ y: Double) -> Float { Self.values(MaskRenderer.render(m, base: base, subject: nil))[Int(y * 320) * 480 + Int(x * 480)] }
        var m = Mask(base: 0, items: [MaskItem(.add, Self.radial(0.4, 0.5, 0.2))])
        m.combine(.intersect, Self.radial(0.6, 0.5, 0.2))
        #expect(m.items.last?.intersects == true)
        #expect(at(m, 0.5, 0.5) == 1 && at(m, 0.3, 0.5) == 0 && at(m, 0.7, 0.5) == 0 && at(m, 0.05, 0.05) == 0)
        // turned over, with the switch and with the parts themselves
        var over = m; over.invert = true
        for o in [over, over.withoutInvert, DocumentSelection.inverse(m)] {
            #expect(at(o, 0.5, 0.5) == 0 && at(o, 0.3, 0.5) == 1 && at(o, 0.05, 0.05) == 1)
        }
        #expect(over.withoutInvert.items.allSatisfy { !$0.intersects }, "an inverted intersection adds what the shape isn't")
        // an inverted mask is intersected as it shows
        var hole = Mask(base: 0, items: [MaskItem(.add, Self.radial(0.4, 0.5, 0.2))]); hole.invert = true
        hole.combine(.intersect, Self.radial(0.6, 0.5, 0.2))
        #expect(at(hole, 0.7, 0.5) == 1 && at(hole, 0.5, 0.5) == 0 && at(hole, 0.05, 0.05) == 0)
        // a mask that shows everything leaves the shape; soft edges multiply; ranges and frozen masks too
        var all = Mask(base: 1); all.combine(.intersect, Self.radial(0.6, 0.5, 0.2))
        #expect(at(all, 0.6, 0.5) == 1 && at(all, 0.1, 0.5) == 0)
        let slope = MaskShape.linear(x1: 0, y1: 0.5, x2: 1, y2: 0.5)
        var soft = Mask(base: 0, items: [MaskItem(.add, slope)]); let one = at(soft, 0.5, 0.5)
        soft.combine(.intersect, slope)
        #expect(abs(at(soft, 0.5, 0.5) - one * one) < 0.01)
        let range = MaskShape.luminance(lo: 0, hi: 0.5, feather: 0.2)
        let r = at(Mask(base: 0, items: [MaskItem(.add, range)]), 0.5, 0.5)
        var both = Mask(base: 1); both.combine(.intersect, range)
        #expect(abs(at(both, 0.5, 0.5) - r) < 0.01)
        let grey = CIImage(color: CIColor(red: 0.25, green: 0.25, blue: 0.25)).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let frozen = MaskRenderer.render(Mask(base: 1, items: [MaskItem(.subtract, .raster(id: "x"), inverted: true)]), base: base, subject: nil, rasters: { _ in grey })
        let direct = MaskRenderer.render(Mask(base: 0, items: [MaskItem(.add, .raster(id: "x"))]), base: base, subject: nil, rasters: { _ in grey })
        #expect(abs(Self.values(frozen)[100] - Self.values(direct)[100]) < 0.01)
    }

    /// The strokes of an intersecting brush belong together, and its eraser takes away from the brush only.
    @Test func anIntersectingBrushIsOneShape() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let base = Pipeline.develop(src, EditSettings(), maxDimension: nil)
        func at(_ m: Mask, _ x: Double, _ y: Double) -> Float { Self.values(MaskRenderer.render(m, base: base, subject: nil))[Int(y * 320) * 480 + Int(x * 480)] }
        for inverted in [false, true] {
            var m = Mask(base: 0, items: [MaskItem(.add, Self.radial(0.5, 0.5, 0.45))])
            if inverted { m = m.withoutInvert; m = DocumentSelection.inverse(m); m.invert = true }
            m.intersectBrush(Self.dab(0.3, 0.5), erase: false)
            m.intersectBrush(Self.dab(0.7, 0.5), erase: false)
            #expect(at(m, 0.3, 0.5) == 1 && at(m, 0.7, 0.5) == 1 && at(m, 0.5, 0.5) == 0, "both dabs show")
            m.intersectBrush(Self.dab(0.7, 0.5), erase: true)
            #expect(at(m, 0.3, 0.5) == 1 && at(m, 0.7, 0.5) == 0)
            m.intersectBrush(Self.dab(0.7, 0.5), erase: false)
            #expect(at(m, 0.7, 0.5) == 1, "painting over what was erased brings it back")
            m.intersectBrush(Self.dab(0.02, 0.02), erase: false)
            #expect(at(m, 0.02, 0.02) == 0, "outside the mask stays hidden")
            #expect(at(DocumentSelection.inverse(m), 0.7, 0.5) == 0 && at(DocumentSelection.inverse(m), 0.5, 0.5) == 1)
            // only the eraser's strokes left: no brush, not an empty one
            var left = m; left.items.removeAll { $0.intersects && !$0.erases }
            #expect(at(left, 0.5, 0.5) == 1)
        }
        // erasing first has only the mask to erase from
        var first = Mask(base: 1); first.intersectBrush(Self.dab(0.3, 0.5), erase: true)
        #expect(at(first, 0.3, 0.5) == 0 && at(first, 0.7, 0.5) == 1)
    }

    /// Saved, moved, turned and named: the switch goes along, and masks from before read as they did.
    @Test func intersectionsAreKept() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        var m = Mask(base: 0, items: [MaskItem(.add, Self.radial(0.4, 0.5, 0.2))])
        let plain = try JSONEncoder().encode(m)
        #expect(!String(decoding: plain, as: UTF8.self).contains("inverted"), "older masks are written as before")
        #expect(try JSONDecoder().decode(Mask.self, from: plain) == m)
        m.combine(.intersect, Self.radial(0.6, 0.5, 0.2))
        m.intersectBrush(Self.dab(0.5, 0.5), erase: false); m.intersectBrush(Self.dab(0.55, 0.5), erase: true)
        #expect(try JSONDecoder().decode(Mask.self, from: try JSONEncoder().encode(m)) == m)
        let joins = m.items.map(\.join), erased = m.items.map(\.erases)
        func same(_ o: Mask?) -> Bool { o?.items.map(\.join) == joins && o?.items.map(\.erases) == erased }
        #expect(same(MaskPins.moved(m, dx: 0.1, dy: 0)))
        #expect(same(DocumentSelection.translated(m, dx: 5, dy: 5, canvas: CGSize(width: 100, height: 100))))
        var e = EditSettings(); var l = Layer(.develop(LocalDevelop())); l.mask = m; e.layers = [l]
        e = e.rotated(clockwise: true, sourceSize: src.size)
        #expect(same(e.layers[0].mask) && e.layers[0].mask != m)
        #expect(!DocumentSelection.isUnion(Mask(base: 0, items: [MaskItem(.add, .sky, inverted: true)])))
        var i = MaskItem(.add, .sky)
        for j in [SelectionOp.subtract, .intersect, .add] { i.join = j; #expect(i.join == j) }
        #expect(i == MaskItem(.add, .sky))
    }

    /// Into a distorted layer (Compose), a brush's strokes are redrawn together and stay an intersection.
    @Test func anIntersectingBrushGoesThroughADistortion() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let package = DocumentPackage(directory: dir.appendingPathComponent("m.photon", isDirectory: true))
        let size = CGSize(width: 200, height: 200)
        let H = Matrix3.rect(CGRect(origin: .zero, size: size), to: [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 20), CGPoint(x: 200, y: 180), CGPoint(x: 0, y: 200)])
        let from = DocumentMaskSpace(size: size, toCanvas: .identity, isCanvas: true)
        let to = DocumentMaskSpace(size: size, projective: try #require(H), near: .identity)
        var m = Mask(base: 1)
        m.intersectBrush(Self.dab(0.3, 0.5), erase: false); m.intersectBrush(Self.dab(0.7, 0.5), erase: false); m.intersectBrush(Self.dab(0.7, 0.5, 0.02), erase: true)
        m.combine(.subtract, Self.radial(0.3, 0.9, 0.05))
        let out = try DocumentMaskOps.convert(LayerMask(m), from: from, to: to, canvas: size, package: package).mask
        #expect(out.items.map(\.join) == [.intersect, .subtract])
        let base = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        let v = Self.values(MaskRenderer.render(out, base: base, subject: nil, rasters: DocumentSelection.rasters(package)))
        func at(_ x: Double, _ y: Double) throws -> Float { let p = try #require(to.projective).inverse().map(CGPoint(x: x * 200, y: y * 200)); return v[Int(p!.y) * 200 + Int(p!.x)] }
        #expect(try at(0.3, 0.5) > 0.9 && at(0.7, 0.53) > 0.9 && at(0.7, 0.5) < 0.2 && at(0.5, 0.5) < 0.1)
    }
}
