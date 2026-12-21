import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Moving selected pixels (Move tool / Free Transform with a selection).
struct DocumentPixelMoveTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Move.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    /// A 100×60 document: a pixel layer with a red 20×20 square at (10, 10) on transparency.
    func sample(background: Bool = false) throws -> (PhotonDocument, UUID) {
        let asset = try package.addAsset(image: TestImages.cgImage(100, 60) { x, y in
            (10..<30).contains(x) && (10..<30).contains(y) ? (255, 0, 0) : background ? (0, 0, 255) : (0, 0, 0)
        }.copyMaskingTransparency(keep: background), format: .legacy)
        let canvas = DocCanvas(width: 100, height: 60)
        var l = DocumentLayerOps.bitmapLayer(asset: asset, name: "Pixels", canvas: canvas)
        l.isBackground = background
        return (PhotonDocument(canvas: canvas, layers: [l]), l.id)
    }

    /// 8-bit (r, g, b, a) of the composite at (x, y).
    func px(_ d: PhotonDocument, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let cg = renderer.cgImage(renderer.render(d, scale: 1), colorSpace: .sRGB)!
        let data = cg.dataProvider!.data! as Data
        let i = y * cg.bytesPerRow + x * 4
        let a = Int(data[i + 3])
        func un(_ v: UInt8) -> Int { a == 0 ? 0 : min(255, Int((Double(v) * 255 / Double(a)).rounded())) }
        return (un(data[i]), un(data[i + 1]), un(data[i + 2]), a)
    }

    let square = DocumentSelection.rect(CGRect(x: 10, y: 10, width: 20, height: 20), canvas: CGSize(width: 100, height: 60))

    @Test func targets() {
        var paint = DocLayer(.paint(PaintContent(width: 10, height: 10, transform: LayerTransform(x: 5, y: 5))))
        #expect(DocumentPixelMove.target(paint) == .pixels)
        paint.locks.position = true
        if case .refused = DocumentPixelMove.target(paint) {} else { Issue.record("locked position refuses") }
        var bg = DocLayer(.fill(FillContent(.solid(.white))))
        bg.isBackground = true
        #expect(DocumentPixelMove.target(bg) == .newLayerAbove)
        let img = DocLayer(.image(ImageContent(assetID: "x", pixelWidth: 4, pixelHeight: 4, transform: LayerTransform(x: 2, y: 2))))
        if case .refused(let why) = DocumentPixelMove.target(img) { #expect(why.contains("smart object")) } else { Issue.record("smart object") }
        #expect(DocumentPixelMove.target(DocLayer(.adjustment(Adjustment.Kind.levels.defaultAdjustment))) == .wholeLayer)
    }

    @Test func cutMoveAndDrop() throws {
        var (d, id) = try sample()
        let lift = try DocumentPixelMove.lift(id, selection: square, rest: .cut, in: d, renderer: renderer, package: package)
        #expect(lift.pieceRect == CGRect(x: 10, y: 10, width: 20, height: 20))
        let fid = try #require(DocumentPixelMove.place(lift, target: id, offset: CGPoint(x: 50, y: 20), in: &d, package: package))
        #expect(d.layers.count == 2)
        // floating: the hole is transparent, the piece sits 50, 20 further
        #expect(px(d, 15, 15).3 == 0)
        #expect(px(d, 65, 35) == (255, 0, 0, 255))
        try DocumentPixelMove.drop(fid, onto: id, in: &d, renderer: renderer, package: package)
        #expect(d.layers.count == 1 && d.layers[0].id == id)
        #expect(px(d, 15, 15).3 == 0)
        #expect(px(d, 65, 35) == (255, 0, 0, 255))
        #expect(px(d, 85, 55).3 == 0 && px(d, 55, 35).3 == 0)
    }

    @Test func duplicateKeepsTheOriginal() throws {
        var (d, id) = try sample()
        let lift = try DocumentPixelMove.lift(id, selection: square, rest: .keep, in: d, renderer: renderer, package: package)
        let fid = try #require(DocumentPixelMove.place(lift, target: id, offset: CGPoint(x: 40, y: 0), in: &d, package: package))
        try DocumentPixelMove.drop(fid, onto: id, in: &d, renderer: renderer, package: package)
        #expect(px(d, 15, 15) == (255, 0, 0, 255))
        #expect(px(d, 55, 15) == (255, 0, 0, 255))
    }

    @Test func theBackgroundGetsTheBackgroundColour() throws {
        var (d, id) = try sample(background: true)
        let lift = try DocumentPixelMove.lift(id, selection: square, rest: .cutTo(RGB(0, 1, 0)), in: d, renderer: renderer, package: package)
        let fid = try #require(DocumentPixelMove.place(lift, target: id, offset: CGPoint(x: 30, y: 0), in: &d, package: package))
        try DocumentPixelMove.drop(fid, onto: id, in: &d, renderer: renderer, package: package)
        #expect(px(d, 12, 15) == (0, 255, 0, 255))      // the hole, in the background colour
        #expect(px(d, 45, 15) == (255, 0, 0, 255))      // moved
        #expect(px(d, 80, 50) == (0, 0, 255, 255))      // untouched
        #expect(d.layers[0].isBackground)
    }

    @Test func movedPastTheEdgeIsKept() throws {
        var (d, id) = try sample()
        var lift = try DocumentPixelMove.lift(id, selection: square, rest: .cut, in: d, renderer: renderer, package: package)
        let fid = try #require(DocumentPixelMove.place(lift, target: id, offset: CGPoint(x: -25, y: 0), in: &d, package: package))
        try DocumentPixelMove.drop(fid, onto: id, in: &d, renderer: renderer, package: package)
        // the layer now reaches past the canvas' left edge
        let b = try #require(DocumentRenderer.bounds(of: d.layers[0], in: d))
        #expect(b.minX <= -15)
        // and brought back, nothing was lost
        let back = DocumentSelection.rect(CGRect(x: 0, y: 10, width: 5, height: 20), canvas: d.size)
        lift = try DocumentPixelMove.lift(id, selection: back, rest: .cut, in: d, renderer: renderer, package: package)
        #expect(lift.restFrame.minX <= -15)
    }

    @Test func linkedMasksStayPutWhenTheFrameChanges() throws {
        var (d, id) = try sample()
        // a layer moved 10 px right with a linked mask hiding its left half (in content space)
        d.update(id) { l in
            l.content.transform?.x += 10
            l.mask = LayerMask(DocumentSelection.inverse(DocumentSelection.rect(CGRect(x: 0, y: 0, width: 50, height: 60),
                                                                                canvas: CGSize(width: 100, height: 60))), linked: true)
        }
        let before = px(d, 25, 15)
        let lift = try DocumentPixelMove.lift(id, selection: DocumentSelection.rect(CGRect(x: 70, y: 40, width: 5, height: 5), canvas: d.size),
                                              rest: .cut, in: d, renderer: renderer, package: package)
        let fid = try #require(DocumentPixelMove.place(lift, target: id, offset: .zero, in: &d, package: package))
        try DocumentPixelMove.drop(fid, onto: id, in: &d, renderer: renderer, package: package)
        #expect(px(d, 25, 15).3 == before.3)
    }

    @Test func selectionsFollow() throws {
        let canvas = CGSize(width: 100, height: 60)
        let moved = try DocumentPixelMove.translatedSelection(square, dx: 5, dy: 7, canvas: canvas, package: package)
        #expect(DocumentSelection.bounds(moved, canvas: canvas, rasters: nil) == CGRect(x: 15, y: 17, width: 20, height: 20))
        // scaled 2× about its centre (20, 20)
        let H = Matrix3.translate(20, 20) * Matrix3.scale(2, 2) * Matrix3.translate(-20, -20)
        let scaled = try DocumentPixelMove.transformedSelection(square, by: H, canvas: canvas, package: package)
        #expect(DocumentSelection.bounds(scaled, canvas: canvas, rasters: nil) == CGRect(x: 0, y: 0, width: 40, height: 40))
        // a frozen raster goes through the same map
        let grey = DocumentSelection.image(square, width: 100, height: 60, rasters: nil)
        let frozen = try DocumentSelection.frozenSelection(grey, into: package)
        let shifted = try DocumentPixelMove.translatedSelection(frozen, dx: 30, dy: 0, canvas: canvas, package: package)
        let b = try #require(DocumentSelection.bounds(shifted, canvas: canvas, rasters: DocumentSelection.rasters(package)))
        #expect(abs(b.minX - 40) <= 1 && abs(b.width - 20) <= 1, "\(b)")
    }
}

private extension CGImage {
    /// The image with black made transparent (`keep`: unchanged).
    func copyMaskingTransparency(keep: Bool) -> CGImage {
        if keep { return self }
        let w = width, h = height
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(ctx.bytesPerRow * h / 4) where p[i * 4] == 0 && p[i * 4 + 1] == 0 && p[i * 4 + 2] == 0 { p[i * 4 + 3] = 0 }
        return ctx.makeImage()!
    }
}
