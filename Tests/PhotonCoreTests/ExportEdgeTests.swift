import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// A document exported smaller: every row and column of the file is the picture's, whatever fraction of a pixel its size came to.
@Suite struct ExportEdgeTests {
    /// The file's rows and columns at the edges that aren't one flat colour with the middle, and its size.
    static func edges(_ data: Data) throws -> (w: Int, h: Int, off: Double, opaque: Bool) {
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil)), cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let p = MergePixels(CIImage(cgImage: cg))
        let mid = p.lum((p.h / 2) * p.w + p.w / 2)
        var off = 0.0, opaque = true
        for y in 0..<p.h { for x in 0..<p.w where y < 2 || x < 2 || y > p.h - 3 || x > p.w - 3 {
            off = max(off, Double(abs(p.lum(y * p.w + x) - mid))); if p.px[(y * p.w + x) * 4 + 3] < 0.999 { opaque = false }
        } }
        return (p.w, p.h, off, opaque)
    }

    @Test(arguments: [DocColorSpace.sRGB, .workingGray, .workingCMYK]) func noPaleLine(_ space: DocColorSpace) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("edge-\(UUID().uuidString).photon")
        defer { try? FileManager.default.removeItem(at: dir) }
        let package = DocumentPackage(directory: dir)
        for (w, h) in [(701, 467), (467, 701), (613, 1021)] {
            let doc = PhotonDocument(canvas: DocCanvas(width: w, height: h, ppi: 72, colorSpace: space, bitDepth: 8), layers: [DocLayer(.fill(FillContent(.solid(RGB(0.2, 0.2, 0.2)))), name: "Dark")])
            for (edge, format) in [(100, ExportOptions.Format.jpeg), (150, .jpeg), (333, .jpeg), (150, .png), (333, .tiff), (701, .jpeg)] {
                var o = ExportOptions(); o.format = format; o.resize = .longEdge; o.resizeValue = edge; o.quality = 100
                let r = try DocExporter.encoded(doc, renderer: DocumentRenderer(package: package), options: o)
                let want = o.targetSize(for: doc.size), e = try Self.edges(r.data)
                #expect(e.w == Int(want.width) && e.h == Int(want.height), "\(space) \(w)×\(h) at \(edge) \(format): \(e.w)×\(e.h), not \(want)")
                #expect(e.off < 0.01 && e.opaque, "\(space) \(w)×\(h) at \(edge) \(format): \(e.off) off at the edge")
            }
        }
    }

    @Test func lightToo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("edge-\(UUID().uuidString).photon")
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = PhotonDocument(canvas: DocCanvas(width: 701, height: 467, ppi: 72, colorSpace: .sRGB, bitDepth: 32), layers: [DocLayer(.fill(FillContent(.solid(RGB(0.2, 0.2, 0.2)))), name: "Dark")])
        for format in [ExportOptions.Format.exr, .hdr, .tiff, .jpeg] {
            var o = ExportOptions(); o.format = format; o.resize = .longEdge; o.resizeValue = 150; o.quality = 100
            let e = try Self.edges(try DocExporter.encoded(doc, renderer: DocumentRenderer(package: DocumentPackage(directory: dir)), options: o).data)
            #expect(e.w == 150 && e.h == 100 && e.off < 0.01 && e.opaque, "\(format): \(e)")
        }
    }

    @Test func wholePixels() {
        let c = CIImage(color: .gray)
        for (h, want) in [(66.7, 67.0), (63, 63), (63.2, 63)] {
            #expect(DocumentRenderer.wholePixels(c.cropped(to: CGRect(x: 0, y: 0, width: 100, height: 200)), CGSize(width: 1000, height: h * 10), 0.1).extent == CGRect(x: 0, y: 0, width: 100, height: want))
        }
    }
}
