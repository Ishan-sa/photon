import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Photoshop's 11 blend modes beyond the first 16: compositor pixels against hand-computed values
/// (8-bit sRGB numbers, Adobe's formulas), Dissolve's pattern, Lightroom layers, PSD keys, names.
struct BlendModeTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Blend.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func solid(_ c: (Int, Int, Int), _ name: String = "Fill") -> DocLayer {
        DocLayer(.fill(FillContent(.solid(RGB(Double(c.0) / 255, Double(c.1) / 255, Double(c.2) / 255)))), name: name)
    }

    func doc(_ w: Int, _ h: Int, _ layers: [DocLayer]) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: w, height: h), layers: layers)
    }

    /// 8-bit sRGB (r, g, b, a) at (x, y), top-left origin; colour unpremultiplied.
    func px(_ img: CIImage, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let p = TestImages.pixels(img)
        let i = (y * p.w + x) * 4
        let a = Double(p.p[i + 3])
        func e(_ v: Float) -> Int {
            let c = a > 0 ? Double(v) / a : 0
            let s = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
            return Int((min(max(s, 0), 1) * 255).rounded())
        }
        return (e(p.p[i]), e(p.p[i + 1]), e(p.p[i + 2]), Int((a * 255).rounded()))
    }

    /// `s` in `mode` over an opaque `b`, read back as 8-bit numbers.
    func blended(_ b: (Int, Int, Int), _ s: (Int, Int, Int), _ mode: BlendMode) -> (Int, Int, Int) {
        var top = solid(s, "Top"); top.blend = mode
        let p = px(renderer.render(doc(4, 4, [solid(b), top]), scale: 1), 1, 1)
        return (p.0, p.1, p.2)
    }

    // Pair A: backdrop (200, 100, 50), source (128, 64, 230). Pair B: backdrop (30, 180, 240), source (90, 200, 20).
    static let A = (b: (200, 100, 50), s: (128, 64, 230))
    static let B = (b: (30, 180, 240), s: (90, 200, 20))

    /// Expected results per mode for pairs A and B, worked by hand on the 8-bit numbers:
    static let expected: [(BlendMode, a: (Int, Int, Int), b: (Int, Int, Int))] = [
        // Linear Burn b + s − 255, floored at 0: A 200+128−255 = 73, 100+64−255 < 0, 50+230−255 = 25;
        // B 30+90 < 255, 180+200−255 = 125, 240+20−255 = 5
        (.linearBurn, (73, 0, 25), (0, 125, 5)),
        // Linear Dodge (Add) b + s, capped at 255
        (.linearDodge, (255, 164, 255), (120, 255, 255)),
        // Subtract b − s, floored at 0
        (.subtract, (72, 36, 0), (0, 0, 220)),
        // Divide b / s × 255, capped: A 200/128 > 1, 100/64 > 1, 50/230·255 = 55.4; B 30/90·255 = 85, 180/200·255 = 229.5, 240/20 > 1
        (.divide, (255, 255, 55), (85, 230, 255)),
        // Darker Color: the colour with the lower channel total (A: backdrop 350 < source 422; B: source 310 < backdrop 450)
        (.darkerColor, (200, 100, 50), (90, 200, 20)),
        // Lighter Color: the higher total
        (.lighterColor, (128, 64, 230), (30, 180, 240)),
        // Linear Light b + 2s − 255, clamped: A 201, −27 → 0, 50+460−255 = 255; B −45 → 0, 325 → 255, 240+40−255 = 25
        (.linearLight, (201, 0, 255), (0, 255, 25)),
        // Pin Light s ≤ 128 ? min(b, 2s) : max(b, 2s − 255): A 128/255 > ½ → max(200, 1) = 200, min(100, 128) = 100,
        // max(50, 205) = 205; B min(30, 180) = 30, max(180, 145) = 180, min(240, 40) = 40
        (.pinLight, (200, 100, 205), (30, 180, 40)),
        // Vivid Light s ≤ ½ ? Color Burn(b, 2s) : Color Dodge(b, 2s − 1):
        // A r dodge 200/254·255 = 200.8; g burn 1 − 155/128 < 0; b dodge (50/255)/(50/255) = 1
        // B r burn 1 − 225/180 < 0; g dodge 180/110 > 1; b burn 1 − 15/40 = 0.625 → 159.4
        (.vividLight, (201, 0, 255), (0, 255, 159)),
        // Hard Mix: 255 where b + s ≥ 255, else 0 (Vivid Light thresholded at ½)
        (.hardMix, (255, 0, 255), (0, 255, 255)),
    ]

    @Test func newModesMatchHandComputedValues() {
        for (mode, a, b) in Self.expected {
            let ga = blended(Self.A.b, Self.A.s, mode), gb = blended(Self.B.b, Self.B.s, mode)
            #expect(abs(ga.0 - a.0) <= 1 && abs(ga.1 - a.1) <= 1 && abs(ga.2 - a.2) <= 1, "\(mode) A: got \(ga), want \(a)")
            #expect(abs(gb.0 - b.0) <= 1 && abs(gb.1 - b.1) <= 1 && abs(gb.2 - b.2) <= 1, "\(mode) B: got \(gb), want \(b)")
        }
    }

    @Test func oldModesKeepTheirKernelNumbers() {
        // the first 16 numbers are the ones every earlier render used; new modes follow after
        #expect([BlendMode.normal, .multiply, .screen, .overlay, .softLight, .hardLight, .colorDodge, .colorBurn,
                  .darken, .lighten, .difference, .exclusion, .hue, .saturation, .color, .luminosity].map(\.index) == Array(0..<16))
        #expect(Set(BlendMode.allCases.map(\.index)) == Set(0..<27))
        // multiply still renders as before through the same kernel
        let m = blended(Self.A.b, Self.A.s, .multiply)
        #expect(abs(m.0 - 100) <= 1 && abs(m.1 - 25) <= 1 && abs(m.2 - 45) <= 1, "\(m)")
    }

    @Test func newModesAtHalfOpacityMixWithTheBackdrop() {
        // Linear Burn at 50%: A's red 73 halfway back to 200 = 136.5
        var top = solid(Self.A.s, "Top"); top.blend = .linearBurn; top.opacity = 0.5
        let p = px(renderer.render(doc(4, 4, [solid(Self.A.b), top]), scale: 1), 1, 1)
        #expect(abs(p.0 - 137) <= 1 && abs(p.1 - 50) <= 1 && abs(p.2 - 38) <= 1, "\(p)")
    }

    // MARK: Dissolve

    /// Fractions of pixels that are exactly the source colour and exactly the backdrop's.
    func dissolveCounts(_ img: CIImage) -> (src: Int, dst: Int, other: Int) {
        let p = TestImages.pixels(img)
        var s = 0, d = 0, o = 0
        for i in stride(from: 0, to: p.p.count, by: 4) {
            let r = p.p[i], b = p.p[i + 2], a = p.p[i + 3]
            if abs(a - 1) > 0.002 { o += 1 } else if r > 0.998 && b < 0.002 { s += 1 } else if b > 0.998 && r < 0.002 { d += 1 } else { o += 1 }
        }
        return (s, d, o)
    }

    @Test func dissolvePicksWholePixelsByOpacityAndStaysPut() {
        var top = solid((255, 0, 0), "Red"); top.blend = .dissolve; top.opacity = 0.3
        let d = doc(64, 64, [solid((0, 0, 255)), top])
        let a = renderer.render(d, scale: 1)
        let c = dissolveCounts(a)
        #expect(c.other == 0, "\(c)")                              // no blending: every pixel is one or the other
        let f = Double(c.src) / 4096
        #expect(f > 0.24 && f < 0.36, "\(f)")                     // about 30% of the pixels
        // the same layer gives the same speckle every time
        let again = DocumentRenderer(package: package).render(d, scale: 1)
        #expect(TestImages.pixels(a).p == TestImages.pixels(again).p)
        // another layer gets another pattern
        var other = top; other.id = UUID()
        let b = renderer.render(doc(64, 64, [solid((0, 0, 255)), other]), scale: 1)
        #expect(TestImages.pixels(a).p != TestImages.pixels(b).p)
        // at 100% it is Normal
        top.opacity = 1
        #expect(dissolveCounts(renderer.render(doc(16, 16, [solid((0, 0, 255)), top]), scale: 1)).src == 256)
    }

    @Test func dissolveOnTransparencyMakesOpaqueSpeckles() {
        var top = solid((255, 0, 0), "Red"); top.blend = .dissolve; top.opacity = 0.5
        let p = TestImages.pixels(renderer.render(doc(32, 32, [top]), scale: 1)).p
        let alphas = stride(from: 3, to: p.count, by: 4).map { p[$0] }
        #expect(alphas.allSatisfy { $0 < 0.002 || $0 > 0.998 })
        let on = alphas.filter { $0 > 0.5 }.count
        #expect(on > 400 && on < 624, "\(on)")
    }

    // MARK: Lightroom-mode layers

    func lin(_ r: Double, _ g: Double, _ b: Double) -> CIImage {
        CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
    }

    @Test func lightroomLayersBlendTheNewModes() {
        // on the picture's numbers, as Photoshop blends: 0.8 and 0.5 are 204 and 128 of 255
        func light(_ n: Double) -> Double { Double(PreciseInpaint.decode(Float(n))) }
        func number(_ l: Float) -> Float { PreciseInpaint.encode(l) }
        let below = lin(light(0.8), light(0.4), light(0.2)), top = lin(light(0.5), light(0.5), light(0.5))
        var l = Layer(.exposure(ExposureAdjust())); l.blend = .linearBurn
        let ext = below.extent
        let p = TestImages.pixels(Pipeline.mixLayer(l, top, over: below, mask: nil, extent: ext)).p
        #expect(abs(number(p[0]) - 0.3) < 0.003 && p[1] < 0.003 && p[2] < 0.003, "\(Array(p[0..<3]))")
        l.blend = .subtract
        let q = TestImages.pixels(Pipeline.mixLayer(l, top, over: below, mask: nil, extent: ext)).p
        #expect(abs(number(q[0]) - 0.3) < 0.003 && q[1] < 0.003 && q[2] < 0.003, "\(Array(q[0..<3]))")
        l.blend = .multiply
        let m = TestImages.pixels(Pipeline.mixLayer(l, top, over: below, mask: nil, extent: ext)).p
        #expect(abs(number(m[0]) - 0.4) < 0.003 && abs(number(m[1]) - 0.2) < 0.003, "\(Array(m[0..<3]))")
        // Dissolve at 100% shows the adjusted photo everywhere
        l.blend = .dissolve
        let d = TestImages.pixels(Pipeline.mixLayer(l, top, over: below, mask: nil, extent: ext)).p
        #expect(abs(number(d[0]) - 0.5) < 0.003 && abs(number(d[2]) - 0.5) < 0.003, "\(Array(d[0..<3]))")
    }

    // MARK: PSD

    @Test func everyModeHasItsOwnPhotoshopKey() {
        let keys = BlendMode.allCases.map(PSDBlend.key)
        #expect(Set(keys).count == 27 && keys.allSatisfy { $0.utf8.count == 4 })
        for m in BlendMode.allCases {
            let back = PSDBlend.mode(PSDBlend.key(m))
            #expect(back?.0 == m && back?.exact == true, "\(m)")
        }
        let new: [String: BlendMode] = ["diss": .dissolve, "dkCl": .darkerColor, "lbrn": .linearBurn, "lgCl": .lighterColor,
                                        "lddg": .linearDodge, "vLit": .vividLight, "lLit": .linearLight, "pLit": .pinLight,
                                        "hMix": .hardMix, "fsub": .subtract, "fdiv": .divide]
        for (k, m) in new { #expect(PSDBlend.mode(k)?.0 == m, "\(k)") }
        #expect(PSDBlend.mode("zzzz") == nil)
    }

    @Test func psdRoundTripKeepsEveryMode() throws {
        let modes = BlendMode.allCases.filter { $0 != .normal }
        let layers = [solid((255, 255, 255), "Background")] + modes.enumerated().map { i, m in
            var l = solid((40 + i * 7, 200 - i * 5, 90), m.label); l.blend = m; l.opacity = 0.9
            return l
        }
        let d = doc(16, 16, layers)
        let (data, _) = try PSDExport.data(d, renderer: renderer)
        let target = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Back.photon", isDirectory: true))
        try target.ensureFolders()
        let result = try PSDImport.read(data: data, into: target)
        #expect(result.warnings.isEmpty, "\(result.warnings)")
        let back = result.document.layers
        #expect(back.count == layers.count)
        for (a, b) in zip(layers, back) {
            #expect(a.name == b.name && a.blend == b.blend, "\(a.name): \(b.blend)")
        }
    }

    // MARK: Brush modes

    /// A 16×16 pixel layer filled with `b` (or only its left half), then one hard dab over all of it.
    func brushed(_ b: (Int, Int, Int), _ s: (Int, Int, Int), mode: BlendMode, behind: Bool = false, opacity: Double = 1,
                 halfFilled: Bool = false) -> CIImage {
        var pc = PaintContent(width: 16, height: 16, transform: LayerTransform(x: 8, y: 8))
        let area = halfFilled ? Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]) : Mask(base: 1)
        func rgb(_ c: (Int, Int, Int)) -> RGB { RGB(Double(c.0) / 255, Double(c.1) / 255, Double(c.2) / 255) }
        pc.items = [.fill(PaintFill(color: rgb(b), area: area)),
                    .stroke(PaintStroke(stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 4, hardness: 1, opacity: opacity),
                                        color: rgb(s), aliased: true, mode: mode, behind: behind))]
        return renderer.render(doc(16, 16, [DocLayer(.paint(pc), name: "Paint")]), scale: 1)
    }

    @Test func brushStrokesPaintInTheirMode() {
        for (mode, a, _) in Self.expected {
            let p = px(brushed(Self.A.b, Self.A.s, mode: mode), 8, 8)
            #expect(abs(p.0 - a.0) <= 1 && abs(p.1 - a.1) <= 1 && abs(p.2 - a.2) <= 1 && p.3 == 255, "brush \(mode): got \(p), want \(a)")
        }
        // the non-separable four go through Core Graphics: Luminosity keeps the backdrop's hue
        let lum = px(brushed((200, 100, 50), (128, 128, 128), mode: .luminosity), 8, 8)
        #expect(lum.0 > lum.1 && lum.1 > lum.2, "\(lum)")
        // Multiply at 50% stroke opacity: 200·128/255 = 100.4, halfway back to 200 = 150
        let mul = px(brushed(Self.A.b, Self.A.s, mode: .multiply, opacity: 0.5), 8, 8)
        #expect(abs(mul.0 - 150) <= 2, "\(mul)")
    }

    @Test func brushStrokeEncodesItsModeOnlyWhenSet() throws {
        let plain = PaintStroke(stroke: BrushStroke(points: [CurvePoint(0, 0)], size: 0.1), color: .black)
        let json = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!json.contains("mode") && !json.contains("behind"))
        let m = PaintStroke(stroke: plain.stroke, color: .black, mode: .vividLight, behind: false)
        let back = try JSONDecoder().decode(PaintStroke.self, from: JSONEncoder().encode(m))
        #expect(back.mode == .vividLight && back.behind == nil)
        #expect(PaintStroke(stroke: plain.stroke, color: .black, mode: .normal).mode == nil)
    }

    @Test func behindPaintsOnlyWhereTheLayerIsEmpty() {
        let img = brushed((200, 100, 50), (10, 20, 240), mode: .normal, behind: true, halfFilled: true)
        #expect(near3(px(img, 3, 8), (200, 100, 50)), "\(px(img, 3, 8))")     // left half: the fill stays on top
        #expect(near3(px(img, 12, 8), (10, 20, 240)), "\(px(img, 12, 8))")    // right half was empty: the stroke shows
    }

    @Test func dissolveBrushPaintsWholePixels() {
        let p = TestImages.pixels(brushed((0, 0, 255), (255, 0, 0), mode: .dissolve, opacity: 0.5)).p
        var red = 0, blue = 0
        for i in stride(from: 0, to: p.count, by: 4) {
            if p[i] > 0.99 && p[i + 2] < 0.01 { red += 1 } else if p[i + 2] > 0.99 && p[i] < 0.01 { blue += 1 }
        }
        #expect(red + blue == 256 && red > 80 && red < 176, "red \(red) blue \(blue)")
    }

    func near3(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int)) -> Bool { abs(a.0 - b.0) <= 1 && abs(a.1 - b.1) <= 1 && abs(a.2 - b.2) <= 1 }

    @Test func cpuFormulasMatchTheKernel() {
        // BlendMath (brushes) against the compositor for every separable mode and both pairs
        for (mode, a, b) in Self.expected {
            func cpu(_ x: (Int, Int, Int), _ y: (Int, Int, Int)) -> (Int, Int, Int) {
                let r = BlendMath.rgb((Double(x.0) / 255, Double(x.1) / 255, Double(x.2) / 255), (Double(y.0) / 255, Double(y.1) / 255, Double(y.2) / 255), mode)
                return (Int((r.0 * 255).rounded()), Int((r.1 * 255).rounded()), Int((r.2 * 255).rounded()))
            }
            let ca = cpu(Self.A.b, Self.A.s), cb = cpu(Self.B.b, Self.B.s)
            #expect(abs(ca.0 - a.0) <= 1 && abs(ca.1 - a.1) <= 1 && abs(ca.2 - a.2) <= 1, "\(mode) A \(ca)")
            #expect(abs(cb.0 - b.0) <= 1 && abs(cb.1 - b.1) <= 1 && abs(cb.2 - b.2) <= 1, "\(mode) B \(cb)")
        }
    }

    // MARK: Names

    @Test func parsesNamesLabelsAndAdd() {
        #expect(BlendMode.parse("linearDodge") == .linearDodge)
        #expect(BlendMode.parse("Linear Dodge (Add)") == .linearDodge)
        #expect(BlendMode.parse("linear-dodge") == .linearDodge)
        #expect(BlendMode.parse("add") == .linearDodge)
        #expect(BlendMode.parse("Hard Mix") == .hardMix)
        #expect(BlendMode.parse("pinlight") == .pinLight)
        #expect(BlendMode.parse("DARKER COLOR") == .darkerColor)
        #expect(BlendMode.parse("soft_light") == .softLight)
        #expect(BlendMode.parse("passThrough") == nil)
        #expect(BlendMode.parse("") == nil)
        for m in BlendMode.allCases {
            #expect(BlendMode.parse(m.rawValue) == m && BlendMode.parse(m.label) == m)
        }
    }

    @Test func menuGroupsHoldEveryModeOnceInPhotoshopOrder() {
        let flat = BlendMode.menuGroups.flatMap { $0 }
        #expect(flat == BlendMode.allCases)
        #expect(BlendMode.menuGroups.map(\.count) == [2, 5, 5, 7, 4, 4])
        #expect(PSBlendCycle.order == flat)
    }
}
