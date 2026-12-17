import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Layers-panel mask gestures: link/unlink, moving masks between layers, Apply Layer Mask, masks
/// as selections, clipping rules and group masks.
struct DocumentMaskGestureTests {
    typealias Ops = DocumentLayerOps
    let package: DocumentPackage
    let renderer: DocumentRenderer
    let canvas = DocCanvas(width: 600, height: 400)

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Gestures.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    /// A 200×100 image layer, scaled and turned, centred at (300, 200).
    func imageLayer(rotation: Double = 30, scale: Double = 1.5, rgb: (UInt8, UInt8, UInt8) = (200, 40, 40)) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(200, 100) { _, _ in rgb })
        return DocLayer(.image(ImageContent(assetID: id, pixelWidth: 200, pixelHeight: 100,
                                            transform: LayerTransform(x: 300, y: 200, scaleX: scale, scaleY: scale, rotation: rotation))),
                        name: "Photo")
    }

    func white() -> DocLayer { DocLayer(.fill(FillContent(.solid(.white))), name: "White") }

    /// Red value of a grey CI mask (y-up) at a canvas px (top-left origin).
    func sample(_ img: CIImage, _ p: CGPoint) -> Double {
        var px = [UInt8](repeating: 0, count: 4)
        let ci = CGRect(x: floor(p.x), y: floor(CGFloat(canvas.height) - p.y - 1), width: 1, height: 1)
        MaskRaster.ctx.render(img, toBitmap: &px, rowBytes: 4, bounds: ci, format: .RGBA8, colorSpace: nil)
        return Double(px[0]) / 255
    }

    func maskOnCanvas(_ l: DocLayer) -> CIImage {
        DocumentMasks.render(l.mask!, layer: l, canvas: canvas, scale: 1, base: nil, package: package)
    }

    /// The largest difference (0…1) between two masks over a grid of canvas points.
    func maxDiff(_ a: CIImage, _ b: CIImage, step: Int = 10) -> Double {
        var worst = 0.0
        for y in stride(from: 5, to: canvas.height, by: step) {
            for x in stride(from: 5, to: canvas.width, by: step) {
                let p = CGPoint(x: x, y: y)
                worst = max(worst, abs(sample(a, p) - sample(b, p)))
            }
        }
        return worst
    }

    /// The chain icon, through the shared `DocumentMaskOps`.
    func relink(_ linked: Bool, _ id: UUID, vector: Bool = false, _ doc: inout PhotonDocument) throws {
        var l = doc.layer(id)!
        if vector { try DocumentMaskOps.setVectorMaskLinked(linked, layer: &l, in: doc) }
        else { try DocumentMaskOps.setMaskLinked(linked, layer: &l, in: doc, package: package) }
        doc.update(id) { $0 = l }
    }

    func close(_ a: CGPoint, _ b: CGPoint, _ tol: CGFloat = 1e-6) -> Bool { abs(a.x - b.x) < tol && abs(a.y - b.y) < tol }

    // MARK: Link / unlink

    @Test func unlinkingKeepsAStrokeOnItsCanvasPoint() throws {
        var l = try imageLayer()
        let space = DocumentMaskSpace(layer: l, canvas: canvas)
        let p = CGPoint(x: 320, y: 180)
        let dot = space.stroke([p, CGPoint(x: 340, y: 200)], diameter: 24, hardness: 1)
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .stroke(dot))]))
        var doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        try relink(false, l.id, &doc)
        let u = doc.layer(l.id)!
        #expect(u.mask!.linked == false)
        guard case .stroke(let s) = u.mask!.mask.items[0].shape else { Issue.record("not a stroke"); return }
        // canvas-normalised now: the first point is the same canvas point, the diameter the same 24 px
        let c = DocumentMaskSpace(canvas: canvas)
        #expect(close(c.canvasPoint(CGPoint(x: s.points[0].x, y: s.points[0].y)), p, 1e-6))
        #expect(abs(s.size * Double(canvas.width) - 24) < 1e-6)
        // and back again
        try relink(true, l.id, &doc)
        guard case .stroke(let back) = doc.layer(l.id)!.mask!.mask.items[0].shape else { return }
        #expect(abs(back.points[0].x - dot.points[0].x) < 1e-9 && abs(back.points[0].y - dot.points[0].y) < 1e-9)
        #expect(abs(back.size - dot.size) < 1e-9)
    }

    @Test func unlinkingKeepsEveryKindOfItemInPlace() throws {
        var l = try imageLayer(rotation: 90, scale: 2)
        let space = DocumentMaskSpace(layer: l, canvas: canvas)
        let items: [MaskItem] = [
            MaskItem(.add, .stroke(space.stroke([CGPoint(x: 260, y: 150), CGPoint(x: 300, y: 260)], diameter: 30, hardness: 0.9))),
            MaskItem(.add, space.radial(center: CGPoint(x: 330, y: 230), radius: 40, feather: 0.3)),
            MaskItem(.subtract, space.linear(from: CGPoint(x: 250, y: 100), to: CGPoint(x: 350, y: 140))),
            MaskItem(.add, .path(.rectangle(CGRect(x: 0.1, y: 0.6, width: 0.3, height: 0.3)))),
        ]
        l.mask = LayerMask(Mask(base: 0, items: items))
        let before = maskOnCanvas(l)
        var doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        try relink(false, l.id, &doc)
        var after = doc.layer(l.id)!
        #expect(!after.mask!.linked)
        // inside the layer the mask is the same (outside it a linked mask always reveals)
        let inside = DocumentMaskSpace(layer: l, canvas: canvas)
        let unlinked = maskOnCanvas(after)
        var worst = 0.0
        for y in stride(from: 0.05, to: 1, by: 0.1) {
            for x in stride(from: 0.05, to: 1, by: 0.1) {
                let p = inside.canvasPoint(CGPoint(x: x, y: y))
                worst = max(worst, abs(sample(before, p) - sample(unlinked, p)))
            }
        }
        #expect(worst < 0.08, "unlinked mask differs by \(worst)")
        // moving the layer now leaves the mask where it was on the canvas
        let unmoved = maskOnCanvas(after)
        after.content.transform?.x += 50
        #expect(maxDiff(maskOnCanvas(after), unmoved) == 0)
        // and the compositor agrees
        doc.update(l.id) { $0 = after }
        let r = try #require(renderer.maskImage(l.id, in: doc, scale: 1))
        var bad: [String] = []
        for y in stride(from: 5, to: 400, by: 40) { for x in stride(from: 5, to: 600, by: 40) {
            let p = CGPoint(x: x, y: y); let a = sample(r, p), b = sample(unmoved, p)
            if abs(a - b) > 0.05 { bad.append("\(x),\(y): \(a) vs \(b)") }
        } }
        #expect(bad.isEmpty, "compositor's unlinked mask differs: \(bad.prefix(12))")
    }

    @Test func frozenRastersAreReRenderedIntoTheOtherSpace() throws {
        var l = try imageLayer(rotation: 0, scale: 2)       // 400×200 on the canvas, at (100…500, 100…300)
        // a raster in the layer's space: left half white
        let grey = TestImages.cgImage(200, 100) { x, _ in x < 100 ? (255, 255, 255) : (0, 0, 0) }
        let gimg = CIImage(cgImage: grey)
        let id = try package.freezeMask(gimg)
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: id))]))
        l.mask!.recipes[id] = .object(x: 0, y: 0, w: 0.5, h: 1)
        var doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        try relink(false, l.id, &doc)
        let u = doc.layer(l.id)!.mask!
        guard case .raster(let new) = u.mask.items[0].shape else { Issue.record("no raster"); return }
        #expect(new != id)
        // the recipe follows the new raster, its box now on the canvas: x 100…300 of 600, y 100…300 of 400
        if case .object(let x, let y, let w, let h) = u.recipes[new] {
            #expect(abs(x - 1.0 / 6) < 1e-9 && abs(y - 0.25) < 1e-9 && abs(w - 1.0 / 3) < 1e-9 && abs(h - 0.5) < 1e-9)
        } else { Issue.record("recipe lost") }
        let m = maskOnCanvas(doc.layer(l.id)!)
        #expect(sample(m, CGPoint(x: 200, y: 200)) > 0.9)     // left half of the layer
        #expect(sample(m, CGPoint(x: 400, y: 200)) < 0.1)     // right half
    }

    @Test func fullCanvasLayersJustFlipTheSwitch() throws {
        var adj = DocLayer(.adjustment(.invert))
        adj.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0.2, y1: 0.5, x2: 0.8, y2: 0.5))]))
        var doc = PhotonDocument(canvas: canvas, layers: [white(), adj])
        try relink(false, adj.id, &doc)
        #expect(doc.layer(adj.id)!.mask!.mask == adj.mask!.mask)
        #expect(!doc.layer(adj.id)!.mask!.linked)
    }

    @Test func vectorMaskPathsConvertToo() throws {
        var l = try imageLayer(rotation: 0, scale: 2)
        l.vectorMask = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 100, height: 100)))    // content px
        var doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        try relink(false, l.id, vector: true, &doc)
        let vm = doc.layer(l.id)!.vectorMask!
        #expect(!vm.linked)
        #expect(vm.path.bounds.integral == CGRect(x: 100, y: 100, width: 200, height: 200))
    }

    // MARK: Moving masks between layers

    @Test func draggedMaskKeepsItsPlaceOnTheCanvas() throws {
        var a = try imageLayer(rotation: 20, scale: 1.2)
        let sp = DocumentMaskSpace(layer: a, canvas: canvas)
        a.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .stroke(sp.stroke([CGPoint(x: 300, y: 200)], diameter: 60, hardness: 1)))]))
        var b = try imageLayer(rotation: -10, scale: 1.4)
        b.name = "Other"
        var doc = PhotonDocument(canvas: canvas, layers: [white(), b, a])
        let before = maskOnCanvas(a)
        #expect(try DocumentMasks.transfer(from: a.id, to: b.id, copy: false, in: &doc, package: package))
        #expect(doc.layer(a.id)!.mask == nil)
        let moved = maskOnCanvas(doc.layer(b.id)!)
        #expect(sample(moved, CGPoint(x: 300, y: 200)) > 0.9)
        #expect(sample(before, CGPoint(x: 300, y: 200)) > 0.9)
        #expect(sample(moved, CGPoint(x: 300, y: 250)) < 0.1)
        // ⌥-drag copies
        #expect(try DocumentMasks.transfer(from: b.id, to: a.id, copy: true, in: &doc, package: package))
        #expect(doc.layer(a.id)!.mask != nil && doc.layer(b.id)!.mask != nil)
        // never onto a Background
        var bg = white(); bg.isBackground = true
        doc.layers.insert(bg, at: 0)
        #expect(try !DocumentMasks.transfer(from: a.id, to: bg.id, copy: true, in: &doc, package: package))
    }

    // MARK: Apply Layer Mask

    @Test func applyMaskBakesItIntoAPixelLayer() throws {
        var l = try imageLayer(rotation: 0, scale: 1)       // 200×100 at (200…400, 150…250)
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
        l.opacity = 0.8
        var doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        let before = renderer.render(doc, scale: 1)
        #expect(try DocumentMasks.apply(l.id, in: &doc, renderer: renderer))
        let a = doc.layer(l.id)!
        #expect(a.mask == nil && a.opacity == 0.8)
        guard case .paint(let p) = a.content else { Issue.record("not a pixel layer"); return }
        #expect(p.bitmapAssetID != nil && p.width == 200 && p.height == 100)
        let after = renderer.render(doc, scale: 1)
        let pa = TestImages.srgb8(before), pb = TestImages.srgb8(after)
        let worst = zip(pa.p, pb.p).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(worst <= 3, "applied mask changed the picture by \(worst)")
        // adjustment, fill and group masks can't be applied
        var adj = DocLayer(.adjustment(.invert)); adj.mask = LayerMask()
        #expect(!DocumentMasks.canApply(adj))
        #expect(!DocumentMasks.canApply(DocLayer(.group(GroupContent(children: [])))))
    }

    @Test func applyMaskKeepsTheResolutionOnScreenAndThePlace() throws {
        var l = try imageLayer(rotation: 30, scale: 0.5)
        l.mask = LayerMask(Mask(base: 1, items: [MaskItem(.subtract, .path(.rectangle(CGRect(x: 0.5, y: 0, width: 0.5, height: 1))))]))
        var doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        let before = renderer.render(doc, scale: 1)
        #expect(try DocumentMasks.apply(l.id, in: &doc, renderer: renderer))
        guard case .paint(let p) = doc.layer(l.id)!.content else { return }
        #expect(p.width == 100 && p.height == 50)
        #expect(abs(p.transform.scaleX - 1) < 1e-9 && p.transform.rotation == 30)
        let pa = TestImages.srgb8(before), pb = TestImages.srgb8(renderer.render(doc, scale: 1))
        // away from the edges (resampling softens them) the picture is the same
        var worst = 0
        for y in stride(from: 160, to: 240, by: 7) { for x in stride(from: 240, to: 360, by: 7) {
            let i = (y * pa.w + x) * 4
            worst = max(worst, abs(Int(pa.p[i]) - Int(pb.p[i])), abs(Int(pa.p[i + 1]) - Int(pb.p[i + 1])))
        } }
        #expect(worst <= 40, "\(worst)")
    }

    // MARK: Selections

    @Test func vectorMaskAsASelection() throws {
        var l = try imageLayer(rotation: 0, scale: 2)
        let vm = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 100, height: 100)))
        l.vectorMask = vm
        let doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        let sel = DocumentMasks.selection(from: vm, layer: l, in: doc)
        #expect(sel.base == 0 && sel.items.count == 1)
        if case .path(let p) = sel.items[0].shape {
            let b = p.bounds
            #expect(abs(b.minX - 100.0 / 600) < 1e-9 && abs(b.width - 200.0 / 600) < 1e-9 && abs(b.minY - 0.25) < 1e-9)
        }
    }

    @Test func selectionBecomesMaskItemsInTheLayersSpace() throws {
        let l = try imageLayer(rotation: 0, scale: 2)      // content (0…200) → canvas (100…500)
        let doc = PhotonDocument(canvas: canvas, layers: [white(), l])
        let sel = Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0.5, y: 0.25, width: 1.0 / 3, height: 0.5))))])
        let m = try DocumentMasks.maskItems(fromSelection: sel, layer: l, linked: true, in: doc, package: package)
        if case .path(let p) = m.items[0].shape {
            #expect(close(p.bounds.origin, CGPoint(x: 0.5, y: 0), 1e-9) && abs(p.bounds.width - 0.5) < 1e-9)
        } else { Issue.record("no path") }
    }

    // MARK: Clipping

    /// Top → bottom: C, B, A, Background.
    func stack() -> PhotonDocument {
        var bg = white(); bg.name = "Background"; bg.isBackground = true
        func paint(_ n: String) -> DocLayer { DocLayer(.paint(PaintContent(width: 600, height: 400, transform: .centred(in: canvas))), name: n) }
        return PhotonDocument(canvas: canvas, layers: [bg, paint("A"), paint("B"), paint("C")])
    }
    func id(_ n: String, _ d: PhotonDocument) -> UUID { d.allLayers.first { $0.name == n }!.id }
    func clipped(_ d: PhotonDocument) -> [String] { d.allLayers.filter(\.clipped).map(\.name) }

    @Test func clippingFollowsPhotoshopsRules() {
        var d = stack()
        // nothing clips to a Background, and the Background never clips
        #expect(!Ops.canClip(id("A", d), in: d) && !Ops.canClip(id("Background", d), in: d))
        Ops.toggleClipping([id("A", d)], in: &d)
        #expect(clipped(d).isEmpty)
        #expect(!Ops.canToggleClipping([id("A", d)], in: d))
        // several selected layers all clip to the one below the lowest
        Ops.toggleClipping([id("B", d), id("C", d)], in: &d)
        #expect(clipped(d) == ["B", "C"])
        #expect(Ops.isClippingBase(id("A", d), in: d))
        // releasing B releases C above it too
        Ops.toggleClipping([id("B", d)], in: &d)
        #expect(clipped(d).isEmpty)
        // releasing C alone leaves B clipped
        Ops.toggleClipping([id("B", d), id("C", d)], in: &d)
        Ops.toggleClipping([id("C", d)], in: &d)
        #expect(clipped(d) == ["B"])
    }

    @Test func altClickOnTheLineBetweenLayersToggles() {
        var d = stack()
        #expect(Ops.toggleClipLine(above: id("C", d), in: &d))
        #expect(clipped(d) == ["C"])
        #expect(!Ops.toggleClipLine(above: id("A", d), in: &d))   // A sits on the Background
        #expect(Ops.toggleClipLine(above: id("B", d), in: &d))
        #expect(clipped(d) == ["B", "C"])
        #expect(Ops.toggleClipLine(above: id("B", d), in: &d))     // releases B and C
        #expect(clipped(d).isEmpty)
    }

    @Test func draggingIntoAndOutOfAClipSet() {
        var d = stack()
        Ops.toggleClipping([id("C", d)], in: &d)                    // C clipped to B
        // A dragged between B and C joins the set
        #expect(Ops.move([id("A", d)], into: nil, at: 3, in: &d))
        #expect(d.layers.map(\.name) == ["Background", "B", "A", "C"])
        #expect(clipped(d) == ["A", "C"])
        // C dragged to the bottom (just above the Background) leaves it
        #expect(Ops.move([id("C", d)], into: nil, at: 1, in: &d))
        #expect(d.layers.map(\.name) == ["Background", "C", "B", "A"])
        #expect(clipped(d) == ["A"])
        // A dragged above everything leaves the set
        #expect(Ops.move([id("A", d)], into: nil, at: 4, in: &d))
        #expect(clipped(d).isEmpty)
    }

    @Test func deletingTheBaseLeavesNoClippedLayerAtTheBottom() {
        var d = stack()
        d.layers.removeFirst()                                      // no Background: A, B, C
        Ops.toggleClipping([id("B", d), id("C", d)], in: &d)
        #expect(clipped(d) == ["B", "C"])
        Ops.delete([id("A", d)], in: &d)
        #expect(clipped(d) == ["C"])                                 // B is now at the bottom: C clips to it
    }

    // MARK: Groups

    @Test func groupMasksHideTheirContents() throws {
        var red = DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Red")
        red.visible = true
        for pass in [true, false] {
            var g = DocLayer(.group(GroupContent(children: [red])), name: "G")
            if case .group(var c) = g.content { c.passThrough = pass; g.content = .group(c) }
            g.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
            let doc = PhotonDocument(canvas: canvas, layers: [white(), g])
            let out = TestImages.srgb8(renderer.render(doc, scale: 1))
            func at(_ x: Int, _ y: Int) -> (UInt8, UInt8) { let i = (y * out.w + x) * 4; return (out.p[i], out.p[i + 1]) }
            #expect(at(100, 200) == (255, 0), "pass through \(pass): left shows the group")
            #expect(at(500, 200) == (255, 255), "pass through \(pass): right is masked off")
            // the mask image the panel shows
            let m = try #require(renderer.maskImage(g.id, in: doc, scale: 1))
            #expect(sample(m, CGPoint(x: 100, y: 200)) > 0.9 && sample(m, CGPoint(x: 500, y: 200)) < 0.1)
        }
    }
}
