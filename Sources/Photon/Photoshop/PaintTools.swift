import AppKit
import PhotonCore
import SwiftUI

// Owner: painting agent. Brush/Pencil/Eraser/Gradient on paint layers (and on masks via the
// existing MaskPaintToolHandler), Paint Bucket, the Color Picker, brush settings, opacity keys.
//
// Where a stroke lands follows Photoshop (`PaintTarget.resolve`):
// - Quick Mask on: the selection (QuickMaskPainter, through the mask painter).
// - A targeted layer mask, or an adjustment/fill layer: its mask (MaskPaintToolHandler).
// - A paint layer: its pixels, as one `PaintItem` per stroke/drag/click (one History step each).
// - The Background (a photo or a colour fill here, never pixels): a new pixel layer "Layer N" is
//   made above it, silently, and painted; it becomes the active layer. The Eraser paints the
//   background colour there, which is what erasing Photoshop's Background looks like.
// - A smart object, text or shape layer: Photoshop's "can't paint this" alert, offering to paint a
//   new layer above it instead (nothing is rasterized). The Eraser on a smart object keeps adding
//   non-destructive erase strokes.
// - A group, a hidden layer or locked pixels: Photoshop's refusal.
// - An alpha channel selected in the Channels panel: that channel, in greys. With only some colour
//   channels selected, the paint goes to those of the layer; the Eraser paints the background
//   colour there (and on an alpha channel), as in Photoshop.
// Painting respects the selection: strokes and gradients carry it as their clip, bucket fills are
// limited to it.

/// Decides what Brush, Pencil, Eraser and Gradient act on (paint pixels, a mask, Quick Mask) and paints.
final class PaintToolHandler: CanvasToolHandler {
    static let shared = PaintToolHandler()

    /// Non-interactive runs (the harness): the answer to the "paint a new layer?" alert.
    static var answerOverride: Bool?

    private enum Mode {
        case idle
        /// Forwarding the gesture to another handler (mask painter, Quick Mask).
        case delegate(CanvasToolHandler)
        /// ⌥ held: a temporary Eyedropper.
        case sample
        /// A brush/pencil stroke shown in the preview overlay.
        case stroke
        /// An erase stroke on a paint layer, updated live in the document.
        case erase
        /// A stroke on the alpha channels, shown by ChannelPreview until it's done.
        case alpha
        case gradient
    }

    private var mode = Mode.idle
    private var layerID: UUID?
    /// Painting alpha channels: a layer the size of the canvas that the strokes are measured on.
    private var standIn: DocLayer?
    private var alphas: [UUID] = []
    /// Dodge or Burn on the alpha channels: how the stroke paints.
    private var tone: (color: RGB, mode: PhotonCore.BlendMode, opacity: Double)?
    /// The colour channels the paint goes to (nil = all, or the new layer's own).
    private var channels: ColorChannels?
    private var points: [CGPoint] = []
    private var pressures: [Double] = []
    /// Where the brush is (it trails the pointer by the smoothing distance).
    private var brush: CGPoint = .zero
    private var color = RGB.black
    private var erasing = false
    private var clip: Mask?
    private var label = ""
    /// The paint goes on a new layer made for it.
    private var ownLayer = false
    private var startView: CGPoint = .zero
    /// Clips already made for a selection on a layer (re-freezing a pixel selection per stroke is slow).
    private var clipCache: (key: String, clip: Mask?)?

