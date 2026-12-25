import ColorSync
import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// File ▸ Export ▸ Color Lookup Tables.
@Suite struct ColorLUTExportTests {
    static let curve: Adjustment = { var c = Curves(); c.rgb = [CurvePoint(0, 12), CurvePoint(76, 56), CurvePoint(178, 209), CurvePoint(255, 247)]; return .curves(c) }()
    static let hue: Adjustment = { var h = HueSaturation(); h.master.hue = 25; h.master.saturation = -20; return .hueSaturation(h) }()

    /// Every colour, more or less: 64 × 64 blocks of a slope, blue changing from block to block.
    static func picture(_ b: ExportsBench) throws -> DocLayer {
        try b.pixels("Colours", CGRect(x: 0, y: 0, width: 256, height: 128)) { x, y in [Double(x % 64) / 63, Double(y % 64) / 63, Double(y / 64 * 4 + x / 64) / 7, 1] }
    }

    /// In the document's own numbers: in another profile's, a dark colour's last step can be many.
    static func worst(_ a: CGImage, _ b: CGImage, _ space: DocColorSpace) -> (most: Int, mean: Double) {
        let s = space.cgSpace, p = WebOptimize.rgba(a, space: s).bytes, q = WebOptimize.rgba(b, space: s).bytes
        let d = zip(p, q).map { abs(Int($0) - Int($1)) }
        return (d.max() ?? 0, Double(d.reduce(0, +)) / Double(max(d.count, 1)))
    }

    /// The table loaded back through Color Lookup gives the picture the adjustment layers give.
    @Test(arguments: [DocColorSpace.sRGB, .displayP3, .adobeRGB]) func roundTrip(_ space: DocColorSpace) throws {
        var b = try ExportsBench(256, 128, space: space)
        defer { b.clean() }
        var tint = DocLayer(.adjustment(.invert), name: "Tint")
        tint.opacity = 0.3; tint.blend = .softLight
        let picture = try Self.picture(b)
        b.doc.layers = [picture, DocLayer(.adjustment(Self.curve), name: "Curves"), DocLayer(.group({ var g = GroupContent(children: [DocLayer(.adjustment(Self.hue), name: "Hue")]); g.passThrough = true; return g }()), name: "Look"), tint]
        var x = ColorLUTExport()
        x.description = "A “look”"; x.copyright = "© Someone"
        let made = try x.run(b.doc, renderer: b.renderer, to: b.out, name: "Look")
        #expect(made.files.map(\.lastPathComponent) == ["Look.3dl", "Look.cube", "Look.csp", "Look.icc"] && made.notes.isEmpty, "\(made.notes)")
        let want = try #require(LayerFileOptions.picture(b.doc, renderer: b.renderer, inks: false, transparent: false))
        for (f, most) in [("cube", 3), ("3dl", 4)] {
            var d = b.doc
            var look = try ColorLookup.load(b.out.appendingPathComponent("Look.\(f)"), into: b.package)
            look.dither = false
            d.layers = [picture, DocLayer(.adjustment(.colorLookup(look)), name: "LUT")]
            let got = try #require(LayerFileOptions.picture(d, renderer: b.renderer, inks: false, transparent: false)), e = Self.worst(want, got, space)
            #expect(e.most <= most && e.mean < 0.5, "\(space) \(f): \(e)")
        }
    }

