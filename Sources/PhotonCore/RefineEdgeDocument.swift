import CoreGraphics
import CoreImage
import Foundation

// Select and Mask on documents: what it reads (the picture and the selection or layer mask as
// mattes at a given size) and where its result goes (the selection, a layer's mask, a copy of
// the layer with the mask, a new pixel layer). Shared by the app's workspace and the
// `doc refine-mask` agent tool.

public enum RefineEdgeDocument {
    /// Bitmap size for a canvas with the long edge at most `maxEdge`, and bitmap px per canvas px.
    public static func size(_ c: DocCanvas, maxEdge: CGFloat) -> (width: Int, height: Int, scale: CGFloat) {
        let W = CGFloat(c.width), H = CGFloat(c.height)
        let k = min(1, maxEdge / max(W, H, 1))
        return (max(1, Int((W * k).rounded())), max(1, Int((H * k).rounded())), k)
    }

    /// True when the layer has pixels of its own (image, pixel, text, shape layers).
    public static func hasPixels(_ l: DocLayer) -> Bool { l.content.transform != nil }

    /// The document with `id`'s layer and vector masks switched off, so its hidden pixels show.
    public static func unmasked(_ id: UUID, in doc: PhotonDocument) -> PhotonDocument {
        var d = doc
        d.update(id) { $0.mask?.enabled = false; $0.vectorMask?.enabled = false }
        return d
    }

    /// The picture Select and Mask reads (to find edges), 8-bit sRGB at ≤ `maxEdge`: a layer with pixels of its own
    /// alone (masks off, on transparency); otherwise the composite (that layer's masks off).
    public static func source(layer id: UUID?, in doc: PhotonDocument, renderer: DocumentRenderer, maxEdge: CGFloat) -> RGBABitmap {
        RGBABitmap(ciImage: sourceImage(layer: id, in: doc, renderer: renderer, maxEdge: maxEdge))
    }

    /// The same picture as `source` at the document's colour space and depth (floats in its
    /// profile, unless it's an 8-bit sRGB document): what outputs with new pixels copy from.
    public static func sourcePixels(layer id: UUID?, in doc: PhotonDocument, renderer: DocumentRenderer, maxEdge: CGFloat) -> CAImage {
        let img = sourceImage(layer: id, in: doc, renderer: renderer, maxEdge: maxEdge)
        return CAImage(ciImage: img, rect: img.extent, format: doc.canvas.pixelFormat)
    }

    /// The picture `source` reads, as Core Image (extent (0, 0, w, h) at the `size` for `maxEdge`).
    static func sourceImage(layer id: UUID?, in doc: PhotonDocument, renderer: DocumentRenderer, maxEdge: CGFloat) -> CIImage {
        let s = size(doc.canvas, maxEdge: maxEdge)
        let rect = CGRect(x: 0, y: 0, width: s.width, height: s.height)
        var img: CIImage
        if let id, let l = doc.layer(id) {
            let d = unmasked(id, in: doc)
            img = hasPixels(l) ? renderer.render(d, layers: [id], scale: s.scale) : renderer.render(d, scale: s.scale)
        } else {
            img = renderer.render(doc, scale: s.scale)
        }
        return img.keepingInk { $0.cropped(to: rect).composited(over: CIImage(color: .clear).cropped(to: rect)) }
    }

    /// The selection (canvas-normalised; nil = nothing) as a `width × height` matte.
    public static func matte(selection sel: Mask?, package: DocumentPackage, width: Int, height: Int) -> SelectionMatte {
        guard let sel else { return SelectionMatte(width: width, height: height) }
        return SelectionMatte(DocumentSelection.bitmap(sel, width: width, height: height, rasters: DocumentSelection.rasters(package), deep: package.deepMasks))
    }

    /// A layer's mask as it lands on the canvas (its feather and density included), as a
    /// `width × height` matte; nil if the layer has no layer mask.
    public static func matte(maskOf id: UUID, in doc: PhotonDocument, renderer: DocumentRenderer, width: Int, height: Int) -> SelectionMatte? {
        let k = CGFloat(width) / CGFloat(max(1, doc.canvas.width))
        guard let grey = renderer.maskImage(id, in: doc, scale: k) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        return SelectionMatte(ciImage: grey.composited(over: CIImage(color: .black)).cropped(to: rect))
    }

    // MARK: Output

