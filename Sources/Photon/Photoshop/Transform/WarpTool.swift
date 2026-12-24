import AppKit
import PhotonCore
import SwiftUI

// Owner: warp agent. Free Transform ▸ Warp (Edit ▸ Transform ▸ Warp, or the Warp button in the
// Free Transform options bar) and Type ▸ Warp Text….
//
// Warp edits one layer. Custom shows Photoshop's default grid: 4 corners with their 8 handles and
// the 4 inner points; drag any of them, or the surface itself, to bend. A preset (Arc, Flag…) shows
// one square handle that changes Bend; dragging the grid turns it into Custom. Return commits, Esc
// cancels (Free Transform's keys). The warp is stored on the layer (see PhotonCore/Warp.swift).

/// The warped layer's frame during Warp: maps between normalised content (0…1) and the canvas,
/// through the layer's current placement (the box), without the warp.
@MainActor struct WarpFrame {
    let id: UUID
    let placement: LayerTransform
    let size: CGSize

    init?(_ doc: DocumentModel, _ s: FreeTransformSession) {
        guard s.layerIDs.count == 1, let l = doc.document.layer(s.layerIDs[0]), let t = l.content.transform else { return nil }
        id = l.id
        placement = t
        size = s.contentSizes[l.id] ?? DocumentRenderer.contentSize(of: l, in: doc.document)
        guard size.width > 0, size.height > 0 else { return nil }
    }

    func canvas(_ n: CGPoint) -> CGPoint {
        placement.toCanvas(CGPoint(x: n.x * size.width, y: n.y * size.height), content: size, warp: false)
    }

    func normalised(_ p: CGPoint) -> CGPoint? {
        placement.toContent(p, content: size, warp: false).map { CGPoint(x: $0.x / size.width, y: $0.y / size.height) }
    }

    /// A canvas drag from `a` to `b` in normalised content units.
    func delta(_ a: CGPoint, _ b: CGPoint) -> CGPoint? {
        guard let p = normalised(a), let q = normalised(b) else { return nil }
        return CGPoint(x: q.x - p.x, y: q.y - p.y)
    }
}

enum WarpGesture {
    /// Where a preset's bend handle sits (normalised): the middle of the edge it bends.
    static func bendHandle(_ W: WarpPatch, vertical: Bool) -> CGPoint {
        vertical ? W.point(0, 0.5) : W.point(0.5, 0)
    }

    @MainActor static func down(_ e: CanvasEvent, doc: DocumentModel, session s: inout FreeTransformSession, radius r: Double) {
        guard let f = WarpFrame(doc, s) else { return }
        let w = s.warp ?? LayerWarp(style: .custom)
        let M = w.mesh(content: f.size)
        func near(_ n: CGPoint) -> Bool { let c = f.canvas(n); return hypot(Double(c.x - e.point.x), Double(c.y - e.point.y)) <= r }
        // Split Warp (track 3, SplitWarp.swift): an armed split button, or ⌥-click, splits where clicked
        if let kind = s.warpSplit ?? (e.modifiers.contains(.option) ? SplitWarp.optionClickKind(M, at: e.point, frame: f, radius: r) : nil) {
            if SplitWarp.split(kind, at: e.point, session: &s, frame: f) { s.warpSplit = nil }
            return
        }
        if w.style != .custom {
            if near(bendHandle(w.patch(content: f.size), vertical: w.vertical)) { s.drag = .warpBend(from: e.point, start: w); return }
        } else if let k = M.pickOrder.first(where: { near(M.p[$0]) }) {
            s.drag = .warpPoint(k, from: e.point, start: M)
            return
        }
        // the surface: bend it where it was grabbed (a preset becomes Custom)
        if let n = f.normalised(e.point), let uv = M.inverse(n),
           uv.x >= -0.02, uv.y >= -0.02, uv.x <= 1.02, uv.y <= 1.02 {
            s.drag = .warpSurface(u: Double(min(max(uv.x, 0), 1)), v: Double(min(max(uv.y, 0), 1)), from: e.point, start: M)
            if w.style != .custom { s.warp = LayerWarp(custom: M) }
        }
    }

