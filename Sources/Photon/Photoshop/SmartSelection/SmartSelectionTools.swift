import AppKit
import PhotonCore
import SwiftUI

/// Magic Wand (W): click selects similar colours (Tolerance), only connected ones with Contiguous;
/// ⇧ adds, ⌥ subtracts, ⇧⌥ intersects.
final class MagicWandToolHandler: CanvasToolHandler {
    static let shared = MagicWandToolHandler()

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let op = SmartSelectionState.op(e.modifiers, mode: SmartSelectionState.shared.wandMode)
        Task { await doc.magicWand(at: e.point, op: op) }
    }
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        // warm the picture the wand reads, so the first click is quick
        guard e != nil, !warming else { return }
        warming = true
        Task { _ = await doc.selectionSource(sampleAll: SmartSelectionState.shared.sampleAllLayers, maxEdge: SmartSelectionEngine.wandEdge); warming = false }
    }
    private var warming = false

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(SmartSelectionOverlay(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor { Self.wand }

    private static let wand: NSCursor = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        guard let img = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return .crosshair }
        return NSCursor(image: img, hotSpot: NSPoint(x: img.size.width - 3, y: 3))       // the wand's tip, top right
    }()
}

/// Quick Selection (W): brush over an area and the selection grows out to its edges. The region
/// shows live while you drag and becomes the selection on mouse up. The first stroke in "New"
/// mode switches the tool to "Add", like Photoshop; ⌥ subtracts.
final class QuickSelectionToolHandler: CanvasToolHandler {
    static let shared = QuickSelectionToolHandler()

    private var engine: QuickSelection?
    private var engineKey = ""
    /// Engine px per canvas px.
    private var engineK: CGFloat = 1
    private var preparing: Task<Void, Never>?
    private var preparingKey = ""

    private var pending: [CGPoint] = []
    private var lastDab: CGPoint?
    private var stroking = false
    private var finishing = false
    private var needsReset = false
    private var op: SelectionOp = .replace
    /// Brush radius, canvas px.
    private var radius: Double = 30
    private var lastGrow = Date.distantPast

    private func key(_ doc: DocumentModel) -> String {
        let all = SmartSelectionState.shared.sampleAllLayers
        return "\(doc.id)|\(doc.revision)|\(all ? "all" : doc.activeLayerID?.uuidString ?? "-")"
    }

