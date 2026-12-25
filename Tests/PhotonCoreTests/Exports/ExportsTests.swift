import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// A small document in a folder of its own.
struct ExportsBench {
    let folder: URL
    let package: DocumentPackage
    var doc: PhotonDocument
    var renderer: DocumentRenderer { DocumentRenderer(package: package) }
    var out: URL { folder.appendingPathComponent("out") }

    init(_ w: Int = 100, _ h: Int = 80, bits: Int = 8, space: DocColorSpace = .sRGB, ppi: Double = 72) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("photon-exports-\(UUID().uuidString)")
        package = DocumentPackage(directory: folder.appendingPathComponent("doc.photon"))
        try package.ensureFolders()
        doc = PhotonDocument(canvas: DocCanvas(width: w, height: h, ppi: ppi, colorSpace: space, bitDepth: bits))
    }
    func clean() { try? FileManager.default.removeItem(at: folder) }

    /// A pixel layer drawn by `f`: r, g, b, a (0…1) at a pixel of the canvas part `r`.
    func pixels(_ name: String, _ r: CGRect, _ f: (Int, Int) -> [Double]) throws -> DocLayer {
        let w = Int(r.width), h = Int(r.height)
        var px = [UInt16](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let c = f(x, y)
            for k in 0..<3 { px[(y * w + x) * 4 + k] = UInt16((c[k] * c[3] * 65535).rounded()) }
            px[(y * w + x) * 4 + 3] = UInt16((c[3] * 65535).rounded())
        } }
        let data = px.withUnsafeBytes { Data($0) }
        let cg = try #require(CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: doc.canvas.colorSpace.cgSpace,
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                                      provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return DocLayer(.paint(PaintContent(width: w, height: h, transform: LayerTransform(x: Double(r.midX), y: Double(r.midY)), bitmapAssetID: try package.addAsset(image: cg, format: doc.canvas.pixelFormat))), name: name)
    }
    func solid(_ name: String, _ r: CGRect, _ c: [Double]) throws -> DocLayer { try pixels(name, r) { _, _ in c.count == 4 ? c : c + [1] } }

    static func image(_ u: URL) throws -> CGImage { try #require(CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }, "\(u.lastPathComponent)") }
    static func properties(_ u: URL) -> [CFString: Any] { CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:] }
    /// 0…255 r, g, b, a from the top left, in sRGB.
    static func rgba(_ cg: CGImage) -> (Int, Int) -> [Int] {
        let (w, _, b) = WebOptimize.rgba(cg, space: CGColorSpace(name: CGColorSpace.sRGB)!)
        return { x, y in (0..<4).map { Int(b[(y * w + x) * 4 + $0]) } }
    }
}

func near(_ a: [Int], _ b: [Int], _ e: Int = 2) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= e } }

/// File ▸ Export ▸ Layers to Files, Artboards to PDF and Paths to Illustrator.
@Suite struct ExportsTests {
    typealias B = ExportsBench

    /// Bottom to top: Red, a half-opaque group with Blue, hidden Green, an adjustment, nothing.
    static func layered(bits: Int = 8) throws -> B {
        var b = try B(bits: bits)
        var g = DocLayer(.group(GroupContent(children: [try b.solid("Blue/sky", CGRect(x: 50, y: 40, width: 40, height: 30), [0, 0, 1])])), name: "Set")
        g.opacity = 0.5
        var green = try b.solid("Green", CGRect(x: 0, y: 0, width: 10, height: 10), [0, 1, 0])
        green.visible = false
        b.doc.layers = [try b.solid("Red", CGRect(x: 10, y: 10, width: 30, height: 20), [1, 0, 0]), g, green, DocLayer(.adjustment(.invert), name: "Invert 1"), try b.solid("Nothing", CGRect(x: 0, y: 0, width: 5, height: 5), [0, 0, 0, 0])]
        return b
    }

