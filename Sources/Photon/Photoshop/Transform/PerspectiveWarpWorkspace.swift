import AppKit
import PhotonCore
import SwiftUI

// Edit ▸ Perspective Warp, on the canvas as in Photoshop. Layout: drag to put a plane on the picture, drag its
// corners onto what it covers, drag inside to move it, ⇧-drag a side to make it longer or shorter; a side let go
// near another plane's joins it; Delete removes the plane last clicked. Warp: drag the pins; ⇧-click a side to
// straighten it and keep it so (yellow); arrows nudge the pin. L and W switch, Return goes from Layout to Warp and
// then commits, Esc cancels, H hides the grid. On a smart object (or a text / shape layer) it's a smart filter,
// opened again by double-clicking its row; on a pixel layer the pixels change.
// The warp itself is PhotonCore's (PerspectiveWarp.swift, PerspectiveWarpSolve.swift, PerspectiveWarpRender.swift).

@MainActor @Observable final class PerspectiveWarpSession {
    let layerID: UUID
    /// The smart filter being edited (its index), or where the new one goes.
    let filterIndex: Int
    let isNew: Bool
    /// A pixel layer: the pixels change on commit.
    let destructive: Bool
    /// The layer's bounds on the canvas, px.
    let rect: CGRect
    let before: PhotonDocument
    var warp: PerspectiveWarp
    var mode = PerspectiveWarp.Space.layout
    /// The pin in hand (its place is nudged by the arrows), and the plane last clicked (Delete removes it).
    var pin: UUID?
    var plane: UUID?
    var gridHidden = false
    var hover: CGPoint?
    var shiftDown = false
    /// Layout: the plane being drawn, and the pins what's dragged would join.
    var draft: [CGPoint]?
    var near: Set<UUID> = []
    @ObservationIgnored var drag: Drag?
    /// What ⌘Z goes back to while it's open.
    var undone: [PerspectiveWarp] = []
    var redone: [PerspectiveWarp] = []

    enum Drag {
        /// A new plane from a corner; the pins its corners would join.
        case draw(from: CGPoint, joins: [Int: UUID])
        /// Pins on the picture, from their places at the press; what they would join.
        case lay(from: CGPoint, pins: [UUID], start: PerspectiveWarp, joins: [UUID: UUID], places: [UUID: CGPoint])
        case side(plane: PerspectiveWarp.Plane, side: Int, start: PerspectiveWarp, joins: [UUID: UUID], places: [UUID: CGPoint])
        /// A pin in Warp.
        case warp(pin: UUID, from: CGPoint, start: PerspectiveWarp)
    }

    init(layerID: UUID, filterIndex: Int, isNew: Bool, destructive: Bool, rect: CGRect, before: PhotonDocument, warp: PerspectiveWarp) {
        self.layerID = layerID; self.filterIndex = filterIndex; self.isNew = isNew; self.destructive = destructive
        self.rect = rect; self.before = before; self.warp = warp
    }

    func toWarp(_ p: CGPoint) -> CGPoint { PerspectiveWarpRender.toWarp(p, warp, rect: rect) }
    func toCanvas(_ p: CGPoint) -> CGPoint { PerspectiveWarpRender.toDocument(p, warp, rect: rect) }
    /// Its own px per canvas px.
    var scale: Double { warp.width / Double(max(rect.width, 1)) }

    func pin(at p: CGPoint, radius r: Double) -> UUID? {
        warp.pins.map { ($0.id, toCanvas(mode == .warp ? $0.to : $0.at)) }.map { ($0.0, Double(hypot($0.1.x - p.x, $0.1.y - p.y))) }.filter { $0.1 <= r }.min { $0.1 < $1.1 }?.0
    }

    func edge(at p: CGPoint, radius r: Double) -> PerspectiveWarp.Edge? {
        func off(_ e: PerspectiveWarp.Edge) -> Double {
            let (a, b) = warp.ends(e, mode), c = toCanvas(a), d = toCanvas(b), dx = d.x - c.x, dy = d.y - c.y
            let t = min(max(((p.x - c.x) * dx + (p.y - c.y) * dy) / max(dx * dx + dy * dy, 1e-9), 0), 1)
            return Double(hypot(p.x - c.x - dx * t, p.y - c.y - dy * t))
        }
        return warp.edges.map { ($0, off($0)) }.filter { $0.1 <= r }.min { $0.1 < $1.1 }?.0
    }

