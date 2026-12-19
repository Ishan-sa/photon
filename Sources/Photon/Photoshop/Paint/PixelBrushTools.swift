import AppKit
import PhotonCore
import SwiftUI

// Blur, Sharpen and Smudge (Photoshop's group under the Gradient, no key) and the Mixer Brush (B
// group). They change the pixels already there, so a stroke is worked out on the patch it
// touches (PhotonCore PixelBrush) and kept as one stroke in a paint layer that paints that patch
// back: undoable, nothing else in the document changes, and the layer can be hidden or erased.
// Where it lands follows the painting tools (PaintTarget): a pixel layer that covers the canvas
// is changed itself; the Background, an image, text or shape layer, or a pixel layer placed
// elsewhere get a new pixel layer above them holding the changed pixels (they read that layer's
// look, or the composite with Sample All Layers). Masks and Quick Mask aren't painted by them.
//
// ⌥ switches Blur ↔ Sharpen for the stroke and turns Finger Painting on/off for Smudge; ⌥-click
// with the Mixer Brush loads it from the canvas.

/// The four tools' options (Photoshop's defaults).
@MainActor @Observable final class PixelBrushSettings {
    static let shared = PixelBrushSettings()

    var blurStrength: Double = 50
    var sharpenStrength: Double = 50
    var smudgeStrength: Double = 50
    /// Each tool's Mode.
    var modes: [PSTool: PhotonCore.BlendMode] = [:]
    /// Sample All Layers, per tool.
    var sampleAll: Set<PSTool> = []
    var protectDetail = true
    var fingerPainting = false

    // Mixer Brush
    var mixer = PixelBrush.Mixer(wet: 0.5, load: 0.5, mix: 0.5, flow: 1)
    var loadAfterStroke = true
    var cleanAfterStroke = true
    var loadSolidColorsOnly = false
    /// What's in the brush now (canvas px).
    var load = PixelBrush.MixerBrushLoad()
    /// The reservoir was ⌥-clicked from the canvas (else it holds the foreground colour).
    var loadedFromCanvas = false
    /// The foreground colour the reservoir was last filled with.
    var loadedColor: RGB?

    func mode(_ t: PSTool) -> PhotonCore.BlendMode { modes[t] ?? .normal }
    func strength(_ t: PSTool) -> Double {
        switch t {
        case .sharpen: sharpenStrength
        case .smudge: smudgeStrength
        default: blurStrength
        }
    }
    func setStrength(_ t: PSTool, _ v: Double) {
        switch t {
        case .sharpen: sharpenStrength = v
        case .smudge: smudgeStrength = v
        default: blurStrength = v
        }
    }

    /// Fills the reservoir with `color` (Load Brush, or a new foreground colour).
    func loadColor(_ color: RGB) {
        load.reservoir = PixelPatch(width: 1, height: 1, color: color)
        load.amount = 1
        loadedFromCanvas = false
        loadedColor = color
    }

    /// Clean Brush: no paint, nothing picked up.
    func clean() {
        load = PixelBrush.MixerBrushLoad()
        loadedFromCanvas = false
        loadedColor = nil
    }
}

extension PSTool {
    var isPixelBrush: Bool { [.blur, .sharpen, .smudge, .mixerBrush].contains(self) }
}

/// The stroke being worked out over the canvas (screen resolution), drawn by the tool's overlay.
@MainActor @Observable final class PixelBrushPreview {
    static let shared = PixelBrushPreview()
    private(set) var docID: UUID?
    /// Blur / Sharpen: the whole picture filtered, shown through `coverage`.
    private(set) var filtered: CGImage?
    private(set) var coverage: CGImage?
    /// Smudge / Mixer: the changed pixels (transparent elsewhere).
    private(set) var painted: CGImage?

    @ObservationIgnored var k: CGFloat = 1
    @ObservationIgnored private var cov: CGContext?
    @ObservationIgnored private var out: CGContext?
    @ObservationIgnored var patch: PixelPatch?
    @ObservationIgnored private var gradient: CGGradient?

