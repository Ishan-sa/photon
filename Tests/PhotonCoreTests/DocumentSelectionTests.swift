import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

struct DocumentSelectionTests {
    let canvas = CGSize(width: 400, height: 200)

    func tempPackage() throws -> DocumentPackage {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sel-\(UUID().uuidString).photon")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("masks"), withIntermediateDirectories: true)
        return DocumentPackage(directory: dir)
    }

    /// Value of the selection at canvas px `p` (bitmap at canvas size).
    func value(_ m: Mask?, _ p: CGPoint, rasters: ((String) -> CIImage?)? = nil) -> UInt8 {
        let b = DocumentSelection.bitmap(m, width: Int(canvas.width), height: Int(canvas.height), rasters: rasters)
        return b[Int(p.x), Int(p.y)]
    }

    var left: Mask { DocumentSelection.rect(CGRect(x: 20, y: 20, width: 200, height: 160), canvas: canvas) }
    var right: Mask { DocumentSelection.rect(CGRect(x: 150, y: 50, width: 200, height: 100), canvas: canvas) }

    // MARK: Combining

    @Test func addAndSubtractCombineItemByItem() {
        guard case .mask(let sum?) = DocumentSelection.combine(left, right, op: .add) else { Issue.record("add"); return }
        #expect(sum.items.count == 2 && sum.items.allSatisfy { $0.op == .add })
        #expect(value(sum, CGPoint(x: 30, y: 30)) == 255)        // left only
        #expect(value(sum, CGPoint(x: 300, y: 100)) == 255)      // right only
        #expect(value(sum, CGPoint(x: 380, y: 10)) == 0)

        guard case .mask(let diff?) = DocumentSelection.combine(left, right, op: .subtract) else { Issue.record("subtract"); return }
        #expect(diff.items.last?.op == .subtract)
        #expect(value(diff, CGPoint(x: 30, y: 30)) == 255)
        #expect(value(diff, CGPoint(x: 180, y: 100)) == 0)       // in both: taken away
        #expect(value(diff, CGPoint(x: 300, y: 100)) == 0)
    }

    @Test func replaceNothingAndAllShortcuts() {
        #expect(DocumentSelection.combine(left, right, op: .replace) == .mask(right))
        #expect(DocumentSelection.combine(nil, right, op: .add) == .mask(right))
        #expect(DocumentSelection.combine(nil, right, op: .subtract) == .mask(nil))
        #expect(DocumentSelection.combine(nil, right, op: .intersect) == .mask(nil))
        #expect(DocumentSelection.combine(DocumentSelection.all, right, op: .intersect) == .mask(right))
        #expect(DocumentSelection.combine(left, DocumentSelection.all, op: .add) == .mask(DocumentSelection.all))
        #expect(DocumentSelection.combine(left, right, op: .intersect) == .raster)
    }

    @Test func intersectGoesThroughARaster() throws {
        let img = DocumentSelection.combineImage(left, right, op: .intersect, width: 400, height: 200, rasters: nil)
        let pkg = try tempPackage()
        let m = try DocumentSelection.frozenSelection(img, into: pkg)
        #expect(DocumentSelection.rasterIDs(m).count == 1)
        let r = DocumentSelection.rasters(pkg)
        #expect(value(m, CGPoint(x: 180, y: 100), rasters: r) == 255)   // in both
        #expect(value(m, CGPoint(x: 30, y: 30), rasters: r) == 0)
        #expect(value(m, CGPoint(x: 300, y: 100), rasters: r) == 0)
        // and it's on disk, for the package to save
        #expect(FileManager.default.fileExists(atPath: pkg.maskURL(DocumentSelection.rasterIDs(m)[0]).path))
        let b = try #require(DocumentSelection.bounds(m, canvas: canvas, rasters: r))
        #expect(abs(b.minX - 150) <= 1 && abs(b.maxX - 220) <= 1 && abs(b.minY - 50) <= 1 && abs(b.maxY - 150) <= 1)
    }

