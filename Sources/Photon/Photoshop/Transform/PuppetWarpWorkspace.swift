import AppKit
import PhotonCore
import SwiftUI

// Owner: track 3. Edit ▸ Puppet Warp, on the canvas as in Photoshop: a mesh built from the active
// layer's opaque outline (holes kept); click to add a pin, drag pins to move them (⇧-click selects several), ⌥-click
// a pin to delete it, ⌥-drag near a pin to turn it (its Rotate becomes Fixed), Delete removes the
// selected pins, H hides the mesh. The options bar has Mode, Density, Expansion, Show Mesh, Pin
// Depth, Rotate (Auto / Fixed and its angle), Remove All Pins, Cancel and Commit; Return commits,
// Esc cancels. On a smart object (or a text / shape layer) it's a smart filter, editable later
// by double-clicking its row; on a pixel layer it changes the pixels, as Photoshop does.
// The deformation is PhotonCore's (PuppetWarp.swift, PuppetRender.swift).

@MainActor @Observable final class PuppetWarpSession {
    let layerID: UUID
    /// The smart filter being edited (its index), or where the new one goes.
    let filterIndex: Int
    let isNew: Bool
    /// A pixel layer: the pixels change on commit.
    let destructive: Bool
    /// The mesh rect on the canvas, px (the layer's bounds).
    let rect: CGRect
    let before: PhotonDocument
    var warp: PuppetWarp
    var selected: Set<UUID> = []
    var showMesh = true
    /// H held: the mesh hides for a moment.
    var meshHidden = false
    var hover: CGPoint?
    var altDown = false
    @ObservationIgnored var drag: Drag?

    enum Drag {
        case pins(from: CGPoint, start: [UUID: CGPoint])
        case rotate(pin: UUID, centre: CGPoint, startAngle: Double, from: Double)
    }

    init(layerID: UUID, filterIndex: Int, isNew: Bool, destructive: Bool, rect: CGRect, before: PhotonDocument, warp: PuppetWarp) {
        self.layerID = layerID; self.filterIndex = filterIndex; self.isNew = isNew; self.destructive = destructive
        self.rect = rect; self.before = before; self.warp = warp
    }

    func toMesh(_ p: CGPoint) -> CGPoint { PuppetRender.toMesh(p, warp, rect: rect) }
    func toCanvas(_ p: CGPoint) -> CGPoint { PuppetRender.toDocument(p, warp, rect: rect) }

    /// The pin under a canvas point (within `r` canvas px), topmost first.
    func pin(at p: CGPoint, radius r: Double) -> PuppetPin? {
        warp.pins.reversed().first { hypot(Double(toCanvas($0.at).x - p.x), Double(toCanvas($0.at).y - p.y)) <= r }
    }
}

/// The open Puppet Warps by document, observed (the options bar and canvas follow them).
@MainActor @Observable final class PuppetWarpRegistry {
    static let shared = PuppetWarpRegistry()
    var sessions: [UUID: PuppetWarpSession] = [:]
}

@MainActor enum PuppetWarpWorkspace {
    private static var sessions: [UUID: PuppetWarpSession] {
        get { PuppetWarpRegistry.shared.sessions }
        set { PuppetWarpRegistry.shared.sessions = newValue }
    }

    static func session(_ doc: DocumentModel) -> PuppetWarpSession? { sessions[doc.id] }
    static func isActive(_ doc: DocumentModel) -> Bool { sessions[doc.id] != nil }

    /// Edit ▸ Puppet Warp needs one layer with pixels (image, pixel, text or shape), not locked.
    static func canOpen(_ doc: DocumentModel?) -> Bool {
        guard let doc, !isActive(doc), !PerspectiveWarpWorkspace.isActive(doc), doc.selectedLayerIDs.count == 1, let l = doc.activeLayer, !l.locks.all, !l.isBackground else { return false }
        switch l.content {
        case .image, .paint, .text, .shape: return LiquifyRender.meshRect(of: l, in: doc.document).width >= 2
        default: return false
        }
    }

    /// Edit ▸ Puppet Warp on the active layer.
    static func begin(_ doc: DocumentModel?) {
        guard let doc else { return }
        if doc.transformState.isActive { doc.commitTransform() }
        guard canOpen(doc), let l = doc.activeLayer else { NSSound.beep(); return }
        let destructive: Bool = if case .paint = l.content { true } else { false }
        guard let w = PuppetRender.newPuppet(for: l.id, in: doc.document, renderer: doc.renderer) else { NSSound.beep(); return }
        var w2 = w
        w2.mode = Defaults.mode; w2.density = Defaults.density; w2.expansion = Defaults.expansion
        let s = PuppetWarpSession(layerID: l.id, filterIndex: l.filters.count, isNew: true, destructive: destructive,
                                  rect: LiquifyRender.meshRect(of: l, in: doc.document), before: doc.document, warp: w2)
        open(s, doc)
    }

