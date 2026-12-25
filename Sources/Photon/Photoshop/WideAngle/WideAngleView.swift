import AppKit
import PhotonCore
import SwiftUI

/// The Adaptive Wide Angle window: the tools down the left, the picture, the correction and a close look on the right.
struct WideAngleView: View {
    @Bindable var model: WideAngleModel
    let ok: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                strip
                Rectangle().fill(PSLook.line).frame(width: 1)
                ZStack {
                    WideAngleCanvas(model: model)
                    if !model.loaded { ProgressView().controlSize(.small) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                Rectangle().fill(PSLook.line).frame(width: 1)
                settings.frame(width: 268)
            }
            Rectangle().fill(PSLook.line).frame(height: 1)
            HStack(spacing: 14) {
                Button { model.zoomStep(-1) } label: { Image(systemName: "minus") }.buttonStyle(.plain).help("Zoom out")
                Text(model.zoomLabel).monospacedDigit().frame(width: 44)
                Button { model.zoomStep(1) } label: { Image(systemName: "plus") }.buttonStyle(.plain).help("Zoom in")
                Text(model.tool.hint).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Toggle("Preview", isOn: $model.preview)
                Toggle("Show Constraints", isOn: $model.showConstraints)
                Toggle("Show Mesh", isOn: $model.showMesh)
            }
            .toggleStyle(.checkbox)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(PSLook.bar)
        }
        .font(.system(size: 11))
        .background(PSLook.deep)
        .preferredColorScheme(.dark)
    }

    private var strip: some View {
        VStack(spacing: 4) {
            ForEach(WideAngleTool.allCases, id: \.self) { t in
                Button { model.tool = t } label: {
                    Image(systemName: t.symbol).font(.system(size: 14)).frame(width: 30, height: 28)
                        .background(model.tool == t ? Color(white: 0.3) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(t.label) (\(String(t.key).uppercased()))")
            }
            Spacer()
        }
        .padding(.top, 8)
        .frame(width: PSLook.toolBarWidth)
        .background(PSLook.bar)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button(model.altDown ? "Reset" : "Cancel", action: cancel).frame(maxWidth: .infinity)
                Button("OK", action: ok).buttonStyle(.borderedProminent).disabled(!model.loaded).frame(maxWidth: .infinity)
            }
            Divider()
            HStack {
                Text("Correction:")
                Picker("", selection: Binding(get: { model.correction }, set: { model.correction = $0 })) {
                    ForEach(WideAngle.Correction.allCases, id: \.self) { c in Text(c.label).tag(c).disabled(model.problem(c) != nil) }
                }
                .labelsHidden()
            }
            if let p = model.problem(model.correction) { Text(p).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            row("scale")
            row("focal").disabled(model.correction == .auto || model.correction == .spherical)
            row("crop").disabled(model.correction == .auto || model.correction == .spherical)
            Toggle("As Shot", isOn: Binding(get: { model.asShot }, set: { model.asShot = $0 })).toggleStyle(.checkbox)
                .disabled(model.shot == nil || model.correction == .auto || model.correction == .spherical)
                .help(model.shot == nil ? "The photo doesn't say which focal length it was taken at" : "The photo's own focal length and crop factor")
            Divider()
            constraint
            Spacer(minLength: 0)
            Text("Detail").foregroundStyle(.secondary)
            WideAngleDetail(model: model).frame(height: 236).clipShape(RoundedRectangle(cornerRadius: 3))
            Text(about).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .controlSize(.small)
        .padding(14)
        .background(PSLook.bar)
        .disabled(!model.loaded)
    }

    /// The camera, the lens and the profile, as the foot of Photoshop's window tells them.
    private var about: String {
        let s = model.context.shot.map(\.summary) ?? ""
        let p = model.correction == .auto ? model.filter.wideAngle?.profile?.displayName : nil
        return [s.isEmpty ? "No camera information" : s, p.map { "Lens profile: \($0)" }].compactMap { $0 }.joined(separator: "\n")
    }

    @ViewBuilder private func row(_ key: String) -> some View {
        if let p = SmartFilterKind.adaptiveWideAngle.param(key) {
            let top = key == "focal" ? 100.0 : key == "crop" ? 5 : p.max, low = key == "focal" ? 4.0 : key == "crop" ? 0.5 : p.min
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(p.label + ":")
                    Spacer()
                    TextField("", value: Binding(get: { model.filter.value(key) }, set: { v in model.keep(); model.filter[key] = v }), format: .number.precision(.fractionLength(0...p.decimals)).grouping(.never))
                        .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit().frame(width: 64)
                    Text(p.unit).foregroundStyle(.secondary).frame(width: 20, alignment: .leading)
                }
                Slider(value: Binding(get: { min(max(model.filter.value(key), low), top) }, set: { v in
                    let k = pow(10, Double(p.decimals)); model.filter[key] = (v * k).rounded() / k
                }), in: low...top) { if $0 { model.keep() } }
                    .controlSize(.mini)
                    .resetsOnDoubleClick { model.keep(); model.filter[key] = p.defaultValue }
            }
        }
    }

    /// The constraint in hand: how it has to lie.
    @ViewBuilder private var constraint: some View {
        if let l = model.geometry.lines.first(where: { $0.id == model.selected }) {
            HStack {
                Text("Constraint:")
                Picker("", selection: Binding(get: { l.orientation.word }, set: { w in
                    model.setOrientation(l.id, w == "horizontal" ? .horizontal : w == "vertical" ? .vertical : .free)
                })) {
                    Text("Unconstrained").tag("free")
                    Text("Horizontal").tag("horizontal")
                    Text("Vertical").tag("vertical")
                    if case .fixed(let a) = l.orientation { Text(String(format: "Fixed at %.1f°", a)).tag(l.orientation.word) }
                }
                .labelsHidden()
                Button { model.delete() } label: { Image(systemName: "trash") }.help("Delete the constraint")
            }
        } else if model.geometry.polygons.contains(where: { $0.id == model.selected }) {
            HStack { Text("Polygon constraint"); Spacer(); Button { model.delete() } label: { Image(systemName: "trash") }.help("Delete the constraint") }
        } else {
            Text(model.geometry.summary.prefix(1).uppercased() + model.geometry.summary.dropFirst()).foregroundStyle(.secondary)
        }
    }
}