    // MARK: Events

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        mode = .idle
        let tool = session.tool
        if e.modifiers.contains(.option), [.brush, .pencil].contains(tool), !doc.maskToolState.pickingColorRange {
            mode = .sample
            Self.sample(e.point, doc: doc, session: session)
            return
        }
        // Erase to History (the checkbox, or ⌥ while erasing): the History Brush with the Eraser's tip
        if tool == .eraser, PaintSettings.shared.eraseToHistory || e.modifiers.contains(.option), !doc.quickMask {
            if doc.greyTargets.isEmpty, doc.partialColors == nil, let why = doc.channelRefusal("Erase to History") { session.alert = why; return }
            mode = .delegate(HistoryBrushToolHandler.shared)
            HistoryBrushToolHandler.shared.down(e, doc: doc, session: session)
            return
        }
        let target = PaintTarget.resolve(tool, doc: doc)
        switch target {
        // on a layer mask in a Mode: its greys, as on an alpha channel (the mask painter knows only Normal)
        case .mask where doc.greyMask != nil && !doc.targetsFilterMask && BrushMode.current(for: tool).fill.blend != .normal:
            if doc.maskIsLocked(for: tool) { return }
            beginAlpha(e, doc.greyTargets, doc: doc, session: session)
        case .quickMask, .mask, .imageErase:
            mode = .delegate(MaskPaintToolHandler.shared)
            MaskPaintToolHandler.shared.down(e, doc: doc, session: session)
            return
        case .refuse(let why):
            session.alert = why
            return
        case .alpha(let ids): beginAlpha(e, ids, doc: doc, session: session)
        case .ask(let id):
            guard Self.askNewLayer(over: id, tool: tool, doc: doc) else { return }
            if Self.answerOverride == nil {               // the alert took the click: paint from the next one
                Self.makeLayer(above: id, doc: doc, label: "New Layer")
                return
            }
            begin(e, layer: nil, above: id, doc: doc, session: session)
        case .newLayer(let above):
            begin(e, layer: nil, above: above, doc: doc, session: session)
        case .pixels(let id):
            begin(e, layer: id, above: nil, doc: doc, session: session)
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.brushSpot.point = e.point
        switch mode {
        case .idle: return
        case .delegate(let h): h.drag(e, doc: doc, session: session)
        case .sample: Self.sample(e.point, doc: doc, session: session)
        case .gradient: dragGradient(e, doc: doc)
        case .stroke, .erase, .alpha: dragStroke(e, doc: doc, session: session)
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        defer { mode = .idle; layerID = nil; points = []; pressures = []; clip = nil; standIn = nil; alphas = []; channels = nil; tone = nil; LiveBrush.shared.end() }
        switch mode {
        case .idle, .sample: return
        case .delegate(let h): h.up(e, doc: doc, session: session)
        case .gradient: commitGradient(e, doc: doc, session: session)
        case .stroke, .erase, .alpha: commitStroke(e, doc: doc, session: session)
        }
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        doc.brushSpot.point = e?.point
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        BrushKeys.handle(event, doc: doc, session: session)
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(ZStack {
            if session.tool == .eraser, PaintSettings.shared.eraserMode == .block {
                // the Block eraser's cursor: its fixed-size square
                Canvas { ctx, _ in
                    guard let h = doc.brushSpot.point else { return }
                    let c = mapping.toView(h), k = PaintOps.EraserMode.blockScreenSize / 2
                    let r = CGRect(x: c.x - k, y: c.y - k, width: 2 * k, height: 2 * k)
                    ctx.stroke(Path(r), with: .color(.black.opacity(0.8)), lineWidth: 1)
                    ctx.stroke(Path(r.insetBy(dx: 1, dy: 1)), with: .color(.white.opacity(0.8)), lineWidth: 1)
                }
                .allowsHitTesting(false)
            } else {
                MaskToolOverlay(doc: doc, session: session, mapping: mapping)
            }
        })
    }

    var cursor: NSCursor { PSCursors.cursor(.brushCentre) }

    /// The brush tip's centre (the ring is the overlay); Caps Lock: precise; ⌥ with Brush or
    /// Pencil: the eyedropper; Gradient: the crosshair.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(session.tool)
    }

    // MARK: Targets

