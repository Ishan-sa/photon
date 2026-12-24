import AppKit
import CoreImage
import PhotonCore

/// Vanishing Point's tools, in the strip's order, with Photoshop's keys.
enum VanishingTool: String, CaseIterable {
    case edit, create, marquee, stamp, brush, transform, eyedropper, measure, hand, zoom

    var label: String {
        switch self {
        case .edit: "Edit Plane Tool"
        case .create: "Create Plane Tool"
        case .marquee: "Marquee Tool"
        case .stamp: "Stamp Tool"
        case .brush: "Brush Tool"
        case .transform: "Transform Tool"
        case .eyedropper: "Eyedropper Tool"
        case .measure: "Measure Tool"
        case .hand: "Hand Tool"
        case .zoom: "Zoom Tool"
        }
    }
    var key: Character {
        switch self {
        case .edit: "v"
        case .create: "c"
        case .marquee: "m"
        case .stamp: "s"
        case .brush: "b"
        case .transform: "t"
        case .eyedropper: "i"
        case .measure: "r"
        case .hand: "h"
        case .zoom: "z"
        }
    }
    var symbol: String {
        switch self {
        case .edit: "cursorarrow"
        case .create: "squareshape.split.3x3"
        case .marquee: "rectangle.dashed"
        case .stamp: "seal"
        case .brush: "paintbrush.pointed"
        case .transform: "arrow.up.left.and.arrow.down.right.square"
        case .eyedropper: "eyedropper"
        case .measure: "ruler"
        case .hand: "hand.raised"
        case .zoom: "magnifyingglass"
        }
    }
    var paints: Bool { self == .stamp || self == .brush }
    /// What it does, in the bar under the picture.
    var hint: String {
        switch self {
        case .edit: "Drag a corner, an edge or the plane. ⌘-drag the middle of an edge to pull out a plane square to it; ⌥-drag it to turn that plane."
        case .create: "Click the four corners of something flat and rectangular. Backspace takes the last one back."
        case .marquee: "Drag to select on a plane; double-click selects all of it. ⌥-drag the selection to copy it, ⌘-drag to fill it from elsewhere."
        case .stamp: "⌥-click where to copy from, then paint."
        case .brush: "Paint in perspective. ⌥-click picks up a colour."
        case .transform: "Drag a corner or a side to scale what floats, outside it to turn it."
        case .eyedropper: "Click to pick the brush's colour."
        case .measure: "Drag along a plane to measure; type a known length and the rest follow."
        case .hand: "Drag to move the picture."
        case .zoom: "Click to zoom in, ⌥-click to zoom out."
        }
    }
}

/// The Vanishing Point window's state: the session (PhotonCore's `VanishingPoint`), the tools, the view.
@MainActor @Observable final class VanishingModel {
    /// A line put down with the Measure tool.
    struct Measurement: Equatable { var a: CGPoint, b: CGPoint }
    enum MoveMode: String, CaseIterable { case destination = "Destination", source = "Source" }

    let doc: DocumentModel
    let layerID: UUID?
    let canvasSize: CGSize
    /// Canvas px per pixel of the picture on screen.
    @ObservationIgnored let reduce: Int
    @ObservationIgnored private(set) var engine: VanishingPoint?
    private(set) var loaded = false
    var busy = false
    /// Goes up with every change of the picture, the planes or what's selected: the view draws again.
    private(set) var revision = 0
    @ObservationIgnored private(set) var image: CGImage?
    @ObservationIgnored private var context: CGContext?

    var tool: VanishingTool = .create { didSet { if tool != oldValue { toolChanged(from: oldValue) } } }
    static var lastStamp = VanishingPoint.Brush(diameter: 100, hardness: 50), lastBrush = VanishingPoint.Brush(diameter: 100, hardness: 50)
    var stamp = VanishingModel.lastStamp { didSet { Self.lastStamp = stamp } }
    var brush = VanishingModel.lastBrush { didSet { Self.lastBrush = brush } }
    var aligned = true
    var color: RGB
    var gridSize = 100.0
    var moveMode = MoveMode.destination
    var feather = 1.0 { didSet { engine?.feather = feather; redrawPiece() } }
    var opacity = 100.0 { didSet { engine?.opacity = opacity; redrawPiece() } }
    var heal = PlaneHeal.off { didSet { engine?.heal = heal; redrawPiece() } }
    /// Clip Operations to Surface Edges, Allow Multi-Surface Operations, Show Edges, Show Measurements.
    var clip = true { didSet { engine?.clip = clip; redrawPiece() } }
    var multi = true { didSet { engine?.multi = multi; redrawPiece() } }
    var showEdges = true
    var showMeasurements = true