/// What's under the pointer, close up.
private struct WideAngleDetail: View {
    let model: WideAngleModel
    var body: some View {
        GeometryReader { g in
            ZStack {
                Color(nsColor: PSLook.pasteboard)
                if let img = model.preview ? model.rendered ?? model.original : model.original, let h = model.hover {
                    let side = 90.0, k = model.k, x = h.x * k, y = h.y * k
                    if let c = img.cropping(to: CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side).integral) {
                        Image(decorative: c, scale: 1).resizable().interpolation(.none).aspectRatio(contentMode: .fit)
                        Image(systemName: "plus").font(.system(size: 18, weight: .ultraLight)).foregroundStyle(.white).shadow(color: .black, radius: 1)
                    }
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

// MARK: - The picture

struct WideAngleCanvas: NSViewRepresentable {
    let model: WideAngleModel

    func makeNSView(context: Context) -> WideAngleCanvasNSView { let v = WideAngleCanvasNSView(); v.model = model; return v }
    func updateNSView(_ v: WideAngleCanvasNSView, context: Context) {
        _ = (model.filter, model.loaded, model.tool, model.corners, model.selected, model.draft, model.draftPolygon, model.turning, model.zoom, model.pan)
        _ = (model.preview, model.showConstraints, model.showMesh, model.rendered, model.hover, model.spaceHand, model.altDown, model.shown)
        v.model = model
        v.needsDisplay = true
        v.window?.invalidateCursorRects(for: v)
    }
}

final class WideAngleCanvasNSView: NSView {
    weak var model: WideAngleModel?
    private var pan: (start: CGPoint, pan: CGSize)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func publishSize() {
        guard let m = model, m.viewSize != bounds.size else { return }
        AfterLayout.run(self) { v in
            guard let m = v.model, m.viewSize != v.bounds.size else { return }
            m.viewSize = v.bounds.size
            v.needsDisplay = true
        }
    }
    override func layout() { super.layout(); publishSize() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self, userInfo: nil))
    }

    // MARK: Drawing. Photoshop's colours: cyan as it likes, yellow level, magenta upright, green at an angle, red unusable

    private static func color(_ o: WideAngle.Orientation) -> NSColor {
        switch o {
        case .free: .cyan
        case .horizontal: .yellow
        case .vertical: .magenta
        case .fixed: .green
        }
    }

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        PSLook.pasteboard.setFill()
        bounds.fill()
        guard let m = model else { return }
        publishSize()
        guard m.viewSize.width > 0, let img = m.preview ? m.rendered ?? m.original : m.original else { return }
        let s = m.scale, o = m.origin, r = CGRect(x: o.x, y: o.y, width: m.canvasSize.width * s, height: m.canvasSize.height * s)
        // transparency
        ctx.saveGState()
        ctx.clip(to: r.intersection(bounds))
        NSColor(white: 0.8, alpha: 1).setFill(); r.fill()
        NSColor(white: 0.62, alpha: 1).setFill()
        let c: CGFloat = 8, box = r.intersection(bounds)
        var y = (box.minY / c).rounded(.down) * c
        while y < box.maxY {
            var x = (box.minX / c).rounded(.down) * c
            while x < box.maxX { if (Int(x / c) + Int(y / c)) % 2 == 0 { ctx.fill(CGRect(x: x, y: y, width: c, height: c)) }; x += c }
            y += c
        }
        ctx.interpolationQuality = s * PSView.backing / m.k > 2 ? .none : .high
        ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        ctx.restoreGState()
        guard m.preview else { return }
        if m.showMesh { mesh(ctx, m) }
        guard m.showConstraints else { return }
        for q in m.geometry.polygons {
            let q = m.draftPolygon?.id == q.id ? m.draftPolygon! : q, p = m.path(q)
            stroke(ctx, p.points.map(m.toView), p.valid ? .cyan : .red, q.id == m.selected)
            for c in q.points { square(ctx, m.toView(m.place(c)), p.valid ? .cyan : .red, q.id == m.selected) }
        }
        for l in m.geometry.lines where l.id != m.draft?.id { line(ctx, m, l) }
        if let l = m.draft { line(ctx, m, l) }
        if !m.corners.isEmpty {
            let p = m.corners.map { m.toView(m.place($0)) }
            stroke(ctx, p + (m.hover.map { [m.toView($0)] } ?? []), .cyan, true)
            for c in p { square(ctx, c, .cyan, true) }
        }
    }

    private func line(_ ctx: CGContext, _ m: WideAngleModel, _ l: WideAngle.Line) {
        let p = m.path(l), on = l.id == m.selected || l.id == m.draft?.id, color = p.valid ? Self.color(l.orientation) : .red
        stroke(ctx, p.points.map(m.toView), color, on)
        square(ctx, m.toView(m.place(l.a)), color, on); square(ctx, m.toView(m.place(l.b)), color, on)
        guard l.id == m.selected, m.draft == nil else { return }
        let c = m.toView(m.middle(l)), t = m.turners(l).map(m.toView)
        square(ctx, c, color, true)
        ctx.setStrokeColor(color.withAlphaComponent(0.7).cgColor); ctx.setLineWidth(1)
        ctx.strokeEllipse(in: CGRect(x: c.x - 44, y: c.y - 44, width: 88, height: 88))
        for h in t {
            ctx.setFillColor(NSColor.white.cgColor); ctx.fillEllipse(in: CGRect(x: h.x - 4.5, y: h.y - 4.5, width: 9, height: 9))
            ctx.setStrokeColor(NSColor.black.cgColor); ctx.strokeEllipse(in: CGRect(x: h.x - 4.5, y: h.y - 4.5, width: 9, height: 9))
        }
        if let a = m.turning {
            NSAttributedString(string: String(format: "%.1f°", a), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white,
                                                                              .backgroundColor: NSColor.black.withAlphaComponent(0.7)]).draw(at: CGPoint(x: c.x + 50, y: c.y - 8))
        }
    }

