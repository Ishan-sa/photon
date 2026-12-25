import CoreGraphics
import CoreImage
import Foundation

// What a selection does to layers, as pure functions on a document (the app's DocumentModel
// wraps each in one History step): Layer via Copy / Cut, Delete, Fill onto masks and paint
// layers, Stroke's area, Add Mask from the selection.

extension DocumentSelection {
    /// The selection normalised to `space`: its own items when they map, else one frozen raster.
    public static func mask(_ sel: Mask, in space: DocumentMaskSpace, canvas: CGSize, package: DocumentPackage) throws -> Mask {
        if let m = mapped(sel, canvas: canvas, to: space) { return m }
        let img = image(sel, canvas: canvas, in: space, rasters: rasters(package))
        return try frozenSelection(img, into: package)
    }

    /// Paints the selection onto a mask in `space`: `.add` reveals it, `.subtract` hides it.
    public static func paint(_ sel: Mask, _ op: MaskOp, onto m: inout Mask, space: DocumentMaskSpace, canvas: CGSize,
                             package: DocumentPackage) throws {
        if isAll(sel) { m = Mask(base: op == .add ? 1 : 0); return }
        var s = try mask(sel, in: space, canvas: canvas, package: package)
        if !isUnion(s) {
            let r = rasterSize(canvas: space.size)
            s = try frozenSelection(image(s, width: r.width, height: r.height, rasters: rasters(package)), into: package)
        }
        for i in s.items { m.paint(op, i.shape) }
    }

    /// The space a new linked mask on `layer` would use (its content for placed layers, else the canvas).
    public static func linkedSpace(_ layer: DocLayer, in d: PhotonDocument) -> DocumentMaskSpace {
        var l = layer
        l.mask = LayerMask(Mask(), linked: true)
        return DocumentMaskSpace(layer: l, in: d)
    }

    /// The space `layer`'s mask uses (a new one would be linked).
    public static func maskSpace(_ layer: DocLayer, in d: PhotonDocument) -> DocumentMaskSpace {
        layer.mask == nil ? linkedSpace(layer, in: d) : DocumentMaskSpace(layer: layer, in: d)
    }

    /// Photoshop: a mask can't go on the Background, so it becomes an ordinary layer (“Layer 0”).
    public static func makeMaskable(_ d: inout PhotonDocument, _ id: UUID) {
        guard let l = d.layer(id), l.isBackground else { return }
        let name = d.uniqueName("Layer 0")
        d.update(id) { $0.isBackground = false; $0.name = name; $0.locks = LayerLocks() }
    }

    /// ⌘J / ⇧⌘J with a selection: a copy of `id` directly above it whose mask is the selection
    /// (Photoshop copies a layer's pixels, not its mask; adjustment, fill and group copies keep
    /// their own mask, limited to the selection). `cut` also hides the area on the original
    /// through its mask; on the Background it leaves `background` (the background colour) there. Returns the copy's id.
    @discardableResult
    public static func layerVia(cut: Bool, layer id: UUID, selection sel: Mask, in d: inout PhotonDocument,
                                package: DocumentPackage, background: RGB? = nil) throws -> UUID? {
        guard let layer = d.layer(id) else { return nil }
        let canvas = d.size
        guard !isEmpty(sel, canvas: canvas, package: package) else { throw DocumentError.nothingSelected }
        var copyMask: LayerMask
        switch layer.content {
        case .adjustment, .fill, .group:
            let space = DocumentMaskSpace(canvas: d.canvas)
            var lm = layer.mask ?? LayerMask(Mask(base: 1), linked: false)
            if lm.mask.isTrivial {
                lm.mask = try mask(sel, in: space, canvas: canvas, package: package)
                lm.recipes = [:]
            } else {
                try paint(inverse(sel), .subtract, onto: &lm.mask, space: maskSpace(layer, in: d), canvas: canvas, package: package)
            }
            copyMask = lm
        default:
            copyMask = LayerMask(try mask(sel, in: linkedSpace(layer, in: d), canvas: canvas, package: package), linked: true)
        }
        var cutMask: LayerMask?
        let filled = cut && background != nil && layer.takesBackgroundColor
        if cut, !filled {
            var lm = layer.mask ?? LayerMask(Mask(base: 1), linked: true)
            try paint(sel, .subtract, onto: &lm.mask, space: maskSpace(layer, in: d), canvas: canvas, package: package)
            cutMask = lm
        }
        var c = DocumentLayerOps.freshCopy(layer)
        c.name = d.nextLayerName()
        if c.isBackground { c.isBackground = false; c.locks = LayerLocks() }
        c.mask = copyMask
        if filled, let background { try DocumentLayerOps.fillBackground(sel, color: background, layer: id, in: &d, package: package) }
        if let cutMask {
            makeMaskable(&d, id)
            d.update(id) { $0.mask = cutMask }
        }
        d.insert(c, above: id)
        return c.id
    }

    /// True when no pixel of the canvas is selected at all, not even faintly.
    static func isEmpty(_ sel: Mask, canvas: CGSize, package: DocumentPackage) -> Bool {
        let s = rasterSize(canvas: canvas)
        return bitmap(sel, width: s.width, height: s.height, rasters: rasters(package)).bounds() == nil
    }

    /// Delete with a selection: the area hidden on `id` through its mask (made if needed). The Background gets
    /// `background` (the background colour) there instead.
    public static func clear(_ sel: Mask, layer id: UUID, in d: inout PhotonDocument, package: DocumentPackage, background: RGB? = nil) throws {
        guard let layer = d.layer(id), !isEmpty(sel, canvas: d.size, package: package) else { return }
        if let background, try DocumentLayerOps.fillBackground(sel, color: background, layer: id, in: &d, package: package) { return }
        var lm = layer.mask ?? LayerMask(Mask(base: 1), linked: true)
        try paint(sel, .subtract, onto: &lm.mask, space: maskSpace(layer, in: d), canvas: d.size, package: package)
        makeMaskable(&d, id)
        d.update(id) { $0.mask = lm }
    }