    /// Returns false when the drag isn't a warp drag.
    @MainActor static func drag(_ e: CanvasEvent, doc: DocumentModel, session s: inout FreeTransformSession) -> Bool {
        guard let drag = s.drag, let f = WarpFrame(doc, s) else { return false }
        switch drag {
        case .warpPoint(let k, let from, let start):
            guard let d = f.delta(from, e.point) else { return true }
            s.warp = LayerWarp(custom: start.moving(point: k, by: d))
        case .warpSurface(let u, let v, let from, let start):
            guard let d = f.delta(from, e.point) else { return true }
            s.warp = LayerWarp(custom: start.bending(at: u, v, by: d))
        case .warpBend(let from, let start):
            guard let d = f.delta(from, e.point) else { return true }
            var w = start
            // up (left when vertical) bends more: dragging by the content's length is 200 %
            w.bend = start.vertical ? start.bend - Double(d.x) * Double(f.size.width) / Double(f.size.height) * 200
                                    : start.bend - Double(d.y) * Double(f.size.height) / Double(f.size.width) * 200
            w.bend = (min(max(w.bend, -100), 100) * 10).rounded() / 10
            s.warp = w
        default:
            return false
        }
        return true
    }

    /// The warp grid over the canvas: each patch's outline and thirds (a split warp shows its
    /// split lines stronger), the anchors with their handles' arms, the points.
    @MainActor static func overlay(doc: DocumentModel, session s: FreeTransformSession, mapping: CanvasMapping) -> AnyView? {
        guard let f = WarpFrame(doc, s) else { return nil }
        let w = s.warp ?? LayerWarp(style: .custom)
        let M = w.mesh(content: f.size)
        func v(_ n: CGPoint) -> CGPoint { mapping.toView(f.canvas(n)) }
        let steps = 32
        var lines: [[CGPoint]] = [], strong: [Bool] = []
        func params(_ b: [Double]) -> [(Double, Bool)] {
            var out: [(Double, Bool)] = []
            for k in 0..<(b.count - 1) {
                let a = b[k], d = b[k + 1] - b[k]
                out += [(a, true), (a + d / 3, false), (a + 2 * d / 3, false)]
            }
            return out + [(1, true)]
        }
        for (t, edge) in params(M.us) { lines.append((0...steps).map { v(M.point(t, Double($0) / Double(steps))) }); strong.append(edge) }
        for (t, edge) in params(M.vs) { lines.append((0...steps).map { v(M.point(Double($0) / Double(steps), t)) }); strong.append(edge) }
        var label: String?
        var points: [WarpOverlayView.Point] = []
        var arms: [(CGPoint, CGPoint)] = []
        if w.style == .custom {
            for k in M.p.indices where M.role(k) == .anchor {
                for h in M.handles(ofAnchor: k) { arms.append((v(M.p[k]), v(M.p[h]))) }
            }
            points = M.p.indices.map { k in
                WarpOverlayView.Point(at: v(M.p[k]), role: M.role(k) == .anchor ? .corner : M.role(k) == .handle ? .handle : .inner)
            }
        } else {
            points = [WarpOverlayView.Point(at: v(bendHandle(w.patch(content: f.size), vertical: w.vertical)), role: .corner)]
            if case .warpBend = s.drag { label = String(format: "Bend: %.0f%%", w.bend) }
        }
        return AnyView(WarpOverlayView(lines: lines, arms: arms, points: points, label: label, strong: strong,
                                       splitHint: s.warpSplit.map { "Click to \($0.title.lowercased())" }))
    }
}

