import AppKit
import PhotonCore
import SwiftUI

// Filter ▸ Blur Gallery ▸ Field Blur…, Iris Blur…, Tilt-Shift…, Spin Blur… and Path Blur…, on the canvas as in Photoshop:
// a click adds a pin of the kind chosen in the options bar, dragging a pin moves it, dragging the
// ring round it sets its Blur, Delete removes it, H held hides the pins. An iris has its ellipse
// (drag the line to size it, a dot on it to stretch and turn it, the square to change its
// roundness, the inner dots for where it stops being sharp); a tilt-shift has solid lines (sharp
// up to them) and dashed ones (full blur from them), and the dot on a solid line turns it. A spin
// has an ellipse like an iris's, its ring sets the Blur Angle, and ⌥-dragging its pin moves the
// centre it turns round. A path is drawn point by point (a click on the last one, a double-click,
// Return or Esc ends it); a click on it adds a point, ⌥-click makes one a corner or a curve,
// ⌘-drag moves the whole path, Delete removes a point.
// Return commits, Esc cancels. It is one smart filter: double-click its row for the pins again.
// The blur is PhotonCore's (BlurGallery.swift).

@MainActor @Observable final class BlurGallerySession {
    enum Kind: String, CaseIterable { case field, iris, tilt, spin, path
        var label: String { switch self { case .field: "Field Blur"; case .iris: "Iris Blur"; case .tilt: "Tilt-Shift"; case .spin: "Spin Blur"; case .path: "Path Blur" } }
    }
    enum Part: Equatable { case pin, ring, irisLine, irisDot(Int), irisSquare, irisInner, tiltSharp, tiltFade, tiltTurn, spinCentre, pathPoint(Int), pathLine(Int), pathWhole, shape(end: Bool) }

    let layerID: UUID
    let filterIndex: Int
    let isNew: Bool
    /// The layer's frame on the canvas, px.
    let rect: CGRect
    let before: PhotonDocument
    /// The blur goes to the selected alpha channels or the layer mask: `layerID` is a layer of its `work`.
    @ObservationIgnored var channel: ChannelFilter?
    var filter: SmartFilter
    var kind: Kind
    var selected: UUID?
    var hidden = false
    /// The selected path's selected point, and whether clicks still add to that path.
    var point = 0
    var drawing = false
    /// Edit Blur Shapes: an arrow at each end of the selected path, the way it smears there and how far.
    var shapes = false
    /// Canvas px per view point, as last drawn or clicked.
    @ObservationIgnored var px = 1.0
    @ObservationIgnored var drag: (part: Part, from: CGPoint, start: BlurGallery, last: Double, turned: Double)?

    init(layerID: UUID, filterIndex: Int, isNew: Bool, rect: CGRect, before: PhotonDocument, filter: SmartFilter, kind: Kind) {
        self.layerID = layerID; self.filterIndex = filterIndex; self.isNew = isNew; self.rect = rect; self.before = before
        self.filter = filter; self.kind = kind
        selected = gallery.fields.first?.id ?? gallery.irises.first?.id ?? gallery.tilts.first?.id ?? gallery.spins.first?.id ?? gallery.paths.first?.id
        if let p = path { point = p.points.count - 1 }
    }

    var gallery: BlurGallery {
        get { filter.blurGallery ?? BlurGallery() }
        set { filter.blurGallery = newValue }
    }

