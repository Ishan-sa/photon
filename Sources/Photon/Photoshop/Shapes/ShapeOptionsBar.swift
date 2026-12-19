import AppKit
import PhotonCore
import SwiftUI

// Owner: shapes agent. The shape tools' options bar (Photoshop's): Shape / Path / Pixels, Fill and
// Stroke swatches, stroke width and type, W and H, path operations, and the tool's own options
// (corner radius, sides and star ratio, line weight and arrowheads). Fill and stroke changes
// also apply to the active shape layer, as in Photoshop.

@MainActor enum ShapeToolOptionsBar {
    private static var done = false
    static func install() {
        guard !done else { return }
        done = true
        for t in [PSTool.rectangle, .ellipse, .polygon, .line, .triangle, .customShape] {
            PSOptionsBar.register(t) { s, d in AnyView(ShapeOptionsBarView(session: s, doc: d)) }
        }
    }
}

struct ShapeOptionsBarView: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var o = ShapeOptions.shared

    private var tool: PSTool { session.tool }

    var body: some View {
        HStack(spacing: 10) {
            Picker("", selection: $o.mode) {
                ForEach(ShapeToolMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden().controlSize(.small).fixedSize()
            .help("Pick tool mode: a shape layer, a path, or pixels on the active layer")
            divider
            switch o.mode {
            case .shape:
                ShapeFillStrokeControls(doc: doc)
                divider
                sizeFields
                combineMenu
            case .path:
                Text("Make:").foregroundStyle(.secondary)
                PSBarButton(title: "Selection…", disabled: doc?.hasCurrentPath != true) { doc?.selectionFromPath(op: .replace) }
                PSBarButton(title: "Mask", disabled: doc?.hasCurrentPath != true || doc?.activeLayer == nil) { doc?.vectorMaskFromCurrentPath() }
                PSBarButton(title: "Shape", disabled: doc?.hasCurrentPath != true) { doc?.shapeLayerFromCurrentPath() }
                pathOpMenu
            case .pixels:
                Text("Fills with the foreground colour on the active pixel layer").foregroundStyle(.secondary).lineLimit(1)
            }
            divider
            toolOptions
        }
        .onAppear(perform: adoptActive)
        .onChange(of: doc?.activeLayerID) { _, _ in adoptActive() }
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }

    /// The bar shows the active shape's fill and stroke (Photoshop does).
    private func adoptActive() {
        if let s = doc?.activeShape?.shape { o.adopt(s) }
    }

    // MARK: W / H

    @ViewBuilder private var sizeFields: some View {
        if let doc, let (id, s) = doc.activeShape {
            let size = ShapeGeometry.contentSize(s)
            let sx = abs(s.transform.scaleX), sy = abs(s.transform.scaleY)
            ScrubbyField(label: "W:", value: (size.width * sx).rounded(), range: 1...30_000, suffix: "px", fieldWidth: 46, pointsPerUnit: 1,
                         showsSlider: false, begin: { doc.beginGesture(label: "Live Shape Properties") },
                         set: { v in doc.liveShape(id) { ShapeGeometry.resize(&$0, width: v / max(sx, 1e-6)) } },
                         end: { doc.endGesture() })
            ScrubbyField(label: "H:", value: (size.height * sy).rounded(), range: 1...30_000, suffix: "px", fieldWidth: 46, pointsPerUnit: 1,
                         showsSlider: false, begin: { doc.beginGesture(label: "Live Shape Properties") },
                         set: { v in doc.liveShape(id) { ShapeGeometry.resize(&$0, height: v / max(sy, 1e-6)) } },
                         end: { doc.endGesture() })
        }
    }

    private var combineMenu: some View {
        Menu {
            ForEach(ShapeCombine.all, id: \.self) { c in
                Button { o.combine = c } label: { Label(c.label, systemImage: c.symbol) }
            }
        } label: {
            Image(systemName: o.combine.symbol)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Path operations: \(o.combine.label). ⇧ at the start of a drag combines with the active shape layer.")
    }

    private var pathOpMenu: some View {
        Menu {
            ForEach(PathOperation.allCases, id: \.self) { op in
                Button { PathOptions.shared.operation = op } label: { Label(op.label, systemImage: op.symbol) }
            }
        } label: {
            Image(systemName: PathOptions.shared.operation.symbol)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Path operations: \(PathOptions.shared.operation.label)")
    }

    // MARK: Per tool

    @ViewBuilder private var toolOptions: some View {
        switch tool {
        case .rectangle:
            PSNumberField(title: "Radius", value: $o.cornerRadius, range: 0...5000, unit: "px",
                          help: "Corner radius of new rectangles (Properties edits each corner of the active one)")
        case .polygon:
            PSNumberField(title: "Sides", value: Binding(get: { Double(o.sides) }, set: { o.sides = Int($0.rounded()) }), range: 3...100, unit: "")
            PSNumberField(title: "Star Ratio", value: $o.starRatio, range: 1...100, unit: "%", help: "100% is a plain polygon; lower makes a star")
            PSNumberField(title: "Corner", value: $o.polygonCorner, range: 0...5000, unit: "px", help: "Rounds the corners (Smooth Corners)")
            Text("Drag from the centre. ⇧ snaps the angle.").foregroundStyle(.secondary).lineLimit(1)
        case .line:
            PSNumberField(title: "Weight", value: $o.lineWeight, range: 0.5...1000, unit: "px")
            Menu {
                Toggle("Start", isOn: $o.arrows.start)
                Toggle("End", isOn: $o.arrows.end)
                Divider()
                Picker("Width", selection: $o.arrows.width) { ForEach([300.0, 500, 800, 1000], id: \.self) { Text("\(Int($0))%").tag($0) } }
                Picker("Length", selection: $o.arrows.length) { ForEach([500.0, 1000, 1500, 2000], id: \.self) { Text("\(Int($0))%").tag($0) } }
                Picker("Concavity", selection: $o.arrows.concavity) { ForEach([0.0, 10, 25, 40], id: \.self) { Text("\(Int($0))%").tag($0) } }
            } label: {
                Text(o.arrows.any ? "Arrowheads: \(o.arrows.start && o.arrows.end ? "Both" : o.arrows.start ? "Start" : "End")" : "Arrowheads")
            }
            .menuStyle(.borderlessButton).fixedSize()
            Text("⇧ snaps to 45°").foregroundStyle(.secondary).lineLimit(1)
        case .triangle, .customShape:
            CustomShapeToolOptions(tool: tool)                                       // track 3: Shapes/CustomShapeTool.swift
        default:
            Text("⇧ for a circle, ⌥ from the centre. Click for exact sizes.").foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// A number with its label, typed or nudged (the bar's compact field).
struct PSNumberField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: String
    var help = ""
    @State private var text = ""
    @FocusState private var focused: Bool

    /// Up to one decimal, as typed; ↑ / ↓ step by 1 (⇧ 10).
    private func format(_ v: Double) -> String { FieldStepping.format(v, decimals: 1, trim: true) }

    var body: some View {
        HStack(spacing: 3) {
            if !title.isEmpty { Text(title + ":").foregroundStyle(.secondary) }
            TextField("", text: $text)
                .textFieldStyle(.plain).multilineTextAlignment(.trailing).monospacedDigit()
                .focused($focused)
                .frame(width: 38).padding(.horizontal, 4).frame(height: 20)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
                .onSubmit { submit() }
                .onExitCommand { text = format(value); focused = false }
                .onChange(of: focused) { _, f in if !f { submit() } }
                .psArrowSteps(focused: focused) { up, shift in
                    let base = text == format(value) ? value : FieldStepping.parse(text) ?? value
                    let v = FieldStepping.arrow(base, up: up, shift: shift, in: range)
                    text = format(v)
                    if v != value { value = v }
                }
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
        }
        .help(help)
        .onAppear { text = format(value) }
        .onChange(of: value) { _, v in if !focused { text = format(v) } }
    }

    private func submit() {
        guard text != format(value) else { return }
        guard let typed = FieldStepping.parse(text) else { text = format(value); return }
        let v = FieldStepping.clamp(FieldStepping.snap(typed, to: 0.1), range)
        text = format(v)
        if v != value { value = v }
    }
}

// MARK: - Fill and stroke

/// Fill and Stroke swatches, stroke width and stroke options. Shown in the shape tools' bar and
/// the Pen's in Shape mode. Changes go to the options and to the active shape layer.
struct ShapeFillStrokeControls: View {
    let doc: DocumentModel?
    @Bindable private var o = ShapeOptions.shared

    var body: some View {
        HStack(spacing: 8) {
            Text("Fill:").foregroundStyle(.secondary)
            ShapePaintSwatch(paint: Binding(get: { o.fill }, set: { o.fill = $0; push("Change Fill") }), title: "Fill")
            Text("Stroke:").foregroundStyle(.secondary)
            ShapePaintSwatch(paint: Binding(get: { o.strokePaint }, set: { v in
                if case .gradient = v { o.strokePaint = v.color.map { .solid($0) } ?? .none } else { o.strokePaint = v }
                push("Change Stroke")
            }), title: "Stroke", gradients: false)
            PSNumberField(title: "", value: Binding(get: { o.strokeWidth }, set: { o.strokeWidth = $0; push("Change Stroke") }),
                          range: 0...1000, unit: "px", help: "Stroke width")
            ShapeStrokeTypeMenu(align: Binding(get: { o.strokeAlign }, set: { o.strokeAlign = $0; push("Change Stroke") }),
                                cap: Binding(get: { o.strokeCap }, set: { o.strokeCap = $0; push("Change Stroke") }),
                                join: Binding(get: { o.strokeJoin }, set: { o.strokeJoin = $0; push("Change Stroke") }),
                                dash: Binding(get: { o.strokeDash }, set: { o.strokeDash = $0; push("Change Stroke") }))
        }
    }

    /// Photoshop changes the selected shape layer along with the options.
    private func push(_ label: String) {
        guard let doc, let (id, _) = doc.activeShape else { return }
        let fill = o.fill.fill, stroke = o.stroke
        doc.coalescedChange(label) { d in ShapeGeometry.update(id, in: &d) { $0.fill = fill; $0.stroke = stroke } }
    }
}

/// A fill/stroke swatch: none (white with a red slash), a colour, or a gradient. Opens a
/// popover with None / Solid / Gradient, swatches and a colour well.
struct ShapePaintSwatch: View {
    @Binding var paint: ShapePaint
    let title: String
    var gradients = true
    var size: CGFloat = 20
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            ShapePaintChip(paint: paint, size: size)
        }
        .buttonStyle(.plain)
        .help("\(title): \(describe)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ShapePaintPicker(paint: $paint, gradients: gradients).padding(10).frame(width: 236)
        }
    }

    private var describe: String {
        switch paint {
        case .none: "No Color"
        case .solid(let c): ShapeHex.string(c)
        case .gradient: "Gradient"
        }
    }
}

struct ShapePaintChip: View {
    let paint: ShapePaint
    var size: CGFloat = 20

    var body: some View {
        ZStack {
            switch paint {
            case .none:
                Rectangle().fill(Color.white)
                Path { p in p.move(to: CGPoint(x: size, y: 0)); p.addLine(to: CGPoint(x: 0, y: size)) }
                    .stroke(Color.red, lineWidth: 1.5)
            case .solid(let c):
                Rectangle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b))
            case .gradient(let g):
                GradientBar(stops: g.stops)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(0.45), lineWidth: 1))
    }
}

struct ShapePaintPicker: View {
    @Binding var paint: ShapePaint
    var gradients = true

    private static let swatches: [RGB] = [
        RGB(0, 0, 0), RGB(0.25, 0.25, 0.25), RGB(0.5, 0.5, 0.5), RGB(0.75, 0.75, 0.75), RGB(1, 1, 1),
        RGB(0.93, 0.11, 0.14), RGB(0.97, 0.58, 0.11), RGB(1, 0.87, 0.09), RGB(0.22, 0.71, 0.29), RGB(0.11, 0.62, 0.85),
        RGB(0.18, 0.21, 0.58), RGB(0.57, 0.15, 0.56), RGB(0.93, 0.36, 0.6), RGB(0.55, 0.38, 0.24), RGB(0.0, 0.5, 0.5),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                kind("No Color", symbol: "nosign", on: paint == .none) { paint = .none }
                kind("Solid Color", symbol: "square.fill", on: isSolid) { paint = .solid(paint.color ?? DocumentSession.shared.foreground) }
                if gradients {
                    kind("Gradient", symbol: "square.bottomhalf.filled", on: isGradient) {
                        var g = GradientFill()
                        g.stops = [GradientStop(0, paint.color ?? .black), GradientStop(1, .white)]; g.angle = 0
                        paint = .gradient(g)
                    }
                }
                Spacer()
            }
            switch paint {
            case .none:
                Text("No fill.").font(.caption).foregroundStyle(.secondary)
                swatchGrid
            case .solid(let c):
                HStack {
                    RGBWell(color: Binding(get: { c }, set: { paint = .solid($0) }))
                    Text(ShapeHex.string(c)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Spacer()
                    Button("Foreground") { paint = .solid(DocumentSession.shared.foreground) }.controlSize(.small)
                }
                swatchGrid
            case .gradient(let g):
                GradientBar(stops: g.reverse ? g.stops.reversed().map { GradientStop(1 - $0.location, $0.color) } : g.stops)
                HStack {
                    RGBWell(color: Binding(get: { g.stops[0].color }, set: { var n = g; n.stops[0].color = $0; paint = .gradient(n) }))
                    Spacer()
                    Picker("", selection: Binding(get: { g.style }, set: { var n = g; n.style = $0; paint = .gradient(n) })) {
                        ForEach(GradientStyle.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    .labelsHidden().controlSize(.small).fixedSize()
                    Spacer()
                    RGBWell(color: Binding(get: { g.stops[g.stops.count - 1].color }, set: { var n = g; n.stops[n.stops.count - 1].color = $0; paint = .gradient(n) }))
                }
                HStack {
                    Text("Angle").font(.caption).foregroundStyle(.secondary)
                    Slider(value: Binding(get: { g.angle }, set: { var n = g; n.angle = $0.rounded(); paint = .gradient(n) }), in: -180...180)
                        .controlSize(.small)
                    Text("\(Int(g.angle))°").font(.caption.monospacedDigit()).frame(width: 34, alignment: .trailing)
                }
                Toggle("Reverse", isOn: Binding(get: { g.reverse }, set: { var n = g; n.reverse = $0; paint = .gradient(n) }))
                    .controlSize(.small)
            }
        }
    }

    private var isSolid: Bool { if case .solid = paint { return true }; return false }
    private var isGradient: Bool { if case .gradient = paint { return true }; return false }

    private var swatchGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(18), spacing: 4), count: 10), spacing: 4) {
            ForEach(Array(Self.swatches.enumerated()), id: \.offset) { _, c in
                Button { paint = .solid(c) } label: {
                    Rectangle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b)).frame(width: 18, height: 18)
                        .overlay(Rectangle().stroke(Color.white.opacity(0.3), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func kind(_ help: String, symbol: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 26, height: 22)
                .background(on ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Photoshop's stroke type: solid / dashed / dotted, Align, Caps and Corners.
struct ShapeStrokeTypeMenu: View {
    @Binding var align: StrokeAlignment
    @Binding var cap: StrokeCap
    @Binding var join: StrokeJoin
    @Binding var dash: [Double]

    var body: some View {
        Menu {
            Picker("Type", selection: Binding(get: { dashKind }, set: { k in
                dash = k == 1 ? ShapeGeometry.dashed : k == 2 ? ShapeGeometry.dotted : []
                if k == 2 { cap = .round }
            })) {
                Text("Solid").tag(0); Text("Dashed").tag(1); Text("Dotted").tag(2)
            }
            Picker("Align", selection: $align) {
                Text("Inside").tag(StrokeAlignment.inside); Text("Center").tag(StrokeAlignment.center); Text("Outside").tag(StrokeAlignment.outside)
            }
            Picker("Caps", selection: $cap) {
                Text("Butt").tag(StrokeCap.butt); Text("Round").tag(StrokeCap.round); Text("Square").tag(StrokeCap.square)
            }
            Picker("Corners", selection: $join) {
                Text("Miter").tag(StrokeJoin.miter); Text("Round").tag(StrokeJoin.round); Text("Bevel").tag(StrokeJoin.bevel)
            }
        } label: {
            HStack(spacing: 3) {
                StrokeTypeGlyph(dash: dash).frame(width: 28, height: 10)
                Text(align.rawValue.capitalized).foregroundStyle(.secondary)
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Stroke type: solid, dashed or dotted; align inside, centre or outside the path; caps and corners")
    }

    private var dashKind: Int { dash.isEmpty ? 0 : dash.first == 0 ? 2 : 1 }
}

struct StrokeTypeGlyph: View {
    let dash: [Double]
    var body: some View {
        Canvas { ctx, s in
            var p = Path(); p.move(to: CGPoint(x: 0, y: s.height / 2)); p.addLine(to: CGPoint(x: s.width, y: s.height / 2))
            let lw: CGFloat = 2
            let style = StrokeStyle(lineWidth: lw, lineCap: dash.first == 0 ? .round : .butt, dash: dash.map { max(CGFloat($0) * lw, 0.01) })
            ctx.stroke(p, with: .color(.primary), style: style)
        }
    }
}