    func plane(at p: CGPoint) -> PerspectiveWarp.Plane? {
        let q = toWarp(p)
        return warp.planes.last { l in
            let c = warp.corners(l, mode)
            return (0..<4).allSatisfy { (c[($0 + 1) % 4].x - c[$0].x) * (q.y - c[$0].y) - (c[($0 + 1) % 4].y - c[$0].y) * (q.x - c[$0].x) >= 0 }
        }
    }
}

/// The open Perspective Warps by document, observed (the options bar and canvas follow them).
@MainActor @Observable final class PerspectiveWarpRegistry {
    static let shared = PerspectiveWarpRegistry()
    var sessions: [UUID: PerspectiveWarpSession] = [:]
}

@MainActor enum PerspectiveWarpWorkspace {
    static func session(_ doc: DocumentModel) -> PerspectiveWarpSession? { PerspectiveWarpRegistry.shared.sessions[doc.id] }
    static func isActive(_ doc: DocumentModel) -> Bool { session(doc) != nil }

    /// It needs one layer with pixels (image, pixel, text or shape), not locked, as Puppet Warp does.
    static func canOpen(_ doc: DocumentModel?) -> Bool {
        guard let doc, !isActive(doc) else { return false }
        return PuppetWarpWorkspace.canOpen(doc) && !BlurGalleryWorkspace.isActive(doc)
    }

    /// Edit ▸ Perspective Warp on the active layer.
    static func begin(_ doc: DocumentModel?) {
        guard let doc else { return }
        if doc.transformState.isActive { doc.commitTransform() }
        guard canOpen(doc), let l = doc.activeLayer else { NSSound.beep(); return }
        let destructive: Bool = if case .paint = l.content { true } else { false }
        open(PerspectiveWarpSession(layerID: l.id, filterIndex: l.filters.count, isNew: true, destructive: destructive, rect: LiquifyRender.meshRect(of: l, in: doc.document),
                                    before: doc.document, warp: PerspectiveWarpRender.new(for: l, in: doc.document)), doc)
    }

    /// Double-click a Perspective Warp smart filter's row: its planes and pins again.
    static func edit(layer id: UUID, index i: Int, in doc: DocumentModel) {
        guard !isActive(doc), let l = doc.document.layer(id), l.filters.indices.contains(i), l.filters[i].kind == .perspectiveWarp else { NSSound.beep(); return }
        if doc.transformState.isActive { doc.commitTransform() }
        if doc.selectedLayerIDs != [id] { doc.select([id]) }
        let s = PerspectiveWarpSession(layerID: id, filterIndex: i, isNew: false, destructive: false, rect: LiquifyRender.meshRect(of: l, in: doc.document),
                                       before: doc.document, warp: l.filters[i].perspectiveWarp ?? PerspectiveWarpRender.new(for: l, in: doc.document))
        if !s.warp.isIdentity { s.mode = .warp }
        open(s, doc)
    }

    private static func open(_ s: PerspectiveWarpSession, _ doc: DocumentModel) {
        PerspectiveWarpRegistry.shared.sessions[doc.id] = s
        doc.beginGesture(label: "Perspective Warp")
        push(doc)
    }

    /// The warp as the layer shows it now (a smart filter while editing, even on a pixel layer). Layout shows the
    /// picture as it was, unless `whole`.
    static func push(_ doc: DocumentModel, whole: Bool = false) {
        guard let s = session(doc) else { return }
        let id = s.layerID, i = s.filterIndex, isNew = s.isNew
        var w = s.warp
        if s.mode == .layout, !whole { w.removeWarp() }
        doc.live { d in
            d = s.before
            d.update(id) { l in
                if isNew {
                    var f = SmartFilter(.perspectiveWarp)
                    f.perspectiveWarp = w
                    l.filters.insert(f, at: min(i, l.filters.count))
                    if l.filterMask == nil, !s.destructive { l.filterMask = LayerMask(Mask(base: 1)) }   // Photoshop's white filter mask
                } else if l.filters.indices.contains(i) {
                    l.filters[i].perspectiveWarp = w
                }
            }
        }
    }

