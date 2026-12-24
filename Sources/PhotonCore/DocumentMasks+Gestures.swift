import CoreGraphics
import CoreImage
import Foundation

// The mask gestures of Photoshop's Layers panel as pure operations on a document: drag a mask to
// another layer, Apply Layer Mask (image, pixel, text and shape layers), and selections written into a mask.
// Moving a mask between spaces (link/unlink) is `DocumentMaskOps` (DocumentMaskSpace.swift).

extension DocumentMaskSpace {
    /// A raster's Core Image px (y up, `w`×`h` stretched over the whole space) → canvas px (top-left origin).
    func rasterToCanvas(w: CGFloat, h: CGFloat) -> CGAffineTransform {
        CGAffineTransform(a: size.width / w, b: 0, c: 0, d: -size.height / h, tx: 0, ty: size.height).concatenating(toCanvas)
    }
}

extension DocumentMasks {

    // MARK: - Dragging a mask to another layer

    /// Drag (move) or ⌥-drag (copy) a layer mask or vector mask onto another layer. The mask keeps
    /// its place on the canvas and its link switch; it replaces any mask the target had (the app
    /// asks first). Not onto a Background. Returns false if nothing changed.
    @discardableResult
    public static func transfer(from src: UUID, to dst: UUID, copy: Bool, vector: Bool = false,
                                in doc: inout PhotonDocument, package: DocumentPackage?) throws -> Bool {
        guard src != dst, let s = doc.layer(src), let d = doc.layer(dst), !d.isBackground else { return false }
        if vector {
            guard let vm = s.vectorMask else { return false }
            var to = d
            to.vectorMask = vm                       // its switches, density and feather
            let out = PathEditing.vectorMask(canvasPath: PathEditing.canvasPath(ofVectorMaskOf: s, in: doc) ?? vm.path, for: to, in: doc)
            doc.update(dst) { $0.vectorMask = out }
            if !copy { doc.update(src) { $0.vectorMask = nil } }
        } else {
            guard let lm = s.mask else { return false }
            let from = DocumentMaskSpace(layer: s, in: doc, linked: lm.linked)
            let to = DocumentMaskSpace(layer: d, in: doc, linked: lm.linked)
            // frozen rasters are never rewritten in place, so a copy may share them
            let out = try DocumentMaskOps.convert(lm, from: from, to: to, canvas: doc.size, package: package)
            doc.update(dst) { $0.mask = out }
            if !copy { doc.update(src) { $0.mask = nil } }
        }
        return true
    }

    // MARK: - Selections as masks

    /// A canvas-normalised selection as items of `layer`'s mask (in the mask's own space).
    public static func maskItems(fromSelection sel: Mask, layer: DocLayer, linked: Bool,
                                 in doc: PhotonDocument, package: DocumentPackage?) throws -> Mask {
        let to = DocumentMaskSpace(layer: layer, in: doc, linked: linked)
        var lm = LayerMask(sel)
        lm = try DocumentMaskOps.convert(lm, from: DocumentMaskSpace(canvas: doc.canvas), to: to, canvas: doc.size, package: package)
        return lm.mask
    }

    // MARK: - Apply Layer Mask

    /// Photoshop's Apply Layer Mask needs pixels: image, pixel, text and shape layers (the last
    /// two are rasterised by it). Adjustment, fill and group masks can't be applied.
    public static func canApply(_ l: DocLayer) -> Bool {
        guard l.mask != nil else { return false }
        switch l.content {
        case .image, .paint, .text, .shape: return true
        default: return false
        }
    }

    /// Apply Layer Mask: renders the layer's content × its layer mask into an embedded bitmap (a
    /// pixel layer in the same place, at the resolution the layer shows on the canvas, never above
    /// its own) and drops the mask. Opacity, Fill, blend, styles, the vector mask and clipping stay
    /// on the layer. Returns false when the layer can't take it.
    @discardableResult
    public static func apply(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> Bool {
        // smart filters act on the canvas: they go into the pixels first, so they don't act again on the result
        if let l = doc.layer(id), canApply(l), l.hasActiveSmartFilters { try LayerRasterize.content(id, in: &doc, renderer: renderer) }
        guard let l = doc.layer(id), canApply(l), var lm = l.mask, let t = l.content.transform else { return false }
        let content = DocumentRenderer.contentSize(of: l, in: doc)
        guard content.width >= 1, content.height >= 1 else { return false }
        let own = DocumentMaskSpace(layer: l, in: doc, linked: true)
        let current = DocumentMaskSpace(layer: l, in: doc, linked: lm.linked)
        if readsImage(lm.mask), !isImage(l) || !lm.linked {
            // what it reads (the composite below, or the image on the canvas) is gone in a render of
            // the layer alone: freeze the mask as it is now, in the layer's own space
            guard let m = renderer.maskImage(id, in: doc, scale: 1) else { return false }
            let rid = try reraster(fromCanvas: m, canvas: doc.canvas, to: own, package: renderer.package)
            lm = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: rid))]), linked: true)
        } else {
            lm = try DocumentMaskOps.convert(lm, from: current, to: own, canvas: doc.size, package: renderer.package)
            lm.linked = true
        }
        lm.enabled = true
        // the canvas resolution, never above the layer's own
        let k = min(1, own.scale)
        let W = max(1, Int((content.width * k).rounded())), H = max(1, Int((content.height * k).rounded()))
        let kx = CGFloat(W) / content.width, ky = CGFloat(H) / content.height
        lm.feather *= Double(min(kx, ky) / own.scale)
        var solo = l.ownPixels(filters: false)
        solo.mask = lm
        solo.content.transform = LayerTransform(x: Double(W) / 2, y: Double(H) / 2, scaleX: Double(kx), scaleY: Double(ky))
        var tmp = doc.holding([solo])
        tmp.canvas.width = W; tmp.canvas.height = H
        let img = renderer.render(tmp, scale: 1).keepingInk { $0.cropped(to: CGRect(x: 0, y: 0, width: W, height: H)) }
        guard let cg = renderer.cgImage(img, format: doc.canvas.pixelFormat) else {
            throw DocumentError.unreadable(renderer.package.directory, "couldn't render the masked layer")
        }
        let asset = try renderer.package.addAsset(image: cg, format: doc.canvas.pixelFormat)
        var nt = t
        nt.scaleX = t.scaleX / Double(kx)
        nt.scaleY = t.scaleY / Double(ky)
        doc.update(id) { x in
            x.content = .paint(PaintContent(width: W, height: H, transform: nt, bitmapAssetID: asset))
            x.mask = nil
        }
        return true
    }

    static func isImage(_ l: DocLayer) -> Bool { if case .image = l.content { return true }; return false }

    /// A grey mask on the canvas (Core Image, extent canvas at 100%) frozen into space `b`.
    static func reraster(fromCanvas m: CIImage, canvas: DocCanvas, to b: DocumentMaskSpace, package: DocumentPackage) throws -> String {
        let k = min(1, frozenMaxEdge / max(b.size.width, b.size.height))
        let W = max(1, (b.size.width * k).rounded()), H = max(1, (b.size.height * k).rounded())
        let canvasCI = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(canvas.height))   // CI px ↔ top-left px
        let t = canvasCI.concatenating(b.rasterToCanvas(w: W, h: H).inverted())
        let out = m.clampedToExtent().transformed(by: t).cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
        return try package.freezeMask(out)
    }
}