/// Photoshop's warp grid: the bent outline and its thirds, the corner handles' arms, the points.
struct WarpOverlayView: View {
    struct Point { var at: CGPoint; var role: WarpPatch.Role }
    /// Polylines in view points: u = 0, ⅓, ⅔, 1 and v = 0, ⅓, ⅔, 1 (interleaved).
    var lines: [[CGPoint]]
    var arms: [(CGPoint, CGPoint)]
    var points: [Point]
    var label: String?
    /// Per line: a patch edge (drawn in the tint) rather than a third (nil: the outline only).
    var strong: [Bool]? = nil
    /// The armed split button's hint, shown at the top.
    var splitHint: String? = nil
    var tint = Color(red: 0.17, green: 0.55, blue: 0.95)

    var body: some View {
        Canvas { ctx, size in
            if let splitHint {
                let t = ctx.resolve(Text(splitHint).font(.system(size: 11, weight: .medium)).foregroundStyle(.white))
                let m = t.measure(in: CGSize(width: 400, height: 30))
                let bg = CGRect(x: size.width / 2 - m.width / 2 - 8, y: 8, width: m.width + 16, height: m.height + 6)
                ctx.fill(Path(roundedRect: bg, cornerRadius: 4), with: .color(.black.opacity(0.7)))
                ctx.draw(t, at: CGPoint(x: bg.midX, y: bg.midY))
            }
            for (i, l) in lines.enumerated() where l.count > 1 {
                var p = Path(); p.addLines(l)
                let edge = strong.map { i < $0.count && $0[i] } ?? (i < 2 || i >= lines.count - 2)
                ctx.stroke(p, with: .color(.black.opacity(0.35)), lineWidth: edge ? 2 : 1.5)
                ctx.stroke(p, with: .color(edge ? tint : .white.opacity(0.75)), lineWidth: edge ? 1 : 0.6)
            }
            for (a, b) in arms {
                var p = Path(); p.move(to: a); p.addLine(to: b)
                ctx.stroke(p, with: .color(.black.opacity(0.35)), lineWidth: 2)
                ctx.stroke(p, with: .color(tint), lineWidth: 1)
            }
            for pt in points {
                let c = pt.at
                switch pt.role {
                case .corner:
                    let r = CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)
                    ctx.fill(Path(r), with: .color(.white))
                    ctx.stroke(Path(r), with: .color(tint), lineWidth: 1)
                case .handle:
                    let r = CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)
                    ctx.fill(Path(ellipseIn: r), with: .color(.white))
                    ctx.stroke(Path(ellipseIn: r), with: .color(tint), lineWidth: 1)
                case .inner:
                    var d = Path()
                    d.move(to: CGPoint(x: c.x, y: c.y - 4)); d.addLine(to: CGPoint(x: c.x + 4, y: c.y))
                    d.addLine(to: CGPoint(x: c.x, y: c.y + 4)); d.addLine(to: CGPoint(x: c.x - 4, y: c.y)); d.closeSubpath()
                    ctx.fill(d, with: .color(.white))
                    ctx.stroke(d, with: .color(tint), lineWidth: 1)
                }
            }
            if let label, let first = points.first {
                let text = Text(label).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.white)
                let resolved = ctx.resolve(text)
                let s = resolved.measure(in: CGSize(width: 300, height: 30))
                let bg = CGRect(x: first.at.x - s.width / 2 - 6, y: max(2, first.at.y - s.height - 16), width: s.width + 12, height: s.height + 4)
                ctx.fill(Path(roundedRect: bg, cornerRadius: 4), with: .color(.black.opacity(0.75)))
                ctx.draw(resolved, at: CGPoint(x: bg.midX, y: bg.midY))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - The document side

extension DocumentModel {
    /// True when Warp can start: exactly one placed layer to transform.
    var canWarp: Bool {
        if let s = transformState.session { return s.layerIDs.count == 1 }
        return document.movableLayers(for: selectedLayerIDs).count == 1
    }