    func begin(doc: UUID, k: CGFloat, filtered: CGImage?, patch: PixelPatch?, size: CGSize, hardness: Double) {
        clear()
        docID = doc
        self.k = k
        self.filtered = filtered
        self.patch = patch
        let w = max(1, Int(size.width)), h = max(1, Int(size.height))
        if filtered != nil {
            cov = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)
            let hard = CGFloat(min(max(hardness / 100, 0), 0.99))
            gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: [1, 1, 1, 1, 0, 1], locations: [0, hard, 1], count: 3)
        } else {
            out = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
    }

    /// Blur / Sharpen: more of the filtered picture shows (dabs in preview px, y down).
    func stamp(_ dabs: [CGPoint], radius: CGFloat) {
        guard let cov, let gradient else { return }
        let H = CGFloat(cov.height)
        for c in dabs {
            let q = CGPoint(x: c.x, y: H - c.y)
            cov.drawRadialGradient(gradient, startCenter: q, startRadius: 0, endCenter: q, endRadius: max(radius, 0.5), options: [])
        }
        coverage = cov.makeImage()
    }

    /// Smudge / Mixer: the patch's pixels in `rect` (preview px, top-left) go into the overlay.
    func show(_ rect: CGRect) {
        guard let out, let patch, let img = patch.cgImage(rect) else { return }
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: patch.width, height: patch.height))
        let y = CGFloat(out.height) - r.maxY
        out.clear(CGRect(x: r.minX, y: y, width: r.width, height: r.height))
        out.draw(img, in: CGRect(x: r.minX, y: y, width: r.width, height: r.height))
        painted = out.makeImage()
    }

    func clear() {
        docID = nil; filtered = nil; coverage = nil; painted = nil; cov = nil; out = nil; patch = nil; gradient = nil
    }
}

final class PixelBrushToolHandler: CanvasToolHandler {
    static let shared = PixelBrushToolHandler()

    enum Where {
        /// A paint layer covering the canvas: its own pixels.
        case layer(UUID)
        /// A new pixel layer above this one (nil: at the top).
        case newLayer(above: UUID?)
    }

    private var active = false
    private var tool: PSTool = .blur
    private var target: Where = .newLayer(above: nil)
    /// What the stroke reads, full canvas, canvas px.
    private var source: CGImage?
    private var points: [CGPoint] = []
    private var radius: CGFloat = 1
    private var hardness: Double = 50
    private var previewDabber = PaintRaster.Dabber(spacing: 1)
    private var mixerStart = PixelBrush.MixerBrushLoad()
    private var previewLoad = PixelBrush.MixerBrushLoad()
    private var finger: RGB?
    private var label = ""
    private var clipCache: (key: String, clip: Mask?)?

    private var settings: PixelBrushSettings { .shared }
    private var preview: PixelBrushPreview { .shared }