    // Places are fractions of the frame, lengths fractions of its width.
    func canvas(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
    func place(_ p: CGPoint) -> (x: Double, y: Double) { ((p.x - rect.minX) / rect.width, (p.y - rect.minY) / rect.height) }

    struct Pin { var id: UUID; var kind: Kind; var at: CGPoint; var blur: Double }
    var pins: [Pin] {
        let g = gallery
        return g.fields.map { Pin(id: $0.id, kind: .field, at: canvas($0.x, $0.y), blur: $0.blur) }
            + g.irises.map { Pin(id: $0.id, kind: .iris, at: canvas($0.x, $0.y), blur: $0.blur) }
            + g.tilts.map { Pin(id: $0.id, kind: .tilt, at: canvas($0.x, $0.y), blur: $0.blur) }
            + g.spins.map { Pin(id: $0.id, kind: .spin, at: canvas($0.x, $0.y), blur: $0.spin) }
    }
    var isEmpty: Bool { pins.isEmpty && gallery.paths.isEmpty }
    var spin: BlurGallery.SpinPin? { gallery.spins.first { $0.id == selected } }
    var path: BlurGallery.Path? { gallery.paths.first { $0.id == selected } }
    /// The selected pin's ellipse: an iris, or a spin's in the same terms.
    var ellipse: BlurGallery.IrisPin? {
        iris ?? spin.map { s in var i = BlurGallery.IrisPin(x: s.x, y: s.y, rx: s.rx, ry: s.ry, angle: s.angle, inner: s.inner); i.id = s.id; return i }
    }
    /// Where a spin turns round.
    func centre(_ s: BlurGallery.SpinPin) -> CGPoint { turned(s.cx * s.rx, s.cy * s.ry, s.angle, about: canvas(s.x, s.y)) }
    /// A path's curve on the canvas, with the two points each piece lies between.
    func line(_ p: BlurGallery.Path) -> [(a: CGPoint, b: CGPoint, span: Int)] {
        func at(_ q: CGPoint) -> CGPoint { CGPoint(x: rect.minX + q.x * rect.width, y: rect.minY + q.y * rect.width) }
        return p.pieces(aspect: rect.height / rect.width).map { (at($0.a), at($0.b), $0.span) }
    }
    var iris: BlurGallery.IrisPin? { gallery.irises.first { $0.id == selected } }
    var tilt: BlurGallery.TiltPin? { gallery.tilts.first { $0.id == selected } }

    /// A point of the iris at `t` radians round it, `k` of the way out, canvas px.
    func irisPoint(_ i: BlurGallery.IrisPin, _ t: Double, _ k: Double = 1) -> CGPoint {
        let n = 2 + i.roundness * 6, c = cos(t), s = sin(t), e = pow(pow(abs(c), n) + pow(abs(s), n), -1 / n) * k
        return turned(c * e * i.rx, s * e * i.ry, i.angle, about: canvas(i.x, i.y))
    }
    /// (u along the angle, v across it), in frame widths, from a centre.
    func turned(_ u: Double, _ v: Double, _ angle: Double, about c: CGPoint) -> CGPoint {
        let a = angle * .pi / 180
        return CGPoint(x: c.x + (u * cos(a) - v * sin(a)) * rect.width, y: c.y + (u * sin(a) + v * cos(a)) * rect.width)
    }
    func local(_ p: CGPoint, _ angle: Double, about c: CGPoint) -> (u: Double, v: Double) {
        let a = angle * .pi / 180, dx = (p.x - c.x) / rect.width, dy = (p.y - c.y) / rect.width
        return (dx * cos(a) + dy * sin(a), -dx * sin(a) + dy * cos(a))
    }

    /// Where a path's end is and which way it goes there, radians on the canvas. nil: no curve yet.
    func tip(_ p: BlurGallery.Path, end: Bool) -> (at: CGPoint, way: Double)? {
        let l = line(p)
        guard let s = end ? l.last : l.first else { return nil }
        return (end ? s.b : s.a, atan2(s.b.y - s.a.y, s.b.x - s.a.x))
    }
    /// The head of a blur shape's arrow: End Point Speed long, from a little off the point so that one
    /// standing still can be taken hold of.
    func shape(_ p: BlurGallery.Path, end: Bool) -> CGPoint? {
        tip(p, end: end).map { t in
            let a = t.way + (end ? p.endTurn : p.startTurn) * .pi / 180, r = (end ? p.end : p.start) + Self.shapeGap * px
            return CGPoint(x: t.at.x + r * cos(a), y: t.at.y + r * sin(a))
        }
    }
    static let shapeGap: Double = 20

    static let ring: Double = 22
    static let square = Double.pi / 4

    /// What is under a canvas point; `px` is canvas px per view point.
    func hit(_ p: CGPoint, px: Double) -> (UUID?, Part)? {
        func near(_ q: CGPoint, _ r: Double) -> Bool { hypot(q.x - p.x, q.y - p.y) <= r * px }
        for pin in pins.reversed() where near(pin.at, 8) { return (pin.id, .pin) }
        if let s = pins.first(where: { $0.id == selected }), abs(hypot(s.at.x - p.x, s.at.y - p.y) / px - Self.ring) <= 6 { return (s.id, .ring) }
        if let s = spin, near(centre(s), 7) { return (s.id, .spinCentre) }
        if shapes, !drawing, let path {
            for end in [true, false] where shape(path, end: end).map({ near($0, 8) }) == true { return (path.id, .shape(end: end)) }
        }
        for path in gallery.paths.sorted(by: { a, _ in a.id == selected }) {
            for (k, q) in path.points.enumerated().reversed() where near(canvas(q.x, q.y), 8) { return (path.id, .pathPoint(k)) }
            for l in line(path) {
                let e = CGPoint(x: l.b.x - l.a.x, y: l.b.y - l.a.y), t = min(max(((p.x - l.a.x) * e.x + (p.y - l.a.y) * e.y) / max(e.x * e.x + e.y * e.y, 1e-9), 0), 1)
                if near(CGPoint(x: l.a.x + t * e.x, y: l.a.y + t * e.y), 5) { return (path.id, .pathLine(l.span)) }
            }
        }
        if let i = ellipse {
            for k in 0..<4 where near(irisPoint(i, Double(k) * .pi / 2), 7) { return (i.id, .irisDot(k)) }
            if iris != nil, near(irisPoint(i, Self.square), 7) { return (i.id, .irisSquare) }
            for k in 0..<4 where near(irisPoint(i, Double(k) * .pi / 2 + .pi / 4, i.inner), 7) { return (i.id, .irisInner) }
            if (0..<180).contains(where: { near(irisPoint(i, Double($0) * .pi / 90), 5) }) { return (i.id, .irisLine) }
        }
        if let t = tilt {
            let c = canvas(t.x, t.y), v = abs(local(p, t.angle, about: c).v) * rect.width / px
            for s in [-1.0, 1] where near(turned(0, s * t.sharp, t.angle, about: c), 7) { return (t.id, .tiltTurn) }
            if abs(v - t.sharp * rect.width / px) <= 5 { return (t.id, .tiltSharp) }
            if abs(v - t.fade * rect.width / px) <= 5 { return (t.id, .tiltFade) }
        }
        return nil
    }

    // MARK: Changes

    func add(_ k: Kind, at p: CGPoint) {
        let (x, y) = place(p)
        let blur = pins.first { $0.id == selected && $0.kind != .spin }?.blur ?? 15
        switch k {
        case .field: let n = BlurGallery.FieldPin(x: x, y: y, blur: blur); gallery.fields.append(n); selected = n.id
        case .iris: let n = BlurGallery.IrisPin(x: x, y: y, blur: blur); gallery.irises.append(n); selected = n.id
        case .tilt: let n = BlurGallery.TiltPin(x: x, y: y, blur: blur); gallery.tilts.append(n); selected = n.id
        case .spin: let n = BlurGallery.SpinPin(x: x, y: y, spin: spin?.spin ?? 15); gallery.spins.append(n); selected = n.id
        case .path:
            var g = gallery
            if drawing, let i = g.paths.firstIndex(where: { $0.id == selected }) { g.paths[i].points.append(.init(x, y)); point = g.paths[i].points.count - 1 }
            else {
                let n = BlurGallery.Path(points: [.init(x, y)], start: path?.start ?? 100, end: path?.end ?? 100)
                g.paths.append(n); selected = n.id; point = 0; drawing = true
            }
            gallery = g
        }
    }

    /// The path being drawn is done; one point isn't a path.
    func endDrawing() {
        guard drawing else { return }
        drawing = false
        gallery.paths.removeAll { $0.points.count < 2 }
        if path == nil, pins.first(where: { $0.id == selected }) == nil { selected = gallery.paths.last?.id ?? pins.last?.id; point = (path?.points.count ?? 1) - 1 }
    }

    /// A point on the curve where it was clicked, or a corner turned into a curve and back.
    func addPoint(_ span: Int, at p: CGPoint) {
        guard let i = gallery.paths.firstIndex(where: { $0.id == selected }) else { return }
        let (x, y) = place(p)
        gallery.paths[i].points.insert(.init(x, y), at: span + 1)
        point = span + 1
    }
    func toggleCorner() {
        guard let i = gallery.paths.firstIndex(where: { $0.id == selected }), gallery.paths[i].points.indices.contains(point) else { return }
        gallery.paths[i].points[point].corner.toggle()
    }

    func removeSelected() {
        guard let s = selected else { return }
        if let i = gallery.paths.firstIndex(where: { $0.id == s }), gallery.paths[i].points.count > (drawing ? 1 : 2), gallery.paths[i].points.indices.contains(point) {
            gallery.paths[i].points.remove(at: point)
            point = min(point, gallery.paths[i].points.count - 1)
            return
        }
        drawing = false
        gallery.spins.removeAll { $0.id == s }; gallery.paths.removeAll { $0.id == s }
        gallery.fields.removeAll { $0.id == s }; gallery.irises.removeAll { $0.id == s }; gallery.tilts.removeAll { $0.id == s }
        selected = pins.last?.id ?? gallery.paths.last?.id
        point = (path?.points.count ?? 1) - 1
    }

    /// The most `blur` can be: a spin's is an angle.
    var most: Double { spin != nil ? 360 : BlurGallery.maxBlur }
    /// The selected end of a path: 0 its start, 1 its end (a point between counts as the nearer one).
    var atEnd: Bool { point * 2 > (path?.points.count ?? 0) - 1 }

    /// The selected pin's Blur, a spin's Blur Angle, or the End Point Speed at the path's selected end.
    var blur: Double {
        get { path.map { atEnd ? $0.end : $0.start } ?? pins.first { $0.id == selected }?.blur ?? 0 }
        set {
            let b = (min(max(newValue, 0), most) * 10).rounded() / 10
            var g = gallery
            for i in g.spins.indices where g.spins[i].id == selected { g.spins[i].spin = b }
            for i in g.paths.indices where g.paths[i].id == selected { if atEnd { g.paths[i].end = b } else { g.paths[i].start = b } }
            for i in g.fields.indices where g.fields[i].id == selected { g.fields[i].blur = b }
            for i in g.irises.indices where g.irises[i].id == selected { g.irises[i].blur = b }
            for i in g.tilts.indices where g.tilts[i].id == selected { g.tilts[i].blur = b }
            gallery = g
        }
    }

    func dragged(to p: CGPoint, shift: Bool) {
        guard var d = drag, let id = selected else { return }
        var g = d.start
        if d.part == .pin {
            let dx = (p.x - d.from.x) / rect.width, dy = (p.y - d.from.y) / rect.height
            for i in g.fields.indices where g.fields[i].id == id { g.fields[i].x += dx; g.fields[i].y += dy }
            for i in g.irises.indices where g.irises[i].id == id { g.irises[i].x += dx; g.irises[i].y += dy }
            for i in g.tilts.indices where g.tilts[i].id == id { g.tilts[i].x += dx; g.tilts[i].y += dy }
            for i in g.spins.indices where g.spins[i].id == id { g.spins[i].x += dx; g.spins[i].y += dy }
            gallery = g; return
        }
        if case .shape(let end) = d.part, let i = g.paths.firstIndex(where: { $0.id == id }), let t = tip(g.paths[i], end: end) {
            let v = CGPoint(x: p.x - t.at.x, y: p.y - t.at.y), r = hypot(v.x, v.y)
            guard r > 0 else { return }
            let far = (min(max(r - Self.shapeGap * px, 0), BlurGallery.maxBlur) * 10).rounded() / 10
            var turn = (BlurGallery.Path.turn((atan2(v.y, v.x) - t.way) * 180 / .pi) * 10).rounded() / 10
            if abs(turn) < 2 { turn = 0 }                                              // along the path again
            if end || shift { g.paths[i].end = far; g.paths[i].endTurn = turn }
            if !end || shift { g.paths[i].start = far; g.paths[i].startTurn = turn }
            gallery = g; return
        }
        if let i = g.paths.firstIndex(where: { $0.id == id }) {
            let dx = (p.x - d.from.x) / rect.width, dy = (p.y - d.from.y) / rect.height
            for k in g.paths[i].points.indices where d.part == .pathWhole || d.part == .pathPoint(k) { g.paths[i].points[k].x += dx; g.paths[i].points[k].y += dy }
            gallery = g; return
        }
        if d.part == .spinCentre, let i = g.spins.firstIndex(where: { $0.id == id }) {
            let s = g.spins[i], q = local(p, s.angle, about: canvas(s.x, s.y))
            var n = BlurGallery.SpinPin(x: s.x, y: s.y, spin: s.spin, rx: s.rx, ry: s.ry, angle: s.angle, inner: s.inner, cx: q.u / s.rx, cy: q.v / s.ry)
            if hypot(n.cx, n.cy) < 0.04 { n.cx = 0; n.cy = 0 }                        // back in the middle
            n.id = s.id; g.spins[i] = n
            gallery = g; return
        }
        if d.part == .ring {
            // once round is 100 px, and it keeps counting past a full turn
            guard let c = pins.first(where: { $0.id == id })?.at else { return }
            let a = atan2(p.y - c.y, p.x - c.x)
            var step = a - d.last
            if step > .pi { step -= 2 * .pi }; if step < -.pi { step += 2 * .pi }
            d.last = a; d.turned += step; drag = d
            let was = (d.start.fields.map { ($0.id, $0.blur) } + d.start.irises.map { ($0.id, $0.blur) } + d.start.tilts.map { ($0.id, $0.blur) } + d.start.spins.map { ($0.id, $0.spin) }).first { $0.0 == id }?.1 ?? 0
            blur = (was + d.turned / (2 * .pi) * (spin != nil ? 360 : 100)).rounded()
            return
        }
        func snapped(_ a: Double) -> Double {
            var x = shift ? (a / 15).rounded() * 15 : (a * 10).rounded() / 10
            x = x.truncatingRemainder(dividingBy: 360); if x > 180 { x -= 360 }; if x <= -180 { x += 360 }
            return x
        }
        let a = g.irises.firstIndex { $0.id == id }, b = g.spins.firstIndex { $0.id == id }
        if var s = a.map({ g.irises[$0] }) ?? b.map({ let k = g.spins[$0]; return BlurGallery.IrisPin(x: k.x, y: k.y, rx: k.rx, ry: k.ry, angle: k.angle, inner: k.inner) }) {
            let c = canvas(s.x, s.y), from = local(d.from, s.angle, about: c), now = local(p, s.angle, about: c)
            switch d.part {
            case .irisLine:
                let k = max(hypot(now.u, now.v) / max(hypot(from.u, from.v), 1e-6), 0.01)
                s.rx = min(max(s.rx * k, 0.005), 5); s.ry = min(max(s.ry * k, 0.005), 5)
            case .irisDot(let k):
                // the dot follows the pointer: how far out is that half-axis, which way is the angle
                let r = min(max(hypot(p.x - c.x, p.y - c.y) / rect.width, 0.005), 5)
                if k % 2 == 0 { s.rx = r } else { s.ry = r }
                if shift, b != nil { s.rx = r; s.ry = r }                              // ⇧: a circle
                s.angle = snapped(atan2(p.y - c.y, p.x - c.x) * 180 / .pi - Double(k) * 90)
            case .irisSquare:
                // from the ellipse's own corner (1/√2 out) to nearly the square's
                let out = hypot(now.u / s.rx, now.v / s.ry) / 2.0.squareRoot(), lo = pow(2, -1.0 / 2), hi = pow(2, -1.0 / 8)
                let e = min(max(out, lo), hi)
                s.roundness = min(max((-1 / log2(e) - 2) / 6, 0), 1)
            case .irisInner:
                let n = 2 + s.roundness * 6
                s.inner = min(max(pow(pow(abs(now.u) / s.rx, n) + pow(abs(now.v) / s.ry, n), 1 / n), 0), 0.99)
            default: break
            }
            if let a { g.irises[a] = s }
            if let b { g.spins[b].rx = s.rx; g.spins[b].ry = s.ry; g.spins[b].angle = s.angle; g.spins[b].inner = s.inner }
        }
        if let i = g.tilts.firstIndex(where: { $0.id == id }) {
            var s = g.tilts[i]
            let c = canvas(s.x, s.y), v = abs(local(p, s.angle, about: c).v)
            switch d.part {
            case .tiltSharp: s.sharp = min(v, s.fade - 0.001)
            case .tiltFade: s.fade = max(v, s.sharp + 0.001)
            case .tiltTurn:
                let was = atan2(d.from.y - c.y, d.from.x - c.x), a = atan2(p.y - c.y, p.x - c.x)
                s.angle = snapped(s.angle + (a - was) * 180 / .pi)
            default: break
            }
            g.tilts[i] = s
        }
        gallery = g
    }
}

/// The open Blur Galleries by document, observed (the options bar and canvas follow them).
@MainActor @Observable final class BlurGalleryRegistry {
    static let shared = BlurGalleryRegistry()
    var sessions: [UUID: BlurGallerySession] = [:]
}

@MainActor enum BlurGalleryWorkspace {
    static func session(_ doc: DocumentModel) -> BlurGallerySession? { BlurGalleryRegistry.shared.sessions[doc.id] }
    static func isActive(_ doc: DocumentModel) -> Bool { session(doc) != nil }
    static func canOpen(_ doc: DocumentModel?) -> Bool {
        guard let doc else { return false }
        return (doc.canAddSmartFilter || doc.filtersGreys(.blurGallery)) && !isActive(doc) && !PerspectiveWarpWorkspace.isActive(doc) && SmartFilterDialog.current == nil
    }

