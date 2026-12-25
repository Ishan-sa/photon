import CoreGraphics
import CoreImage
import Foundation

// What the app's tools and menu items do to a document, as plain functions on values, so that
// photon-cli and photon-mcp run the same code: Patch, Content-Aware Move and Red Eye, the healing
// tools, Dodge / Burn / Sponge, Auto Tone / Contrast / Color, Select and Mask's outputs, Copy and
// Copy Merged, Fill and Stroke Path, and the Type menu's conversions. The app runs the slow parts
// off the main thread and wraps the result in a History step; the agents' tools save it.

// MARK: - Patch, Content-Aware Move, Red Eye

public enum ContentAwareTools {
    /// What the tools read: the canvas up to the active layer, and the selection as grey.
    private static func inputs(_ sel: Mask, _ d: PhotonDocument, _ active: UUID?, _ renderer: DocumentRenderer) -> (CIImage, CIImage) {
        (ContentAwareDocument.composite(d, upTo: active, renderer: renderer), ContentAwareDocument.selectionImage(sel, doc: d, package: renderer.package))
    }

    /// The Patch tool: `sel` dragged by `offset` canvas px.
    public static func patch(_ sel: Mask, offset: CGPoint, options: ContentAwarePatchOp.Options, in d: PhotonDocument, active: UUID?,
                             renderer: DocumentRenderer) throws -> ContentAwarePatch {
        let (comp, grey) = inputs(sel, d, active, renderer)
        return try ContentAwarePatchOp.run(composite: comp, selection: grey, canvas: d.size, offset: offset, options: options, format: d.canvas.pixelFormat)
    }

    /// Puts a Patch result on the active Retouch layer, or a new one above the active layer.
    @discardableResult
    public static func addPatch(_ p: ContentAwarePatch, options: ContentAwarePatchOp.Options, active: UUID?, channels: ColorChannels? = nil,
                                in d: inout PhotonDocument, package: DocumentPackage) throws -> UUID {
        try ContentAwareDocument.addRetouchPatch(p, engine: options.contentAware ? "patch-content-aware" : "patch", active: active, channels: channels, in: &d, package: package)
    }

    /// The Content-Aware Move tool (Move or Extend).
    public static func move(_ sel: Mask, offset: CGPoint, options: ContentAwareMoveOp.Options, in d: PhotonDocument, active: UUID?,
                            renderer: DocumentRenderer) throws -> ContentAwarePatch {
        let (comp, grey) = inputs(sel, d, active, renderer)
        return try ContentAwareMoveOp.run(composite: comp, selection: grey, canvas: d.size, offset: offset, options: options, format: d.canvas.pixelFormat)
    }

    /// Puts a Content-Aware Move result on a new pixel layer above the active one.
    @discardableResult
    public static func addMove(_ p: ContentAwarePatch, options: ContentAwareMoveOp.Options, active: UUID?, channels: ColorChannels? = nil,
                               in d: inout PhotonDocument, renderer: DocumentRenderer) throws -> UUID {
        try ContentAwareDocument.addPatchLayer(p, name: options.mode == .move ? "Content-Aware Move" : "Content-Aware Extend", active: active, channels: channels, in: &d,
                                               renderer: renderer)
    }

    /// The Red Eye tool clicked at `point`; with a selection, only the pixels in it change.
    public static func redEye(at point: CGPoint, pupilSize: Double, darken: Double, in d: PhotonDocument, active: UUID?, selection: Mask? = nil,
                              renderer: DocumentRenderer) throws -> ContentAwarePatch {
        let comp = ContentAwareDocument.composite(d, upTo: active, renderer: renderer)
        guard let p = ContentAwareRedEye.run(composite: comp, canvas: d.size, point: point, pupilSize: pupilSize, darken: darken,
                                                selection: selection.map { ContentAwareDocument.selectionImage($0, doc: d, package: renderer.package) }, format: d.canvas.pixelFormat)
        else { throw ContentAwareError.noRedEye }
        return p
    }
}

// MARK: - Healing, Clone Stamp, Remove

public enum RetouchTools {
    /// The Retouch layer strokes go on: the active one, or a new “Retouch” layer right above it. With
    /// only some colour channels selected it's one that changes only those.
    public static func target(active: UUID?, channels: ColorChannels? = nil, in d: inout PhotonDocument, name: String = "Retouch") -> UUID {
        if let a = d.retouchLayer(active: active, channels: channels) { return a }
        let layer = d.holding(DocLayer(.adjustment(.retouch(Retouch())), name: d.uniqueName(name)), to: channels)
        d.insert(layer, above: active)
        return layer.id
    }

