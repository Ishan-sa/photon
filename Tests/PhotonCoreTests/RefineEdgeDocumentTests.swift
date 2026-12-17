import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Select and Mask's inputs and outputs on documents.
struct RefineEdgeDocumentTests {
    let dir = TestImages.dir()
    var package: DocumentPackage { DocumentPackage(directory: dir.appendingPathComponent("SM.photon", isDirectory: true)) }

    /// 200×100 with a red fill layer above a white Background.
    func document() -> (PhotonDocument, UUID) {
        var d = DocumentFactory.blank(width: 200, height: 100, ppi: 72, background: .white, color: .white, colorSpace: .sRGB)
        let fill = DocumentLayerOps.makeFillLayer(.solid(RGB(1, 0, 0)), in: d)
        d.layers.append(fill)
        return (d, fill.id)
    }

    var leftHalf: SelectionMatte {
        var m = SelectionMatte(width: 200, height: 100)
        for y in 0..<100 { for x in 0..<100 { m[x, y] = 1 } }
        return m
    }

    @Test func setMaskMakesTheMatteTheLayersMask() throws {
        var (d, id) = document()
        let p = package
        try RefineEdgeDocument.setMask(leftHalf, layer: id, in: &d, package: p)
        let lm = try #require(d.layer(id)?.mask)
        guard case .raster? = lm.mask.items.first?.shape else { Issue.record("not frozen"); return }
        #expect(lm.feather == 0 && lm.enabled)
        let back = try #require(RefineEdgeDocument.matte(maskOf: id, in: d, renderer: DocumentRenderer(package: p), width: 200, height: 100))
        #expect(back[50, 50] > 0.95 && back[150, 50] < 0.05)

        // on the Background it becomes an ordinary layer first, as Photoshop's masks do
        let bg = try #require(d.layers.first?.id)
        try RefineEdgeDocument.setMask(leftHalf, layer: bg, in: &d, package: p)
        #expect(d.layer(bg)?.isBackground == false && d.layer(bg)?.mask != nil)
    }

    @Test func newLayerWithMaskCopiesTheLayerAndHidesTheOriginal() throws {
        var (d, id) = document()
        let n = d.allLayers.count
        let copy = try #require(try RefineEdgeDocument.newLayerWithMask(leftHalf, layer: id, in: &d, package: package))
        #expect(d.allLayers.count == n + 1)
        #expect(d.layer(id)?.visible == false && d.layer(copy)?.visible == true)
        #expect(d.layer(copy)?.mask != nil && d.layer(copy)?.name.hasSuffix("copy") == true)
        #expect(d.layers.last?.id == copy)
    }

    @Test func newPixelLayerBakesTheMatteOrKeepsItAsAMask() throws {
        var (d, id) = document()
        let p = package
        let r = DocumentRenderer(package: p)
        let src = RefineEdgeDocument.source(layer: id, in: d, renderer: r, maxEdge: 400)
        #expect(src.width == 200 && src.height == 100)
        #expect(src.pixels[0] > 240 && src.pixels[1] < 20)              // the fill's red
        let baked = try RefineEdgeDocument.newPixelLayer(src, matte: leftHalf, asMask: false, name: "Cut", above: id, in: &d, package: p)
        #expect(d.layer(baked)?.mask == nil && d.layer(id)?.visible == false)
        let alone = RGBABitmap(ciImage: r.render(d, layers: [baked], scale: 1).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100)))
        #expect(alone.pixels[(50 * 200 + 50) * 4 + 3] > 245)
        #expect(alone.pixels[(50 * 200 + 150) * 4 + 3] < 10)
        let masked = try RefineEdgeDocument.newPixelLayer(src, matte: leftHalf, asMask: true, name: "Masked", above: baked, in: &d, package: p)
        #expect(d.layer(masked)?.mask != nil)
    }

    @Test func sourceShowsWhatTheLayersMaskHides() throws {
        var (d, id) = document()
        let p = package
        try RefineEdgeDocument.setMask(leftHalf, layer: id, in: &d, package: p)
        let src = RefineEdgeDocument.source(layer: id, in: d, renderer: DocumentRenderer(package: p), maxEdge: 400)
        // the right half is hidden by the mask, but Select and Mask reads it anyway
        let i = (50 * 200 + 150) * 4
        #expect(src.pixels[i] > 240 && src.pixels[i + 1] < 20)
    }
}