    /// Double-click a Puppet Warp smart filter's row: its pins again.
    static func edit(layer id: UUID, index i: Int, in doc: DocumentModel) {
        guard !isActive(doc), let l = doc.document.layer(id), l.filters.indices.contains(i), let w = l.filters[i].puppet else { NSSound.beep(); return }
        if doc.transformState.isActive { doc.commitTransform() }
        if doc.selectedLayerIDs != [id] { doc.select([id]) }
        let s = PuppetWarpSession(layerID: id, filterIndex: i, isNew: false, destructive: false,
                                  rect: LiquifyRender.meshRect(of: l, in: doc.document), before: doc.document, warp: w)
        open(s, doc)
    }

    private static func open(_ s: PuppetWarpSession, _ doc: DocumentModel) {
        sessions[doc.id] = s
        doc.beginGesture(label: "Puppet Warp")
        push(doc)
    }

    /// The pins as the layer shows them now (a smart filter while editing, even on a pixel layer).
    static func push(_ doc: DocumentModel) {
        guard let s = session(doc) else { return }
        let id = s.layerID, i = s.filterIndex, w = s.warp, isNew = s.isNew
        doc.live { d in
            d = s.before
            d.update(id) { l in
                if isNew {
                    var f = SmartFilter(.puppetWarp)
                    f.puppet = w
                    l.filters.insert(f, at: min(i, l.filters.count))
                    if l.filterMask == nil, !s.destructive { l.filterMask = LayerMask(Mask(base: 1)) }   // Photoshop's white filter mask
                } else if l.filters.indices.contains(i) {
                    l.filters[i].puppet = w
                }
            }
        }
    }

    /// Return / the ✓ button.
    static func commit(_ doc: DocumentModel) {
        guard let s = session(doc) else { return }
        sessions[doc.id] = nil
        Defaults.mode = s.warp.mode; Defaults.density = s.warp.density; Defaults.expansion = s.warp.expansion
        if s.warp.isIdentity && s.isNew {
            doc.live { $0 = s.before }
            doc.endGesture()
            return
        }
        if s.destructive {
            let w = s.warp, id = s.layerID, r = doc.renderer
            var failure: Error?
            doc.live { d in
                d = s.before
                do { try PuppetRender.applyDestructively(w, to: id, in: &d, renderer: r) } catch { failure = error }
            }
            if let failure { DocumentSession.shared.alert = "Puppet Warp failed: \(failure.localizedDescription)" }
        }
        doc.endGesture(label: "Puppet Warp")
    }

    /// Esc / the ⃠ button.
    static func cancel(_ doc: DocumentModel) {
        guard let s = session(doc) else { return }
        sessions[doc.id] = nil
        doc.live { $0 = s.before }
        doc.endGesture()
    }

    static func change(_ doc: DocumentModel, _ body: (PuppetWarpSession) -> Void) {
        guard let s = session(doc) else { return }
        body(s)
        push(doc)
    }

    /// The options carry over between uses, as Photoshop's do.
    enum Defaults {
        nonisolated(unsafe) static var mode: PuppetMode = .normal
        nonisolated(unsafe) static var density: PuppetDensity = .normal
        nonisolated(unsafe) static var expansion: Double = 2
    }

    // MARK: Pins

    static func addPin(at p: CGPoint, doc: DocumentModel) -> UUID? {
        guard let s = session(doc) else { return nil }
        let q = s.toMesh(p)
        // the pin goes on the content under the pointer: where the deformed mesh came from
        let rest: CGPoint
        if s.warp.isIdentity { rest = q } else if let r = PuppetRender.map(s.warp).source(at: q) { rest = r } else { NSSound.beep(); return nil }
        guard s.warp.mesh.locate(rest) != nil else { NSSound.beep(); return nil }
        let pin = PuppetPin(at: rest, to: q)
        change(doc) { $0.warp.pins.append(pin); $0.selected = [pin.id] }
        return pin.id
    }

    static func removeSelectedPins(_ doc: DocumentModel) {
        change(doc) { s in s.warp.pins.removeAll { s.selected.contains($0.id) }; s.selected = [] }
    }

    static func removeAllPins(_ doc: DocumentModel) {
        change(doc) { s in s.warp.pins = []; s.selected = [] }
    }

