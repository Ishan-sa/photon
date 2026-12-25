import CoreGraphics
import CoreImage
import Foundation

// Photoshop's Background has no transparency: what is cut from it, and what the canvas grows round it, takes a
// colour (the background colour, or Canvas Size's “Canvas extension color”). A Background of pixels keeps that in
// its own pixels. A photo opened as the Background stays the photo it is, still editable, with the colour in
// `DocLayer.backgroundFills` over it. Made an ordinary layer, such a Background becomes pixels, as in Photoshop.

extension DocLayer {
    /// The Background as it is: nothing masks it, so a hole in it takes a colour.
    public var takesBackgroundColor: Bool {
        guard isBackground, mask == nil, !locks.all else { return false }
        switch content {
        case .image: return true
        case .paint: return locks.canPaint
        case .fill: return isPlainBackground
        default: return false
        }
    }
}

extension DocumentLayerOps {
    /// Fills `area` (canvas-normalised) of the Background `id` with `color`; it stays the Background. False, and
    /// nothing done, for any other layer.
    @discardableResult
    public static func fillBackground(_ area: Mask, color: RGB, layer id: UUID, in d: inout PhotonDocument, package: DocumentPackage) throws -> Bool {
        guard let l = d.layer(id), l.takesBackgroundColor else { return false }
        if case .image = l.content {
            d.update(id) { $0.backgroundFills = ($0.backgroundFills ?? []) + [PaintFill(color: color, area: area)] }
        } else {
            _ = try DocumentSelection.paintFill(area, color: color, opacity: 1, layer: id, in: &d, package: package, preserveTransparency: true)
        }
        return true
    }

    /// `d` is `old` after `remap` (Canvas Size, a crop past the picture, an arbitrary rotation, Reveal All): where
    /// the canvas reaches past the old one, the Background takes `color`. `renderer` lets a Background of pixels
    /// have its new canvas in its own pixels, so that it can be painted there.
    public static func extendBackground(in d: inout PhotonDocument, after remap: CanvasRemap, color: RGB, renderer: DocumentRenderer? = nil) throws {
        guard let l = d.layers.first, l.isBackground, l.mask == nil, let new = extensionFills(remap, color: color) else { return }
        func fills(_ over: [PaintFill]?) -> [PaintFill] { (over ?? []) + new }
        switch l.content {
        case .image:
            d.update(l.id) { $0.backgroundFills = fills($0.backgroundFills) }
        case .fill(let f):
            guard case .solid(let own) = f.kind, own != color else { return }
            paintableBackground(l.id, in: &d)
            d.update(l.id) { x in
                guard case .paint(var p) = x.content else { return }
                p.items += fills(nil).map { .fill($0) }
                x.content = .paint(p)
            }
        case .paint:
            guard let renderer, let now = d.layer(l.id), case .paint(var p) = makePixelLayer(in: d).content else {
                d.update(l.id) { $0.backgroundFills = fills($0.backgroundFills) }
                return
            }
            // the old pixels on a sheet of the new size, then the colour as paint
            var alone = d
            alone.layers = [plain(now)]
            p.bitmapAssetID = try renderAsset(alone, ids: nil, renderer: renderer)
            p.items = fills(nil).map { .fill($0) }
            d.update(l.id) { $0.content = .paint(p); $0.backgroundFills = nil }
        default: return
        }
    }

    /// What `extendBackground` puts on the Background: the colour outside the old canvas, then behind whatever soft
    /// edge that was left with; nil when the old canvas covers the new one.
    static func extensionFills(_ remap: CanvasRemap, color: RGB) -> [PaintFill]? {
        guard let outside = outside(remap) else { return nil }
        var under = PaintFill(color: color, area: DocumentSelection.all)
        under.behind = true
        return [PaintFill(color: color, area: outside), under]
    }

    /// Where the new canvas isn't the old one (new canvas-normalised); nil when the old one covers it.
    static func outside(_ r: CanvasRemap) -> Mask? {
        let old = CGRect(origin: .zero, size: r.oldSize), new = CGRect(origin: .zero, size: r.newSize), back = r.map.inverted()
        let seen = [CGPoint(x: new.minX, y: new.minY), CGPoint(x: new.maxX, y: new.minY), CGPoint(x: new.maxX, y: new.maxY), CGPoint(x: new.minX, y: new.maxY)]
        if seen.allSatisfy({ old.insetBy(dx: -0.01, dy: -0.01).contains($0.applying(back)) }) { return nil }
        let quad = [CGPoint(x: old.minX, y: old.minY), CGPoint(x: old.maxX, y: old.minY), CGPoint(x: old.maxX, y: old.maxY), CGPoint(x: old.minX, y: old.maxY)]
        return DocumentSelection.inverse(DocumentSelection.polygon(quad.map { $0.applying(r.map) }, canvas: r.newSize))
    }

    /// Backgrounds with colour over them that aren't the Background any more: pixels from here on, so that the
    /// colour moves, turns and goes with them.
    public static func settleBackgroundFills(in d: inout PhotonDocument, renderer: DocumentRenderer) throws {
        for l in d.allLayers where l.backgroundFills != nil && !l.isBackground {
            guard case .paint(var p) = makePixelLayer(in: d).content else { continue }
            var alone = d
            alone.layers = [plain(l)]
            p.bitmapAssetID = try renderAsset(alone, ids: nil, renderer: renderer)
            var n = try DocumentPixelMove.replacingContent(l, with: .paint(p), in: d, package: renderer.package)
            n.backgroundFills = nil
            d.update(l.id) { $0 = n }
        }
    }

    /// The layer's own pixels, colour included, and nothing done to them.
    private static func plain(_ l: DocLayer) -> DocLayer {
        var x = DocLayer(l.content, name: l.name)
        x.backgroundFills = l.backgroundFills
        return x
    }
}

extension DocumentRenderPass {
    /// A Background's colour over its content, on the canvas.
    func filled(_ l: DocLayer, _ c: Content) -> Content {
        guard let fills = l.backgroundFills, !fills.isEmpty else { return c }
        var out = c, img = c.placed.composited(over: clear)
        for f in fills {
            let n = numbers(f.color), solid = DocKernels.constant(n.r, n.g, n.b, extent: canvas)
            if f.behind == true { img = img.composited(over: solid).cropped(to: canvas); continue }
            let m = MaskRenderer.render(f.area, base: CIImage(color: .black).cropped(to: canvas), subject: nil, rasters: r.maskLoader)
            img = DocKernels.mix(img, solid, mask: m, opacity: f.opacity, extent: canvas)
        }
        out.placed = img
        return out
    }
}
