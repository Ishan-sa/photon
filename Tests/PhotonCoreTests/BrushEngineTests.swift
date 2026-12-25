import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Strokes of brushes with settings: where the dabs go, what they look like, and that plain ones
/// are left as they were.
struct BrushEngineTests {
    static let W = 400.0, H = 200.0
    static let line = (0...20).map { CurvePoint(0.1 + 0.04 * Double($0), 0.5) }

    /// The coverage, rows top first.
    static func cover(_ s: BrushSettings, points: [CurvePoint] = line, size: Double = 40, flow: Double = 1, opacity: Double = 1, pressures: [Double]? = nil,
                      pen: PenTrack? = nil, seed: UInt32 = 7, scale: Double = 1, color: RGB = .black, background: RGB? = nil) -> (mask: Grey, colour: CGImage?) {
        var s = s
        s.tip.diameter = size
        var b = BrushStroke(points: points, size: size / W, hardness: s.tip.hardness, flow: flow, opacity: opacity)
        b.brush = BrushMark(s, seed: seed, background: background); b.pen = pen
        let w = W * scale, h = H * scale
        let r = PaintRaster.brushed(PaintStroke(stroke: b, color: color, pressures: pressures), box: CGRect(x: 0, y: 0, width: w, height: h), W: w, H: h)!
        return (Grey(r.mask), r.colour)
    }

