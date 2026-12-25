import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Alpha channels, layer masks and selections in a 16 bits/channel document have 16 bits; in an
/// 8-bit one they have 8, as before.
struct DeepChannelTests {
    let c: ChannelsTests
    init() throws { c = try ChannelsTests() }
    var package: DocumentPackage { c.package }

    /// A 256 × 256 document with a channel that has every 16-bit value once.
    func every(_ bits: Int = 16) throws -> (PhotonDocument, UUID, SelectionBitmap) {
        var d = try c.doc(bits: bits, size: (256, 256))
        package.deepMasks = d.canvas.deepMasks
        let v = SelectionBitmap(width: 256, height: 256, deep: (0..<65536).map { UInt16($0) })
        let id = DocumentChannels.add(try DocumentChannels.mask(v, into: package), name: "Every", in: &d)
        return (d, id, v)
    }
    /// The left half with a feather of 200 px, as Select ▸ Modify ▸ Feather freezes it.
    func soft(_ d: PhotonDocument) throws -> Mask {
        let half = SmartSelectionEngine.bitmap(c.left(d), doc: d, renderer: c.base.renderer, width: d.canvas.width, height: d.canvas.height)
        return SmartSelectionEngine.mask(try SmartSelectionEngine.freeze(SelectionMorphology.feather(half, radius: 200), into: package))
    }
    func steps(_ v: SelectionBitmap) -> Int { Set(v.deep ?? []).count }
    /// The furthest two are apart, of 65535.
    func apart(_ a: SelectionBitmap, _ b: SelectionBitmap) throws -> Int {
        let a = try #require(a.deep), b = try #require(b.deep)
        try #require(a.count == b.count)
        return zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    @Test func everyValueStays() throws {
        let (d, id, v) = try every()
        #expect(try c.values(d, id) == v)
        #expect(v.pixels[0] == 0 && v.pixels[65535] == 255 && v.pixels[257 * 100] == 100)
        // from the file, not from memory
        guard case .raster(let r) = try #require(d.alpha(id)).mask.items[0].shape else { Issue.record("not a picture"); return }
        let read = try #require(MaskRaster.load(package.maskURL(r)))
        #expect(SelectionBitmap(read, width: 256, height: 256, deep: true) == v)
        // an 8-bit document reads 8 bits of it
        var low = d
        low.canvas.bitDepth = 8
        #expect(try c.values(low, id).deep == nil && c.values(low, id).pixels == v.pixels)
        // the package knows its document's depth, from the document read or written
        try package.write(d)
        let again = DocumentPackage(directory: package.directory)
        #expect(try again.read().canvas.bitDepth == 16 && again.deepMasks)
        try package.write(low)
        #expect(!package.deepMasks)
    }

    @Test func editsKeepWhatTheyDontTouch() throws {
        var (d, id, v) = try every()
        try DocumentChannels.invert(id, in: &d, package: package)
        #expect(try c.values(d, id) == v.inverted && v.inverted.deep?[1] == 65534)
        try DocumentChannels.invert(id, in: &d, package: package)
        #expect(try c.values(d, id) == v)
        // a stroke across the middle
        let s = PaintOps.stroke([CGPoint(x: 0, y: 128), CGPoint(x: 256, y: 128)], layer: DocLayer(.paint(PaintContent(width: 256, height: 256, transform: .centred(in: d.canvas)))), in: d,
                                color: RGB(0.3, 0.3, 0.3), diameter: 20, hardness: 1, opacity: 1, flow: 1, spacing: nil, aliased: false, erase: false, clip: nil, mode: .normal)
        try DocumentChannels.paint([.stroke(s)], on: id, in: &d, package: package)
        let painted = try #require(c.values(d, id).deep), was = try #require(v.deep)
        #expect(abs(Int(painted[128 * 256 + 100]) - 19661) <= 16)
        #expect(painted[..<(100 * 256)] == was[..<(100 * 256)] && painted[(156 * 256)...] == was[(156 * 256)...])
        // a move by whole pixels
        var (e, k, _) = try every()
        try DocumentChannels.transform(k, by: Matrix3.translate(3, 0), background: .black, in: &e, package: package)
        let moved = try #require(c.values(e, k).deep)
        #expect(moved[1003] == 1000 && moved[0] == 0 && moved[256] == 0)
        // half a selection: only its side changes
        var (f, m, _) = try every()
        try DocumentChannels.invert(m, selection: c.left(f), in: &f, package: package)
        let half = try #require(c.values(f, m).deep)
        #expect(half[256 + 10] == 65535 - 266 && half[256 + 200] == 456)
    }

    /// What 8 bits can't have: more than 256 greys.
    @Test func smoothOnes() throws {
        for bits in [8, 16] {
            var d = try c.doc(bits: bits, size: (2000, 40))
            package.deepMasks = d.canvas.deepMasks
            // a wide feather, as a selection saved in a channel
            let soft = try soft(d)
            let id = DocumentChannels.add(soft, in: &d), v = try c.values(d, id)
            // white filled through it on a black channel
            let black = DocumentChannels.new(in: &d)
            try DocumentChannels.fill(black, with: .white, selection: soft, in: &d, package: package)
            let filled = try c.values(d, black)
            // a filter and an adjustment
            let edge = DocumentChannels.add(c.left(d), in: &d)
            try DocumentChannels.filter(SmartFilter(.gaussianBlur, ["radius": 100]), on: edge, in: &d, renderer: c.base.renderer)
            let blurred = try c.values(d, edge)
            if bits == 8 {
                #expect(v.deep == nil && filled.deep == nil && blurred.deep == nil)
            } else {
                #expect(steps(v) > 600, "\(steps(v))")
                #expect(steps(filled) > 600, "\(steps(filled))")
                #expect(try apart(v, filled) <= 40)
                #expect(steps(blurred) > 400, "\(steps(blurred))")
            }
        }
    }

    @Test func aFilterThatDoesNothing() throws {
        var (d, id, v) = try every()
        let own = try DocumentChannels.document(of: id, in: d, package: package)
        try DocumentChannels.take(own, into: id, in: &d, renderer: c.base.renderer)
        #expect(try c.values(d, id) == v)
        // a Clone Stamp leaves what it isn't on
        let stamp = RetouchStroke(heal: false, stroke: BrushStroke(points: [.init(0.5, 0.5)], size: 0.05), dx: 0, dy: -0.25)
        try DocumentChannels.retouch([stamp], on: id, in: &d, renderer: c.base.renderer)
        let got = try #require(c.values(d, id).deep), was = try #require(v.deep)
        #expect(got != was && got[..<(110 * 256)] == was[..<(110 * 256)] && got[(146 * 256)...] == was[(146 * 256)...])
        (d, id, v) = try every()
        try DocumentChannels.adjust(.exposure(ExposureAdjust()), on: id, in: &d, renderer: c.base.renderer)
        let off = try apart(c.values(d, id), v)
        #expect(off == 0, "\(off)")
    }

    /// Paint through a 16-bit selection does what it does through an 8-bit one: a fill, a gradient and
    /// a stroke, in several modes, on pixels that are half there.
    @Test func throughA16BitSelection() throws {
        let w = 120, h = 40
        let low = SelectionBitmap(width: w, height: h, pixels: (0..<(w * h)).map { UInt8(($0 % w) * 255 / (w - 1)) })
        let deep = SelectionBitmap(width: w, height: h, deep: low.pixels.map { UInt16($0) * 257 })
        let area = Mask(base: 0.5), color = RGB(0.9, 0.3, 0.1)
        func canvas() throws -> CGContext {
            let x = try #require(LayerRaster.rgbaContext(w, h, wide: true))
            x.setFillColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1); x.fill(CGRect(x: 0, y: 0, width: 120, height: 20))
            x.setFillColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 0.5); x.fill(CGRect(x: 0, y: 20, width: 120, height: 10))
            return x
        }
        func items(_ m: BlendMode, _ atop: Bool) -> [PaintItem] {
            var f = PaintFill(color: color, area: area, opacity: 0.8, how: m == .normal ? .normal : .blend(m))
            var g = PaintGradient(gradient: GradientFill(), from: .zero, to: CGPoint(x: 1, y: 1), area: area)
            g.mode = m == .normal ? nil : m
            var s = PaintStroke(stroke: BrushStroke(points: [.init(0.1, 0.5), .init(0.9, 0.5)], size: 0.2, hardness: 0.5, flow: 1, opacity: 0.9), color: color)
            s.clip = area; s.mode = m
            if atop { f.preserveAlpha = true; g.preserveAlpha = true; s.preserveAlpha = true }
            var e = s
            e.erase = true; e.mode = nil; e.preserveAlpha = nil
            var clear = f
            clear.how = .clear
            return [.fill(f), .gradient(g), .stroke(s), .stroke(e), .fill(clear)]
        }
        for m in [BlendMode.normal, .multiply, .screen, .color] {
            for atop in [false, true] {
                for (i, item) in items(m, atop).enumerated() {
                    let a = try canvas(), b = try canvas(), c = try canvas()
                    defer { withExtendedLifetime([a, b, c]) {} }
                    PaintRaster.draw([item], in: a, w: w, h: h) { _ in low.cgImage }
                    PaintRaster.draw([item], in: b, w: w, h: h) { _ in deep.cgImage }
                    let p = try #require(WorkingPixels(a)), q = try #require(WorkingPixels(b))
                    var worst = 0.0, changed = false
                    let was = try #require(WorkingPixels(c))
                    for y in 0..<h { for x in 0..<w { for k in 0..<4 {
                        worst = max(worst, abs(p.get(x, y, k) - q.get(x, y, k)))
                        if abs(q.get(x, y, k) - was.get(x, y, k)) > 0.01 { changed = true }
                    } } }
                    #expect(worst < 0.012, "\(m) \(atop) item \(i): \(worst)")
                    #expect(changed || (atop && i == 4), "\(m) \(atop) item \(i) painted nothing")
                }
            }
        }
    }

    /// A soft brush in a 16-bit document fades in more steps than 8 bits have, and lies where it did: plain
    /// and with settings, painting, erasing, in modes, with its transparency locked, by pressure.
    @Test func softStrokesHave16Bits() throws {
        let w = 700, h = 260
        func canvas(_ wide: Bool) throws -> CGContext {
            let x = try #require(LayerRaster.rgbaContext(w, h, wide: wide))
            x.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1); x.fill(CGRect(x: 0, y: 0, width: w, height: 200))
            return x
        }
        func made(_ s: PaintStroke, wide: Bool) throws -> [[Float]] {
            let x = try canvas(wide)
            PaintRaster.draw([.stroke(s)], in: x, w: w, h: h) { _ in nil }
            let p = try #require(WorkingPixels(x))
            defer { withExtendedLifetime(x) {} }
            return (0..<h).map { y in (0..<(w * 4)).map { Float(p.get($0 / 4, y, $0 % 4)) } }
        }
        let line = [CurvePoint(0.45, 0.5), CurvePoint(0.55, 0.5)]
        var plain = PaintStroke(stroke: BrushStroke(points: line, size: 0.6, hardness: 0, flow: 0.3, opacity: 0.8), color: RGB(0.9, 0.1, 0.2))
        plain.spacing = 0.1
        var own = plain, light = plain, erased = plain, times = plain, tint = plain, locked = plain
        own.stroke.brush = BrushMark(BrushSettings(tip: BrushTip(diameter: 420, hardness: 0, spacing: 0.1)), seed: 3)
        light.pressures = [0.2, 1]; light.pressureOpacity = true
        erased.erase = true
        times.mode = .multiply; tint.mode = .color
        locked.preserveAlpha = true
        for (name, s) in [("plain", plain), ("settings", own), ("pressure", light), ("eraser", erased), ("multiply", times), ("color", tint), ("locked", locked)] {
            let low = try made(s, wide: false), deep = try made(s, wide: true)
            var worst: Float = 0, steps = Set<Float>()
            for y in 0..<h { for x in 0..<(w * 4) { worst = max(worst, abs(low[y][x] - deep[y][x])) } }
            for x in 0..<w { steps.insert(deep[h / 2][x * 4 + 1]) }
            #expect(worst < 0.02, "\(name): \(worst)")
            #expect(steps.count > 200, "\(name): \(steps.count)")
            #expect(Set((0..<w).map { low[h / 2][$0 * 4 + 1] }).count < steps.count)
        }
        // hard pencils at half strength: exactly half way
        var pencil = plain
        pencil.aliased = true; pencil.stroke.flow = 1; pencil.stroke.opacity = 0.5; pencil.stroke.hardness = 1
        let half = try made(pencil, wide: true)[h / 2][w / 2 * 4]
        #expect(abs(half - (0.25 + 0.9) / 2) < 0.0008, "\(half)")
    }

    /// Brushed masks: the steps of a soft stroke, in the picture a mask is made from.
    @Test func softStrokesOnMasks() throws {
        var s = BrushStroke(points: [.init(0.5, 0.5)], size: 0.9, hardness: 0, flow: 0.7, opacity: 0.9)
        for settings in [false, true] {
            if settings { s.brush = BrushMark(BrushSettings(tip: BrushTip(diameter: 1800, hardness: 0)), seed: 1) }
            let b = MaskRenderer.bitmap([MaskItem(.add, .stroke(s))], w: 2000, h: 400)
            #expect(b.bitsPerComponent == 16)
            let v = SelectionBitmap(CIImage(cgImage: b, options: [.colorSpace: NSNull()]), width: 2000, height: 400, deep: true)
            let row = Set(try #require(v.deep)[(200 * 2000)..<(201 * 2000)])
            #expect(row.count > 600, "\(settings) \(row.count)")
        }
    }

    /// Alpha channels and layer masks through a 16-bit PSD.
    @Test(arguments: [false, true]) func aPSD(_ big: Bool) throws {
        var (d, id, v) = try every()
        let photo = d.layers[0].id
        try DocumentChannels.setMask(of: { d.update(photo) { $0.mask = LayerMask(Mask(base: 1)) }; return photo }(), to: v, in: &d, renderer: c.base.renderer)
        let mask = try #require(DocumentChannels.maskPicture(of: photo, in: d, width: 256, height: 256, renderer: c.base.renderer))
        #expect(try apart(mask, v) <= 1)
        let (back, _, file, _) = try c.throughPSD(d, psb: big)
        #expect(file.depth == 16 && back.canvas.bitDepth == 16)
        #expect(try c.values(back, back.savedSelections[0].id) == c.values(d, id))
        let again = try #require(DocumentChannels.maskPicture(of: back.layers[0].id, in: back, width: 256, height: 256, renderer: c.base.renderer))
        #expect(try apart(again, v) <= 1)
    }

    /// Copy and Paste between channels.
    @Test func copyAndPaste() throws {
        var (d, id, v) = try every()
        let got = try #require(DocumentChannels.copied(id, selection: nil, in: d, package: package))
        #expect(got.image.bitsPerComponent == 16)
        let to = DocumentChannels.new(in: &d)
        try DocumentChannels.paste(got.image, at: .zero, into: to, in: &d, package: package)
        #expect(try apart(c.values(d, to), v) <= 16)                         // half floats
    }

    /// A 16-bit layer filled through a wide feather has more than 256 steps too.
    @Test func aLayerFilledThroughASoftSelection() throws {
        var d = try c.doc(bits: 16, size: (2000, 40))
        package.deepMasks = true
        var p = PaintContent(width: 2000, height: 40, transform: .centred(in: d.canvas))
        p.items = [.fill(PaintFill(color: .white, area: try soft(d)))]
        d.layers = [DocLayer(.paint(p))]
        let alpha = DocumentSelection.alphaAsGrey(c.base.renderer.render(d, scale: 1))
        #expect(steps(SelectionBitmap(alpha, width: 2000, height: 40, deep: true)) > 600)
    }
}