    /// Pin Depth ↑ (forward) / ↓ (backward): the selected pins' parts above / below the others.
    static func pinDepth(_ doc: DocumentModel, forward: Bool) {
        change(doc) { s in
            let others = s.warp.pins.filter { !s.selected.contains($0.id) }.map(\.depth)
            let to = forward ? (others.max() ?? 0) + 1 : (others.min() ?? 0) - 1
            for i in s.warp.pins.indices where s.selected.contains(s.warp.pins[i].id) { s.warp.pins[i].depth = to }
        }
    }

    /// Rotate: Auto, or Fixed at `angle` degrees, for the selected pins.
    static func setRotate(_ doc: DocumentModel, fixed angle: Double?) {
        change(doc) { s in
            for i in s.warp.pins.indices where s.selected.contains(s.warp.pins[i].id) {
                s.warp.pins[i].angle = angle.map { a in var x = a.truncatingRemainder(dividingBy: 360); if x > 180 { x -= 360 }; if x <= -180 { x += 360 }; return x }
            }
        }
    }
}

// MARK: - The canvas

final class PuppetToolHandler: CanvasToolHandler {
    static let shared = PuppetToolHandler()

    /// Within this of a pin (view points × zoom), ⌥ turns it instead of deleting it.
    private func ring(_ doc: DocumentModel) -> Double { handleRadius(doc) * 3.5 }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let s = PuppetWarpWorkspace.session(doc) else { return }
        let r = handleRadius(doc)
        let opt = e.modifiers.contains(.option), shift = e.modifiers.contains(.shift)
        if let pin = s.pin(at: e.point, radius: r) {
            if opt {                                                                  // ⌥-click a pin: delete it
                PuppetWarpWorkspace.change(doc) { s in s.warp.pins.removeAll { $0.id == pin.id }; s.selected.remove(pin.id) }
                return
            }
            if shift { if s.selected.contains(pin.id) { s.selected.remove(pin.id) } else { s.selected.insert(pin.id) } }
            else if !s.selected.contains(pin.id) { s.selected = [pin.id] }
            s.drag = .pins(from: s.toMesh(e.point), start: Dictionary(uniqueKeysWithValues: s.warp.pins.filter { s.selected.contains($0.id) }.map { ($0.id, $0.at) }))
            return
        }
        if opt, let pin = s.pin(at: e.point, radius: ring(doc)) {                     // ⌥-drag near a pin: turn it
            let c = s.toCanvas(pin.at)
            s.selected = [pin.id]
            let start = pin.angle ?? s.warp.autoAngle(of: pin.id)
            s.drag = .rotate(pin: pin.id, centre: c, startAngle: start, from: atan2(Double(e.point.y - c.y), Double(e.point.x - c.x)))
            return
        }
        // a click on the mesh adds a pin (and selects it)
        if let id = PuppetWarpWorkspace.addPin(at: e.point, doc: doc) {
            s.drag = .pins(from: s.toMesh(e.point), start: [id: s.toMesh(e.point)])
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let s = PuppetWarpWorkspace.session(doc), let d = s.drag else { return }
        switch d {
        case .pins(let from, let start):
            let q = s.toMesh(e.point)
            let dx = q.x - from.x, dy = q.y - from.y
            PuppetWarpWorkspace.change(doc) { s in
                for i in s.warp.pins.indices { if let a = start[s.warp.pins[i].id] { s.warp.pins[i].at = CGPoint(x: a.x + dx, y: a.y + dy) } }
            }
        case .rotate(let id, let c, let startAngle, let from):
            var a = startAngle + (atan2(Double(e.point.y - c.y), Double(e.point.x - c.x)) - from) * 180 / .pi
            if e.modifiers.contains(.shift) { a = (a / 15).rounded() * 15 }
            PuppetWarpWorkspace.change(doc) { s in
                if let i = s.warp.pins.firstIndex(where: { $0.id == id }) {
                    var x = a.truncatingRemainder(dividingBy: 360); if x > 180 { x -= 360 }; if x <= -180 { x += 360 }
                    s.warp.pins[i].angle = (x * 10).rounded() / 10
                }
            }
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        PuppetWarpWorkspace.session(doc)?.drag = nil
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        guard let s = PuppetWarpWorkspace.session(doc) else { return }
        s.hover = e?.point
        s.altDown = e?.modifiers.contains(.option) ?? false
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard let s = PuppetWarpWorkspace.session(doc) else { return false }
        switch event.keyCode {
        case 36, 76: PuppetWarpWorkspace.commit(doc); return true             // Return, Enter
        case 53: PuppetWarpWorkspace.cancel(doc); return true                  // Esc
        case 51, 117:                                                           // Delete: the selected pins
            if !s.selected.isEmpty { PuppetWarpWorkspace.removeSelectedPins(doc) } else { NSSound.beep() }
            return true
        case 4:                                                                 // H: hide / show the mesh
            s.meshHidden.toggle()
            return true
        default: return true                                                    // Puppet Warp is modal
        }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        guard let s = PuppetWarpWorkspace.session(doc) else { return nil }
        var edges: [(CGPoint, CGPoint)] = []
        if s.showMesh && !s.meshHidden {
            let m = s.warp.mesh, x = s.warp.isIdentity ? m.vertices : s.warp.solved()
            var seen = Set<Int>()
            for t in m.triangles {
                for (a, b) in [(t.0, t.1), (t.1, t.2), (t.2, t.0)] {
                    let key = min(a, b) * 1_000_003 + max(a, b)
                    guard seen.insert(key).inserted else { continue }
                    edges.append((mapping.toView(s.toCanvas(x[a])), mapping.toView(s.toCanvas(x[b]))))
                }
            }
        }
        let pins = s.warp.pins.map { p in
            PuppetOverlayView.Pin(at: mapping.toView(s.toCanvas(p.at)), selected: s.selected.contains(p.id), fixed: p.angle != nil)
        }
        // ⌥ near a pin, or turning one: the rotation ring and its angle
        var ring: (CGPoint, Double, Double)?
        if case .rotate(let id, _, _, _)? = s.drag, let p = s.warp.pins.first(where: { $0.id == id }) {
            ring = (mapping.toView(s.toCanvas(p.at)), p.angle ?? 0, Double(ringRadius(doc, mapping)))
        } else if s.altDown, let h = s.hover, s.pin(at: h, radius: handleRadius(doc)) == nil, let p = s.pin(at: h, radius: self.ring(doc)) {
            ring = (mapping.toView(s.toCanvas(p.at)), p.angle ?? s.warp.autoAngle(of: p.id), Double(ringRadius(doc, mapping)))
        }
        return AnyView(PuppetOverlayView(edges: edges, pins: pins, ring: ring))
    }

    private func ringRadius(_ doc: DocumentModel, _ m: CanvasMapping) -> CGFloat { CGFloat(ring(doc)) * m.scale * 0.8 }

    var cursor: NSCursor { PSCursors.cursor(.crosshair) }

    /// Over a pin: the arrow (⌥: the minus badge, a click deletes it); ⌥ near a pin: the rotate
    /// arrow; elsewhere the crosshair with a plus (a click adds a pin).
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        guard let s = PuppetWarpWorkspace.session(doc), let p = c.point else { return PSCursors.cursor(.crosshair) }
        let opt = c.modifiers.contains(.option)
        if s.pin(at: p, radius: handleRadius(doc)) != nil { return opt ? PSCursors.cursor(.crosshair, badge: .minus) : PSCursors.cursor(.blackArrow) }
        if opt, let pin = s.pin(at: p, radius: ring(doc)) {
            let v = c.mapping.toView(s.toCanvas(pin.at))
            return PSCursors.cursor(.rotate(angle: PSCursorLogic.handleAngle(from: v, to: c.viewPoint ?? v)))
        }
        return PSCursors.cursor(.crosshair, badge: .plus)
    }
}