    /// Return in Warp / the ✓ button.
    static func commit(_ doc: DocumentModel) {
        guard let s = session(doc) else { return }
        let w = s.warp, id = s.layerID, r = doc.renderer
        if w.isIdentity && s.isNew { cancel(doc); return }
        push(doc, whole: true)
        PerspectiveWarpRegistry.shared.sessions[doc.id] = nil
        if s.destructive {
            var failure: Error?
            doc.live { d in
                d = s.before
                do { try PerspectiveWarpRender.applyDestructively(w, to: id, in: &d, renderer: r) } catch { failure = error }
            }
            if let failure { DocumentSession.shared.alert = "Perspective Warp failed: \(failure.localizedDescription)" }
        }
        doc.endGesture(label: "Perspective Warp")
    }

    /// Esc / the ⃠ button.
    static func cancel(_ doc: DocumentModel) {
        guard let s = session(doc) else { return }
        PerspectiveWarpRegistry.shared.sessions[doc.id] = nil
        doc.live { $0 = s.before }
        doc.endGesture()
    }

    /// One edit: a step of its own for ⌘Z while the warp is open.
    static func change(_ doc: DocumentModel, _ body: (inout PerspectiveWarp) -> Void) {
        guard let s = session(doc) else { return }
        let was = s.warp
        body(&s.warp)
        guard s.warp != was else { return }
        s.undone.append(was); s.redone = []
        if let p = s.pin, s.warp.pin(p) == nil { s.pin = nil }
        push(doc)
    }

    /// ⌘Z and ⇧⌘Z while it's open. False when it isn't.
    static func step(_ doc: DocumentModel, back: Bool) -> Bool {
        guard let s = session(doc) else { return false }
        guard s.drag == nil, let w = back ? s.undone.popLast() : s.redone.popLast() else { NSSound.beep(); return true }
        if back { s.redone.append(s.warp) } else { s.undone.append(s.warp) }
        s.warp = w
        if w.planes.isEmpty { s.mode = .layout }
        push(doc)
        return true
    }

    /// The Layout and Warp buttons, L and W.
    static func setMode(_ m: PerspectiveWarp.Space, _ doc: DocumentModel) {
        guard let s = session(doc), s.mode != m else { return }
        guard m == .layout || !s.warp.planes.isEmpty else { NSSound.beep(); return }
        s.mode = m
        s.drag = nil; s.draft = nil; s.near = []
        push(doc)
    }

    static func auto(_ doc: DocumentModel, vertical: Bool, horizontal: Bool) { change(doc) { $0.auto(vertical: vertical, horizontal: horizontal) } }
    static func removeWarp(_ doc: DocumentModel) { change(doc) { $0.removeWarp() } }

    /// The arrows: the pin in hand, canvas px.
    static func nudge(_ doc: DocumentModel, dx: Double, dy: Double) {
        guard let s = session(doc), let id = s.pin else { NSSound.beep(); return }
        let k = s.scale, d = CGPoint(x: dx * k, y: dy * k), layout = s.mode == .layout
        change(doc) { w in
            if layout { let p = w.place(id, .layout); w.lay(towards: [id: CGPoint(x: p.x + d.x, y: p.y + d.y)]) } else { w.move([id], by: d) }
        }
    }
}

// MARK: - The canvas

final class PerspectiveWarpToolHandler: CanvasToolHandler {
    static let shared = PerspectiveWarpToolHandler()
    private typealias Work = PerspectiveWarpWorkspace