    /// Changes a Retouch layer's strokes and fills.
    public static func update(_ id: UUID, in d: inout PhotonDocument, _ body: (inout Retouch) -> Void) {
        d.update(id) { l in
            guard case .adjustment(.retouch(var r)) = l.content else { return }
            body(&r)
            l.content = .adjustment(.retouch(r))
        }
    }

    /// Spot Healing: where the layer's last heal stroke copies from, chosen from the texture around
    /// it. Nil when the last stroke isn't a spot heal waiting for one.
    public static func spotHealOffset(layer id: UUID, in d: PhotonDocument, renderer: DocumentRenderer) -> CGPoint? {
        guard let l = d.layer(id), case .adjustment(.retouch(let r)) = l.content,
              let s = r.strokes.last, s.heal, s.dx == 0, s.dy == 0 else { return nil }
        let k = min(1, 1024 / CGFloat(max(d.canvas.width, d.canvas.height)))
        let below = renderer.render(d, layers: DocumentMaskBase.idsBelow(id, in: d), scale: k)
        // the strokes already on this layer are part of what this one samples
        let under = Retouch(strokes: Array(r.strokes.dropLast())).apply(to: below)
        return SpotHeal.bestOffset(for: s.stroke, in: under)
    }

    /// The layers Remove reads: up to the active Retouch layer (its own fills too), or up to the
    /// active layer when the fill will go on a new one above it.
    public static func removeReads(active: UUID?, in d: PhotonDocument) -> Set<UUID> {
        let all = d.allLayers
        guard let a = active, let i = all.firstIndex(where: { $0.id == a }) else { return Set(all.map(\.id)) }
        return Set(all[...i].map(\.id))
    }
}

// MARK: - Dodge, Burn, Sponge

/// Dodge, Burn and Sponge the non-destructive way: Dodge and Burn paint white / black on a “Dodge &
/// Burn” layer (50% grey, Overlay), Sponge paints the mask of a “Sponge” Hue/Saturation layer.
/// In a Grayscale document the Sponge takes contrast away, as Photoshop's does there: its layer is a
/// Brightness/Contrast one.
public enum DodgeBurn {
    public static let name = "Dodge & Burn"
    public static let spongeName = "Sponge"
    /// The grey that Overlay leaves unchanged in Photon's compositor (measured in the tests).
    public static let neutralGrey = RGB(0.5, 0.5, 0.5)

    /// Dodge and Burn's Range: the greys they change most.
    public enum Range: String, CaseIterable, Sendable {
        case shadows, midtones, highlights
        public var label: String { rawValue.capitalized }
    }

    /// Dodge or Burn on a grey picture's own pixels (an alpha channel) as a brush stroke: its colour,
    /// blend mode and opacity. With e = exposure (0…1), f = e/2 and v the grey:
    /// - Highlights: dodge v(1 + f), black stays black; burn v(1 − f).
    /// - Shadows: dodge f + v(1 − f); burn (v − f)/(1 − f), white stays white.
    /// - Midtones: Soft Light with white or black, so black and white both stay.
    public static func stroke(dodge: Bool, range: Range, exposure: Double) -> (color: RGB, mode: BlendMode, opacity: Double) {
        let e = min(max(exposure, 0), 1), f = e / 2
        func grey(_ v: Double) -> RGB { RGB(v, v, v) }
        return switch (range, dodge) {
        case (.midtones, _): (dodge ? .white : .black, .softLight, e)
        case (.highlights, true): (grey(f / (1 + f)), .colorDodge, 1)
        case (.highlights, false): (.black, .normal, f)
        case (.shadows, true): (.white, .normal, f)
        case (.shadows, false): (grey(1 - f), .colorBurn, 1)
        }
    }

    /// Whether strokes can go on `l`.
    public static func isOwnLayer(_ l: DocLayer, sponge: Bool) -> Bool {
        if sponge {
            guard case .adjustment(let a) = l.content, l.name.hasPrefix(spongeName), l.mask != nil else { return false }
            return a.kind == .hueSaturation || a.kind == .brightnessContrast
        }
        if case .paint = l.content, l.name.hasPrefix(name), l.blend == .overlay, l.locks.canPaint { return true }
        return false
    }