    /// Photoshop's alert for a layer that isn't pixels; true = paint a new layer above it.
    static func askNewLayer(over id: UUID, tool: PSTool, doc: DocumentModel) -> Bool {
        if let a = answerOverride { return a }
        guard let l = doc.document.layer(id) else { return false }
        let alert = NSAlert()
        switch l.content {
        case .image:
            alert.messageText = "Could not use the \(tool.shortName) because the smart object is not directly editable."
            alert.informativeText = "“\(l.name)” is a smart object, so it isn't painted on. Paint on a new layer above it instead?"
        default:
            alert.messageText = "This \(l.kindLabel.lowercased()) can't be painted on."
            alert.informativeText = "“\(l.name)” stays editable as it is. Paint on a new layer above it instead?"
        }
        alert.addButton(withTitle: "Create New Layer")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// A new pixel layer above `above` (or at the top), made the active layer, as one History step.
    @discardableResult
    static func makeLayer(above: UUID?, doc: DocumentModel, label: String) -> UUID? {
        var id: UUID?
        doc.change(label: label) { d in
            id = DocumentLayerOps.insertNew(DocumentLayerOps.makePixelLayer(in: d), active: above, in: &d)
            if let id, let c = doc.partialColors { d.update(id) { $0.blend(only: c, in: doc.document.canvas.colorSpace) } }
        }
        if let id { doc.selectedLayerIDs = [id]; doc.targetsMask = false }
        return id
    }

    /// The selection as a clip for paint layer `id` (cached per selection and placement).
    private func clipFor(_ id: UUID, doc: DocumentModel) -> Mask? {
        guard let sel = doc.selection, let l = doc.document.layer(id) else { return nil }
        let key = "\(doc.id)|\(doc.selectionRevision)|\(id)|\(String(describing: l.content.transform))"
        if let c = clipCache, c.key == key { return c.clip }
        let clip = try? PaintOps.clip(sel, for: l, in: doc.document, package: doc.package)
        clipCache = (key, clip)
        return clip
    }

    // MARK: Strokes and gradients

    /// Starts painting on paint layer `layer`, or on a new one above `above` (one History step with the paint).
    private func begin(_ e: CanvasEvent, layer: UUID?, above: UUID?, doc: DocumentModel, session: DocumentSession) {
        let tool = session.tool
        label = tool.label
        doc.beginGesture(label: label)
        var id = layer
        let partial = doc.partialColors
        channels = layer == nil ? nil : partial
        let onBackground = layer == nil && (above.flatMap { doc.document.layer($0) }?.isBackground ?? false)
        if id == nil {
            doc.live { d in
                id = DocumentLayerOps.insertNew(DocumentLayerOps.makePixelLayer(in: d), active: above, in: &d)
                if let id, let partial { d.update(id) { $0.blend(only: partial, in: doc.document.canvas.colorSpace) } }
                // a gradient on a layer of its own mixes with what is under it
                if let id, tool == .gradient { d.update(id) { $0.blend = PaintSettings.shared.gradientMode.blend } }
            }
            if let id { doc.selectedLayerIDs = [id]; doc.targetsMask = false }
        }
        ownLayer = layer == nil
        if let id, doc.document.layer(id)?.isPlainBackground == true { doc.live { DocumentLayerOps.paintableBackground(id, in: &$0) } }
        guard let id else { doc.endGesture(); return }
        layerID = id
        startView = e.viewPoint
        if tool == .gradient {
            mode = .gradient
            doc.maskToolState.gradientStart = e.point
            doc.maskToolState.gradientEnd = e.point
            doc.maskToolState.gradientRadial = PaintSettings.shared.gradientStyle == .radial
            return
        }
        // the Eraser on what was the Background paints the background colour (and on a layer
        // whose transparent pixels are locked: PaintOps turns the erase into paint)
        erasing = tool == .eraser && !onBackground && !(layer == nil && partial != nil)
        color = tool == .eraser ? session.background : session.foreground
        if let partial { color = partial.paintColor(color, in: doc.document.canvas.colorSpace) }
        clip = clipFor(id, doc: doc)
        startStroke(e, doc: doc, session: session)
        let s = PaintSettings.shared
        // (a Background has no transparent pixels: its lock changes nothing)
        let locked = doc.document.layer(id).map { $0.locks.transparency && !$0.isBackground } == true
        // the preview overlay can't show these exactly: paint the real stroke, live
        let live = erasing || locked || partial != nil || brushMode(doc: doc, session: session) != .normal || eraserMode(session) == .block
            || LiveBrush.shared.mark == nil && !s.pressure.subtracting(.size).isEmpty
        if live {
            mode = .erase
            let item = stroke(doc: doc, session: session)
            doc.live { d in if let it = item { PaintOps.append(.stroke(it), to: id, in: &d) } }
        } else {
            mode = .stroke
            let pencil = tool == .pencil || eraserMode(session) == .pencil
            if let mark = LiveBrush.shared.mark {
                PaintPreview.shared.begin(doc: doc, mark: mark, color: color, diameter: session.brushSize, flow: pencil ? 1 : session.brushFlow / 100,
                                          opacity: session.brushOpacity / 100, aliased: pencil, selection: doc.selection)
                feedPreview(from: 0)
                return
            }
            PaintPreview.shared.begin(doc: doc, color: color, diameter: session.brushSize, hardness: pencil ? 1 : session.brushHardness / 100,
                                      flow: pencil ? 1 : session.brushFlow / 100, opacity: session.brushOpacity / 100,
                                      spacing: s.spacing / 100, aliased: pencil, selection: doc.selection)
            for (p, pr) in zip(points, pressures) { PaintPreview.shared.add(p, pressure: pr) }
        }
    }

    /// The first point of a stroke; ⇧ joins it to the last one.
    private func startStroke(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if e.modifiers.contains(.shift), let lp = doc.maskToolState.lastPoint { points = [lp, e.point] } else { points = [e.point] }
        LiveBrush.shared.begin(e, points: points.count, doc: doc, session: session) { [weak self, weak doc] in if let doc { self?.rest(doc: doc, session: session) } }
        last = e; moved = ProcessInfo.processInfo.systemUptime
        pressures = points.map { _ in pressureOn ? e.pressure : 1 }
        curve = StrokeCurve(tolerance: 0.25 / min(1, max(doc.viewScale, 0.01)))
        _ = curve.add(e.point, pressure: pressures.last ?? 1)
        brush = e.point
        lastFed = e.point
        strokeStart = e.point; axis = nil
    }

    /// Starts painting the selected alpha channels.
    /// Dodge or Burn on the alpha channels: their own greys change, in `range`.
    func beginTone(_ e: CanvasEvent, dodge: Bool, range: DodgeBurn.Range, doc: DocumentModel, session: DocumentSession) {
        tone = DodgeBurn.stroke(dodge: dodge, range: range, exposure: session.brushOpacity / 100)
        beginAlpha(e, doc.greyTargets, doc: doc, session: session)
        label = (dodge ? PSTool.dodge : .burn).label
    }

    private func beginAlpha(_ e: CanvasEvent, _ ids: [UUID], doc: DocumentModel, session: DocumentSession) {
        GreysWork.shared.land()
        let tool = session.tool, c = doc.document.canvas
        standIn = DocLayer(.paint(PaintContent(width: c.width, height: c.height, transform: .centred(in: c))))
        alphas = ids
        label = tool.label
        startView = e.viewPoint
        if tool == .gradient {
            mode = .gradient
            doc.maskToolState.gradientStart = e.point
            doc.maskToolState.gradientEnd = e.point
            doc.maskToolState.gradientRadial = PaintSettings.shared.gradientStyle == .radial
            return
        }
        mode = .alpha
        erasing = false                                            // nothing's transparent here: the Eraser paints
        color = tone?.color ?? (tool == .eraser ? session.background : session.foreground)
        clip = doc.selection
        startStroke(e, doc: doc, session: session)
        if let s = stroke(doc: doc, session: session) { ChannelPreview.shared.show(.items([.stroke(s)]), on: ids, in: doc) }
    }

    /// The finished paint into the alpha channels, one History step.
    private func paintAlphas(_ item: PaintItem, label: String, doc: DocumentModel) {
        let pkg = doc.package
        GreysWork.shared.start(label, doc) { try DocumentChannels.paint([item], on: $0, in: &$1, package: pkg) }
    }

    /// Pen pressure is read when it controls anything (a mouse reads as full pressure anyway).
    private var pressureOn: Bool { !PaintSettings.shared.pressure.isEmpty || LiveBrush.shared.mark != nil }

    /// The Eraser's Mode, nil for the other tools.
    private func eraserMode(_ session: DocumentSession) -> PaintOps.EraserMode? {
        session.tool == .eraser ? PaintSettings.shared.eraserMode : nil
    }

    /// The Brush/Pencil Mode for the layer: Behind and Clear paint as Normal on a layer with Lock
    /// Transparent Pixels (Photoshop greys them out).
    private func brushMode(doc: DocumentModel, session: DocumentSession) -> BrushMode {
        let bm = BrushMode.current(for: session.tool)
        if standIn != nil || doc.partialColors != nil { return bm.worksWithLockedTransparency ? bm : .normal }
        let locked = (layerID.flatMap { doc.document.layer($0) } ?? doc.activeLayer)?.locks.transparency == true
        return locked && !bm.worksWithLockedTransparency ? .normal : bm
    }

    /// The Block eraser's side in canvas px: a fixed size on screen.
    static func blockSize(_ doc: DocumentModel) -> Double {
        PaintOps.EraserMode.blockScreenSize / max(doc.viewScale, 1e-3)
    }

    /// The stroke so far as a paint item for the current layer.
    private func stroke(doc: DocumentModel, session: DocumentSession) -> PaintStroke? {
        guard let l = standIn ?? layerID.flatMap({ doc.document.layer($0) }) else { return nil }
        let em = eraserMode(session)
        let pencil = session.tool == .pencil || em == .pencil, block = em == .block
        let ps = PaintSettings.shared
        let usePressure = !block && pressureOn && pressures.contains { $0 < 0.999 }
        let bm = brushMode(doc: doc, session: session)
        var s = PaintOps.stroke(points, pressures: usePressure ? pressures : nil, layer: l, in: doc.document, color: color,
                               diameter: block ? Self.blockSize(doc) : session.brushSize, hardness: session.brushHardness / 100,
                               opacity: tone?.opacity ?? session.brushOpacity / 100, flow: pencil || tone != nil ? 1 : session.brushFlow / 100, spacing: ps.spacing / 100,
                               aliased: pencil, erase: erasing || bm == .clear, clip: clip, mode: tone?.mode ?? bm.blend, behind: bm == .behind,
                               preserveAlpha: erasing && channels != nil ? true : nil, square: block, pressure: ps.pressure)
        s.channels = channels
        LiveBrush.shared.dress(&s.stroke, pressure: false)
        return s
    }

    /// The preview of a brush with settings gets the stroke's points from `i` on.
    private func feedPreview(from i: Int) {
        let pens = LiveBrush.shared.pens
        for n in i..<points.count {
            var p = n < pens.count ? pens[n] : PenPoint()
            p.pressure = pressures[n]
            PaintPreview.shared.add(points[n], pen: p)
        }
    }

    /// Build-up: the pointer rests, and the paint keeps coming.
    private func rest(doc: DocumentModel, session: DocumentSession) {
        guard ProcessInfo.processInfo.systemUptime - moved >= 0.9 / LiveBrush.rate else { return }
        switch mode { case .stroke, .erase, .alpha: break; default: return }
        extend(curve.finish(), doc: doc, session: session)
        if let p = points.last { extend([(p, pressures.last ?? 1)], doc: doc, session: session) }
    }
    /// The last event, and when it came.
    private var last: CanvasEvent?
    private var moved: TimeInterval = 0

    /// Where the stroke began, and the axis ⇧ locked it to (Photoshop: ⇧-drag paints a
    /// horizontal or vertical line, whichever way the drag set off).
    private var strokeStart: CGPoint = .zero
    private var curve = StrokeCurve()
    /// The last position the curve was given.
    private var lastFed: CGPoint = .zero
    private var axis: Axis?
    private enum Axis { case horizontal, vertical }

    private func dragStroke(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        var e = e
        last = e; moved = ProcessInfo.processInfo.systemUptime
        if e.modifiers.contains(.shift) {
            let dx = e.point.x - strokeStart.x, dy = e.point.y - strokeStart.y
            if axis == nil, hypot(dx, dy) * max(doc.viewScale, 1e-3) >= 4 { axis = abs(dx) >= abs(dy) ? .horizontal : .vertical }
            switch axis {
            case .horizontal: e.point.y = strokeStart.y
            case .vertical: e.point.x = strokeStart.x
            case nil: return
            }
        } else {
            axis = nil
        }
        // smoothing: the brush follows the pointer on a string (Photoshop's pulled-string mode)
        let string = Brushes.shared.smoothing / 100 * 60 / max(doc.viewScale, 1e-3)
        let dx = e.point.x - brush.x, dy = e.point.y - brush.y, d = hypot(dx, dy)
        guard d > string else { return }
        let k = (d - string) / d
        brush = CGPoint(x: brush.x + dx * k, y: brush.y + dy * k)
        guard hypot(brush.x - lastFed.x, brush.y - lastFed.y) >= max(1, session.brushSize * 0.03) else { return }
        add(brush, pressure: pressureOn ? e.pressure : 1, doc: doc, session: session)
    }

    private func add(_ p: CGPoint, pressure: Double, doc: DocumentModel, session: DocumentSession) {
        lastFed = p
        extend(curve.add(p, pressure: pressure), doc: doc, session: session)
    }

    private func extend(_ new: [(CGPoint, Double)], doc: DocumentModel, session: DocumentSession) {
        guard !new.isEmpty else { return }
        let was = points.count
        for (p, pressure) in new { points.append(p); pressures.append(pressure) }
        if let last { LiveBrush.shared.add(new.count, last) }
        if case .erase = mode, let id = layerID, let s = stroke(doc: doc, session: session) {
            doc.paintLive { d in
                d.update(id) { l in
                    guard case .paint(var pc) = l.content, let i = pc.items.indices.last, case .stroke = pc.items[i] else { return }
                    pc.items[i] = .stroke(s)
                    l.content = .paint(pc)
                }
            }
        } else if case .alpha = mode {
            if let s = stroke(doc: doc, session: session) { ChannelPreview.shared.show(.items([.stroke(s)]), on: alphas, in: doc) }
        } else if LiveBrush.shared.mark != nil {
            feedPreview(from: was)
        } else {
            for (p, pressure) in new { PaintPreview.shared.add(p, pressure: pressure) }
        }
    }

    private func commitStroke(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        // catch up: the stroke ends where the pointer is
        let far = hypot(e.point.x - lastFed.x, e.point.y - lastFed.y)
        if far >= 0.5, points.count > 1 || far > 1 { add(e.point, pressure: pressures.last ?? 1, doc: doc, session: session) }
        extend(curve.finish(), doc: doc, session: session)
        if case .alpha = mode {
            if let s = stroke(doc: doc, session: session) { paintAlphas(.stroke(s), label: label, doc: doc) }
            doc.maskToolState.lastPoint = points.last
            return
        }
        if case .stroke = mode, let id = layerID, let s = stroke(doc: doc, session: session) {
            doc.live { d in PaintOps.append(.stroke(s), to: id, in: &d) }
        }
        doc.endGesture(label: label)
        doc.maskToolState.lastPoint = points.last
        PaintPreview.shared.finish(revision: doc.revision)
    }

    private func dragGradient(_ e: CanvasEvent, doc: DocumentModel) {
        guard let start = doc.maskToolState.gradientStart else { return }
        var end = e.point
        if e.modifiers.contains(.shift) {                      // ⇧: 45° steps
            let dx = end.x - start.x, dy = end.y - start.y
            let a = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4), r = hypot(dx, dy)
            end = CGPoint(x: start.x + cos(a) * r, y: start.y + sin(a) * r)
        }
        doc.maskToolState.gradientEnd = end
    }