    @Test func layersToFiles() throws {
        let b = try Self.layered()
        defer { b.clean() }
        var x = LayersToFiles()
        x.prefix = "card"; x.file = LayerFileOptions(.png24)
        let before = b.doc
        let made = try x.run(b.doc, renderer: b.renderer, to: b.out)
        // from the top; the slash is no folder; the adjustment has no picture
        #expect(made.files.map(\.lastPathComponent) == ["card_0000_Nothing.png", "card_0001_Green.png", "card_0002_Blue-sky.png", "card_0003_Red.png"])
        #expect(made.notes.count == 1 && made.notes[0].contains("Invert 1"))
        #expect(b.doc == before)
        let blue = B.rgba(try B.image(made.files[2])), red = B.rgba(try B.image(made.files[3]))
        #expect(near(blue(60, 50), [0, 0, 255, 128]) && blue(20, 20)[3] == 0 && near(red(20, 20), [255, 0, 0, 255]) && red(60, 50)[3] == 0)

        x.trim = true; x.visibleOnly = true
        let t = try x.run(b.doc, renderer: b.renderer, to: b.folder.appendingPathComponent("trimmed"))
        #expect(t.files.map(\.lastPathComponent) == ["card_0000_Blue-sky.png", "card_0001_Red.png"] && t.notes.contains { $0.contains("Nothing") })
        let sizes = try t.files.map { let i = try B.image($0); return [i.width, i.height] }
        #expect(sizes == [[40, 30], [30, 20]])
    }

