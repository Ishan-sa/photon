import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Bugs the Compose audit (2026-12-21) found, one test each: features that worked alone and broke
/// together.
struct ComposeAuditTests {
    let zoo: ComposeZoo
    let deep: ComposeZoo

    init() throws {
        zoo = try ComposeZoo(.legacy)
        deep = try ComposeZoo(DocPixelFormat(space: .sRGB, bits: 16))
    }

    func px(_ d: PhotonDocument, _ z: ComposeZoo? = nil) -> [Float] { ZooPixels.floats(d, DocumentRenderer(package: (z ?? zoo).package)) }
    func at(_ p: [Float], _ x: Int, _ y: Int, _ w: Int = 72) -> [Double] { (0..<4).map { Double(p[(y * w + x) * 4 + $0]) } }
    func near(_ a: [Double], _ b: [Double], _ t: Double = 0.02) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= t } }

    func solid(_ c: RGB, _ name: String = "Solid") -> DocLayer { DocLayer(.fill(FillContent(.solid(c))), name: name) }

    // MARK: Masks

    /// ⌘I on a mask turns white to black; painting white on it then reveals, black hides.
    @Test func paintingOnAnInvertedMaskPaintsTheColourShown() throws {
        var m = Mask()                                       // white, inverted: black
        m.invert = true
        m.paint(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))
        var top = solid(RGB(1, 0, 0)); top.mask = LayerMask(m)
        let p = px(PhotonDocument(canvas: zoo.canvas, layers: [solid(.white), top]))
        #expect(near(at(p, 10, 20), [1, 0, 0, 1]), "white on a black mask reveals: \(at(p, 10, 20))")
        #expect(near(at(p, 60, 20), [1, 1, 1, 1]), "the rest stays hidden: \(at(p, 60, 20))")
        // and the density and look are untouched by the rewrite itself
        var soft = Mask(base: 0.2, items: [MaskItem(.add, .radial(cx: 0.5, cy: 0.5, rx: 0.5, ry: 0.5, feather: 1)), MaskItem(.subtract, .linear(x1: 0, y1: 0, x2: 1, y2: 1))])
        soft.invert = true; soft.density = 0.7
        var a = top, b = top
        a.mask = LayerMask(soft); b.mask = LayerMask(soft.withoutInvert)
        #expect(!b.mask!.mask.invert)
        let d = ZooPixels.worst(px(PhotonDocument(canvas: zoo.canvas, layers: [solid(.white), a])), px(PhotonDocument(canvas: zoo.canvas, layers: [solid(.white), b])))
        #expect(d < 2.5, "\(d)")
    }

    /// A mask filled with a grey (the Gradient tool with a grey background) shows that grey.
    @Test func aGreyMaskBaseIsThatGrey() {
        var top = solid(.black); top.mask = LayerMask(Mask(base: 0.5))
        let p = px(PhotonDocument(canvas: zoo.canvas, layers: [solid(.white), top]))
        #expect(near(at(p, 10, 10), [0.5, 0.5, 0.5, 1], 0.01), "\(at(p, 10, 10))")
    }

    /// Delete and Fill with a selection on a layer whose mask was inverted.
    @Test func deletingASelectionOnAnInvertedMaskHidesIt() throws {
        var top = solid(RGB(1, 0, 0)); top.mask = LayerMask(Mask(base: 0)); top.mask!.mask.invert = true     // shows as white
        var d = PhotonDocument(canvas: zoo.canvas, layers: [solid(.white), top])
        try DocumentSelection.clear(DocumentSelection.rect(CGRect(x: 0, y: 0, width: 30, height: 48), canvas: d.size), layer: top.id, in: &d, package: zoo.package)
        #expect(near(at(px(d), 10, 20), [1, 1, 1, 1]), "hidden: \(at(px(d), 10, 20))")
        #expect(near(at(px(d), 60, 20), [1, 0, 0, 1]), "still there: \(at(px(d), 60, 20))")
        try DocumentSelection.fillMask(DocumentSelection.rect(CGRect(x: 0, y: 0, width: 20, height: 48), canvas: d.size), color: .white, opacity: 1, layer: top.id, in: &d, package: zoo.package)
        #expect(near(at(px(d), 10, 20), [1, 0, 0, 1]), "filled white, shown again: \(at(px(d), 10, 20))")
    }

    /// A mask made from a selection covers the selection on the canvas, however the layer is
    /// placed: turned, distorted, warped.
    @Test(arguments: ["plain", "turned", "distorted", "warped"])
    func masksFromASelectionLandOnTheSelection(_ how: String) throws {
        for kind in ["path", "raster"] {
            var l = try zoo.pixels(72, 48)
            switch how {
            case "turned": l.content.transform?.rotation = 14
            case "distorted": l.content.transform?.distortion = [10, 6, -14, 2, -4, -9, 6, 0]
            case "warped": l.content.transform?.warp = LayerWarp(style: .arc, bend: 40)
            default: break
            }
            var d = PhotonDocument(canvas: zoo.canvas, layers: [l])
            let whole = px(d)
            let box = CGRect(x: 20, y: 14, width: 28, height: 20)
            var sel = DocumentSelection.rect(box, canvas: d.size)
            if kind == "raster" { sel = try DocumentSelection.frozenSelection(DocumentSelection.image(sel, width: 720, height: 480, rasters: nil), into: zoo.package) }
            try DocumentSelection.maskFromSelection(sel, hide: false, layer: l.id, in: &d, package: zoo.package)
            let p = px(d)
            var wrong = 0
            for y in 0..<48 { for x in 0..<72 {
                let inside = box.insetBy(dx: 2, dy: 2).contains(CGPoint(x: x, y: y)), outside = !box.insetBy(dx: -2, dy: -2).contains(CGPoint(x: x, y: y))
                if inside, !near(at(p, x, y), at(whole, x, y), 0.08) { wrong += 1 }
                if outside, at(p, x, y)[3] > 0.08 { wrong += 1 }
            } }
            #expect(wrong == 0, "\(how), \(kind): \(wrong) pixels")
        }
    }

    /// Unlinking (and linking) a mask leaves it where it is, on a distorted or warped layer too.
    @Test(arguments: ["distorted", "warped"])
    func unlinkingAMaskOfABentLayerKeepsItInPlace(_ how: String) throws {
        for raster in [false, true] {
            var l = try zoo.pixels(72, 48)
            if how == "distorted" { l.content.transform?.distortion = [10, 6, -14, 2, -4, -9, 6, 0] } else { l.content.transform?.warp = LayerWarp(style: .arc, bend: 40) }
            let shape: MaskShape = raster ? .raster(id: try zoo.rasterMask(72, 48)) : .path(.rectangle(CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)))
            l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, shape)]))
            let d = PhotonDocument(canvas: zoo.canvas, layers: [l])
            var m = l
            try DocumentMaskOps.setMaskLinked(false, layer: &m, in: d, package: zoo.package)
            let u = ZooPixels.mean(px(d), px(PhotonDocument(canvas: zoo.canvas, layers: [m])))
            #expect(u < 1.5, "unlinked, \(raster ? "raster" : "path"): \(u)")
            try DocumentMaskOps.setMaskLinked(true, layer: &m, in: PhotonDocument(canvas: zoo.canvas, layers: [m]), package: zoo.package)
            let k = ZooPixels.mean(px(d), px(PhotonDocument(canvas: zoo.canvas, layers: [m])))
            #expect(k < 1.5, "linked again, \(raster ? "raster" : "path"): \(k)")
        }
    }

    // MARK: The Image menu

    /// Saved paths and the Work Path stay on the picture when the canvas changes.
    @Test func pathsFollowTheCanvas() {
        var d = PhotonDocument(canvas: DocCanvas(width: 100, height: 60))
        d.paths = [NamedPath(name: "Path 1", path: .rectangle(CGRect(x: 20, y: 10, width: 30, height: 20)))]
        d.workPath = .rectangle(CGRect(x: 40, y: 30, width: 10, height: 10))
        let c = DocumentOps.crop(d, to: CGRect(x: 10, y: 5, width: 60, height: 50))
        #expect(c.paths[0].path.bounds == CGRect(x: 10, y: 5, width: 30, height: 20))
        #expect(c.workPath?.bounds == CGRect(x: 30, y: 25, width: 10, height: 10))
        let s = DocumentOps.resizeImage(d, width: 200, height: 120)
        #expect(s.paths[0].path.bounds == CGRect(x: 40, y: 20, width: 60, height: 40))
        let r = DocumentOps.rotateCanvas(d, quarterTurns: 1)
        #expect(r.workPath?.bounds == CGRect(x: 20, y: 40, width: 10, height: 10))
    }

    /// Image Size without Constrain Proportions stretches a turned layer as it does the picture.
    @Test func unevenImageSizeStretchesTurnedLayers() throws {
        let d = zoo.document([try zoo.photo(LayerTransform(x: 36, y: 24, rotation: 35))])
        let big = DocumentOps.resizeImage(d, width: 144, height: 48)
        let r = DocumentRenderer(package: zoo.package)
        let stretched = r.render(d, scale: 1).transformed(by: CGAffineTransform(scaleX: 2, y: 1)).cropped(to: CGRect(x: 0, y: 0, width: 144, height: 48))
        let m = ZooPixels.mean(ZooPixels.floats(r.render(big, scale: 1)), ZooPixels.floats(stretched))
        #expect(m < 3, "\(m)")
    }

    /// Paragraph spacing and indents grow with the type.
    @Test func imageSizeScalesParagraphSettings() throws {
        var r = TextRun("one two\nthree"); r.size = 8
        var t = TextContent(runs: [r], transform: LayerTransform(x: 36, y: 24)); t.boxWidth = 60; t.boxHeight = 40
        var p = ParagraphStyle(); p.indentLeft = 6; p.indentFirst = 4; p.spaceBefore = 5; p.spaceAfter = 3
        t.paragraphs = [p]
        let d = PhotonDocument(canvas: zoo.canvas, layers: [solid(.white), DocLayer(.text(t))])
        let big = DocumentOps.resizeImage(d, width: 144, height: 96)
        guard case .text(let u) = big.layers[1].content else { return }
        #expect(u.paragraphs[0].indentLeft == 12 && u.paragraphs[0].indentFirst == 8 && u.paragraphs[0].spaceBefore == 10 && u.paragraphs[0].spaceAfter == 6)
        // as close as the same text without any paragraph settings (small type's antialiasing)
        func apart(_ d: PhotonDocument) -> Double {
            ZooPixels.mean(px(d), ZooPixels.floats(DocumentOps.resizeImage(d, width: 144, height: 96), DocumentRenderer(package: zoo.package), scale: 0.5))
        }
        var plain = d
        t.paragraphs = [ParagraphStyle()]
        plain.layers[1].content = .text(t)
        #expect(apart(d) < apart(plain) + 0.5, "\(apart(d)) against \(apart(plain))")
    }

    // MARK: Baking

    /// Rasterize ▸ Layer Style with Use Global Light bakes the document's light, not the default.
    @Test func rasterizedStylesUseTheDocumentsGlobalLight() throws {
        var l = try zoo.pixels(24, 18)
        var s = StyleShadow(); s.useGlobalLight = true; s.distance = 10; s.size = 0; s.blend = .normal; s.opacity = 1; s.color = RGB(0, 0, 1)
        l.styles = [.dropShadow(s)]
        var d = PhotonDocument(canvas: zoo.canvas, layers: [solid(.white), l]); d.globalLightAngle = -60
        let before = px(d)
        try LayerRasterize.run(.layerStyle, l.id, in: &d, renderer: DocumentRenderer(package: zoo.package))
        #expect(ZooPixels.worst(before, px(d)) < 4, "\(ZooPixels.worst(before, px(d)))")
    }

    /// Baking a layer's pixels once: its opacity, mask, styles and filters don't apply twice.
    @Test func contentAwareResultsDontApplyTheLayersOpacityTwice() throws {
        var l = try zoo.pixels(40, 28); l.opacity = 0.5
        let base = PhotonDocument(canvas: zoo.canvas, layers: [solid(.white), l])
        let r = DocumentRenderer(package: zoo.package)
        let patch = ContentAwarePatch(image: TestImages.cgImage(6, 6) { _, _ in (0, 0, 0) }, box: CGRect(x: 30, y: 20, width: 6, height: 6))
        let sel = DocumentSelection.rect(patch.box, canvas: base.size)
        var fill = base
        try ContentAwareDocument.applyFill(patch, selection: sel, output: .currentLayer, active: l.id, in: &fill, renderer: r)
        #expect(near(at(px(fill), 25, 24), at(px(base), 25, 24), 0.02), "Current Layer: \(at(px(fill), 25, 24)) not \(at(px(base), 25, 24))")
        #expect(near(at(px(fill), 33, 23), [0.5, 0.5, 0.5, 1], 0.03), "the fill at the layer's 50%: \(at(px(fill), 33, 23))")
        var dup = base
        let copy = try ContentAwareDocument.applyFill(patch, selection: sel, output: .duplicateLayer, active: l.id, in: &dup, renderer: r)
        dup.update(l.id) { $0.visible = false }
        #expect(near(at(px(dup), 25, 24), at(px(base), 25, 24), 0.02), "Duplicate Layer: \(at(px(dup), 25, 24))")
        _ = copy
        var scaled = base
        try ContentAwareDocument.scaleLayer(l.id, to: CGRect(x: 16, y: 10, width: 40, height: 28), in: &scaled, renderer: r)
        #expect(near(at(px(scaled), 30, 24), at(px(base), 30, 24), 0.03), "Content-Aware Scale: \(at(px(scaled), 30, 24)) not \(at(px(base), 30, 24))")
    }

    /// Apply Layer Mask, Rasterize Shape: a smart filter is baked in once.
    @Test func bakingAFilteredLayerDoesntFilterItTwice() throws {
        var l = try zoo.pixels(40, 28)
        l.filters = [SmartFilter(.gaussianBlur, ["radius": 3])]
        l.mask = LayerMask(Mask())
        for (name, bake) in [("Apply Mask", { (d: inout PhotonDocument, id: UUID, r: DocumentRenderer) in try DocumentMaskOps.apply(id, in: &d, renderer: r) }),
                             ("Apply Mask (panel)", { d, id, r in _ = try DocumentMasks.apply(id, in: &d, renderer: r) })] {
            var d = PhotonDocument(canvas: zoo.canvas, layers: [solid(.white), l])
            let before = px(d)
            try bake(&d, l.id, DocumentRenderer(package: zoo.package))
            #expect(d.layers[1].mask == nil)
            #expect(ZooPixels.worst(before, px(d)) < 6, "\(name): \(ZooPixels.worst(before, px(d)))")
        }
        var s = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 30, height: 20)), transform: LayerTransform(x: 30, y: 20))))
        s.filters = l.filters
        var d = PhotonDocument(canvas: zoo.canvas, layers: [solid(.white), s])
        let before = px(d)
        try ShapeGeometry.rasterize(s.id, in: &d, renderer: DocumentRenderer(package: zoo.package))
        #expect(ZooPixels.worst(before, px(d)) < 6, "Rasterize Shape: \(ZooPixels.worst(before, px(d)))")
    }

    // MARK: 16 bits

    /// Moving selected pixels and applying a mask keep a 16-bit document's fine steps.
    @Test func pixelOperationsKeepSixteenBits() throws {
        // a ramp of 256 values inside four 8-bit steps, in an sRGB document
        let w = 256, h = 8
        let ctx = DocumentPixels.workingContext(w, h, deep.format)!
        var v = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { for k in 0..<3 { v[(y * w + x) * 4 + k] = 0.5 + Float(x) / 256 * 4 / 255 } } }
        DocumentPixels.store(v, into: ctx)
        let asset = try deep.package.addAsset(image: ctx.makeImage()!, format: deep.format)
        let canvas = DocCanvas(width: w, height: h, colorSpace: .sRGB, bitDepth: 16)
        let ramp = DocLayer(.paint(PaintContent(width: w, height: h, transform: .centred(in: canvas), bitmapAssetID: asset)))
        let base = PhotonDocument(canvas: canvas, layers: [ramp])
        func levels(_ d: PhotonDocument) -> Int {
            let p = px(d, deep)
            return Set((0..<w).map { Int((p[(4 * w + $0) * 4] * 65535).rounded()) }).count
        }
        // half-float working rasters hold about 11 bits near white: 33 steps where 8 bits have 4
        #expect(levels(base) > 25)
        let r = DocumentRenderer(package: deep.package)
        var moved = base
        let sel = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 40, height: 4), canvas: base.size)
        let lift = try DocumentPixelMove.lift(ramp.id, selection: sel, rest: .cut, in: base, renderer: r, package: deep.package)
        let f = try #require(DocumentPixelMove.place(lift, target: ramp.id, offset: CGPoint(x: 0, y: 2), in: &moved, package: deep.package))
        try DocumentPixelMove.drop(f, onto: ramp.id, in: &moved, renderer: r, package: deep.package)
        #expect(levels(moved) > 25, "after moving pixels: \(levels(moved)) levels")
        var masked = base
        masked.layers[0].mask = LayerMask(Mask())
        _ = try DocumentMasks.apply(ramp.id, in: &masked, renderer: r)
        #expect(levels(masked) > 25, "after Apply Mask: \(levels(masked)) levels")
    }

    // MARK: Layers

    /// Ungrouping or merging never leaves a clipped layer with nothing under it.
    @Test func nothingStaysClippedToNothing() throws {
        var clipped = solid(RGB(1, 0, 0), "Clipped"); clipped.clipped = true
        let empty = DocLayer(.group(GroupContent()), name: "Empty")
        var d = PhotonDocument(canvas: zoo.canvas, layers: [empty, clipped])
        DocumentLayerOps.ungroup([empty.id], in: &d)
        #expect(d.layers.map(\.clipped) == [false])
        // deleting one of two linked layers ends the link
        var a = PhotonDocument(canvas: zoo.canvas, layers: [solid(.white, "A"), solid(.black, "B"), solid(.black, "C")])
        a.link([a.layers[0].id, a.layers[1].id])
        DocumentLayerOps.delete([a.layers[1].id], in: &a)
        #expect(a.layers.allSatisfy { $0.link == nil }, "a link of one layer")
    }

    /// Convert to Smart Object keeps a single layer's blend mode and opacity on the smart object,
    /// so the picture doesn't change.
    @Test func convertingOneLayerToASmartObjectKeepsTheLook() throws {
        var l = try zoo.pixels(); l.blend = .multiply; l.opacity = 0.6
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.6, height: 1))))]))
        var d = zoo.document([l])
        let before = px(d)
        try LinkedAssets.convertToSmartObject([l.id], in: &d, package: zoo.package)
        #expect(ZooPixels.worst(before, px(d)) < 4, "\(ZooPixels.worst(before, px(d)))")
    }

    // MARK: PSD

    /// A Background that doesn't cover the canvas isn't filled with black in the PSD.
    @Test func aBackgroundWithTransparencySurvivesPSD() throws {
        var bg = try zoo.pixels(40, 28, name: "Background"); DocumentFactory.lockAsBackground(&bg)
        let d = PhotonDocument(canvas: zoo.canvas, layers: [bg])
        let (data, _) = try PSDExport.data(d, renderer: DocumentRenderer(package: zoo.package))
        let back = try PSDImport.read(data: data, into: zoo.package).document
        #expect(ZooPixels.worst(px(d), px(back)) < 3, "\(ZooPixels.worst(px(d), px(back)))")
    }

    /// Pixels past the canvas's edge are in the PSD, as Photoshop keeps them.
    @Test func pixelsOffTheCanvasSurvivePSD() throws {
        let l = try zoo.pixels(40, 28, x: 4, y: 24)              // half of it is left of the canvas
        let d = PhotonDocument(canvas: zoo.canvas, layers: [l])
        let (data, _) = try PSDExport.data(d, renderer: DocumentRenderer(package: zoo.package))
        let back = try PSDImport.read(data: data, into: zoo.package).document
        let a = px(DocumentOps.revealAll(d)), b = px(DocumentOps.revealAll(back))
        #expect(ZooPixels.worst(a, b) < 4, "\(ZooPixels.worst(a, b))")
    }

    /// A white frozen mask stays white up to the canvas's edges after the canvas changes, whatever
    /// is above it. (Its outermost pixels faded to 60% once another layer was drawn over it.)
    @Test func movedFrozenMasksReachTheEdges() throws {
        let zoo = try ComposeZoo(.legacy)
        let id = try zoo.package.freezeMask(CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 36, height: 24)))
        var fill = DocLayer(.fill(FillContent(.solid(.white))), name: "Fill")
        fill.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: id))]))
        var above = try zoo.pixels()
        above.content.transform?.rotation = 10
        above.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .luminance(lo: 0.3, hi: 0.8, feather: 0.1))]))
        let d = PhotonDocument(canvas: zoo.canvas, layers: [fill, above])
        let changes: [(String, PhotonDocument)] = [
            ("crop", DocumentOps.crop(d, to: CGRect(x: 5, y: 11, width: 41, height: 7))),
            ("crop to 3 rows", DocumentOps.crop(d, to: CGRect(x: 0, y: 23, width: 72, height: 3))),
            ("crop to the corner", DocumentOps.crop(d, to: CGRect(x: 0, y: 0, width: 31, height: 23))),
            ("crop, then turn", DocumentOps.rotateCanvas(DocumentOps.crop(d, to: CGRect(x: 5, y: 11, width: 41, height: 7)), quarterTurns: 1)),
        ]
        for (name, c) in changes {
            let a = ZooPixels.shown(c, DocumentRenderer(package: zoo.package))
            let least = stride(from: 3, to: a.count, by: 4).map { a[$0] }.min() ?? 0
            #expect(least > 0.99, "\(name): \(least)")
        }
    }

    /// Artboards stay at the top level: they can't be grouped, or dropped into a group.
    @Test func artboardsNeverNest() throws {
        let zoo = try ComposeZoo(.legacy)
        var d = PhotonDocument(canvas: zoo.canvas, layers: [try zoo.pixels(), try zoo.pixels(name: "Two")])
        let ab = ArtboardOps.add(CGRect(x: 0, y: 0, width: 40, height: 30), to: &d)
        let two = d.layers[1].id
        let group = try #require(DocumentLayerOps.group([d.layers[0].id], in: &d))
        var g = d
        #expect(DocumentLayerOps.group([ab], in: &g) == nil && g == d)
        #expect(DocumentLayerOps.group([ab, two], in: &g) != nil)
        #expect(g.artboards.map(\.id) == [ab] && g.allLayers.filter(\.isArtboard).count == 1)
        var m = d
        #expect(!DocumentLayerOps.move([ab], into: group, at: 0, in: &m) && m == d)
        #expect(DocumentLayerOps.duplicate([ab], into: group, at: 0, in: &m).isEmpty && m == d)
        // other layers still go into an artboard, and an artboard still moves among the top layers
        #expect(DocumentLayerOps.move([two], into: ab, at: 0, in: &m))
        #expect(DocumentLayerOps.move([ab], into: nil, at: 0, in: &m) && m.layers[0].id == ab)
    }

    /// An enlarged layer shows nothing outside itself, with inner effects or as two masked copies.
    /// (Its edge colour ran across the whole canvas.)
    @Test(arguments: ["two masked", "innerShadow", "innerGlow", "satin", "masked innerShadow"])
    func enlargedLayersEndAtTheirEdge(_ how: String) throws {
        let zoo = try ComposeZoo(.legacy)
        for (sx, sy, turn) in [(1.5, 1.5, 0.0), (0.5, 1.5, 90), (2, 1, 0), (1.5, 1.5, 30), (3, 1, 45)] {
            var l = try zoo.pixels(20, 16)
            l.content.transform = LayerTransform(x: 36, y: 24, scaleX: sx, scaleY: sy, rotation: turn)
            if how.contains("masked") { l.mask = LayerMask(Mask(base: 0.6), linked: false) }
            if let k = LayerStyleKind(rawValue: String(how.split(separator: " ").last!)) { l.styles = [k.defaultStyle] }
            var d = PhotonDocument(canvas: zoo.canvas, layers: [l])
            if how.hasPrefix("two") { d.layers.append(DocumentLayerOps.freshCopy(l)) }
            let box = try #require(d.bounds(of: l)).insetBy(dx: -2, dy: -2)
            let a = ZooPixels.shown(d, DocumentRenderer(package: zoo.package)), w = d.canvas.width
            let stray = (0..<a.count / 4).filter { a[$0 * 4 + 3] > 0.004 && !box.contains(CGPoint(x: $0 % w, y: $0 / w)) }
            #expect(stray.isEmpty, "\(sx) × \(sy): \(stray.count) pixels outside the layer")
        }
    }

    // MARK: Edges

    /// A small crop of a big picture leaves strokes many canvases away: they save and reopen as
    /// they were, and draw the same (they were pulled in to 20 canvases, which bent them).
    @Test func strokesFarOffACroppedCanvasSurviveSaving() throws {
        let zoo = try ComposeZoo(.legacy)
        let canvas = DocCanvas(width: 3000, height: 2000, ppi: 72)
        var l = DocLayer(.fill(FillContent(.solid(RGB(0.8, 0.3, 0.2)))), name: "Fill")
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .stroke(BrushStroke(points: [CurvePoint(0.005, 0.005), CurvePoint(0.99, 0.9)], size: 0.01, hardness: 1)))]), linked: false)
        var p = DocLayer(.paint(PaintContent(width: 3000, height: 2000, transform: .centred(in: canvas))), name: "Paint")
        let s = PaintOps.stroke([CGPoint(x: 30, y: 5), CGPoint(x: 2900, y: 1950)], layer: p, in: PhotonDocument(canvas: canvas, layers: [p]), color: RGB(0, 0, 1), diameter: 12,
                                hardness: 1, opacity: 1, flow: 1, spacing: nil, aliased: false, erase: false, clip: nil)
        if case .paint(var c) = p.content { c.items = [.stroke(s)]; p.content = .paint(c) }
        let d = DocumentOps.crop(PhotonDocument(canvas: canvas, layers: [l, p]), to: CGRect(x: 0, y: 0, width: 60, height: 40))
        let back = try JSONDecoder().decode(PhotonDocument.self, from: DocumentPackage.encode(d))
        #expect(back == d)
        let a = px(d)
        #expect(ZooPixels.worst(a, px(back)) < 1 && !ZooPixels.isBlank(a))
    }

    /// Dabs that can't reach the picture aren't drawn: a stroke from a damaged file that runs to the
    /// end of the world takes no time, and the ones on the picture stay where they were.
    @Test func dabsFarOffThePictureCostNothing() {
        let near = BrushStroke(points: [CurvePoint(-0.5, 0.5), CurvePoint(1.5, 0.5)], size: 0.1, hardness: 1)
        let far = BrushStroke(points: [CurvePoint(-0.5, 0.5), CurvePoint(1.5, 0.5), CurvePoint(1e6, 0.5), CurvePoint(1e6, 1e6), CurvePoint(-1e6, 1e6)], size: 0.1, hardness: 1)
        let t = Date()
        let a = MaskRenderer.draw([MaskItem(.add, .stroke(near))], w: 400, h: 300), b = MaskRenderer.draw([MaskItem(.add, .stroke(far))], w: 400, h: 300)
        #expect(ZooPixels.worst(ZooPixels.floats(a), ZooPixels.floats(b)) < 1)
        var dabs = PaintRaster.Dabber(spacing: 1, within: CGRect(x: 0, y: 0, width: 400, height: 300))
        _ = dabs.add(CGPoint(x: 10, y: 10))
        #expect(dabs.add(CGPoint(x: 1e12, y: 10)).count <= 392)
        #expect(Date().timeIntervalSince(t) < 2)
        // leaving some out doesn't move the others
        var all = PaintRaster.Dabber(spacing: 7), some = PaintRaster.Dabber(spacing: 7, within: CGRect(x: 100, y: 0, width: 50, height: 300))
        for q in [CGPoint(x: -90, y: 20), CGPoint(x: 130, y: 45), CGPoint(x: 133, y: 47), CGPoint(x: 700, y: 60)] {
            let x = all.add(q).map(\.0).filter { $0.x >= 100 && $0.x <= 150 }, y = some.add(q).map(\.0).filter { $0.x >= 100 && $0.x <= 150 }
            #expect(x.count == y.count && zip(x, y).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1e-6 })
        }
    }

    /// The canvas never grows past what a document can hold (300,000 px): it reopened smaller.
    @Test func theCanvasStopsAtTheLargestDocument() throws {
        let zoo = try ComposeZoo(.legacy)
        var d = PhotonDocument(canvas: zoo.canvas, layers: [try zoo.pixels(), try zoo.pixels(x: 1_000_000, y: -900_000)])
        d = DocumentOps.revealAll(d)
        var board = PhotonDocument(canvas: zoo.canvas, layers: [try zoo.pixels()])
        ArtboardOps.add(CGRect(x: -2_000_000, y: 0, width: 100, height: 100), to: &board)
        for x in [d, board, DocumentOps.resizeCanvas(d, width: 5_000_000, height: 10, anchor: .center), DocumentOps.resizeImage(d, width: 9_000_000, height: 4)] {
            #expect(x.canvas.width <= 300_000 && x.canvas.height <= 300_000)
            #expect(try JSONDecoder().decode(PhotonDocument.self, from: DocumentPackage.encode(x)) == x)
        }
        // what was on the canvas is still on it
        #expect(d.canvasRect.contains(try #require(d.bounds(of: d.layers[0]))))
    }

    /// Delete and Layer Via Cut with nothing selected change nothing.
    @Test func nothingSelectedDoesNothing() throws {
        let zoo = try ComposeZoo(.legacy)
        var l = try zoo.pixels(); l.content.transform?.warp = LayerWarp(style: .flag, bend: 40)
        let d = PhotonDocument(canvas: zoo.canvas, layers: [l])
        for sel in [Mask(base: 0), DocumentSelection.rect(CGRect(x: 200, y: 200, width: 30, height: 30), canvas: d.size)] {
            var x = d
            try DocumentSelection.clear(sel, layer: l.id, in: &x, package: zoo.package)
            #expect(x == d)
            #expect(throws: (any Error).self) { try DocumentSelection.layerVia(cut: true, layer: l.id, selection: sel, in: &x, package: zoo.package) }
            #expect(x == d)
        }
    }

    /// A linked mask belongs to its layer, however far the layer runs past the canvas. (It was
    /// stretched over the part of the layer on the canvas, so it slid as the layer was moved out.)
    @Test(arguments: ["pixels", "photo", "type", "shape", "distorted", "warped"])
    func linkedMasksStayOnLayersPastTheCanvas(_ kind: String) throws {
        var l: DocLayer
        switch kind {
        case "photo": l = try zoo.photo()
        case "type", "shape": l = try #require(try zoo.kinds().first { $0.name == kind }.flatMap { $0.doc.layer($0.layer) })
        default: l = try zoo.pixels()
        }
        l.content.transform = LayerTransform(x: 36, y: 24, scaleX: 2.2, scaleY: 2.2)
        if kind == "distorted" { l.content.transform?.distortion = [4, 0, 0, 5, 0, -3, 2, 0] }
        if kind == "warped" { l.content.transform?.warp = LayerWarp(style: .flag, bend: 30) }
        for shape in [MaskShape.path(.rectangle(CGRect(x: 0.3, y: 0.3, width: 0.5, height: 0.4))), .stroke(ComposeZoo.dab([(0.3, 0.3), (0.7, 0.6)], 0.2)),
                      .raster(id: try zoo.rasterMask(36, 24))] {
            l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, shape)]), linked: true)
            var d = PhotonDocument(canvas: zoo.canvas, layers: [l])
            d.update(l.id) { $0.content.transform?.x = 6; $0.content.transform?.y = 40 }
            // the same document with room all round, cut back to the canvas
            let big = DocumentOps.resizeCanvas(d, width: 372, height: 348, anchor: .center)
            let wide = px(big), W = 372
            var cut: [Float] = []
            for y in 150..<198 { cut += wide[((y * W + 150) * 4)..<((y * W + 222) * 4)] }
            #expect(!ZooPixels.isBlank(cut), "nothing to compare")
            #expect(ZooPixels.mean(px(d), cut) < 0.6, "\(shape): \(ZooPixels.mean(px(d), cut))")
        }
    }
}