    private func stroke(_ ctx: CGContext, _ p: [CGPoint], _ color: NSColor, _ on: Bool) {
        guard p.count > 1 else { return }
        for (c, w) in [(NSColor.black.withAlphaComponent(0.55), on ? 3.5 : 3.0), (color, on ? 1.75 : 1.25)] {
            ctx.addLines(between: p); ctx.setStrokeColor(c.cgColor); ctx.setLineWidth(w); ctx.strokePath()
        }
    }
    private func square(_ ctx: CGContext, _ v: CGPoint, _ color: NSColor, _ on: Bool) {
        let r = CGRect(x: v.x - 3.5, y: v.y - 3.5, width: 7, height: 7)
        ctx.setFillColor((on ? color : .white).cgColor); ctx.fill(r)
        ctx.setStrokeColor(NSColor.black.cgColor); ctx.setLineWidth(1); ctx.stroke(r)
    }

    private func mesh(_ ctx: CGContext, _ m: WideAngleModel) {
        let n = 24, k = 48
        for i in 0...n { for across in [true, false] {
            ctx.addLines(between: (0...k).map { j in
                let a = Double(i) / Double(n), b = Double(j) / Double(k)
                return m.toView(m.place(across ? .init(b, a) : .init(a, b)))
            })
        } }
        ctx.setStrokeColor(NSColor(white: 0.9, alpha: 0.45).cgColor); ctx.setLineWidth(0.75); ctx.strokePath()
    }