    static func begin(_ kind: BlurGallerySession.Kind, _ doc: DocumentModel?) {
        guard let doc else { return }
        if doc.transformState.isActive { doc.commitTransform() }
        guard canOpen(doc) else { NSSound.beep(); return }
        var f = SmartFilter(.blurGallery)
        f.blurGallery = .starting(kind.rawValue)
        if doc.filtersGreys(.blurGallery) {
            if let id = doc.greyMask, let l = doc.document.layer(id), l.locks.all {
                DocumentSession.shared.alert = "Could not use the Blur Gallery because the layer “\(l.name)” is locked."
                return
            }
            guard let c = ChannelFilter(doc), let l = c.work.activeLayer else { NSSound.beep(); return }
            let s = BlurGallerySession(layerID: l.id, filterIndex: 0, isNew: true, rect: doc.document.canvasRect, before: doc.document, filter: f, kind: kind)
            s.channel = c
            open(s, doc)
            return
        }
        guard let l = doc.activeLayer else { NSSound.beep(); return }
        f.channels = doc.partialColors
        open(BlurGallerySession(layerID: l.id, filterIndex: l.filters.count, isNew: true, rect: LiquifyRender.meshRect(of: l, in: doc.document),
                                before: doc.document, filter: f, kind: kind), doc)
    }