    private func commitGradient(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let st = doc.maskToolState
        defer { doc.maskToolState.gradientStart = nil; doc.maskToolState.gradientEnd = nil }
        guard let a = st.gradientStart, let b = st.gradientEnd, let l = standIn ?? layerID.flatMap({ doc.document.layer($0) }),
              hypot(e.viewPoint.x - startView.x, e.viewPoint.y - startView.y) > 3 || hypot(b.x - a.x, b.y - a.y) > 2 else {
            if standIn == nil { doc.endGesture(label: label) }
            return
        }
        let s = PaintSettings.shared
        var g = s.gradient.painted(foreground: session.foreground, background: session.background, style: s.gradientStyle, reverse: s.gradientReverse,
                                   transparency: s.gradientTransparency, in: doc.document.canvas.colorSpace)
        if let channels = doc.partialColors { g = channels.paintGradient(g, in: doc.document.canvas.colorSpace) }
        var item = PaintOps.gradient(g, from: a, to: b, layer: l, in: doc.document, opacity: s.gradientOpacity / 100,
                                     area: standIn != nil ? doc.selection : clipFor(l.id, doc: doc))
        item.channels = channels
        if standIn != nil || !ownLayer { item.how = brushMode(doc: doc, session: session).fill }
        if standIn != nil { paintAlphas(.gradient(item), label: "Gradient Tool", doc: doc); return }
        let id = l.id
        doc.live { d in PaintOps.append(.gradient(item), to: id, in: &d) }
        doc.endGesture(label: "Gradient Tool")
    }

