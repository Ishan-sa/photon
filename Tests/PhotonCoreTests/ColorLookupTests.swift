import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Color Lookup: reading `.cube` and `.3dl` files (sound, odd and hostile ones), the interpolation,
/// the document's profile and depth, the document's own copy of the LUT, and PSD files.
struct ColorLookupTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer
    let folder: URL

    init() throws {
        folder = TestImages.dir()
        package = DocumentPackage(directory: folder.appendingPathComponent("Test.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    // MARK: Helpers

    /// A cube of `n` points with `f` at each grid colour (0…1), red fastest.
    static func cubeText(_ n: Int, header: String = "", _ f: (Double, Double, Double) -> (Double, Double, Double)) -> String {
        var s = "TITLE \"Test look\"\n# a comment\n\(header)LUT_3D_SIZE \(n)\n\n"
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let k = Double(n - 1), v = f(Double(r) / k, Double(g) / k, Double(b) / k)
            s += "\(v.0) \(v.1) \(v.2)\n"
        } } }
        return s
    }

    func read(_ s: String, _ f: ColorLUTFormat = .cube, data: ColorLUTOrder = .rgb, table: ColorLUTOrder? = nil) throws -> ColorLUT {
        try ColorLUT.read(Data(s.utf8), format: f, dataOrder: data, tableOrder: table)
    }

    func write(_ s: String, _ name: String) throws -> URL {
        let u = folder.appendingPathComponent(name)
        try Data(s.utf8).write(to: u)
        return u
    }

    func near(_ a: SIMD3<Float>, _ b: (Float, Float, Float), _ tol: Float = 1e-5) -> Bool {
        abs(a.x - b.0) <= tol && abs(a.y - b.1) <= tol && abs(a.z - b.2) <= tol
    }

    /// Document numbers (0…1 floats in the document's profile) of a rendered pixel row 0.
    func numbers(_ d: PhotonDocument, _ r: DocumentRenderer? = nil) -> [SIMD3<Float>] {
        let img = (r ?? renderer).render(d, scale: 1)
        let w = d.canvas.width
        var buf = [Float](repeating: 0, count: w * 4)
        TestImages.ctx.render(img, toBitmap: &buf, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: 1), format: .RGBAf,
                              colorSpace: d.canvas.colorSpace.cgSpace)
        return (0..<w).map { SIMD3(buf[$0 * 4], buf[$0 * 4 + 1], buf[$0 * 4 + 2]) }
    }

    /// A document `colors.count` px wide whose bitmap holds those numbers in its profile, at its depth.
    func document(_ colors: [SIMD3<Float>], space: DocColorSpace = .sRGB, bits: Int = 16) throws -> PhotonDocument {
        let w = colors.count, h = 2
        var canvas = DocCanvas(width: w, height: h, colorSpace: space, bitDepth: bits)
        canvas.ppi = 72
        var im = CAImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w { for c in 0..<3 { im.rgb[(y * w + x) * 3 + c] = colors[x][c] } } }
        let cg = try #require(im.cgImage(format: canvas.pixelFormat))
        let id = try package.addAsset(image: cg, format: canvas.pixelFormat)
        return PhotonDocument(canvas: canvas, layers: [DocLayer(.paint(PaintContent(width: w, height: h, transform: .centred(in: canvas), bitmapAssetID: id)), name: "Pixels")])
    }

    static let ramp: [SIMD3<Float>] = (0..<64).map { i in
        let t = Float(i) / 63
        return SIMD3(t, 1 - t, 0.2 + 0.6 * t * t)
    }

    // MARK: Files

    @Test func readsACubeRedFastest() throws {
        let l = try read(Self.cubeText(3) { r, g, b in (r, g * 0.5, b * b) })
        #expect(l.title == "Test look" && l.sizeLabel == "3³")
        #expect(near(l.apply(SIMD3(1, 0, 0)), (1, 0, 0)))
        #expect(near(l.apply(SIMD3(0, 1, 0)), (0, 0.5, 0)))
        #expect(near(l.apply(SIMD3(0, 0, 0.5)), (0, 0, 0.25)))
    }

    @Test func lineEndingsByteOrderMarkCommasAndExponents() throws {
        let body = Self.cubeText(2) { r, g, b in (1 - r, g, b) }
        for s in [body.replacingOccurrences(of: "\n", with: "\r\n"), body.replacingOccurrences(of: "\n", with: "\r"), "\u{FEFF}" + body] {
            #expect(near(try read(s).apply(SIMD3(1, 0, 1)), (0, 0, 1)))
        }
        let odd = "LUT_1D_SIZE 2\n0.0,+.0,-0e0 # black\n1e0 10e-1 1.\n"
        #expect(near(try read(odd).apply(SIMD3(0.25, 0.5, 1)), (0.25, 0.5, 1)))
    }

    @Test func domainOneDAndShaperPlusCube() throws {
        // a domain of 0…2: input 1 is the middle
        let d = try read(Self.cubeText(3, header: "DOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2\n") { r, g, b in (r, g, b) })
        #expect(near(d.apply(SIMD3(1, 0.5, 0)), (0.5, 0.25, 0)))
        #expect(near(d.apply(SIMD3(-3, 9, 2)), (0, 1, 1)))                 // clamped to the domain
        // Resolve: a 1D stage, then the cube
        var s = "LUT_1D_SIZE 3\nLUT_1D_INPUT_RANGE 0.0 1.0\nLUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE 0.0 1.0\n0 0 0\n0.25 0.25 0.25\n1 1 1\n"
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { s += "\(r) \(g) \(1 - b)\n" } } }
        let both = try read(s)
        #expect(both.sizeLabel == "1D 3 + 2³")
        #expect(near(both.apply(SIMD3(0.5, 1, 0.5)), (0.25, 1, 0.75)))
    }

    /// Tetrahedral: exact on the grid, exact for any linear table, and along the grey diagonal it
    /// only mixes the two diagonal corners (trilinear would pull in the coloured ones).
    @Test func interpolationIsTetrahedral() throws {
        let linear = try read(Self.cubeText(5) { r, g, b in (0.2 * r + 0.3 * g + 0.5 * b, 0.9 * r, 0.1 + 0.8 * b) })
        for c in Self.ramp {
            #expect(near(linear.apply(c), (0.2 * c.x + 0.3 * c.y + 0.5 * c.z, 0.9 * c.x, 0.1 + 0.8 * c.z), 2e-6))
        }
        // black and white corners black and white, every other corner red
        let t = try read(Self.cubeText(2) { r, g, b in r == g && g == b ? (r, g, b) : (1, 0, 0) })
        for v in [Float(0.25), 0.5, 0.8] { #expect(near(t.apply(SIMD3(repeating: v)), (v, v, v))) }
    }

    @Test func readsThreeDLs() throws {
        // Lustre: header, mesh line, 12-bit integers, blue fastest
        func table(_ n: Int, _ top: Int, _ f: (Double, Double, Double) -> (Double, Double, Double)) -> String {
            var s = ""
            for r in 0..<n { for g in 0..<n { for b in 0..<n {
                let k = Double(n - 1), v = f(Double(r) / k, Double(g) / k, Double(b) / k)
                s += [v.0, v.1, v.2].map { "\(Int(($0 * Double(top)).rounded()))" }.joined(separator: " ") + "\n"
            } } }
            return s
        }
        let body = table(3, 4095) { r, g, b in (r, g * 0.5, b) }
        for (name, s) in [("lustre", "3DMESH\nMesh 1 12\n0 512 1023\n" + body + "\n\nLUT8\ngamma 1.0\n"), ("kodak", "# made by hand\n0 512 1023\n" + body),
                          ("bare", body)] {
            let l = try read(s, .threeDL)
            #expect(near(l.apply(SIMD3(1, 0, 0)), (1, 0, 0), 3e-4), "\(name)")
            #expect(near(l.apply(SIMD3(0, 1, 0)), (0, 0.5, 0), 3e-4), "\(name)")
            #expect(near(l.apply(SIMD3(0.5, 0.5, 1)), (0.5, 0.25, 1), 1e-3), "\(name)")
            #expect(l.table3D?.mesh == nil, "\(name)")
        }
        // points that aren't even: 0, 1/4, 1
        let uneven = try read("0 256 1023\n" + body, .threeDL)
        #expect(near(uneven.apply(SIMD3(256.0 / 1023, 0, 0)), (0.5, 0, 0), 1e-3))
        // 10-bit output is found from the values
        let ten = try read("0 512 1023\n" + table(3, 1023) { r, g, b in (r, g, b) }, .threeDL)
        #expect(near(ten.apply(SIMD3(1, 1, 0.5)), (1, 1, 0.5), 1e-3))
        // Table Order the other way: red and blue swap roles
        let swapped = try read("0 512 1023\n" + body, .threeDL, table: .bgr)
        #expect(near(swapped.apply(SIMD3(0, 0, 1)), (1, 0, 0), 3e-4))
        let dataSwapped = try read("0 512 1023\n" + body, .threeDL, data: .bgr)
        #expect(near(dataSwapped.apply(SIMD3(1, 0, 0)), (0, 0, 1), 3e-4))
    }

    /// Damaged and hostile files are refused with a reason, without allocating what they claim.
    @Test func refusesBadFiles() {
        let ok2 = (0..<8).map { _ in "0 0 0" }.joined(separator: "\n")
        let bad: [(String, String, ColorLUTFormat)] = [
            ("empty", "", .cube), ("only comments", "# nothing\n", .cube), ("no size", "0 0 0\n1 1 1\n", .cube),
            ("huge size, tiny file", "LUT_3D_SIZE 256\n0 0 0\n", .cube), ("over the limit", "LUT_3D_SIZE 100000\n0 0 0\n", .cube),
            ("negative size", "LUT_3D_SIZE -2\n\(ok2)\n", .cube), ("fractional size", "LUT_3D_SIZE 2.5\n\(ok2)\n", .cube),
            ("overflowing size", "LUT_3D_SIZE 99999999999999999999999\n\(ok2)\n", .cube),
            ("too few", "LUT_3D_SIZE 2\n0 0 0\n1 1 1\n", .cube), ("too many", "LUT_3D_SIZE 2\n\(ok2)\n0 0 0\n", .cube),
            ("nan", "LUT_1D_SIZE 2\n0 0 0\nnan nan nan\n", .cube), ("inf", "LUT_1D_SIZE 2\n0 0 0\n1e999 1 1\n", .cube),
            ("words", "LUT_1D_SIZE 2\n0 0 0\n1 one 1\n", .cube), ("hex", "LUT_1D_SIZE 2\n0 0 0\n0x1 1 1\n", .cube), ("two columns", "LUT_1D_SIZE 2\n0 0\n1 1\n", .cube),
            ("reversed domain", "LUT_1D_SIZE 2\nDOMAIN_MIN 1 1 1\nDOMAIN_MAX 0 0 0\n0 0 0\n1 1 1\n", .cube),
            ("flat domain", "LUT_1D_SIZE 2\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 0 1 1\n0 0 0\n1 1 1\n", .cube),
            ("binary", "LUT_1D_SIZE 2\n0 0 0\n\0\0\0\0", .cube), ("a keyword in the table", "LUT_1D_SIZE 2\n0 0 0\nTITLE x\n1 1 1\n", .cube),
            ("3dl: not a cube number", "0 512 1023\n0 0 0\n1 1 1\n", .threeDL), ("3dl: falling mesh", "0 900 512 1023\n0 0 0\n", .threeDL),
            ("3dl: negative", "0 1023 1024 1025\n-5 0 0\n", .threeDL), ("3dl: depth", "Mesh 4 99\n0 0 0\n", .threeDL),
        ]
        for (name, s, f) in bad {
            #expect(throws: ColorLUTError.self, "\(name)") { try read(s, f) }
        }
        #expect(throws: ColorLUTError.self) { try ColorLUT.read(folder.appendingPathComponent("x.png")) }
        // every truncation and some byte damage of a good file: an error or a table, never a crash
        let good = Array(Self.cubeText(3, header: "DOMAIN_MAX 1 1 1\n") { r, g, b in (r, g, b) }.utf8)
        for n in stride(from: 0, to: good.count, by: 7) { _ = try? ColorLUT.read(Data(good[0..<n]), format: .cube) }
        var rng = PatternRNG(seed: 7)
        for _ in 0..<400 {
            var g = good
            for _ in 0..<4 { g[Int(rng.next() % UInt64(g.count))] = UInt8(truncatingIfNeeded: rng.next()) }
            _ = try? ColorLUT.read(Data(g), format: .cube)
            _ = try? ColorLUT.read(Data(g), format: .threeDL)
        }
    }

    // MARK: Rendering

    /// The GPU gives what the reference does, in a 16-bit document's own numbers, in every profile.
    @Test(arguments: DocColorSpace.allCases) func rendersInTheDocumentsNumbers(_ space: DocColorSpace) throws {
        let text = Self.cubeText(17) { r, g, b in (pow(r, 1.4), 0.1 + 0.8 * g * (1 - 0.3 * b), b * 0.7 + 0.2 * r) }
        let lut = try read(text)
        var d = try document(Self.ramp, space: space)
        let before = numbers(d)
        d.layers.append(DocLayer(.adjustment(.colorLookup(try ColorLookup.load(write(text, "look.cube"), into: package)))))
        let got = numbers(d)
        // the compositor works in half floats, linear sRGB: a nearly black channel of a colour far
        // outside sRGB (ProPhoto's greens) is the least exact thing it holds
        var worst: Float = 0, worstDark: Float = 0
        for (i, c) in before.enumerated() {
            let g = gap(got[i], lut.apply(SIMD3(min(max(c.x, 0), 1), min(max(c.y, 0), 1), min(max(c.z, 0), 1))))
            if c.min() > 0.08 { worst = max(worst, g) } else { worstDark = max(worstDark, g) }
        }
        #expect(worst < 0.0012 && worstDark < 0.005, "\(space): off by \(worst), near black \(worstDark)")
    }

    /// An identity LUT changes nothing: a fine ramp keeps all its 16-bit steps, and ProPhoto
    /// colours outside sRGB survive.
    @Test func identityKeepsSixteenBitsAndTheWideGamut() throws {
        let fine: [SIMD3<Float>] = (0..<256).map { SIMD3(repeating: 0.5 + Float($0) / 255 * 8 / 255) }      // 8 levels of 8-bit in 256 steps
        let p = try ColorLookup.load(write(Self.cubeText(33) { r, g, b in (r, g, b) }, "id.cube"), into: package)
        var d = try document(fine)
        let before = numbers(d)
        d.layers.append(DocLayer(.adjustment(.colorLookup(p))))
        let got = numbers(d)
        #expect(zip(before, got).allSatisfy { gap($0, $1) < 0.0007 })
        #expect(Set(got.map { Int(($0.x * 65535).rounded()) }).count > 60)                     // 8-bit would leave 9
        var wide = try document([SIMD3(0.05, 0.95, 0.05), SIMD3(0.95, 0.05, 0.02), SIMD3(0.1, 0.1, 0.9)], space: .proPhotoRGB)
        let w0 = numbers(wide)
        wide.layers.append(DocLayer(.adjustment(.colorLookup(p))))
        #expect(zip(w0, numbers(wide)).allSatisfy { gap($0, $1) < 0.002 }, "\(w0) \(numbers(wide))")
    }

    @Test func ditherOnlyInEightBits() throws {
        let p = try ColorLookup.load(write(Self.cubeText(2) { r, g, b in (r, g, b) }, "id2.cube"), into: package)
        let flat = [SIMD3<Float>](repeating: SIMD3(repeating: 0.502), count: 400)
        for (bits, dither, expectNoise) in [(8, true, true), (8, false, false), (16, true, false)] {
            var d = try document(flat, bits: bits)
            var q = p; q.dither = dither
            d.layers.append(DocLayer(.adjustment(.colorLookup(q))))
            let v = numbers(d).map(\.x)
            let spread = v.max()! - v.min()!
            #expect(expectNoise ? spread > 0.002 && spread <= 1.15 / 255 : spread < 0.0005, "\(bits) \(dither): \(spread)")
        }
    }

    @Test func maskOpacityAndTransparency() throws {
        let p = try ColorLookup.load(write(Self.cubeText(2) { r, g, b in (1 - r, 1 - g, 1 - b) }, "neg.cube"), into: package)
        var d = try document([SIMD3(1, 1, 1), SIMD3(0, 0, 0)])
        var l = DocLayer(.adjustment(.colorLookup(p)))
        l.opacity = 0.5
        d.layers.append(l)
        #expect(numbers(d).allSatisfy { abs($0.x - 0.5) < 0.002 })
        d.layers.removeFirst()
        let img = TestImages.pixels(renderer.render(d, scale: 1))
        #expect(img.p.allSatisfy { $0 == 0 })                         // nothing below: still nothing
    }

    // MARK: Documents

    @Test func theLUTTravelsWithTheDocument() throws {
        let file = try write(Self.cubeText(5) { r, g, b in (b, g, r) }, "swap.cube")
        let p = try ColorLookup.load(file, into: package)
        #expect(p.name == "swap.cube")
        #expect(try ColorLookup.load(file, into: package).assetID == p.assetID)        // the same file is kept once
        var d = try document(Self.ramp)
        d.layers.append(DocLayer(.adjustment(.colorLookup(p)), name: "Color Lookup 1"))
        let want = numbers(d)
        try FileManager.default.removeItem(at: file)
        let copy = folder.appendingPathComponent("Copy.photon", isDirectory: true)
        let pkg = try package.saveAs(to: copy, d)
        try FileManager.default.removeItem(at: package.directory)
        let back = try pkg.read()
        #expect(back == d)
        let got = numbers(back, DocumentRenderer(package: pkg))
        #expect(zip(want, got).allSatisfy { gap($0, $1) < 1e-5 })
        #expect(want[0].x != numbers(PhotonDocument(canvas: back.canvas, layers: [back.layers[0]]), DocumentRenderer(package: pkg))[0].x)
    }

    @Test func aDocumentCantPointOutsideItself() throws {
        for id in ["../../secret.cube", "/etc/hosts.cube", ".cube", "x.png", ""] {
            let json = "{\"name\":\"x\",\"assetID\":\"\(id)\"}"
            #expect(try JSONDecoder().decode(ColorLookup.self, from: Data(json.utf8)).assetID == nil, "\(id)")
        }
    }

    @Test func libraryRemembersAndStandsInForAMissingLUT() throws {
        let lib = ColorLUTLibrary(folder: folder.appendingPathComponent("LUTs"))
        let p = try ColorLookup.load(write(Self.cubeText(2) { r, g, b in (b, g, r) }, "a.cube"), into: package)
        lib.remember(p, from: package); lib.remember(p, from: package)
        #expect(lib.entries == [ColorLUTLibrary.Entry(name: "a.cube", file: p.assetID!)])
        try FileManager.default.removeItem(at: package.assetURL(p.assetID!))
        #expect(ColorLookupRender.prepared(p, package: package, library: ColorLUTLibrary(folder: folder.appendingPathComponent("none"))) == nil)
        #expect(ColorLookupRender.prepared(p, package: package, library: lib) != nil)
    }

    // MARK: PSD

    @Test func psdExportRasterizesAndSaysSo() throws {
        var d = try document(Self.ramp)
        d.layers.append(DocLayer(.adjustment(.colorLookup(try ColorLookup.load(write(Self.cubeText(9) { r, g, b in (g, b, r) }, "r.cube"), into: package))), name: "Look"))
        let (data, report) = try PSDExport.data(d, renderer: renderer)
        #expect(report.notes.contains { $0.contains("“Look”") && $0.contains("rasterized") } && report.rasterized == ["Look"])
        #expect(!data.contains("clrL"))
        let target = DocumentPackage(directory: folder.appendingPathComponent("Back.photon", isDirectory: true))
        try target.ensureFolders()
        let back = try PSDImport.read(data: data, into: target).document
        let a = numbers(d), b = numbers(back, DocumentRenderer(package: target))
        #expect(zip(a, b).allSatisfy { gap($0, $1) < 0.002 })
    }

    @Test func readsPhotoshopsBlock() throws {
        let cube = Data(Self.cubeText(2) { r, g, b in (b, g, r) }.utf8)
        func block(_ type: String, _ items: [(String, PSDValue)]) -> Data {
            var b = PSDBytes(); b.u16(1)
            b.data.append(PSDDescriptor("null", [("lookupType", .enumerated(type: "colorLookupType", value: type)), ("Nm  ", .text("Swap")), ("Dthr", .bool(false))] + items).blockData)
            return b.data
        }
        let good = block("3DLUT", [("LUTFormat", .enumerated(type: "LUTFormatType", value: "LUTFormatCUBE")), ("dataOrder", .enumerated(type: "colorLookupOrder", value: "rgbOrder")),
                                   ("tableOrder", .enumerated(type: "colorLookupOrder", value: "bgrOrder")), ("LUT3DFileData", .raw(cube)), ("LUT3DFileName", .text("/x/swap.cube"))])
        guard case .lookup(let p) = PSDColorLookup.read(good, into: package) else { Issue.record("not read"); return }
        #expect(p.name == "swap.cube" && !p.dither)
        let l = try #require(ColorLookupRender.lut(p, package: package))
        #expect(near(l.apply(SIMD3(1, 0, 0)), (0, 0, 1)))
        for bad in [block("abstractProfile", [("profile", .raw(Data([1, 2])))]), block("3DLUT", []), Data([0, 1]), Data()] {
            guard case .unreadable = PSDColorLookup.read(bad, into: package) else { Issue.record("read a bad block"); continue }
        }
    }
}

/// The largest difference in any channel.
func gap(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)) }

private extension Data {
    func contains(_ s: String) -> Bool { range(of: Data(s.utf8)) != nil }
}