    /// How near a side of another plane joins it, its own px.
    private func reach(_ doc: DocumentModel, _ s: PerspectiveWarpSession) -> Double { handleRadius(doc) * 1.5 * s.scale }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let s = Work.session(doc) else { return }
        let r = handleRadius(doc), shift = e.modifiers.contains(.shift), q = s.toWarp(e.point)
        if s.mode == .warp {
            if let id = s.pin(at: e.point, radius: r) {
                s.pin = id
                s.drag = .warp(pin: id, from: q, start: s.warp)
            } else if shift, let edge = s.edge(at: e.point, radius: r) {
                var ok = true
                Work.change(doc) { ok = $0.toggleStraight(edge) }
                if !ok { NSSound.beep() }
            } else { s.pin = nil }
            return
        }
        if let id = s.pin(at: e.point, radius: r) {
            s.pin = id
            s.plane = s.warp.planes.last { $0.pins.contains(id) }?.id
            s.drag = .lay(from: q, pins: [id], start: s.warp, joins: [:], places: [:])
            return
        }
        s.pin = nil
        if shift, let edge = s.edge(at: e.point, radius: r), let l = s.warp.planes.last(where: { $0.edges.contains(edge) }), let i = l.edges.firstIndex(of: edge) {
            s.plane = l.id
            s.drag = .side(plane: l, side: i, start: s.warp, joins: [:], places: [:])
        } else if let l = s.plane(at: e.point) {
            s.plane = l.id
            s.drag = .lay(from: q, pins: Array(s.warp.joined(to: l)), start: s.warp, joins: [:], places: [:])
        } else {
            s.plane = nil
            s.drag = .draw(from: q, joins: [:])
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let s = Work.session(doc), let d = s.drag else { return }
        let q = s.toWarp(e.point), r = reach(doc, s)
        switch d {
        case .warp(let id, let from, let start):
            var w = start
            w.move([id], by: CGPoint(x: q.x - from.x, y: q.y - from.y))
            guard w != s.warp else { return }
            s.warp = w
            Work.push(doc)
        case .draw(let from, _):
            let a = CGPoint(x: min(from.x, q.x), y: min(from.y, q.y)), b = CGPoint(x: max(from.x, q.x), y: max(from.y, q.y))
            let corners = [a, CGPoint(x: b.x, y: a.y), b, CGPoint(x: a.x, y: b.y)]
            guard PerspectiveWarp.isPlane(corners) else { s.draft = nil; s.near = []; s.drag = .draw(from: from, joins: [:]); return }
            let joins = s.warp.joins(corners, sides: (0..<4).map { ($0, ($0 + 1) % 4) }, except: [], within: r)
            for j in joins.isEmpty ? [[:]] : [joins, [:]] {
                var w = s.warp
                guard w.addPlane(corners, joins: j) != nil else { continue }
                s.draft = corners.indices.map { j[$0].map { s.warp.place($0, .layout) } ?? corners[$0] }
                s.near = Set(j.values); s.drag = .draw(from: from, joins: j)
                break                                                                  // over another plane it stays as it last could be
            }
        case .lay(let from, let ids, let start, _, _):
            let places = Dictionary(uniqueKeysWithValues: ids.map { id in let p = start.place(id, .layout); return (id, CGPoint(x: p.x + q.x - from.x, y: p.y + q.y - from.y)) })
            let (joins, at) = moved(s, start, places, r)
            s.drag = .lay(from: from, pins: ids, start: start, joins: joins, places: at)
        case .side(let l, let i, let start, _, _):
            guard let places = start.stretched(l, side: i, to: q) else { return }
            let (joins, at) = moved(s, start, places, r)
            s.drag = .side(plane: l, side: i, start: start, joins: joins, places: at)
        }
    }