    @Test func rasterCombineOpsOnPixels() {
        let a = DocumentSelection.image(left, width: 400, height: 200, rasters: nil)
        let b = DocumentSelection.image(right, width: 400, height: 200, rasters: nil)
        func px(_ op: SelectionOp, _ p: CGPoint) -> UInt8 {
            SelectionBitmap(DocumentSelection.combineImages(a, b, op: op), width: 400, height: 200)[Int(p.x), Int(p.y)]
        }
        let both = CGPoint(x: 180, y: 100), onlyA = CGPoint(x: 30, y: 30), onlyB = CGPoint(x: 300, y: 100)
        #expect(px(.add, onlyA) == 255 && px(.add, onlyB) == 255 && px(.add, both) == 255)
        #expect(px(.subtract, onlyA) == 255 && px(.subtract, both) == 0)
        #expect(px(.intersect, both) == 255 && px(.intersect, onlyA) == 0 && px(.intersect, onlyB) == 0)
    }

    @Test func inverseIsTheExactComplement() {
        let feathery = Mask(base: 0, items: [
            MaskItem(.add, .radial(cx: 0.3, cy: 0.5, rx: 0.2, ry: 0.4, feather: 0.8)),
            MaskItem(.subtract, .path(DocumentSelection.normalise(.rectangle(CGRect(x: 100, y: 80, width: 40, height: 40)), canvas: canvas))),
            MaskItem(.add, .path(DocumentSelection.normalise(.ellipse(in: CGRect(x: 250, y: 20, width: 120, height: 160)), canvas: canvas))),
        ])
        let a = DocumentSelection.bitmap(feathery, width: 400, height: 200, rasters: nil)
        let b = DocumentSelection.bitmap(DocumentSelection.inverse(feathery), width: 400, height: 200, rasters: nil)
        let worst = zip(a.pixels, b.pixels).map { abs(Int($0) + Int($1) - 255) }.max() ?? 0
        #expect(worst <= 2)
        #expect(DocumentSelection.inverse(DocumentSelection.inverse(feathery)) == feathery)
    }

    // MARK: Moving and mapping

    @Test func translatedMovesTheShapes() throws {
        let moved = try #require(DocumentSelection.translated(left, dx: 100, dy: 10, canvas: canvas))
        #expect(value(moved, CGPoint(x: 30, y: 40)) == 0)
        #expect(value(moved, CGPoint(x: 310, y: 40)) == 255)
        #expect(DocumentSelection.translated(Mask(base: 0, items: [MaskItem(.add, .raster(id: "x"))]), dx: 1, dy: 0, canvas: canvas) == nil)
    }

    @Test func mappedIntoALayersSpaceLandsOnTheSameCanvasPixels() throws {
        // a layer 200×100 placed at 2× scale, turned 90°
        let space = DocumentMaskSpace(size: CGSize(width: 200, height: 100),
                                      toCanvas: LayerTransform(x: 200, y: 100, scaleX: 2, scaleY: 2, rotation: 90).affine(content: CGSize(width: 200, height: 100)))
        let sel = DocumentSelection.rect(CGRect(x: 150, y: 20, width: 60, height: 40), canvas: canvas)
        let m = try #require(DocumentSelection.mapped(sel, canvas: canvas, to: space))
        guard case .path(let v) = m.items[0].shape else { Issue.record("not a path"); return }
        let back = v.subpaths[0].nodes.map { space.canvasPoint($0.anchor) }
        #expect(abs(back.map(\.x).min()! - 150) < 1e-6 && abs(back.map(\.x).max()! - 210) < 1e-6)
        #expect(abs(back.map(\.y).min()! - 20) < 1e-6 && abs(back.map(\.y).max()! - 60) < 1e-6)
    }

    // MARK: Outlines

    @Test func pathOutlineUsesBooleans() throws {
        guard case .mask(let sum?) = DocumentSelection.combine(left, right, op: .add) else { Issue.record("add"); return }
        let o = try #require(DocumentSelection.outline(sum, canvas: canvas))
        let b = o.boundingBoxOfPath
        #expect(abs(b.minX - 20) < 0.01 && abs(b.maxX - 350) < 0.01 && abs(b.minY - 20) < 0.01 && abs(b.maxY - 180) < 0.01)
        #expect(o.contains(CGPoint(x: 300, y: 100)) && !o.contains(CGPoint(x: 300, y: 30)))
        // select all is the canvas edge; inverse of the left box leaves a hole
        let allBox = try #require(DocumentSelection.outline(DocumentSelection.all, canvas: canvas)?.boundingBoxOfPath)
        #expect(abs(allBox.width - 400) < 1e-6 && abs(allBox.height - 200) < 1e-6 && allBox.minX == 0)
        let inv = try #require(DocumentSelection.outline(DocumentSelection.inverse(left), canvas: canvas))
        #expect(!inv.contains(CGPoint(x: 100, y: 100), using: .evenOdd) && inv.contains(CGPoint(x: 300, y: 100), using: .evenOdd))
    }

