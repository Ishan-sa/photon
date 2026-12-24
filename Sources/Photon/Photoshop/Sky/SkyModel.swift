import AppKit
import Observation
import PhotonCore
import SwiftUI

/// Edit ▸ Sky Replacement…: the open dialog's state. The canvas shows the result live, as the
/// layers it will leave behind, worked out on a copy of at most 2048 px while things are being
/// moved and at full size as soon as they rest. OK records one History step.
@MainActor @Observable final class SkyModel {
    /// The dialog's tools, left of its settings.
    enum Tool: String, CaseIterable { case move, brush, hand, zoom }

    let doc: DocumentModel
    let active: UUID?
    var settings: SkySettings { didSet { if settings != oldValue { changed() } } }
    var preview = true { didSet { if preview != oldValue { changed() } } }
    var tool: Tool = .move { didSet { applyTool() } }
    /// Sky Brush: Overlay follows the picture under the brush, Normal paints everything.
    var brushOverlay = true
    /// ⌥ flips it while painting.
    var brushAdds = true
    private(set) var strokes: [SkyStroke] = []
    /// The stroke under way.
    var stroke: SkyStroke?
    private(set) var busy: String? = "Finding the sky…"
    private(set) var found: Bool?
    /// Areas that may be sky and were left alone, said in the dialog.
    private(set) var leftOut: String?
    private(set) var fullSize = false
    var error: String?

    @ObservationIgnored let start: PhotonDocument
    @ObservationIgnored private var quick: SkyScene?
    @ObservationIgnored private var full: SkyScene?
    @ObservationIgnored private var fullTask: Task<SkyScene, Never>?
    @ObservationIgnored private var parts: [Bool: SkyParts] = [:]
    @ObservationIgnored private var painted: [Bool: [SkyStroke]] = [:]
    @ObservationIgnored private var running = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var lastChange = Date.distantPast
    @ObservationIgnored private let toolBefore: PSTool
    @ObservationIgnored let opening: SkySettings
    /// Counts previews shown (the harness waits on it).
    @ObservationIgnored private(set) var shown = 0

    /// The settings carry over between uses, as in Photoshop.
    static var last = SkySettings()

    init(doc: DocumentModel) {
        self.doc = doc
        active = doc.activeLayerID ?? doc.document.layers.last?.id
        start = doc.document
        var s = Self.last
        s.shiftEdge = 0; s.fadeEdge = 0; s.moveX = 0; s.moveY = 0          // these belong to the picture
        if SkyLibrary.shared.find(s.sky) == nil { s.sky = SkySettings().sky }
        settings = s; opening = s
        toolBefore = DocumentSession.shared.tool
    }

    func load() {
        applyTool()
        let d = start, a = active, r = doc.renderer
        Task {
            let q = await Task.detached(priority: .userInitiated) { SkyScene.read(d, active: a, renderer: r, maxEdge: 2048) }.value
            guard !closed else { return }
            quick = q
            found = q.hasSky
            leftOut = q.found.leftOutNote
            busy = nil
            changed()
            let t = Task.detached(priority: .utility) { SkyScene.read(d, active: a, renderer: r) }
            fullTask = t
            let f = await t.value
            guard !closed else { return }
            full = f
            changed(rest: true)
        }
    }

    private func applyTool() {
        DocumentSession.shared.tool = switch tool { case .move: .move; case .brush: .brush; case .hand: .hand; case .zoom: .zoom }
    }

    // MARK: Showing it

    func changed(rest: Bool = false) {
        if !rest { lastChange = Date() }
        dirty = true
        guard !running else { return }
        running = true
        Task {
            while dirty, !closed {
                dirty = false
                await show(atFullSize: false)
                // at rest for a moment: the real thing, so 100 % shows what OK gives
                while !dirty, !closed, full != nil, Date().timeIntervalSince(lastChange) < 0.45 { try? await Task.sleep(for: .milliseconds(60)) }
                if !dirty, !closed, full != nil { await show(atFullSize: true) }
            }
            running = false
        }
    }