    /// Edit ▸ Transform ▸ Warp (or the options bar's Warp button): Free Transform in Warp mode,
    /// starting from the layer's own warp.
    func beginWarp() {
        if !transformState.isActive {
            guard document.movableLayers(for: selectedLayerIDs).count == 1 else { NSSound.beep(); return }
            beginFreeTransform(mode: .warp)
        }
        guard var s = transformState.session else { return }
        guard s.layerIDs.count == 1, let found = document.layer(s.layerIDs[0]) else {
            NSSound.beep()
            if s.mode == .warp { s.mode = .free; transformState.session = s }
            return
        }
        let l = trimForWarp(found, &s)
        // the warp's grid is over the whole layer: so is the box from here on
        if let t = s.startTransforms[l.id], let H = s.homography {
            let size = s.contentSizes[l.id] ?? DocumentRenderer.contentSize(of: l, in: document)
            let start = TransformBox(layer: t, content: size), now = TransformBox(layer: t.applying(s.map), content: size)
            if start != s.startBox {
                let to = t.corners(content: size).compactMap { H.map($0) }
                if to.count == 4 {
                    s.startLocal = t.corners(content: size).map(start.local)
                    s.startBox = start; s.box = now; s.local = to.map(now.local); s.reference = .zero
                }
            }
        }
        s.mode = .warp
        if s.warp == nil { s.warp = l.content.effectiveWarp ?? LayerWarp(style: .custom) }
        transformState.session = s
    }

    /// Photoshop's grid is round a pixel layer's pixels: the layer is cut down to them, where it was
    /// when the transform began, so the box already drawn stays as it is.
    private func trimForWarp(_ l: DocLayer, _ s: inout FreeTransformSession) -> DocLayer {
        guard !s.trimmed, s.warp == nil, let start = s.startTransforms[l.id] else { return l }
        var was = l
        was.content.transform = start
        guard let cut = try? renderer.trimmed(was, in: document), let t = cut.content.transform else { return l }
        let size = DocumentRenderer.contentSize(of: cut, in: document)
        s.trimmed = true
        s.startTransforms[l.id] = t
        s.contentSizes[l.id] = size
        var now = cut
        if let H = s.homography { now.content.transform = t.applying(H, content: size) }
        live { d in d.update(l.id) { $0 = now } }
        return now
    }

    /// Writes the session's warp to its layer (live, inside the Free Transform gesture).
    func applySessionWarp() {
        guard let s = transformState.session, let w = s.warp, s.layerIDs.count == 1 else { return }
        let id = s.layerIDs[0]
        live { d in d.update(id) { $0.content.setWarp(w) } }
    }
}

/// The options bar in Warp mode: the style, orientation, Bend and distortions; the Warp button
/// returns to Free Transform.
struct WarpOptionsView: View {
    @Bindable var doc: DocumentModel

    var body: some View {
        if let s = doc.transformState.session {
            let w = s.warp ?? LayerWarp(style: .custom)
            let preset = w.style != .custom
            HStack(spacing: 10) {
                SplitWarpControls(doc: doc)                                                  // track 3: Split Warp
                Divider().frame(height: 16)
                Text("Warp:").foregroundStyle(.secondary)
                Picker("", selection: Binding(get: { w.isIdentity && w.style == .custom ? "none" : w.style.rawValue }, set: { choose($0) })) {
                    Text("Custom").tag(WarpStyle.custom.rawValue)
                    Text("None").tag("none")
                    Divider()
                    ForEach(WarpStyle.presets, id: \.self) { st in Text(st.label).tag(st.rawValue) }
                }
                .labelsHidden()
                .frame(width: 120)
                HStack(spacing: 2) {
                    Toggle(isOn: Binding(get: { !w.vertical }, set: { if $0 { edit { $0.vertical = false } } })) {
                        Image(systemName: "arrow.left.and.right")
                    }
                    .help("Horizontal")
                    Toggle(isOn: Binding(get: { w.vertical }, set: { if $0 { edit { $0.vertical = true } } })) {
                        Image(systemName: "arrow.up.and.down")
                    }
                    .help("Vertical")
                }
                .toggleStyle(.button)
                .disabled(!preset)
                field("Bend:", w.bend) { v in edit { $0.bend = min(max(v, -100), 100) } }.disabled(!preset)
                field("H:", w.horizontalDistortion, help: "Horizontal distortion") { v in edit { $0.horizontalDistortion = min(max(v, -100), 100) } }
                    .disabled(!preset)
                field("V:", w.verticalDistortion, help: "Vertical distortion") { v in edit { $0.verticalDistortion = min(max(v, -100), 100) } }
                    .disabled(!preset)
                Divider().frame(height: 16)
                Toggle(isOn: Binding(get: { true }, set: { if !$0 { doc.beginFreeTransform(mode: .free) } })) {
                    Image(systemName: "square.grid.3x3")
                }
                .toggleStyle(.button)
                .help("Switch between Free Transform and Warp modes")
                Spacer().frame(width: 8)
                Button { doc.cancelTransform() } label: { Image(systemName: "nosign") }.help("Cancel transform (Esc)")
                Button { doc.commitTransform() } label: { Image(systemName: "checkmark") }.help("Commit transform (Return)")
            }
            .controlSize(.small)
        }
    }