    @Test func contoursTraceBlobsAndHoles() {
        var bmp = SelectionBitmap(width: 60, height: 40)
        func fill(_ r: CGRect, _ v: UInt8) {
            for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { bmp.pixels[y * 60 + x] = v } }
        }
        fill(CGRect(x: 5, y: 5, width: 20, height: 30), 255)       // a ring: box with a hole
        fill(CGRect(x: 10, y: 12, width: 8, height: 10), 0)
        fill(CGRect(x: 40, y: 10, width: 15, height: 15), 255)     // and a separate box
        let lines = DocumentSelection.contours(bmp)
        #expect(lines.count == 3)
        let boxes = lines.map { l -> CGRect in
            let xs = l.map(\.x), ys = l.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
        // the 50% line sits on the pixel edges
        #expect(boxes.contains { abs($0.minX - 5) < 0.6 && abs($0.maxX - 25) < 0.6 && abs($0.minY - 5) < 0.6 && abs($0.maxY - 35) < 0.6 })
        #expect(boxes.contains { abs($0.minX - 10) < 0.6 && abs($0.maxX - 18) < 0.6 })
        #expect(boxes.contains { abs($0.minX - 40) < 0.6 && abs($0.maxX - 55) < 0.6 })
        // straight edges simplify to their corners (plus a few)
        #expect(lines.allSatisfy { $0.count <= 12 })
        // a blob touching the edge still closes
        var edge = SelectionBitmap(width: 10, height: 10)
        for i in 0..<100 where i % 10 < 4 { edge.pixels[i] = 255 }
        #expect(DocumentSelection.contours(edge).count == 1)
    }

    @Test func contourPathOfARasterMatchesTheShape() throws {
        let pkg = try tempPackage()
        let img = DocumentSelection.image(DocumentSelection.ellipse(CGRect(x: 100, y: 40, width: 200, height: 120), canvas: canvas), width: 400, height: 200, rasters: nil)
        let m = try DocumentSelection.frozenSelection(img, into: pkg)
        let p = DocumentSelection.contourPath(m, canvas: canvas, maxEdge: 400, rasters: DocumentSelection.rasters(pkg))
        let b = p.boundingBoxOfPath
        #expect(abs(b.minX - 100) < 1 && abs(b.maxX - 300) < 1 && abs(b.minY - 40) < 1 && abs(b.maxY - 160) < 1)
        #expect(p.contains(CGPoint(x: 200, y: 100), using: .evenOdd) && !p.contains(CGPoint(x: 110, y: 50), using: .evenOdd))
    }

    @Test func valueAtAPoint() throws {
        #expect(DocumentSelection.value(left, at: CGPoint(x: 30, y: 30), canvas: canvas, rasters: nil) == 1)
        #expect(DocumentSelection.value(left, at: CGPoint(x: 300, y: 30), canvas: canvas, rasters: nil) == 0)
        let pkg = try tempPackage()
        let img = DocumentSelection.combineImage(left, right, op: .intersect, width: 400, height: 200, rasters: nil)
        let m = try DocumentSelection.frozenSelection(img, into: pkg)
        let r = DocumentSelection.rasters(pkg)
        #expect(DocumentSelection.value(m, at: CGPoint(x: 180, y: 60), canvas: canvas, rasters: r) > 0.99)
        #expect(DocumentSelection.value(m, at: CGPoint(x: 180, y: 160), canvas: canvas, rasters: r) < 0.01)   // y from the top
        #expect(DocumentSelection.value(m, at: CGPoint(x: 30, y: 60), canvas: canvas, rasters: r) < 0.01)
    }

    @Test func emptyAndBounds() {
        #expect(DocumentSelection.isEmpty(nil, canvas: canvas, rasters: nil))
        guard case .mask(let none?) = DocumentSelection.combine(left, left, op: .subtract) else { Issue.record("subtract"); return }
        #expect(DocumentSelection.isEmpty(none, canvas: canvas, rasters: nil))
        #expect(!DocumentSelection.isEmpty(DocumentSelection.all, canvas: canvas, rasters: nil))
        #expect(DocumentSelection.bounds(left, canvas: canvas, rasters: nil) == CGRect(x: 20, y: 20, width: 200, height: 160))
        // clipped to the canvas
        let off = DocumentSelection.rect(CGRect(x: 350, y: -50, width: 200, height: 100), canvas: canvas)
        #expect(DocumentSelection.bounds(off, canvas: canvas, rasters: nil) == CGRect(x: 350, y: 0, width: 50, height: 50))
    }