    struct Grey {
        let w: Int, h: Int, p: [UInt8]
        init(_ image: CGImage) {
            let i = PaintRaster.eightBit(image)!
            w = i.width; h = i.height
            var b = [UInt8](repeating: 0, count: w * h)
            let c = CGContext(data: &b, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: 0)!
            let src = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: i.colorSpace!, bitmapInfo: i.bitmapInfo.rawValue)!
            src.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
            _ = c
            let q = src.data!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<h { for x in 0..<w { b[y * w + x] = q[y * src.bytesPerRow + x] } }
            p = b
        }
        subscript(_ x: Int, _ y: Int) -> Int { Int(p[y * w + x]) }
        var sum: Int { p.reduce(0) { $0 + Int($1) } }
        func box() -> (x0: Int, y0: Int, x1: Int, y1: Int) {
            var b = (w, h, -1, -1)
            for y in 0..<h { for x in 0..<w where p[y * w + x] > 8 { b = (min(b.0, x), min(b.1, y), max(b.2, x), max(b.3, y)) } }
            return b
        }
    }

    @Test func aRoundTipCoversItsWidth() {
        let g = Self.cover(BrushSettings(tip: BrushTip(hardness: 1, spacing: 0.05))).mask
        let b = g.box()
        #expect(abs(b.x0 - 20) <= 1 && abs(b.x1 - 379) <= 1 && abs(b.y0 - 80) <= 1 && abs(b.y1 - 119) <= 1)
        #expect(g[200, 100] == 255 && g[200, 60] == 0)
    }

    @Test func roundnessAndAngleTurnTheTip() {
        var s = BrushSettings(tip: BrushTip(hardness: 1, spacing: 5, angle: 90, roundness: 0.25))
        let dot = [CurvePoint(0.5, 0.5)]
        var b = Self.cover(s, points: dot, size: 80).mask.box()
        #expect(abs((b.y1 - b.y0) - 79) <= 2 && abs((b.x1 - b.x0) - 19) <= 2)
        s.tip.angle = 0
        b = Self.cover(s, points: dot, size: 80).mask.box()
        #expect(abs((b.x1 - b.x0) - 79) <= 2 && abs((b.y1 - b.y0) - 19) <= 2)
        // counter-clockwise: at 45° the tip rises to the right
        s.tip.angle = 45
        let g = Self.cover(s, points: dot, size: 80).mask
        #expect(g[220, 80] > 200 && g[180, 80] == 0 && g[180, 120] > 200)
    }

    @Test func aSampledTipPaintsItsPicture() {
        // an L: the left column and the bottom row
        let t = BrushTipImage(width: 20, height: 20, bytes: (0..<400).map { $0 % 20 < 5 || $0 / 20 >= 15 ? 255 : 0 })!
        BrushTips.add(t)
        var s = BrushSettings(tip: BrushTip(spacing: 5, sample: t.id))
        let dot = [CurvePoint(0.5, 0.5)]
        var g = Self.cover(s, points: dot, size: 80).mask
        #expect(g[168, 70] > 240 && g[230, 132] > 240 && g[220, 80] == 0)
        s.tip.flipX = true
        g = Self.cover(s, points: dot, size: 80).mask
        #expect(g[232, 70] > 240 && g[170, 80] == 0)
        s.tip.flipX = false; s.tip.flipY = true
        g = Self.cover(s, points: dot, size: 80).mask
        #expect(g[230, 68] > 240 && g[220, 120] == 0)
        // smaller than its picture it keeps its weight
        s.tip.flipY = false
        let small = Self.cover(s, points: dot, size: 10).mask.sum, whole = t.pixels.reduce(0) { $0 + Int($1) } / 257
        #expect(abs(Double(small) * 4 / Double(whole) - 1) < 0.06)
    }

    /// Point by point as the pointer moves is the same as all at once, and the same seed gives the same paint.
    @Test func aStrokeBeingPaintedIsTheStroke() {
        var s = BrushSettings(tip: BrushTip(hardness: 0.6, spacing: 0.2, roundness: 0.6))
        s.shape = ShapeDynamics(); s.shape?.size.jitter = 0.5; s.shape?.angle = BrushDynamic(jitter: 0.2, control: .direction)
        s.scatter = BrushScatter(1, bothAxes: true, count: 3)
        s.transfer = BrushTransfer(); s.transfer?.opacity.jitter = 0.5
        s.texture = BrushTexture(PatternFill(.noise)); s.dual = DualBrush(BrushTip(diameter: 20, spacing: 0.6)); s.wetEdges = true; s.noise = true
        s.color = ColorDynamics(); s.color?.hue = 1
        let mark = BrushMark(s, seed: 99), all = CGRect(x: 0, y: 0, width: Self.W, height: Self.H)
        func build() -> BrushBuild { BrushBuild(mark, size: 40, flow: 0.7, opacity: 0.8, color: RGB(1, 0, 0), W: Self.W, H: Self.H, area: all)! }
        let one = build(), many = build()
        one.add(Self.line) { _ in PenPoint() }
        for n in 1...Self.line.count { many.add(Array(Self.line.prefix(n))) { _ in PenPoint() }; _ = many.picture(all) }
        let a = one.picture(all)!, b = many.picture(all)!
        #expect(Grey(a.mask).p == Grey(b.mask).p && Grey(a.mask).sum > 100_000)
        #expect(a.colour?.dataProvider?.data as Data? == b.colour?.dataProvider?.data as Data?)
        #expect(Self.cover(s, seed: 1).mask.p == Self.cover(s, seed: 1).mask.p && Self.cover(s, seed: 1).mask.p != Self.cover(s, seed: 2).mask.p)
    }

    /// The preview at half size shows the dabs that the full size has.
    @Test func theSameAtAnotherScale() {
        var s = BrushSettings(tip: BrushTip(hardness: 0.8, spacing: 0.5))
        s.shape = ShapeDynamics(); s.shape?.size.jitter = 0.8; s.scatter = BrushScatter(2, bothAxes: true, count: 2)
        s.texture = BrushTexture(PatternFill(.checker, scale: 200)); s.texture?.depth = 0.7
        // from far outside the picture and back
        let pts = [CurvePoint(-1.5, 0.4), CurvePoint(0.6, 0.5), CurvePoint(0.9, 3), CurvePoint(0.2, 0.7)]
        let full = Self.cover(s, points: pts, scale: 2).mask, half = Self.cover(s, points: pts).mask
        var off = 0.0
        for y in 0..<half.h { for x in 0..<half.w {
            let m = full[2 * x, 2 * y] + full[2 * x + 1, 2 * y] + full[2 * x, 2 * y + 1] + full[2 * x + 1, 2 * y + 1]
            off += abs(Double(m) / 4 - Double(half[x, y]))
        } }
        #expect(off / Double(half.p.count) < 1.5, "\(off / Double(half.p.count))")
        #expect(half.sum > 500_000)
    }

    @Test func fadeAndPressureDriveSizeOpacityAndFlow() {
        var s = BrushSettings(tip: BrushTip(hardness: 1, spacing: 0.25))
        s.shape = ShapeDynamics(); s.shape?.size = BrushDynamic(control: .fade, fade: 20)          // 20 dabs of a shrinking size
        #expect(Self.cover(s).mask.box().x1 < 200)
        s.shape?.size = BrushDynamic(control: .penPressure, minimum: 0.5)
        let ramp = Self.line.indices.map { Double($0) / 20 }
        var g = Self.cover(s, pressures: ramp).mask
        func tall(_ x: Int) -> Int { (0..<g.h).filter { g[x, $0] > 100 }.count }
        #expect(abs(tall(45) - 21) <= 3 && tall(355) >= 38)
        s.shape = nil; s.transfer = BrushTransfer(); s.transfer?.opacity = BrushDynamic(control: .penPressure)
        g = Self.cover(s, pressures: Self.line.map { _ in 0.5 }).mask
        #expect(abs(g[200, 100] - 128) <= 2)
        s.transfer = BrushTransfer(); s.transfer?.flow = BrushDynamic(control: .penPressure)
        let low = Self.cover(s, points: [CurvePoint(0.5, 0.5)], pressures: [0.25]).mask
        #expect(abs(low[200, 100] - 64) <= 2)
    }

    @Test func tiltRotationAndDirectionTurnIt() {
        var s = BrushSettings(tip: BrushTip(hardness: 1, spacing: 5, roundness: 0.2))
        s.shape = ShapeDynamics(); s.shape?.size = BrushDynamic()
        s.shape?.angle.control = .rotation
        let dot = [CurvePoint(0.5, 0.5)]
        var b = Self.cover(s, points: dot, size: 80, pen: PenTrack(rotation: [90])).mask.box()
        #expect(b.y1 - b.y0 > 70 && b.x1 - b.x0 < 24)
        s.shape?.angle.control = .direction
        s.tip.spacing = 0.1
        b = Self.cover(s, points: [CurvePoint(0.5, 0.2), CurvePoint(0.5, 0.8)], size: 80).mask.box()
        #expect(b.x1 - b.x0 < 24, "going down, the tip's long side lies along the stroke: \(b)")
        // a click with it: one dab as it is
        b = Self.cover(s, points: dot, size: 80).mask.box()
        #expect(b.x1 - b.x0 > 70)
        // Brush Pose's rotation for a pen without one
        s.shape?.angle.control = .rotation; s.pose = BrushPose(); s.pose?.rotation = 90
        b = Self.cover(s, points: dot, size: 80).mask.box()
        #expect(b.y1 - b.y0 > 70)
    }

    @Test func scatteringSpreadsAcrossTheStroke() {
        var s = BrushSettings(tip: BrushTip(hardness: 1, spacing: 0.25))
        let straight = Self.cover(s, size: 20).mask.box()
        s.scatter = BrushScatter(4)
        let across = Self.cover(s, size: 20).mask.box()
        #expect(straight.y1 - straight.y0 <= 21 && across.y1 - across.y0 > 55 && across.y1 - across.y0 <= 102)
        #expect(abs(across.x0 - straight.x0) <= 1, "only across, unless Both Axes")
        s.scatter?.count = 5
        #expect(Self.cover(s, size: 20).mask.sum > Self.cover({ var o = s; o.scatter?.count = 1; return o }(), size: 20).mask.sum * 3 / 2)
    }

    @Test func textureDualBrushWetEdgesAndNoise() {
        var s = BrushSettings(tip: BrushTip(hardness: 1, spacing: 0.05))
        s.texture = BrushTexture(PatternFill(.checker))
        var g = Self.cover(s).mask
        let row = (60..<340).map { g[$0, 100] }
        #expect(row.max()! >= 254 && abs(row.min()! - 204) <= 2, "the checkerboard is white and 80% grey: \(row.min()!)…\(row.max()!)")
        s.texture?.depth = 0
        #expect(Self.cover(s).mask[200, 100] == 255)
        s.texture = nil
        s.dual = DualBrush(BrushTip(diameter: 10, spacing: 3))
        g = Self.cover(s).mask
        #expect((60..<340).contains { g[$0, 100] > 240 } && g[200, 84] == 0, "only where both tips paint")
        s.dual = nil; s.wetEdges = true; s.tip.hardness = 0.2
        g = Self.cover(s, size: 100).mask
        let edge = (50..<100).map { g[200, $0] }.max()!
        #expect(g[200, 100] < 160 && edge > g[200, 100] + 15, "\(g[200, 100]) \(edge)")
        s.wetEdges = false; s.tip.spacing = 5; s.noise = true
        let dot = [CurvePoint(0.5, 0.5)]
        #expect(Self.cover(s, points: dot, size: 100).mask.p != Self.cover({ var o = s; o.noise = false; return o }(), points: dot, size: 100).mask.p)
    }

    @Test func colourDynamicsGivesDabsTheirOwn() throws {
        var s = BrushSettings(tip: BrushTip(hardness: 1, spacing: 1.2))
        s.color = ColorDynamics(); s.color?.foregroundBackground = BrushDynamic(control: .fade, fade: 5)
        let r = Self.cover(s, color: RGB(1, 0, 0), background: RGB(0, 0, 1))
        let c = try #require(r.colour)
        let d = c.dataProvider!.data! as Data
        func at(_ x: Int) -> (Int, Int) { let i = 100 * c.bytesPerRow + x * 4; return (Int(d[i]), Int(d[i + 2])) }
        #expect(at(40).0 == 255 && at(40).1 == 0 && at(328).0 < 5 && at(328).1 > 250)
        s.color?.perTip = false
        #expect(Self.cover(s, color: RGB(1, 0, 0)).colour == nil)
    }

    @Test func buildUpAddsWhileThePointerRests() {
        var s = BrushSettings(tip: BrushTip(hardness: 1, spacing: 0.1)); s.buildUp = true
        let rest = [CurvePoint](repeating: CurvePoint(0.5, 0.5), count: 10)
        let once = Self.cover(s, points: [rest[0]], flow: 0.1).mask[200, 100], held = Self.cover(s, points: rest, flow: 0.1).mask[200, 100]
        #expect(abs(once - 26) <= 1 && abs(held - Int(255 * (1 - pow(0.9, 10)))) <= 2)
        s.buildUp = false
        #expect(Self.cover(s, points: rest, flow: 0.1).mask[200, 100] == once)
    }

    @Test func strokeOpacityCapsIt() {
        let g = Self.cover(BrushSettings(tip: BrushTip(hardness: 1, spacing: 0.02, roundness: 0.5)), opacity: 0.5).mask
        #expect(abs(g[200, 100] - 128) <= 1)
    }

    // MARK: Files

    /// Strokes without a brush are written as before, and read whatever is wrong with the new parts.
    @Test func documentsKeepReading() throws {
        let plain = BrushStroke(points: Self.line, size: 0.1)
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        let json = String(decoding: try e.encode(plain), as: UTF8.self)
        #expect(!json.contains("brush") && !json.contains("pen"))
        var s = plain
        s.brush = BrushMark(BrushSheet.standard.all.last!.brush, seed: 5); s.pen = PenTrack(tiltX: [0.5])
        let back = try JSONDecoder().decode(BrushStroke.self, from: e.encode(s))
        #expect(back == s && back.brush?.seed == 5)
        let odd = json.dropLast() + #","brush":{"settings":{"tip":{"diameter":-5,"spacing":1e99},"shape":"?"},"seed":-1}}"#
        let read = try JSONDecoder().decode(BrushStroke.self, from: Data(odd.utf8))
        #expect(read.points == plain.points && read.brush?.settings.tip.diameter == 1 && read.brush?.settings.shape == nil)
    }

    /// Painted on a layer, erased, and in a mask; its tip travels with the document.
    @Test func itPaintsLayersAndMasks() throws {
        let dir = TestImages.dir()
        let p = DocumentPackage(directory: dir.appendingPathComponent("Brush.photon", isDirectory: true))
        try p.ensureFolders()
        let canvas = DocCanvas(width: 200, height: 100)
        let t = BrushTipImage(width: 6, height: 3, bytes: [UInt8](repeating: 255, count: 18))!
        BrushTips.add(t)
        let s = p.embed(BrushSettings(tip: BrushTip(diameter: 40, spacing: 0.1, sample: t.id)))
        #expect(FileManager.default.fileExists(atPath: p.assetURL(t.id).path))
        var b = BrushStroke(points: [CurvePoint(0.2, 0.5), CurvePoint(0.8, 0.5)], size: 0.2); b.brush = BrushMark(s, seed: 3)
        var c = PaintContent(width: 200, height: 100, transform: .centred(in: canvas))
        c.items = [.stroke(PaintStroke(stroke: b, color: RGB(1, 0, 0)))]
        var cut = b; cut.points = [CurvePoint(0.5, 0), CurvePoint(0.5, 1)]
        c.items.append(.stroke(PaintStroke(stroke: cut, color: .black, erase: true)))
        let d = PhotonDocument(canvas: canvas, layers: [DocLayer(.paint(c))])
        #expect(d.referencedFiles.contains(t.id))
        let px = TestImages.pixels(DocumentRenderer(package: p).render(d, scale: 1))
        func a(_ x: Int, _ y: Int) -> Float { px.p[(y * px.w + x) * 4 + 3] }
        #expect(a(50, 50) > 0.99 && a(100, 50) < 0.01 && a(50, 65) < 0.01, "20 px tall: the tip is twice as wide as tall")
        let m = Grey(MaskRenderer.bitmap([MaskItem(.add, .stroke(b))], w: 200, h: 100))
        #expect(m[50, 50] == 255 && m[50, 65] == 0)
    }

    // MARK: The other tools

    /// A tip that is only its top half.
    private static let half: BrushTipImage = {
        let t = BrushTipImage(width: 20, height: 20, bytes: (0..<400).map { $0 < 200 ? 255 : 0 })!
        BrushTips.add(t)
        return t
    }()

    @Test func tipDabsHaveTheTipsShape() throws {
        var s = BrushSettings(tip: BrushTip(spacing: 0.5, sample: Self.half.id))
        var t = BrushTransfer(); t.opacity = BrushDynamic(control: .penPressure); s.transfer = t
        var w = try #require(TipWalker(BrushMark(s, seed: 3), size: 40, within: CGRect(x: 0, y: 0, width: 200, height: 100)))
        var dabs = w.add(CGPoint(x: 50, y: 50), PenPoint(pressure: 0.5))
        dabs += w.add(CGPoint(x: 110, y: 50), PenPoint(pressure: 0.5))
        #expect(dabs.count == 4 && abs((dabs.last?.centre.x ?? 0) - 110) < 0.01, "\(dabs.map(\.centre))")
        let d = try #require(dabs.first), n = 2 * w.r + 1
        #expect(d.weights.count == n * n && d.weights[(w.r - 10) * n + w.r] > 0.98 && d.weights[(w.r + 10) * n + w.r] == 0)
        #expect(abs(d.strength - 0.5) < 0.01)
    }

    @Test func smudgeAndMixerFollowTheTip() throws {
        // black left, white right; the tip's upper half drags, its lower half doesn't touch
        let img = try #require(PixelBrushTests.halves(120, 80).cgImage())
        for kind in [PixelBrush.Kind.smudge, .mixer] {
            var j = PixelBrush.Job(kind: kind, points: [CGPoint(x: 40, y: 40), CGPoint(x: 85, y: 40)], radius: 15)
            j.strength = 90
            j.brush = BrushMark(BrushSettings(tip: BrushTip(spacing: 0.1, sample: Self.half.id)), seed: 5)
            var load = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
            let r = try #require(PixelBrush.work(j, source: img, brush: &load))
            let p = try #require(PixelPatch(cgImage: r.image))
            func at(_ x: Int, _ y: Int) -> Float { p.px[((y - Int(r.rect.minY)) * p.width + x - Int(r.rect.minX)) * 4 + 1] }
            #expect(at(66, 33) < 0.9, "\(kind): the upper half drags black in, \(at(66, 33))")
            #expect(at(66, 47) > 0.99, "\(kind): the lower half leaves it, \(at(66, 47))")
        }
    }

    @Test func cloneAndMasksTakeTheTip() throws {
        var b = BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.2, hardness: 1)
        b.brush = BrushMark(BrushSettings(tip: BrushTip(spacing: 1, sample: Self.half.id)), seed: 5)
        let cg = TestImages.cgImage(200, 100) { x, _ in x < 60 ? (0, 0, 0) : (204, 204, 204) }
        let out = TestImages.srgb8(Retouch(strokes: [RetouchStroke(heal: false, stroke: b, dx: -0.35, dy: 0)]).apply(to: CIImage(cgImage: cg)))
        #expect(out.p[(42 * out.w + 100) * 4] < 10 && out.p[(58 * out.w + 100) * 4] > 200)
    }

    // MARK: Pictures

    @Test func previewsShowTheBrush() throws {
        func ink(_ i: CGImage, _ x: Range<Int>) -> Int {
            let g = TestImages.srgb8(CIImage(cgImage: i)).p
            return x.reduce(0) { n, x in (0..<i.height).reduce(n) { $0 + Int(g[($1 * i.width + x) * 4 + 3]) } }
        }
        let plain = try #require(BrushSettings(tip: BrushTip(diameter: 300, hardness: 1, spacing: 0.1)).strokePicture(width: 200, height: 40))
        #expect(plain.width == 200 && plain.height == 40 && ink(plain, 90..<110) > 0)
        var s = BrushSettings(tip: BrushTip(diameter: 300, hardness: 1, spacing: 0.1)); s.shape = ShapeDynamics()
        let pen = try #require(s.strokePicture(width: 200, height: 40))
        // thinner at the ends than the plain one, the same in the middle
        #expect(ink(pen, 14..<24) * 2 < ink(plain, 14..<24) && abs(ink(pen, 95..<105) - ink(plain, 95..<105)) < ink(plain, 95..<105) / 8)
        let tip = try #require(BrushSettings(tip: BrushTip(diameter: 300, sample: Self.half.id)).tipPicture(side: 32))
        let g = TestImages.srgb8(CIImage(cgImage: tip)).p
        #expect(g[(9 * 32 + 16) * 4 + 3] > 240 && g[(24 * 32 + 16) * 4 + 3] == 0)
        #expect(BrushSettings().strokePicture(width: 2, height: 2) == nil)
    }
}
