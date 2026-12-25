import CoreGraphics
import CoreImage
import Foundation

/// The content-aware features on a document: what they read (the composite up to the active
/// layer) and where results go (a masked pixel layer, the Retouch layer, a new pixel layer).
/// Shared by the app and photon-cli / photon-mcp.
public enum ContentAwareDocument {
    /// Layers the content-aware tools see: everything up to and including `active` (all when nil).
    public static func visibleIDs(upTo active: UUID?, in doc: PhotonDocument) -> Set<UUID> {
        let all = doc.allLayers
        guard let a = active, let i = all.firstIndex(where: { $0.id == a }) else { return Set(all.map(\.id)) }
        return Set(all[...i].map(\.id))
    }

    /// The canvas as the tools sample it.
    public static func composite(_ doc: PhotonDocument, upTo active: UUID?, renderer: DocumentRenderer) -> CIImage {
        renderer.render(doc, layers: visibleIDs(upTo: active, in: doc), scale: 1)
            .keepingInk { $0.cropped(to: CGRect(x: 0, y: 0, width: doc.canvas.width, height: doc.canvas.height)) }
    }

    /// The selection as a canvas-sized grey image.
    public static func selectionImage(_ sel: Mask, doc: PhotonDocument, package: DocumentPackage) -> CIImage {
        DocumentSelection.image(sel, width: doc.canvas.width, height: doc.canvas.height, rasters: DocumentSelection.rasters(package))
    }

    /// A patch placed on the canvas (Core Image coordinates).
    public static func placed(_ p: ContentAwarePatch, canvas: DocCanvas) -> CIImage {
        p.image.ciKeepingInk().keepingInk { img in
            img.transformed(by: CGAffineTransform(scaleX: p.box.width / img.extent.width, y: p.box.height / img.extent.height))
                .transformed(by: CGAffineTransform(translationX: p.box.minX, y: CGFloat(canvas.height) - p.box.maxY))
        }
    }

    static func isAdjustment(_ l: DocLayer) -> Bool { if case .adjustment = l.content { return true }; return false }

    static func canvasRect(_ d: PhotonDocument) -> CGRect { CGRect(x: 0, y: 0, width: d.canvas.width, height: d.canvas.height) }

    /// A canvas-sized pixel layer holding `img` (Core Image, canvas coordinates).
    static func bitmapLayer(_ img: CIImage, name: String, in d: PhotonDocument, renderer: DocumentRenderer) throws -> DocLayer {
        // over a clear canvas, so the bitmap is canvas-sized whatever the result's own extent
        let full = img.keepingInk { $0.composited(over: CIImage(color: .clear).cropped(to: canvasRect(d))).cropped(to: canvasRect(d)) }
        guard let cg = renderer.cgImage(full, format: d.canvas.pixelFormat) else {
            throw DocumentError.unreadable(renderer.package.directory, "couldn't render the content-aware result")
        }
        let asset = try renderer.package.addAsset(image: cg, format: d.canvas.pixelFormat)
        return DocumentLayerOps.bitmapLayer(asset: asset, name: d.uniqueName(name), canvas: d.canvas)
    }

    // MARK: Content-Aware Fill output