/// The mesh, the pins (Photoshop's yellow dots, a black centre when selected) and the rotation ring.
struct PuppetOverlayView: View {
    struct Pin { var at: CGPoint; var selected: Bool; var fixed: Bool }
    var edges: [(CGPoint, CGPoint)]
    var pins: [Pin]
    var ring: (CGPoint, Double, Double)?

    var body: some View {
        Canvas { ctx, _ in
            if !edges.isEmpty {
                var p = Path()
                for (a, b) in edges { p.move(to: a); p.addLine(to: b) }
                ctx.stroke(p, with: .color(.black.opacity(0.35)), lineWidth: 1.5)
                ctx.stroke(p, with: .color(.white.opacity(0.7)), lineWidth: 0.6)
            }
            for pin in pins {
                let r = CGRect(x: pin.at.x - 5, y: pin.at.y - 5, width: 10, height: 10)
                ctx.fill(Path(ellipseIn: r), with: .color(Color(red: 1, green: 0.85, blue: 0.1)))
                ctx.stroke(Path(ellipseIn: r), with: .color(.black.opacity(0.8)), lineWidth: 1)
                if pin.selected { ctx.fill(Path(ellipseIn: r.insetBy(dx: 2.5, dy: 2.5)), with: .color(.black)) }
            }
            if let (c, angle, radius) = ring {
                let rr = CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius)
                ctx.stroke(Path(ellipseIn: rr), with: .color(.black.opacity(0.4)), lineWidth: 2)
                ctx.stroke(Path(ellipseIn: rr), with: .color(.white), lineWidth: 1)
                let a = angle * .pi / 180
                var l = Path(); l.move(to: c); l.addLine(to: CGPoint(x: c.x + radius * cos(a), y: c.y + radius * sin(a)))
                ctx.stroke(l, with: .color(.white), lineWidth: 1)
                let t = ctx.resolve(Text(String(format: "%.0f°", angle)).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.white))
                let m = t.measure(in: CGSize(width: 100, height: 20))
                let bg = CGRect(x: c.x + radius + 6, y: c.y - m.height / 2 - 2, width: m.width + 10, height: m.height + 4)
                ctx.fill(Path(roundedRect: bg, cornerRadius: 3), with: .color(.black.opacity(0.75)))
                ctx.draw(t, at: CGPoint(x: bg.midX, y: bg.midY))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - The options bar

struct PuppetWarpOptionsView: View {
    @Bindable var doc: DocumentModel

    var body: some View {
        if let s = PuppetWarpWorkspace.session(doc) {
            let selectedPins = s.warp.pins.filter { s.selected.contains($0.id) }
            let fixed = selectedPins.first?.angle
            HStack(spacing: 10) {
                Text("Mode:").foregroundStyle(.secondary)
                Picker("", selection: Binding(get: { s.warp.mode }, set: { m in PuppetWarpWorkspace.change(doc) { $0.warp.mode = m } })) {
                    ForEach(PuppetMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().fixedSize()
                Text("Density:").foregroundStyle(.secondary)
                Picker("", selection: Binding(get: { s.warp.density }, set: { v in PuppetWarpWorkspace.change(doc) { $0.warp.density = v } })) {
                    ForEach(PuppetDensity.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().fixedSize()
                PSNumberField(title: "Expansion", value: Binding(get: { s.warp.expansion }, set: { v in PuppetWarpWorkspace.change(doc) { $0.warp.expansion = min(max(v, -100), 500) } }),
                              range: -100...500, unit: "px", help: "How far the mesh reaches past the content's outline (negative pulls it in)")
                Toggle("Show Mesh", isOn: Binding(get: { s.showMesh }, set: { s.showMesh = $0 })).toggleStyle(.checkbox)
                Divider().frame(height: 16)
                Text("Pin Depth:").foregroundStyle(.secondary)
                Button { PuppetWarpWorkspace.pinDepth(doc, forward: true) } label: { Image(systemName: "square.2.layers.3d.top.filled") }
                    .help("Set pin forward").disabled(selectedPins.isEmpty)
                Button { PuppetWarpWorkspace.pinDepth(doc, forward: false) } label: { Image(systemName: "square.2.layers.3d.bottom.filled") }
                    .help("Set pin backward").disabled(selectedPins.isEmpty)
                Text("Rotate:").foregroundStyle(.secondary)
                Picker("", selection: Binding(get: { fixed == nil ? "auto" : "fixed" }, set: { v in
                    let a = selectedPins.first.map { s.warp.autoAngle(of: $0.id) } ?? 0
                    PuppetWarpWorkspace.setRotate(doc, fixed: v == "auto" ? nil : (fixed ?? a.rounded()))
                })) {
                    Text("Auto").tag("auto")
                    Text("Fixed").tag("fixed")
                }
                .labelsHidden().fixedSize().disabled(selectedPins.isEmpty)
                PSNumberField(title: "", value: Binding(get: { fixed ?? selectedPins.first.map { s.warp.autoAngle(of: $0.id).rounded() } ?? 0 },
                                                       set: { PuppetWarpWorkspace.setRotate(doc, fixed: $0) }),
                              range: -180...180, unit: "°", help: "The selected pin's angle (typing one makes it Fixed)")
                    .disabled(selectedPins.isEmpty)
                Divider().frame(height: 16)
                Button { PuppetWarpWorkspace.removeAllPins(doc) } label: { Image(systemName: "arrow.counterclockwise") }
                    .help("Remove all pins").disabled(s.warp.pins.isEmpty)
                Button { PuppetWarpWorkspace.cancel(doc) } label: { Image(systemName: "nosign") }.help("Cancel Puppet Warp (Esc)")
                Button { PuppetWarpWorkspace.commit(doc) } label: { Image(systemName: "checkmark") }.help("Commit Puppet Warp (Return)")
            }
            .controlSize(.small)
        }
    }
}