    private func choose(_ tag: String) {
        guard var s = doc.transformState.session, let f = WarpFrame(doc, s) else { return }
        let w = s.warp ?? LayerWarp(style: .custom)
        switch tag {
        case "none":
            s.warp = LayerWarp(style: .custom)
        case WarpStyle.custom.rawValue:
            s.warp = LayerWarp(custom: w.mesh(content: f.size))   // the preset's shape becomes editable (a split warp keeps its grid)
        default:
            guard let st = WarpStyle(rawValue: tag) else { return }
            s.warp = w.style == .custom ? LayerWarp(style: st) : LayerWarp(style: st, bend: w.bend, horizontalDistortion: w.horizontalDistortion,
                                                                             verticalDistortion: w.verticalDistortion, vertical: w.vertical)
        }
        doc.transformState.session = s
        doc.applyTransformBox()
    }

    private func edit(_ f: (inout LayerWarp) -> Void) {
        guard var s = doc.transformState.session, var w = s.warp, w.style != .custom else { return }
        f(&w)
        s.warp = w
        doc.transformState.session = s
        doc.applyTransformBox()
    }

    private func field(_ label: String, _ value: Double, help: String? = nil, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.secondary)
            TextField("", value: Binding(get: { (value * 10).rounded() / 10 }, set: set), format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 50)
            Text("%").foregroundStyle(.secondary)
        }
        .help(help ?? "")
    }
}

// MARK: - Type ▸ Warp Text…

/// Photoshop's Warp Text dialog: a style (or None), Horizontal / Vertical, Bend and the two
/// distortions. Changes show live; OK makes one History step; the text stays editable.
@MainActor enum WarpTextPanel {
    static var panel: NSPanel?
    static var model: WarpTextModel?

    static func canOpen(_ doc: DocumentModel?) -> Bool {
        if case .text? = doc?.activeLayer?.content { return true }
        return false
    }

    static func present(_ doc: DocumentModel) {
        guard panel == nil, let l = doc.activeLayer, case .text(let t) = l.content else { NSSound.beep(); return }
        if doc.transformState.isActive { doc.commitTransform() }
        let id = l.id
        let start = t.warp
        doc.beginGesture(label: "Warp Text")
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 230), styleMask: [.titled], backing: .buffered, defer: false)
        p.title = "Warp Text"
        func close(_ ok: Bool) {
            if !ok { doc.live { d in d.update(id) { $0.content.setWarp(start) } } }
            doc.endGesture(label: "Warp Text")
            if let parent = p.sheetParent { parent.endSheet(p) } else { p.orderOut(nil) }
            panel = nil
            Self.model = nil
        }
        let model = WarpTextModel(warp: start ?? LayerWarp(style: .arc, bend: 50)) { w in
            doc.live { d in d.update(id) { $0.content.setWarp(w) } }
        }
        model.none = start == nil
        Self.model = model
        p.contentView = NSHostingView(rootView: WarpTextView(model: model, done: close).environment(\.colorScheme, .dark))
        panel = p
        if let w = NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) {
            w.beginSheet(p)
        } else {
            p.center(); p.makeKeyAndOrderFront(nil)
        }
    }
}

