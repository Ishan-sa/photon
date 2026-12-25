import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// The Large Document Format, and where Photoshop keeps a 16-bit file's layers.
@Suite struct PSBTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("PSB.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func document(bits: Int) throws -> PhotonDocument {
        var d = PhotonDocument(canvas: DocCanvas(width: 120, height: 80, ppi: 300, colorSpace: .displayP3, bitDepth: bits))
        let id = try package.addAsset(image: TestImages.cgImage(50, 40) { x, y in (UInt8(x * 5), UInt8((x * 7 + y) % 256), 90) }, format: .legacy)
        var a = DocLayer(.paint(PaintContent(width: 50, height: 40, transform: LayerTransform(x: 40, y: 30), bitmapAssetID: id)), name: "Näme")
        a.blend = .multiply; a.opacity = 0.6
        a.mask = LayerMask(Mask(base: 1, items: [MaskItem(.subtract, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.4, height: 1))))]))
        d.layers = [DocLayer(.fill(FillContent(.solid(RGB(0.9, 0.5, 0.2)))), name: "Fill"), a, DocumentLayerOps.makeAdjustmentLayer(.curves, in: d)]
        return d
    }

    @Test(arguments: [8, 16])
    func aPSBComesBackAsItsPSDDoes(bits: Int) throws {
        let d = try document(bits: bits)
        var back: [PhotonDocument] = [], pixels: [[UInt8]] = []
        for ext in ["psd", "psb"] {
            let url = TestImages.dir().appendingPathComponent("large-\(bits).\(ext)")
            let r = try PSDExport.write(d, renderer: renderer, to: url)
            let bytes = try Data(contentsOf: url)
            #expect(bytes[5] == (ext == "psb" ? 2 : 1) && r.bytes == bytes.count)
            // macOS's own reader sees the merged image
            let src = try #require(CGImageSourceCreateWithData(bytes as CFData, nil)), cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            #expect(cg.width == 120 && cg.height == 80 && cg.bitsPerComponent == bits)
            #expect(PSDTests.maxDiff(TestImages.srgb8(CIImage(cgImage: cg)).p, PSDTests.bytes(renderer.render(d, scale: 1))) <= 2, "\(ext)")
            let f = try PSDFile.parse(bytes)
            #expect(f.large == (ext == "psb") && f.layers.count == 3 && f.depth == bits)
            let p = DocumentPackage(directory: TestImages.dir().appendingPathComponent("back-\(bits)-\(ext).photon", isDirectory: true))
            try p.ensureFolders()
            let read = try PSDImport.read(url, into: p)
            #expect(read.warnings.allSatisfy { !$0.contains("flattened") }, "\(read.warnings)")
            back.append(read.document)
            pixels.append(PSDTests.bytes(DocumentRenderer(package: p).render(read.document, scale: 1)))
        }
        #expect(back[1].layers.map(\.name) == ["Fill", "Näme", "Curves 1"])
        #expect(back[1].layers[1].blend == .multiply && back[1].layers[1].mask != nil && back[1].canvas.bitDepth == bits)
        #expect(pixels[0] == pixels[1])
        #expect(PSDTests.maxDiff(pixels[1], PSDTests.bytes(renderer.render(d, scale: 1))) <= 3)
    }

    /// macOS's reader on the merged picture of a 16-bit file, which isn't packed: macOS 26 reads a packed one as
    /// black (GitHub, 2026-12-24); macOS 27 reads both. Photon reads both too.
    @Test(arguments: [true, false])
    func macOSReadsA16BitMergedPicture(layers: Bool) throws {
        let d = try document(bits: 16)
        var f = try PSDFile.parse(try PSDExport.data(d, renderer: renderer).0)
        #expect(f.composite.prefix(2) == Data([0, 0]))
        let planes = try #require(try f.decodeComposite16())
        var packed = f, rows = planes.map { _ in PSDChannelBuilder(rows: 80) }
        for (i, p) in planes.enumerated() { for y in 0..<80 { rows[i].append(p[(y * 120)..<((y + 1) * 120)].flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] }) } }
        packed.composite = PSDChannelBuilder.merged(rows, wide: false)
        #expect(packed.composite.prefix(2) == Data([0, 1]))
        #expect(try PSDFile.parse(packed.write()).decodeComposite16() == planes)
        if !layers { f.layers = [] }
        let src = try #require(CGImageSourceCreateWithData(f.write() as CFData, nil)), cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let got = TestImages.srgb8(CIImage(cgImage: cg)).p, want = PSDTests.bytes(renderer.render(d, scale: 1))
        #expect(PSDTests.maxDiff(got, want) <= 2, "layers \(layers): first pixels \(got.prefix(12)) for \(want.prefix(12)); \(cg.bitsPerComponent) bits, \(cg.bitmapInfo)")
    }

    /// Written here byte by byte, as Photoshop lays a 16-bit file out: no layers in the layer info,
    /// all of them in 'Lr16' after the global mask info, and another block after it.
    @Test(arguments: [false, true])
    func photoshops16BitLayersAreRead(large: Bool) throws {
        func long(_ b: inout PSDBytes, _ n: Int) { if large { b.u32(0) }; b.u32(UInt32(n)) }
        var plane = PSDBytes(); plane.u16(0); for _ in 0..<8 { plane.u16(0x8001) }
        var info = PSDBytes()
        info.i16(1)
        info.i32(0); info.i32(0); info.i32(2); info.i32(4)
        info.u16(3)
        for c in 0..<3 { info.i16(c); long(&info, plane.data.count) }
        info.key("8BIM"); info.key("scrn"); info.u8(255); info.u8(0); info.u8(8); info.u8(0)
        var extra = PSDBytes(); extra.u32(0); extra.u32(0); extra.pascal("Deep", pad: 4)
        info.u32(UInt32(extra.data.count)); info.bytes(extra.data)
        for _ in 0..<3 { info.bytes(plane.data) }
        let unpadded = info.data.count
        info.align(4)
        var rest = PSDBytes()
        long(&rest, 0); rest.u32(0)
        rest.key(large ? "8B64" : "8BIM"); rest.key("Lr16"); long(&rest, unpadded); rest.bytes(info.data)
        rest.key("8BIM"); rest.key("Patt"); rest.u32(4); rest.u32(7)
        var b = PSDBytes()
        b.key("8BPS"); b.u16(large ? 2 : 1); b.zeros(6); b.u16(3); b.u32(2); b.u32(4); b.u16(16); b.u16(3); b.u32(0); b.u32(0)
        long(&b, rest.data.count); b.bytes(rest.data)
        b.u16(0); for _ in 0..<24 { b.u16(0) }
        let f = try PSDFile.parse(b.data)
        #expect(f.layers.map(\.name) == ["Deep"] && f.layers.first?.blendKey == "scrn")
        #expect(f.globalBlocks.map(\.key) == ["Patt"])
        #expect(try f.decode16(f.layers[0].channels[1], width: 4, height: 2) == [UInt16](repeating: 0x8001, count: 8))
        #expect(try f.decodeComposite16()?.count == 3)
    }

    @Test func aDocumentTooWideForAPSDGoesInAPSB() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 30_400, height: 3, ppi: 72))
        d.layers = [DocLayer(.fill(FillContent(.solid(RGB(0.2, 0.4, 0.6)))), name: "Wide")]
        let dir = TestImages.dir()
        #expect(PSDExport.needsLarge(d.canvas))
        #expect(throws: PSDError.tooLarge(30_400, 3)) { try PSDExport.write(d, renderer: renderer, to: dir.appendingPathComponent("wide.psd")) }
        let url = dir.appendingPathComponent("wide.PSB")
        try PSDExport.write(d, renderer: renderer, to: url)
        let f = try PSDFile.parse(try Data(contentsOf: url))
        #expect(f.width == 30_400 && f.layers.map(\.name) == ["Wide"])
        #expect(try f.decodeComposite()?[2].last == 153)
    }

    /// Every truncation and a flipped byte anywhere in the first part end in an error or a document, not a crash.
    @Test func brokenOnesDontCrash() throws {
        let good = try PSDExport.data(try document(bits: 16), renderer: renderer, large: true).0
        for n in stride(from: 0, to: good.count, by: max(good.count / 200, 1)) { _ = try? PSDFile.parse(Data(good.prefix(n))) }
        for i in 0..<min(good.count, 3000) {
            var bad = good
            bad[i] ^= 0xFF
            _ = try? PSDFile.parse(bad)
        }
    }
}