    // MARK: Eyedropper

    /// ⌥ with Brush, Pencil or Paint Bucket: the composite's colour becomes the foreground.
    static func sample(_ p: CGPoint, doc: DocumentModel, session: DocumentSession) {
        if let c = DocCanvasNSView.sample(doc, at: p) { session.foreground = c }
    }
}

// MARK: - Paint Bucket

final class PaintBucketToolHandler: CanvasToolHandler {
    static let shared = PaintBucketToolHandler()
    private var sampling = false

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        sampling = e.modifiers.contains(.option)
        if sampling { PaintToolHandler.sample(e.point, doc: doc, session: session); return }
        Task { await doc.paintBucket(at: e.point, session: session) }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if sampling { PaintToolHandler.sample(e.point, doc: doc, session: session) }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { sampling = false }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        guard let busy = doc.maskToolState.busy else { return nil }
        return AnyView(BusyBadge(text: busy + "…"))
    }

    var cursor: NSCursor { PSCursors.cursor(.paintBucket) }

    /// The bucket (hot spot at the drip); ⌥ samples: the eyedropper; Caps Lock: precise.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(.paintBucket)
    }
}

extension DocumentModel {
    /// Paint Bucket at a canvas point: the foreground colour into the similar-coloured area
    /// (within the selection), on the active paint layer, a new one, or the targeted mask.
    func paintBucket(at p: CGPoint, session: DocumentSession) async {
        guard maskToolState.busy == nil else { return }
        let s = PaintSettings.shared
        var target = PaintTarget.resolve(.paintBucket, doc: self)
        var layer = activeLayerID
        switch target {
        case .refuse(let why): session.alert = why; return
        case .imageErase: return
        case .quickMask: NSSound.beep(); return
        case .alpha(let ids): await fillAlphas(ids, at: p, session: session); return
        case .ask(let id):
            guard PaintToolHandler.askNewLayer(over: id, tool: .paintBucket, doc: self) else { return }
            target = .newLayer(above: id)
            layer = id
        default: break
        }
        let doc = document, renderer = renderer, pkg = package, sel = selection
        var opts = s.bucketOptions
        if case .mask = target { opts.sampleAll = true }       // an adjustment's own pixels are nothing to sample
        let sampled: UUID? = { if case .pixels(let id) = target { return id }; return layer }()
        maskToolState.busy = "Paint Bucket"
        let result: Result<Mask?, Error> = await Task.detached(priority: .userInitiated) {
            Result { try PaintBucket.area(at: p, layer: sampled, selection: sel, options: opts, doc: doc, renderer: renderer, package: pkg) }
        }.value
        maskToolState.busy = nil
        let area: Mask
        switch result {
        case .failure(let err): session.alert = err.localizedDescription; return
        case .success(nil): return
        case .success(let m?): area = m
        }
        let color = session.foreground, opacity = s.bucketOpacity / 100, pkgRef = package
        let how = fillsTransparency || s.bucketMode.worksWithLockedTransparency ? s.bucketMode.fill : .normal
        let pattern = PatternUI.shared.bucketFill(into: package)          // patterns agent: Source: Pattern
        let channels = partialColors
        var filled: UUID?
        change(label: "Paint Bucket") { d in
            switch target {
            case .mask:
                guard let id = layer else { return }
                filled = id
                if how == .normal, pattern == nil || targetsFilterMask { try? DocumentSelection.fillMask(area, color: color, opacity: opacity, layer: id, in: &d, package: pkgRef); return }
                try? DocumentChannels.fillMask(of: id, in: &d, renderer: renderer) {
                    try DocumentChannels.fill($0, with: color, pattern: pattern, opacity: opacity, mode: how.blend, selection: area, in: &$1, package: pkgRef)
                }
            case .pixels(let id):
                filled = try? DocumentSelection.paintFill(area, color: color, opacity: opacity, layer: id, in: &d, package: pkgRef, pattern: pattern, channels: channels, how: how)
            default:
                // the Background, a smart object…: a new pixel layer above it
                filled = try? DocumentSelection.paintFill(area, color: color, opacity: opacity, layer: layer, in: &d, package: pkgRef, pattern: pattern, channels: channels, how: how)
            }
        }
        if case .mask = target { targetsMask = true } else if let filled { selectedLayerIDs = [filled]; targetsMask = false }
    }