    // MARK: Events

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        active = false
        tool = session.tool
        // ⌥-click with the Mixer Brush: load it from the canvas
        if tool == .mixerBrush, e.modifiers.contains(.option) { loadFromCanvas(at: e.point, doc: doc, session: session); return }
        if tool == .blur, e.modifiers.contains(.option) { tool = .sharpen } else if tool == .sharpen, e.modifiers.contains(.option) { tool = .blur }
        guard let w = resolve(doc: doc, session: session) else { return }
        target = w
        let sampleAll = settings.sampleAll.contains(session.tool)
        guard let src = Self.source(for: w, sampleAll: sampleAll, doc: doc) else { NSSound.beep(); return }
        source = src
        label = tool.label
        radius = max(0.5, session.brushSize / 2)
        hardness = session.brushHardness
        points = [e.point]
        finger = nil
        if tool == .smudge, settings.fingerPainting != e.modifiers.contains(.option) { finger = session.foreground }
        if tool == .mixerBrush { prepareMixer(session: session) }
        active = true
        beginPreview(doc: doc)
        addPreview(e.point)
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.maskToolState.hover = e.point
        guard active, let last = points.last, hypot(e.point.x - last.x, e.point.y - last.y) >= 0.5 else { return }
        points.append(e.point)
        addPreview(e.point)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard active else { return }
        active = false
        defer { source = nil; points = [] }
        if let last = points.last, hypot(e.point.x - last.x, e.point.y - last.y) >= 0.5 { points.append(e.point) }
        commit(doc: doc, session: session)
        preview.clear()
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) { doc.maskToolState.hover = e?.point }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        BrushKeys.handle(event, doc: doc, session: session)
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(ZStack {
            PixelBrushPreviewOverlay(doc: doc, mapping: mapping)
            Canvas { ctx, _ in                       // a tip too big to be the pointer
                if let h = doc.maskToolState.hover {
                    BrushOutline.draw(in: &ctx, at: mapping.toView(h), diameter: session.brushSize * mapping.scale, hardness: session.brushHardness)
                }
            }
            .allowsHitTesting(false)
        })
    }

    var cursor: NSCursor { PSCursors.cursor(.brushCentre) }

    /// The brush tip (BrushTipCursors); ⌥ with the Mixer Brush: the sampling target.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(session.tool)
    }

    // MARK: Where and what

    /// Where the stroke goes, by the painting tools' rules (nil: refused, with the reason shown).
    private func resolve(doc: DocumentModel, session: DocumentSession) -> Where? {
        let name = session.tool.shortName
        switch PaintTarget.resolve(session.tool, doc: doc) {
        case .refuse(let why): session.alert = why; return nil
        case .quickMask:
            session.alert = "Could not use the \(name) because Quick Mask is on."; return nil
        case .mask, .imageErase:
            if doc.targetsMask || doc.targetsFilterMask {
                session.alert = "Could not use the \(name) on a mask: Photon's \(name) works on pixels. Target the layer instead."
                return nil
            }
            return .newLayer(above: doc.activeLayerID)                       // an adjustment or fill layer
        case .ask(let id):
            guard PaintToolHandler.askNewLayer(over: id, tool: session.tool, doc: doc) else { return nil }
            return .newLayer(above: id)
        case .newLayer(let above): return .newLayer(above: above)
        case .pixels(let id):
            guard let l = doc.document.layer(id), Self.coversCanvas(l, doc.document) else { return .newLayer(above: id) }
            return .layer(id)
        }
    }

    /// A paint layer exactly over the canvas (its pixels are canvas pixels).
    static func coversCanvas(_ l: DocLayer, _ d: PhotonDocument) -> Bool {
        guard case .paint(let p) = l.content else { return false }
        return p.width == d.canvas.width && p.height == d.canvas.height && p.transform == .centred(in: d.canvas)
    }

    /// The picture a stroke reads, canvas-sized: the composite (Sample All Layers), the target's
    /// own pixels, or the look of the layer the new layer goes above.
    static func source(for w: Where, sampleAll: Bool, doc: DocumentModel) -> CGImage? {
        let d = doc.document, r = doc.renderer
        let rect = CGRect(x: 0, y: 0, width: d.canvas.width, height: d.canvas.height)
        if !sampleAll, case .layer(let id) = w {
            return DocHistoryBrush.layerRaster(id, in: d, width: d.canvas.width, height: d.canvas.height, renderer: r)
        }
        var img: CIImage
        if !sampleAll, case .newLayer(let above?) = w, let l = d.layer(above), !isFullCanvasEffect(l) {
            img = r.render(d, layers: [above], scale: 1)
        } else {
            img = r.render(d, scale: 1)
        }
        img = img.cropped(to: rect)
        return r.cgImage(img, colorSpace: d.canvas.colorSpace)
    }

    /// Adjustment and fill layers: their look is the whole picture's, so they read the composite.
    private static func isFullCanvasEffect(_ l: DocLayer) -> Bool {
        switch l.content {
        case .adjustment, .fill, .group: true
        default: false
        }
    }

    /// The selection as the stroke's clip, in canvas space.
    private func clip(doc: DocumentModel) -> Mask? {
        guard let sel = doc.selection, !DocumentSelection.isAll(sel) else { return nil }
        return sel
    }

    // MARK: Mixer

    /// Before a stroke: the reservoir refilled (Load the brush after each stroke, or a new
    /// foreground colour) and the bristles cleaned (Clean the brush after each stroke).
    private func prepareMixer(session: DocumentSession) {
        let s = settings
        if s.load.reservoir == nil && !s.loadedFromCanvas && s.loadedColor == nil && s.load.pickup == nil {
            s.loadColor(session.foreground)                     // first use: loaded with the foreground
        } else if s.loadedColor != nil, s.loadedColor != session.foreground {
            s.loadColor(session.foreground)                     // a new foreground colour loads it
        } else if s.loadAfterStroke, s.load.reservoir != nil || s.loadedColor != nil {
            if s.load.reservoir == nil, let c = s.loadedColor { s.loadColor(c) }
            s.load.amount = 1
        }
        if s.cleanAfterStroke { s.load.pickup = nil }
        mixerStart = s.load
    }

    /// ⌥-click: the paint under the brush goes into the reservoir (its average with Load Solid
    /// Colors Only).
    private func loadFromCanvas(at p: CGPoint, doc: DocumentModel, session: DocumentSession) {
        let w = resolve(doc: doc, session: session) ?? .newLayer(above: doc.activeLayerID)
        guard let src = Self.source(for: w, sampleAll: true, doc: doc) else { return }
        let r = max(1, session.brushSize / 2)
        let box = CGRect(x: p.x - r - 1, y: p.y - r - 1, width: 2 * r + 2, height: 2 * r + 2).integral
            .intersection(CGRect(x: 0, y: 0, width: src.width, height: src.height))
        guard !box.isEmpty, let crop = src.cropping(to: box), let patch = PixelPatch(cgImage: crop) else { return }
        let s = settings
        s.load.reservoir = PixelBrush.sample(patch, at: CGPoint(x: p.x - box.minX, y: p.y - box.minY), radius: r, solid: s.loadSolidColorsOnly)
        s.load.amount = 1
        s.loadedFromCanvas = true
        s.loadedColor = nil
    }

    // MARK: Preview

    private func beginPreview(doc: DocumentModel) {
        guard let src = source else { return }
        let c = doc.document.canvas
        let backing = NSScreen.main?.backingScaleFactor ?? 2
        let k = min(1, max(doc.viewScale, 0.01) * backing, 1600 / CGFloat(max(c.width, c.height, 1)))
        let w = max(1, Int((CGFloat(c.width) * k).rounded())), h = max(1, Int((CGFloat(c.height) * k).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .medium
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return }
        let rk = radius * k
        previewDabber = PaintRaster.Dabber(spacing: spacing(rk))
        switch tool {
        case .blur, .sharpen:
            var f = PixelBrush.focus(small, tool == .blur ? .blur : .sharpen, strength: settings.strength(tool),
                                     protectDetail: settings.protectDetail, scale: Double(k))
            if let fi = f { f = PixelBrush.apply(settings.mode(tool), result: fi, over: small) }
            preview.begin(doc: doc.id, k: k, filtered: f, patch: nil, size: CGSize(width: w, height: h), hardness: hardness)
        default:
            previewLoad = mixerStart
            preview.begin(doc: doc.id, k: k, filtered: nil, patch: PixelPatch(cgImage: small), size: CGSize(width: w, height: h), hardness: hardness)
        }
    }

    /// Dab spacing (px at the scale `r` is in): the smearing tools step finely.
    private func spacing(_ r: CGFloat) -> CGFloat {
        tool == .blur || tool == .sharpen ? PaintRaster.dabSpacing(radius: r, hardness: hardness / 100, spacing: nil) : max(0.5, r * 0.2)
    }

    private func addPreview(_ p: CGPoint) {
        let k = preview.k
        let dabs = previewDabber.add(CGPoint(x: p.x * k, y: p.y * k))
        guard !dabs.isEmpty else { return }
        let rk = radius * k, centres = dabs.map(\.0)
        switch tool {
        case .blur, .sharpen:
            preview.stamp(centres, radius: rk)
        case .smudge:
            guard var patch = preview.patch else { return }
            PixelBrush.smudge(&patch, dabs: centres, radius: rk, hardness: hardness, strength: settings.smudgeStrength / 100, finger: finger)
            preview.patch = patch
            preview.show(PixelBrush.box(centres, radius: rk, within: CGRect(x: 0, y: 0, width: patch.width, height: patch.height)))
        default:
            guard var patch = preview.patch else { return }
            PixelBrush.mix(&patch, dabs: centres, radius: rk, hardness: hardness, settings: settings.mixer, brush: &previewLoad, spacing: spacing(rk))
            preview.patch = patch
            preview.show(PixelBrush.box(centres, radius: rk, within: CGRect(x: 0, y: 0, width: patch.width, height: patch.height)))
        }
    }

    // MARK: Commit

    /// Works the stroke out at full size and keeps it as one paint-layer stroke (one History step).
    private func commit(doc: DocumentModel, session: DocumentSession) {
        guard let src = source, !points.isEmpty else { return }
        let canvasRect = CGRect(x: 0, y: 0, width: src.width, height: src.height)
        let focus = tool == .blur || tool == .sharpen
        let margin = focus ? PixelBrush.focusMargin(strength: settings.strength(tool)) : 0
        let inner = PixelBrush.box(points, radius: radius, within: canvasRect)
        let outer = PixelBrush.box(points, radius: radius, margin: margin, within: canvasRect)
        guard !inner.isEmpty, let outerImg = src.cropping(to: outer), let base = src.cropping(to: inner) else { return }
        var result: CGImage?
        switch tool {
        case .blur, .sharpen:
            guard let f = PixelBrush.focus(outerImg, tool == .blur ? .blur : .sharpen, strength: settings.strength(tool),
                                           protectDetail: settings.protectDetail),
                  let cropped = f.cropping(to: inner.offsetBy(dx: -outer.minX, dy: -outer.minY)) else { return }
            result = PixelBrush.apply(settings.mode(tool), result: cropped, over: base)
        case .smudge:
            guard var patch = PixelPatch(cgImage: base) else { return }
            let local = points.map { CGPoint(x: $0.x - inner.minX, y: $0.y - inner.minY) }
            PixelBrush.smudge(&patch, dabs: PixelBrush.dabs(local, spacing: spacing(radius)), radius: radius, hardness: hardness,
                              strength: settings.smudgeStrength / 100, finger: finger)
            result = patch.cgImage().flatMap { PixelBrush.apply(settings.mode(.smudge), result: $0, over: base) }
        default:
            guard var patch = PixelPatch(cgImage: base) else { return }
            let local = points.map { CGPoint(x: $0.x - inner.minX, y: $0.y - inner.minY) }
            var load = mixerStart
            PixelBrush.mix(&patch, dabs: PixelBrush.dabs(local, spacing: spacing(radius)), radius: radius, hardness: hardness,
                           settings: settings.mixer, brush: &load, spacing: spacing(radius))
            settings.load = load
            result = patch.cgImage()
        }
        guard let result else { return }
        let asset: String
        do { asset = try doc.package.addAsset(image: result) } catch { session.alert = error.localizedDescription; return }
        let W = Double(src.width), H = Double(src.height)
        let rect = [Double(inner.minX) / W, Double(inner.minY) / H, Double(inner.width) / W, Double(inner.height) / H]
        let pts = points, diameter = Double(radius * 2), hard = focus ? hardness / 100 : 1, sel = clip(doc: doc)
        var painted: UUID?
        doc.change(label: label) { d in
            var id: UUID
            switch target {
            case .layer(let l): id = l
            case .newLayer(let above): id = DocumentLayerOps.insertNew(DocumentLayerOps.makePixelLayer(in: d), active: above, in: &d)
            }
            guard let l = d.layer(id) else { return }
            var s = PaintOps.stroke(pts, layer: l, in: d, color: .black, diameter: diameter, hardness: hard, opacity: 1, flow: 1,
                                    spacing: nil, aliased: false, erase: false, clip: sel)
            s.sourceAssetID = asset
            s.sourceRect = rect
            PaintOps.append(.stroke(s), to: id, in: &d)
            painted = id
        }
        if let painted { doc.selectedLayerIDs = [painted]; doc.targetsMask = false }
        doc.maskToolState.lastPoint = points.last
    }
}