    public static func makeLayer(sponge: Bool, in d: PhotonDocument) -> DocLayer {
        if sponge {
            var h = HueSaturation()
            h.master.saturation = -100
            var b = BrightnessContrast()
            b.contrast = -50
            var l = DocumentLayerOps.makeAdjustmentLayer(.hueSaturation, in: d)
            l.content = .adjustment(d.canvas.isGray ? .brightnessContrast(b) : .hueSaturation(h))
            l.name = spongeName
            l.mask = LayerMask(Mask(base: 0))                     // hidden until painted
            return l
        }
        var l = DocumentLayerOps.makePixelLayer(in: d)
        l.name = name
        l.blend = .overlay
        if case .paint(var p) = l.content {
            p.items.append(.fill(PaintFill(color: neutralGrey, area: DocumentSelection.all)))
            l.content = .paint(p)
        }
        return l
    }
}

// MARK: - Image ▸ Adjustments, Auto Tone / Contrast / Color

extension DocumentLayerOps {
    /// Image ▸ Adjustments: the adjustment as a layer above `active`, clipped to it (a Background or
    /// group can't be clipped to; above a clipped adjustment it joins that clipping group).
    @discardableResult
    public static func insertClippedAdjustment(_ adjustment: Adjustment, kind: Adjustment.Kind, name: String? = nil, active: UUID,
                                               in doc: inout PhotonDocument) -> UUID? {
        guard let a = doc.layer(active) else { return nil }
        var l = makeAdjustmentLayer(kind, in: doc)
        l.content = .adjustment(adjustment)
        if let name { l.name = name }
        if a.isBackground || a.isGroup { l.clipped = false }
        else if case .adjustment = a.content { l.clipped = a.clipped }   // joins a clipping group, never clips to an adjustment
        else { l.clipped = true }
        return insertNew(l, active: active, in: &doc)
    }
}

extension PSAutoLevels.Kind: CaseIterable {
    public static var allCases: [PSAutoLevels.Kind] { [.tone, .contrast, .color] }
    /// The menu item and the layer it makes.
    public var label: String {
        switch self {
        case .tone: "Auto Tone"
        case .contrast: "Auto Contrast"
        case .color: "Auto Color"
        }
    }
}

extension PSAutoLevels {
    /// Histograms of the visible composite, rendered with a 512 px long edge.
    public static func histograms(of doc: PhotonDocument, renderer: DocumentRenderer) -> Histograms? {
        let c = doc.canvas
        let scale = min(1, 512 / CGFloat(max(c.width, c.height)))
        let ext = CGRect(x: 0, y: 0, width: (CGFloat(c.width) * scale).rounded(.down), height: (CGFloat(c.height) * scale).rounded(.down))
        guard ext.width >= 1, ext.height >= 1 else { return nil }
        let w = Int(ext.width), h = Int(ext.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let whole = renderer.render(doc, scale: scale)
        if let inks = whole.carriedInk {
            // the channels as Levels counts them: 0 is all of an ink
            DocumentRenderer.context.render(inks.cmy.cropped(to: ext), toBitmap: &px, rowBytes: w * 4, bounds: ext, format: .RGBA8, colorSpace: nil)
            var h4 = Histograms(rgba: px)
            DocumentRenderer.context.render(inks.k.cropped(to: ext), toBitmap: &px, rowBytes: w * 4, bounds: ext, format: .RGBA8, colorSpace: nil)
            h4.black = Histograms(rgba: px).red
            return h4
        }
        DocumentRenderer.context.render(whole.cropped(to: ext), toBitmap: &px, rowBytes: w * 4, bounds: ext, format: .RGBA8,
                                        colorSpace: c.colorSpace.cgSpace)
        return Histograms(rgba: px)
    }
}

// MARK: - Select and Mask's outputs

extension RefineEdgeDocument {
    /// The matte onto a layer output (Layer Mask, New Layer, New Layer with Layer Mask). `pixels`:
    /// what `outputPixels` made, for outputs with new pixels. Returns the layer to select.
    public static func apply(_ m: SelectionMatte, pixels: OutputPixels?, output: RefineOutput, layer id: UUID?, in d: inout PhotonDocument,
                             package: DocumentPackage) throws -> UUID? {
        let layer = id.flatMap { d.layer($0) }
        switch output {
        case .selection, .newDocument: return nil
        case .layerMask:
            guard let l = layer else { throw RefineEdgeError.needsLayer }
            try setMask(m, layer: l.id, in: &d, package: package)
            return l.id
        case .newLayerWithMask:
            guard let l = layer else { throw RefineEdgeError.needsLayer }
            guard let pixels else { return try newLayerWithMask(m, layer: l.id, in: &d, package: package) }
            return try newPixelLayer(pixels, matte: m, asMask: true, name: DocumentLayerOps.copyName(l.name, in: d), above: l.id, in: &d, package: package)
        case .newLayer:
            guard let pixels else { return nil }
            let name = layer.map { DocumentLayerOps.copyName($0.name, in: d) } ?? d.nextLayerName()
            return try newPixelLayer(pixels, matte: m, asMask: false, name: name, above: layer?.id, in: &d, package: package)
        }
    }

