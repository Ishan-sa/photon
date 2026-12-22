import AppKit
import PhotonCore
import SwiftUI

// Filter ▸ Blur Gallery ▸ Field Blur…, Iris Blur… and Tilt-Shift…, on the canvas as in Photoshop:
// a click adds a pin of the kind chosen in the options bar, dragging a pin moves it, dragging the
// ring round it sets its Blur, Delete removes it, H held hides the pins. An iris has its ellipse
// (drag the line to size it, a dot on it to stretch and turn it, the square to change its
// roundness, the inner dots for where it stops being sharp); a tilt-shift has solid lines (sharp
// up to them) and dashed ones (full blur from them), and the dot on a solid line turns it.
// Return commits, Esc cancels. It is one smart filter: double-click its row for the pins again.
// The blur is PhotonCore's (BlurGallery.swift).

@MainActor @Observable final class BlurGallerySession {
    enum Kind: String, CaseIterable { case field, iris, tilt
        var label: String { switch self { case .field: "Field Blur"; case .iris: "Iris Blur"; case .tilt: "Tilt-Shift" } }
    }
    enum Part: Equatable { case pin, ring, irisLine, irisDot(Int), irisSquare, irisInner, tiltSharp, tiltFade, tiltTurn }

    let layerID: UUID
    let filterIndex: Int
    let isNew: Bool
    /// The layer's frame on the canvas, px.
    let rect: CGRect
    let before: PhotonDocument
    var filter: SmartFilter
    var kind: Kind
    var selected: UUID?
    var hidden = false
    @ObservationIgnored var drag: (part: Part, from: CGPoint, start: BlurGallery, last: Double, turned: Double)?

