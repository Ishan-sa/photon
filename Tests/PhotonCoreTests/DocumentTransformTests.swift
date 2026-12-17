import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Maths behind Move, Free Transform and the Image menu: corners land where they should.
struct DocumentTransformTests {
    let canvas = DocCanvas(width: 400, height: 300)

    /// A 100×50 image whose top-left corner sits at (x, y) on the canvas.
    func image(at x: Double, _ y: Double, w: Int = 100, h: Int = 50, name: String = "Image") -> DocLayer {
        DocLayer(.image(ImageContent(assetID: "a.jpg", pixelWidth: w, pixelHeight: h,
                                     transform: LayerTransform(x: x + Double(w) / 2, y: y + Double(h) / 2))), name: name)
    }

    func doc(_ layers: [DocLayer]) -> PhotonDocument { PhotonDocument(canvas: canvas, layers: layers) }

    func close(_ a: CGPoint, _ b: CGPoint, _ tol: CGFloat = 1e-6) -> Bool { abs(a.x - b.x) < tol && abs(a.y - b.y) < tol }
    func close(_ a: CGRect, _ b: CGRect, _ tol: CGFloat = 1e-6) -> Bool {
        abs(a.minX - b.minX) < tol && abs(a.minY - b.minY) < tol && abs(a.width - b.width) < tol && abs(a.height - b.height) < tol
    }
    func close(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) < tol }

    func cornerSet(_ d: PhotonDocument, _ i: Int = 0) -> [CGPoint] { d.corners(of: d.layers[i])! }

    // MARK: LayerTransform

    @Test func applyingAMoveMovesTheCentre() {
        let t = LayerTransform(x: 10, y: 20, scaleX: 2, scaleY: 3, rotation: 30)
        let u = t.applying(CGAffineTransform(translationX: 5, y: -7))
        #expect(close(u.x, 15) && close(u.y, 13) && close(u.scaleX, 2) && close(u.scaleY, 3) && close(u.rotation, 30))
    }

    @Test func flipsStayFlipsNotHalfTurns() {
        let t = LayerTransform(x: 0, y: 0)
        let h = t.applying(CGAffineTransform(scaleX: -1, y: 1))
        #expect(close(h.scaleX, -1) && close(h.scaleY, 1) && close(h.rotation, 0))
        let v = t.applying(CGAffineTransform(scaleX: 1, y: -1))
        #expect(close(v.scaleX, 1) && close(v.scaleY, -1) && close(v.rotation, 0))
        // flipping twice is back to normal
        let back = h.applying(CGAffineTransform(scaleX: -1, y: 1))
        #expect(close(back.scaleX, 1) && close(back.scaleY, 1) && close(back.rotation, 0))
    }

    @Test func applyingMatchesTheAffineForAnyMap() {
        let t = LayerTransform(x: 120, y: 80, scaleX: -0.5, scaleY: 1.5, rotation: 37)
        let size = CGSize(width: 200, height: 100)
        let m = CGAffineTransform(rotationAngle: 0.7).concatenating(CGAffineTransform(scaleX: -1, y: 1)).translatedBy(x: 30, y: 9)
        let expected = t.corners(content: size).map { $0.applying(m) }
        let got = t.applying(m).corners(content: size)
        for (a, b) in zip(expected, got) { #expect(close(a, b, 1e-6)) }
    }

    // MARK: Rotate Canvas

    @Test func quarterTurnClockwiseMovesCornersAndSwapsSize() {
        let d = DocumentOps.rotateCanvas(doc([image(at: 0, 0)]), quarterTurns: 1)
        #expect(d.canvas.width == 300 && d.canvas.height == 400)
        // the top-left 100×50 block ends up at the top-right, standing 50 wide and 100 tall
        #expect(close(d.bounds(of: d.layers[0])!, CGRect(x: 250, y: 0, width: 50, height: 100)))
        #expect(close(d.layers[0].content.transform!.rotation, 90))
        // its old top-left corner is now the top-right
        #expect(close(cornerSet(d)[0], CGPoint(x: 300, y: 0)))
    }

    @Test func quarterTurnsCounterClockwiseAndHalfTurn() {
        let ccw = DocumentOps.rotateCanvas(doc([image(at: 0, 0)]), quarterTurns: 3)
        #expect(close(ccw.bounds(of: ccw.layers[0])!, CGRect(x: 0, y: 300, width: 50, height: 100)))
        let half = DocumentOps.rotateCanvas(doc([image(at: 0, 0)]), quarterTurns: 2)
        #expect(half.canvas.width == 400 && half.canvas.height == 300)
        #expect(close(half.bounds(of: half.layers[0])!, CGRect(x: 300, y: 250, width: 100, height: 50)))
    }

    @Test func fourTurnsAndThereAndBackAreIdentity() {
        let d0 = doc([image(at: 13, 27)])
        var d = d0
        for _ in 0..<4 { d = DocumentOps.rotateCanvas(d, quarterTurns: 1) }
        #expect(d.canvas == d0.canvas)
        for (a, b) in zip(cornerSet(d), cornerSet(d0)) { #expect(close(a, b, 1e-6)) }
        let back = DocumentOps.rotateCanvas(DocumentOps.rotateCanvas(d0, quarterTurns: 1), quarterTurns: 3)
        #expect(close(back.layers[0].content.transform!.rotation, 0))
        for (a, b) in zip(cornerSet(back), cornerSet(d0)) { #expect(close(a, b, 1e-6)) }
    }

    @Test func flipCanvasMirrorsLayers() {
        let h = DocumentOps.rotateCanvas(doc([image(at: 0, 0)]), quarterTurns: 0, flipHorizontal: true)
        #expect(close(h.bounds(of: h.layers[0])!, CGRect(x: 300, y: 0, width: 100, height: 50)))
        #expect(h.layers[0].content.transform!.scaleX < 0)
        #expect(close(cornerSet(h)[0], CGPoint(x: 400, y: 0)))   // old top-left is now top-right
        let v = DocumentOps.rotateCanvas(doc([image(at: 0, 0)]), quarterTurns: 0, flipVertical: true)
        #expect(close(v.bounds(of: v.layers[0])!, CGRect(x: 0, y: 250, width: 100, height: 50)))
        #expect(v.layers[0].content.transform!.scaleY < 0)
    }

    @Test func rotateCanvasConvertsCanvasSpaceThingsOnly() {
        var img = image(at: 0, 0)
        img.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .radial(cx: 0.25, cy: 0.5, rx: 0.1, ry: 0.2, feather: 0))]))
        var unlinked = image(at: 0, 0, name: "Unlinked")
        unlinked.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .radial(cx: 0.25, cy: 0.5, rx: 0.1, ry: 0.2, feather: 0))]), linked: false)
        unlinked.vectorMask = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 100, height: 50)))
        unlinked.vectorMask?.linked = false
        var adj = DocLayer(.adjustment(.invert))
        adj.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0, y1: 0.5, x2: 1, y2: 0.5))]))
        var d0 = doc([img, unlinked, adj])
        d0.guides = [DocGuide(vertical: true, position: 100)]
        let d = DocumentOps.rotateCanvas(d0, quarterTurns: 1)

        // linked mask on a placed layer: untouched (it turns with the layer)
        #expect(d.layers[0].mask == img.mask)
        // unlinked mask: centre (100, 150) px → (150, 100) on the 300×400 canvas; radii swap
        guard case .radial(let cx, let cy, let rx, let ry, _) = d.layers[1].mask!.mask.items[0].shape else { Issue.record("shape"); return }
        #expect(close(cx, 0.5) && close(cy, 0.25))
        #expect(close(rx * 300, 0.2 * 300) && close(ry * 400, 0.1 * 400))
        // unlinked vector mask in canvas px
        #expect(close(d.layers[1].vectorMask!.path.bounds, CGRect(x: 250, y: 0, width: 50, height: 100)))
        // adjustment layer masks are canvas space: left→right becomes top→bottom
        guard case .linear(let x1, let y1, let x2, let y2) = d.layers[2].mask!.mask.items[0].shape else { Issue.record("shape"); return }
        #expect(close(x1, 0.5) && close(y1, 0) && close(x2, 0.5) && close(y2, 1))
        // a vertical guide at x=100 becomes a horizontal one at y=100
        #expect(d.guides == [DocGuide(vertical: false, position: 100)])
    }

    @Test func gradientFillAngleTurnsWithTheCanvas() {
        var g = GradientFill(); g.angle = 90
        let d = DocumentOps.rotateCanvas(doc([DocLayer(.fill(FillContent(.gradient(g))))]), quarterTurns: 1)
        guard case .fill(let f) = d.layers[0].content, case .gradient(let g2) = f.kind else { Issue.record("fill"); return }
        #expect(close(g2.angle, 0))   // bottom→top becomes left→right
        let flipped = DocumentOps.rotateCanvas(doc([DocLayer(.fill(FillContent(.gradient(GradientFill()))))]), quarterTurns: 0, flipVertical: true)
        guard case .fill(let f3) = flipped.layers[0].content, case .gradient(let g3) = f3.kind else { Issue.record("fill"); return }
        #expect(close(g3.angle, -90))
    }

    @Test func retouchStrokesTurnWithTheCanvas() {
        let s = RetouchStroke(heal: false, stroke: BrushStroke(points: [CurvePoint(0.25, 0.5)], size: 0.1), dx: 0.1, dy: 0)
        let d = DocumentOps.rotateCanvas(doc([DocLayer(.adjustment(.retouch(Retouch(strokes: [s]))))]), quarterTurns: 1)
        guard case .adjustment(.retouch(let r)) = d.layers[0].content else { Issue.record("retouch"); return }
        let t = r.strokes[0]
        #expect(close(t.stroke.points[0].x, 0.5) && close(t.stroke.points[0].y, 0.25))
        #expect(close(t.stroke.size * 300, 0.1 * 400))   // same diameter in px
        #expect(close(t.dx, 0) && close(t.dy * 400, 40))   // 40 px right becomes 40 px down
    }

    // MARK: Canvas Size

    @Test func canvasSizeKeepsLayersRelativeToTheAnchor() {
        let d0 = doc([image(at: 10, 20)])
        let c = DocumentOps.resizeCanvas(d0, width: 600, height: 500, anchor: .center)
        #expect(c.canvas.width == 600 && c.canvas.height == 500)
        #expect(close(c.bounds(of: c.layers[0])!, CGRect(x: 110, y: 120, width: 100, height: 50)))
        let tl = DocumentOps.resizeCanvas(d0, width: 600, height: 500, anchor: .topLeft)
        #expect(close(tl.bounds(of: tl.layers[0])!, CGRect(x: 10, y: 20, width: 100, height: 50)))
        let br = DocumentOps.resizeCanvas(d0, width: 300, height: 200, anchor: .bottomRight)
        #expect(close(br.bounds(of: br.layers[0])!, CGRect(x: -90, y: -80, width: 100, height: 50)))
    }

    @Test func canvasSizeConvertsUnlinkedMasksAndKeepsLinkedOnes() {
        var l = image(at: 0, 0)
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .radial(cx: 0.5, cy: 0.5, rx: 0.1, ry: 0.1, feather: 0))]), linked: false)
        var sel = NamedSelection(name: "s", mask: Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 1, height: 1))))]))
        sel.name = "All"
        var d0 = doc([l]); d0.savedSelections = [sel]
        let d = DocumentOps.resizeCanvas(d0, width: 800, height: 300, anchor: .left)
        guard case .radial(let cx, let cy, let rx, _, _) = d.layers[0].mask!.mask.items[0].shape else { Issue.record("shape"); return }
        #expect(close(cx, 0.25) && close(cy, 0.5) && close(rx, 0.05))
        guard case .path(let p) = d.savedSelections[0].mask.items[0].shape else { Issue.record("path"); return }
        #expect(close(p.bounds, CGRect(x: 0, y: 0, width: 0.5, height: 1)))
    }

    // MARK: Crop

    @Test func cropMovesLayersAndShrinksTheCanvas() {
        let d = DocumentOps.crop(doc([image(at: 100, 50)]), to: CGRect(x: 100, y: 50, width: 200, height: 100))
        #expect(d.canvas.width == 200 && d.canvas.height == 100)
        #expect(close(d.bounds(of: d.layers[0])!, CGRect(x: 0, y: 0, width: 100, height: 50)))
    }

    @Test func rotatedCropMakesTheTurnedBoxUpright() {
        let rect = CGRect(x: 100, y: 75, width: 200, height: 150)
        let angle = 30.0
        let remap = DocumentOps.cropRemap(doc([]), to: rect, angle: angle)
        // the turned box's corners land on the new canvas's corners
        let box = CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: angle * .pi / 180)
        let local = [CGPoint(x: -100, y: -75), CGPoint(x: 100, y: -75), CGPoint(x: 100, y: 75), CGPoint(x: -100, y: 75)]
        let expected = [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 0), CGPoint(x: 200, y: 150), CGPoint(x: 0, y: 150)]
        for (l, e) in zip(local, expected) { #expect(close(remap.point(l.applying(box)), e, 1e-6)) }
        // and a layer turns the other way
        let d = DocumentOps.crop(doc([image(at: 0, 0)]), to: rect, angle: angle)
        #expect(close(d.layers[0].content.transform!.rotation, -30))
    }

    // MARK: Image Size

    @Test func imageSizeScalesEverything() {
        var shape = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 40, height: 20)),
                                                 live: .rectangle(width: 40, height: 20, radii: [2, 2, 2, 2]),
                                                 transform: LayerTransform(x: 220, y: 110))))
        shape.styles = [.dropShadow(StyleShadow())]
        var text = DocLayer(.text(TextContent(runs: [TextRun("Hi")], transform: LayerTransform(x: 50, y: 250))))
        text.vectorMask = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 10)))
        text.vectorMask?.linked = false
        let paint = DocLayer(.paint(PaintContent(width: 400, height: 300, transform: .centred(in: canvas))))
        var d0 = doc([paint, image(at: 10, 20), shape, text])
        d0.guides = [DocGuide(vertical: true, position: 100)]
        d0.canvas.ppi = 240
        let d = DocumentOps.resizeImage(d0, width: 800, height: 600)
        #expect(d.canvas.width == 800 && d.canvas.height == 600 && d.canvas.ppi == 240)
        // paint layers grow their own pixels, staying at 100%
        guard case .paint(let p) = d.layers[0].content else { Issue.record("paint"); return }
        #expect(p.width == 800 && p.height == 600 && close(p.transform.scaleX, 1) && close(p.transform.x, 400))
        // images scale their placement
        #expect(close(d.bounds(of: d.layers[1])!, CGRect(x: 20, y: 40, width: 200, height: 100)))
        // shapes scale their path, keep 100% and land on the same spot
        guard case .shape(let s) = d.layers[2].content else { Issue.record("shape"); return }
        #expect(close(s.path.bounds, CGRect(x: 0, y: 0, width: 80, height: 40)) && close(s.transform.scaleX, 1))
        #expect(s.live == .rectangle(width: 80, height: 40, radii: [4, 4, 4, 4]))
        #expect(close(d.bounds(of: d.layers[2])!, CGRect(x: 400, y: 200, width: 80, height: 40)))
        guard case .dropShadow(let sh) = d.layers[2].styles[0] else { Issue.record("style"); return }
        #expect(close(sh.distance, 10) && close(sh.size, 10))
        // type size doubles; unlinked vector masks are canvas px
        guard case .text(let t) = d.layers[3].content else { Issue.record("text"); return }
        #expect(close(t.runs[0].size, 72) && close(t.transform.x, 100) && close(t.transform.scaleX, 1))
        #expect(close(d.layers[3].vectorMask!.path.bounds, CGRect(x: 0, y: 0, width: 20, height: 20)))
        #expect(d.guides == [DocGuide(vertical: true, position: 200)])
    }

    @Test func imageSizeNonUniformStretchesUnrotatedLayersExactly() {
        let d = DocumentOps.resizeImage(doc([image(at: 100, 100)]), width: 800, height: 300)
        #expect(close(d.bounds(of: d.layers[0])!, CGRect(x: 200, y: 100, width: 200, height: 50)))
        #expect(close(d.layers[0].content.transform!.scaleX, 2) && close(d.layers[0].content.transform!.scaleY, 1))
    }

    // MARK: Reveal All

    @Test func revealAllGrowsTheCanvasToFitLayers() {
        let d = DocumentOps.revealAll(doc([image(at: -50, 280)]))
        #expect(d.canvas.width == 450 && d.canvas.height == 330)
        #expect(close(d.bounds(of: d.layers[0])!, CGRect(x: 0, y: 280, width: 100, height: 50)))
        let inside = doc([image(at: 0, 0)])
        #expect(DocumentOps.revealAll(inside) == inside)
    }

    // MARK: Trim

    @Test func contentBoundsFindsOpaquePixels() {
        let ctx = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        // CG is y-up: a rect 5 px from the left, 4 px from the *top*, 10×6
        ctx.fill(CGRect(x: 5, y: 30 - 4 - 6, width: 10, height: 6))
        let r = DocumentOps.contentBounds(ctx.makeImage()!)
        #expect(r == CGRect(x: 5, y: 4, width: 10, height: 6))
        // top-left colour: on a white image, the red block is what's left
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 20, y: 0, width: 5, height: 5))   // bottom rows
        #expect(DocumentOps.contentBounds(ctx.makeImage()!, basis: .topLeftColor) == CGRect(x: 20, y: 25, width: 5, height: 5))
        #expect(DocumentOps.contentBounds(ctx.makeImage()!, basis: .transparent) == CGRect(x: 0, y: 0, width: 40, height: 30))
    }

    // MARK: Moving, hit-testing, align

    @Test func hitTestPicksTheTopmostVisibleLayer() {
        let bottom = image(at: 0, 0, w: 200, h: 200, name: "Bottom")
        let top = image(at: 50, 50, name: "Top")
        var hidden = image(at: 0, 0, w: 400, h: 300, name: "Hidden"); hidden.visible = false
        let group = DocLayer(.group(GroupContent(children: [top])), name: "Group")
        let d = doc([bottom, group, hidden, DocLayer(.adjustment(.invert))])
        #expect(d.hitTest(CGPoint(x: 60, y: 60)) == top.id)
        #expect(d.hitTest(CGPoint(x: 10, y: 10)) == bottom.id)
        #expect(d.hitTest(CGPoint(x: 390, y: 290)) == nil)
        // rotated layers hit inside their turned box only
        var turned = image(at: 150, 150, w: 100, h: 10)
        turned.content.transform?.rotation = 90
        let d2 = doc([turned])
        #expect(d2.hitTest(CGPoint(x: 200, y: 110)) == turned.id)
        #expect(d2.hitTest(CGPoint(x: 160, y: 155)) == nil)
    }

    @Test func movableLayersGoIntoGroupsAndSkipLocks() {
        var locked = image(at: 0, 0, name: "Locked"); locked.locks.position = true
        let free = image(at: 0, 0, name: "Free")
        var bg = image(at: 0, 0, name: "Background"); bg.isBackground = true
        let group = DocLayer(.group(GroupContent(children: [free, locked, DocLayer(.adjustment(.invert))])))
        let d = doc([bg, group])
        #expect(d.movableLayers(for: [group.id, bg.id]) == [free.id])
        #expect(d.bounds(of: group) == CGRect(x: 0, y: 0, width: 100, height: 50))
    }

    @Test func alignAndDistribute() {
        let a = (id: UUID(), bounds: CGRect(x: 10, y: 0, width: 20, height: 20))
        let b = (id: UUID(), bounds: CGRect(x: 50, y: 30, width: 40, height: 20))
        let left = LayerArrange.align([a, b], to: .left, canvas: CGRect(x: 0, y: 0, width: 400, height: 300))
        #expect(left[a.id] == .zero && left[b.id] == CGPoint(x: -40, y: 0))
        let bottom = LayerArrange.align([a, b], to: .bottom, canvas: .zero)
        #expect(bottom[a.id] == CGPoint(x: 0, y: 30) && bottom[b.id] == .zero)
        // alone: to the canvas
        let centre = LayerArrange.align([a], to: .horizontalCenter, canvas: CGRect(x: 0, y: 0, width: 400, height: 300))
        #expect(centre[a.id] == CGPoint(x: 180, y: 0))
        let c = (id: UUID(), bounds: CGRect(x: 200, y: 0, width: 10, height: 10))
        let dist = LayerArrange.distribute([c, a, b], by: .left)
        #expect(dist[a.id] == .zero && dist[c.id] == .zero && dist[b.id] == CGPoint(x: 55, y: 0))   // 10, 105, 200
        #expect(LayerArrange.distribute([a, b], by: .left).isEmpty)
    }
}