    /// Output to New Document: the refined pixels on Layer 1 of a new document of the same canvas.
    public static func newDocument(_ m: SelectionMatte, pixels: OutputPixels, asMask: Bool, canvas: DocCanvas, package: DocumentPackage) throws -> PhotonDocument {
        var d = PhotonDocument(canvas: canvas)
        try newPixelLayer(pixels, matte: m, asMask: asMask, name: "Layer 1", above: nil, in: &d, package: package)
        return d
    }

    /// Whether `s` needs `outputPixels` made for `apply`.
    public static func needsPixels(_ s: RefineEdgeSettings) -> Bool {
        s.output == .newLayer || s.output == .newDocument || (s.decontaminate && s.output.allowsDecontaminate)
    }
}

// MARK: - Combining selections

extension DocumentSelection {
    /// `a` with `b` added, subtracted, intersected or in its place (nil: nothing selected). What
    /// geometry can't express becomes a frozen raster in the package.
    public static func combined(_ a: Mask?, _ b: Mask?, op: SelectionOp, canvas: CGSize, package: DocumentPackage) throws -> Mask? {
        guard let b else { return op == .replace || op == .intersect ? nil : a }
        switch combine(a, b, op: op) {
        case .mask(let m): return m
        case .raster:
            let s = rasterSize(canvas: canvas)
            return try frozenSelection(combineImage(a, b, op: op, width: s.width, height: s.height, rasters: rasters(package)), into: package)
        }
    }

    /// The selection moved by canvas px (a pixel selection is drawn again, shifted).
    public static func moved(_ m: Mask, dx: Double, dy: Double, canvas: CGSize, package: DocumentPackage) throws -> Mask {
        if let v = translated(m, dx: dx, dy: dy, canvas: canvas) { return v }
        let r = rasterSize(canvas: canvas)
        let kx = CGFloat(r.width) / canvas.width, ky = CGFloat(r.height) / canvas.height
        let img = image(m, width: r.width, height: r.height, rasters: rasters(package))
            .composited(over: CIImage(color: .black))
            .transformed(by: CGAffineTransform(translationX: dx * kx, y: -dy * ky))
            .cropped(to: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        return try frozenSelection(img, into: package)
    }
}

// MARK: - Copy, Copy Merged

public enum DocumentClipboard {
    /// The pixels Edit ▸ Copy takes (`layer` alone; nil: Copy Merged, everything visible) inside
    /// the selection's bounds, masked by it, and where they were on the canvas. Nil: nothing there.
    public static func pixels(_ d: PhotonDocument, layer: UUID?, selection sel: Mask?, renderer: DocumentRenderer) -> (image: CGImage, rect: CGRect)? {
        let c = d.canvas, canvasRect = CGRect(origin: .zero, size: d.size)
        let rasters = DocumentSelection.rasters(renderer.package)
        let bounds = (sel.flatMap { DocumentSelection.bounds($0, canvas: d.size, rasters: rasters) } ?? canvasRect).integral.intersection(canvasRect)
        guard !bounds.isEmpty else { return nil }
        var img = layer.map { renderer.render(d, layers: [$0], scale: 1) } ?? renderer.render(d, scale: 1)
        if let sel {
            let grey = DocumentSelection.image(sel, width: c.width, height: c.height, rasters: rasters)
            img = img.keepingInk { $0.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: grey]) }
        }
        // canvas top-left → Core Image's y-up
        let ci = CGRect(x: bounds.minX, y: CGFloat(c.height) - bounds.maxY, width: bounds.width, height: bounds.height)
        if c.hasPlanes {                                                        // carrying its inks, for a paste in Photon
            let at = CGAffineTransform(translationX: -ci.minX, y: -ci.minY)
            return DocumentPixels.cgImage(img.keepingInk { $0.cropped(to: canvasRect).cropped(to: ci).transformed(by: at) }, c.pixelFormat).map { ($0, bounds) }
        }
        if c.isFloat {                                                          // light, brighter than white too
            return DocumentPixels.cgImage(img.cropped(to: canvasRect).cropped(to: ci), c.pixelFormat).map { ($0, bounds) }
        }
        // a 16 Bits/Channel document copies 16-bit pixels
        guard let cg = DocumentRenderer.context.createCGImage(img.cropped(to: canvasRect).cropped(to: ci), from: ci, format: c.bitDepth == 16 ? .RGBA16 : .RGBA8,
                                                              colorSpace: c.colorSpace.cgSpace) else { return nil }
        return (cg, bounds)
    }
}