/// The stroke so far over the canvas.
struct PixelBrushPreviewOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    var preview = PixelBrushPreview.shared

    var body: some View {
        if preview.docID == doc.id {
            let size = mapping.canvasSize
            ZStack {
                if let f = preview.filtered, let cov = preview.coverage {
                    Image(decorative: f, scale: 1).resizable().interpolation(.medium)
                        .mask(Image(decorative: cov, scale: 1).resizable().interpolation(.medium).luminanceToAlpha())
                }
                if let p = preview.painted {
                    Image(decorative: p, scale: 1).resizable().interpolation(.medium)
                }
            }
            .frame(width: size.width * mapping.scale, height: size.height * mapping.scale)
            .rotationEffect(.radians(mapping.rotation))
            .position(mapping.center)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Options bars

struct FocusToolOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var s = PixelBrushSettings.shared

    var body: some View {
        let t = session.tool
        HStack(spacing: 10) {
            PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: "[ and ] change it; ⌃⌥-drag on the canvas")
            PSValueField(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%", help: "⇧[ and ⇧] change it")
            divider
            Text("Mode:").foregroundStyle(.secondary)
            Picker("", selection: Binding(get: { s.mode(t) }, set: { s.modes[t] = $0 })) {
                ForEach(PixelBrush.modes, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden().controlSize(.small).fixedSize()
            PSValueField(title: "Strength", value: Binding(get: { s.strength(t) }, set: { s.setStrength(t, $0) }), range: 1...100, unit: "%",
                         help: t == .smudge ? "How far the smudge carries" : "How much each stroke changes")
            divider
            Toggle("Sample All Layers", isOn: Binding(get: { s.sampleAll.contains(t) }, set: { v in
                if v { s.sampleAll.insert(t) } else { s.sampleAll.remove(t) }
            }))
            .toggleStyle(.checkbox).controlSize(.small)
            if t == .sharpen {
                Toggle("Protect Detail", isOn: $s.protectDetail).toggleStyle(.checkbox).controlSize(.small)
                    .help("Sharpens gently, keeping pixelation down")
            }
            if t == .smudge {
                Toggle("Finger Painting", isOn: $s.fingerPainting).toggleStyle(.checkbox).controlSize(.small)
                    .help("Each stroke starts with the foreground colour (or hold ⌥)")
            }
            divider
            Text(hint(t)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }

    private func hint(_ t: PSTool) -> String {
        let n = doc.map { PaintTarget.hint(t, doc: $0) } ?? ""
        switch t {
        case .blur: return n + "  ·  ⌥: Sharpen"
        case .sharpen: return n + "  ·  ⌥: Blur"
        default: return n + "  ·  ⌥: Finger Painting"
        }
    }
}

struct MixerBrushOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var s = PixelBrushSettings.shared

    var body: some View {
        HStack(spacing: 10) {
            PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: "[ and ] change it; ⌃⌥-drag on the canvas")
            PSValueField(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%", help: "⇧[ and ⇧] change it")
            divider
            loadSwatch
            Toggle(isOn: $s.loadAfterStroke) { Image(systemName: "paintbrush.pointed.fill") }
                .toggleStyle(.button).controlSize(.small).help("Load the brush after each stroke")
            Toggle(isOn: $s.cleanAfterStroke) { Image(systemName: "drop.degreesign.slash") }
                .toggleStyle(.button).controlSize(.small).help("Clean the brush after each stroke")
            divider
            PSValueField(title: "Wet", value: percent(\.wet), range: 0...100, unit: "%", help: "How much paint the brush picks up from the canvas")
            PSValueField(title: "Load", value: percent(\.load), range: 1...100, unit: "%", help: "How much paint the reservoir holds: low loads dry out sooner")
            PSValueField(title: "Mix", value: percent(\.mix), range: 0...100, unit: "%", help: "Canvas paint to reservoir paint (needs some Wet)")
                .disabled(s.mixer.wet == 0)
            PSValueField(title: "Flow", value: percent(\.flow), range: 1...100, unit: "%", help: "How fast paint goes on")
            divider
            Toggle("Sample All Layers", isOn: Binding(get: { s.sampleAll.contains(.mixerBrush) }, set: { v in
                if v { s.sampleAll.insert(.mixerBrush) } else { s.sampleAll.remove(.mixerBrush) }
            }))
            .toggleStyle(.checkbox).controlSize(.small)
            Text("⌥-click loads paint from the image").foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }

    private func percent(_ kp: WritableKeyPath<PixelBrush.Mixer, Double>) -> Binding<Double> {
        Binding(get: { (s.mixer[keyPath: kp] * 100).rounded() }, set: { s.mixer[keyPath: kp] = $0 / 100 })
    }

    /// The current brush load (what's in the reservoir), with Photoshop's Load / Clean menu.
    private var loadSwatch: some View {
        Menu {
            Button("Load Brush") { s.loadColor(session.foreground) }
            Button("Clean Brush") { s.clean() }
            Divider()
            Toggle("Load Solid Colors Only", isOn: $s.loadSolidColorsOnly)
        } label: {
            ZStack {
                if let r = s.load.reservoir, let img = r.cgImage() {
                    Image(decorative: img, scale: 1).resizable().interpolation(.medium)
                } else {
                    Image(systemName: "circle.slash").foregroundStyle(.secondary)        // a clean, empty brush
                }
            }
            .frame(width: 18, height: 18)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.3), lineWidth: 1))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Current brush load: Load Brush, Clean Brush, Load Solid Colors Only")
    }
}