    /// The matte as a selection: one frozen raster.
    public static func selection(_ m: SelectionMatte, into package: DocumentPackage) throws -> Mask {
        Mask(base: 0, items: [MaskItem(.add, .raster(id: try DocumentSelection.freeze(m.bitmap(deep: package.deepMasks), into: package)))])
    }

    /// Makes the matte (canvas space) `id`'s layer mask, frozen, in the mask's own space (a linked
    /// mask on a placed layer follows the layer). Its old feather and density are baked in, as
    /// Photoshop's Select and Mask does.
    public static func setMask(_ m: SelectionMatte, layer id: UUID, in doc: inout PhotonDocument, package: DocumentPackage) throws {
        guard let l = doc.layer(id) else { return }
        let sel = try selection(m, into: package)
        DocumentSelection.makeMaskable(&doc, id)
        guard let cur = doc.layer(id) else { return }
        let linked = l.mask?.linked ?? true
        let items = try DocumentMasks.maskItems(fromSelection: sel, layer: cur, linked: linked, in: doc, package: package)
        doc.update(id) { x in
            var lm = x.mask ?? LayerMask(linked: linked)
            lm.mask = items
            lm.feather = 0
            lm.recipes = [:]
            lm.enabled = true
            x.mask = lm
        }
    }

    /// Output to New Layer with Layer Mask: a copy of `id` directly above it with the matte as its
    /// mask; the original is hidden (as in Photoshop). Returns the copy's id.
    @discardableResult
    public static func newLayerWithMask(_ m: SelectionMatte, layer id: UUID, in doc: inout PhotonDocument,
                                        package: DocumentPackage) throws -> UUID? {
        guard let l = doc.layer(id) else { return nil }
        var c = DocumentLayerOps.freshCopy(l)
        c.name = DocumentLayerOps.copyName(l.name, in: doc)
        if c.isBackground { c.isBackground = false; c.locks = LayerLocks() }
        c.mask = nil
        c.visible = true
        doc.insert(c, above: id)
        try setMask(m, layer: c.id, in: &doc, package: package)
        doc.update(id) { $0.visible = false }
        return c.id
    }

    /// The pixels an output with new pixels (New Layer, New Document, Decontaminate Colors) puts
    /// on its layer.
    public enum OutputPixels: Sendable {
        /// An 8-bit sRGB document: the 8-bit sRGB picture Select and Mask read, as always.
        case legacy(RGBABitmap)
        /// Any other document: floats in its profile, so its depth and gamut carry through.
        case deep(CAImage)
    }

    /// The output's pixels for `matte`: the source picture (`src`, what Select and Mask read),
    /// decontaminated when the settings ask. A 16-bit or wide-gamut document reads the source
    /// again at its own precision (`layer`, `maxEdge` as for `source`).
    public static func outputPixels(source src: RGBABitmap, matte m: SelectionMatte, settings s: RefineEdgeSettings, scale: Double,
                                    layer id: UUID?, in doc: PhotonDocument, renderer: DocumentRenderer, maxEdge: CGFloat) -> OutputPixels {
        let decontaminate = s.decontaminate && s.output.allowsDecontaminate
        let amount = s.decontaminateAmount / 100, reach = max(4, s.radius * scale)
        guard doc.canvas.pixelFormat.wide else {
            return .legacy(decontaminate ? RefineEdge.decontaminate(image: src, alpha: m, amount: amount, reach: reach) : src)
        }
        let px = sourcePixels(layer: id, in: doc, renderer: renderer, maxEdge: maxEdge)
        return .deep(decontaminate ? RefineEdge.decontaminate(colors: px, alpha: m, amount: amount, reach: reach) : px)
    }

    /// `newPixelLayer` for either kind of output pixels.
    @discardableResult
    public static func newPixelLayer(_ pixels: OutputPixels, matte: SelectionMatte, asMask: Bool, name: String, above id: UUID?,
                                     in doc: inout PhotonDocument, package: DocumentPackage) throws -> UUID {
        switch pixels {
        case .legacy(let b): try newPixelLayer(b, matte: matte, asMask: asMask, name: name, above: id, in: &doc, package: package)
        case .deep(let c): try newPixelLayer(c, matte: matte, asMask: asMask, name: name, above: id, in: &doc, package: package)
        }
    }