    /// Pins of the picture dragged to `places`: shown there, or as near as the planes can go, with what they'd join lit.
    private func moved(_ s: PerspectiveWarpSession, _ start: PerspectiveWarp, _ places: [UUID: CGPoint], _ r: Double) -> ([UUID: UUID], [UUID: CGPoint]) {
        let ids = Array(places.keys), with = start.planes.filter { !Set($0.pins).isDisjoint(with: ids) }
        let sides = Set(with.flatMap(\.edges)).compactMap { e in ids.firstIndex(of: e.a).flatMap { a in ids.firstIndex(of: e.b).map { (a, $0) } } }
        let found = start.joins(ids.map { places[$0]! }, sides: sides, except: Set(with.flatMap(\.pins)), within: r)
        let pairs = Dictionary(uniqueKeysWithValues: found.map { (ids[$0.key], $0.value) })
        var w = start
        w.lay(towards: places)
        s.warp = w
        var t = start
        let ok = !pairs.isEmpty && t.join(pairs, laying: places)
        s.near = ok ? Set(pairs.values) : []
        return (ok ? pairs : [:], places)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let s = Work.session(doc), let d = s.drag else { return }
        s.drag = nil; s.near = []
        /// The whole drag is one step.
        func finish(_ start: PerspectiveWarp, _ joins: [UUID: UUID], _ places: [UUID: CGPoint]) {
            var w = s.warp
            if !joins.isEmpty { var t = start; if t.join(joins, laying: places) { w = t } }
            s.warp = start
            Work.change(doc) { $0 = w }
            if let p = s.pin, let on = joins[p] { s.pin = on }
        }
        switch d {
        case .warp(_, _, let start): finish(start, [:], [:])
        case .lay(_, _, let start, let joins, let places), .side(_, _, let start, let joins, let places): finish(start, joins, places)
        case .draw(_, let joins):
            guard let q = s.draft else { return }
            s.draft = nil
            Work.change(doc) { s.plane = $0.addPlane(q, joins: joins) }
        }
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        guard let s = Work.session(doc) else { return }
        s.hover = e?.point
        s.shiftDown = e?.modifiers.contains(.shift) ?? false
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard let s = Work.session(doc) else { return false }
        let far: Double = event.modifierFlags.contains(.shift) ? 10 : 1
        guard s.drag == nil || event.keyCode == 53 else { return true }
        switch event.keyCode {
        case 36, 76:                                                            // Return, Enter: on to Warp, then done
            if s.mode == .layout, !s.warp.planes.isEmpty { Work.setMode(.warp, doc) } else { Work.commit(doc) }
        case 53: Work.cancel(doc)                                               // Esc
        case 37: Work.setMode(.layout, doc)                                     // L
        case 13: Work.setMode(.warp, doc)                                       // W
        case 4: s.gridHidden.toggle()                                           // H
        case 51, 117:                                                           // Delete: the plane
            if s.mode == .layout, let id = s.plane { s.plane = nil; Work.change(doc) { $0.removePlane(id) } } else { NSSound.beep() }
        case 123: Work.nudge(doc, dx: -far, dy: 0)
        case 124: Work.nudge(doc, dx: far, dy: 0)
        case 125: Work.nudge(doc, dx: 0, dy: far)
        case 126: Work.nudge(doc, dx: 0, dy: -far)
        default: break                                                          // Perspective Warp is modal
        }
        return true
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping m: CanvasMapping) -> AnyView? {
        guard let s = Work.session(doc) else { return nil }
        func view(_ p: CGPoint) -> CGPoint { m.toView(s.toCanvas(p)) }
        var o = PerspectiveWarpOverlay()
        let w = s.warp
        if !s.gridHidden {
            let lit = s.mode == .warp && s.shiftDown && s.drag == nil ? s.hover.flatMap { p in s.pin(at: p, radius: handleRadius(doc)) == nil ? s.edge(at: p, radius: handleRadius(doc)) : nil } : nil
            for l in w.planes { o.grid += w.grid(l, s.mode, cells: 4).map { (view($0.0), view($0.1)) } }
            for e in w.edges {
                let (a, b) = w.ends(e, s.mode), line = (view(a), view(b))
                if s.mode == .warp, w.isStraight(e) { o.straight.append(line) }
                else if e == lit || (s.near.contains(e.a) && s.near.contains(e.b)) { o.thick.append(line) }
                else { o.sides.append(line) }
            }
        }
        if let q = s.draft { o.sides += (0..<4).map { (view(q[$0]), view(q[($0 + 1) % 4])) } }
        o.pins = w.pins.map { .init(at: view(s.mode == .warp ? $0.to : $0.at), selected: $0.id == s.pin, near: s.near.contains($0.id)) }
        if s.mode == .layout, let id = s.plane, let l = w.planes.first(where: { $0.id == id }) { o.chosen = w.corners(l, .layout).map(view) }
        return AnyView(o)
    }

    var cursor: NSCursor { PSCursors.cursor(.crosshair) }

    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        guard let s = Work.session(doc), let p = c.point else { return cursor }
        let r = handleRadius(doc)
        if s.pin(at: p, radius: r) != nil { return PSCursors.cursor(.whiteArrow) }
        if s.mode == .warp { return PSCursors.cursor(.blackArrow) }
        if c.modifiers.contains(.shift), let e = s.edge(at: p, radius: r) {
            let (a, b) = s.warp.ends(e, .layout), u = c.mapping.toView(s.toCanvas(a)), v = c.mapping.toView(s.toCanvas(b))
            return PSCursors.cursor(.scale(angle: PSCursorLogic.handleAngle(from: .zero, to: CGPoint(x: u.y - v.y, y: v.x - u.x))))
        }
        return s.plane(at: p) != nil ? PSCursors.cursor(.move) : PSCursors.cursor(.crosshair, badge: .plus)
    }
}

/// The planes: their sides, the lines over them and the pins; sides kept straight are yellow.
struct PerspectiveWarpOverlay: View {
    struct Pin { var at: CGPoint; var selected: Bool; var near: Bool }
    typealias Line = (CGPoint, CGPoint)
    var grid: [Line] = [], sides: [Line] = [], thick: [Line] = [], straight: [Line] = []
    var pins: [Pin] = []
    var chosen: [CGPoint] = []

