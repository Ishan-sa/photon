import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Image ▸ Mode ▸ Lab Color: L, a and b kept as they are through paint, blending, channels, save and PSD.
struct LabDocumentTests {
    static let formats = [8, 16]
    /// Far outside sRGB (and Display P3).
    static let vivid = LabColor(l: 60, a: -100, b: 60)

    static func document(_ w: Int = 64, _ h: Int = 48, bits: Int = 8) throws -> (PhotonDocument, DocumentPackage) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lab-\(UUID().uuidString).photon")
        return (PhotonDocument(canvas: DocCanvas(width: w, height: h, colorSpace: .lab, bitDepth: bits)), DocumentPackage(directory: url))
    }
    static func solid(_ c: LabColor) -> DocLayer { DocLayer(.fill(FillContent(.solid(InkProfile.lab(c))))) }

    /// The composite's numbers (L, a, b, transparency), 0…255, at every pixel.
    static func all(_ d: PhotonDocument, _ r: DocumentRenderer) -> [Double] {
        let e = CGRect(x: 0, y: 0, width: d.canvas.width, height: d.canvas.height)
        var px = [Float](repeating: 0, count: d.canvas.width * d.canvas.height * 4)
        let img = r.render(d, scale: 1).carriedInk!.cmy
        px.withUnsafeMutableBytes { DocumentRenderer.context.render(img, toBitmap: $0.baseAddress!, rowBytes: d.canvas.width * 16, bounds: e, format: .RGBAf, colorSpace: nil) }
        var o = px.map { Double($0) * 255 }
        for i in stride(from: 0, to: o.count, by: 4) where px[i + 3] > 0 { for c in 0..<3 { o[i + c] /= Double(px[i + 3]) } }
        return o
    }
    static func lab(_ d: PhotonDocument, _ r: DocumentRenderer, _ x: Int, _ y: Int) -> LabColor {
        let v = all(d, r), i = (y * d.canvas.width + x) * 4
        return LabColor(numbers: RGB(v[i] / 255, v[i + 1] / 255, v[i + 2] / 255))
    }
    static func off(_ a: LabColor, _ b: LabColor) -> Double { max(abs(a.l - b.l), abs(a.a - b.a), abs(a.b - b.b)) }

    // MARK: Numbers

    @Test func numbersAndColours() throws {
        #expect(LabColor(l: 100, a: 0, b: 0).numbers == RGB(1, 128.0 / 255, 128.0 / 255))
        for l in stride(from: 0.0, through: 255, by: 15) { for a in stride(from: 0.0, through: 255, by: 17) {
            let c = LabColor(numbers: RGB(l / 255, a / 255, 1 - a / 255)), kept = InkProfile.lab(c)
            #expect(Self.off(try #require(kept.ink?.lab), c) < 1e-6)
            #expect(try JSONDecoder().decode(RGB.self, from: JSONEncoder().encode(kept)) == kept)
        } }
        #expect(DocColorSpace(rawValue: "lab") == .lab && DocColorSpace.parse("Lab Color") == .lab)
        #expect(DocCanvas(width: 1, height: 1, colorSpace: .lab, bitDepth: 16).modeLabel == "Lab/16")
        // a CMYK document takes a Lab colour through its look, and the other way round
        #expect(DocumentPixels.documentNumbers(InkProfile.lab(LabColor(l: 100, a: 0, b: 0)), in: .workingCMYK).ink?.isLab == false)
        #expect(DocumentPixels.documentNumbers(InkProfile.generic.color(Ink(0, 0, 0, 1)), in: .lab).ink?.isLab == true)
    }

    /// The kernels and the single colours agree, and greys have no colour at all.
    @Test func picturesAndColoursAgree() throws {
        for c in [RGB(1, 0, 0), RGB(0.2, 0.4, 0.8), RGB(0.5, 0.5, 0.5), .white, .black, RGB(0.02, 0.01, 0.03)] {
            let light = DocKernels.decode(DocKernels.constant(c.r, c.g, c.b, extent: CGRect(x: 0, y: 0, width: 2, height: 2)))
            let p = InkPicture(light: light, profile: .lab), v = DocumentKernelProbe.floats(p.cmy), want = LabColor(c).numbers
            #expect(abs(v[0] - want.r) + abs(v[1] - want.g) + abs(v[2] - want.b) < 0.001, "\(c): \(v), \(want)")
            let back = DocumentKernelProbe.floats(DocKernels.encode(p.look))
            #expect(abs(back[0] - c.r) + abs(back[1] - c.g) + abs(back[2] - c.b) < 0.002, "\(c) came back \(back)")
        }
    }

    // MARK: Documents

    /// A colour no RGB profile has, kept through save, reopening, flattening and 16 ↔ 8 bits.
    @Test(arguments: formats) func keepsColoursNoProfileHas(_ bits: Int) throws {
        var (d, package) = try Self.document(bits: bits)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        d.layers = [Self.solid(Self.vivid)]
        #expect(Self.off(Self.lab(d, DocumentRenderer(package: package), 9, 9), Self.vivid) < 0.3)
        try package.write(d)
        let again = DocumentPackage(directory: package.directory)
        var e = try again.read()
        #expect(e == d)
        try DocumentLayerOps.flatten(in: &e, renderer: DocumentRenderer(package: again))
        try again.write(e)
        again.collectGarbage(keeping: e)
        let third = DocumentPackage(directory: package.directory)
        e = try third.read()
        #expect(Self.off(Self.lab(e, DocumentRenderer(package: third), 9, 9), Self.vivid) < 0.51)
        try DocumentMode.setBitDepth(&e, to: bits == 8 ? 16 : 8, dither: true, package: third)
        #expect(Self.off(Self.lab(e, DocumentRenderer(package: third), 9, 9), Self.vivid) < 1.01)
    }

    /// Painting on Lightness leaves a and b alone; a stroke puts down its own colour.
    @Test(arguments: formats) func paintsChannels(_ bits: Int) throws {
        var (d, package) = try Self.document(bits: bits)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let base = LabColor(l: 40, a: 50, b: -30), ink = LabColor(l: 80, a: -20, b: 70)
        d.layers = [Self.solid(base)]
        let r = DocumentRenderer(package: package)
        try DocumentLayerOps.flatten(in: &d, renderer: r)
        guard case .paint(var p) = d.layers[0].content else { Issue.record("not pixels"); return }
        var b = BrushStroke(points: [CurvePoint(0.2, 0.5), CurvePoint(0.8, 0.5)], size: 0.4)
        b.hardness = 1
        func painted(_ c: ColorChannels?, _ m: BlendMode? = nil) -> LabColor {
            var s = PaintStroke(stroke: b, color: InkProfile.lab(ink))
            s.channels = c; s.mode = m
            var q = p; q.items = [.stroke(s)]
            var e = d; e.layers[0].content = .paint(q)
            return Self.lab(e, r, 32, 24)
        }
        let t = bits == 8 ? 0.6 : 0.3
        #expect(Self.off(painted(nil), ink) < t, "\(painted(nil))")
        let l = painted(.red)
        #expect(abs(l.l - 80) < 1 && abs(l.a - 50) < t && abs(l.b + 30) < t, "\(l)")
        // the software modes and the Core Graphics ones, as the compositor has them
        for m in BlendMode.allCases where m != .dissolve && m != .normal {
            let n = base.numbers, s = ink.numbers, v = BlendMath.lab((n.r, n.g, n.b), (s.r, s.g, s.b), m)
            let want = LabColor(numbers: RGB(v.0, v.1, v.2)), got = painted(nil, m)
            #expect(Self.off(got, want) < 1.3, "\(m): \(got), not \(want)")
        }
        p.items = []
    }

    /// Every blend mode: the compositor's kernel and BlendMath make the same colour.
    @Test func blendModesMatch() throws {
        let (d0, package) = try Self.document(8, 8, bits: 16)
        let r = DocumentRenderer(package: package)
        let pairs = [(LabColor(l: 40, a: 50, b: -30), LabColor(l: 80, a: -20, b: 70)), (LabColor(l: 90, a: 0, b: 0), LabColor(l: 20, a: 0, b: 0)), (LabColor(l: 70, a: -60, b: 20), LabColor(l: 50, a: 10, b: 90))]
        for (b, s) in pairs {
            for m in BlendMode.allCases where m != .dissolve {
                var d = d0, top = Self.solid(s); top.blend = m
                d.layers = [Self.solid(b), top]
                let n = b.numbers, k = s.numbers, v = BlendMath.lab((n.r, n.g, n.b), (k.r, k.g, k.b), m)
                let want = LabColor(numbers: RGB(v.0, v.1, v.2)), got = Self.lab(d, r, 3, 3)
                #expect(Self.off(got, want) < 0.3, "\(m): \(got), not \(want)")
                top.opacity = 0.5
                d.layers = [Self.solid(b), top]
                let half = Self.lab(d, r, 3, 3)
                #expect(Self.off(half, LabColor(l: (b.l + want.l) / 2, a: (b.a + want.a) / 2, b: (b.b + want.b) / 2)) < 0.4, "\(m) at 50%: \(half)")
                // greys stay grey
                if b.a == 0, s.a == 0 { #expect(abs(got.a) < 0.05 && abs(got.b) < 0.05, "\(m) coloured a grey: \(got)") }
            }
        }
        // white changes nothing in Multiply, black nothing in Screen
        for (m, l) in [(BlendMode.multiply, 100.0), (.screen, 0), (.linearBurn, 100), (.linearDodge, 0)] {
            var d = d0, top = Self.solid(LabColor(l: l, a: 0, b: 0)); top.blend = m
            d.layers = [Self.solid(Self.vivid), top]
            #expect(Self.off(Self.lab(d, r, 3, 3), Self.vivid) < 0.3, "\(m)")
        }
        #expect(BlendMode.allCases.filter { !$0.available(in: .lab) }.count == 8 && BlendMode.allCases.allSatisfy { $0.available(in: .sRGB) && $0.available(in: .workingCMYK) })
    }

    @Test func adjusts() throws {
        let (d0, package) = try Self.document()
        let r = DocumentRenderer(package: package), a = LabColor(l: 40, a: 50, b: -30)
        func shown(_ adj: Adjustment, _ on: LabColor = a) -> LabColor {
            var d = d0
            d.layers = [Self.solid(on), DocLayer(.adjustment(adj))]
            return Self.lab(d, r, 20, 20)
        }
        #expect(Self.off(shown(.invert), LabColor(l: 60, a: -50, b: 30)) < 0.6, "\(shown(.invert))")
        var c = Curves(); c.red = [CurvePoint(0, 0), CurvePoint(255, 127.5)]
        #expect(Self.off(shown(.curves(c)), LabColor(l: 20, a: 50, b: -30)) < 0.6, "\(shown(.curves(c)))")
        // an RGB document's composite curve is Lightness's
        c = Curves(); c.rgb = [CurvePoint(0, 0), CurvePoint(255, 127.5)]
        #expect(Self.off(shown(.curves(c)), LabColor(l: 20, a: 50, b: -30)) < 0.6)
        let t = shown(.threshold(level: 90))
        #expect(Self.off(t, LabColor(l: 100, a: 0, b: 0)) < 0.2, "\(t)")
        var bc = BrightnessContrast(); bc.brightness = 50
        let lit = shown(.brightnessContrast(bc))
        #expect(lit.l > 45 && abs(lit.a - 50) < 0.3 && abs(lit.b + 30) < 0.3, "\(lit)")
        // what an adjustment does nothing to stays exact, outside sRGB too
        for adj in [Adjustment.hueSaturation(HueSaturation()), .colorBalance(ColorBalance()), .levels(Levels())] {
            #expect(Self.off(shown(adj, Self.vivid), Self.vivid) < 0.3, "\(adj.kind): \(shown(adj, Self.vivid))")
        }
        // the ones that work on the look do what they do in RGB
        var h = HueSaturation(); h.master.hue = 60
        let rgb = RGB(0.7, 0.45, 0.4)
        var e = PhotonDocument(canvas: DocCanvas(width: 64, height: 48))
        e.layers = [DocLayer(.fill(FillContent(.solid(rgb)))), DocLayer(.adjustment(.hueSaturation(h)))]
        let s = try #require(DocInfo.sample(e, renderer: r, at: CGPoint(x: 5, y: 5)))
        #expect(Self.off(shown(.hueSaturation(h), LabColor(rgb)), LabColor(s.rgb)) < 0.8, "\(shown(.hueSaturation(h), LabColor(rgb))), \(LabColor(s.rgb))")
        for k in [Adjustment.Kind.vibrance, .blackWhite, .channelMixer, .selectiveColor, .colorLookup] { #expect(!k.available(in: DocColorSpace.lab)) }
        #expect(Adjustment.Kind.curves.available(in: DocColorSpace.lab) && Adjustment.Kind.hueSaturation.available(in: DocColorSpace.lab))
    }

    /// Sharpening and blurring don't tint greys; grey noise is on Lightness only.
    @Test func filters() throws {
        var (d, package) = try Self.document()
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let r = DocumentRenderer(package: package)
        d.layers = [Self.solid(LabColor(l: 50, a: 30, b: -10))]
        try DocumentLayerOps.flatten(in: &d, renderer: r)
        for f in [SmartFilter(.addNoise, ["amount": 20, "mono": 1]), SmartFilter(.gaussianBlur, ["radius": 2]), SmartFilter(.unsharpMask, ["amount": 200, "radius": 2])] {
            var e = d
            e.layers[0].filters = [f]
            let v = Self.all(e, r)
            var ab = 0.0, l = 0.0
            for i in stride(from: 0, to: v.count, by: 4) { l = max(l, abs(v[i] - 127.5)); ab = max(ab, abs(v[i + 1] - 158), abs(v[i + 2] - 118)) }
            #expect(ab < 0.6 && (f.kind == .addNoise ? l > 10 : l < 1), "\(f.kind): L moved \(l), a and b \(ab)")
        }
        // the ones that make colours of their own still work, and stay finite
        for k in SmartFilterKind.allCases where k.available(in: .lab) {
            var e = d
            e.layers[0].filters = [SmartFilter(k)]
            #expect(Self.all(e, r).allSatisfy { $0.isFinite }, "\(k)")
        }
    }

    // MARK: Converting

    @Test(arguments: [DocPixelFormat(space: .sRGB, bits: 8), DocPixelFormat(space: .proPhotoRGB, bits: 16), DocPixelFormat(space: .grayGamma22, bits: 8), DocPixelFormat(space: .workingCMYK, bits: 8)])
    func convertsEveryLayerBothWays(_ f: DocPixelFormat) throws {
        let zoo = try ComposeZoo(f)
        var bad: [String] = []
        for c in try zoo.all() {
            let r = DocumentRenderer(package: zoo.package)
            var d = c.doc
            let before = ZooPixels.floats(d, r), plain = ["pixels", "type", "shape", "paragraph type"].contains(c.name)
            try DocumentMode.toLab(&d, renderer: r)
            #expect(d.canvas.isLab && d.canvas.bitDepth == f.bits)
            if !DocumentMode.adjustments(in: d, notIn: .lab).isEmpty { bad.append("\(c.name): kept an adjustment Lab lacks") }
            let lab = ZooPixels.floats(d, r)
            if lab.contains(where: { !$0.isFinite }) { bad.append("\(c.name): not a number") }
            let w = ZooPixels.mean(before, lab)                    // (soft edges mix in Lab)
            if plain, w > 3 { bad.append("\(c.name): off by \(w) in Lab") }
            try DocumentMode.setColorMode(&d, gray: false, renderer: r)
            #expect(d.canvas.colorSpace == .sRGB)
            if String(decoding: try JSONEncoder().encode(d.layers), as: UTF8.self).contains(#""ink""#) { bad.append("\(c.name): Lab numbers left in RGB") }
            let v = ZooPixels.mean(lab.map { min(max($0, 0), 1) }, ZooPixels.floats(d, r))
            if plain, v > 3 { bad.append("\(c.name): off by \(v) back in RGB") }
        }
        #expect(bad.isEmpty, "\(bad.joined(separator: "\n"))")
    }

    /// A stroke on Red (or Lightness) alone looks the same in the other mode, whose channels are others.
    @Test func strokesOnOneChannelConvert() throws {
        for lab in [false, true] {
            var (d, package) = try Self.document()
            defer { try? FileManager.default.removeItem(at: package.directory) }
            if !lab { d.canvas.colorSpace = .sRGB }
            d.layers = [DocLayer(.fill(FillContent(.solid(lab ? InkProfile.lab(LabColor(l: 40, a: 50, b: -30)) : RGB(0.2, 0.5, 0.7)))))]
            let r = DocumentRenderer(package: package)
            try DocumentLayerOps.flatten(in: &d, renderer: r)
            guard case .paint(var p) = d.layers[0].content else { Issue.record("not pixels"); return }
            var b = BrushStroke(points: [CurvePoint(0.2, 0.5), CurvePoint(0.8, 0.5)], size: 0.4)
            b.hardness = 1
            var s = PaintStroke(stroke: b, color: .white)
            s.channels = .red
            p.items = [.stroke(s)]
            d.layers[0].content = .paint(p)
            let before = ZooPixels.floats(d, r)
            if lab { try DocumentMode.setColorMode(&d, gray: false, renderer: r) } else { try DocumentMode.toLab(&d, renderer: r) }
            #expect(ZooPixels.mean(before.map { min(max($0, 0), 1) }, ZooPixels.floats(d, r).map { min(max($0, 0), 1) }) < 1.5, "from Lab: \(lab)")
        }
    }

    // MARK: Files and channels

    @Test(arguments: [(8, false), (16, false), (8, true)]) func psdKeepsTheNumbers(_ bits: Int, _ large: Bool) throws {
        var (d, package) = try Self.document(60, 40, bits: bits)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        func number(_ i: Int, _ c: Int) -> Int {
            let x = i % 40, y = i / 40
            return c == 0 ? x * 1680 : c == 1 ? y * 2259 : (39 - x) * 1680
        }
        let made = InkBitmap.make(40, 30, bits: bits, ink: number, alpha: { $0 % 40 < 30 ? 65535 : 32768 }, lab: true)
        let ramp = try #require(made)
        let px = DocLayer(.paint(PaintContent(width: 40, height: 30, transform: LayerTransform(x: 25, y: 20), bitmapAssetID: try package.addAsset(ink: ramp))), name: "Ramps")
        var curves = Curves(); curves.green = [CurvePoint(0, 0), CurvePoint(128, 100), CurvePoint(255, 255)]
        var shadow = StyleShadow(); shadow.color = InkProfile.lab(LabColor(l: 30, a: 20, b: -40))
        var solid = Self.solid(Self.vivid); solid.name = "Vivid"; solid.opacity = 0.5
        var shaded = px; shaded.id = UUID(); shaded.name = "Shaded"; shaded.styles = [.dropShadow(shadow)]
        d.layers = [solid, px, DocLayer(.adjustment(.curves(curves)), name: "Curves"), shaded]
        let r = DocumentRenderer(package: package)
        let (data, report) = try PSDExport.data(d, renderer: r, large: large)
        let f = try PSDFile.parse(data)
        #expect(f.colorMode == 9 && f.channels >= 3 && f.depth == bits && report.rasterized.isEmpty)
        #expect(f.resource(0x040F) == nil)
        let back = try PSDImport.read(data: data, into: package)
        #expect(back.warnings.isEmpty, "\(back.warnings)")
        let e = back.document
        #expect(e.canvas.isLab && e.canvas.bitDepth == bits && e.layers.map(\.name) == d.layers.map(\.name))
        #expect(e.layers[2].content == d.layers[2].content)
        guard case .dropShadow(let s)? = e.layers[3].styles.first, let l = s.color.ink?.lab else { Issue.record("no shadow colour in Lab"); return }
        #expect(Self.off(l, LabColor(l: 30, a: 20, b: -40)) < 0.01)
        let a = Self.all(d, r), b = Self.all(e, r)
        var most = 0.0
        for i in a.indices { most = max(most, abs(a[i] - b[i]) * (i % 4 == 3 ? 1 : a[i / 4 * 4 + 3] / 255)) }
        #expect(most <= 1.6, "off by \(most) of 255")
        // the merged picture on white: L 255, a and b 128
        var clear = d; clear.layers = [px]
        let m = try #require(try PSDFile.parse(PSDExport.data(clear, renderer: r).0).decodeComposite16())
        #expect(m[0][59] == 65535 && m[1][59] == 32896 && m[2][59] == 32896, "\(m[0][59]) \(m[1][59]) \(m[2][59])")
    }

    @Test func splitsAndMerges() throws {
        var (d, package) = try Self.document(20, 10)
        d.layers = [Self.solid(LabColor(l: 40, a: 50, b: -30))]
        let r = DocumentRenderer(package: package)
        var made: [DocumentPackage] = [package]
        defer { for p in made { try? FileManager.default.removeItem(at: p.directory) } }
        func new() throws -> DocumentPackage { let p = try Self.document().1; made.append(p); return p }
        try DocumentLayerOps.flatten(in: &d, renderer: r)
        #expect(ChannelDocuments.parts(of: d).map(\.name) == ["Lightness", "a", "b"])
        let parts = try ChannelDocuments.split(d, renderer: r) { _ in try new() }
        let s: [ChannelDocuments.Source] = parts.map { ($0.doc, DocumentRenderer(package: $0.package), "") }, to = try new()
        let back = try ChannelDocuments.merge(lightness: s[0], a: s[1], b: s[2], into: to)
        #expect(zip(Self.all(d, r), Self.all(back, DocumentRenderer(package: to))).allSatisfy { abs($0 - $1) < 0.01 })
        // Lightness alone on show is a grey picture
        let only = DocumentChannels.shown(.red, of: r.render(d, scale: 1), in: d), v = DocumentKernelProbe.floats(DocKernels.encode(only))
        #expect(abs(v[0] - v[1]) < 0.002 && abs(v[1] - v[2]) < 0.002, "\(v)")
        #expect(ColorChannels.each(in: .lab).map { $0.label(in: .lab) } == ["Lightness", "a", "b"])
        #expect(ColorChannels(parsing: "ab", in: .lab) == [.green, .blue] && ColorChannels(parsing: "Lightness", in: .lab) == .red && ColorChannels(parsing: "cyan", in: .lab) == nil)
    }
}

/// The first pixel of a Core Image picture, as it is.
enum DocumentKernelProbe {
    static func floats(_ i: CIImage) -> [Double] {
        var px = [Float](repeating: 0, count: 4)
        DocumentRenderer.context.render(i, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: i.extent.minX, y: i.extent.minY, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return px.map(Double.init)
    }
}