    private func show(atFullSize big: Bool) async {
        let d = start
        guard preview else { fullSize = false; doc.live { $0 = d }; shown += 1; return }
        guard let scene = big ? full : quick, scene.hasSky || !strokes.isEmpty else { doc.live { $0 = d }; shown += 1; return }
        let s = settings.clamped, st = strokes, r = doc.renderer, a = active, old = parts[big], newEdges = painted[big] != st || old == nil
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(SkyParts, DocLayer), Error> in
            do {
                guard let item = SkyLibrary.shared.find(s.sky) else { throw SkyLibraryError.missing(s.sky) }
                scene.paint(st)
                let p = try SkyReplacement.parts(scene, s, skyFile: SkyLibrary.shared.file(for: item), skyName: item.name, package: r.package, reuse: old, edgesChanged: newEdges)
                return .success((p, SkyReplacement.group(p, scene: scene, s)))
            } catch { return .failure(error) }
        }.value
        guard !closed else { return }
        switch result {
        case .failure(let e): error = e.localizedDescription
        case .success(let (p, g)):
            error = nil
            parts[big] = p
            painted[big] = st
            if dirty, big { return }
            fullSize = big
            doc.live { x in
                x = d
                DocumentLayerOps.insertNew(g, active: a, in: &x)
            }
        }
        shown += 1
    }

    /// The Sky Move tool: the sky follows the pointer at once (its light catches up after).
    func move(dx: Double, dy: Double) {
        let W = Double(start.canvas.width)
        settings.moveX += dx / W; settings.moveY += dy / W
    }

    // MARK: The Sky Brush

    func begin(at p: CGPoint, option: Bool) {
        let c = start.canvas, s = DocumentSession.shared
        stroke = SkyStroke(stroke: BrushStroke(points: [CurvePoint(p.x / Double(c.width), p.y / Double(c.height))], size: s.brushSize / Double(c.width),
                                               hardness: s.brushHardness / 100, opacity: s.brushOpacity / 100), add: brushAdds != option, overlay: brushOverlay)
    }
    func extend(to p: CGPoint) { stroke?.stroke.points.append(CurvePoint(p.x / Double(start.canvas.width), p.y / Double(start.canvas.height))) }
    func end() {
        if let s = stroke { strokes.append(s); changed() }
        stroke = nil
    }
    func undoStroke() { if !strokes.isEmpty { strokes.removeLast(); changed() } }

    func reset() { strokes = []; settings = opening }

    // MARK: OK and Cancel

    func cancel() {
        stop()
        let d = start
        doc.live { $0 = d }
        doc.endGesture()                                  // nothing changed: no History step
    }

    private func stop() {
        closed = true
        fullTask?.cancel()
        DocumentSession.shared.tool = toolBefore
    }

    /// Set while OK works at full size.
    static var commit: Task<Void, Never>?

    func ok() {
        let s = settings.clamped, st = strokes, d = start, a = active, r = doc.renderer, doc = doc
        let ready = full, pending = fullTask, quick = quick, known = parts[true]
        let sameEdges = painted[true] == st
        guard found == true || !st.isEmpty else { cancel(); return }
        Self.last = s
        cancel()
        ContentAwareUI.shared.busy = "Sky Replacement…"
        Self.commit = Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<(PhotonDocument, UUID), Error> in
                do {
                    var scene = ready
                    if scene == nil { scene = await pending?.value }
                    guard let scene = scene ?? quick else { throw SkyReplacementError.noSky }
                    guard let item = SkyLibrary.shared.find(s.sky) else { throw SkyLibraryError.missing(s.sky) }
                    scene.paint(st)
                    let p = try SkyReplacement.parts(scene, s, skyFile: SkyLibrary.shared.file(for: item), skyName: item.name, package: r.package, reuse: known, edgesChanged: known == nil || !sameEdges)
                    var x = d
                    let id = try SkyReplacement.place(p, scene: scene, s, active: a, in: &x, renderer: r)
                    return .success((x, id))
                } catch { return .failure(error) }
            }.value
            ContentAwareUI.shared.busy = nil
            switch result {
            case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
            case .success(let (x, id)):
                guard let l = x.layer(id) else { return }
                doc.change(label: "Sky Replacement") { SkyReplacement.insert(l, active: a, in: &$0) }
                doc.select([id])
            }
        }
    }
}

