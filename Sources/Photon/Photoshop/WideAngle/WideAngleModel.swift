import AppKit
import CoreImage
import PhotonCore

/// Adaptive Wide Angle's tools, in the strip's order, with Photoshop's keys.
enum WideAngleTool: String, CaseIterable {
    case constraint, polygon, move, hand, zoom

    var label: String {
        switch self {
        case .constraint: "Constraint Tool"
        case .polygon: "Polygon Constraint Tool"
        case .move: "Move Tool"
        case .hand: "Hand Tool"
        case .zoom: "Zoom Tool"
        }
    }
    var key: Character {
        switch self {
        case .constraint: "c"
        case .polygon: "y"
        case .move: "m"
        case .hand: "h"
        case .zoom: "z"
        }
    }
    var symbol: String {
        switch self {
        case .constraint: "line.diagonal"
        case .polygon: "pentagon"
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .hand: "hand.raised"
        case .zoom: "magnifyingglass"
        }
    }
    var hint: String {
        switch self {
        case .constraint: "Drag along something that should be straight. ⇧ holds it level or upright. Drag an end to move it, its middle to bend it, a round handle to turn it; ⌥-click takes it away."
        case .polygon: "Click the corners of something flat, and the first one again to close it. Drag a corner to move it; ⌥-click a side takes it away."
        case .move: "Drag to move the picture in its frame."
        case .hand: "Drag to look at another part."
        case .zoom: "Click to zoom in, ⌥-click to zoom out."
        }
    }
}

/// The Adaptive Wide Angle window's state: the filter being set, the tools, the view, its own undo and the preview.
@MainActor @Observable final class WideAngleModel {
    let doc: DocumentModel
    let layerID: UUID
    /// The filter being edited (its place in the layer's stack), nil for a new one.
    let editIndex: Int?
    let canvasSize: CGSize
    /// The layer's frame, canvas px from the top left: constraints are places in it.
    let frame: CGRect
    /// Preview px per canvas px.
    @ObservationIgnored let k: CGFloat
    /// What the photo's metadata says of its lens.
    private(set) var context = LensProfileContext()
    private(set) var profile: LensProfileCorrection?

    var filter: SmartFilter { didSet { if filter != oldValue { render() } } }
    @ObservationIgnored private var opening: SmartFilter
    var geometry: WideAngle { get { filter.wideAngle ?? WideAngle() } set { filter.wideAngle = newValue } }

    var tool: WideAngleTool = .constraint { didSet { if tool != oldValue { corners = [] } } }
    /// The constraint in hand.
    var selected: UUID?
    /// The polygon's corners put down so far (places in the picture).
    var corners: [WideAngle.Point] = []
    /// The line being drawn or changed, until the mouse comes up.
    private(set) var draft: WideAngle.Line?
    private(set) var draftPolygon: WideAngle.Polygon?
    /// Where a constraint is being turned to, degrees.
    private(set) var turning: Double?

    var preview = true
    var showConstraints = true
    var showMesh = false

    // Preview
    private(set) var loaded = false
    @ObservationIgnored private var input: CIImage?
    private(set) var original: CGImage?
    private(set) var rendered: CGImage?
    private(set) var result: WideAngleResult?
    /// The filter `rendered` and `result` were made with.
    private(set) var shown: SmartFilter?
    private(set) var rendering = false
    @ObservationIgnored private var dirty = false

    // Pointer and view
    var hover: CGPoint?
    var spaceHand = false
    var altDown = false
    var zoom: CGFloat?
    var pan: CGSize = .zero
    var viewSize = CGSize(width: 900, height: 700)

    private var undone: [SmartFilter] = []
    private var redone: [SmartFilter] = []

    init(doc: DocumentModel, layer l: DocLayer, editIndex: Int?) {
        self.doc = doc
        layerID = l.id
        self.editIndex = editIndex
        canvasSize = doc.document.size
        frame = LiquifyRender.meshRect(of: l, in: doc.document)
        k = min(1, 2400 / max(canvasSize.width, canvasSize.height, 1))
        let f = editIndex.flatMap { l.filters.indices.contains($0) ? l.filters[$0] : nil } ?? SmartFilter(.adaptiveWideAngle)
        filter = f; opening = f
    }