    /// Paint Bucket on alpha channels: the area of like greys in the first one.
    private func fillAlphas(_ ids: [UUID], at p: CGPoint, session: DocumentSession) async {
        guard let id = ids.first else { return }
        let s = PaintSettings.shared, opts = s.bucketOptions, doc = document, renderer = renderer, pkg = package, sel = selection
        maskToolState.busy = "Paint Bucket"
        let result: Result<Mask?, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let d = try DocumentChannels.document(of: id, in: doc, package: pkg)
                return try PaintBucket.area(at: p, layer: d.layers.first?.id, selection: sel, options: opts, doc: d, renderer: renderer, package: pkg)
            }
        }.value
        maskToolState.busy = nil
        switch result {
        case .failure(let e): session.alert = e.localizedDescription
        case .success(let area):
            guard let area else { return }
            fillAlphas(session.foreground, pattern: PatternUI.shared.bucketFill(into: package), opacity: s.bucketOpacity / 100, area: area, label: "Paint Bucket", mode: s.bucketMode.fill.blend)
        }
    }
}

// MARK: - Harness

extension PSHarness {
    /// --ps-paint x1,y1,x2,y2[,#hex][,tool] (canvas px, through the paint handler; repeatable)
    /// --ps-paint-tool brush|pencil|eraser|gradient (for --ps-paint)  --ps-paint-size n  --ps-paint-hardness n
    /// --ps-paint-opacity n  --ps-paint-flow n  --ps-paint-smoothing n
    /// --ps-paint-gradient x1,y1,x2,y2[,linear|radial|angle|reflected|diamond][,reverse]
    /// --ps-bucket x,y[,#hex]  --ps-bucket-all  --ps-bucket-tolerance n
    /// --ps-paint-answer new|cancel (the "can't paint this layer" alert)
    /// (a --ps-paint part mode=<blend mode|behind|clear> sets the brush's Mode for that stroke and after)
    /// --ps-paint-live x1,y1,x2,y2 (a stroke left mid-drag, for the preview overlay)
    /// --ps-paint-keys <digits> (number keys; a leading ^ = with ⇧)  --ps-color-picker fg|bg (opens the sheet)
    /// Locks, eraser modes, pressure:
    /// --ps-paint lock-transparency (in order among the strokes: presses / on the active layer)
    /// (a --ps-paint part alt holds ⌥ through the drag: the Eraser's Erase to History)
    /// --ps-eraser-mode brush|pencil|block  --ps-erase-history (the checkbox)
    /// --ps-paint-pressure p0,p1 (pen pressure ramping along each stroke)
    /// --ps-paint-pressure-controls size,opacity,flow (what pressure controls; none clears)
    /// --ps-edit-fill #hex[,preserve][,opacity%] (Edit ▸ Fill)  --ps-fill-sheet (opens the Fill dialog)  --ps-fill-sheet-png / --ps-stroke-sheet-png <png>
    /// --ps-fill-sheet-png <out.png> (the Fill dialog drawn on its own)
    static func painting(_ a: [String], session: DocumentSession) async {
        PaintOptions.install()
        guard a.contains(where: { $0.hasPrefix("--ps-paint") || $0.hasPrefix("--ps-bucket") || $0 == "--ps-color-picker"
            || $0.hasPrefix("--ps-erase") || $0.hasPrefix("--ps-edit-fill") || $0.hasPrefix("--ps-fill-sheet") || $0.hasPrefix("--ps-stroke-sheet") }) else { return }
        guard let doc = session.active else { print("ps-paint: no document"); return }
        let ps = PaintSettings.shared
        if let v = value(a, "--ps-paint-answer") { PaintToolHandler.answerOverride = v == "new" }
        if let v = value(a, "--ps-paint-size").flatMap(Double.init) { session.brushSize = v }
        if let v = value(a, "--ps-paint-hardness").flatMap(Double.init) { session.brushHardness = v }
        if let v = value(a, "--ps-paint-opacity").flatMap(Double.init) { session.brushOpacity = v }
        if let v = value(a, "--ps-paint-flow").flatMap(Double.init) { session.brushFlow = v }
        if let v = value(a, "--ps-paint-smoothing").flatMap(Double.init) { ps.smoothing = v }
        if let v = value(a, "--ps-bucket-tolerance").flatMap(Double.init) { ps.bucketTolerance = v }
        if a.contains("--ps-bucket-all") { ps.bucketSampleAll = true }
        if let v = value(a, "--ps-eraser-mode").flatMap(PaintOps.EraserMode.init(rawValue:)) { ps.eraserMode = v }
        if a.contains("--ps-erase-history") { ps.eraseToHistory = true }
        if let v = value(a, "--ps-paint-pressure-controls"), let p = PenPressure(parsing: v) {
            ps.pressureSize = p.contains(.size); ps.pressureOpacity = p.contains(.opacity); ps.pressureFlow = p.contains(.flow)
        }
        let ramp = value(a, "--ps-paint-pressure").map { $0.split(separator: ",").compactMap { Double($0) } }.flatMap { $0.count == 2 ? $0 : nil }
        let tool = value(a, "--ps-paint-tool").flatMap(PSTool.init(rawValue:)) ?? .brush
        func hexColor(_ parts: [Substring]) -> RGB? {
            guard let h = parts.first(where: { $0.hasPrefix("#") }) else { return nil }
            return PSColorMath.rgb(hex: String(h))
        }
        func drag(_ t: PSTool, _ v: String, release: Bool = true) {
            if v == "lock-transparency" {                       // the / key, between strokes
                doc.toggleLockTransparency()
                print("ps-paint-lock:", doc.activeLayer?.name ?? "-", "transparency:", doc.activeLayer?.locks.transparency ?? false)
                return
            }
            let parts = v.split(separator: ",")
            let mods: NSEvent.ModifierFlags = parts.contains("alt") ? [.option] : []
            let n = parts.compactMap { Double($0) }.map { CGFloat($0) }
            guard n.count >= 4 else { return }
            if let c = hexColor(parts) { session.foreground = c }
            if let m = parts.first(where: { $0.hasPrefix("mode=") }).map({ String($0.dropFirst(5)) }) {   // brush Mode (BrushModes.swift)
                ps.brushMode = m == "behind" ? .behind : m == "clear" ? .clear : PhotonCore.BlendMode.parse(m).map { .blend($0) } ?? .normal
            }
            let saved = session.tool
            session.tool = parts.compactMap { PSTool(rawValue: String($0)) }.first ?? t
            let h = PaintToolHandler.shared
            let steps = 40
            for i in 0...steps {
                let u = CGFloat(i) / CGFloat(steps)
                let p = CGPoint(x: n[0] + (n[2] - n[0]) * u, y: n[1] + (n[3] - n[1]) * u)
                let pr = ramp.map { $0[0] + ($0[1] - $0[0]) * Double(u) } ?? 1
                let e = CanvasEvent(point: p, viewPoint: CGPoint(x: p.x * 4, y: p.y * 4), modifiers: mods, pressure: pr)
                i == 0 ? h.down(e, doc: doc, session: session) : h.drag(e, doc: doc, session: session)
                if i == steps, release { h.up(e, doc: doc, session: session) }
            }
            if release { session.tool = saved }
        }
        for v in values(a, "--ps-paint") { drag(tool, v) }
        for v in values(a, "--ps-paint-gradient") {
            let parts = v.split(separator: ",").map(String.init)
            if let s = parts.compactMap(GradientStyle.init(rawValue:)).first { ps.gradientStyle = s }
            ps.gradientReverse = parts.contains("reverse")
            drag(.gradient, v)
        }
        for v in values(a, "--ps-bucket") {
            let parts = v.split(separator: ",")
            let n = parts.compactMap { Double($0) }
            guard n.count >= 2 else { continue }
            if let c = hexColor(parts) { session.foreground = c }
            await doc.paintBucket(at: CGPoint(x: n[0], y: n[1]), session: session)
        }
        if let v = value(a, "--ps-edit-fill") {
            let parts = v.split(separator: ",")
            if let c = hexColor(parts) {
                let op = parts.compactMap { Double($0) }.first.map { $0 / 100 } ?? 1
                doc.fillSelection(c, opacity: op, preserveTransparency: parts.contains("preserve"))
            }
        }
        if a.contains("--ps-fill-sheet") { SelectionUI.shared.sheet = .fill }
        if let out = value(a, "--ps-fill-sheet-png") { viewPNG(FillSheet(doc: doc), to: URL(fileURLWithPath: out), label: "ps-fill-sheet-png:") }
        if let out = value(a, "--ps-stroke-sheet-png") { viewPNG(StrokeSheet(doc: doc), to: URL(fileURLWithPath: out), label: "ps-stroke-sheet-png:") }
        if let v = value(a, "--ps-paint-keys") {
            let shift = v.hasPrefix("^")
            for ch in v where ch.isNumber { PaintKeys.digit(Int(String(ch))!, shift: shift, doc: doc, session: session) }
            print("ps-paint-keys:", v, "tool:", session.tool.rawValue, "opacity:", session.brushOpacity, "flow:", session.brushFlow,
                  "layer opacity:", doc.activeLayer.map { ($0.opacity * 100).rounded() } ?? -1, "fill:", doc.activeLayer.map { ($0.fill * 100).rounded() } ?? -1)
        }
        if let v = value(a, "--ps-paint-live") { drag(tool, v, release: false) }
        for l in doc.document.allLayers {
            guard case .paint(let p) = l.content, !p.items.isEmpty else { continue }
            let kinds = p.items.map { i -> String in
                switch i {
                case .stroke(let s):
                    (s.sourceAssetID != nil ? "history" : s.erase ? "erase" : s.square == true ? "block" : s.aliased ? "pencil" : "stroke")
                        + (s.clip == nil ? "" : "(clipped)") + (s.preserveAlpha == true ? "(locked)" : "")
                        + (s.pressures == nil ? "" : "(pressure:\(s.pressureControls.names.joined(separator: "+")))")
                case .fill(let f): "fill" + (f.preserveAlpha == true ? "(locked)" : "")
                case .gradient(let g): "gradient(\(g.gradient.style.rawValue))" + (g.area == nil ? "" : "(clipped)") + (g.preserveAlpha == true ? "(locked)" : "")
                }
            }
            print("ps-paint:", l.name, kinds)
        }
        print("ps-paint-history:", doc.historyLabels.suffix(5), "active:", doc.activeLayer?.name ?? "-", "alert:", session.alert ?? "-")
        if let v = value(a, "--ps-color-picker") { session.sheet = .colorPicker(foreground: v != "bg") }
        if let out = value(a, "--ps-color-picker-png") { colorPickerPNG(session: session, to: URL(fileURLWithPath: out)) }
    }

    /// --ps-color-picker-png <out.png>: the Color Picker drawn in a dark window (sheet captures lose its text).
    static func colorPickerPNG(session: DocumentSession, to url: URL) {
        viewPNG(PSColorPickerSheet(session: session, foreground: true), to: url, label: "ps-color-picker-png:")
    }

    /// A dialog's view drawn in a dark borderless window, written as a PNG.
    static func viewPNG<V: View>(_ view: V, to url: URL, label: String) {
        let host = NSHostingView(rootView: view.background(Color(white: 0.16)).environment(\.colorScheme, .dark))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print(label, url.path, host.bounds.size)
    }
}
