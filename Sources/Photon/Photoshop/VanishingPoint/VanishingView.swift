import AppKit
import PhotonCore
import SwiftUI

/// The Vanishing Point window: the tool's options across the top with Cancel and OK, the tools down the
/// left, the picture.
struct VanishingView: View {
    @Bindable var model: VanishingModel
    let ok: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VanishingOptions(model: model)
                Spacer(minLength: 0)
                settings
                Button(model.altDown ? "Reset" : "Cancel", action: cancel).disabled(model.busy)
                Button("OK", action: ok).buttonStyle(.borderedProminent).disabled(!model.loaded || model.busy)
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(PSLook.bar)
            Rectangle().fill(PSLook.line).frame(height: 1)
            HStack(spacing: 0) {
                strip
                Rectangle().fill(PSLook.line).frame(width: 1)
                ZStack {
                    VanishingCanvas(model: model)
                    if !model.loaded || model.busy { ProgressView().controlSize(.small) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            Rectangle().fill(PSLook.line).frame(height: 1)
            HStack(spacing: 10) {
                Text(model.zoomLabel).monospacedDigit().frame(width: 44, alignment: .leading)
                Text(status)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(PSLook.bar)
        }
        .font(.system(size: 11))
        .background(PSLook.deep)
        .preferredColorScheme(.dark)
    }

    private var status: String {
        _ = model.revision
        if model.tool == .edit, let id = model.selected, let e = model.engine {
            switch e.quality(of: id) {
            case .invalid: return "These corners aren't a plane: nothing can be done on it until they are."
            case .doubtful: return "No rectangle looks quite like this: move the corners until the grid turns blue."
            case .good: break
            }
        }
        if model.tool == .transform, model.loaded, model.engine?.piece == nil { return "Nothing floats: ⌥-drag a selection with the Marquee tool, or paste a picture." }
        return model.tool.hint
    }

    private var strip: some View {
        VStack(spacing: 4) {
            ForEach(VanishingTool.allCases, id: \.self) { t in
                if t == .marquee || t == .eyedropper || t == .hand { Divider().frame(width: 26).padding(.vertical, 2) }
                Button { model.tool = t } label: {
                    Image(systemName: t.symbol).font(.system(size: 14))
                        .frame(width: 30, height: 28)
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
        Menu {
            Toggle("Show Edges", isOn: $model.showEdges)
            Toggle("Show Measurements", isOn: $model.showMeasurements)
            Divider()
            Toggle("Clip Operations to Surface Edges", isOn: $model.clip)
            Toggle("Allow Multi-Surface Operations", isOn: $model.multi)
        } label: { Image(systemName: "gearshape") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Settings and commands for Vanishing Point")
    }
}

/// The options of the tool in hand.
private struct VanishingOptions: View {
    @Bindable var model: VanishingModel

    var body: some View {
        HStack(spacing: 14) {
            switch model.tool {
            case .edit, .create:
                VanishingSlider(title: "Grid Size:", value: $model.gridSize, range: 10...1000, curved: true)
                VanishingSlider(title: "Angle:", value: Binding(get: { model.angle ?? 0 }, set: { model.angle = $0 }), range: 0...360, places: 1, began: model.angleBegan)
                    .disabled(model.angle == nil)
                    .help("The angle to the plane this one hangs on")
            case .marquee, .transform:
                if model.tool == .transform {
                    Button("Flip") { model.flip(horizontal: true) }.help("Left to right").disabled(!floats)
                    Button("Flop") { model.flip(horizontal: false) }.help("Top to bottom").disabled(!floats)
                } else {
                    VanishingSlider(title: "Feather:", value: $model.feather, range: 1...500, curved: true)
                }
                VanishingSlider(title: "Opacity:", value: $model.opacity, range: 1...100)
                heal($model.heal)
                if model.tool == .marquee {
                    Picker("Move Mode:", selection: $model.moveMode) { ForEach(VanishingModel.MoveMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .fixedSize()
                        .help("Destination: dragging moves the selection. Source: it fills the selection with what's where you drag to.")
                }
            case .stamp:
                brush($model.stamp)
                Toggle("Aligned", isOn: $model.aligned).toggleStyle(.checkbox).fixedSize()
            case .brush:
                brush($model.brush)
                HStack(spacing: 4) {
                    Text("Brush Color:").fixedSize()
                    ColorPicker("", selection: Binding(get: { Color(.sRGB, red: model.color.r, green: model.color.g, blue: model.color.b) }, set: { c in
                        if let n = NSColor(c).usingColorSpace(.sRGB) { model.color = RGB(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent)) }
                    }), supportsOpacity: false).labelsHidden()
                }
            case .eyedropper:
                HStack(spacing: 6) {
                    Text("Brush Color:")
                    RoundedRectangle(cornerRadius: 3).fill(Color(.sRGB, red: model.color.r, green: model.color.g, blue: model.color.b)).frame(width: 34, height: 18)
                }
            case .measure:
                HStack(spacing: 4) {
                    Text("Length:").fixedSize()
                    TextField("", value: Binding(get: { model.length ?? 0 }, set: { model.length = $0 }), format: .number.precision(.fractionLength(0...2)))
                        .textFieldStyle(.roundedBorder).frame(width: 80).disabled(model.length == nil)
                        .help("Type its true length: every other measurement goes by it")
                }
                Text(model.measured.flatMap { model.measurements.indices.contains($0) ? model.reading(model.measurements[$0]) : nil }.map { String(format: "Angle: %.1f°", $0.angle) } ?? "Angle: –")
                Toggle("Show Measurements", isOn: $model.showMeasurements).toggleStyle(.checkbox).fixedSize()
            case .hand, .zoom:
                Button("Fit in Window") { model.fit() }
                Button("100%") { model.setZoom(1 / PSView.backing) }
            }
        }
        .disabled(!model.loaded)
    }

    private var floats: Bool { _ = model.revision; return model.engine?.piece != nil }

    @ViewBuilder private func brush(_ b: Binding<VanishingPoint.Brush>) -> some View {
        VanishingSlider(title: "Diameter:", value: b.diameter, range: VanishingPoint.Brush.diameters, curved: true)
        VanishingSlider(title: "Hardness:", value: b.hardness, range: 0...100)
        VanishingSlider(title: "Opacity:", value: b.opacity, range: 1...100)
        heal(b.heal)
    }

    private func heal(_ h: Binding<PlaneHeal>) -> some View {
        Picker("Heal:", selection: h) { ForEach(PlaneHeal.allCases, id: \.self) { Text($0.label).tag($0) } }
            .fixedSize()
            .help("Luminance: takes the light around it. On: its light, colour and shading; only the texture stays.")
    }
}

/// A name, a number and a slider, on one line.
private struct VanishingSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var curved = false
    var places = 0
    var began: () -> Void = {}

    var body: some View {
        HStack(spacing: 5) {
            Text(title).fixedSize()
            TextField("", value: Binding(get: { value }, set: { began(); value = min(max($0, range.lowerBound), range.upperBound) }), format: .number.precision(.fractionLength(0...places)).grouping(.never))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit()
                .frame(width: 50)
            Slider(value: Binding(get: { t(value) }, set: { value = v($0) }), in: 0...1) { if $0 { began() } }
                .controlSize(.mini).frame(width: 76)
        }
    }
    private func t(_ v: Double) -> Double {
        let x = (v - range.lowerBound) / (range.upperBound - range.lowerBound)
        return curved ? pow(max(x, 0), 1.0 / 3) : x
    }
    private func v(_ t: Double) -> Double {
        let k = pow(10, Double(places))
        return ((range.lowerBound + (curved ? t * t * t : t) * (range.upperBound - range.lowerBound)) * k).rounded() / k
    }
}

// MARK: - The picture

struct VanishingCanvas: NSViewRepresentable {
    let model: VanishingModel

    func makeNSView(context: Context) -> VanishingCanvasNSView {
        let v = VanishingCanvasNSView()
        v.model = model
        return v
    }

    func updateNSView(_ v: VanishingCanvasNSView, context: Context) {
        // read what the drawing depends on, so it's drawn again when that changes
        _ = (model.revision, model.loaded, model.tool, model.nodes, model.selected, model.gridSize, model.showEdges, model.hover, model.zoom, model.pan)
        _ = (model.stamp, model.brush, model.measurements, model.measured, model.unit, model.showMeasurements, model.spaceHand, model.altDown, model.aligned)
        v.model = model
        v.needsDisplay = true
        v.window?.invalidateCursorRects(for: v)
    }
}

final class VanishingCanvasNSView: NSView {
    weak var model: VanishingModel?
    private var pan: (start: CGPoint, pan: CGSize)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// See `AfterLayout`: the model hears of a new size once layout or drawing is over.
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

    // MARK: Drawing

    private static let blue = NSColor(srgbRed: 0.2, green: 0.55, blue: 1, alpha: 1), yellow = NSColor(srgbRed: 1, green: 0.8, blue: 0.1, alpha: 1),
                       red = NSColor(srgbRed: 1, green: 0.25, blue: 0.2, alpha: 1)

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        PSLook.pasteboard.setFill()
        bounds.fill()
        guard let m = model else { return }
        publishSize()
        guard m.viewSize.width > 0 else { return }
        let s = m.scale, o = m.origin, rect = CGRect(x: o.x, y: o.y, width: m.canvasSize.width * s, height: m.canvasSize.height * s)
        guard let e = m.engine, let img = m.image else { return }
        NSColor(white: 0.85, alpha: 1).setFill()
        rect.intersection(bounds).fill()
        ctx.saveGState()
        ctx.interpolationQuality = s * PSView.backing * CGFloat(m.reduce) > 2 ? .none : .high
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(x: 0, y: rect.height - CGFloat(img.height * m.reduce) * s, width: CGFloat(img.width * m.reduce) * s, height: CGFloat(img.height * m.reduce) * s))
        ctx.restoreGState()
        if m.showEdges || m.tool == .edit || m.tool == .create { planes(ctx, m, e) }
        nodes(ctx, m)
        if m.showEdges { selection(ctx, m, e) }
        if m.showMeasurements || m.tool == .measure { measurements(ctx, m) }
        brush(ctx, m, e)
    }

    private func path(_ ctx: CGContext, _ p: [CGPoint], _ m: VanishingModel, closed: Bool = true) {
        guard p.count > 1 else { return }
        ctx.addLines(between: p.map(m.toView))
        if closed { ctx.closePath() }
    }

    private func planes(_ ctx: CGContext, _ m: VanishingModel, _ e: VanishingPoint) {
        let editing = m.tool == .edit || m.tool == .create
        for p in e.planes {
            let c = e.corners(of: p.id), on = p.id == m.selected && editing
            let color = switch e.quality(of: p.id) { case .good: Self.blue; case .doubtful: Self.yellow; case .invalid: Self.red }
            if on, e.quality(of: p.id) != .invalid {
                ctx.setStrokeColor(color.withAlphaComponent(0.65).cgColor); ctx.setLineWidth(1)
                for (a, b) in e.grid(p.id, step: m.gridSize) { ctx.move(to: m.toView(a)); ctx.addLine(to: m.toView(b)) }
                ctx.strokePath()
            }
            path(ctx, c, m)
            ctx.setStrokeColor(color.withAlphaComponent(on ? 1 : 0.6).cgColor); ctx.setLineWidth(on ? 1.5 : 1)
            ctx.strokePath()
            guard on, c.count == 4 else { continue }
            for (i, q) in c.enumerated() {
                box(ctx, m.toView(q), color)
                let n = c[(i + 1) % 4]
                if p.fold == nil || i != 0 { box(ctx, m.toView(CGPoint(x: (q.x + n.x) / 2, y: (q.y + n.y) / 2)), color) }
            }
        }
    }

    private func box(_ ctx: CGContext, _ v: CGPoint, _ color: NSColor) {
        let r = CGRect(x: v.x - 3.5, y: v.y - 3.5, width: 7, height: 7)
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(r)
        ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(1); ctx.stroke(r)
    }

    /// The corners put down so far, and a line to the pointer.
    private func nodes(_ ctx: CGContext, _ m: VanishingModel) {
        guard m.tool == .create, !m.nodes.isEmpty else { return }
        path(ctx, m.nodes + (m.hover.map { [$0] } ?? []), m, closed: m.nodes.count == 3 && m.hover != nil)
        ctx.setStrokeColor(Self.blue.cgColor); ctx.setLineWidth(1.5); ctx.strokePath()
        for n in m.nodes { box(ctx, m.toView(n), Self.blue) }
    }

    private func selection(_ ctx: CGContext, _ m: VanishingModel, _ e: VanishingPoint) {
        for o in e.selectionOutlines {
            for (color, phase) in [(NSColor.black, 0.0), (.white, 4)] {
                path(ctx, o, m)
                ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(1); ctx.setLineDash(phase: phase, lengths: [4, 4]); ctx.strokePath()
            }
        }
        ctx.setLineDash(phase: 0, lengths: [])
        if m.tool == .transform { for h in m.handles() { box(ctx, m.toView(h.at), .darkGray) } }
    }

    private func measurements(_ ctx: CGContext, _ m: VanishingModel) {
        for (i, x) in m.measurements.enumerated() {
            let a = m.toView(x.a), b = m.toView(x.b), on = i == m.measured
            for (c, w) in [(NSColor.black.withAlphaComponent(0.5), 3.0), (on ? Self.yellow : .white, 1.5)] {
                ctx.move(to: a); ctx.addLine(to: b)
                ctx.setStrokeColor(c.cgColor); ctx.setLineWidth(w); ctx.strokePath()
            }
            if on { box(ctx, a, .darkGray); box(ctx, b, .darkGray) }
            guard let r = m.reading(x) else { continue }
            let t = NSAttributedString(string: String(format: r.length < 100 ? "%.1f  %.1f°" : "%.0f  %.1f°", r.length, r.angle),
                                       attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
            let z = t.size(), f = CGRect(x: (a.x + b.x) / 2 - z.width / 2 - 5, y: (a.y + b.y) / 2 + 8, width: z.width + 10, height: z.height + 4)
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: f, xRadius: 3, yRadius: 3).fill()
            t.draw(at: CGPoint(x: f.minX + 5, y: f.minY + 2))
        }
    }

    /// The brush as it lies on the plane, and where the Stamp copies from.
    private func brush(_ ctx: CGContext, _ m: VanishingModel, _ e: VanishingPoint) {
        guard m.tool.paints, !m.spaceHand, let h = m.hover else { return }
        if !m.altDown {
            for (c, w) in [(NSColor.black.withAlphaComponent(0.6), 2.5), (.white, 1)] {
                path(ctx, e.outline(of: (m.tool == .stamp ? m.stamp : m.brush).diameter, at: h), m)
                ctx.setStrokeColor(c.cgColor); ctx.setLineWidth(w); ctx.strokePath()
            }
        }
        if m.tool == .stamp, let q = e.stampSource(for: h, aligned: m.aligned) {
            let v = m.toView(q)
            for (c, w) in [(NSColor.black.withAlphaComponent(0.6), 3.0), (.white, 1.5)] {
                ctx.move(to: CGPoint(x: v.x - 7, y: v.y)); ctx.addLine(to: CGPoint(x: v.x + 7, y: v.y))
                ctx.move(to: CGPoint(x: v.x, y: v.y - 7)); ctx.addLine(to: CGPoint(x: v.x, y: v.y + 7))
                ctx.setStrokeColor(c.cgColor); ctx.setLineWidth(w); ctx.strokePath()
            }
        }
    }

    // MARK: Pointer

    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }

    private var cursor: NSCursor {
        guard let m = model else { return .arrow }
        if m.spaceHand || m.tool == .hand { return .openHand }
        switch m.tool {
        case .zoom: return PSCursors.cursor(.zoom(m.altDown ? .zoomOut : .zoomIn))
        case .create: return PSCursors.cursor(.crosshair)
        case .edit:
            guard let h = m.hover, let n = m.node(at: h) else { return PSCursors.cursor(.whiteArrow) }
            return n.corner != nil ? PSCursors.cursor(.blackArrow) : m.commandDown ? PSCursors.cursor(.crosshair) : PSCursors.cursor(.move)
        case .marquee:
            guard let h = m.hover, let e = m.engine, e.isSelected(h) else { return PSCursors.cursor(.crosshair) }
            return PSCursors.cursor(m.altDown ? .moveDuplicate : e.piece != nil || m.commandDown ? .move : .moveSelection)
        case .stamp: return m.altDown ? PSCursors.cursor(.target) : PSCursors.cursor(.brushCentre)
        case .brush: return m.altDown ? PSCursors.cursor(.eyedropper) : PSCursors.cursor(.brushCentre)
        case .transform: return PSCursors.cursor(m.hover.map { m.engine?.isSelected($0) == true } == true ? .move : .blackArrow)
        case .eyedropper: return PSCursors.cursor(.eyedropper)
        case .measure: return PSCursors.cursor(.ruler)
        case .hand: return .openHand
        }
    }

    private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    private func mods(_ e: NSEvent) -> VanishingModel.Mods {
        var m: VanishingModel.Mods = []
        if e.modifierFlags.contains(.option) { m.insert(.option) }
        if e.modifierFlags.contains(.command) { m.insert(.command) }
        if e.modifierFlags.contains(.shift) { m.insert(.shift) }
        return m
    }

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
        } else if m.tool == .zoom { m.zoomStep(e.modifierFlags.contains(.option) ? -1 : 1, anchor: v) } else { m.down(m.toCanvas(v), clicks: e.clickCount, mods(e)) }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let m = model else { return }
        let v = at(e)
        m.hover = m.toCanvas(v)
        if let pan { m.pan = CGSize(width: pan.pan.width + v.x - pan.start.x, height: pan.pan.height + v.y - pan.start.y) } else { m.dragged(m.toCanvas(v), mods(e)) }
    }
    override func mouseUp(with e: NSEvent) {
        if pan != nil { pan = nil; NSCursor.openHand.set() } else { model?.up() }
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