    @Test func featherAndStrokeBand() {
        let img = DocumentSelection.image(left, width: 400, height: 200, rasters: nil)
        let soft = SelectionBitmap(DocumentSelection.feathered(img, radius: 10), width: 400, height: 200)
        #expect(soft[20, 100] > 60 && soft[20, 100] < 200)               // half way on the edge
        #expect(soft[120, 100] == 255 && soft[380, 100] == 0)
        let band = SelectionBitmap(DocumentSelection.strokeBand(img, width: 10, alignment: .inside), width: 400, height: 200)
        #expect(band[24, 100] == 255 && band[60, 100] == 0 && band[10, 100] == 0)
        let out = SelectionBitmap(DocumentSelection.strokeBand(img, width: 10, alignment: .outside), width: 400, height: 200)
        #expect(out[15, 100] == 255 && out[25, 100] == 0)
    }

    // MARK: Layers

    func imageDoc() -> (PhotonDocument, UUID) {
        let canvasDoc = DocCanvas(width: 400, height: 200)
        let img = DocLayer(.image(ImageContent(assetID: "a.jpg", pixelWidth: 200, pixelHeight: 100,
                                               transform: LayerTransform(x: 200, y: 100, scaleX: 2, scaleY: 2))), name: "Photo")
        return (PhotonDocument(canvas: canvasDoc, layers: [img]), img.id)
    }

    @Test func layerViaCopyMasksTheCopyToTheSelection() throws {
        var (d, id) = imageDoc()
        let pkg = try tempPackage()
        let sel = DocumentSelection.rect(CGRect(x: 100, y: 50, width: 100, height: 50), canvas: canvas)
        let copy = try #require(try DocumentSelection.layerVia(cut: false, layer: id, selection: sel, in: &d, package: pkg))
        #expect(d.layers.map(\.id) == [id, copy])                        // directly above
        let c = try #require(d.layer(copy))
        #expect(c.name == "Layer 1")
        #expect(d.layer(id)?.mask == nil)                                // the original is untouched
        let lm = try #require(c.mask)
        #expect(lm.linked)
        // the mask lives in the layer's own content and lands on the selected canvas pixels
        let onCanvas = DocumentMasks.render(lm, layer: c, canvas: d.canvas, scale: 1, base: nil, package: pkg)
        let b = SelectionBitmap(onCanvas, width: 400, height: 200)
        #expect(b[150, 75] == 255)
        #expect(b[50, 75] == 0 && b[150, 30] == 0 && b[250, 75] == 0)
        guard case .path(let v) = lm.mask.items.first?.shape else { Issue.record("expected a path item"); return }
        let space = DocumentMaskSpace(layer: c, in: d)
        let corners = v.subpaths[0].nodes.map { space.canvasPoint($0.anchor) }
        #expect(abs(corners.map(\.x).min()! - 100) < 1e-6 && abs(corners.map(\.y).max()! - 100) < 1e-6)
    }