    @Test func everyKindOfFile() throws {
        let b = try Self.layered(bits: 16)
        defer { b.clean() }
        for kind in LayerFileOptions.Kind.allCases where kind != .psd && kind != .pdf {
            for icc in [true, false] where icc || kind.holdsProfile {
                var x = LayersToFiles()
                x.visibleOnly = true; x.trim = true
                x.file = LayerFileOptions(kind); x.file.quality = 12; x.file.includeICC = icc
                let made = try x.run(b.doc, renderer: b.renderer, to: b.out.appendingPathComponent("\(kind.rawValue)-\(icc)"))
                let u = try #require(made.files.last), cg = try B.image(u), p = B.properties(u), c = B.rgba(cg)(15, 10)
                #expect(u.pathExtension == kind.fileExtension && cg.width == 30 && cg.height == 20, "\(kind)")
                #expect(near(c, [255, 0, 0, 255], 4), "\(kind) \(icc) \(c)")
                if kind.holdsProfile { let d = try Data(contentsOf: u); #expect((d.range(of: Data("iCCP".utf8)) != nil || d.range(of: Data("acsp".utf8)) != nil) == icc, "\(kind) \(icc)") }
                if kind == .tiff { #expect(p[kCGImagePropertyDepth] as? Int == 16 && (p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFCompression] as? Int == 5) }
            }
        }
        // white where there's nothing, for a kind without transparency or with it off
        for f in [LayerFileOptions(.jpeg), { var o = LayerFileOptions(.png24); o.transparency = false; return o }(), { var o = LayerFileOptions(.png8); o.transparency = false; return o }()] {
            var x = LayersToFiles()
            x.visibleOnly = true; x.file = f; x.file.quality = 12
            let u = try #require(try x.run(b.doc, renderer: b.renderer, to: b.out.appendingPathComponent("white-\(f.kind)")).files.last)
            #expect(near(B.rgba(try B.image(u))(80, 5), [255, 255, 255, 255]), "\(f.kind)")
        }
        var o = LayerFileOptions(.png24)
        o.interlaced = true
        var x = LayersToFiles()
        x.file = o
        let i = try #require(try x.run(b.doc, renderer: b.renderer, to: b.out.appendingPathComponent("interlaced")).files.last)
        #expect(try Data(contentsOf: i)[28] == 1)                                  // IHDR's last byte
    }

    @Test func psdAndPDF() throws {
        let b = try Self.layered()
        defer { b.clean() }
        var x = LayersToFiles()
        x.visibleOnly = true; x.trim = true; x.file = LayerFileOptions(.psd)
        let psd = try x.run(b.doc, renderer: b.renderer, to: b.out).files[1]
        let into = DocumentPackage(directory: b.folder.appendingPathComponent("in.photon"))
        try into.ensureFolders()
        let back = try PSDImport.read(psd, into: into).document
        #expect(psd.lastPathComponent == "0001_Red.psd" && back.canvas.width == 30 && back.canvas.height == 20 && back.allLayers.map(\.name) == ["Red"])
        for jpeg in [true, false] {
            x.file = LayerFileOptions(.pdf); x.file.pdfJPEG = jpeg
            let u = try x.run(b.doc, renderer: b.renderer, to: b.out.appendingPathComponent("\(jpeg)")).files[1]
            let pdf = try #require(CGPDFDocument(u as CFURL)), page = try #require(pdf.page(at: 1))
            #expect(pdf.numberOfPages == 1 && page.getBoxRect(.mediaBox).size == CGSize(width: 30, height: 20))
        }
    }

    // MARK: Artboards

    static func boards() throws -> B {
        var b = try B(300, 200, ppi: 144)
        func board(_ n: String, _ r: CGRect, _ c: [Double]) throws -> DocLayer {
            var l = DocLayer(.group(GroupContent(children: [try b.solid("Fill \(n)", r.insetBy(dx: 10, dy: 10), c)])), name: n)
            l.artboard = Artboard(rect: r)
            return l
        }
        b.doc.layers = [try board("One", CGRect(x: 0, y: 0, width: 100, height: 200), [1, 0, 0]), try board("Two", CGRect(x: 120, y: 0, width: 180, height: 120), [0, 0, 1])]
        return b
    }

    @Test func artboardsToPDF() throws {
        let b = try Self.boards()
        defer { b.clean() }
        var x = ArtboardsToPDF()
        x.quality = 12
        let one = try x.run(b.doc, renderer: b.renderer, to: b.out, name: "Set")
        #expect(one.map(\.lastPathComponent) == ["Set.pdf"])
        func pages(_ u: URL) throws -> [CGSize] { let d = try #require(CGPDFDocument(u as CFURL)); return (1...d.numberOfPages).map { d.page(at: $0)!.getBoxRect(.mediaBox).size } }
        #expect(try pages(one[0]) == [CGSize(width: 50, height: 100), CGSize(width: 90, height: 60)])
        let second = try Self.draw(one[0], page: 2)
        #expect(near(second(40, 30), [0, 0, 255, 255], 6) && near(second(2, 2), [255, 255, 255, 255], 6), "\(second(2, 2))")
        x.reverseOrder = true; x.jpeg = false; x.includeNames = true; x.nameSize = 10
        let named = try x.run(b.doc, renderer: b.renderer, to: b.out, name: "Named")
        #expect(try pages(named[0]) == [CGSize(width: 90, height: 78), CGSize(width: 50, height: 118)])
        #expect(near(try Self.draw(named[0], page: 1)(40, 48), [0, 0, 255, 255]))
        x.multiPage = false; x.includeNames = false
        let each = try x.run(b.doc, ids: [b.doc.layers[1].id], renderer: b.renderer, to: b.out, name: "Set")
        #expect(each.map(\.lastPathComponent) == ["Set-Two.pdf"])
        #expect(try pages(each[0]) == [CGSize(width: 90, height: 60)])
    }

    /// A page at a pixel a point, from the top left.
    static func draw(_ u: URL, page n: Int) throws -> (Int, Int) -> [Int] {
        let p = try #require(CGPDFDocument(u as CFURL)?.page(at: n)), s = p.getBoxRect(.mediaBox).size
        let c = try #require(CGContext(data: nil, width: Int(s.width), height: Int(s.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(.white); c.fill(CGRect(origin: .zero, size: s)); c.drawPDFPage(p)
        return B.rgba(try #require(c.makeImage()))
    }

    // MARK: Paths

    @Test func pathsToIllustrator() throws {
        var b = try B(200, 100, ppi: 144)
        defer { b.clean() }
        b.doc.paths = [NamedPath(name: "Dôme (1)", path: .ellipse(in: CGRect(x: 20, y: 20, width: 60, height: 60))), NamedPath(name: "Box", path: .rectangle(CGRect(x: 120, y: 10, width: 60, height: 40)))]
        b.doc.workPath = VectorPath(subpaths: [.init(nodes: [PathNode(CGPoint(x: 4, y: 90)), PathNode(CGPoint(x: 196, y: 90))], closed: false)])
        #expect(PathsToIllustrator.choices(b.doc).map(\.title) == ["Work Path", "All Paths", "Document Bounds", "Dôme (1)", "Box"])
        func write(_ c: PathsToIllustrator.Choice) throws -> (URL, (Int, Int) -> [Int]) {
            let u = b.folder.appendingPathComponent("\(UUID().uuidString).ai")
            try PathsToIllustrator(c).write(b.doc, to: u)
            return (u, try Self.draw(u, page: 1))
        }
        func dark(_ p: (Int, Int) -> [Int], _ x: Int, _ y: Int) -> Bool { (y - 1...y + 1).contains { r in (x - 1...x + 1).contains { p($0, r)[0] < 160 } } }
        let (all, p) = try write(.all)
        #expect(CGPDFDocument(all as CFURL)?.page(at: 1)?.getBoxRect(.mediaBox) == CGRect(x: 0, y: 0, width: 100, height: 50))
        // the ellipse's sides, the box's edges and the open line, y from the top; nothing in the middle of them
        #expect(dark(p, 10, 25) && dark(p, 40, 25) && dark(p, 25, 10) && dark(p, 60, 15) && dark(p, 75, 5) && dark(p, 50, 45) && !dark(p, 25, 25) && !dark(p, 75, 15))
        let (_, work) = try write(.workPath), (_, box) = try write(.saved(b.doc.paths[1].id)), (_, bounds) = try write(.bounds)
        #expect(dark(work, 50, 45) && !dark(work, 60, 15) && dark(box, 60, 15) && !dark(box, 50, 45) && dark(bounds, 1, 25) && dark(bounds, 98, 25) && !dark(bounds, 50, 25))
        // every object is where the table says, and the names are there
        let bytes = try Data(contentsOf: all), text = String(decoding: bytes, as: UTF8.self)
        #expect(text.hasPrefix("%PDF-1.5"))
        let table = String(decoding: bytes[(try #require(bytes.range(of: Data("\nxref\n".utf8)))).lowerBound...], as: UTF8.self).split(separator: "\n")
        for (i, l) in table.dropFirst(3).prefix(while: { $0.hasSuffix("n ") }).enumerated() {
            let at = try #require(Int(l.prefix(10)))
            #expect(bytes[at...].starts(with: Data("\(i + 1) 0 obj".utf8)), "\(i + 1)")
        }
        #expect(throws: DocExporter.Failure.self) { var e = b.doc; e.workPath = nil; _ = try PathsToIllustrator(.workPath).data(e) }
    }
}

/// File ▸ Export ▸ Zoomify.
@Suite struct ZoomifyTests {
    @Test func levels() {
        func l(_ w: Int, _ h: Int) -> [[Int]] { ZoomifyExport.levels(w, h).map { [$0.w, $0.h] } }
        #expect(l(200, 100) == [[200, 100]] && l(256, 257) == [[128, 129], [256, 257]] && l(1000, 700) == [[250, 175], [500, 350], [1000, 700]])
    }

    /// Put together again, the tiles are the picture; each level is the one above at half its size.
    @Test func tiles() throws {
        var b = try ExportsBench(701, 523)
        defer { b.clean() }
        b.doc.layers = [try b.pixels("Slope", CGRect(x: 0, y: 0, width: 701, height: 523)) { x, y in [Double(x) / 700, Double(y) / 522, 0.4, 1] }]
        var z = ZoomifyExport()
        z.quality = 12
        var seen: [Int] = []
        let made = try z.run(b.doc, renderer: b.renderer, to: b.out, name: "Big one") { n, _ in seen.append(n); return true }
        #expect(made.tiles == 1 + 4 + 9 && seen.last == 14 && made.page.lastPathComponent == "Big one.html" && made.folder.lastPathComponent == "Big one_img")
        let xml = try String(contentsOf: made.folder.appendingPathComponent("ImageProperties.xml"), encoding: .utf8)
        #expect(xml == "<IMAGE_PROPERTIES WIDTH=\"701\" HEIGHT=\"523\" NUMTILES=\"14\" NUMIMAGES=\"1\" VERSION=\"1.8\" TILESIZE=\"256\" />\n")
        for (l, s) in made.levels.enumerated() {
            for r in 0...(Int(s.height) - 1) / 256 { for c in 0...(Int(s.width) - 1) / 256 {
                let t = try ExportsBench.image(made.folder.appendingPathComponent("TileGroup0/\(l)-\(c)-\(r).jpg"))
                #expect(t.width == min(256, Int(s.width) - c * 256) && t.height == min(256, Int(s.height) - r * 256))
                let p = ExportsBench.rgba(t), x = t.width / 2, y = t.height / 2
                let want = [Double(c * 256 + x) / Double(s.width) * 255, Double(r * 256 + y) / Double(s.height) * 255, 102].map { Int($0.rounded()) }
                #expect(near(p(x, y), want, 4), "\(l)-\(c)-\(r) \(p(x, y)) \(want)")
            } }
        }
        let page = try String(contentsOf: made.page, encoding: .utf8)
        #expect(page.contains("Big%20one_img") && page.contains("W = 701, H = 523") && !page.contains("http"))
        // once more over it, and never over something else's folder
        _ = try z.run(b.doc, renderer: b.renderer, to: b.out, name: "Big one")
        let other = b.out.appendingPathComponent("Mine_img")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(throws: DocExporter.Failure.self) { try z.run(b.doc, renderer: b.renderer, to: b.out, name: "Mine") }
        #expect(throws: CancellationError.self) { try z.run(b.doc, renderer: b.renderer, to: b.out, name: "Stopped") { n, _ in n < 3 } }
        let left = try FileManager.default.contentsOfDirectory(atPath: b.out.path)
        #expect(!FileManager.default.fileExists(atPath: b.out.appendingPathComponent("Stopped_img").path) && left.allSatisfy { !$0.hasPrefix(".") })
    }

    /// The 257th tile begins the next group.
    @Test func groups() throws {
        var b = try ExportsBench(256 * 17, 256 * 16)
        defer { b.clean() }
        b.doc.layers = [try b.solid("Dot", CGRect(x: 0, y: 0, width: 4, height: 4), [0, 0, 0])]
        let made = try ZoomifyExport().run(b.doc, renderer: b.renderer, to: b.out, name: "Wide")
        let before = made.tiles - 17 * 16, fm = FileManager.default
        func n(_ g: Int) -> Int { ((try? fm.contentsOfDirectory(atPath: made.folder.appendingPathComponent("TileGroup\(g)").path)) ?? []).count }
        #expect(n(0) == 256 && n(1) == made.tiles - 256 && before == 1 + 2 * 1 + 3 * 2 + 5 * 4 + 9 * 8, "\(made.tiles)")
        let at = 256 - before                                                            // the first of the last level in group 1
        #expect(fm.fileExists(atPath: made.folder.appendingPathComponent("TileGroup1/\(made.levels.count - 1)-\(at % 17)-\(at / 17).jpg").path))
    }
}