    /// Double-click its row: the pins again.
    static func edit(layer id: UUID, index i: Int, in doc: DocumentModel) {
        guard !isActive(doc), let l = doc.document.layer(id), l.filters.indices.contains(i), l.filters[i].kind == .blurGallery else { NSSound.beep(); return }
        if doc.transformState.isActive { doc.commitTransform() }
        if doc.selectedLayerIDs != [id] { doc.select([id]) }
        let g = l.filters[i].blurGallery ?? BlurGallery()
        open(BlurGallerySession(layerID: id, filterIndex: i, isNew: false, rect: LiquifyRender.meshRect(of: l, in: doc.document), before: doc.document,
                                filter: l.filters[i], kind: !g.fields.isEmpty || g.summary == "no pins" ? .field : !g.irises.isEmpty ? .iris : !g.tilts.isEmpty ? .tilt : !g.spins.isEmpty ? .spin : .path), doc)
    }

    private static func open(_ s: BlurGallerySession, _ doc: DocumentModel) {
        BlurGalleryRegistry.shared.sessions[doc.id] = s
        doc.beginGesture(label: "Blur Gallery")
        push(doc)
    }

    /// The pins as the layer shows them now.
    static func push(_ doc: DocumentModel) {
        guard let s = session(doc) else { return }
        let f = s.filter, id = s.layerID, i = s.filterIndex, isNew = s.isNew, before = s.before, sel = doc.selection
        if let c = s.channel {
            c.work.live { d in d.update(id) { $0.filters = [f] } }
            c.show()
            return
        }
        doc.live { d in
            d = before
            if isNew { DocumentModel.append(f, to: id, in: &d, selection: sel) }
            else { d.update(id) { if $0.filters.indices.contains(i) { $0.filters[i] = f } } }
        }
    }