    init(layerID: UUID, filterIndex: Int, isNew: Bool, rect: CGRect, before: PhotonDocument, filter: SmartFilter, kind: Kind) {
        self.layerID = layerID; self.filterIndex = filterIndex; self.isNew = isNew; self.rect = rect; self.before = before
        self.filter = filter; self.kind = kind
        selected = gallery.fields.first?.id ?? gallery.irises.first?.id ?? gallery.tilts.first?.id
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

    static let ring: Double = 22
    static let square = Double.pi / 4

    /// What is under a canvas point; `px` is canvas px per view point.
    func hit(_ p: CGPoint, px: Double) -> (UUID?, Part)? {
        func near(_ q: CGPoint, _ r: Double) -> Bool { hypot(q.x - p.x, q.y - p.y) <= r * px }
        for pin in pins.reversed() where near(pin.at, 8) { return (pin.id, .pin) }
        if let s = pins.first(where: { $0.id == selected }), abs(hypot(s.at.x - p.x, s.at.y - p.y) / px - Self.ring) <= 6 { return (s.id, .ring) }
        if let i = iris {
            for k in 0..<4 where near(irisPoint(i, Double(k) * .pi / 2), 7) { return (i.id, .irisDot(k)) }
            if near(irisPoint(i, Self.square), 7) { return (i.id, .irisSquare) }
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
        let blur = pins.first { $0.id == selected }?.blur ?? 15
        switch k {
        case .field: let n = BlurGallery.FieldPin(x: x, y: y, blur: blur); gallery.fields.append(n); selected = n.id
        case .iris: let n = BlurGallery.IrisPin(x: x, y: y, blur: blur); gallery.irises.append(n); selected = n.id
        case .tilt: let n = BlurGallery.TiltPin(x: x, y: y, blur: blur); gallery.tilts.append(n); selected = n.id
        }
    }

    func removeSelected() {
        guard let s = selected else { return }
        gallery.fields.removeAll { $0.id == s }; gallery.irises.removeAll { $0.id == s }; gallery.tilts.removeAll { $0.id == s }
        selected = pins.last?.id
    }

    /// The selected pin's Blur.
    var blur: Double {
        get { pins.first { $0.id == selected }?.blur ?? 0 }
        set {
            let b = (min(max(newValue, 0), BlurGallery.maxBlur) * 10).rounded() / 10
            var g = gallery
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
            gallery = g; return
        }
        if d.part == .ring {
            // once round is 100 px, and it keeps counting past a full turn
            guard let c = pins.first(where: { $0.id == id })?.at else { return }
            let a = atan2(p.y - c.y, p.x - c.x)
            var step = a - d.last
            if step > .pi { step -= 2 * .pi }; if step < -.pi { step += 2 * .pi }
            d.last = a; d.turned += step; drag = d
            let was = (d.start.fields.map { ($0.id, $0.blur) } + d.start.irises.map { ($0.id, $0.blur) } + d.start.tilts.map { ($0.id, $0.blur) }).first { $0.0 == id }?.1 ?? 0
            blur = (was + d.turned / (2 * .pi) * 100).rounded()
            return
        }
        func snapped(_ a: Double) -> Double {
            var x = shift ? (a / 15).rounded() * 15 : (a * 10).rounded() / 10
            x = x.truncatingRemainder(dividingBy: 360); if x > 180 { x -= 360 }; if x <= -180 { x += 360 }
            return x
        }
        if let i = g.irises.firstIndex(where: { $0.id == id }) {
            var s = g.irises[i]
            let c = canvas(s.x, s.y), from = local(d.from, s.angle, about: c), now = local(p, s.angle, about: c)
            switch d.part {
            case .irisLine:
                let k = max(hypot(now.u, now.v) / max(hypot(from.u, from.v), 1e-6), 0.01)
                s.rx = min(max(s.rx * k, 0.005), 5); s.ry = min(max(s.ry * k, 0.005), 5)
            case .irisDot(let k):
                // the dot follows the pointer: how far out is that half-axis, which way is the angle
                let r = min(max(hypot(p.x - c.x, p.y - c.y) / rect.width, 0.005), 5)
                if k % 2 == 0 { s.rx = r } else { s.ry = r }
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
            g.irises[i] = s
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
        return doc.canAddSmartFilter && !isActive(doc) && SmartFilterDialog.current == nil
    }

    static func begin(_ kind: BlurGallerySession.Kind, _ doc: DocumentModel?) {
        guard let doc else { return }
        if doc.transformState.isActive { doc.commitTransform() }
        guard canOpen(doc), let l = doc.activeLayer else { NSSound.beep(); return }
        var f = SmartFilter(.blurGallery)
        f.blurGallery = .starting(kind.rawValue)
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
                                filter: l.filters[i], kind: !g.fields.isEmpty || g.summary == "no pins" ? .field : !g.irises.isEmpty ? .iris : .tilt), doc)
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
        if s.isNew && s.gallery.isIdentity { cancel(doc); return }                     // nothing blurs: no filter
        BlurGalleryRegistry.shared.sessions[doc.id] = nil
        doc.endGesture(label: s.isNew ? "Blur Gallery" : "Edit Blur Gallery")
        SmartFilterUI.shared.last = s.filter
    }

    static func cancel(_ doc: DocumentModel) {
        guard let s = session(doc) else { return }
        BlurGalleryRegistry.shared.sessions[doc.id] = nil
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
        var part = BlurGallerySession.Part.pin
        if let (id, p) = s.hit(e.point, px: px(doc)) { s.selected = id; part = p }
        else { BlurGalleryWorkspace.change(doc) { $0.add($0.kind, at: e.point) } }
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
        var o = BlurGalleryOverlay(pins: s.pins.map { ($0.at, $0.blur, $0.id == s.selected) }.map { (m.toView($0), $1, $2) })
        if let i = s.iris {
            o.outline = (0...120).map { m.toView(s.irisPoint(i, Double($0) * .pi / 60)) }
            o.dots = (0..<4).map { m.toView(s.irisPoint(i, Double($0) * .pi / 2)) }
            o.inner = (0..<4).map { m.toView(s.irisPoint(i, Double($0) * .pi / 2 + .pi / 4, i.inner)) }
            o.square = m.toView(s.irisPoint(i, BlurGallerySession.square))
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
    var pins: [(CGPoint, Double, Bool)]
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
            for (c, blur, selected) in pins {
                if selected {
                    let r = BlurGallerySession.ring
                    ctx.stroke(Path(ellipseIn: box(c, r)), with: .color(.black.opacity(0.55)), lineWidth: 7)
                    ctx.stroke(Path(ellipseIn: box(c, r)), with: .color(.white.opacity(0.35)), lineWidth: 4.5)
                    // how much of the ring is lit: the first 100 px once round
                    var arc = Path()
                    arc.addArc(center: c, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * min(blur / 100, 1)), clockwise: false)
                    ctx.stroke(arc, with: .color(.white), lineWidth: 4.5)
                    let t = ctx.resolve(Text("Blur: \(Int(blur.rounded()))").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.white))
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
                Picker("", selection: Binding(get: { s.kind }, set: { s.kind = $0 })) {
                    ForEach(BlurGallerySession.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().fixedSize().help("The kind of pin a click on the picture adds")
                Text("Blur:").foregroundStyle(.secondary)
                Slider(value: Binding(get: { (s.blur / BlurGallery.maxBlur).squareRoot() }, set: { v in BlurGalleryWorkspace.change(doc) { $0.blur = (v * v * BlurGallery.maxBlur).rounded() } }), in: 0...1)
                    .frame(width: 110).disabled(s.selected == nil)
                PSNumberField(title: "", value: Binding(get: { s.blur }, set: { v in BlurGalleryWorkspace.change(doc) { $0.blur = v } }),
                              range: 0...BlurGallery.maxBlur, unit: "px", help: "The selected pin's blur").disabled(s.selected == nil)
                Divider().frame(height: 16)
                PSNumberField(title: "Light Bokeh", value: value("bokeh"), range: 0...100, unit: "%", help: "How much blurred highlights stand out")
                PSNumberField(title: "Bokeh Color", value: value("bokehcolor"), range: 0...100, unit: "%", help: "How colourful they are")
                PSNumberField(title: "Light Range", value: value("lightlow"), range: 0...255, unit: "", help: "The darkest tone that counts as a highlight")
                Text("–").foregroundStyle(.secondary)
                PSNumberField(title: "", value: value("lighthigh"), range: 0...255, unit: "", help: "The brightest tone that counts as a highlight")
                Divider().frame(height: 16)
                Button { BlurGalleryWorkspace.change(doc) { $0.gallery = BlurGallery(); $0.selected = nil } } label: { Image(systemName: "arrow.counterclockwise") }
                    .help("Remove all pins").disabled(s.pins.isEmpty)
                Button { BlurGalleryWorkspace.cancel(doc) } label: { Image(systemName: "nosign") }.help("Cancel (Esc)")
                Button { BlurGalleryWorkspace.commit(doc) } label: { Image(systemName: "checkmark") }.help("OK (Return)")
            }
            .controlSize(.small)
        }
    }
}

/// Filter ▸ Blur Gallery.
struct BlurGalleryMenu: View {
    let doc: DocumentModel?

    var body: some View {
        Menu("Blur Gallery") {
            Button("Field Blur…") { BlurGalleryWorkspace.begin(.field, doc) }
            Button("Iris Blur…") { BlurGalleryWorkspace.begin(.iris, doc) }
            Button("Tilt-Shift…") { BlurGalleryWorkspace.begin(.tilt, doc) }
        }
        .disabled(!BlurGalleryWorkspace.canOpen(doc))
    }
}