    /// The plane the Edit Plane tool has.
    var selected: UUID?
    /// The corners put down so far.
    var nodes: [CGPoint] = []
    var measurements: [Measurement] = []
    var measured: Int?
    /// What a flat px is, in the units typed.
    var unit = 1.0

    // Pointer and view
    var hover: CGPoint?
    var spaceHand = false
    var altDown = false
    var commandDown = false
    var zoom: CGFloat?
    var pan: CGSize = .zero
    var viewSize = CGSize(width: 900, height: 700)
    @ObservationIgnored private var beforeX: (CGFloat?, CGSize)?

    init(doc: DocumentModel) {
        self.doc = doc
        layerID = doc.activeLayerID
        canvasSize = doc.document.size
        reduce = max(1, Int((max(canvasSize.width, canvasSize.height) / 2800).rounded(.up)))
        color = DocumentSession.shared.foreground
    }

    func load() async {
        let d = doc.document, r = doc.renderer, id = layerID, sel = doc.selection
        let e = await Task.detached(priority: .userInitiated) { VanishingPoint(d, active: id, renderer: r, selection: sel) }.value
        engine = e
        e.feather = feather; e.opacity = opacity; e.heal = heal; e.clip = clip; e.multi = multi
        let w = (Int(canvasSize.width) + reduce - 1) / reduce, h = (Int(canvasSize.height) + reduce - 1) / reduce
        context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: d.canvas.colorSpace.cgSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.interpolationQuality = reduce > 1 ? .high : .none
        selected = e.planes.last?.id
        if !e.planes.isEmpty { tool = .edit }
        loaded = true
        show(CGRect(origin: .zero, size: canvasSize))
    }

    /// Puts a changed box of the picture on screen.
    func show(_ box: CGRect) {
        revision &+= 1
        guard let engine, let context, !box.isNull, box.width > 0, box.height > 0 else { return }
        // to whole pixels of the smaller picture, so boxes meet without a seam
        let n = CGFloat(reduce), x = (box.minX / n).rounded(.down) * n, y = (box.minY / n).rounded(.down) * n
        let r = CGRect(x: x, y: y, width: (box.maxX / n).rounded(.up) * n - x, height: (box.maxY / n).rounded(.up) * n - y).intersection(CGRect(origin: .zero, size: canvasSize))
        guard let img = engine.image(r) else { return }
        let to = CGRect(x: r.minX / n, y: CGFloat(context.height) - r.maxY / n, width: r.width / n, height: r.height / n)
        context.setBlendMode(.copy)
        context.draw(img, in: to)
        image = context.makeImage()
    }

    private func redrawPiece() { if let engine, engine.piece != nil { show(engine.refresh()) } }

    private func toolChanged(from old: VanishingTool) {
        if tool != .create { nodes = [] }
        guard let engine else { return }
        // what floats stays for Marquee, Transform and looking around; any other tool puts it down
        if ![.marquee, .transform, .hand, .zoom].contains(tool) { show(engine.drop()) }
        revision &+= 1
    }

    // MARK: Undo

    func undo() {
        if !nodes.isEmpty { nodes.removeLast(); revision &+= 1; return }
        guard let engine, engine.canUndo else { return }
        show(engine.undo()); settle()
    }
    func redo() {
        guard let engine, engine.canRedo else { return }
        let had = Set(engine.planes.map(\.id))
        show(engine.redo())
        // a plane that comes back is the one in hand, as when it was made
        if let new = engine.planes.last(where: { !had.contains($0.id) }) { selected = new.id }
        settle()
    }

    private func settle() { if let s = selected, engine?.planes.contains(where: { $0.id == s }) != true { selected = engine?.planes.last?.id } }

