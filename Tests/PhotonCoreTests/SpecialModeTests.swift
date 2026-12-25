import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Image ▸ Mode's Duotone, Indexed Color, Bitmap and Multichannel.
struct SpecialModeTests {
    typealias Pixel = (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)

    /// One pixel layer, made pixel by pixel (x, y → R, G, B, A, premultiplied).
    static func document(_ space: DocColorSpace, _ w: Int = 64, _ h: Int = 48, bits: Int = 8, clear: Bool = false, at: Pixel) throws -> (doc: PhotonDocument, r: DocumentRenderer) {
        let package = DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("special-\(UUID().uuidString).photon"))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { let v = at(x, y), i = (y * w + x) * 4; px[i] = v.0; px[i + 1] = v.1; px[i + 2] = v.2; px[i + 3] = v.3 } }
        let cg = try #require(FlatPixels(width: w, height: h, rgba: px).image(space))
        var d = PhotonDocument(canvas: DocCanvas(width: w, height: h, ppi: 72, colorSpace: space, bitDepth: bits))
        var l = DocumentLayerOps.bitmapLayer(asset: try package.addAsset(image: cg, format: d.canvas.pixelFormat), name: "Background", canvas: d.canvas)
        l.isBackground = !clear
        d.layers = [l]
        return (d, DocumentRenderer(package: package))
    }
    static func ramp(_ w: Int = 256, _ h: Int = 32) throws -> (doc: PhotonDocument, r: DocumentRenderer) {
        try document(.grayGamma22, w, h) { x, _ in let v = UInt8(x * 255 / (w - 1)); return (v, v, v, 255) }
    }
    static func pixels(_ d: PhotonDocument, _ r: DocumentRenderer, clear: Bool = false) throws -> FlatPixels { try FlatPixels(d, r, clear: clear) }
    /// The picture as shown, sRGB 0…255.
    static func look(_ d: PhotonDocument, _ r: DocumentRenderer, _ x: Int, _ y: Int = 5) -> [Double] {
        var px = [Float](repeating: 0, count: 4)
        DocumentRenderer.context.render(r.picture(d, scale: 1), toBitmap: &px, rowBytes: 16, bounds: CGRect(x: x, y: d.canvas.height - 1 - y, width: 1, height: 1), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return px.prefix(3).map { Double($0) * 255 }
    }
    /// Through a PSD and back.
    static func psd(_ d: PhotonDocument, _ r: DocumentRenderer, large: Bool = false) throws -> (data: Data, doc: PhotonDocument, r: DocumentRenderer) {
        let data = try PSDExport.data(d, renderer: r, large: large).0
        let p = DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("back-\(UUID().uuidString).photon"))
        return (data, try PSDImport.read(data: data, into: p).document, DocumentRenderer(package: p))
    }

    @Test func ordinaryDocumentsAreWrittenAsBefore() throws {
        let c = DocCanvas(width: 10, height: 10)
        let s = String(decoding: try JSONEncoder().encode(c), as: UTF8.self)
        #expect(!s.contains("special") && !s.contains("settled"))
        // and a mode from a later version opens as the plain document it is kept in
        let odd = Data(#"{"width":10,"height":10,"colorSpace":"sRGB","special":{"rainbow":{}}}"#.utf8)
        #expect(try JSONDecoder().decode(DocCanvas.self, from: odd).special == nil)
        for m in [SpecialMode.bitmap, .multichannel, .indexed(ColorTable([PaletteColor(1, 2, 3), PaletteColor(255, 0, 9)], transparent: true)), .duotone(Duotone([DuotoneInk("Blue", RGB(0, 0, 1), curve: DuotoneInk.curve([(50, 70)]))]))] {
            var c = c; c.special = m
            #expect(try JSONDecoder().decode(DocCanvas.self, from: JSONEncoder().encode(c)) == c)
        }
    }

    // MARK: Duotone

    @Test func aBlackMonotoneIsTheGrayscalePicture() throws {
        var (d, r) = try Self.ramp()
        let before = stride(from: 0, to: 256, by: 5).map { Self.look(d, r, $0)[0] }
        try SpecialModes.toDuotone(&d, Duotone([DuotoneInk("Black", .black)]))
        #expect(d.canvas.modeLabel == "Duotone/8")
        for (i, x) in stride(from: 0, to: 256, by: 5).enumerated() {
            let v = Self.look(d, r, x)
            #expect(v.allSatisfy { abs($0 - before[i]) < 0.6 }, "\(x): \(v) \(before[i])")
        }
        // Grayscale again: the greys were never touched
        try DocumentMode.setMode(&d, to: .workingGray, renderer: r)
        #expect(d.canvas.modeLabel == "Gray/8" && Self.look(d, r, 100)[0] == before[20])
    }

    @Test func inksAndCurves() throws {
        var (d, r) = try Self.ramp()
        let blue = RGB(0, 0.2, 0.7)
        try SpecialModes.toDuotone(&d, Duotone([DuotoneInk("Blue", blue)]))
        var v = Self.look(d, r, 0)
        #expect(abs(v[0]) < 1 && abs(v[1] - 51) < 1 && abs(v[2] - 178.5) < 1, "full ink is the ink: \(v)")
        #expect(Self.look(d, r, 255).allSatisfy { abs($0 - 255) < 0.6 }, "no ink is paper")
        // a curve that prints nothing before half
        try SpecialModes.toDuotone(&d, Duotone([DuotoneInk("Blue", blue, curve: DuotoneInk.curve([(0, 0), (50, 0), (100, 100)]))]))
        #expect(Self.look(d, r, 140).allSatisfy { abs($0 - 255) < 1 }, "\(Self.look(d, r, 140))")
        // two inks multiply
        try SpecialModes.toDuotone(&d, Duotone([DuotoneInk("Cyan", RGB(0, 1, 1)), DuotoneInk("Yellow", RGB(1, 1, 0))]))
        v = Self.look(d, r, 0)
        #expect(v[0] < 1 && abs(v[1] - 255) < 1 && v[2] < 1, "\(v)")
        #expect(Duotone([DuotoneInk("a", .black), DuotoneInk("b", .black), DuotoneInk("c", .black)]).type == "Tritone")
        // to RGB: what it looked like, in RGB numbers
        let mid = Self.look(d, r, 128)
        try DocumentMode.setMode(&d, to: .workingRGB, renderer: r)
        #expect(d.canvas.modeLabel == "RGB/8" && zip(Self.look(d, r, 128), mid).allSatisfy { abs($0 - $1) < 1 }, "\(Self.look(d, r, 128)) \(mid)")
        // only from 8-bit Grayscale
        #expect(throws: SpecialModeError.self) { try SpecialModes.toDuotone(&d, Duotone([DuotoneInk("Black", .black)])) }
    }

    @Test(arguments: [false, true]) func duotonePSD(_ large: Bool) throws {
        var (d, r) = try Self.ramp()
        d.layers.append(DocLayer(.fill(FillContent(.solid(RGB(0.5, 0.5, 0.5)))), name: "Half"))
        d.layers[1].opacity = 0.4
        let t = Duotone([DuotoneInk("PANTONE 300", RGB(0, 0.25, 0.75), curve: DuotoneInk.curve([(0, 0), (30, 12.5), (100, 90)])), DuotoneInk("Black", InkProfile.working.color(Ink(0, 0, 0, 1)))])
        try SpecialModes.toDuotone(&d, t)
        let (data, back, r2) = try Self.psd(d, r, large: large)
        #expect(Array(data[24..<30]) == [0, 8, 0, 0, 2, 12], "mode 8, 524 bytes")
        #expect(back.canvas.modeLabel == "Duotone/8" && back.layers.map(\.name) == ["Background", "Half"])
        let b = try #require(back.canvas.duotone)
        #expect(b.inks.map(\.name) == ["PANTONE 300", "Black"] && b.inks[0].curve == t.inks[0].curve && b.inks[1].color.ink?.k == 1)
        for x in [0, 40, 128, 220] { #expect(zip(Self.look(d, r, x), Self.look(back, r2, x)).allSatisfy { abs($0 - $1) < 1.1 }, "\(x)") }
        #expect(CGImageSourceCreateWithData(data as CFData, nil).map { CGImageSourceGetCount($0) } == 1 || large)
    }

    /// Pictures that leave a Duotone have its colours.
    @Test func exportsKeepTheInks() throws {
        var (d, r) = try Self.ramp()
        try SpecialModes.toDuotone(&d, Duotone([DuotoneInk("Red", RGB(1, 0, 0))]))
        var o = ExportOptions(); o.format = .png
        let cg = try #require(DocExporter.render(d, renderer: r, width: 256, options: o))
        var px = [UInt8](repeating: 0, count: 256 * 32 * 4)
        CGContext(data: &px, width: 256, height: 32, bitsPerComponent: 8, bytesPerRow: 1024, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            .draw(cg, in: CGRect(x: 0, y: 0, width: 256, height: 32))
        #expect(px[0] > 250 && px[1] < 4 && px[2] < 4)
    }

    // MARK: Indexed

    static func photo(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8) { (UInt8(x * 4), UInt8(y * 5), UInt8((x * y) % 256), 255) }

    @Test(arguments: IndexedOptions.Palette.listed.filter { $0 != .exact }, [WebDither.none, .diffusion, .pattern, .noise])
    func everyPixelIsInTheTable(_ p: IndexedOptions.Palette, _ dither: WebDither) throws {
        var (d, r) = try Self.document(.sRGB, at: Self.photo)
        var o = IndexedOptions(); o.palette = p; o.colors = 32; o.dither = dither
        try IndexedColor.convert(&d, o, renderer: r)
        let t = try #require(d.canvas.colorTable), px = try Self.pixels(d, r), have = Set(t.colors.map(\.key))
        #expect(d.canvas.modeLabel == "Index" && d.layers.map(\.name) == ["Index"] && t.colors.count <= (p.counts ? 32 : 256))
        #expect((0..<px.count).allSatisfy { have.contains(PaletteColor(px.rgba[$0 * 4], px.rgba[$0 * 4 + 1], px.rgba[$0 * 4 + 2]).key) })
        if p.counts, p != .uniform { #expect(have.contains(0) && have.contains(0xFFFFFF), "Forced: Black and White") }
    }

    @Test func exactKeepsEveryNumber() throws {
        var (d, r) = try Self.document(.sRGB) { x, y in (UInt8(x / 8 * 30), UInt8(y / 8 * 40), 7, 255) }
        let before = try Self.pixels(d, r).rgba
        var o = IndexedOptions(); o.palette = .exact
        try IndexedColor.convert(&d, o, renderer: r)
        #expect(try d.canvas.colorTable?.colors.count == 48 && (try Self.pixels(d, r).rgba) == before)
        try DocumentMode.setMode(&d, to: .workingRGB, renderer: r)
        #expect(try d.canvas.special == nil && d.canvas.modeLabel == "RGB/8" && d.layers[0].name == "Background" && (try Self.pixels(d, r).rgba) == before)
        var (many, r2) = try Self.document(.sRGB, at: Self.photo)
        #expect(throws: SpecialModeError.self) { try IndexedColor.convert(&many, o, renderer: r2) }
        r2.invalidate()
    }

    /// Paint, new layers and edits go into the one layer, in the table's colours; settling twice changes nothing.
    @Test func editsSettle() throws {
        var (d, r) = try Self.document(.sRGB) { x, _ in x < 32 ? (200, 0, 0, 255) : (0, 0, 200, 255) }
        var o = IndexedOptions(); o.palette = .exact
        try IndexedColor.convert(&d, o, renderer: r)
        let same = d
        try SpecialModes.settle(&d, renderer: r)
        #expect(d == same)
        var top = DocLayer(.fill(FillContent(.solid(RGB(0.75, 0.1, 0.1)))), name: "New")
        top.opacity = 0.9
        d.layers.append(top)
        try SpecialModes.settle(&d, renderer: r)
        let px = try Self.pixels(d, r)
        #expect(d.layers.count == 1 && d.layers[0].id == same.layers[0].id)
        #expect((0..<px.count).allSatisfy { px.rgba[$0 * 4] == 200 && px.rgba[$0 * 4 + 2] == 0 })
    }

    @Test func colorTable() throws {
        var (d, r) = try Self.document(.sRGB) { x, _ in x < 32 ? (200, 0, 0, 255) : (0, 0, 200, 255) }
        var o = IndexedOptions(); o.palette = .exact
        try IndexedColor.convert(&d, o, renderer: r)
        var t = try #require(d.canvas.colorTable).colors
        t[0] = PaletteColor(10, 220, 30)
        try IndexedColor.setTable(t, in: &d, renderer: r)
        let px = try Self.pixels(d, r)
        #expect(Array(px.rgba[0..<3]) == [10, 220, 30] && Array(px.rgba[(40 * 4)..<(40 * 4 + 3)]) == [0, 0, 200])
        let act = ColorTable(t).act
        #expect(act.count == 772 && ColorTable(act: act)?.colors == t)
        for p in ColorTable.Preset.allCases { #expect(p.colors.count == (p == .windows ? WebPalette.windows.count : 256), "\(p.label): \(p.colors.count)") }
    }

    @Test(arguments: [false, true]) func indexedPSD(_ clear: Bool) throws {
        var (d, r) = try Self.document(.sRGB, clear: clear) { x, y in clear && x < 10 ? (0, 0, 0, 0) : Self.photo(x, y) }
        var o = IndexedOptions(); o.colors = 256
        try IndexedColor.convert(&d, o, renderer: r)
        DocumentChannels.add(DocumentSelection.rect(CGRect(x: 0, y: 0, width: 20, height: 48), canvas: d.size), name: "Cut", in: &d)
        #expect(d.canvas.colorTable?.transparent == clear && (d.canvas.colorTable?.colors.count ?? 0) <= (clear ? 255 : 256))
        let (data, back, r2) = try Self.psd(d, r)
        #expect(Array(data[24..<30]) == [0, 2, 0, 0, 3, 0], "mode 2, 768 bytes")
        #expect(back.canvas.colorTable == d.canvas.colorTable && back.savedSelections.map(\.name) == ["Cut"])
        #expect(try Self.pixels(back, r2, clear: true).rgba == Self.pixels(d, r, clear: true).rgba)
        // another reader sees the same colours
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil)), cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(cg.width == 64 && cg.height == 48)
    }

    // MARK: Bitmap

    static func ink(_ d: PhotonDocument, _ r: DocumentRenderer, _ x: Range<Int>) throws -> Double {
        let px = try pixels(d, r)
        var n = 0
        for y in 0..<px.height { for u in x where px.rgba[(y * px.width + u) * 4] == 0 { n += 1 } }
        return Double(n) / Double(px.height * x.count)
    }

    @Test func thresholdIsAtHalf() throws {
        var (d, r) = try Self.ramp()
        try BitmapMode.convert(&d, BitmapOptions(method: .threshold), renderer: r)
        let px = try Self.pixels(d, r)
        #expect(d.canvas.modeLabel == "Bitmap" && (0..<256).allSatisfy { px.rgba[$0 * 4] == ($0 < 128 ? 0 : 255) })
        var (rgb, r2) = try Self.document(.sRGB, at: Self.photo)
        #expect(throws: SpecialModeError.self) { try BitmapMode.convert(&rgb, renderer: r2) }
        r2.invalidate()
    }

    /// Each screen puts as much ink on the paper as the grey asks for.
    @Test(arguments: [BitmapOptions.Method.pattern, .diffusion] + BitmapOptions.Shape.allCases.map { .halftone(frequency: 9, angle: 45, shape: $0) })
    func screensKeepTheTone(_ m: BitmapOptions.Method) throws {
        for v in [UInt8(26), 64, 128, 191, 230] {
            var (d, r) = try Self.document(.grayGamma22, 160, 160) { _, _ in (v, v, v, 255) }
            try BitmapMode.convert(&d, BitmapOptions(method: m), renderer: r)
            let k = try Self.ink(d, r, 0..<160)
            #expect(abs(k - (1 - Double(v) / 255)) < 0.02, "\(m) \(v): \(k)")
        }
        for (v, all) in [(UInt8(0), 1.0), (255, 0)] {
            var (d, r) = try Self.document(.grayGamma22, 40, 40) { _, _ in (v, v, v, 255) }
            try BitmapMode.convert(&d, BitmapOptions(method: m), renderer: r)
            #expect(try Self.ink(d, r, 0..<40) == all)
        }
    }

    @Test func outputAndSizeRatio() throws {
        var (d, r) = try Self.document(.grayGamma22, 40, 30) { _, _ in (128, 128, 128, 255) }
        try BitmapMode.convert(&d, BitmapOptions(output: 288, method: .diffusion), renderer: r)
        #expect(d.canvas.width == 160 && d.canvas.height == 120 && d.canvas.ppi == 288 && d.layers.count == 1)
        try BitmapMode.toGray(&d, ratio: 4, renderer: r)
        #expect(d.canvas.modeLabel == "Gray/8" && d.canvas.width == 40 && d.canvas.height == 30 && d.canvas.ppi == 72)
        let px = try Self.pixels(d, r), mean = (0..<px.count).reduce(0.0) { $0 + Double(px.rgba[$1 * 4]) } / Double(px.count)
        #expect(abs(mean - 128) < 3, "\(mean)")
    }

    @Test(arguments: [40, 64, 61]) func bitmapPSD(_ w: Int) throws {
        var (d, r) = try Self.document(.grayGamma22, w, 33) { x, y in let v = UInt8((x * 7 + y * 5) % 256); return (v, v, v, 255) }
        try BitmapMode.convert(&d, renderer: r)
        let (data, back, r2) = try Self.psd(d, r)
        #expect(Array(data[22..<26]) == [0, 1, 0, 0], "1 bit, mode 0")
        #expect(try back.canvas.isBitmap && (try Self.pixels(back, r2).rgba) == (try Self.pixels(d, r).rgba))
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(src, 0, nil)?.width == w)
    }

    /// Every grey comes back as it went, through both ways a bitmap is read: drawn as a layer, and stored again.
    @Test(arguments: [DocColorSpace.grayGamma22, .grayGamma18]) func greysStay(_ space: DocColorSpace) throws {
        let (d, r) = try Self.document(space, 256, 4) { x, _ in (UInt8(x), UInt8(x), UInt8(x), 255) }
        var flat = d
        try DocumentLayerOps.flatten(in: &flat, renderer: r)
        #expect(try ChannelDocuments.greys(flat, r)[0].prefix(256).elementsEqual((0...255).map { UInt8($0) }))
        // the numbers of the light are the profile's own, down to black
        let cg = try #require(r.package.bitmap({ if case .paint(let p) = d.layers[0].content { return p.bitmapAssetID ?? "" }; return "" }())), g = try #require(space.gray)
        let light = DocumentPixels.light(cg)
        var px = [Float](repeating: 0, count: 256 * 4 * 4)
        DocumentRenderer.context.render(light, toBitmap: &px, rowBytes: 256 * 16, bounds: light.extent, format: .RGBAf, colorSpace: nil)
        for v in [1, 3, 10, 20, 23, 40, 128, 254] { #expect(abs(Double(px[v * 4]) - pow(Double(v) / 255, g.gamma)) < 2e-4, "\(v)") }
    }

    // MARK: Multichannel

    @Test(arguments: [DocColorSpace.sRGB, .grayGamma22, .workingCMYK, .lab]) func thereAndBack(_ space: DocColorSpace) throws {
        var (d, r) = space.hasPlanes ? try Self.document(.sRGB, at: Self.photo) : try Self.document(space) { x, y in space.isGray ? (UInt8(20 + x * 3), UInt8(20 + x * 3), UInt8(20 + x * 3), 255) : Self.photo(x, y) }
        if space.hasPlanes { try DocumentMode.setMode(&d, to: space, renderer: r) }
        let before = try ChannelDocuments.greys(d, r)
        try Multichannel.convert(&d, renderer: r)
        #expect(d.canvas.modeLabel == "Multichannel/8" && d.layers.count == 1)
        let names = space.isGray ? ["Black"] : space.isLab ? ["Alpha 1", "Alpha 2", "Alpha 3"] : ["Cyan", "Magenta", "Yellow"] + (space.isCMYK ? ["Black"] : [])
        #expect(d.savedSelections.map(\.name) == names && d.spots.count == (space.isLab ? 0 : names.count))
        for (i, s) in d.savedSelections.enumerated() { #expect(DocumentChannels.values(s, in: d, package: r.package).pixels == before[i], "\(s.name)") }
        // what's painted on the paper goes
        d.layers.append(DocLayer(.fill(FillContent(.solid(.black))), name: "New"))
        try SpecialModes.settle(&d, renderer: r)
        #expect(d.layers.count == 1 && d.layers[0].name == Multichannel.paperName)

        let (data, back, r2) = try Self.psd(d, r)
        #expect(Array(data[24..<26]) == [0, 7] && back.canvas.isMultichannel && back.savedSelections.map(\.name) == names && back.spots.count == d.spots.count)
        for (i, s) in back.savedSelections.enumerated() { #expect(DocumentChannels.values(s, in: back, package: r2.package).pixels == before[i], "\(s.name) in the PSD") }

        try DocumentMode.setMode(&d, to: space, renderer: r)
        #expect(d.canvas.colorSpace == space && d.canvas.special == nil && d.savedSelections.isEmpty)
        #expect(try ChannelDocuments.greys(d, r) == before)
    }

    /// RGB's Cyan, Magenta and Yellow plates printed on paper: a picture leaves with them on it.
    @Test func looksPrinted() throws {
        var (d, r) = try Self.document(.sRGB) { x, _ in x < 32 ? (0, 255, 255, 255) : (255, 255, 255, 255) }
        try Multichannel.convert(&d, renderer: r)
        let cyan = Self.look(d, r, 5), paper = Self.look(d, r, 50)
        #expect(cyan[0] < 100 && cyan[2] > 150 && paper.allSatisfy { $0 > 254 }, "\(cyan) \(paper)")
    }

    @Test func whatEachModeOffers() {
        var c = DocCanvas(width: 10, height: 10)
        func offered(_ c: DocCanvas) -> [SpecialMode.Kind] { SpecialMode.Kind.allCases.filter { SpecialModes.available($0, for: c) } }
        #expect(offered(c) == [.indexed, .multichannel])
        c.bitDepth = 16
        #expect(offered(c) == [.multichannel])
        c.bitDepth = 8; c.colorSpace = .grayGamma22
        #expect(offered(c) == [.bitmap, .duotone, .indexed, .multichannel])
        c.special = .duotone(Duotone([DuotoneInk("Black", .black)]))
        #expect(offered(c) == [.bitmap, .duotone, .multichannel])
        c.special = .bitmap
        #expect(offered(c).isEmpty)
        c.special = nil; c.colorSpace = .workingCMYK
        #expect(offered(c) == [.multichannel])
        c.special = .bitmap
        #expect(throws: SpecialModeError.self) {
            var d = PhotonDocument(canvas: c)
            try DocumentMode.setBitDepth(&d, to: 16, package: DocumentPackage(directory: FileManager.default.temporaryDirectory))
        }
    }
}
