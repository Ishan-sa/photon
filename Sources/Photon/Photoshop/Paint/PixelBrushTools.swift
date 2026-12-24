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
    /// "Load the brush after each stroke" / "Clean the brush after each stroke" (both on, as Photoshop).
    var loadAfterStroke = true
    var cleanAfterStroke = true
    var loadSolidColorsOnly = false
    /// What's in the brush now (canvas px).
    var load = PixelBrush.MixerBrushLoad()
    /// What loading the brush fills it with: the foreground colour, or the paint last ⌥-clicked.
    var loadSource: PixelPatch?
    /// The reservoir was ⌥-clicked from the canvas (else it holds the foreground colour).
    var loadedFromCanvas = false
    /// The foreground colour the reservoir was last filled with.
    var loadedColor: RGB?
    /// The brush has been loaded or cleaned at least once (before that it starts with the foreground).
    var started = false

    /// The "Useful mixer brush combinations" entry the settings match (nil: Custom).
    var preset: PixelBrush.MixerPreset? { PixelBrush.MixerPreset.matching(mixer) }
    func choose(_ p: PixelBrush.MixerPreset) { mixer = p.applied(to: mixer) }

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

    /// Load Brush: fills the reservoir with `color` (also a new foreground colour).
    func loadColor(_ color: RGB) {
        let p = PixelPatch(width: 1, height: 1, color: color)
        load.reservoir = p
        load.amount = 1
        loadSource = p
        loadedFromCanvas = false
        loadedColor = color
        started = true
    }

    /// ⌥-click: the paint under the brush fills the reservoir, and is what loading refills it with.
    func loadSample(_ p: PixelPatch) {
        load.reservoir = p
        load.amount = 1
        loadSource = p
        loadedFromCanvas = true
        loadedColor = nil
        started = true
    }

    /// Clean Brush: no paint, nothing picked up.
    func clean() {
        load = PixelBrush.MixerBrushLoad()
        started = true
    }

    /// Before a stroke: a brush never loaded starts with the foreground colour, and a new
    /// foreground colour (when it wasn't loaded from the canvas) loads it.
    func beforeStroke(foreground: RGB) {
        if !started { loadColor(foreground) }
        else if !loadedFromCanvas, let c = loadedColor, c != foreground { loadColor(foreground) }
    }

    /// After a stroke, Photoshop's load / clean toggles.
    func afterStroke(_ used: PixelBrush.MixerBrushLoad) {
        load = used
        load.afterStroke(load: loadAfterStroke, clean: cleanAfterStroke, source: loadSource)
    }
}

extension PSTool {
    var isPixelBrush: Bool { [.blur, .sharpen, .smudge, .mixerBrush].contains(self) }
}

/// The stroke being worked out, about screen resolution, shown over the canvas by `PaintPreview`.
@MainActor final class PixelBrushPreview {
    static let shared = PixelBrushPreview()
    /// Blur / Sharpen: the whole picture filtered, shown through `cov`.
    private var filtered: CGImage?
    private var cov: CGContext?
    /// The same through a brush with settings.
    private var build: BrushBuild?
    /// Smudge / Mixer: the picture, worked on.
    var patch: PixelPatch?
    private(set) var k: CGFloat = 1
    private var gradient: CGGradient?
    private var shown: PaintPreview { .shared }