    /// Output with new pixels (New Layer, or Decontaminate Colors): `pixels` (sRGB, canvas-sized at
    /// any scale) as an embedded PNG pixel layer above `id` (at the top if nil). With `mask` the
    /// matte becomes its layer mask; otherwise it's baked into the pixels' transparency. Hides
    /// `id`. Returns the new layer's id.
    @discardableResult
    public static func newPixelLayer(_ pixels: RGBABitmap, matte: SelectionMatte, asMask: Bool, name: String, above id: UUID?,
                                     in doc: inout PhotonDocument, package: DocumentPackage) throws -> UUID {
        var px = pixels
        let m = matte.width == px.width && matte.height == px.height ? matte : matte.resized(width: px.width, height: px.height)
        if !asMask {
            px.pixels.withUnsafeMutableBufferPointer { p in
                for i in 0..<(px.width * px.height) {
                    p[i * 4 + 3] = UInt8(min(255, max(0, (Float(p[i * 4 + 3]) * m.values[i]).rounded())))
                }
            }
        }
        guard let cg = cgImage(px) else { throw DocumentError.unreadable(package.directory, "can't make the new layer's pixels") }
        return try addPixelLayer(cg, matte: m, asMask: asMask, name: name, above: id, in: &doc, package: package)
    }

    /// `newPixelLayer` with float pixels in the document's profile (`OutputPixels.deep`): stored at
    /// the document's depth.
    @discardableResult
    public static func newPixelLayer(_ pixels: CAImage, matte: SelectionMatte, asMask: Bool, name: String, above id: UUID?,
                                     in doc: inout PhotonDocument, package: DocumentPackage) throws -> UUID {
        var px = pixels
        let m = matte.width == px.width && matte.height == px.height ? matte : matte.resized(width: px.width, height: px.height)
        if !asMask { for i in 0..<px.count { px.alpha[i] *= min(max(m.values[i], 0), 1) } }
        guard let cg = px.cgImage(format: doc.canvas.pixelFormat) else {
            throw DocumentError.unreadable(package.directory, "can't make the new layer's pixels")
        }
        return try addPixelLayer(cg, matte: m, asMask: asMask, name: name, above: id, in: &doc, package: package)
    }

    static func addPixelLayer(_ cg: CGImage, matte m: SelectionMatte, asMask: Bool, name: String, above id: UUID?,
                              in doc: inout PhotonDocument, package: DocumentPackage) throws -> UUID {
        let asset = try package.addAsset(image: cg, format: doc.canvas.pixelFormat)
        var layer = DocumentLayerOps.bitmapLayer(asset: asset, name: name, canvas: doc.canvas)
        layer.mask = nil
        if let id, doc.layer(id) != nil {
            doc.insert(layer, above: id)
            doc.update(id) { $0.visible = false }
        } else {
            doc.layers.append(layer)
        }
        if asMask { try setMask(m, layer: layer.id, in: &doc, package: package) }
        return layer.id
    }

    /// An sRGB CGImage (alpha not premultiplied) of an RGBA bitmap.
    public static func cgImage(_ b: RGBABitmap) -> CGImage? {
        guard b.width > 0, b.height > 0, let provider = CGDataProvider(data: Data(b.pixels) as CFData) else { return nil }
        return CGImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: b.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Refine a layer's mask (agents)

    /// Refines `id`'s layer mask in place with `settings` (computed at ≤ `maxEdge`). Throws if the
    /// layer has no layer mask. Returns the matte that became the mask.
    @discardableResult
    public static func refineMask(layer id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer,
                                  settings: RefineEdgeSettings, maxEdge: CGFloat = DocumentSelection.rasterMaxEdge,
                                  progress: ((Double) -> Void)? = nil) throws -> SelectionMatte {
        guard let l = doc.layer(id) else { throw DocumentError.unreadable(renderer.package.directory, "no such layer") }
        let s = size(doc.canvas, maxEdge: maxEdge)
        guard let m = matte(maskOf: l.id, in: doc, renderer: renderer, width: s.width, height: s.height) else {
            throw RefineEdgeError.noMask(l.name)
        }
        let src = source(layer: id, in: doc, renderer: renderer, maxEdge: maxEdge)
        let out = RefineEdge.refine(image: src, matte: m, settings: settings, scale: Double(s.scale), progress: progress)
        try setMask(out, layer: id, in: &doc, package: renderer.package)
        return out
    }
}

public enum RefineEdgeError: Error, LocalizedError, Equatable {
    case noMask(String)
    case needsLayer
    public var errorDescription: String? {
        switch self {
        case .noMask(let n): "“\(n)” has no layer mask to refine. Add one first (Layer ▸ Layer Mask)."
        case .needsLayer: "Select and Mask: this output needs a layer. Select one in the Layers panel."
        }
    }
}
