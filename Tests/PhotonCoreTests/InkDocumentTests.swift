import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Image ▸ Mode ▸ CMYK Color: inks kept as they are through paint, blending, save and reopen.
struct InkDocumentTests {
    static let black = InkProfile.generic.color(Ink(0, 0, 0, 1))
    static let formats = [8, 16]

    static func document(_ w: Int = 64, _ h: Int = 48, bits: Int = 8) throws -> (PhotonDocument, DocumentPackage) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ink-\(UUID().uuidString).photon")
        return (PhotonDocument(canvas: DocCanvas(width: w, height: h, colorSpace: .workingCMYK, bitDepth: bits)), DocumentPackage(directory: url))
    }

    /// C, M, Y, K and transparency at a canvas pixel (top-left), percent.
    static func inks(_ d: PhotonDocument, _ r: DocumentRenderer, _ x: Int, _ y: Int) -> [Double] {
        let v = all(d, r), i = (y * d.canvas.width + x) * 5
        return (0..<5).map { Double(v[i + $0]) / 655.35 }
    }
    static func all(_ d: PhotonDocument, _ r: DocumentRenderer) -> [UInt16] { r.ink(d).bitmap(bits: 16)!.cmyk(bits: 16, alpha: true)! }
    static func near(_ a: [Double], _ b: [Double], _ by: Double = 0.4) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= by } }

    static func solid(_ i: Ink) -> DocLayer { DocLayer(.fill(FillContent(.solid(InkProfile.generic.color(i))))) }

    // MARK: The profile

    @Test func inksSurvivePackingAndFiles() throws {
        for v in 0...255 {
            let i = Ink(Double(v) / 255, 0, 1, Double(255 - v) / 255)
            let c = RGB(.black, ink: i), back = try #require(c.ink)
            #expect(zip(back.values, i.values).allSatisfy { abs($0 - $1) < 1e-9 })
            #expect(try JSONDecoder().decode(RGB.self, from: JSONEncoder().encode(c)) == c)
        }
        // a colour without inks is written as it always was
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(RGB(0.1, 0.2, 0.3))) as? [String: Double]
        #expect(plain == ["r": 0.1, "g": 0.2, "b": 0.3])
        #expect(try JSONDecoder().decode(RGB.self, from: Data(#"{"r":1,"g":0.5,"b":0}"#.utf8)) == RGB(1, 0.5, 0))
    }

    @Test func profileTablesMatchColorSync() throws {
        let p = InkProfile.generic
        let white = p.color(.none)
        #expect(white.r == 1 && white.g == 1 && white.b == 1)
        #expect(p.separate(.white) == Ink.none)
        // looks: ColorSync's, scaled for black point compensation
        var rng = SystemRandomNumberGenerator()
        let n = 4000
        let px = (0..<(n * 4)).map { _ in UInt16.random(in: 0...65535, using: &rng) }
        let light = InkProfile.linear(inks: px, n, 1, p.cgSpace, .relativeColorimetric), k = p.blackLight(.relativeColorimetric)
        var off = 0.0
        for i in 0..<n {
            let c = p.color(Ink(Double(px[i * 4]) / 65535, Double(px[i * 4 + 1]) / 65535, Double(px[i * 4 + 2]) / 65535, Double(px[i * 4 + 3]) / 65535))
            for (j, v) in [c.r, c.g, c.b].enumerated() { off += abs(v - Double(InkProfile.encode((light[i * 4 + j] - Float(k)) / Float(1 - k)))) * 255 / Double(3 * n) }
        }
        #expect(off < 0.25, "looks off by \(off) of 255")
        // what the profile separates looks like the colour it was given, inside its gamut
        for c in [RGB(0.5, 0.5, 0.5), RGB(0.8, 0.6, 0.5), RGB(0.3, 0.35, 0.3), RGB(0.9, 0.9, 0.7), .black] {
            let b = p.color(p.separate(c))
            #expect(max(abs(b.r - c.r), abs(b.g - c.g), abs(b.b - c.b)) < 0.03, "\(c) came back \(b)")
        }
        print("ink looks off by \(off) of 255 on average")
    }

    /// The pictures' kernels and the single colours agree.
    @Test func picturesAndColoursAgree() throws {
        let p = InkProfile.generic
        for c in [RGB(0.2, 0.4, 0.8), RGB(1, 0, 0), RGB(0.5, 0.5, 0.5), .white, .black, RGB(0, 1, 0)] {
            let light = DocKernels.decode(DocKernels.constant(c.r, c.g, c.b, extent: CGRect(x: 0, y: 0, width: 2, height: 2)))
            let v = try #require(InkPicture(light: light, profile: p).bitmap(bits: 16)?.cmyk(bits: 16, alpha: false)).prefix(4).map { Double($0) / 655.35 }
            let one = p.separate(c).values.map { $0 * 100 }
            #expect(Self.near(Array(v), one, 0.15), "\(c): \(v) and \(one)")
        }
    }

    // MARK: Black type

    /// The point of it all: 100% K text is 0/0/0/100, everywhere.
    @Test(arguments: formats) func blackTypeIsOneInk(_ bits: Int) throws {
        var (d, package) = try Self.document(200, 80, bits: bits)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let t = TextContent(runs: [{ var r = TextRun("HHH"); r.font = "Helvetica-Bold"; r.size = 60; r.color = Self.black; return r }()], transform: LayerTransform(x: 100, y: 40))
        d.layers = [DocLayer(.text(t)), Self.solid(.none)]
        d.layers = [Self.solid(.none), d.layers[0]]
        func check(_ d: PhotonDocument, _ package: DocumentPackage, _ what: String) {
            let v = Self.all(d, DocumentRenderer(package: package))
            var most = [UInt16](repeating: 0, count: 5)
            for i in v.indices { most[i % 5] = max(most[i % 5], v[i]) }
            #expect(most[0] == 0 && most[1] == 0 && most[2] == 0 && most[3] == 65535, "\(what): most C M Y K \(most)")
        }
        check(d, package, "drawn")
        try package.write(d)
        let again = DocumentPackage(directory: package.directory)
        let read = try again.read()
        #expect(read == d && read.canvas.isCMYK)
        check(read, again, "reopened")
        // flattened to pixels, saved and read again
        var flat = read
        try DocumentLayerOps.flatten(in: &flat, renderer: DocumentRenderer(package: again))
        try again.write(flat)
        again.collectGarbage(keeping: flat)
        check(try DocumentPackage(directory: package.directory).read(), DocumentPackage(directory: package.directory), "flattened")
    }

    // MARK: Compositing

    /// Inks add up as Photoshop's numbers do: each channel on its own.
    @Test func blendsEachInk() throws {
        let (d0, package) = try Self.document()
        let a = Ink(0.2, 0.4, 0, 0.1), b = Ink(0.5, 0, 0.3, 0.2)
        func shown(_ m: BlendMode, _ o: Double = 1) -> [Double] {
            var d = d0
            var top = Self.solid(b); top.blend = m; top.opacity = o
            d.layers = [Self.solid(a), top]
            return Array(Self.inks(d, DocumentRenderer(package: package), 20, 20).prefix(4))
        }
        func each(_ f: (Double, Double) -> Double) -> [Double] { zip(a.values, b.values).map { (1 - f(1 - $0, 1 - $1)) * 100 } }
        #expect(Self.near(shown(.normal), b.values.map { $0 * 100 }))
        #expect(Self.near(shown(.multiply), each { $0 * $1 }), "\(shown(.multiply))")
        #expect(Self.near(shown(.screen), each { 1 - (1 - $0) * (1 - $1) }))
        #expect(Self.near(shown(.darken), each(min)) && Self.near(shown(.lighten), each(max)))
        #expect(Self.near(shown(.difference), each { abs($0 - $1) }))
        #expect(Self.near(shown(.normal, 0.5), each { ($0 + $1) / 2 }))
        // the whole colour, by its inks together
        #expect(Self.near(shown(.darkerColor), b.values.map { $0 * 100 }) && Self.near(shown(.lighterColor), a.values.map { $0 * 100 }), "\(shown(.lighterColor))")
        // Color keeps the black below, Luminosity brings its own
        #expect(abs(shown(.color)[3] - 10) < 0.5 && abs(shown(.luminosity)[3] - 20) < 0.5, "\(shown(.color)) \(shown(.luminosity))")
    }

    @Test func adjustsEachInk() throws {
        let (d0, package) = try Self.document()
        let a = Ink(0.2, 0.4, 0.6, 0.1)
        func shown(_ adj: Adjustment) -> [Double] {
            var d = d0
            d.layers = [Self.solid(a), DocLayer(.adjustment(adj))]
            return Array(Self.inks(d, DocumentRenderer(package: package), 20, 20).prefix(4))
        }
        #expect(Self.near(shown(.invert), [80, 60, 40, 90]), "\(shown(.invert))")
        var c = Curves(); c.black = [CurvePoint(0, 0), CurvePoint(255, 127.5)]
        #expect(Self.near(shown(.curves(c)), [20, 40, 60, 55], 0.6), "\(shown(.curves(c)))")
        c = Curves(); c.red = [CurvePoint(0, 0), CurvePoint(255, 127.5)]
        #expect(Self.near(shown(.curves(c)), [60, 40, 60, 10], 0.6), "\(shown(.curves(c)))")
        var m = ChannelMixer(); m.inks = [[0, 100, 0, 0, 0], [0, 100, 0, 0, 0], [0, 0, 50, 0, 10], [0, 0, 100, 0, 0]]
        #expect(Self.near(shown(.channelMixer(m)), [40, 40, 40, 60]), "\(shown(.channelMixer(m)))")
        #expect(Self.near(shown(.channelMixer(ChannelMixer())), [20, 40, 60, 10]))
        var s = SelectiveColor(); s.absolute = true; s.cmyk[7] = [0, 0, 0, 100]       // Neutrals ▸ Black
        let sel = shown(.selectiveColor(s))
        #expect(Self.near(Array(sel.prefix(3)), [20, 40, 60]) && sel[3] > 12, "\(sel)")
        // Hue/Saturation leaves the black alone
        var h = HueSaturation(); h.master.hue = 120
        #expect(abs(shown(.hueSaturation(h))[3] - 10) < 0.5)
    }

    /// Strokes and fills put down their own inks, and only the chosen channels.
    @Test func paintsInks() throws {
        for bits in Self.formats {
            var (d, package) = try Self.document(bits: bits)
            defer { try? FileManager.default.removeItem(at: package.directory) }
            let ink = Ink(0.1, 0.2, 0.3, 0.4)
            var p = PaintContent(width: 64, height: 48, transform: .centred(in: d.canvas))
            var b = BrushStroke(points: [CurvePoint(0.2, 0.5), CurvePoint(0.8, 0.5)], size: 0.4)
            b.hardness = 1
            var s = PaintStroke(stroke: b, color: InkProfile.generic.color(ink))
            p.items = [.stroke(s)]
            d.layers = [Self.solid(.none), DocLayer(.paint(p))]
            let r = DocumentRenderer(package: package)
            #expect(Self.near(Array(Self.inks(d, r, 32, 24).prefix(4)), [10, 20, 30, 40], bits == 8 ? 0.4 : 0.1), "\(Self.inks(d, r, 32, 24))")
            // on Black alone
            s.channels = .black
            p.items = [.stroke(s)]
            d.layers[1].content = .paint(p)
            #expect(Self.near(Array(Self.inks(d, r, 32, 24).prefix(4)), [0, 0, 0, 40]), "\(Self.inks(d, r, 32, 24))")
        }
    }

    @Test func channelNames() {
        #expect(ColorChannels.all.inks == (true, true, true, true))
        #expect(ColorChannels.inks(true, true, true, true) == .all && ColorChannels.inks(true, true, true, false) == .withoutBlack)
        #expect(ColorChannels.withoutBlack.inks == (true, true, true, false) && ColorChannels.withoutBlack != .all)
        var c = ColorChannels.all
        for e in ColorChannels.eachInk { c = c.toggled(ink: e) }
        #expect(c.isEmpty)
        for e in ColorChannels.eachInk { c = c.toggled(ink: e) }
        #expect(c == .all)
    }

    // MARK: Converting

    /// Every kind of layer to CMYK and back.
    @Test(arguments: [DocPixelFormat(space: .sRGB, bits: 8), DocPixelFormat(space: .proPhotoRGB, bits: 16), DocPixelFormat(space: .grayGamma22, bits: 8)])
    func convertsEveryLayerBothWays(_ f: DocPixelFormat) throws {
        let zoo = try ComposeZoo(f)
        var bad: [String] = []
        for c in try zoo.all() {
            let r = DocumentRenderer(package: zoo.package)
            var d = c.doc
            let before = ZooPixels.floats(d, r), plain = ["pixels", "type", "shape", "paragraph type"].contains(c.name)
            try DocumentMode.toCMYK(&d, renderer: r)
            #expect(d.canvas.isCMYK && d.canvas.bitDepth == f.bits)
            if !DocumentMode.adjustments(in: d, notIn: d.canvas.colorSpace).isEmpty { bad.append("\(c.name): kept an adjustment CMYK lacks") }
            let ink = ZooPixels.floats(d, r)
            if ink.contains(where: { !$0.isFinite }) { bad.append("\(c.name): not a number") }
            if plain {                              // each pixel as the profile prints it (soft edges mix in ink, so they differ a little)
                let w = ZooPixels.mean(Self.printed(before), ink)
                if w > 7 { bad.append("\(c.name): off by \(w) in CMYK") }
            }
            try DocumentMode.setColorMode(&d, gray: false, renderer: r)
            #expect(d.canvas.colorSpace == .sRGB)
            let text = String(decoding: try JSONEncoder().encode(d.layers), as: UTF8.self)
            if text.contains(#""ink""#) { bad.append("\(c.name): inks left in RGB") }
            let w = ZooPixels.mean(ink.map { min(max($0, 0), 1) }, ZooPixels.floats(d, r))        // clipped to sRGB
            // type's soft edges mix in the text's gamma in RGB and in ink in CMYK; as pixels they mix alike
            let types = d.allLayers.filter { if case .text = $0.content { return true }; return false }.map(\.id)
            if plain, w > (types.isEmpty ? 4 : 5) { bad.append("\(c.name): off by \(w) back in RGB") }
            if plain, !types.isEmpty {
                for id in types { try LayerRasterize.bake(id, in: &d, renderer: r) }
                let p = ZooPixels.mean(ink.map { min(max($0, 0), 1) }, ZooPixels.floats(d, r))
                print("text gamma: \(f.space) \(c.name): \(w) as type, \(p) as pixels")
                if p > 4 { bad.append("\(c.name): off by \(p) back in RGB, as pixels") }
            }
        }
        // an opaque colour comes back as it was, and shows as printed
        var s = PhotonDocument(canvas: zoo.canvas, layers: [DocLayer(.fill(FillContent(.solid(f.space.isGray ? RGB(0.4, 0.4, 0.4) : RGB(0.7, 0.5, 0.4)))))])
        let r = DocumentRenderer(package: zoo.package), was = ZooPixels.floats(s, r)
        try DocumentMode.toCMYK(&s, renderer: r)
        let ink = ZooPixels.floats(s, r)
        #expect(ZooPixels.worst(Self.printed(was), ink) < 0.7 && ZooPixels.worst(was, ink) < 4)
        try DocumentMode.setColorMode(&s, gray: false, renderer: r)
        #expect(ZooPixels.worst(ink, ZooPixels.floats(s, r)) < 1)
        #expect(bad.isEmpty, "\(bad.joined(separator: "\n"))")
    }

    /// Premultiplied extended-sRGB floats as the generic profile separates and shows them.
    static func printed(_ v: [Float]) -> [Float] {
        var o = v
        for i in stride(from: 0, to: v.count, by: 4) where v[i + 3] > 0.001 {
            let a = Double(v[i + 3]), c = InkProfile.generic.own(RGB(Double(v[i]) / a, Double(v[i + 1]) / a, Double(v[i + 2]) / a))
            o[i] = Float(c.r * a); o[i + 1] = Float(c.g * a); o[i + 2] = Float(c.b * a)
        }
        return o
    }

    /// Assign Profile and 16 → 8 bits keep the inks.
    @Test func assigningKeepsTheInks() throws {
        var (d, package) = try Self.document(bits: 16)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        d.layers = [Self.solid(Ink(0.3, 0.6, 0.1, 0.25))]
        let r = DocumentRenderer(package: package)
        try DocumentLayerOps.flatten(in: &d, renderer: r)
        guard case .paint(let p) = d.layers[0].content, let id = p.bitmapAssetID else { Issue.record("not pixels"); return }
        #expect(package.inkBitmap(id)?.cmy.bitsPerComponent == 16)
        #expect(Self.near(Array(Self.inks(d, r, 5, 5).prefix(4)), [30, 60, 10, 25], 0.05))
        try DocumentMode.setBitDepth(&d, to: 8, package: package)
        r.invalidate()
        #expect(Self.near(Array(Self.inks(d, r, 5, 5).prefix(4)), [30, 60, 10, 25], 0.45))
        #expect(throws: DocumentColorProfile.WrongMode.self) { try DocumentColorProfile.assign(&d, to: .sRGB, package: package) }
    }
}