    /// ⌥ Cancel: as it was when the window opened.
    func reset() {
        nodes = []; measurements = []; measured = nil
        guard let engine else { return }
        while engine.canUndo { show(engine.undo()) }
        settle()
    }

    // MARK: The pointer (canvas px)

    private enum Drag {
        case none, corner(UUID, Int), edge(UUID, Int), plane(UUID), tear(UUID, Int), angle(UUID)
        case select, marquee(VanishingPoint.Marquee), piece(VanishingPoint.Piece), fill, stroke, measure
        case scale(VanishingPoint.Piece, x: Int, y: Int), turn(VanishingPoint.Piece)
    }
    @ObservationIgnored private var drag = Drag.none
    @ObservationIgnored private var from = CGPoint.zero
    @ObservationIgnored private var planesBefore: [PerspectivePlane] = []
    @ObservationIgnored private var lastEnd: CGPoint?
    @ObservationIgnored private var moved = false

    struct Mods: OptionSet { let rawValue: Int; static let option = Mods(rawValue: 1), command = Mods(rawValue: 2), shift = Mods(rawValue: 4) }

    /// Six points on screen.
    private var reach: CGFloat { 7 / scale }
    private func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) <= reach }
    private static func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

    /// What of a plane is under the pointer: a corner, the middle of an edge.
    func node(at p: CGPoint) -> (id: UUID, corner: Int?, edge: Int?)? {
        guard let engine else { return nil }
        let order = (selected.map { [$0] } ?? []) + engine.planes.reversed().map(\.id).filter { $0 != selected }
        for id in order {
            let c = engine.corners(of: id)
            guard c.count == 4 else { continue }
            if let i = c.firstIndex(where: { near($0, p) }) { return (id, i, nil) }
            if let i = (0..<4).first(where: { near(Self.middle(c[$0], c[($0 + 1) % 4]), p) }) { return (id, nil, i) }
        }
        return nil
    }

    func down(_ p: CGPoint, clicks: Int = 1, _ mods: Mods = []) {
        guard let engine, loaded, !busy else { return }
        from = p; moved = false; drag = .none
        switch tool {
        case .create, .edit:
            if let n = node(at: p), nodes.isEmpty, tool == .edit || mods.contains(.command) {
                begin(n.id)
                if let c = n.corner { drag = .corner(n.id, c) } else if let e = n.edge {
                    drag = mods.contains(.command) ? .tear(n.id, e) : mods.contains(.option) && engine.planes.first { $0.id == n.id }?.fold != nil && e == 2 ? .angle(n.id) : .edge(n.id, e)
                }
            } else if tool == .create {
                if nodes.count < 3 { nodes.append(p) } else {
                    show(engine.drop())
                    engine.remember()
                    if let id = engine.addPlane(nodes + [p]) { nodes = []; selected = id; tool = .edit } else { engine.forget(); NSSound.beep() }
                }
            } else if let (s, i) = engine.plane(at: p), let id = s.faces[i].id {
                begin(id)
                drag = .plane(id)
            } else { selected = nil }
        case .marquee:
            if clicks == 2 { show(engine.drop()); engine.remember(); engine.selectPlane(at: p); break }
            if engine.isSelected(p) {
                if engine.piece != nil {
                    if mods.contains(.option) { engine.duplicate() } else { engine.remember() }
                    if let q = engine.piece { drag = .piece(q) }
                } else if mods.contains(.option) {
                    if engine.float(), let q = engine.piece { drag = .piece(q) }
                } else if mods.contains(.command) || moveMode == .source { drag = .fill } else if let m = engine.marquee { engine.remember(); drag = .marquee(m) }
            } else {
                let had = engine.piece != nil || engine.marquee != nil
                show(engine.drop())
                if had { engine.remember() }
                drag = .select
            }
        case .transform:
            guard let q = engine.piece else { NSSound.beep(); break }
            engine.remember()
            if let h = handle(at: p) { drag = .scale(q, x: h.x, y: h.y) } else if engine.isSelected(p) { drag = .piece(q) } else { drag = .turn(q) }
        case .stamp:
            if mods.contains(.option) { engine.setSource(p); break }
            guard engine.canStamp else { NSSound.beep(); break }
            stroke(p, .stamp, stamp, mods)
        case .brush:
            if mods.contains(.option) { pick(p); break }
            stroke(p, .color(color), brush, mods)
        case .eyedropper: pick(p)
        case .measure:
            if let i = measurements.indices.reversed().first(where: { near(measurements[$0].a, p) || near(measurements[$0].b, p) || near(Self.middle(measurements[$0].a, measurements[$0].b), p) }) {
                measured = i
                if near(measurements[i].a, p) { measurements[i] = Measurement(a: measurements[i].b, b: p); drag = .measure } else if near(measurements[i].b, p) { drag = .measure }
            } else if engine.plane(at: p) != nil {
                measurements.append(Measurement(a: p, b: p)); measured = measurements.count - 1; drag = .measure
            } else { measured = nil; NSSound.beep() }
        case .hand, .zoom: break
        }
        revision &+= 1
    }

    private func begin(_ id: UUID) {
        guard let engine else { return }
        show(engine.drop())
        selected = id
        engine.remember()
        planesBefore = engine.planes
    }

    private func stroke(_ p: CGPoint, _ ink: VanishingPoint.Ink, _ b: VanishingPoint.Brush, _ mods: Mods) {
        guard let engine else { return }
        // ⇧-click: straight on from where the last stroke ended
        if mods.contains(.shift), let l = lastEnd {
            show(engine.beginStroke(ink, brush: b, at: l, aligned: aligned))
            show(engine.moveStroke(to: p))
        } else { show(engine.beginStroke(ink, brush: b, at: p, aligned: aligned)) }
        drag = .stroke; lastEnd = p
    }

    private func pick(_ p: CGPoint) { if let c = engine?.color(at: p) { color = c } }

    func dragged(_ p: CGPoint, _ mods: Mods = []) {
        guard let engine else { return }
        moved = true
        switch drag {
        case .none: if tool == .eyedropper { pick(p) }
        case .corner(let id, let c): engine.planes = planesBefore; engine.moveCorner(id, c, to: p)
        case .edge(let id, let e): engine.planes = planesBefore; engine.moveEdge(id, e, to: p)
        case .plane(let id): engine.planes = planesBefore; engine.movePlane(id, from: from, to: p)
        case .tear(let id, let e):
            engine.planes = planesBefore
            selected = engine.tearOff(id, edge: e, to: p) ?? id
        case .angle(let id):
            engine.planes = planesBefore
            if var a = engine.angle(of: id, toward: p) {
                if mods.contains(.shift) { a = (a / 15).rounded() * 15 }
                engine.setAngle(id, a)
            }
        case .select: engine.select(from: from, to: mods.contains(.shift) ? square(p) : p)
        case .marquee(let m): engine.moveMarquee(from: m, grabbed: from, to: p)
        case .piece(let q): show(engine.movePiece(from: q, grabbed: from, to: p, straight: mods.contains(.shift)))
        case .fill: show(engine.fill(from: p, grabbed: from))
        case .stroke: show(engine.moveStroke(to: p)); lastEnd = p
        case .scale(let q, let x, let y): scale(q, x, y, p, mods)
        case .turn(let q): turn(q, p, mods)
        case .measure: if let m = measured { measurements[m].b = p }
        }
        revision &+= 1
    }

    func up() {
        guard let engine else { return }
        switch drag {
        case .corner, .edge, .plane, .tear, .angle: if engine.planes == planesBefore { engine.forget() }
        case .marquee, .piece, .scale, .turn: if !moved { engine.forget() }
        case .stroke: show(engine.endStroke())
        case .measure: if let m = measured, measurements[m].a == measurements[m].b { measurements.remove(at: m); measured = nil }
        case .none, .select, .fill: break
        }
        drag = .none
        revision &+= 1
    }

    var isDragging: Bool { if case .none = drag { return false }; return true }

    /// ⇧ with the Marquee tool: a square on the plane.
    private func square(_ p: CGPoint) -> CGPoint {
        guard let engine, let (s, i) = engine.plane(at: from), let a = s.flat(from), let b = s.flat(p, past: i) else { return p }
        let d = max(abs(b.x - a.x), abs(b.y - a.y))
        return s.canvas(CGPoint(x: a.x + (b.x < a.x ? -d : d), y: a.y + (b.y < a.y ? -d : d))) ?? p
    }

    // MARK: Transform

    /// What floats' handles on the canvas: its corners and the middles of its sides, as -1…1 across and down.
    func handles() -> [(x: Int, y: Int, at: CGPoint)] {
        guard let engine, let p = engine.piece else { return [] }
        return [(-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0)].compactMap { x, y in
            let w = CGPoint(x: p.rect.midX + CGFloat(x) * p.rect.width / 2, y: p.rect.midY + CGFloat(y) * p.rect.height / 2).applying(p.place)
            return engine.canvas(w, for: p).map { (x, y, $0) }
        }
    }
    private func handle(at p: CGPoint) -> (x: Int, y: Int)? { handles().first { near($0.at, p) }.map { ($0.x, $0.y) } }

    /// About the opposite side; ⌥ about the middle; ⇧ in proportion.
    private func scale(_ q: VanishingPoint.Piece, _ x: Int, _ y: Int, _ p: CGPoint, _ mods: Mods) {
        guard let engine, let w = engine.flat(p, for: q) else { return }
        let r = q.rect, l = w.applying(q.place.inverted()), middle = CGPoint(x: r.midX, y: r.midY)
        let still = mods.contains(.option) ? middle : CGPoint(x: middle.x - CGFloat(x) * r.width / 2, y: middle.y - CGFloat(y) * r.height / 2)
        let grip = CGPoint(x: middle.x + CGFloat(x) * r.width / 2, y: middle.y + CGFloat(y) * r.height / 2)
        var sx = x == 0 ? 1 : (l.x - still.x) / (grip.x - still.x), sy = y == 0 ? 1 : (l.y - still.y) / (grip.y - still.y)
        if mods.contains(.shift) { let k = x == 0 ? sy : y == 0 ? sx : abs(sx) > abs(sy) ? sx : sy; sx = k; sy = k }
        guard abs(sx) > 0.005, abs(sy) > 0.005 else { return }
        let t = CGAffineTransform(translationX: still.x, y: still.y).scaledBy(x: sx, y: sy).translatedBy(x: -still.x, y: -still.y)
        show(engine.setPiece(t.concatenating(q.place)))
    }

    private func turn(_ q: VanishingPoint.Piece, _ p: CGPoint, _ mods: Mods) {
        guard let engine, let a = engine.flat(from, for: q), let b = engine.flat(p, for: q) else { return }
        let c = CGPoint(x: q.rect.midX, y: q.rect.midY).applying(q.place)
        var by = atan2(b.y - c.y, b.x - c.x) - atan2(a.y - c.y, a.x - c.x)
        if mods.contains(.shift) { by = (by / (.pi / 12)).rounded() * (.pi / 12) }
        show(engine.setPiece(q.place.concatenating(CGAffineTransform(translationX: c.x, y: c.y).rotated(by: by).translatedBy(x: -c.x, y: -c.y))))
    }

    func flip(horizontal: Bool) { if let engine { show(engine.flip(horizontal: horizontal)) } }

    // MARK: Commands

    func paste(_ img: CGImage) {
        guard let engine else { return }
        tool = .marquee
        show(engine.paste(img))
    }

    /// Backspace: the last corner put down, what floats, a measurement, or the plane.
    func delete() {
        guard let engine else { return }
        if !nodes.isEmpty { nodes.removeLast() } else if engine.piece != nil { show(engine.discardPiece()) } else if tool == .measure, let m = measured {
            measurements.remove(at: m); measured = nil
        } else if tool == .edit || tool == .create, let id = selected, engine.planes.contains(where: { $0.id == id }) {
            engine.remember()
            engine.marquee = nil
            engine.planes = engine.planes.removing(id)
            selected = engine.planes.last?.id
        } else { NSSound.beep() }
        revision &+= 1
    }

    func deselect() { if let engine { show(engine.drop()) } }

    /// The arrow keys: what floats, or the marquee, a flat px (⇧ ten).
    func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        guard let engine else { return }
        if let p = engine.piece { engine.remember(); show(engine.setPiece(p.place.concatenating(CGAffineTransform(translationX: dx, y: dy)))) } else if var m = engine.marquee {
            engine.remember(); m.rect = m.rect.offsetBy(dx: dx, dy: dy); engine.marquee = m; revision &+= 1
        }
    }

    /// The selected plane's angle to the one it hangs on; nil for a first plane.
    var angle: Double? {
        get { _ = revision; return engine?.planes.first { $0.id == selected }?.fold?.angle }
        set { if let engine, let selected, let newValue { engine.setAngle(selected, newValue); revision &+= 1 } }
    }
    func angleBegan() { show(engine?.drop() ?? .null); engine?.remember() }

    func stepBrush(_ up: Bool, hardness: Bool = false) {
        func change(_ b: inout VanishingPoint.Brush) {
            if hardness { b.hardness = min(max(b.hardness + (up ? 25 : -25), 0), 100) } else {
                b.diameter = min(max((b.diameter * (up ? 1.15 : 1 / 1.15)).rounded() + (up ? 1 : -1) * (b.diameter < 8 ? 1 : 0), 1), VanishingPoint.Brush.diameters.upperBound)
            }
        }
        if tool == .stamp { change(&stamp) } else if tool == .brush { change(&brush) }
    }

    /// The measurement in hand: its length in the units typed, and its angle.
    func reading(_ m: Measurement) -> (length: Double, angle: Double)? { engine?.measure(m.a, m.b).map { ($0.length * unit, $0.angle) } }
    var length: Double? {
        get { _ = revision; return measured.flatMap { measurements.indices.contains($0) ? reading(measurements[$0])?.length : nil } }
        set {
            guard let newValue, newValue > 0, let m = measured, let r = engine?.measure(measurements[m].a, measurements[m].b), r.length > 0 else { return }
            unit = newValue / r.length; revision &+= 1
        }
    }

    // MARK: View

    var scale: CGFloat { zoom ?? fitScale }
    var fitScale: CGFloat { max(0.01, min((viewSize.width - 40) / canvasSize.width, (viewSize.height - 40) / canvasSize.height)) }
    var origin: CGPoint {
        let s = scale
        return CGPoint(x: (viewSize.width - canvasSize.width * s) / 2 + pan.width, y: (viewSize.height - canvasSize.height * s) / 2 + pan.height)
    }
    func toView(_ p: CGPoint) -> CGPoint { let o = origin, s = scale; return CGPoint(x: o.x + p.x * s, y: o.y + p.y * s) }
    func toCanvas(_ v: CGPoint) -> CGPoint { let o = origin, s = scale; return CGPoint(x: (v.x - o.x) / s, y: (v.y - o.y) / s) }
    var zoomLabel: String { "\(Int((scale * PSView.backing * 100).rounded()))%" }

    func setZoom(_ z: CGFloat, anchor: CGPoint? = nil) {
        let a = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), c = toCanvas(a), nz = min(max(z, 0.02), 32)
        zoom = nz; pan = .zero
        let o = origin
        pan = CGSize(width: a.x - c.x * nz - o.x, height: a.y - c.y * nz - o.y)
    }
    func zoomStep(_ dir: Int, anchor: CGPoint? = nil) {
        let steps: [CGFloat] = [0.0625, 0.125, 0.25, 1.0 / 3, 0.5, 2.0 / 3, 1, 2, 3, 4, 8, 16], px = scale * PSView.backing
        setZoom((dir > 0 ? steps.first { $0 > px * 1.01 } ?? 16 : steps.last { $0 < px * 0.99 } ?? 0.0625) / PSView.backing, anchor: anchor)
    }
    func fit() { zoom = nil; pan = .zero }

    /// X held: closer in where the pointer is, for placing a corner.
    func closeUp(_ on: Bool) {
        if on, beforeX == nil {
            beforeX = (zoom, pan)
            setZoom(scale * 3, anchor: hover.map(toView))
        } else if !on, let (z, p) = beforeX { zoom = z; pan = p; beforeX = nil }
    }
}