@MainActor @Observable final class WarpTextModel {
    var warp: LayerWarp { didSet { push() } }
    var none = false { didSet { push() } }
    let apply: (LayerWarp?) -> Void

    init(warp: LayerWarp, apply: @escaping (LayerWarp?) -> Void) {
        self.warp = warp; self.apply = apply
    }

    private func push() { apply(none ? nil : warp) }
}

struct WarpTextView: View {
    @Bindable var model: WarpTextModel
    let done: (Bool) -> Void
    /// Style and settings as the dialog opened (⌥ Reset).
    @State private var opening: (warp: LayerWarp, none: Bool)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Style:").frame(width: 130, alignment: .trailing)
                Picker("", selection: Binding(get: { model.none ? "none" : model.warp.style.rawValue }, set: { tag in
                    if tag == "none" { model.none = true; return }
                    if let st = WarpStyle(rawValue: tag) {
                        var w = model.warp
                        if w.style == .custom { w = LayerWarp(style: st) } else { w.style = st; w.points = nil; w.columns = nil; w.rows = nil }
                        model.warp = w
                        model.none = false
                    }
                })) {
                    Text("None").tag("none")
                    Divider()
                    ForEach(WarpStyle.presets, id: \.self) { st in Text(st.label).tag(st.rawValue) }
                    if model.warp.style == .custom && !model.none { Text("Custom").tag(WarpStyle.custom.rawValue) }
                }
                .labelsHidden()
                .frame(width: 150)
            }
            HStack {
                Spacer().frame(width: 138)
                Picker("", selection: Binding(get: { model.warp.vertical }, set: { model.warp.vertical = $0 })) {
                    Text("Horizontal").tag(false)
                    Text("Vertical").tag(true)
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
            }
            .disabled(model.none || model.warp.style == .custom)
            Group {
                slider("Bend:", \.bend)
                slider("Horizontal Distortion:", \.horizontalDistortion)
                slider("Vertical Distortion:", \.verticalDistortion)
            }
            .disabled(model.none || model.warp.style == .custom)
            HStack {
                Spacer()
                PSCancelButton(cancel: { done(false) }, reset: {
                    guard let o = opening else { return }
                    model.warp = o.warp; model.none = o.none
                })
                Button("OK") { done(true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 400)
        .onAppear { if opening == nil { opening = (model.warp, model.none) } }
    }

    private func slider(_ label: String, _ key: WritableKeyPath<LayerWarp, Double>) -> some View {
        HStack {
            Text(label).frame(width: 130, alignment: .trailing)
            Slider(value: Binding(get: { model.warp[keyPath: key] }, set: { model.warp[keyPath: key] = ($0).rounded() }), in: -100...100)
            TextField("", value: Binding(get: { model.warp[keyPath: key] }, set: { model.warp[keyPath: key] = min(max($0, -100), 100) }),
                      format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 44)
            Text("%").foregroundStyle(.secondary)
        }
    }
}

// MARK: - Harness

extension PSHarness {
    /// --ps-warp style[,bend[,h[,v[,vertical]]]] | custom,x0,y0,…,x15,y15 (normalised) | none: Warp on the
    /// active layer, committed unless --ps-tx-keep (then the grid stays up for --snapshot).
    /// --ps-warp-drag x1,y1,x2,y2 (canvas px) drags in Warp mode · --ps-warp-key return|esc
    /// --ps-warp-text style,bend[,h,v,vertical]
    /// --ps-warp-text-panel: opens Type ▸ Warp Text… and writes <snapshot>.warptext.png.
    static func warp(_ a: [String], session: DocumentSession) async {
        guard let doc = session.active else { return }
        if let v = value(a, "--ps-warp") {
            doc.beginWarp()
            if var s = doc.transformState.session, s.mode == .warp {
                if let w = parseWarp(v) { s.warp = w }
                doc.transformState.session = s
                doc.applyTransformBox()
            }
        }
        for v in values(a, "--ps-warp-drag") {
            if !doc.transformState.isActive || doc.transformState.session?.mode != .warp { doc.beginWarp() }
            let n = v.split(separator: ",").compactMap { Double($0) }
            guard n.count == 4, var s = doc.transformState.session else { continue }
            if doc.viewScale <= 0 || doc.viewScale == 1 { doc.viewScale = 0.5 }
            func ev(_ x: Double, _ y: Double) -> CanvasEvent { CanvasEvent(point: CGPoint(x: x, y: y), viewPoint: .zero, modifiers: []) }
            TransformToolHandler.shared.down(ev(n[0], n[1]), doc: doc, session: session)
            for i in 1...8 {
                let t = Double(i) / 8
                TransformToolHandler.shared.drag(ev(n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t), doc: doc, session: session)
            }
            TransformToolHandler.shared.up(ev(n[2], n[3]), doc: doc, session: session)
            s = doc.transformState.session ?? s
            print("ps-warp-drag:", s.warp?.summary ?? "-")
        }
        // Return / Esc through Free Transform's keys, as on the canvas
        for k in values(a, "--ps-warp-key") {
            let codes: [String: UInt16] = ["return": 36, "enter": 76, "esc": 53]
            if let code = codes[k], let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                             context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) {
                _ = TransformToolHandler.shared.key(e, doc: doc, session: session)
            }
        }
        if doc.transformState.session?.mode == .warp, (value(a, "--ps-warp") != nil || !values(a, "--ps-warp-drag").isEmpty),
           !a.contains("--ps-tx-keep"), values(a, "--ps-warp-key").isEmpty {
            doc.commitTransform()
        }
        if let v = value(a, "--ps-warp-text"), let id = doc.activeLayerID {
            let w = parseWarp(v)
            doc.change(label: "Warp Text") { d in d.update(id) { $0.content.setWarp(w) } }
        }
        if a.contains("--ps-warp-text-panel") {
            WarpTextPanel.present(doc)
            try? await Task.sleep(for: .milliseconds(400))
            // drawn offscreen with real AppKit controls (a sheet's own window isn't in --snapshot)
            if WarpTextPanel.panel != nil, let m = WarpTextPanel.model, let out = value(a, "--snapshot") {
                let v = NSHostingView(rootView: WarpTextView(model: m, done: { _ in }).environment(\.colorScheme, .dark).background(Color(white: 0.18)))
                v.appearance = NSAppearance(named: .darkAqua)
                v.frame = CGRect(origin: .zero, size: v.fittingSize)
                v.layoutSubtreeIfNeeded()
                guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                let url = URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("warptext.png")
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
                print("ps-warp-text-panel:", url.path)
            }
        }
        if let l = doc.activeLayer, value(a, "--ps-warp") != nil || value(a, "--ps-warp-text") != nil || !values(a, "--ps-warp-drag").isEmpty
            || !values(a, "--ps-warp-key").isEmpty {
            print("ps-warp:", l.name, l.content.effectiveWarp?.summary ?? "none", "history:", doc.historyLabels)
        }
    }

    /// arc,50[,h,v,vertical] · custom,32 numbers · none
    static func parseWarp(_ v: String) -> LayerWarp? {
        let parts = v.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        guard let head = parts.first?.lowercased(), head != "none" else { return nil }
        if head == "custom" {
            let n = parts.dropFirst().compactMap(Double.init)
            return n.count == 32 ? LayerWarp(style: .custom, points: n) : LayerWarp(style: .custom)
        }
        guard let st = WarpStyle.named(head) else { return nil }
        let n = parts.dropFirst().compactMap(Double.init)
        return LayerWarp(style: st, bend: n.first ?? 50, horizontalDistortion: n.count > 1 ? n[1] : 0,
                         verticalDistortion: n.count > 2 ? n[2] : 0, vertical: parts.contains("vertical"))
    }
}
