import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// The PSD written straight into its file is the same file `PSDExport.data` builds in memory.
@Suite struct PSDStreamTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("PSDStream.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func paint(_ w: Int, _ h: Int, at c: CGPoint, _ rgb: (UInt8, UInt8, UInt8)) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(w, h) { x, y in (rgb.0, UInt8((x * 7 + y) % 256), rgb.2) }, format: .legacy)
        return DocLayer(.paint(PaintContent(width: w, height: h, transform: LayerTransform(x: Double(c.x), y: Double(c.y)), bitmapAssetID: id)),
                        name: "P")
    }

    @Test(arguments: [8, 16])
    func streamedFileMatchesTheInMemoryOne(bits: Int) throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 97, height: 61, ppi: 300, colorSpace: .displayP3, bitDepth: bits))
        d.layers = [try paint(40, 30, at: CGPoint(x: 30, y: 20), (255, 0, 0)), try paint(25, 50, at: CGPoint(x: 70, y: 31), (0, 0, 255))]
        d.layers.append(DocumentLayerOps.makeAdjustmentLayer(.curves, in: d))
        let (f, _) = try PSDExport.file(d, renderer: renderer)
        let expected = f.write()
        let url = TestImages.dir().appendingPathComponent("stream-\(bits).psd")
        try? FileManager.default.removeItem(at: url)
        try f.write(to: url)
        #expect(try Data(contentsOf: url) == expected)
        // writing again replaces the file whole, and leaves no temporary file behind
        try f.write(to: url)
        #expect(try Data(contentsOf: url) == expected)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
        // the export itself writes a PSD that reads back with the same layers
        let r = try PSDExport.write(d, renderer: renderer, to: url)
        let bytes = try Data(contentsOf: url)
        let back = try PSDFile.parse(bytes)
        #expect(back.layers.count == f.layers.count)
        #expect(back.depth == bits)
        #expect(r.bytes == bytes.count)
    }

    @Test func emptyDocumentStreamsTheSame() throws {
        let d = PhotonDocument(canvas: DocCanvas(width: 10, height: 10, ppi: 72))
        let (f, _) = try PSDExport.file(d, renderer: renderer)
        let url = TestImages.dir().appendingPathComponent("stream-empty.psd")
        try f.write(to: url)
        #expect(try Data(contentsOf: url) == f.write())
    }
}