    static func change(_ doc: DocumentModel, _ body: (BlurGallerySession) -> Void) {
        guard let s = session(doc) else { return }
        body(s)
        push(doc)
    }

    static func commit(_ doc: DocumentModel) {
        guard let s = session(doc) else { return }
        if s.drawing { change(doc) { $0.endDrawing() } }
        if s.isNew && s.gallery.isIdentity { cancel(doc); return }                     // nothing blurs: no filter
        BlurGalleryRegistry.shared.sessions[doc.id] = nil
        doc.endGesture(label: s.isNew ? "Blur Gallery" : "Edit Blur Gallery")
        if s.channel != nil { doc.filterAlphas(s.filter); return }
        SmartFilterUI.shared.remember(s.filter, from: doc.package)
    }

    static func cancel(_ doc: DocumentModel) {
        guard let s = session(doc) else { return }
        BlurGalleryRegistry.shared.sessions[doc.id] = nil
        if s.channel != nil { ChannelPreview.shared.clear(); doc.endGesture(); return }
        doc.live { $0 = s.before }
        doc.endGesture()
    }
}

// MARK: - The canvas

final class BlurGalleryToolHandler: CanvasToolHandler {
    static let shared = BlurGalleryToolHandler()

    /// Canvas px per view point.
    private func px(_ doc: DocumentModel) -> Double { handleRadius(doc) / 8 }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let s = BlurGalleryWorkspace.session(doc) else { return }
        s.px = px(doc)
        var part = BlurGallerySession.Part.pin
        let option = e.modifiers.contains(.option), last = s.drawing ? (s.path?.points.count ?? 0) - 1 : nil
        if e.clickCount > 1, s.drawing { BlurGalleryWorkspace.change(doc) { $0.endDrawing() }; return }
        if s.drawing, s.kind != .path { BlurGalleryWorkspace.change(doc) { $0.endDrawing() } }
        if let (id, p) = s.hit(e.point, px: px(doc)) {
            if s.drawing, id != s.selected || p == .pathPoint(last ?? -1) {               // on its last point, or something else: it's done
                BlurGalleryWorkspace.change(doc) { $0.endDrawing() }
                if id == s.selected { return }
            }
            s.selected = id; part = p
            if part == .pin, option, s.spin != nil { part = .spinCentre }
            switch part {
            case .pathPoint(let k):
                s.point = k
                if option { BlurGalleryWorkspace.change(doc) { $0.toggleCorner() } }
                if e.modifiers.contains(.command) { part = .pathWhole }
            case .pathLine(let span):
                if e.modifiers.contains(.command) { part = .pathWhole }
                else { BlurGalleryWorkspace.change(doc) { $0.addPoint(span, at: e.point) }; part = .pathPoint(s.point) }
            case .shape(let end): s.point = end ? (s.path?.points.count ?? 1) - 1 : 0          // End Point Speed shows that end's
            default: break
            }
        } else {
            BlurGalleryWorkspace.change(doc) { $0.add($0.kind, at: e.point) }
            if s.path != nil { part = .pathPoint(s.point) }
        }
        if s.path != nil {
            s.kind = .path
            s.drag = (part, e.point, s.gallery, 0, 0)
            return
        }
        if let k = s.pins.first(where: { $0.id == s.selected }) {
            s.kind = k.kind
            s.drag = (part, e.point, s.gallery, atan2(e.point.y - k.at.y, e.point.x - k.at.x), 0)
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard BlurGalleryWorkspace.session(doc)?.drag != nil else { return }
        BlurGalleryWorkspace.change(doc) { $0.dragged(to: e.point, shift: e.modifiers.contains(.shift)) }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { BlurGalleryWorkspace.session(doc)?.drag = nil }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard let s = BlurGalleryWorkspace.session(doc) else { return false }
        switch event.keyCode {
        case 36, 76, 53 where s.drawing: BlurGalleryWorkspace.change(doc) { $0.endDrawing() }     // the path is done
        case 36, 76: BlurGalleryWorkspace.commit(doc)                          // Return, Enter
        case 53: BlurGalleryWorkspace.cancel(doc)                              // Esc
        case 51, 117:                                                          // Delete: the selected pin
            if s.selected != nil { BlurGalleryWorkspace.change(doc) { $0.removeSelected() } } else { NSSound.beep() }
        case 4: s.hidden.toggle()                                              // H: hide / show the pins
        default: break                                                         // the Blur Gallery is modal
        }
        return true
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping m: CanvasMapping) -> AnyView? {
        guard let s = BlurGalleryWorkspace.session(doc), !s.hidden else { return nil }
        var o = BlurGalleryOverlay(pins: s.pins.map { .init(at: m.toView($0.at), lit: $0.blur / ($0.kind == .spin ? 360 : 100), selected: $0.id == s.selected,
                                                            label: $0.kind == .spin ? "Blur Angle: \(Int($0.blur.rounded()))°" : "Blur: \(Int($0.blur.rounded()))") })
        s.px = px(doc)
        for p in s.gallery.paths {
            let l = s.line(p), chosen = p.id == s.selected
            o.paths.append(.init(line: l.isEmpty ? [] : [m.toView(l[0].a)] + l.map { m.toView($0.b) }, points: p.points.map { m.toView(s.canvas($0.x, $0.y)) },
                                 corners: p.points.map(\.corner), chosen: chosen ? s.point : nil, selected: chosen))
        }
        if s.shapes, !s.drawing, let p = s.path {
            o.shapes = [false, true].compactMap { end in s.tip(p, end: end).flatMap { t in s.shape(p, end: end).map { (m.toView(t.at), m.toView($0)) } } }
        }
        if let k = s.spin, k.cx != 0 || k.cy != 0 { o.centre = m.toView(s.centre(k)) }
        if let i = s.ellipse {
            o.outline = (0...120).map { m.toView(s.irisPoint(i, Double($0) * .pi / 60)) }
            o.dots = (0..<4).map { m.toView(s.irisPoint(i, Double($0) * .pi / 2)) }
            o.inner = (0..<4).map { m.toView(s.irisPoint(i, Double($0) * .pi / 2 + .pi / 4, i.inner)) }
            if s.iris != nil { o.square = m.toView(s.irisPoint(i, BlurGallerySession.square)) }
        }
        if let t = s.tilt {
            let c = s.canvas(t.x, t.y), far = Double(hypot(CGFloat(doc.document.canvas.width), CGFloat(doc.document.canvas.height)) * 2 / s.rect.width)
            for k in [-1.0, 1] {
                o.solid.append((m.toView(s.turned(-far, k * t.sharp, t.angle, about: c)), m.toView(s.turned(far, k * t.sharp, t.angle, about: c))))
                o.dashed.append((m.toView(s.turned(-far, k * t.fade, t.angle, about: c)), m.toView(s.turned(far, k * t.fade, t.angle, about: c))))
                o.dots.append(m.toView(s.turned(0, k * t.sharp, t.angle, about: c)))
            }
        }
        return AnyView(o)
    }

