import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Spot channels: inks of their own over the picture, kept in the document and in a PSD.
struct SpotChannelTests {
    static let spaces: [DocColorSpace] = [.sRGB, .grayGamma22, .workingCMYK, .lab]

    static func document(_ space: DocColorSpace, bits: Int = 8, _ fill: RGB = RGB(0.5, 0.5, 0.5)) throws -> (PhotonDocument, DocumentPackage) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spot-\(UUID().uuidString).photon")
        var d = PhotonDocument(canvas: DocCanvas(width: 60, height: 40, colorSpace: space, bitDepth: bits))
        let n = space.hasPlanes ? DocumentPixels.documentNumbers(fill, in: space) : fill
        d.layers = [DocLayer(.fill(FillContent(.solid(n))))]
        return (d, DocumentPackage(directory: url))
    }
    static func pixel(_ i: CIImage, _ x: Int, _ y: Int) -> [Double] {
        var px = [Float](repeating: 0, count: 4)
        DocumentRenderer.context.render(i, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return px.map(Double.init)
    }
    static func all(_ i: CIImage) -> [Float] {
        let e = i.extent
        var px = [Float](repeating: 0, count: Int(e.width) * Int(e.height) * 4)
        px.withUnsafeMutableBytes { DocumentRenderer.context.render(i, toBitmap: $0.baseAddress!, rowBytes: Int(e.width) * 16, bounds: e, format: .RGBAf, colorSpace: nil) }
        return px
    }

    @Test func namesAndOptions() throws {
        var (d, _) = try Self.document(.sRGB)
        let a = SpotChannels.add(in: &d), b = SpotChannels.add(name: "  Gold ", color: InkProfile.generic.color(Ink(0, 0.2, 0.6, 0.1)), solidity: 1, in: &d)
        #expect(d.spots.map(\.name) == ["Spot Color 1", "Gold"] && d.alpha(a)?.shown.opacity == 0 && d.alpha(b)?.shown.color.ink != nil)
        #expect(try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d)) == d)
        // an alpha channel is written as it always was
        let plain = String(decoding: try JSONEncoder().encode(NamedSelection(name: "A", mask: Mask(base: 0))), as: UTF8.self)
        #expect(!plain.contains("options"))
    }

    /// In its own colour, over a Grayscale picture too. 0% Solidity multiplies, 100% covers; where there is no ink nothing changes, and on empty paper it shows.
    @Test(arguments: spaces) func printsOverThePicture(_ space: DocColorSpace) throws {
        var (d, package) = try Self.document(space)
        let r = DocumentRenderer(package: package), base = r.render(d, scale: 1), under = Self.pixel(base, 5, 5)
        let ink = RGB(1, 0.5, 0), light = [ink.r, ink.g, ink.b].map(InkProfile.decode)
        let id = SpotChannels.add(Mask(base: 1), color: ink, in: &d)
        var v = Self.pixel(SpotChannels.proof(d, renderer: r), 5, 5)
        for c in 0..<3 { #expect(abs(v[c] - under[c] * light[c]) < 0.002, "\(space): \(v), \(under)") }
        DocumentChannels.setOptions(id, .spot(ink, solidity: 1), in: &d)
        v = Self.pixel(SpotChannels.proof(d, renderer: r), 5, 5)
        for c in 0..<3 { #expect(abs(v[c] - light[c]) < 0.002, "\(space) solid: \(v)") }
        d.layers = []
        #expect(Self.pixel(SpotChannels.proof(d, renderer: r), 5, 5)[3] == 1, "ink on nothing is ink on paper")
        d.savedSelections[0].mask = Mask(base: 0)
        #expect(Self.pixel(SpotChannels.proof(d, renderer: r), 5, 5)[3] == 0)
        // the picture itself never has it
        d.savedSelections[0].mask = Mask(base: 1)
        #expect(Self.pixel(r.render(d, scale: 1), 5, 5)[3] == 0)
    }

    /// Drawn on as an alpha channel is; black is ink.
    @Test func paintsAndLoads() throws {
        var (d, package) = try Self.document(.sRGB)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let id = SpotChannels.add(in: &d)
        var b = BrushStroke(points: [CurvePoint(0.2, 0.5), CurvePoint(0.8, 0.5)], size: 0.4)
        b.hardness = 1
        try DocumentChannels.paint([.stroke(PaintStroke(stroke: b, color: .black))], on: id, in: &d, package: package)
        let v = DocumentChannels.values(try #require(d.alpha(id)), in: d, package: package)
        #expect(v.pixels[20 * 60 + 30] == 0 && v.pixels[0] == 255)
        let held = try DocumentChannels.selection(.saved(id), in: d, renderer: DocumentRenderer(package: package))
        #expect(DocumentSelection.value(held, at: CGPoint(x: 30, y: 20), canvas: d.size, rasters: DocumentSelection.rasters(package)) > 0.99, "its ink is what it holds")
        try DocumentChannels.invert(id, in: &d, package: package)
        #expect(DocumentChannels.values(try #require(d.alpha(id)), in: d, package: package).pixels[0] == 0)
    }

    /// The panel's state: an ink shows from the start, and comes and goes with its eye.
    @Test func showsUnlessHidden() throws {
        var (d, _) = try Self.document(.workingCMYK)
        var s = ChannelsState(d)
        #expect(s.isDefault && s.view(in: d).isPlain)
        let id = SpotChannels.add(in: &d), alpha = DocumentChannels.new(in: &d)
        #expect(!s.fits(d))
        s.follow(d)
        #expect(s.fits(d) && s.isDefault && s.view(in: d).spots.map(\.id) == [id] && s.view(in: d).overlays.isEmpty)
        #expect(s == ChannelsState(d))
        s.toggleEye(.alpha(id))
        #expect(!s.isDefault && s.view(in: d).isPlain)
        s.toggleEye(.alpha(id)); s.toggleEye(.alpha(alpha))
        #expect(s.view(in: d).spots.count == 1 && s.view(in: d).overlays.count == 1)
        s.select(.alpha(alpha)); s.select(.color(.red))
        #expect(s.view(in: d).spots.isEmpty)
        s.select(.composite)
        #expect(s.isDefault, "the composite brings the ink back")
        s.select(.alpha(id))
        #expect(s.targetsAlpha && s.view(in: d).spots.count == 1 && s.view(in: d).colors == .all, "painted over the picture")
        DocumentChannels.setOptions(id, AlphaOptions(), in: &d)
        s.follow(d)
        #expect(s.spots.isEmpty && !s.isShown(.alpha(id)) || s.alphas == [id])
        d.savedSelections = []
        s.follow(d)
        #expect(s.isDefault)
    }

    /// PSD both ways: name, ink, Solidity and pixels; the colour channels are the picture's alone.
    @Test(arguments: spaces) func psdKeepsIt(_ space: DocColorSpace) throws {
        var (d, package) = try Self.document(space, bits: 16)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let r = DocumentRenderer(package: package), before = try PSDFile.parse(PSDExport.data(d, renderer: r).0).decodeComposite16()
        r.invalidate()                                        // (both drawn from nothing, not one from the cache)
        let inks = [RGB(0.2, 0.4, 0.6), InkProfile.working.color(Ink(0, 0.6, 1, 0)), InkProfile.lab(LabColor(l: 60, a: 70, b: 50))]
        DocumentChannels.new(name: "Mask", in: &d)
        for (i, c) in inks.enumerated() { SpotChannels.add(Mask(base: 0.5), name: "Ink \(i)", color: c, solidity: Double(i) / 2, in: &d) }
        let f = try PSDFile.parse(PSDExport.data(d, renderer: r).0)
        let info = try #require(f.resource(1077))
        #expect([UInt8](info)[4 + 12 + 13] == 2, "kind 2 is a spot channel")
        let after = try f.decodeComposite16(), n = f.colorCount
        #expect(after?.prefix(n).map { $0.prefix(50) } == before?.prefix(n).map { $0.prefix(50) })
        let e = try PSDImport.read(data: PSDExport.data(d, renderer: r).0, into: package).document
        #expect(e.savedSelections.map(\.name) == d.savedSelections.map(\.name) && e.spots.count == 3 && !e.savedSelections[0].shown.isSpot)
        for (a, b) in zip(d.spots, e.spots) {
            #expect(abs(a.shown.opacity - b.shown.opacity) < 0.006 && a.shown.color.ink?.isLab == b.shown.color.ink?.isLab, "\(b.shown)")
            #expect(max(abs(a.shown.color.r - b.shown.color.r), abs(a.shown.color.g - b.shown.color.g), abs(a.shown.color.b - b.shown.color.b)) < 0.002, "\(a.shown.color) \(b.shown.color)")
            let v = DocumentChannels.values(b, in: e, package: package).pixels[100]
            #expect(abs(Int(v) - 128) <= 1, "\(v)")
        }
    }

    /// Merge Spot Channel looks the same, and leaves every number alone where there is no ink.
    @Test(arguments: spaces) func merges(_ space: DocColorSpace) throws {
        let black = space.isCMYK ? InkProfile.generic.color(Ink(0, 0, 0, 1)) : RGB(0.3, 0.5, 0.7)
        var (d, package) = try Self.document(space)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        d.layers = [DocLayer(.fill(FillContent(.solid(space.isLab ? InkProfile.lab(LabDocumentTests.vivid) : black))))]
        let r = DocumentRenderer(package: package), was = Self.all(r.render(d, scale: 1)), inks = r.render(d, scale: 1).carriedInk.map { (Self.all($0.cmy), Self.all($0.k)) }
        var v = SelectionBitmap(width: 60, height: 40, pixels: [UInt8](repeating: 0, count: 2400))
        for y in 0..<40 { for x in 0..<30 { v.pixels[y * 60 + x] = 200 } }
        let id = SpotChannels.add(try DocumentChannels.mask(v, into: package), color: RGB(1, 0.6, 0.1), solidity: 0.5, in: &d)
        DocumentChannels.new(in: &d)
        var proof = Self.all(SpotChannels.proof(d, renderer: r))
        if space.isGray {                                             // the ink's colour goes, its lightness stays
            for i in stride(from: 0, to: proof.count, by: 4) {
                let y = (0..<3).reduce(Float(0)) { $0 + proof[i + $1] * Float(GrayProfile.weights[$1]) }
                for c in 0..<3 { proof[i + c] = y }
            }
        }
        try SpotChannels.merge([id], in: &d, renderer: r)
        #expect(d.layers.count == 1 && d.layers[0].isBackground && d.spots.isEmpty && d.savedSelections.count == 1)
        let out = r.render(d, scale: 1), now = Self.all(out)
        func off(_ a: [Float], _ b: [Float], _ xs: Range<Int>) -> Float { (0..<40).flatMap { y in xs.map { (y * 60 + $0) * 4 } }.map { i in (0..<3).map { abs(a[i + $0] - b[i + $0]) }.max()! }.max()! }
        #expect(off(was, now, 31..<60) < 0.01, "\(space): changed where there is no ink")
        if let inks, let p = out.carriedInk {
            #expect(off(inks.0, Self.all(p.cmy), 31..<60) < 0.003 && off(inks.1, Self.all(p.k), 31..<60) < 0.003, "\(space): its numbers moved")
        }
        // (CMYK mixes ink, not light: `mergesInks`)
        if !space.isCMYK { #expect(off(proof, now, 0..<29) < 0.02, "\(space): \(off(proof, now, 0..<29))") }
        #expect(throws: ChannelError.self) { try SpotChannels.merge([id], in: &d, renderer: r) }
    }

    /// In CMYK a merge works on the ink numbers: what a layer of the same ink in Multiply gives (0% Solidity)
    /// or in Normal (100%), so an ink arrives as the numbers it was mixed with.
    @Test(arguments: [0.0, 1.0]) func mergesInks(_ solidity: Double) throws {
        var (d, package) = try Self.document(.workingCMYK, bits: 16)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let under = InkProfile.generic.color(Ink(0.3, 0.2, 0.1, 0.4)), orange = InkProfile.generic.color(Ink(0, 0.6, 1, 0))
        d.layers = [DocLayer(.fill(FillContent(.solid(under))))]
        var layered = d
        var l = DocLayer(.fill(FillContent(.solid(orange))))
        l.blend = solidity == 0 ? .multiply : .normal; l.opacity = 0.75
        layered.layers.append(l)
        let r = DocumentRenderer(package: package), want = InkDocumentTests.inks(layered, r, 5, 5)
        let id = SpotChannels.add(Mask(base: 0.75), color: orange, solidity: solidity, in: &d)
        try SpotChannels.merge([id], in: &d, renderer: r)
        #expect(InkDocumentTests.near(InkDocumentTests.inks(d, r, 5, 5), want), "\(InkDocumentTests.inks(d, r, 5, 5)) \(want)")
        // on paper, all the way: the ink's own numbers
        d.layers = [DocLayer(.fill(FillContent(.solid(InkProfile.generic.color(Ink(0, 0, 0, 0))))))]
        let full = SpotChannels.add(Mask(base: 1), color: orange, solidity: solidity, in: &d)
        try SpotChannels.merge([full], in: &d, renderer: r)
        #expect(InkDocumentTests.near(InkDocumentTests.inks(d, r, 5, 5), [0, 60, 100, 0, 100], 0.05), "\(InkDocumentTests.inks(d, r, 5, 5))")
    }
}