    func begin(doc: DocumentModel, k: CGFloat, filtered: CGImage?, patch: PixelPatch?, size: CGSize, hardness: Double, selection: Mask?,
               brush: (mark: BrushMark, size: Double)? = nil) {
        end()
        self.k = k
        self.filtered = filtered
        self.patch = patch
        shown.begin(doc: doc, k: k, size: size, selection: selection)
        if filtered != nil, let brush {
            build = BrushBuild(brush.mark, size: brush.size, flow: 1, opacity: 1, W: Double(size.width), H: Double(size.height), area: CGRect(origin: .zero, size: size))
        } else if filtered != nil {
            cov = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)
            let hard = CGFloat(min(max(hardness / 100, 0), 0.99))
            gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: [1, 1, 1, 1, 0, 1], locations: [0, hard, 1], count: 3)
        }
    }

    /// Blur / Sharpen: more of the filtered picture shows (dabs in preview px, y down).
    func stamp(_ dabs: [CGPoint], radius: CGFloat) {
        guard let cov, let gradient, let filtered, let data = cov.data else { return }
        let H = CGFloat(cov.height), full = CGRect(x: 0, y: 0, width: cov.width, height: cov.height)
        for c in dabs {
            let q = CGPoint(x: c.x, y: H - c.y)
            cov.drawRadialGradient(gradient, startCenter: q, startRadius: 0, endCenter: q, endRadius: max(radius, 0.5), options: [])
        }
        shown.replace(PixelBrush.box(dabs, radius: radius, within: full)) { ctx, a in
            let here = CGRect(origin: .zero, size: a.size)
            // only this part of the coverage is copied
            guard let part = filtered.cropping(to: a),
                  let m = CGContext(data: data + Int(a.minY) * cov.bytesPerRow + Int(a.minX), width: Int(a.width), height: Int(a.height), bitsPerComponent: 8,
                                    bytesPerRow: cov.bytesPerRow, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
            else { return }
            ctx.clip(to: here, mask: m)
            ctx.draw(part, in: here)
        }
    }

    /// Blur / Sharpen with a brush with settings, to preview px `p`.
    func paint(_ p: CGPoint, _ pen: PenPoint) {
        guard let build, let filtered else { return }
        let r = build.add(p, pen)
        guard !r.isNull else { return }
        shown.replace(r) { ctx, a in
            guard let part = filtered.cropping(to: a), let m = build.picture(a)?.mask else { return }
            let here = CGRect(origin: .zero, size: a.size)
            ctx.clip(to: here, mask: m)
            ctx.draw(part, in: here)
        }
    }

    /// Smudge / Mixer: the patch's pixels in `rect` (preview px, top-left) show.
    func show(_ rect: CGRect) {
        guard let patch else { return }
        shown.replace(rect) { ctx, a in
            if let img = patch.cgImage(a) { ctx.draw(img, in: CGRect(origin: .zero, size: a.size)) }
        }
    }

    /// The stroke is in the document (`revision`): it stays up until the canvas shows it.
    func finish(revision: Int) {
        shown.finish(revision: revision)
        end()
    }

    func clear() { shown.clear(); end() }

    private func end() { filtered = nil; cov = nil; build = nil; patch = nil; gradient = nil }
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
    /// The stroke is on these alpha channels, not on a layer.
    private var alphas: [UUID] = []
    private var channelPreview: ChannelBrushPreview?
    private var tool: PSTool = .blur
    private var target: Where = .newLayer(above: nil)
    /// What the stroke reads, full canvas, canvas px.
    private var source: CGImage?
    private var points: [CGPoint] = []
    private var curve = StrokeCurve()
    private var lastFed: CGPoint = .zero
    private var radius: CGFloat = 1
    private var hardness: Double = 50
    private var previewDabber = PaintRaster.Dabber(spacing: 1)
    /// Smudge and Mixer with a brush with settings: its dabs on the preview.
    private var previewTips: TipWalker?
    private var mixerStart = PixelBrush.MixerBrushLoad()
    private var previewLoad = PixelBrush.MixerBrushLoad()
    private var finger: RGB?
    private var previewFinger: PixelBrush.Finger?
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
        if tool != .mixerBrush, doc.maskIsLocked(for: session.tool) { return }
        alphas = tool != .mixerBrush ? doc.greyTargets : []
        if !alphas.isEmpty { GreysWork.shared.land() }
        if alphas.isEmpty {
            guard let w = resolve(doc: doc, session: session) else { return }
            target = w
            let sampleAll = settings.sampleAll.contains(session.tool)
            guard let src = Self.source(for: w, sampleAll: sampleAll, doc: doc) else { NSSound.beep(); return }
            source = src
        }
        label = tool.label
        radius = max(0.5, session.brushSize / 2)
        hardness = session.brushHardness
        points = [e.point]
        LiveBrush.shared.begin(e, points: 1, doc: doc, session: session)
        event = e
        curve = StrokeCurve(tolerance: 0.25 / min(1, max(doc.viewScale, 0.01)))
        _ = curve.add(e.point)
        lastFed = e.point
        finger = nil
        if tool == .smudge, settings.fingerPainting != e.modifiers.contains(.option) { finger = session.foreground }
        if tool == .mixerBrush { prepareMixer(session: session) }
        active = true
        if alphas.isEmpty { beginPreview(doc: doc) } else {
            channelPreview = ChannelBrushPreview(job(session: session), on: alphas, doc: doc, scale: max(doc.viewScale, 0.01) * (NSScreen.main?.backingScaleFactor ?? 2))
        }
        addPreview([e.point])
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.brushSpot.point = e.point
        guard active, hypot(e.point.x - lastFed.x, e.point.y - lastFed.y) >= 0.5 else { return }
        lastFed = e.point
        event = e
        extend(curve.add(e.point))
    }

    private var event: CanvasEvent?

    private func extend(_ new: [(CGPoint, Double)]) {
        guard !new.isEmpty else { return }
        points += new.map(\.0)
        if let event { LiveBrush.shared.add(new.count, event) }
        addPreview(new.map(\.0))
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard active else { return }
        active = false
        defer { source = nil; points = []; previewTips = nil; LiveBrush.shared.end() }
        extend(hypot(e.point.x - lastFed.x, e.point.y - lastFed.y) >= 0.5 ? curve.add(e.point) : [])
        extend(curve.finish())
        if !alphas.isEmpty {
            let j = job(session: session), pkg = doc.package, sel = clip(doc: doc)
            GreysWork.shared.start(label, doc) { try DocumentChannels.brush(j, on: $0, selection: sel, in: &$1, package: pkg) }
            channelPreview = nil; alphas = []
            doc.maskToolState.lastPoint = points.last
            return
        }
        let before = doc.revision
        commit(doc: doc, session: session)
        if doc.revision != before { preview.finish(revision: doc.revision) } else { preview.clear() }
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) { doc.brushSpot.point = e?.point }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        BrushKeys.handle(event, doc: doc, session: session)
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(BrushRing(doc: doc, session: session, mapping: mapping))     // a tip too big to be the pointer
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
        case .alpha: session.alert = doc.channelRefusal(session.tool); return nil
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
            guard let l = doc.document.layer(id), l.isPlainBackground || Self.coversCanvas(l, doc.document) else { return .newLayer(above: id) }
            return .layer(id)
        }
    }

    static func coversCanvas(_ l: DocLayer, _ d: PhotonDocument) -> Bool { PixelBrush.coversCanvas(l, d) }

    /// The picture a stroke reads, canvas-sized (PixelBrush.source): the composite with Sample All
    /// Layers, the target's own pixels, or the look of the layer the new layer goes above.
    static func source(for w: Where, sampleAll: Bool, doc: DocumentModel) -> CGImage? {
        let layer: UUID? = switch w {
        case .layer(let id): id
        case .newLayer(let above): above
        }
        return PixelBrush.source(doc.document, layer: layer, sampleAll: sampleAll, renderer: doc.renderer)
    }

    /// The selection as the stroke's clip, in canvas space.
    private func clip(doc: DocumentModel) -> Mask? {
        guard let sel = doc.selection, !DocumentSelection.isAll(sel) else { return nil }
        return sel
    }

    // MARK: Mixer

    /// Before a stroke: the brush as the last stroke left it (PixelBrushSettings.afterStroke), or
    /// loaded with a new foreground colour.
    private func prepareMixer(session: DocumentSession) {
        settings.beforeStroke(foreground: session.foreground)
        mixerStart = settings.load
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
        s.loadSample(PixelBrush.sample(patch, at: CGPoint(x: p.x - box.minX, y: p.y - box.minY), radius: r, solid: s.loadSolidColorsOnly))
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
        let mark = LiveBrush.shared.mark
        previewTips = tool == .blur || tool == .sharpen ? nil : mark.flatMap { TipWalker($0, size: rk * 2, within: CGRect(x: 0, y: 0, width: w, height: h)) }
        switch tool {
        case .blur, .sharpen:
            var f = PixelBrush.focus(small, tool == .blur ? .blur : .sharpen, strength: settings.strength(tool),
                                     protectDetail: settings.protectDetail, scale: Double(k))
            if let fi = f { f = PixelBrush.apply(settings.mode(tool), result: fi, over: small) }
            preview.begin(doc: doc, k: k, filtered: f, patch: nil, size: CGSize(width: w, height: h), hardness: hardness, selection: doc.selection,
                          brush: mark.map { ($0, Double(rk * 2)) })
        default:
            previewLoad = mixerStart
            previewFinger = tool != .smudge ? nil : previewTips.map { .init(r: $0.r, strength: settings.smudgeStrength / 100, color: finger) }
                ?? .init(radius: rk, hardness: hardness, strength: settings.smudgeStrength / 100, color: finger)
            preview.begin(doc: doc, k: k, filtered: nil, patch: PixelPatch(cgImage: small), size: CGSize(width: w, height: h), hardness: hardness, selection: doc.selection)
        }
    }

    /// Dab spacing (px at the scale `r` is in): the smearing tools step finely.
    private func spacing(_ r: CGFloat) -> CGFloat {
        var j = PixelBrush.Job(kind: tool == .blur || tool == .sharpen ? .blur : .smudge, points: [], radius: r)
        j.hardness = hardness
        return j.spacing(r)
    }

    private func addPreview(_ new: [CGPoint]) {
        if let c = channelPreview { c.add(new); return }
        let k = preview.k
        if LiveBrush.shared.mark != nil { addTips(new); return }
        let dabs = new.flatMap { previewDabber.add(CGPoint(x: $0.x * k, y: $0.y * k)) }
        guard !dabs.isEmpty else { return }
        let rk = radius * k, centres = dabs.map(\.0)
        switch tool {
        case .blur, .sharpen:
            preview.stamp(centres, radius: rk)
        case .smudge:
            guard var patch = preview.patch else { return }
            preview.patch = nil                       // worked on in place, not copied
            previewFinger?.smudge(&patch, dabs: centres)
            preview.patch = patch
            preview.show(PixelBrush.box(centres, radius: rk, within: CGRect(x: 0, y: 0, width: patch.width, height: patch.height)))
        default:
            guard var patch = preview.patch else { return }
            preview.patch = nil
            PixelBrush.mix(&patch, dabs: centres, radius: rk, hardness: hardness, settings: settings.mixer, brush: &previewLoad, spacing: spacing(rk))
            preview.patch = patch
            preview.show(PixelBrush.box(centres, radius: rk, within: CGRect(x: 0, y: 0, width: patch.width, height: patch.height)))
        }
    }

    /// The same with a brush with settings.
    private func addTips(_ new: [CGPoint]) {
        let k = preview.k, pens = LiveBrush.shared.pens.suffix(new.count), at = zip(new.map { CGPoint(x: $0.x * k, y: $0.y * k) }, pens)
        if tool == .blur || tool == .sharpen { for (p, pen) in at { preview.paint(p, pen) }; return }
        let tips = at.flatMap { previewTips?.add($0, $1) ?? [] }
        guard !tips.isEmpty, let r = previewTips?.r, var patch = preview.patch else { return }
        preview.patch = nil
        if tool == .smudge { previewFinger?.smudge(&patch, dabs: tips) } else {
            PixelBrush.mix(&patch, dabs: tips, r: r, radius: radius * k, settings: settings.mixer, brush: &previewLoad, spacing: spacing(radius * k))
        }
        preview.patch = patch
        preview.show(PixelBrush.box(tips.map(\.centre), radius: CGFloat(r), within: CGRect(x: 0, y: 0, width: patch.width, height: patch.height)))
    }

    // MARK: Commit

    /// The stroke's settings for PhotonCore.
    private func job(session: DocumentSession) -> PixelBrush.Job {
        let kind: PixelBrush.Kind = switch tool {
        case .blur: .blur
        case .sharpen: .sharpen
        case .smudge: .smudge
        default: .mixer
        }
        var j = PixelBrush.Job(kind: kind, points: points, radius: radius)
        j.hardness = hardness
        j.strength = settings.strength(tool)
        j.protectDetail = settings.protectDetail
        j.mode = tool == .mixerBrush ? .normal : settings.mode(tool)
        j.finger = finger
        j.mixer = settings.mixer
        j.brush = LiveBrush.shared.mark
        j.pen = LiveBrush.shared.track(pressure: true)
        return j
    }

    /// Works the stroke out at full size and keeps it as one paint-layer stroke (one History step).
    private func commit(doc: DocumentModel, session: DocumentSession) {
        guard let src = source, !points.isEmpty else { return }
        let j = job(session: session)
        var load = mixerStart
        guard let (img, rect) = PixelBrush.work(j, source: src, brush: &load) else { return }
        if tool == .mixerBrush { settings.afterStroke(load) }
        let asset: String
        do { asset = try doc.package.addAsset(image: img, format: doc.document.canvas.pixelFormat) } catch { session.alert = error.localizedDescription; return }
        let sel = clip(doc: doc), target = target
        var painted: UUID?
        doc.change(label: label) { d in
            var id: UUID
            switch target {
            case .layer(let l): id = l; DocumentLayerOps.paintableBackground(l, in: &d)
            case .newLayer(let above): id = DocumentLayerOps.insertNew(DocumentLayerOps.makePixelLayer(in: d), active: above, in: &d)
            }
            guard let l = d.layer(id) else { return }
            PaintOps.append(.stroke(PixelBrush.stroke(j, asset: asset, rect: rect, layer: l, in: d, clip: sel)), to: id, in: &d)
            painted = id
        }
        if let painted { doc.selectedLayerIDs = [painted]; doc.targetsMask = false }
        doc.maskToolState.lastPoint = points.last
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
            PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: psBrushSizeHelp("⌃⌥-drag on the canvas"))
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
            PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: psBrushSizeHelp("⌃⌥-drag on the canvas"))
            PSValueField(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%", help: "⇧[ and ⇧] change it")
            divider
            loadSwatch
            Toggle(isOn: $s.loadAfterStroke) { Image(systemName: "paintbrush.pointed.fill") }
                .toggleStyle(.button).controlSize(.small).help("Load the brush after each stroke")
            Toggle(isOn: $s.cleanAfterStroke) { Image(systemName: "drop.degreesign.slash") }
                .toggleStyle(.button).controlSize(.small).help("Clean the brush after each stroke")
            presetMenu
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

    /// Photoshop's "Useful mixer brush combinations": sets Wet, Load and Mix; "Custom" when they
    /// match none.
    private var presetMenu: some View {
        Menu {
            ForEach(Array(PixelBrush.MixerPreset.groups.enumerated()), id: \.offset) { i, group in
                if i > 0 { Divider() }
                ForEach(group, id: \.self) { p in
                    Button { s.choose(p) } label: {
                        if s.preset == p { Label(p.label, systemImage: "checkmark") } else { Text(p.label) }
                    }
                }
            }
        } label: {
            Text(s.preset?.label ?? "Custom").frame(minWidth: 118, alignment: .leading)
        }
        .menuStyle(.borderlessButton).controlSize(.small).fixedSize()
        .help("Useful mixer brush combinations")
    }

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