    var cursor: NSCursor { PSCursors.cursor(.crosshair, badge: .plus) }

    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        guard let s = BlurGalleryWorkspace.session(doc), let p = c.point, s.hit(p, px: px(doc)) != nil else { return cursor }
        return PSCursors.cursor(.blackArrow)
    }
}

struct BlurGalleryOverlay: View {
    struct Pin { var at: CGPoint, lit: Double, selected: Bool, label: String }
    struct Line { var line: [CGPoint], points: [CGPoint], corners: [Bool], chosen: Int?, selected: Bool }
    var pins: [Pin]
    var paths: [Line] = []
    /// Blur shapes: from a path's end to the arrow's head.
    var shapes: [(CGPoint, CGPoint)] = []
    var centre: CGPoint?
    var outline: [CGPoint] = [], dots: [CGPoint] = [], inner: [CGPoint] = []
    var square: CGPoint?
    var solid: [(CGPoint, CGPoint)] = [], dashed: [(CGPoint, CGPoint)] = []

    var body: some View {
        Canvas { ctx, _ in
            func line(_ p: Path, dash: [CGFloat] = []) {
                ctx.stroke(p, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 2.5, dash: dash))
                ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: 1.2, dash: dash))
            }
            func box(_ c: CGPoint, _ r: CGFloat) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r) }
            func dot(_ p: Path) { ctx.fill(p, with: .color(.white)); ctx.stroke(p, with: .color(.black.opacity(0.6)), lineWidth: 0.8) }
            if !outline.isEmpty { var p = Path(); p.addLines(outline); p.closeSubpath(); line(p) }
            for (a, b) in solid { var p = Path(); p.move(to: a); p.addLine(to: b); line(p) }
            for (a, b) in dashed { var p = Path(); p.move(to: a); p.addLine(to: b); line(p, dash: [7, 5]) }
            for d in dots { dot(Path(ellipseIn: box(d, 4))) }
            for d in inner { dot(Path(ellipseIn: box(d, 5))) }
            if let square { dot(Path(box(square, 4.5))) }
            for p in paths {
                if p.line.count > 1 {
                    var l = Path(); l.addLines(p.line); line(l)
                    // which way it goes
                    let b = p.line[p.line.count - 1], a = p.line.last { hypot($0.x - b.x, $0.y - b.y) > 6 } ?? p.line[0], t = atan2(b.y - a.y, b.x - a.x)
                    var head = Path()
                    head.move(to: CGPoint(x: b.x + 17 * cos(t), y: b.y + 17 * sin(t)))
                    for k in [-1.0, 1] { head.addLine(to: CGPoint(x: b.x + 7 * cos(t) - k * 6 * sin(t), y: b.y + 7 * sin(t) + k * 6 * cos(t))) }
                    head.closeSubpath(); dot(head)
                }
                for (i, q) in p.points.enumerated() {
                    dot(p.corners[i] ? Path(box(q, 4.5)) : Path(ellipseIn: box(q, 5)))
                    if p.chosen == i { ctx.fill(Path(ellipseIn: box(q, 2.5)), with: .color(.black)) }
                }
            }
            for (a, b) in shapes {
                let t = atan2(b.y - a.y, b.x - a.x), red = Color(red: 0.95, green: 0.2, blue: 0.15)
                var l = Path(), head = Path()
                l.move(to: CGPoint(x: a.x + 6 * cos(t), y: a.y + 6 * sin(t))); l.addLine(to: b)
                ctx.stroke(l, with: .color(.black.opacity(0.45)), lineWidth: 3.2)
                ctx.stroke(l, with: .color(red), lineWidth: 1.8)
                head.move(to: CGPoint(x: b.x + 7 * cos(t), y: b.y + 7 * sin(t)))
                for k in [-1.0, 1] { head.addLine(to: CGPoint(x: b.x - 4 * cos(t) - k * 6 * sin(t), y: b.y - 4 * sin(t) + k * 6 * cos(t))) }
                head.closeSubpath()
                ctx.fill(head, with: .color(red)); ctx.stroke(head, with: .color(.black.opacity(0.6)), lineWidth: 0.8)
            }
            if let centre {
                for r in [6.0, 1.5] { ctx.stroke(Path(ellipseIn: box(centre, r)), with: .color(.black.opacity(0.6)), lineWidth: 3); ctx.stroke(Path(ellipseIn: box(centre, r)), with: .color(.white), lineWidth: 1.4) }
            }
            for pin in pins {
                let c = pin.at, selected = pin.selected
                if selected {
                    let r = BlurGallerySession.ring
                    ctx.stroke(Path(ellipseIn: box(c, r)), with: .color(.black.opacity(0.55)), lineWidth: 7)
                    ctx.stroke(Path(ellipseIn: box(c, r)), with: .color(.white.opacity(0.35)), lineWidth: 4.5)
                    // how much of the ring is lit: the first 100 px, or a whole turn, once round
                    var arc = Path()
                    arc.addArc(center: c, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * min(pin.lit, 1)), clockwise: false)
                    ctx.stroke(arc, with: .color(.white), lineWidth: 4.5)
                    let t = ctx.resolve(Text(pin.label).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.white))
                    let m = t.measure(in: CGSize(width: 120, height: 20)), bg = CGRect(x: c.x + r + 8, y: c.y - m.height / 2 - 2, width: m.width + 10, height: m.height + 4)
                    ctx.fill(Path(roundedRect: bg, cornerRadius: 3), with: .color(.black.opacity(0.75)))
                    ctx.draw(t, at: CGPoint(x: bg.midX, y: bg.midY))
                }
                ctx.fill(Path(ellipseIn: box(c, 6)), with: .color(.white))
                ctx.stroke(Path(ellipseIn: box(c, 6)), with: .color(.black.opacity(0.8)), lineWidth: 1)
                if selected { ctx.fill(Path(ellipseIn: box(c, 3)), with: .color(.black)) }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - The options bar