    @Test func layerViaCutHidesTheAreaOnTheOriginal() throws {
        var (d, id) = imageDoc()
        let pkg = try tempPackage()
        let sel = DocumentSelection.ellipse(CGRect(x: 120, y: 40, width: 80, height: 80), canvas: canvas)
        let copy = try #require(try DocumentSelection.layerVia(cut: true, layer: id, selection: sel, in: &d, package: pkg))
        let orig = try #require(d.layer(id)), c = try #require(d.layer(copy))
        let om = SelectionBitmap(DocumentMasks.render(try #require(orig.mask), layer: orig, canvas: d.canvas, scale: 1, base: nil, package: pkg), width: 400, height: 200)
        let cm = SelectionBitmap(DocumentMasks.render(try #require(c.mask), layer: c, canvas: d.canvas, scale: 1, base: nil, package: pkg), width: 400, height: 200)
        #expect(om[160, 80] == 0 && om[300, 150] == 255)
        #expect(cm[160, 80] == 255 && cm[300, 150] == 0)
    }

    @Test func layerViaCopyOfARasterSelectionFreezesInTheLayersSpace() throws {
        var (d, id) = imageDoc()
        let pkg = try tempPackage()
        let img = DocumentSelection.combineImage(left, right, op: .intersect, width: 400, height: 200, rasters: nil)
        let sel = try DocumentSelection.frozenSelection(img, into: pkg)
        let copy = try #require(try DocumentSelection.layerVia(cut: false, layer: id, selection: sel, in: &d, package: pkg))
        let c = try #require(d.layer(copy))
        let lm = try #require(c.mask)
        #expect(DocumentSelection.rasterIDs(lm.mask).count == 1)
        #expect(DocumentSelection.rasterIDs(lm.mask) != DocumentSelection.rasterIDs(sel))   // re-rendered in the layer's space
        let b = SelectionBitmap(DocumentMasks.render(lm, layer: c, canvas: d.canvas, scale: 1, base: nil, package: pkg), width: 400, height: 200)
        #expect(b[180, 100] == 255 && b[30, 30] == 0 && b[300, 100] == 0)
    }

    @Test func adjustmentCopyKeepsItsMaskWithinTheSelection() throws {
        let adj = DocLayer(.adjustment(.invert), name: "Invert")
        var d = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [adj])
        d.update(adj.id) { $0.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(DocumentSelection.normalise(.rectangle(CGRect(x: 0, y: 0, width: 200, height: 200)), canvas: canvas)))]), linked: false) }
        let pkg = try tempPackage()
        let copy = try #require(try DocumentSelection.layerVia(cut: false, layer: adj.id, selection: right, in: &d, package: pkg))
        let c = try #require(d.layer(copy))
        let b = SelectionBitmap(DocumentMasks.render(try #require(c.mask), layer: c, canvas: d.canvas, scale: 1, base: nil, package: pkg), width: 400, height: 200)
        #expect(b[180, 100] == 255)        // in the old mask and the selection
        #expect(b[300, 100] == 0)          // selected but outside the old mask
        #expect(b[50, 100] == 0)           // in the old mask but not selected
    }

    @Test func fillOntoMasksAndPaintLayers() throws {
        var (d, id) = imageDoc()
        let pkg = try tempPackage()
        // black at 100% on a mask hides the selection
        try DocumentSelection.fillMask(left, color: .black, opacity: 1, layer: id, in: &d, package: pkg)
        #expect(d.layer(id)?.mask?.mask.items.last?.op == .subtract)
        // a fill onto an image layer goes onto a new paint layer above
        let target = try DocumentSelection.paintFill(right, color: RGB(1, 0, 0), opacity: 0.5, layer: id, in: &d, package: pkg)
        #expect(target != id)
        guard case .paint(let p)? = d.layer(target)?.content else { Issue.record("no paint layer"); return }
        #expect(p.fills.count == 1 && p.fills[0].opacity == 0.5)
        // and again onto that paint layer itself
        _ = try DocumentSelection.paintFill(left, color: .white, opacity: 1, layer: target, in: &d, package: pkg)
        guard case .paint(let p2)? = d.layer(target)?.content else { Issue.record("no paint layer"); return }
        #expect(p2.fills.count == 2 && d.layers.count == 2)
    }

    @Test func maskFromSelectionAndBackground() throws {
        let bg = { () -> DocLayer in
            var l = DocLayer(.image(ImageContent(assetID: "a.jpg", pixelWidth: 400, pixelHeight: 200, transform: .centred(in: DocCanvas(width: 400, height: 200)))), name: "Background")
            l.isBackground = true
            return l
        }()
        var d = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [bg])
        let pkg = try tempPackage()
        #expect(try DocumentSelection.maskFromSelection(left, hide: true, layer: bg.id, in: &d, package: pkg))
        let l = try #require(d.layer(bg.id))
        #expect(!l.isBackground && l.name == "Layer 0")
        let b = SelectionBitmap(DocumentMasks.render(try #require(l.mask), layer: l, canvas: d.canvas, scale: 1, base: nil, package: pkg), width: 400, height: 200)
        #expect(b[100, 100] == 0 && b[300, 100] == 255)
        // a second time: it already has a mask
        #expect(try !DocumentSelection.maskFromSelection(left, hide: false, layer: bg.id, in: &d, package: pkg))
    }
}
