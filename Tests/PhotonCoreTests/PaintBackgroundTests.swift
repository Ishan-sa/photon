import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// A new document's Background is a plain colour that filling and painting turn into pixels.
@Suite struct PaintBackgroundTests {
    private func document(_ space: DocColorSpace, _ depth: Int, _ color: RGB) throws -> (PhotonDocument, DocumentRenderer, UUID) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bg-\(UUID().uuidString).photon")
        let pkg = DocumentPackage(directory: url)
        var d = PhotonDocument(canvas: DocCanvas(width: 40, height: 30))
        d.canvas.colorSpace = space; d.canvas.bitDepth = depth
        var bg = DocLayer(.fill(FillContent(.solid(color))), name: "Background")
        DocumentFactory.lockAsBackground(&bg)
        d.layers = [bg]
        return (d, DocumentRenderer(package: pkg), bg.id)
    }

    private func pixel(_ d: PhotonDocument, _ r: DocumentRenderer, _ x: Int, _ y: Int) throws -> [UInt16] {
        let img = try #require(r.cgImage(r.render(d, scale: 1), format: d.canvas.pixelFormat))
        var out = [UInt16](repeating: 0, count: 40 * 30 * 4)
        let ctx = try #require(CGContext(data: &out, width: 40, height: 30, bitsPerComponent: 16, bytesPerRow: 40 * 8, space: img.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: 40, height: 30))
        return Array(out[(y * 40 + x) * 4 ..< (y * 40 + x) * 4 + 4])
    }

    @Test(arguments: [(DocColorSpace.sRGB, 8), (.displayP3, 8), (.displayP3, 16)]) func itsColourStaysTheSame(_ space: DocColorSpace, _ depth: Int) throws {
        var (d, r, id) = try document(space, depth, RGB(0.8, 0.35, 0.1))
        let before = try pixel(d, r, 20, 15)
        DocumentLayerOps.paintableBackground(id, in: &d)
        guard case .paint = try #require(d.layer(id)).content else { Issue.record("not pixels"); return }
        let after = try pixel(d, r, 20, 15)
        #expect(zip(before, after).allSatisfy { abs(Int($0) - Int($1)) <= 257 }, "\(before) \(after)")
        #expect(try pixel(d, r, 0, 0) == after && pixel(d, r, 39, 29) == after)
    }

    @Test func aFillGoesOnIt() throws {
        var (d, r, id) = try document(.sRGB, 8, .white)
        let made = try DocumentSelection.paintFill(DocumentSelection.rect(CGRect(x: 0, y: 0, width: 20, height: 30), canvas: d.size), color: RGB(1, 0, 0), opacity: 1,
                                                   layer: id, in: &d, package: r.package)
        let l = try #require(d.layer(id))
        #expect(made == id && d.layers.count == 1 && l.isBackground && l.name == "Background" && l.mask == nil && l.locks.transparency)
        #expect(try pixel(d, r, 5, 15) == [65535, 0, 0, 65535] && pixel(d, r, 35, 15) == [65535, 65535, 65535, 65535])
    }

    @Test func onlyAPlainUnlockedBackground() throws {
        var (d, _, id) = try document(.sRGB, 8, .white)
        d.update(id) { $0.locks.all = true }
        DocumentLayerOps.paintableBackground(id, in: &d)
        #expect(d.layer(id)?.isPlainBackground == false && d.layer(id)?.isPixelBackground == false)
        d.update(id) { $0.locks.all = false; $0.isBackground = false }
        let was = d
        DocumentLayerOps.paintableBackground(id, in: &d)
        #expect(d == was, "a Color Fill layer stays one")
    }
}
