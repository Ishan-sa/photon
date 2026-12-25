import CoreGraphics
import CoreImage
import Foundation

// A layer mask worked on as a channel. The tools that change an alpha channel's greys (Dodge, Blur,
// the Clone Stamp, filters, Free Transform…) change a layer mask's the same way: a copy of the
// document gets the mask as an alpha channel with the layer's id, the tool runs on that, and what
// comes out takes the mask's place.

extension DocumentMasks {
    /// The document with `id`'s mask as it was painted: on, without its Feather and Density (they
    /// stay settings of the mask), and with the layer and its groups showing.
    static func bare(_ id: UUID, in doc: PhotonDocument) -> PhotonDocument {
        var d = doc
        for g in doc.allLayers where g.id == id || PhotonDocument(canvas: doc.canvas, layers: g.children).layer(id) != nil {
            d.update(g.id) { $0.visible = true }
        }
        d.update(id) { l in l.mask?.enabled = true; l.mask?.feather = 0; l.mask?.mask.density = 1 }
        return d
    }

    /// `l`'s mask with the canvas-sized greys `raster` (in the package's masks/) in its place. What
    /// the mask holds outside the canvas stays, and so do its link, Feather and Density.
    static func replacing(_ l: DocLayer, with raster: String, in doc: PhotonDocument, package: DocumentPackage) throws -> LayerMask {
        var lm = l.mask ?? LayerMask(linked: true)
        let picture = Mask(base: 0, items: [MaskItem(.add, .raster(id: raster))])
        let space = DocumentMaskSpace(layer: l, in: doc, linked: lm.linked)
        let density = lm.mask.density
        var new = try maskItems(fromSelection: picture, layer: l, linked: lm.linked, in: doc, package: package)
        let reach = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)].map(space.canvasPoint)
        let inside = doc.canvasRect.insetBy(dx: -0.01, dy: -0.01)
        if !space.isCanvas, space.warp != nil || !reach.allSatisfy(inside.contains) {
            // the old mask, the canvas cut out of it, then the canvas's new greys
            let hole = MaskItem(.subtract, space.shape(canvasPath: .rectangle(doc.canvasRect)))
            var old = lm.mask.withoutInvert
            // an earlier edit with the layer in the same place: its hole and greys go
            if old.items.count > 1, old.items[old.items.count - 2] == hole { old.items.removeLast(2) }
            new = Mask(base: old.base, items: old.items + [hole] + new.items)
        } else if outside(lm.mask) {
            // past the canvas's edges it holds what it held there (white after Reveal All)
            new = Mask(base: 1, items: [MaskItem(.subtract, space.shape(canvasPath: .rectangle(doc.canvasRect)))] + new.items)
        }
        new.density = density
        lm.mask = new
        let used = Set(DocumentSelection.rasterIDs(new))
        lm.recipes = lm.recipes.filter { used.contains($0.key) }
        return lm
    }
}

extension DocumentChannels {
    /// Layer `id`'s mask on the canvas, `width` × `height`, as it was painted (`DocumentMasks.bare`).
    public static func maskPicture(of id: UUID, in doc: PhotonDocument, width: Int, height: Int, renderer: DocumentRenderer) -> SelectionBitmap? {
        guard doc.layer(id)?.mask != nil, let m = renderer.maskImage(id, in: DocumentMasks.bare(id, in: doc), scale: CGFloat(width) / CGFloat(max(doc.canvas.width, 1))) else { return nil }
        return SelectionBitmap(m.clampedToExtent().cropped(to: CGRect(x: 0, y: 0, width: width, height: height)), width: width, height: height,
                               deep: doc.canvas.deepMasks)
    }

    /// `base` with an edit that is under way on it, for the canvas.
    public static func livePicture(_ base: CIImage, _ live: ChannelLive, of id: UUID, width: Int, height: Int, package: DocumentPackage) -> SelectionBitmap? {
        edited(base, live, of: id, width: width, height: height, package: package).map { SelectionBitmap($0, width: width, height: height) }
    }

    /// A copy of the document with layer `id`'s mask as an alpha channel, whose id is the layer's.
    public static func withMask(of id: UUID, in doc: PhotonDocument, renderer: DocumentRenderer) throws -> PhotonDocument {
        try withMask(of: id, in: doc, renderer: renderer) { try DocumentSelection.freeze($0, into: renderer.package) }
    }

    private static func withMask(of id: UUID, in doc: PhotonDocument, renderer: DocumentRenderer, store: (SelectionBitmap) throws -> String) throws -> PhotonDocument {
        guard let l = doc.layer(id) else { throw ChannelError.missing }
        guard l.mask != nil, let m = renderer.maskImage(id, in: DocumentMasks.bare(id, in: doc), scale: 1) else { throw ApplyImage.Failure.noMask(l.name) }
        let grey = SelectionBitmap(m, width: doc.canvas.width, height: doc.canvas.height, deep: doc.canvas.deepMasks)
        var s = NamedSelection(name: "\(l.name) Mask", mask: Mask(base: 0, items: [MaskItem(.add, .raster(id: try store(grey)))]))
        s.id = id
        var d = doc
        d.savedSelections.append(s)
        return d
    }

    /// Puts the channel of `edited` (made by `withMask`) back as the layer's mask.
    public static func putMask(of id: UUID, from edited: PhotonDocument, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id), let s = edited.alpha(id) else { throw ChannelError.missing }
        if l.locks.all { throw PixelAdjustError.locked(l.name) }
        let raster: String
        if s.mask.base == 0, !s.mask.invert, s.mask.density == 1, s.mask.items.count == 1, let i = s.mask.items.first, i.op == .add, !i.inverted,
           case .raster(let r) = i.shape, !MaskRaster.isLive(r) { raster = r } else {
            raster = try DocumentSelection.freeze(values(s, in: doc, package: renderer.package), into: renderer.package)
        }
        let new = try DocumentMasks.replacing(l, with: raster, in: doc, package: renderer.package)
        doc.update(id) { $0.mask = new }
    }

    /// Runs an edit made for an alpha channel on a layer's mask. `body` gets the channel's id.
    public static func onMask(of id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer, _ body: (UUID, inout PhotonDocument) throws -> Void) throws {
        if let l = doc.layer(id), l.locks.all { throw PixelAdjustError.locked(l.name) }
        // the mask as it is stays in memory: only what comes out is written
        var pin: String?
        defer { if let pin { MaskRaster.unpin(pin, in: renderer.package) } }
        let before = try withMask(of: id, in: doc, renderer: renderer) { grey in
            let p = MaskRaster.pin(grey.ciImage, in: renderer.package)
            pin = p
            return p
        }
        var d = before
        try body(id, &d)
        guard d.alpha(id) != before.alpha(id) else { return }
        try putMask(of: id, from: d, in: &doc, renderer: renderer)
    }
}