    var body: some View {
        Canvas { ctx, _ in
            func path(_ l: [Line]) -> Path { Path { p in for (a, b) in l { p.move(to: a); p.addLine(to: b) } } }
            if chosen.count == 4 { ctx.fill(Path { $0.addLines(chosen); $0.closeSubpath() }, with: .color(.white.opacity(0.08))) }
            for (l, back, front, colour) in [(grid, 1.6, 0.7, Color.white.opacity(0.75)), (sides, 3, 1.5, .white), (thick, 5.5, 3.5, Color(red: 0.25, green: 0.6, blue: 1)),
                                             (straight, 4, 2.2, Color(red: 1, green: 0.85, blue: 0.1))] where !l.isEmpty {
                ctx.stroke(path(l), with: .color(.black.opacity(0.4)), lineWidth: back)
                ctx.stroke(path(l), with: .color(colour), lineWidth: front)
            }
            for p in pins {
                let k: CGFloat = p.near ? 7 : 5, r = CGRect(x: p.at.x - k, y: p.at.y - k, width: 2 * k, height: 2 * k)
                ctx.fill(Path(ellipseIn: r), with: .color(p.near ? Color(red: 0.25, green: 0.6, blue: 1) : p.selected ? .white : Color(white: 0.15)))
                ctx.stroke(Path(ellipseIn: r), with: .color(p.selected ? .black : .white), lineWidth: 1.5)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - The options bar

struct PerspectiveWarpOptionsView: View {
    @Bindable var doc: DocumentModel
    private typealias Work = PerspectiveWarpWorkspace

    var body: some View {
        if let s = Work.session(doc) {
            HStack(spacing: 10) {
                Picker("", selection: Binding(get: { s.mode }, set: { Work.setMode($0, doc) })) {
                    Text("Layout").tag(PerspectiveWarp.Space.layout)
                    Text("Warp").tag(PerspectiveWarp.Space.warp)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Layout (L): put planes on the picture. Warp (W): move their pins")
                .disabled(s.warp.planes.isEmpty)
                if s.mode == .warp {
                    Divider().frame(height: 16)
                    Button { Work.auto(doc, vertical: true, horizontal: false) } label: { PerspectiveWarpLines(vertical: true, horizontal: false) }
                        .help("Auto-straighten vertical lines")
                    Button { Work.auto(doc, vertical: false, horizontal: true) } label: { PerspectiveWarpLines(vertical: false, horizontal: true) }
                        .help("Auto-level horizontal lines")
                    Button { Work.auto(doc, vertical: true, horizontal: true) } label: { PerspectiveWarpLines(vertical: true, horizontal: true) }
                        .help("Auto-warp to both vertical and horizontal lines")
                    Divider().frame(height: 16)
                    Button { Work.removeWarp(doc) } label: { Image(systemName: "arrow.counterclockwise") }
                        .help("Remove Warp").disabled(s.warp.movedPins == 0 && s.warp.straight.isEmpty)
                } else {
                    Text(s.warp.planes.isEmpty ? "Drag on the picture to draw a plane" : "Drag the corners onto what the plane covers").foregroundStyle(.secondary)
                }
                Divider().frame(height: 16)
                Button { Work.cancel(doc) } label: { Image(systemName: "nosign") }.help("Cancel Perspective Warp (Esc)")
                Button { Work.commit(doc) } label: { Image(systemName: "checkmark") }.help("Commit Perspective Warp (Return)")
            }
            .controlSize(.small)
        }
    }
}

/// The three automatic buttons' signs: upright lines, level lines, both.
private struct PerspectiveWarpLines: View {
    let vertical: Bool, horizontal: Bool
    var body: some View {
        Path { p in
            for i in 0..<3 {
                let t = 1.5 + CGFloat(i) * 4.5
                if vertical { p.move(to: CGPoint(x: t, y: 0)); p.addLine(to: CGPoint(x: t, y: 12)) }
                if horizontal { p.move(to: CGPoint(x: 0, y: t)); p.addLine(to: CGPoint(x: 12, y: t)) }
            }
        }
        .stroke(Color.primary, lineWidth: 1.2).frame(width: 12, height: 12)
    }
}