// MARK: - Fill Path, Stroke Path

extension PathEditing {
    /// The paint layer Fill / Stroke Path paint onto: the active one, or a new one above it.
    private static func paintTarget(active: UUID?, in d: inout PhotonDocument) -> UUID {
        if let a = active, let l = d.layer(a), case .paint = l.content, l.locks.canPaint, l.visible { return a }
        return DocumentLayerOps.insertNew(DocumentLayerOps.makePixelLayer(in: d), active: active, in: &d)
    }

    /// Fill Path (canvas px) with a colour. Returns the layer that got it.
    @discardableResult
    public static func fill(_ path: VectorPath, color: RGB, opacity: Double = 1, active: UUID?, in d: inout PhotonDocument) -> UUID? {
        let id = paintTarget(active: active, in: &d)
        guard let l = d.layer(id) else { return nil }
        PaintOps.append(.fill(PaintFill(color: color, area: fillArea(path, layer: l, in: d), opacity: opacity)), to: id, in: &d)
        return id
    }

    /// Stroke Path (canvas px) with a brush, one stroke per subpath. Returns the layer that got it.
    @discardableResult
    public static func stroke(_ path: VectorPath, color: RGB, size: Double, hardness: Double, opacity: Double, flow: Double, brush: BrushMark? = nil, active: UUID?,
                              in d: inout PhotonDocument) -> UUID? {
        let lines = strokePoints(path, spacing: CGFloat(max(1, size * 0.08)))
        guard !lines.isEmpty else { return nil }
        let id = paintTarget(active: active, in: &d)
        guard let l = d.layer(id) else { return nil }
        let sp = DocumentMaskSpace(layer: l, in: d, linked: true)
        for (i, pts) in lines.enumerated() {
            var s = sp.stroke(pts, diameter: size, hardness: hardness, flow: flow, opacity: opacity)
            s.brush = brush.map { BrushMark($0.settings, seed: $0.seed &+ UInt32(i), background: $0.background) }
            PaintOps.append(.stroke(PaintStroke(stroke: s, color: color)), to: id, in: &d)
        }
        return id
    }
}

// MARK: - Type ▸ Create Work Path, Convert to Shape

public enum TypeConvert {
    /// The text's outlines on the canvas (canvas px).
    public static func outline(_ t: TextContent, ppi: Double) -> VectorPath {
        let lay = TypeLayout(t, ppi: ppi)
        return bent(lay, t).applying(t.transform.affine(content: lay.size))
    }

    /// The letters' outlines in content px, through Warp Text when the text has it.
    private static func bent(_ lay: TypeLayout, _ t: TextContent) -> VectorPath {
        guard let p = LayerContent.text(t).placement, p.isWarped else { return lay.outline() }
        return lay.outline().mapped { p.warped($0, content: lay.size) }
    }

    /// Convert to Shape: the outlines as a shape filled with the text's colour. Nil when the text draws nothing.
    public static func shape(_ t: TextContent, ppi: Double) -> ShapeContent? {
        let lay = TypeLayout(t, ppi: ppi)
        let local = bent(lay, t)
        guard !local.isEmpty else { return nil }
        let b = local.bounds
        let path = local.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY))
        let tr = TextContent.moving(t.transform, contentPoint: b.origin, size: lay.size, to: .zero, size: b.size)
        return ShapeContent(path: path, fill: FillContent(.solid(TypeLayout.baseRun(t).color)), transform: tr)
    }
}