    /// Puts a Content-Aware Fill result where `output` says: a new layer (the fill, masked by the
    /// selection), the active pixel layer, or a duplicate of the active layer with the fill
    /// baked in. Returns the layer that took it.
    @discardableResult
    public static func applyFill(_ patch: ContentAwarePatch, selection sel: Mask, output: ContentAwareFillSettings.Output,
                                 active: UUID?, in d: inout PhotonDocument, renderer: DocumentRenderer, name: String = "Content-Aware Fill") throws -> UUID {
        let placedFill = placed(patch, canvas: d.canvas)
        let pkg = renderer.package
        if output != .newLayer, let a = active, let l = d.layer(a), !l.isGroup, !isAdjustment(l) {
            // Current Layer bakes into a pixel layer; anything else (a smart object…) gets a duplicate
            var intoCurrent = false
            if output == .currentLayer, case .paint = l.content, l.locks.canPaint { intoCurrent = true }
            // the layer's own pixels with the fill in them; its masks, styles, opacity… stay on it
            let frame = LayerBaking.frame(of: [l.ownPixels(filters: false)], in: d)
            let ext = CGRect(origin: .zero, size: frame.size)
            let own = DocumentPixelMove.layerPixels([l], frame: frame, in: d, renderer: renderer)
            let grey = DocumentPixelMove.selectionImage(sel, frame: frame, in: d, package: pkg)
            let shift = CGAffineTransform(translationX: -frame.minX, y: frame.maxY - CGFloat(d.canvas.height))   // canvas → frame, y up
            let mixed = own.keepingInk(with: placedFill.keepingInk { $0.transformed(by: shift) }) { own, fill in
                fill.composited(over: own).cropped(to: ext)
                    .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: own, kCIInputMaskImageKey: grey]).cropped(to: ext)
                    .composited(over: CIImage(color: .clear).cropped(to: ext))
            }
            guard let cg = renderer.cgImage(mixed, format: d.canvas.pixelFormat) else {
                throw DocumentError.unreadable(pkg.directory, "couldn't render the content-aware result")
            }
            let content = LayerBaking.content(try pkg.addAsset(image: cg, format: d.canvas.pixelFormat), frame)
            let filled = try DocumentPixelMove.replacingContent(l, with: content, in: d, package: pkg)
            if intoCurrent {
                d.update(a) { $0 = filled }
                return a
            }
            var copy = DocumentLayerOps.freshCopy(filled)
            copy.name = d.uniqueName(l.name + " copy")
            if copy.isBackground { copy.isBackground = false; copy.locks = LayerLocks() }
            d.insert(copy, above: a)
            return copy.id
        }
        let layer = try bitmapLayer(placedFill, name: name, in: d, renderer: renderer)
        d.insert(layer, above: active)
        try DocumentSelection.maskFromSelection(sel, hide: false, layer: layer.id, in: &d, package: pkg)
        return layer.id
    }

    // MARK: Retouch layer patches (Patch, Red Eye)

    /// Adds `patch` to the active Retouch layer, or to a new one right above the active layer.
    @discardableResult
    public static func addRetouchPatch(_ patch: ContentAwarePatch, engine: String, active: UUID?, channels: ColorChannels? = nil,
                                       in d: inout PhotonDocument, package: DocumentPackage, layerName: String = "Retouch") throws -> UUID {
        let W = Double(d.canvas.width), H = Double(d.canvas.height)
        let file = try package.addAsset(image: patch.image, format: d.canvas.pixelFormat)
        let fill = FillPatch(file: file, x: patch.box.minX / W, y: patch.box.minY / H, w: patch.box.width / W, h: patch.box.height / H, engine: engine)
        if let a = d.retouchLayer(active: active, channels: channels) {
            d.update(a) { x in
                guard case .adjustment(.retouch(var r)) = x.content else { return }
                r.fills.append(fill)
                x.content = .adjustment(.retouch(r))
            }
            return a
        }
        let layer = d.holding(DocLayer(.adjustment(.retouch(Retouch(strokes: [], fills: [fill]))), name: d.uniqueName(layerName)), to: channels)
        d.insert(layer, above: active)
        return layer.id
    }

    /// A patch as a new pixel layer above `active` (Content-Aware Move's output).
    @discardableResult
    public static func addPatchLayer(_ patch: ContentAwarePatch, name: String, active: UUID?, channels: ColorChannels? = nil,
                                     in d: inout PhotonDocument, renderer: DocumentRenderer) throws -> UUID {
        let layer = d.holding(try bitmapLayer(placed(patch, canvas: d.canvas), name: name, in: d, renderer: renderer), to: channels)
        d.insert(layer, above: active)
        return layer.id
    }

    // MARK: Content-Aware Scale

    public enum Protect: Equatable, Sendable {
        case none
        case skinTones
        /// A saved selection (Select ▸ Save Selection) or any selection.
        case selection(Mask)
    }

    /// The active layer as it looks at full opacity (its masks, styles and filters included), on
    /// transparency, and its bounds on the canvas.
    public static func layerPixels(_ id: UUID, in d: PhotonDocument, renderer: DocumentRenderer) -> (image: CIImage, bounds: CGRect)? {
        var solid = d
        solid.update(id) { $0.visible = true; $0.opacity = 1; $0.blend = .normal; $0.clipped = false }     // these go on the result
        let img = renderer.render(solid, layers: [id], scale: 1).keepingInk { $0.cropped(to: canvasRect(d)) }
        let k = min(1, 512 / CGFloat(max(d.canvas.width, d.canvas.height)))
        let w = max(1, Int((CGFloat(d.canvas.width) * k).rounded())), h = max(1, Int((CGFloat(d.canvas.height) * k).rounded()))
        let small = img.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / CGFloat(d.canvas.width), y: CGFloat(h) / CGFloat(d.canvas.height)))
        let a = CAImage(ciImage: small, rect: CGRect(x: 0, y: 0, width: w, height: h)).alpha
        guard let b = CAMask.bounds(a, width: w, height: h, threshold: 0.02) else { return nil }
        let full = CGRect(x: b.minX / k, y: b.minY / k, width: b.width / k, height: b.height / k).integral.intersection(canvasRect(d))
        return (img, full)
    }

    /// Content-Aware Scale of layer `id` into `target` (canvas px): a new pixel layer above it;
    /// the original is hidden (kept, so the change is non-destructive). Returns the new layer.
    @discardableResult
    public static func scaleLayer(_ id: UUID, to target: CGRect, protect: Protect = .none, in d: inout PhotonDocument,
                                  renderer: DocumentRenderer, workEdge: Int = 640) throws -> UUID {
        guard let l = d.layer(id) else { throw ContentAwareError.badLayer("No such layer.") }
        if case .adjustment = l.content { throw ContentAwareError.badLayer("“\(l.name)” has no pixels of its own, it changes the layers below it: Content-Aware Scale needs an image or pixel layer.") }
        guard let (img, src) = layerPixels(id, in: d, renderer: renderer) else { throw ContentAwareError.badLayer("“\(l.name)” has no pixels to scale.") }
        let t = target.standardized.integral
        guard t.width >= 1, t.height >= 1 else { throw ContentAwareError.badLayer("The target size is empty.") }
        let scaled = scaledPixels(img, source: src, target: t.size, protect: protect, doc: d, package: renderer.package, workEdge: workEdge)
        guard let cg = scaled.cgImage(format: d.canvas.pixelFormat) else { throw InpaintError.badResult }
        let p = ContentAwarePatch(image: cg, box: t)
        var layer = try bitmapLayer(placed(p, canvas: d.canvas), name: l.name + " (Content-Aware Scale)", in: d, renderer: renderer)
        layer.opacity = l.opacity; layer.blend = l.blend; layer.clipped = l.clipped
        d.insert(layer, above: id)
        d.update(id) { $0.visible = false }
        return layer.id
    }

    /// The layer's pixels in `source` carved to `target` size.
    public static func scaledPixels(_ img: CIImage, source src: CGRect, target: CGSize, protect: Protect, doc d: PhotonDocument,
                                    package: DocumentPackage, workEdge: Int) -> CAImage {
        let ci = CGRect(x: src.minX, y: CGFloat(d.canvas.height) - src.maxY, width: src.width, height: src.height)
        let pixels = CAImage(ciImage: img, rect: ci, format: d.canvas.pixelFormat)
        var prot: [Float]? = nil
        switch protect {
        case .none: break
        case .skinTones: prot = ContentAwareScale.skinMask(pixels)
        case .selection(let m):
            let grey = selectionImage(m, doc: d, package: package)
            prot = CAMask.from(ciImage: grey, rect: ci)
        }
        return ContentAwareScale.scale(pixels, width: Int(target.width.rounded()), height: Int(target.height.rounded()), protect: prot, workEdge: workEdge)
    }
}