    /// Gets the engine ready for the document as it is (off the main thread).
    private func prepare(_ doc: DocumentModel) {
        let k = key(doc)
        if engineKey == k, engine != nil { return }
        if preparingKey == k, preparing != nil { return }
        preparingKey = k
        let all = SmartSelectionState.shared.sampleAllLayers
        preparing = Task { [weak self] in
            let src = await doc.selectionSource(sampleAll: all, maxEdge: SmartSelectionEngine.quickEdge)
            let eng = await Task.detached(priority: .userInitiated) { QuickSelection(src) }.value
            guard let self, self.preparingKey == k else { return }
            self.engine = eng
            self.engineKey = k
            self.engineK = CGFloat(src.width) / CGFloat(max(1, doc.document.canvas.width))
            self.preparing = nil
            self.preparingKey = ""
            if self.stroking || self.finishing { self.feed(doc, force: true) }
            if self.finishing { self.finish(doc) }
        }
    }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        op = SmartSelectionState.op(e.modifiers, mode: SmartSelectionState.shared.quickMode)
        radius = max(1, session.brushSize / 2)
        stroking = true; finishing = false; needsReset = true
        pending = [e.point]; lastDab = nil
        SmartSelectionState.shared.hover = e.point
        prepare(doc)
        feed(doc, force: true)
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        SmartSelectionState.shared.hover = e.point
        guard stroking else { return }
        pending.append(e.point)
        feed(doc, force: false)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard stroking else { return }
        stroking = false
        finishing = true
        pending.append(e.point)
        // Photoshop: after a stroke in New mode the tool adds
        let st = SmartSelectionState.shared
        if st.quickMode == .replace { st.quickMode = .add }
        if engine != nil, engineKey == key(doc) {
            feed(doc, force: false)
            finish(doc)
        }
    }

    /// Brushes the pending points into the engine and refreshes the preview (at most ~20 times a second).
    private func feed(_ doc: DocumentModel, force: Bool) {
        guard let eng = engine, engineKey == key(doc) else { return }
        if needsReset { eng.reset(); needsReset = false }
        let k = Double(engineK), r = radius * k
        let step = max(1, radius * 0.35)
        for p in pending {
            guard let l = lastDab else { eng.addDab(x: p.x * k, y: p.y * k, radius: r); lastDab = p; continue }
            let d = hypot(p.x - l.x, p.y - l.y)
            guard d >= step else { continue }
            let n = Int((d / step).rounded(.up))
            for i in 1...n {
                let t = Double(i) / Double(n)
                eng.addDab(x: (l.x + (p.x - l.x) * t) * k, y: (l.y + (p.y - l.y) * t) * k, radius: r)
            }
            lastDab = p
        }
        pending = []
        guard force || Date().timeIntervalSince(lastGrow) > 0.05 else { return }
        let st = SmartSelectionState.shared
        st.preview = SmartSelectionEngine.tint(eng.grow(), subtract: op == .subtract)
        st.previewDocID = doc.id
        lastGrow = Date()
    }

    /// Ends the stroke: the grown region (cleaned up off the main thread) becomes the selection.
    private func finish(_ doc: DocumentModel) {
        finishing = false
        let st = SmartSelectionState.shared
        guard let eng = engine, eng.hasSeeds else { st.preview = nil; return }
        let grown = eng.regrow()
        st.preview = SmartSelectionEngine.tint(grown, subtract: op == .subtract)
        let op = self.op, pkg = doc.package
        Task {
            let result: Result<String, Error> = await Task.detached(priority: .userInitiated) {
                Result { try SmartSelectionEngine.freeze(QuickSelection.cleanUp(grown), into: pkg) }
            }.value
            doc.applyFrozenSelection(result, op: op, label: "Quick Selection")
            if !self.stroking { st.preview = nil }
        }
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        SmartSelectionState.shared.hover = e?.point
        if e != nil { prepare(doc) }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(SmartSelectionOverlay(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor { .crosshair }

    /// For the harness: one stroke through `points` (canvas px), finished like a mouse up.
    func stroke(_ points: [CGPoint], doc: DocumentModel, session: DocumentSession, modifiers: NSEvent.ModifierFlags = []) async {
        guard let first = points.first else { return }
        prepare(doc)
        await preparing?.value
        let before = doc.selectionRevision
        down(CanvasEvent(point: first, viewPoint: .zero, modifiers: modifiers), doc: doc, session: session)
        for p in points.dropFirst() { drag(CanvasEvent(point: p, viewPoint: .zero, modifiers: modifiers), doc: doc, session: session) }
        up(CanvasEvent(point: points.last!, viewPoint: .zero, modifiers: modifiers), doc: doc, session: session)
        for _ in 0..<400 where doc.selectionRevision == before { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// For the harness: the same stroke left mid-drag, so the live region shows.
    func preview(_ points: [CGPoint], doc: DocumentModel, session: DocumentSession) async {
        guard let first = points.first else { return }
        prepare(doc)
        await preparing?.value
        down(CanvasEvent(point: first, viewPoint: .zero, modifiers: []), doc: doc, session: session)
        for p in points.dropFirst() { drag(CanvasEvent(point: p, viewPoint: .zero, modifiers: []), doc: doc, session: session) }
        feed(doc, force: true)
        SmartSelectionState.shared.hover = points.last
    }
}

/// What the smart selection tools draw over the canvas: Quick Selection's brush and live region,
/// and a busy label while a selection is computed.
struct SmartSelectionOverlay: View {
    let doc: DocumentModel
    let session: DocumentSession
    let mapping: CanvasMapping

    var body: some View {
        let st = SmartSelectionState.shared
        let c = doc.document.canvas
        ZStack {
            if let img = st.preview, st.previewDocID == doc.id {
                Image(decorative: img, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: CGFloat(c.width) * mapping.scale, height: CGFloat(c.height) * mapping.scale)
                    .rotationEffect(.radians(mapping.rotation))
                    .position(mapping.center)
            }
            if session.tool == .quickSelection, let h = st.hover {
                Canvas { ctx, _ in
                    BrushOutline.draw(in: &ctx, at: mapping.toView(h), diameter: session.brushSize * mapping.scale, hardness: 100)
                    // + / − inside the ring for the mode
                    let p = mapping.toView(h)
                    var sign = Path()
                    sign.move(to: CGPoint(x: p.x - 4, y: p.y)); sign.addLine(to: CGPoint(x: p.x + 4, y: p.y))
                    if st.quickMode != .subtract { sign.move(to: CGPoint(x: p.x, y: p.y - 4)); sign.addLine(to: CGPoint(x: p.x, y: p.y + 4)) }
                    ctx.stroke(sign, with: .color(.black.opacity(0.6)), lineWidth: 3)
                    ctx.stroke(sign, with: .color(.white), lineWidth: 1)
                }
            }
            if let busy = st.busy { BusyBadge(text: busy + "…") }
        }
        .allowsHitTesting(false)
    }
}