    @Test func whatGoesIn() throws {
        var b = try ExportsBench(64, 64)
        defer { b.clean() }
        let base = try b.solid("Photo", CGRect(x: 0, y: 0, width: 64, height: 64), [0.5, 0.5, 0.5])
        #expect(ColorLUTExport.problem(b.doc) != nil)
        var masked = DocLayer(.adjustment(.invert), name: "Masked"), hidden = DocLayer(.adjustment(.invert), name: "Hidden"), clipped = DocLayer(.adjustment(.invert), name: "Clipped"), onPhoto = DocLayer(.adjustment(.invert), name: "On photo")
        masked.mask = LayerMask(Mask(base: 0.5)); onPhoto.mask = LayerMask(); hidden.visible = false; clipped.clipped = true; onPhoto.clipped = true
        b.doc.layers = [base, onPhoto, masked, hidden, try b.solid("Logo", CGRect(x: 0, y: 0, width: 9, height: 9), [1, 0, 0]), clipped]
        let (d, notes, n, pictures) = ColorLUTExport.pointwise(b.doc)
        #expect(n == 2 && d.allLayers.map(\.name) == ["On photo", "Masked"], "\(d.allLayers.map(\.name))")
        #expect(notes.count == 2 && notes[0].contains("mask") && notes[1].contains("Clipped") && pictures == 1, "\(notes)")
        // inverted twice: nothing changed, in all of the table
        let t = try ColorLUTExport.table(d, size: 5, renderer: b.renderer)
        for i in 0..<125 { for (k, v) in [i % 5, i / 5 % 5, i / 25].enumerated() { #expect(abs(t[i * 3 + k] - Float(v) / 4) < 0.0005) } }
        for m in [DocColorSpace.workingCMYK, .lab] { var c = b.doc; c.canvas.colorSpace = m; #expect(ColorLUTExport.problem(c) != nil) }
        var x = ColorLUTExport()
        x.gridPoints = 1
        #expect(throws: DocExporter.Failure.self) { try x.run(b.doc, renderer: b.renderer, to: b.out, name: "a") }
    }

    /// Red one way, green the other: an order mixed up shows.
    @Test func layoutOfEachFile() throws {
        let n = 3
        var v: [Float] = []
        for b in 0..<n { for g in 0..<n { for r in 0..<n { v += [Float(r) / 2, Float(g) / 4, Float(b) / 8] } } }
        func text(_ f: ColorLUTExport.Format) -> [String] { String(decoding: ColorLUTExport.data(v, size: n, f, title: "T\"x\"", copyright: "me"), as: UTF8.self).components(separatedBy: "\n") }
        let cube = text(.cube)
        #expect(cube[1] == "# me" && cube[2] == "TITLE \"T'x'\"" && cube[3] == "LUT_3D_SIZE 3" && cube[7] == "0.500000 0.000000 0.000000" && cube.count == 6 + 27 + 1)
        let dl = text(.threeDL)
        #expect(dl[3] == "0 512 1023" && dl[4] == "0 0 0" && dl[5] == "0 0 512" && dl[5 + 26 - 1] == "4095 2048 1024", "\(dl[5]) \(dl[30])")
        let csp = text(.csp)
        let sizes = try #require(csp.firstIndex(of: "3 3 3"))
        #expect(csp[0] == "CSPLUTV100" && csp[1] == "3D" && csp[sizes + 2] == "0.500000 0.000000 0.000000")
    }

    /// macOS takes the device link for one, and it does what the table says.
    @Test func deviceLink() throws {
        var b = try ExportsBench(16, 16)
        defer { b.clean() }
        b.doc.layers = [try b.solid("Photo", CGRect(x: 0, y: 0, width: 16, height: 16), [0.5, 0.5, 0.5]), DocLayer(.adjustment(.invert), name: "Invert")]
        var x = ColorLUTExport()
        x.formats = [.icc]; x.gridPoints = 17; x.description = "Naïve"
        let u = try #require(try x.run(b.doc, renderer: b.renderer, to: b.out, name: "Link").files.first), data = try Data(contentsOf: u)
        func u32(_ i: Int) -> Int { data[i..<(i + 4)].reduce(0) { $0 << 8 | Int($1) } }
        #expect(u32(0) == data.count && String(decoding: data[12..<24], as: UTF8.self) == "linkRGB RGB " && String(decoding: data[36..<40], as: UTF8.self) == "acsp")
        // each tag is inside the file, on a multiple of four
        for t in 0..<u32(128) { let o = u32(136 + t * 12), n = u32(140 + t * 12); #expect(o % 4 == 0 && o + n <= data.count && n > 0) }
        var e: Unmanaged<CFError>?
        let p = try #require(ColorSyncProfileCreate(data as CFData, &e)?.takeRetainedValue(), "\(String(describing: e))")
        var warn: Unmanaged<CFError>?
        #expect(ColorSyncProfileVerify(p, &e, &warn), "\(String(describing: e?.takeRetainedValue()))")
        // macOS's own colour engine inverts with it
        let step = [[kColorSyncProfile.takeUnretainedValue(): p, kColorSyncRenderingIntent.takeUnretainedValue(): kColorSyncRenderingIntentUseProfileHeader.takeUnretainedValue(),
                     kColorSyncTransformTag.takeUnretainedValue(): kColorSyncTransformDeviceToDevice.takeUnretainedValue()] as [CFString: Any]]
        let t = try #require(ColorSyncTransformCreate(step as CFArray, nil)?.takeRetainedValue())
        let from: [UInt8] = [255, 0, 0, 128, 128, 128, 10, 200, 60, 0, 0, 0]
        var to = [UInt8](repeating: 9, count: 12)
        #expect(ColorSyncTransformConvert(t, 4, 1, &to, kColorSync8BitInteger, CGImageAlphaInfo.none.rawValue, 12, from, kColorSync8BitInteger, CGImageAlphaInfo.none.rawValue, 12, nil))
        #expect(near(to.map(Int.init), from.map { 255 - Int($0) }), "\(to)")
    }
}
