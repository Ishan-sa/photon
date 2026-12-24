import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// CMYK documents in PSD, PSB, TIFF, JPEG and PDF: the inks themselves, both ways.
struct InkFileTests {
    typealias T = InkDocumentTests

    /// Every ink ramp, a layer of each kind, transparency, and black type.
    static func sample(bits: Int) throws -> (PhotonDocument, DocumentPackage) {
        var (d, package) = try T.document(120, 80, bits: bits)
        let ramp = try #require(InkBitmap.make(60, 40, bits: bits, ink: { i, c in
            let x = i % 60, y = i / 60
            return [x * 1111, y * 1638, (59 - x) * 1111, (x + y) * 660][c]
        }, alpha: { $0 % 60 < 50 ? 65535 : 32768 }))
        let id = try package.addAsset(ink: ramp)
        var px = DocLayer(.paint(PaintContent(width: 60, height: 40, transform: LayerTransform(x: 40, y: 30), bitmapAssetID: id)), name: "Ramps")
        px.blendIf = { var b = BlendIf(); b.black.this = BlendIfRange(10, 20, 255, 255); return b }()
        var t = TextRun("Hi"); t.font = "Helvetica-Bold"; t.size = 40; t.color = T.black
        let type = DocLayer(.text(TextContent(runs: [t], transform: LayerTransform(x: 85, y: 55))), name: "Type")
        var solid = T.solid(Ink(0.05, 0.1, 0.15, 0)); solid.name = "Paper"
        var curves = Curves(); curves.black = [CurvePoint(0, 0), CurvePoint(128, 100), CurvePoint(255, 255)]
        var mixer = ChannelMixer(); mixer.inks = [[90, 10, 0, 0, 0], [0, 100, 0, 0, 0], [0, 0, 100, 0, 5], [0, 0, 0, 100, 0]]
        var select = SelectiveColor(); select.cmyk[8] = [0, 0, 0, 10]
        var stroked = type; stroked.id = UUID(); stroked.name = "Shadowed"; stroked.styles = [.dropShadow(StyleShadow())]
        stroked.blending = { var b = stroked.blending; b.black = false; return b }()
        d.layers = [solid, px, DocLayer(.adjustment(.curves(curves)), name: "Curves"), DocLayer(.adjustment(.channelMixer(mixer)), name: "Mixer"),
                    DocLayer(.adjustment(.selectiveColor(select)), name: "Selective"), type, stroked]
        return (d, package)
    }

    /// The largest difference (0…255), each ink weighed by its pixel's opacity.
    static func worst(_ a: [UInt16], _ b: [UInt16]) -> Double {
        guard a.count == b.count else { return 999 }
        var m = 0.0
        for i in a.indices {
            let t = i % 5 == 4 ? 1 : Double(max(a[i - i % 5 + 4], b[i - i % 5 + 4])) / 65535
            m = max(m, abs(Double(a[i]) - Double(b[i])) / 257 * t)
        }
        return m
    }

    @Test(arguments: [(8, false), (16, false), (8, true)]) func psdKeepsTheInks(_ bits: Int, _ large: Bool) throws {
        let (d, package) = try Self.sample(bits: bits)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let r = DocumentRenderer(package: package)
        let (data, report) = try PSDExport.data(d, renderer: r, large: large)
        let f = try PSDFile.parse(data)
        #expect(f.colorMode == 4 && f.channels == 4 && f.depth == bits && f.large == large)
        #expect(f.resource(0x040F).flatMap(DocColorSpace.matching(icc:)) == d.canvas.colorSpace)
        #expect(report.layers == 7 && report.rasterized.isEmpty, "\(report)")
        // the merged image: the composite's own numbers
        let merged = try #require(try f.decodeComposite16()), want = T.all(d, r)
        var off = 0.0
        for i in 0..<(120 * 80) { for c in 0..<4 { off = max(off, abs(Double(65535 - merged[c][i]) - Double(want[i * 5 + c])) / 257) } }
        #expect(off <= 1, "merged image off by \(off) of 255")

        let back = try PSDImport.read(data: data, into: package)
        #expect(back.warnings.isEmpty, "\(back.warnings)")
        let e = back.document
        #expect(e.canvas.colorSpace == d.canvas.colorSpace && e.canvas.bitDepth == bits)
        #expect(e.layers.map(\.name) == d.layers.map(\.name))
        #expect(e.layers[1].blendIf == d.layers[1].blendIf && e.layers[6].blending.black == false)
        for (a, b) in zip(d.layers, e.layers) where a.name != "Paper" { if case .adjustment = a.content { #expect(a.content == b.content, "\(a.name)") } }
        let o = Self.worst(want, T.all(e, r))
        #expect(o <= 2.1, "reopened, off by \(o) of 255")
        // the black type is black ink alone, in its layer and in the merged image
        guard case .text(let t) = e.layers[5].content else { Issue.record("no type"); return }
        #expect(t.runs[0].color.ink == Ink(0, 0, 0, 1), "\(t.runs[0].color)")
        var shown = PhotonDocument(canvas: e.canvas, layers: [e.layers[5]])
        shown.layers[0].styles = []
        guard let v = r.ink(shown).bitmap(bits: 16)?.cmyk(bits: 16, alpha: true) else { Issue.record("no type"); return }
        for i in 0..<(v.count / 5) where v[i * 5 + 4] > 0 { #expect(v[i * 5] == 0 && v[i * 5 + 1] == 0 && v[i * 5 + 2] == 0 && v[i * 5 + 3] == 65535, "\(Array(v[(i * 5)..<(i * 5 + 5)]))"); if v[i * 5 + 3] != 65535 { break } }
    }

    @Test(arguments: [8, 16]) func tiffKeepsTheInks(_ bits: Int) throws {
        let (d, package) = try Self.sample(bits: bits)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let r = DocumentRenderer(package: package)
        for clear in [false, true] {
            var d = d
            if clear { d.layers.removeFirst() }
            var o = ExportOptions(); o.format = .tiff
            let url = package.directory.appendingPathComponent("a\(clear).tif")
            _ = try DocExporter.write(d, renderer: r, options: o, to: url)
            let e = try DocumentFactory.fromPhoto(url, settings: EditSettings(), into: package, opened: true)
            #expect(e.canvas.colorSpace == d.canvas.colorSpace && e.canvas.bitDepth == bits && e.canvas.ppi == d.canvas.ppi)
            #expect(e.layers[0].isBackground == !clear)
            let want = r.ink(d).bitmap(bits: bits)!.cmyk(bits: 16, alpha: true)!, got = T.all(e, r)
            // the compositor's own precision at 16 bits; transparent inks count by their opacity
            let w = Self.worst(want, got)
            #expect(w <= (bits == 16 ? 0.26 : 1.6), "\(clear) off by \(w)")
        }
    }

    @Test func jpegAndPDFAreCMYK() throws {
        let (d, package) = try Self.sample(bits: 8)
        defer { try? FileManager.default.removeItem(at: package.directory) }
        let r = DocumentRenderer(package: package)
        var o = ExportOptions(); o.format = .jpeg; o.quality = 100
        let url = package.directory.appendingPathComponent("a.jpg")
        _ = try DocExporter.write(d, renderer: r, options: o, to: url)
        let e = try DocumentFactory.fromPhoto(url, settings: EditSettings(), into: package, opened: true)
        #expect(e.canvas.colorSpace == d.canvas.colorSpace)
        let a = T.all(d, r), b = T.all(e, r)
        let mean = zip(a, b).map { abs(Double($0) - Double($1)) / 257 }.reduce(0, +) / Double(a.count)
        #expect(mean < 3, "JPEG off by \(mean) of 255 on average")

        // PDF: the picture's bytes, in an ICC space of four channels
        o.format = .pdf
        let pdf = try DocExporter.encoded(d, renderer: r, options: o).data
        let doc = try #require(CGPDFDocument(CGDataProvider(data: pdf as CFData)!)), page = try #require(doc.page(at: 1))
        let ppi = d.canvas.ppi
        #expect(abs(page.getBoxRect(.mediaBox).width - 120 * 72 / ppi) < 0.01)
        let (n, bytes) = try #require(Self.picture(page))
        #expect(n == 4)
        let want = r.ink(d).bitmap(bits: 8)!.cmyk(bits: 8, alpha: false, onWhite: true)!
        #expect(bytes.count == want.count && zip(bytes, want).allSatisfy { abs(Int($0) - (Int($1) + 128) / 257) <= 1 })

        // converted to RGB when that is asked for, and in formats without CMYK
        o.format = .jpeg; o.convertsInk = true
        #expect(DocExporter.render(d, renderer: r, width: 120, options: o)?.colorSpace?.model == .rgb)
        o.format = .png; o.convertsInk = false
        #expect(DocExporter.render(d, renderer: r, width: 120, options: o)?.colorSpace?.model == .rgb)
    }

    /// The page's one image: its ICC profile's channel count and its bytes.
    static func picture(_ page: CGPDFPage) -> (Int, Data)? {
        var res: CGPDFDictionaryRef?, x: CGPDFDictionaryRef?
        guard let d = page.dictionary, CGPDFDictionaryGetDictionary(d, "Resources", &res), let res, CGPDFDictionaryGetDictionary(res, "XObject", &x), let x else { return nil }
        final class Box { var s: CGPDFStreamRef? }
        let box = Box()
        CGPDFDictionaryApplyFunction(x, { _, o, info in
            var s: CGPDFStreamRef?
            if CGPDFObjectGetValue(o, .stream, &s) { Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue().s = s }
        }, Unmanaged.passUnretained(box).toOpaque())
        guard let s = box.s, let sd = CGPDFStreamGetDictionary(s) else { return nil }
        var cs: CGPDFArrayRef?, icc: CGPDFStreamRef?, n: CGPDFInteger = 0, f = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetArray(sd, "ColorSpace", &cs), let cs, CGPDFArrayGetStream(cs, 1, &icc), let icc, let id = CGPDFStreamGetDictionary(icc),
              CGPDFDictionaryGetInteger(id, "N", &n), let data = CGPDFStreamCopyData(s, &f) as Data? else { return nil }
        return (n, data)
    }
}