    // MARK: Pointer

    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    private var cursor: NSCursor {
        guard let m = model else { return .arrow }
        if m.spaceHand || m.tool == .hand { return .openHand }
        switch m.tool {
        case .zoom: return PSCursors.cursor(.zoom(m.altDown ? .zoomOut : .zoomIn))
        case .move: return PSCursors.cursor(.move)
        default: return m.hover.flatMap { m.part(at: $0) } != nil ? PSCursors.cursor(.whiteArrow) : PSCursors.cursor(.crosshair)
        }
    }
    private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseMoved(with e: NSEvent) { model.map { $0.hover = $0.toCanvas(at(e)) }; window?.invalidateCursorRects(for: self) }
    override func mouseExited(with e: NSEvent) { model?.hover = nil }
    override func mouseDown(with e: NSEvent) {
        guard let m = model, m.loaded else { return }
        window?.makeFirstResponder(self)
        let v = at(e)
        m.hover = m.toCanvas(v)
        if m.spaceHand || m.tool == .hand {
            if m.zoom == nil { m.zoom = m.scale }
            pan = (v, m.pan)
            NSCursor.closedHand.set()
        } else if m.tool == .zoom { m.zoomStep(e.modifierFlags.contains(.option) ? -1 : 1, anchor: v) } else { m.down(m.toCanvas(v), option: e.modifierFlags.contains(.option)) }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let m = model else { return }
        let v = at(e)
        m.hover = m.toCanvas(v)
        if let pan { m.pan = CGSize(width: pan.pan.width + v.x - pan.start.x, height: pan.pan.height + v.y - pan.start.y) } else { m.dragged(m.toCanvas(v), shift: e.modifierFlags.contains(.shift)) }
    }
    override func mouseUp(with e: NSEvent) { if pan != nil { pan = nil; NSCursor.openHand.set() } else { model?.up() } }

    /// Right-click on a constraint: how it lies, or away with it.
    override func menu(for e: NSEvent) -> NSMenu? {
        guard let m = model, m.tool == .constraint || m.tool == .polygon, let p = m.part(at: m.toCanvas(at(e))) else { return nil }
        let menu = NSMenu()
        switch p {
        case .line(let id), .end(let id, _), .middle(let id), .turner(let id):
            m.selected = id
            let now = m.geometry.lines.first { $0.id == id }?.orientation
            for (t, o) in [("Horizontal", WideAngle.Orientation.horizontal), ("Vertical", .vertical), ("Unconstrained", .free)] {
                let i = WideAngleMenuItem(t) { m.setOrientation(id, o) }
                i.state = now == o ? .on : .off
                menu.addItem(i)
            }
            menu.addItem(.separator())
            menu.addItem(WideAngleMenuItem("Delete Constraint") { m.delete(id) })
        case .side(let id), .corner(let id, _):
            m.selected = id
            menu.addItem(WideAngleMenuItem("Delete Constraint") { m.delete(id) })
        }
        return menu
    }

    override func scrollWheel(with e: NSEvent) {
        guard let m = model else { return }
        if !e.modifierFlags.intersection([.option, .command]).isEmpty {
            let d = e.scrollingDeltaY == 0 ? e.scrollingDeltaX : e.scrollingDeltaY
            m.setZoom(m.scale * exp(d * (e.hasPreciseScrollingDeltas ? 0.01 : 0.1)), anchor: at(e))
        } else {
            if m.zoom == nil { m.zoom = m.scale }
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
            m.pan = CGSize(width: m.pan.width + e.scrollingDeltaX * k, height: m.pan.height + e.scrollingDeltaY * k)
        }
    }
    override func magnify(with e: NSEvent) { model.map { $0.setZoom($0.scale * (1 + e.magnification), anchor: at(e)) } }
}

private final class WideAngleMenuItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) { self.run = run; super.init(title: title, action: #selector(act), keyEquivalent: ""); target = self }
    required init(coder: NSCoder) { fatalError() }
    @objc private func act() { run() }
}