struct BlurGalleryOptionsView: View {
    @Bindable var doc: DocumentModel

    private func value(_ key: String) -> Binding<Double> {
        Binding(get: { BlurGalleryWorkspace.session(doc)?.filter.value(key) ?? 0 }, set: { v in BlurGalleryWorkspace.change(doc) { $0.filter[key] = v } })
    }

    var body: some View {
        if let s = BlurGalleryWorkspace.session(doc) {
            HStack(spacing: 10) {
                Text("Blur Tools:").foregroundStyle(.secondary)
                Picker("", selection: Binding(get: { s.kind }, set: { k in BlurGalleryWorkspace.change(doc) { $0.endDrawing() }; s.kind = k })) {
                    ForEach(BlurGallerySession.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().fixedSize().help("What a click on the picture adds")
                Text(s.path != nil ? "End Point Speed:" : s.spin != nil ? "Blur Angle:" : "Blur:").foregroundStyle(.secondary)
                Slider(value: Binding(get: { (s.blur / s.most).squareRoot() }, set: { v in BlurGalleryWorkspace.change(doc) { $0.blur = (v * v * $0.most).rounded() } }), in: 0...1)
                    .frame(width: 110).disabled(s.selected == nil)
                PSNumberField(title: "", value: Binding(get: { s.blur }, set: { v in BlurGalleryWorkspace.change(doc) { $0.blur = v } }),
                              range: 0...s.most, unit: s.spin != nil ? "°" : "px",
                              help: s.path != nil ? "How far the selected end of the path smears at 100% Speed" : s.spin != nil ? "How far the selected pin turns" : "The selected pin's blur").disabled(s.selected == nil)
                Divider().frame(height: 16)
                if s.kind == .spin || s.kind == .path { motion(s) } else { bokeh }
                Divider().frame(height: 16)
                Button { BlurGalleryWorkspace.change(doc) { $0.gallery = BlurGallery(); $0.selected = nil; $0.drawing = false } } label: { Image(systemName: "arrow.counterclockwise") }
                    .help("Remove all pins").disabled(s.isEmpty)
                Button { BlurGalleryWorkspace.cancel(doc) } label: { Image(systemName: "nosign") }.help("Cancel (Esc)")
                Button { BlurGalleryWorkspace.commit(doc) } label: { Image(systemName: "checkmark") }.help("OK (Return)")
            }
            .controlSize(.small)
        }
    }

    /// Path Blur's settings, and Motion Effects for it and Spin Blur.
    @ViewBuilder private func motion(_ s: BlurGallerySession) -> some View {
        if s.kind == .path {
            Picker("", selection: value("flash")) { Text("Basic Blur").tag(0.0); Text("Rear Sync Flash").tag(1.0) }
                .labelsHidden().fixedSize().help("Rear Sync Flash: a flash at the end of the exposure, so the picture stands sharp over its trail")
            PSNumberField(title: "Speed", value: value("speed"), range: 0...500, unit: "%", help: "How far every path smears")
            PSNumberField(title: "Taper", value: value("taper"), range: 0...100, unit: "%", help: "Fades the ends of the smear")
            Toggle("Centered Blur", isOn: Binding(get: { value("centered").wrappedValue >= 0.5 }, set: { value("centered").wrappedValue = $0 ? 1 : 0 }))
                .disabled(value("flash").wrappedValue >= 0.5).help("Smears both ways from each place, rather than only the way the path goes")
            Toggle("Edit Blur Shapes", isOn: Binding(get: { s.shapes }, set: { s.shapes = $0 }))
                .help("An arrow at each end of the selected path: drag it the way the picture should smear there, and as far (⇧: both ends)")
            Divider().frame(height: 16)
        }
        PSNumberField(title: "Strobe Strength", value: value("strobe"), range: 0...100, unit: "%", help: "How much of the light comes from flashes, rather than the whole exposure")
        PSNumberField(title: "Flashes", value: value("flashes"), range: 1...100, unit: "", help: "How many flashes there are")
        if s.kind == .spin { PSNumberField(title: "Duration", value: value("flashduration"), range: 0...360, unit: "°", help: "How far it turns during each flash") }
    }

    private var bokeh: some View {
        Group {
                PSNumberField(title: "Light Bokeh", value: value("bokeh"), range: 0...100, unit: "%", help: "How much blurred highlights stand out")
                PSNumberField(title: "Bokeh Color", value: value("bokehcolor"), range: 0...100, unit: "%", help: "How colourful they are")
                PSNumberField(title: "Light Range", value: value("lightlow"), range: 0...255, unit: "", help: "The darkest tone that counts as a highlight")
                Text("–").foregroundStyle(.secondary)
                PSNumberField(title: "", value: value("lighthigh"), range: 0...255, unit: "", help: "The brightest tone that counts as a highlight")
        }
    }
}

/// Filter ▸ Blur Gallery.
struct BlurGalleryMenu: View {
    let doc: DocumentModel?

    var body: some View {
        CommandSubmenu("Blur Gallery") {
            PSMenuItems(["blurGallery.field", "blurGallery.iris", "blurGallery.tilt", "blurGallery.path", "blurGallery.spin"])
        }
        .disabled(!BlurGalleryWorkspace.canOpen(doc))
    }
}