@MainActor enum SkyReplacementDialog {
    private(set) static var current: SkyModel?

    static func canOpen(_ doc: DocumentModel?) -> Bool {
        guard let doc, !doc.document.canvas.isGray else { return false }          // it colours the picture
        return current == nil && !AdjustPanel.isOpen && SmartFilterDialog.current == nil && !doc.document.layers.isEmpty && !doc.transformState.isActive
    }

    static func present(_ doc: DocumentModel?) {
        guard let doc, canOpen(doc) else { NSSound.beep(); return }
        let m = SkyModel(doc: doc)
        doc.beginGesture(label: "Sky Replacement")
        guard AdjustPanel.present("Sky Replacement", cancel: { finish(false) }, { SkyReplacementView(model: m, finish: { finish($0) }) }) else { doc.endGesture(); return }
        current = m
        m.load()
    }

    static func finish(_ ok: Bool) {
        guard let m = current else { return }
        current = nil
        AdjustPanel.close()
        if ok { m.ok() } else { m.cancel() }
    }

    /// The document window's keys while the dialog is open: V, B, H and Z pick its tools, [ ] { }
    /// size and soften the brush, X swaps adding and taking away, ⌘Z undoes a stroke, Return and
    /// Esc are OK and Cancel. Zooming and the space bar work as always; nothing else gets through.
    static func handleKey(_ e: NSEvent, down: Bool) -> Bool {
        guard let m = current else { return false }
        if AdjustPanel.owns(e.window) || NSApp.keyWindow?.firstResponder is NSTextView { return false }
        let mods = e.modifierFlags.intersection([.command, .option, .control]), s = DocumentSession.shared
        if e.keyCode == 49 { return false }
        if mods.contains(.command) {
            switch e.charactersIgnoringModifiers {
            case "z" where mods == [.command]: if down { m.undoStroke() }; return true
            case "+", "=", "-", "0", "1": return false
            default: return true
            }
        }
        guard down else { return true }
        switch e.keyCode {
        case 36, 76: finish(true)
        case 53: finish(false)
        default:
            switch e.charactersIgnoringModifiers ?? "" {
            case "v": m.tool = .move
            case "b": m.tool = .brush
            case "h": m.tool = .hand
            case "z": m.tool = .zoom
            case "x": m.brushAdds.toggle()
            case "[": s.brushSize = max(1, (s.brushSize / 1.2).rounded())
            case "]": s.brushSize = min(5000, (s.brushSize * 1.2).rounded())
            case "{": s.brushHardness = max(0, s.brushHardness - 25)
            case "}": s.brushHardness = min(100, s.brushHardness + 25)
            default: break
            }
        }
        return true
    }
}

/// The canvas under the dialog: the Sky Move tool drags the sky, the Sky Brush paints it in or out.
final class SkyToolHandler: CanvasToolHandler {
    static let shared = SkyToolHandler()
    private var last: CGPoint?

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let m = SkyReplacementDialog.current else { return }
        last = e.point
        if m.tool == .brush { m.begin(at: e.point, option: e.modifiers.contains(.option)) }
    }
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let m = SkyReplacementDialog.current, let l = last else { return }
        if m.tool == .brush { m.extend(to: e.point) } else { m.move(dx: e.point.x - l.x, dy: e.point.y - l.y) }
        last = e.point
    }
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        last = nil
        if let m = SkyReplacementDialog.current, m.tool == .brush { m.end() }
    }
    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        guard let m = SkyReplacementDialog.current, let s = m.stroke else { return nil }
        let pts = s.stroke.points.map { mapping.toView(CGPoint(x: $0.x * mapping.canvasSize.width, y: $0.y * mapping.canvasSize.height)) }
        return AnyView(SkyStrokeOverlay(points: pts, width: s.stroke.size * mapping.canvasSize.width * mapping.scale, adds: s.add).allowsHitTesting(false))
    }
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        SkyReplacementDialog.current?.tool == .brush ? PSCursors.cursor(.brushCentre) : c.standard(.move)
    }
}