    /// Fill on a mask: grey `color` at `opacity` into the selection (m(1 − oS), then + o·g·S).
    public static func fillMask(_ sel: Mask, color: RGB, opacity: Double, layer id: UUID, in d: inout PhotonDocument,
                                package: DocumentPackage) throws {
        guard let layer = d.layer(id) else { return }
        let space = maskSpace(layer, in: d)
        var lm = layer.mask ?? LayerMask(Mask(base: 1), linked: true)
        let g = DocumentMasks.grey(color), o = min(max(opacity, 0), 1)
        if o >= 1, g <= 0.001 {
            try paint(sel, .subtract, onto: &lm.mask, space: space, canvas: d.size, package: package)
        } else if o >= 1, g >= 0.999 {
            try paint(sel, .add, onto: &lm.mask, space: space, canvas: d.size, package: package)
        } else {
            let s = image(sel, canvas: d.size, in: space, rasters: rasters(package))
            func scaled(_ k: Double) -> CIImage {
                s.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: k, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                ]).cropped(to: s.extent)
            }
            lm.mask.paint(.subtract, .raster(id: try freeze(scaled(o), into: package)))
            if g > 0.001 { lm.mask.paint(.add, .raster(id: try freeze(scaled(o * g), into: package))) }
        }
        makeMaskable(&d, id)
        d.update(id) { $0.mask = lm }
    }

    /// A `PaintFill` of `area` (canvas-normalised) on paint layer `id`, or on a new paint layer
    /// placed above `id` (or at the top) when `id` isn't a paintable paint layer. Returns the
    /// layer that got it.
    @discardableResult
    /// `preserveTransparency` (Edit ▸ Fill's checkbox) fills only where the layer has pixels, keeping
    /// its alpha; a layer with Lock Transparent Pixels always does. `channels`: only those colour
    /// channels (the Channels panel's). `how`: the Mode (a new layer gets it as its own). `source`: an
    /// embedded picture of the layer (Fill ▸ History, `DocHistoryBrush.freezeSource`) instead of the colour.
    public static func paintFill(_ area: Mask, color: RGB, opacity: Double, layer id: UUID?, in d: inout PhotonDocument,
                                 package: DocumentPackage, pattern: PatternFill? = nil, preserveTransparency: Bool = false,
                                 channels: ColorChannels? = nil, how: FillMode = .normal, source: String? = nil) throws -> UUID {
        var target: DocLayer
        var isNew = false
        DocumentLayerOps.paintableBackground(id, in: &d)
        if let id, let l = d.layer(id), case .paint = l.content, l.locks.canPaint {
            target = l
        } else {
            target = DocumentLayerOps.makePixelLayer(in: d)
            isNew = true
        }
        let space = DocumentMaskSpace(layer: target, in: d, linked: true)
        var fill = PaintFill(color: channels?.paintColor(color, in: d.canvas.colorSpace) ?? color, area: try mask(area, in: space, canvas: d.size, package: package), opacity: min(max(opacity, 0), 1),
                             pattern: pattern, preserveAlpha: !isNew && (preserveTransparency || target.locks.transparency),
                             how: how, sourceAssetID: source)
        if how.needsTransparency, isNew || target.locks.transparency { throw FillMode.Refusal.needsTransparency }
        // a new layer has nothing of its own to mix with: it mixes with what is under it
        if isNew, case .blend(let m) = how { target.blend = m; fill.how = .normal }
        // some colour channels only: the fill's own, or a new layer's
        if isNew, let channels { target.blend(only: channels) } else { fill.channels = channels }
        func add(_ c: LayerContent) -> LayerContent {
            guard case .paint(var p) = c else { return c }
            p.items.append(.fill(fill))
            return .paint(p)
        }
        if isNew {
            target.content = add(target.content)
            return DocumentLayerOps.insertNew(target, active: id, in: &d)
        }
        d.update(target.id) { $0.content = add($0.content) }
        return target.id
    }

    /// Edit ▸ Stroke's area: a band `width` canvas px wide along the selection's edge, frozen.
    public static func strokeArea(_ sel: Mask, width: Double, alignment: StrokeAlignment, canvas: CGSize,
                                  package: DocumentPackage) throws -> Mask {
        let r = rasterSize(canvas: canvas)
        let k = Double(r.width) / Double(canvas.width)
        let grey = image(sel, width: r.width, height: r.height, rasters: rasters(package))
        return try frozenSelection(strokeBand(grey, width: width * k, alignment: alignment), into: package)
    }

    /// Add Layer Mask with a selection: a mask revealing it (`hide`: hiding it). Fails (returns
    /// false) when the layer already has a mask that does something.
    @discardableResult
    public static func maskFromSelection(_ sel: Mask, hide: Bool, layer id: UUID, in d: inout PhotonDocument,
                                         package: DocumentPackage) throws -> Bool {
        guard let layer = d.layer(id) else { return false }
        if let m = layer.mask, !m.mask.isTrivial { return false }
        var lm = layer.mask ?? LayerMask(Mask(), linked: true)
        lm.mask = try mask(hide ? inverse(sel) : sel, in: maskSpace(layer, in: d), canvas: d.size, package: package)
        lm.recipes = [:]
        let m = lm
        makeMaskable(&d, id)
        d.update(id) { $0.mask = m }
        return true
    }
}