    func load() async {
        let d = doc.document, renderer = doc.renderer, id = layerID, k = k, size = canvasSize, new = editIndex == nil
        guard let l = d.layer(id) else { return }
        let below = Array(l.filters.prefix(editIndex ?? l.filters.count))
        let (img, c, p, start) = await Task.detached(priority: .userInitiated) { () -> (CGImage?, LensProfileContext, LensProfileCorrection?, SmartFilter) in
            let full = CGRect(x: 0, y: 0, width: size.width * k, height: size.height * k).integral
            let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: full)
            let layer = renderer.filterPreview(id, in: d, filters: below, scale: k, rect: CGRect(origin: .zero, size: size)).map { $0.composited(over: clear) }
            let c = LensProfileContext.layer(l, in: d, package: renderer.package)
            return (layer.flatMap { renderer.cgImage($0, colorSpace: d.canvas.colorSpace) }, c, WideAngle.profile(for: c), SmartFilter.wideAngle(for: c))
        }.value
        context = c; profile = p; original = img
        input = img.map { CIImage(cgImage: $0) }
        loaded = true
        if new { opening = start; filter = start }
        render()
    }

    /// The result again; one render at a time, the last one asked for always shown.
    func render() {
        guard let input else { return }
        if rendering { dirty = true; return }
        rendering = true; dirty = false
        let f = filter, b = frame, k = k, H = canvasSize.height, renderer = doc.renderer, cs = doc.document.canvas.colorSpace
        Task {
            let (r, img) = await Task.detached(priority: .userInitiated) { () -> (WideAngleResult, CGImage?) in
                let r = WideAngleResult.of(f, width: b.width, height: b.height)
                let out = WideAngleResult.draw(f, on: input, frame: CGRect(x: b.minX * k, y: (H - b.maxY) * k, width: b.width * k, height: b.height * k))
                return (r, renderer.cgImage(out, colorSpace: cs))
            }.value
            result = r; rendered = img; shown = f
            rendering = false
            if dirty { render() }
        }
    }
    var settled: Bool { loaded && !rendering && !dirty && shown == filter }

    // MARK: Settings

    var correction: WideAngle.Correction {
        get { WideAngle.Correction(rawValue: Int(filter.value("correction"))) ?? .perspective }
        set {
            guard newValue != correction, problem(newValue) == nil else { return }
            keep()
            var f = filter
            f["correction"] = Double(newValue.rawValue)
            if newValue == .auto {
                var w = f.wideAngle ?? WideAngle()
                if let profile { w.profile = profile }
                f.wideAngle = w
            }
            filter = f
        }
    }
    func problem(_ c: WideAngle.Correction) -> String? { WideAngle.problem(c, size: frame.size, profile: profile ?? filter.wideAngle?.profile) }

    /// As Shot: the focal length and crop factor are the photo's.
    var asShot: Bool {
        get { shot.map { filter.value("focal") == $0.focal && filter.value("crop") == $0.crop } ?? false }
        set { if newValue, let s = shot, !asShot { keep(); var f = filter; f["focal"] = s.focal; f["crop"] = s.crop; filter = f } }
    }
    var shot: (focal: Double, crop: Double)? { context.shot?.focalLength.map { ($0, (WideAngle.cropFactor(context) * 100).rounded() / 100) } }

    // MARK: Undo

    /// Called before a change.
    func keep() { undone.append(filter); if undone.count > 100 { undone.removeFirst() }; redone = [] }
    var canUndo: Bool { !undone.isEmpty || !corners.isEmpty }
    func undo() {
        if !corners.isEmpty { corners.removeLast(); return }
        guard let f = undone.popLast() else { NSSound.beep(); return }
        redone.append(filter); filter = f
    }
    func redo() { guard let f = redone.popLast() else { NSSound.beep(); return }; undone.append(filter); filter = f }
    func reset() { corners = []; selected = nil; keep(); filter = opening }

    // MARK: Constraints

    /// Canvas px ↔ places in the frame of the result, and from there to the picture.
    private func fraction(_ p: CGPoint) -> WideAngle.Point { WideAngle.Point((p.x - frame.minX) / frame.width, (p.y - frame.minY) / frame.height) }
    private func canvas(_ p: WideAngle.Point) -> CGPoint { CGPoint(x: frame.minX + p.x * frame.width, y: frame.minY + p.y * frame.height) }
    /// The place in the picture under a canvas point; nil where the result shows none of it.
    func source(_ p: CGPoint) -> WideAngle.Point? {
        guard let q = result?.back(fraction(p)), q.x >= -0.02, q.y >= -0.02, q.x <= 1.02, q.y <= 1.02 else { return nil }
        return WideAngle.Point(min(max(q.x, 0), 1), min(max(q.y, 0), 1))
    }
    func place(_ p: WideAngle.Point) -> CGPoint { canvas(result?.forward(p) ?? p) }

    /// A constraint as it runs in the result; a straight one between its ends when the lens can't draw it.
    func path(_ l: WideAngle.Line) -> (points: [CGPoint], valid: Bool) {
        if let c = result?.curve(l) { return (c.map(place), true) }
        return ([place(l.a), place(l.b)], false)
    }
    func path(_ p: WideAngle.Polygon) -> (points: [CGPoint], valid: Bool) {
        if let s = result?.sides(p) { return (s.flatMap { $0.map(place) }, true) }
        return (p.points.map(place) + p.points.prefix(1).map(place), false)
    }
    /// The middle of a constraint's curve, and the two handles that turn it.
    func middle(_ l: WideAngle.Line) -> CGPoint { let p = path(l).points; return p[p.count / 2] }
    func turners(_ l: WideAngle.Line) -> [CGPoint] {
        let a = place(l.a), b = place(l.b), m = middle(l), r = 44 / scale
        let t = turning.map { $0 * .pi / 180 } ?? atan2(b.y - a.y, b.x - a.x)
        return [CGPoint(x: m.x - sin(t) * r, y: m.y + cos(t) * r), CGPoint(x: m.x + sin(t) * r, y: m.y - cos(t) * r)]
    }

    enum Part: Equatable { case line(UUID), end(UUID, Int), middle(UUID), turner(UUID), side(UUID), corner(UUID, Int) }
    private func near(_ a: CGPoint, _ b: CGPoint, _ r: CGFloat = 7) -> Bool { hypot(a.x - b.x, a.y - b.y) <= r / scale }
    private func along(_ p: CGPoint, _ c: [CGPoint]) -> Bool {
        zip(c, c.dropFirst()).contains { a, b in
            let d = CGPoint(x: b.x - a.x, y: b.y - a.y), n = d.x * d.x + d.y * d.y
            let t = n > 0 ? min(max(((p.x - a.x) * d.x + (p.y - a.y) * d.y) / n, 0), 1) : 0
            return near(p, CGPoint(x: a.x + d.x * t, y: a.y + d.y * t), 5)
        }
    }
    /// What of a constraint is under a canvas point, the one in hand first.
    func part(at p: CGPoint) -> Part? {
        guard showConstraints else { return nil }
        let g = geometry
        if let l = g.lines.first(where: { $0.id == selected }) {
            if near(p, place(l.a)) { return .end(l.id, 0) }
            if near(p, place(l.b)) { return .end(l.id, 1) }
            if near(p, middle(l)) { return .middle(l.id) }
            if turners(l).contains(where: { near(p, $0) }) { return .turner(l.id) }
        }
        for l in g.lines.reversed() {
            if near(p, place(l.a)) { return .end(l.id, 0) }
            if near(p, place(l.b)) { return .end(l.id, 1) }
        }
        for q in g.polygons.reversed() { if let i = q.points.firstIndex(where: { near(p, place($0)) }) { return .corner(q.id, i) } }
        if let l = g.lines.last(where: { along(p, path($0).points) }) { return .line(l.id) }
        if let q = g.polygons.last(where: { along(p, path($0).points) }) { return .side(q.id) }
        return nil
    }
    private func owner(_ p: Part) -> UUID { switch p { case .line(let i), .end(let i, _), .middle(let i), .turner(let i), .side(let i), .corner(let i, _): i } }

    func delete(_ id: UUID? = nil) {
        guard let id = id ?? selected, geometry.lines.contains(where: { $0.id == id }) || geometry.polygons.contains(where: { $0.id == id }) else { NSSound.beep(); return }
        keep()
        var g = geometry
        g.lines.removeAll { $0.id == id }; g.polygons.removeAll { $0.id == id }
        geometry = g
        if selected == id { selected = nil }
    }

    func setOrientation(_ id: UUID, _ o: WideAngle.Orientation) {
        guard let i = geometry.lines.firstIndex(where: { $0.id == id }), geometry.lines[i].orientation != o else { return }
        keep()
        var g = geometry; g.lines[i].orientation = o; geometry = g
    }

    /// Level or upright, whichever the constraint is nearer to in the result.
    private func nearest(_ l: WideAngle.Line) -> WideAngle.Orientation {
        let a = place(l.a), b = place(l.b)
        return abs(b.x - a.x) >= abs(b.y - a.y) ? .horizontal : .vertical
    }

    // MARK: The pointer (canvas px)

    private enum Drag { case none, draw(WideAngle.Point), change(Part), move(CGPoint, WideAngle) }
    @ObservationIgnored private var drag = Drag.none

    func down(_ p: CGPoint, option: Bool = false) {
        guard loaded, result != nil else { return }
        switch tool {
        case .constraint, .polygon:
            // a constraint under the pointer: in hand, or gone
            if corners.isEmpty, let hit = part(at: p) {
                if option { delete(owner(hit)); return }
                selected = owner(hit)
                if case .line = hit { drag = .none } else if case .side = hit { drag = .none } else { drag = .change(hit) }
                return
            }
            guard !option else { NSSound.beep(); return }
            guard let s = source(p) else { NSSound.beep(); return }
            if tool == .constraint { selected = nil; drag = .draw(s); return }
            if corners.count > 2, near(p, place(corners[0]), 9) { closePolygon(); return }
            corners.append(s)
        case .move: keep(); drag = .move(p, geometry)
        case .hand, .zoom: break
        }
    }

    func dragged(_ p: CGPoint, shift: Bool = false) {
        switch drag {
        case .none: break
        case .draw(let a): if let b = source(p), b != a { var l = WideAngle.Line(a, b); if shift { l.orientation = nearest(l) }; draft = l }
        case .move(let from, let g):
            var n = g
            n.moveX = g.moveX + (p.x - from.x) / frame.width; n.moveY = g.moveY + (p.y - from.y) / frame.height
            geometry = n
        case .change(let part):
            switch part {
            case .end(let id, let i):
                guard var l = draft ?? geometry.lines.first(where: { $0.id == id }), let s = source(p) else { return }
                if i == 0 { l.a = s } else { l.b = s }
                if shift { l.orientation = nearest(l) }
                draft = l
            case .middle(let id):
                guard var l = geometry.lines.first(where: { $0.id == id }), let s = source(p), let r = result else { return }
                // how far off the lens's own curve, square to the line, in half-diagonals of the frame
                var plain = l; plain.bend = 0
                guard let c = r.curve(plain) else { return }
                let m = c[c.count / 2], w = frame.width, h = frame.height, R = hypot(w, h) / 2
                let dx = (l.b.x - l.a.x) * w, dy = (l.b.y - l.a.y) * h, n = max(hypot(dx, dy), 1e-6)
                l.bend = min(max(((s.x - m.x) * w * -dy + (s.y - m.y) * h * dx) / n / R, -0.5), 0.5)
                draft = l
            case .turner(let id):
                guard let l = geometry.lines.first(where: { $0.id == id }) else { return }
                let m = middle(l), a = place(l.a), b = place(l.b), was = atan2(b.y - a.y, b.x - a.x) * 180 / .pi
                var t = atan2(p.y - m.y, p.x - m.x) * 180 / .pi - 90
                // a handle on either side: the turn nearest to how it lies now
                while t - was > 90 { t -= 180 }; while t - was < -90 { t += 180 }
                turning = shift ? (t / 15).rounded() * 15 : t
            case .corner(let id, let i):
                guard var q = draftPolygon ?? geometry.polygons.first(where: { $0.id == id }), let s = source(p) else { return }
                q.points[i] = s; draftPolygon = q
            case .line, .side: break
            }
        }
    }

    func up(shift: Bool = false) {
        defer { drag = .none; draft = nil; draftPolygon = nil; turning = nil }
        switch drag {
        case .draw:
            guard let l = draft, result?.curve(l) != nil else { return }
            keep()
            var g = geometry; g.lines.append(l); geometry = g
            selected = l.id
        case .change(let part):
            var g = geometry
            if let l = draft, let i = g.lines.firstIndex(where: { $0.id == l.id }) { g.lines[i] = l }
            if let q = draftPolygon, let i = g.polygons.firstIndex(where: { $0.id == q.id }) { g.polygons[i] = q }
            if let t = turning, case .turner(let id) = part, let i = g.lines.firstIndex(where: { $0.id == id }) {
                let a = ((t.truncatingRemainder(dividingBy: 180) + 180).truncatingRemainder(dividingBy: 180) * 10).rounded() / 10
                g.lines[i].orientation = a == 0 || a == 180 ? .horizontal : a == 90 ? .vertical : .fixed(a > 90 ? a - 180 : a)
            }
            if g != geometry { keep(); geometry = g }
        case .none, .move: break
        }
    }

    func closePolygon() {
        guard corners.count > 2 else { NSSound.beep(); return }
        let q = WideAngle.Polygon(corners)
        corners = []
        guard result?.sides(q) != nil else { NSSound.beep(); return }
        keep()
        var g = geometry; g.polygons.append(q); geometry = g
        selected = q.id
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
}
