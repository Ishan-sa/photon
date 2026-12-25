import AppKit
import PhotonCore
import SwiftUI

/// Settings for the selected adjustment layer and its mask.
struct LayerProperties: View {
    @Bindable var model: LibraryModel
    let layer: Layer

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelSection(title: layer.adjustment.kind.label, reset: {
                model.updateLayer(layer.id) { $0.adjustment = $0.adjustment.kind.defaultAdjustment }
            }) {
                TextField("Name", text: Binding(get: { layer.name }, set: { n in model.updateLayer(layer.id) { $0.name = n } }))
                    .textFieldStyle(.roundedBorder).controlSize(.small)
                AdjustmentEditor(adjustment: Binding(get: { layer.adjustment }, set: { v in model.editLayer(layer.id) { $0.adjustment = v } }),
                                 gesture: .library(model))
            }
            MaskSection(model: model, layer: layer)
        }
    }
}

extension LibraryModel {
    /// Edits a layer live during a gesture (one undo step for the whole drag), or as its own undo step otherwise.
    func editLayer(_ id: UUID, _ body: (inout Layer) -> Void) {
        if isChanging { updateLayerLive(id, body) } else { updateLayer(id, body) }
    }
}

// MARK: - Edit gestures

/// The start and end of a continuous edit (a slider or curve drag, a typed value), so the whole
/// edit becomes one undo step. Lightroom mode records on `LibraryModel`, Photoshop mode on the
/// document's History; the editors below work with either.
struct EditGesture {
    var begin: @MainActor () -> Void
    var end: @MainActor () -> Void

    @MainActor static func library(_ model: LibraryModel) -> EditGesture {
        EditGesture(begin: { model.beginChange() }, end: { model.endChange() })
    }
}

/// A slider is being dragged and shows its own value: the document's other views needn't be
/// rebuilt at every step (`DocumentModel.live`), which made the drag jerk.
@MainActor enum PanelsWait { static var isOn = false }

/// `ParamSlider` for any `EditGesture`: a value row (double-click the title to reset, type a
/// value) over a slider, one undo step per drag.
struct GestureSlider: View {
    let gesture: EditGesture
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    var step: Double = 1
    var decimals = 0
    var defaultValue: Double = 0
    var suffix = ""
    /// The value while it's dragged (`PanelsWait`).
    @State private var dragged: Double?

    private var shown: Double { dragged ?? value.wrappedValue }

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title).font(.callout)
                    .onTapGesture(count: 2) { gesture.begin(); value.wrappedValue = defaultValue; gesture.end() }
                    .help("Double-click the name or the slider to reset")
                Spacer()
                TextField("", value: Binding(get: { shown }, set: { v in
                    gesture.begin(); value.wrappedValue = min(max(v, range.lowerBound), range.upperBound); gesture.end()
                }), format: .number.precision(.fractionLength(decimals)))
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.plain)
                .font(.callout.monospacedDigit())
                .frame(width: 52)
                .foregroundStyle(shown == defaultValue ? .secondary : .primary)
                if !suffix.isEmpty { Text(suffix).font(.caption).foregroundStyle(.secondary) }
            }
            Slider(value: Binding(get: { shown }, set: { v in
                guard abs(v - shown) > 1e-9 else { return }   // a layout echo, not a move
                let n = (v / step).rounded() * step
                if PanelsWait.isOn { dragged = n }
                value.wrappedValue = n
            }),
                   in: range) { editing in
                PanelsWait.isOn = editing
                if editing { gesture.begin() } else { gesture.end(); dragged = nil }
            }
                .controlSize(.small)
                .resetsOnDoubleClick { gesture.begin(); value.wrappedValue = defaultValue; gesture.end() }
        }
        .onDisappear { if dragged != nil { PanelsWait.isOn = false } }
    }
}

// MARK: - Per-adjustment controls

/// The controls for one adjustment, bound to it. Lightroom's Layer Properties and Photoshop
/// mode's Properties both use it.
struct AdjustmentEditor: View {
    let adjustment: Binding<Adjustment>
    let gesture: EditGesture
    /// A Grayscale document's adjustment has one channel.
    var gray = false
    /// A CMYK document's has Cyan, Magenta, Yellow and Black.
    var ink = false
    /// A Lab document's has Lightness, a and b, and no composite.
    var lab = false
    @State private var channel = 0
    @State private var tone = 1
    @State private var range = AdjustmentEditor.firstRange
    /// Hue/Saturation's range when the panel opens: Master, except in a run of its suite.
    static var firstRange = -1

    /// Binding to the adjustment's parameters.
    private func bind<T>(_ value: T, _ wrap: @escaping (T) -> Adjustment) -> Binding<T> {
        let a = adjustment
        return Binding(get: { value }, set: { v in a.wrappedValue = wrap(v) })
    }

    private func slider(_ title: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, step: Double = 1,
                        decimals: Int = 0, def: Double = 0) -> some View {
        GestureSlider(gesture: gesture, title: title, value: v, range: range, step: step, decimals: decimals, defaultValue: def)
    }

    var body: some View {
        switch adjustment.wrappedValue {
        case .brightnessContrast(let p):
            let b = bind(p) { .brightnessContrast($0) }
            slider("Brightness", b.brightness, p.legacy ? -100...100 : -150...150)
            slider("Contrast", b.contrast, p.legacy ? -100...100 : -50...100)
            Toggle("Use Legacy", isOn: Binding(get: { p.legacy }, set: { on in
                gesture.begin()
                b.wrappedValue.legacy = on
                b.wrappedValue.brightness = min(max(p.brightness, on ? -100 : -150), on ? 100 : 150)
                b.wrappedValue.contrast = min(max(p.contrast, on ? -100 : -50), 100)
                gesture.end()
            }))
            .controlSize(.small)
            .help("Photoshop's old way: every level moves by the same amount and clips at black and white")

        case .levels(let p):
            let b = bind(p) { .levels($0) }
            channelPicker(channelNames)
            let black = Binding(get: { p.black ?? LevelsChannel() }, set: { b.wrappedValue.black = $0 == LevelsChannel() ? nil : $0 })
            let ch: Binding<LevelsChannel> = [b.rgb, b.red, b.green, b.blue, black][gray ? 0 : min(channel, channelNames.count - 1) + (lab ? 1 : 0)]
            slider("Input Black", ch.inBlack, 0...253)
            slider("Midtones (gamma)", ch.gamma, 0.1...9.99, step: 0.01, decimals: 2, def: 1)
            slider("Input White", ch.inWhite, 2...255, def: 255)
            slider("Output Black", ch.outBlack, 0...255)
            slider("Output White", ch.outWhite, 0...255, def: 255)

        case .curves(let p):
            let b = bind(p) { .curves($0) }
            channelPicker(channelNames)
            let black = Binding(get: { p.black ?? Curves.identity }, set: { b.wrappedValue.black = $0 == Curves.identity ? nil : $0 })
            let i = gray ? 0 : min(channel, channelNames.count - 1) + (lab ? 1 : 0)
            let ch: Binding<[CurvePoint]> = [b.rgb, b.red, b.green, b.blue, black][i]
            CurveEditor(gesture: gesture, points: ch, tint: (lab ? [Color.white, .white, .pink, .yellow] : ink ? [Color.white, .cyan, .pink, .yellow, .gray] : [Color.white, .red, .green, .blue])[i])
            Text("Click to add a point, drag to shape, drag a point off the box to remove it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

        case .exposure(let p):
            let b = bind(p) { .exposure($0) }
            slider("Exposure", b.exposure, -5...5, step: 0.01, decimals: 2)
            slider("Offset", b.offset, -0.5...0.5, step: 0.001, decimals: 3)
            slider("Gamma", b.gamma, 0.1...3, step: 0.01, decimals: 2, def: 1)

        case .vibrance(let p):
            let b = bind(p) { .vibrance($0) }
            slider("Vibrance", b.vibrance, -100...100)
            slider("Saturation", b.saturation, -100...100)

        case .hueSaturation(let p):
            let b = bind(p) { .hueSaturation($0) }
            Picker("", selection: $range) {
                Text("Master").tag(-1)
                ForEach(ColorRange.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
            .labelsHidden().controlSize(.small).disabled(p.colorize)
            let s: Binding<HSLShift> = range < 0 || p.colorize ? b.master : b.ranges[range]
            slider("Hue", s.hue, p.colorize ? 0...360 : -180...180)
            slider("Saturation", s.saturation, p.colorize ? 0...100 : -100...100)
            slider("Lightness", s.lightness, -100...100)
            Toggle("Colorize", isOn: b.colorize).controlSize(.small)
            HueRangeStrip(gesture: gesture, value: b, range: range < 0 || p.colorize ? nil : range)
            HueEyedroppers(range: range < 0 || p.colorize ? nil : range)

        case .colorBalance(let p):
            let b = bind(p) { .colorBalance($0) }
            FitSegmented(selection: $tone, labels: ["Shadows", "Midtones", "Highlights"], short: ["Shadows", "Mids", "Lights"])
            let t: Binding<[Double]> = [b.shadows, b.midtones, b.highlights][tone]
            slider("Cyan ↔ Red", t[0], -100...100)
            slider("Magenta ↔ Green", t[1], -100...100)
            slider("Yellow ↔ Blue", t[2], -100...100)
            Toggle("Preserve Luminosity", isOn: b.preserveLuminosity).controlSize(.small)

        case .blackWhite(let p):
            let b = bind(p) { .blackWhite($0) }
            let defaults = BlackWhite().weights
            ForEach(ColorRange.allCases, id: \.rawValue) { r in
                slider(r.label, b.weights[r.rawValue], -200...300, def: defaults[r.rawValue])
            }
            HStack {
                Toggle("Tint", isOn: b.tint).controlSize(.small)
                Spacer()
                RGBWell(color: b.tintColor).disabled(!p.tint)
            }

        case .photoFilter(let p):
            let b = bind(p) { .photoFilter($0) }
            HStack {
                Text("Filter colour").font(.callout)
                Spacer()
                Menu("Presets") {
                    Button("Warming (85)") { b.wrappedValue.color = RGB(0.93, 0.54, 0.1) }
                    Button("Warming (81)") { b.wrappedValue.color = RGB(0.92, 0.69, 0.1) }
                    Button("Cooling (80)") { b.wrappedValue.color = RGB(0, 0.43, 1) }
                    Button("Cooling (82)") { b.wrappedValue.color = RGB(0, 0.71, 1) }
                    Button("Sepia") { b.wrappedValue.color = RGB(0.67, 0.48, 0.02) }
                }
                .controlSize(.small).fixedSize()
                RGBWell(color: b.color)
            }
            slider("Density", b.density, 0...100, def: 25)
            Toggle("Preserve Luminosity", isOn: b.preserveLuminosity).controlSize(.small)

        case .channelMixer(let p) where ink:
            let b = bind(p) { .channelMixer($0) }, names = ["Cyan", "Magenta", "Yellow", "Black"]
            channelPicker(p.monochrome ? ["Black"] : names)
            let o = p.monochrome ? 3 : min(channel, 3), rows = p.inkRows
            ForEach(0..<5, id: \.self) { i in
                slider(i < 4 ? names[i] : "Constant", Binding(get: { rows[o][i] }, set: { v in
                    var q = p, r = rows
                    if p.monochrome, let kept = p.inks { r = kept }
                    r[o][i] = v; q.inks = r
                    b.wrappedValue = q
                }), -200...200, def: i == o ? 100 : 0)
            }
            Toggle("Monochrome", isOn: b.monochrome).controlSize(.small)

        case .channelMixer(let p):
            let b = bind(p) { .channelMixer($0) }
            channelPicker(p.monochrome ? ["Gray"] : ["Red", "Green", "Blue"])
            let row: Binding<[Double]> = p.monochrome ? b.red : [b.red, b.green, b.blue][min(channel, 2)]
            slider("Red", row[0], -200...200, def: p.monochrome || channel == 0 ? 100 : 0)
            slider("Green", row[1], -200...200, def: !p.monochrome && channel == 1 ? 100 : 0)
            slider("Blue", row[2], -200...200, def: !p.monochrome && channel == 2 ? 100 : 0)
            slider("Constant", row[3], -200...200)
            Toggle("Monochrome", isOn: Binding(get: { p.monochrome }, set: { v in
                var q = p; q.monochrome = v
                if v { q.red = [40, 40, 20, 0] }
                b.wrappedValue = q
            })).controlSize(.small)

        case .selectiveColor(let p):
            let b = bind(p) { .selectiveColor($0) }
            Picker("", selection: Binding(get: { max(range, 0) }, set: { range = $0 })) {
                ForEach(Array(SelectiveColor.targets.enumerated()), id: \.offset) { i, n in Text(n).tag(i) }
            }
            .labelsHidden().controlSize(.small)
            let t: Binding<[Double]> = b.cmyk[max(range, 0)]
            slider("Cyan", t[0], -100...100)
            slider("Magenta", t[1], -100...100)
            slider("Yellow", t[2], -100...100)
            slider("Black", t[3], -100...100)
            Picker("", selection: b.absolute) { Text("Relative").tag(false); Text("Absolute").tag(true) }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)

        case .colorLookup:
            Text("Color Lookup works in Compose documents.").font(.caption).foregroundStyle(.secondary)

        case .invert:
            Text("Inverts the colours below this layer.").font(.caption).foregroundStyle(.secondary)

        case .posterize(let levels):
            slider("Levels", bind(levels) { .posterize(levels: $0) }, 2...255, def: 4)

        case .threshold(let level):
            slider("Threshold Level", bind(level) { .threshold(level: $0) }, 1...255, def: 128)

        case .gradientMap(let p):
            let b = bind(p) { .gradientMap($0) }
            GradientBar(stops: p.stops)
            HStack {
                Text("Shadows").font(.callout); RGBWell(color: b.stops[0].color)
                Spacer()
                Text("Highlights").font(.callout); RGBWell(color: b.stops[p.stops.count - 1].color)
            }
            Toggle("Reverse", isOn: b.reverse).controlSize(.small)

        case .develop(let p):
            let b = bind(p) { .develop($0) }
            LightControls(gesture: gesture, light: b.light)

        case .retouch(let r):
            let heals = r.strokes.filter(\.heal).count
            Text("\(r.strokes.count - heals) clone and \(heals) heal stroke\(heals == 1 ? "" : "s").")
                .font(.callout)
            Text("Clone Stamp (S) and Healing Brush (J): ⌥-click where to copy from, then paint. With no source set, the Healing Brush picks one itself.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Undo Last Stroke") { bind(r) { .retouch($0) }.wrappedValue.strokes.removeLast() }
                    .disabled(r.strokes.isEmpty)
                Button("Clear") { bind(r) { .retouch($0) }.wrappedValue.strokes = [] }.disabled(r.strokes.isEmpty)
            }
            .controlSize(.small)
        case .solidColor(let c):
            HStack {
                Text("Fill colour").font(.callout)
                Spacer()
                RGBWell(color: bind(c) { .solidColor($0) })
            }
            Text("Tip: lower the opacity or change the blend mode, then mask it.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var channelNames: [String] {
        gray ? ["Gray"] : lab ? ["Lightness", "a", "b"] : ink ? ["CMYK", "Cyan", "Magenta", "Yellow", "Black"] : ["RGB", "Red", "Green", "Blue"]
    }

    private func channelPicker(_ names: [String]) -> some View {
        FitSegmented(selection: Binding(get: { min(channel, names.count - 1) }, set: { channel = $0 }), labels: names)
    }
}

/// The Basic sliders, bound to any LightParams (Develop or a Light & Color layer).
struct LightControls: View {
    let gesture: EditGesture
    let light: Binding<LightParams>

    init(gesture: EditGesture, light: Binding<LightParams>) { self.gesture = gesture; self.light = light }
    init(model: LibraryModel, light: Binding<LightParams>) { self.init(gesture: .library(model), light: light) }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                        step: Double = 1, decimals: Int = 0) -> GestureSlider {
        GestureSlider(gesture: gesture, title: title, value: value, range: range, step: step, decimals: decimals)
    }

    var body: some View {
        slider("Temperature", value: light.temperature, range: -100...100)
        slider("Tint", value: light.tint, range: -100...100)
        Divider()
        slider("Exposure", value: light.exposure, range: -5...5, step: 0.05, decimals: 2)
        slider("Contrast", value: light.contrast, range: -100...100)
        slider("Highlights", value: light.highlights, range: -100...100)
        slider("Shadows", value: light.shadows, range: -100...100)
        slider("Whites", value: light.whites, range: -100...100)
        slider("Blacks", value: light.blacks, range: -100...100)
        Divider()
        slider("Texture", value: light.texture, range: -100...100)
        slider("Clarity", value: light.clarity, range: -100...100)
        slider("Dehaze", value: light.dehaze, range: -100...100)
        Divider()
        slider("Vibrance", value: light.vibrance, range: -100...100)
        slider("Saturation", value: light.saturation, range: -100...100)
    }
}

/// sRGB colour well (one undo step per pick).
struct RGBPicker: View {
    @Bindable var model: LibraryModel
    let color: Binding<RGB>

    var body: some View { RGBWell(color: color) }
}

/// An sRGB colour well bound to an `RGB`.
struct RGBWell: View {
    let color: Binding<RGB>

    var body: some View {
        ColorPicker("", selection: Binding(get: {
            Color(.sRGB, red: color.wrappedValue.r, green: color.wrappedValue.g, blue: color.wrappedValue.b)
        }, set: { c in
            let ns = NSColor(c).usingColorSpace(.sRGB) ?? .gray
            color.wrappedValue = RGB(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
        }), supportsOpacity: false)
        .labelsHidden()
    }
}

struct GradientBar: View {
    let stops: [GradientStop]
    var body: some View {
        LinearGradient(stops: stops.map { .init(color: Color(.sRGB, red: $0.color.r, green: $0.color.g, blue: $0.color.b), location: $0.location) },
                       startPoint: .leading, endPoint: .trailing)
            .frame(height: 16)
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

// MARK: - Curves

/// Photoshop-style curve: click adds a point, drag moves it, dragging off the box removes it.
/// In Photos mode, Lightroom's too: a double-click deletes a point, ⌥-drag moves it finely, and the
/// right-click menu has Delete Control Point, Flatten Curve and the Point Curve presets.
struct CurveEditor: View {
    let gesture: EditGesture
    let points: Binding<[CurvePoint]>
    var tint: Color = .white
    @State private var dragging: Int?
    /// The pointer at the last drag event (⌥ moves the point by a quarter of each step).
    @State private var lastLocation: CGPoint?
    /// A double-click deleted a point: the rest of that press does nothing.
    @State private var consumed = false

    private var lightroom: Bool { WorkspaceController.shared.mode == .lightroom }

    init(gesture: EditGesture, points: Binding<[CurvePoint]>, tint: Color = .white) {
        self.gesture = gesture; self.points = points; self.tint = tint
    }
    init(model: LibraryModel, points: Binding<[CurvePoint]>, tint: Color = .white) {
        self.init(gesture: .library(model), points: points, tint: tint)
    }

    var body: some View {
        GeometryReader { geo in
            let side = geo.size.width
            Canvas { ctx, size in
                let s = size.width
                ctx.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(Color(white: 0.1)))
                var grid = Path()
                for i in 1..<4 {
                    let f = s * CGFloat(i) / 4
                    grid.move(to: CGPoint(x: f, y: 0)); grid.addLine(to: CGPoint(x: f, y: s))
                    grid.move(to: CGPoint(x: 0, y: f)); grid.addLine(to: CGPoint(x: s, y: f))
                }
                ctx.stroke(grid, with: .color(.white.opacity(0.12)), lineWidth: 0.5)
                var diag = Path(); diag.move(to: CGPoint(x: 0, y: s)); diag.addLine(to: CGPoint(x: s, y: 0))
                ctx.stroke(diag, with: .color(.white.opacity(0.2)), lineWidth: 0.5)
                let f = LUT.curve(points.wrappedValue)
                var curve = Path()
                for i in 0...120 {
                    let x = Double(i) / 120
                    let p = CGPoint(x: CGFloat(x) * s, y: (1 - CGFloat(min(max(f(x), 0), 1))) * s)
                    i == 0 ? curve.move(to: p) : curve.addLine(to: p)
                }
                ctx.stroke(curve, with: .color(tint), lineWidth: 1.5)
                for (i, p) in points.wrappedValue.enumerated() {
                    let c = view(p, s)
                    let r: CGFloat = i == dragging ? 5 : 4
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(tint))
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(.black), lineWidth: 1)
                }
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in drag(v, side: side) }
                .onEnded { _ in
                    dragging = nil; lastLocation = nil
                    if consumed { consumed = false } else { gesture.end() }
                })
            .overlay { if lightroom { ContextMenuCatcher { p in menu(at: p, side: side) } } }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    /// Lightroom's right-click on the curve.
    func menu(at p: CGPoint, side: Double) -> [LRMenuItem] {
        let pts = points.wrappedValue.sorted { $0.x < $1.x }
        var items: [LRMenuItem] = []
        if let i = CurveEditing.pointIndex(near: p, in: pts, side: side), CurveEditing.canRemove(i, from: pts) {
            items += [.action("Delete Control Point") { set(CurveEditing.removing(i, from: pts)) }, .divider]
        }
        items.append(.action("Flatten Curve", enabled: !ToneCurve.isIdentity(pts)) { set(CurveEditing.linear) })
        items.append(.divider)
        let current = CurveEditing.presetName(pts)
        items += CurveEditing.presets.map { preset in .action(preset.name, checked: current == preset.name) { set(preset.points) } }
        return items
    }

    /// A one-step change to the points (a menu command).
    private func set(_ pts: [CurvePoint]) {
        gesture.begin()
        points.wrappedValue = pts
        gesture.end()
    }

    private func view(_ p: CurvePoint, _ s: CGFloat) -> CGPoint {
        CGPoint(x: CGFloat(p.x / 255) * s, y: (1 - CGFloat(p.y / 255)) * s)
    }

    private func drag(_ v: DragGesture.Value, side s: CGFloat) {
        if consumed { return }
        var pts = points.wrappedValue.sorted { $0.x < $1.x }
        if dragging == nil, lightroom, NSApp.currentEvent?.clickCount == 2,
           let i = CurveEditing.pointIndex(near: v.startLocation, in: pts, side: s), CurveEditing.canRemove(i, from: pts) {
            // Lightroom: a double-click on a point deletes it
            consumed = true
            set(CurveEditing.removing(i, from: pts))
            return
        }
        if dragging == nil {
            gesture.begin()
            if let i = pts.indices.min(by: { hypot(view(pts[$0], s).x - v.startLocation.x, view(pts[$0], s).y - v.startLocation.y)
                < hypot(view(pts[$1], s).x - v.startLocation.x, view(pts[$1], s).y - v.startLocation.y) }),
               hypot(view(pts[i], s).x - v.startLocation.x, view(pts[i], s).y - v.startLocation.y) < 10 {
                dragging = i
            } else {
                let x = min(max(Double(v.startLocation.x / s) * 255, 0), 255)
                let y = LUT.curve(pts)(x / 255) * 255
                pts.append(CurvePoint(x, y))
                pts.sort { $0.x < $1.x }
                dragging = pts.firstIndex { $0.x == x }
            }
        }
        guard let i = dragging, i < pts.count else { return }
        let outside = v.location.y < -24 || v.location.y > s + 24 || v.location.x < -24 || v.location.x > s + 24
        if outside && i != 0 && i != pts.count - 1 && pts.count > 2 {
            pts.remove(at: i)
            dragging = nil
            points.wrappedValue = pts
            return
        }
        let lo = i > 0 ? pts[i - 1].x + 1 : 0, hi = i < pts.count - 1 ? pts[i + 1].x - 1 : 255
        let fine = (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.option)
        if fine, let last = lastLocation {
            // ⌥-drag: a quarter of the pointer's movement, for fine adjustments
            let p = CurveEditing.fineMove(pts[i], by: CGSize(width: v.location.x - last.x, height: v.location.y - last.y), side: s)
            pts[i].x = min(max(p.x, lo), hi)
            pts[i].y = min(max(p.y, 0), 255)
        } else if !fine {
            pts[i].x = min(max(Double(v.location.x / s) * 255, lo), hi)
            pts[i].y = min(max((1 - Double(v.location.y / s)) * 255, 0), 255)
        }
        lastLocation = v.location
        points.wrappedValue = pts
    }
}

// MARK: - Mask

private struct MaskSection: View {
    @Bindable var model: LibraryModel
    let layer: Layer

    var body: some View {
        PanelSection(title: "Mask", reset: layer.mask == nil ? nil : { model.removeMask(layer.id) }) {
            if let mask = layer.mask {
                let b = Binding<Mask>(get: { mask }, set: { m in model.editLayer(layer.id) { $0.mask = m } })
                HStack {
                    AIMaskMenu(model: model, layerID: layer.id, adds: true).controlSize(.small)
                    Toggle("Invert", isOn: b.invert).controlSize(.small)
                    Spacer()
                    Toggle("Overlay", isOn: $model.showMaskOverlay).controlSize(.small)
                }
                ParamSlider(model: model, title: "Density", value: Binding(get: { mask.density * 100 }, set: { b.wrappedValue.density = $0 / 100 }),
                            range: 0...100, defaultValue: 100, suffix: "%")
                Text(mask.base >= 1 ? "Starts revealed (white)" : "Starts hidden (black)").font(.caption).foregroundStyle(.secondary)
                ForEach(Array(mask.items.enumerated()), id: \.offset) { i, item in
                    MaskItemRow(model: model, mask: b, index: i, item: item)
                }
            } else {
                Text("No mask: the layer applies everywhere. Paint with the brush (B), drag a gradient (G / M), or start from a selection.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    AIMaskMenu(model: model, layerID: layer.id, adds: false)
                    Button("Hide All") { model.setMask(layer.id) { $0 = Mask(base: 0) } }
                }
                .controlSize(.small)
            }
        }
    }
}

private struct MaskItemRow: View {
    @Bindable var model: LibraryModel
    let mask: Binding<Mask>
    let index: Int
    let item: MaskItem

    private var title: String {
        item.erases ? "Eraser stroke" : item.op == .add && item.inverted ? "\(name), inverted" : name
    }

    private var name: String {
        switch item.shape {
        case .stroke: "Brush stroke"
        case .linear: "Linear gradient"
        case .radial: "Radial gradient"
        case .subject: "Subject"
        case .luminance: "Luminance range"
        case .colorRange: "Color range"
        case .sky: "Sky"
        case .background: "Background"
        case .people(let p): p.parts == [.body] ? "People" : "People: " + p.parts.map(\.rawValue).joined(separator: ", ")
        case .object: "Object"
        case .path: "Selection"
        case .raster: "Frozen mask"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Group {
                    if item.intersects { Image(systemName: "circle.lefthalf.filled").resizable() }
                    else { Circle().fill(item.op == .add ? Color.white : .black).overlay(Circle().stroke(.gray, lineWidth: 1)) }
                }
                .frame(width: 10, height: 10)
                .help(item.intersects ? "Intersects: only what's in it too stays" : item.op == .add ? "Reveals" : "Hides")
                Text(title).font(.callout)
                Spacer()
                Menu {
                    ForEach([SelectionOp.add, .subtract, .intersect], id: \.self) { j in
                        Toggle(j.rawValue.capitalized, isOn: Binding(get: { item.join == j }, set: { _ in mask.wrappedValue.items[index].join = j }))
                    }
                    Divider()
                    Button("Invert") { mask.wrappedValue.items[index].inverted.toggle() }
                } label: { Image(systemName: "plusminus") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(item.erases)
                    .help("Add, subtract, intersect or invert this part of the mask")
                Button { mask.wrappedValue.items.remove(at: index) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Remove")
            }
            if case .luminance(let lo, let hi, let feather) = item.shape {
                let set = { (l: Double, h: Double, f: Double) in mask.wrappedValue.items[index].shape = .luminance(lo: l, hi: h, feather: f) }
                ParamSlider(model: model, title: "From", value: Binding(get: { lo * 100 }, set: { set($0 / 100, hi, feather) }), range: 0...100)
                ParamSlider(model: model, title: "To", value: Binding(get: { hi * 100 }, set: { set(lo, $0 / 100, feather) }), range: 0...100, defaultValue: 100)
                ParamSlider(model: model, title: "Smoothness", value: Binding(get: { feather * 100 }, set: { set(lo, hi, $0 / 100) }), range: 0...100, defaultValue: 30)
            }
            if case .colorRange(let c, let r) = item.shape {
                ParamSlider(model: model, title: "Range", value: Binding(get: { r * 100 }, set: {
                    mask.wrappedValue.items[index].shape = .colorRange(color: c, range: $0 / 100) }), range: 1...100, defaultValue: 30)
            }
            if case .radial(let cx, let cy, let rx, let ry, let f) = item.shape {
                ParamSlider(model: model, title: "Feather", value: Binding(get: { f * 100 }, set: {
                    mask.wrappedValue.items[index].shape = .radial(cx: cx, cy: cy, rx: rx, ry: ry, feather: $0 / 100) }), range: 0...100, defaultValue: 50)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Select ▾: Subject, Sky, Background, People…, Object. On a layer that already has a mask the
/// menu offers Add, Subtract and Intersect versions too; otherwise a pick starts a fresh mask.
struct AIMaskMenu: View {
    @Bindable var model: LibraryModel
    let layerID: UUID
    let adds: Bool

    var body: some View {
        Menu("Select") {
            AIMaskItems(model: model, layerID: layerID, join: nil)
            if adds {
                Divider()
                Menu("Add to Mask") { AIMaskItems(model: model, layerID: layerID, join: .add) }
                Menu("Subtract from Mask") { AIMaskItems(model: model, layerID: layerID, join: .subtract) }
                Menu("Intersect Mask With") { IntersectMaskItems(model: model, layerID: layerID) }
            }
        }
        .fixedSize()
        .help("Start the mask from an AI selection")
    }
}

/// What Select, Add to Mask and Subtract from Mask offer.
private struct AIMaskItems: View {
    let model: LibraryModel
    let layerID: UUID
    /// nil: a fresh mask.
    let join: SelectionOp?

    var body: some View {
        Button("Subject") { model.selectSubject(join, layer: layerID) }
        Button("Sky") { model.selectSky(join, layer: layerID) }
        Button("Background") { model.selectBackground(join, layer: layerID) }
        Button("People…") { model.peopleSheetJoin = join ?? .replace; model.peopleSheetLayer = layerID }
        Button("Object…") { model.beginSelectObject(join, layer: layerID) }
    }
}

/// Lightroom's Intersect Mask With: the mask stays only where the pick is too.
struct IntersectMaskItems: View {
    let model: LibraryModel
    let layerID: UUID

    var body: some View {
        ForEach(Array(MaskIntersections.groups(model, layerID).enumerated()), id: \.offset) { i, group in
            if i > 0 { Divider() }
            ForEach(group, id: \.title) { pick in Button(pick.title, action: pick.run) }
        }
    }
}

/// The picks, for the panels' menus and the right-click ones.
@MainActor enum MaskIntersections {
    static func groups(_ m: LibraryModel, _ id: UUID) -> [[(title: String, run: @MainActor () -> Void)]] {
        [
            [("Select Subject", { m.selectSubject(.intersect, layer: id) }),
             ("Select Sky", { m.selectSky(.intersect, layer: id) }),
             ("Select Background", { m.selectBackground(.intersect, layer: id) }),
             ("Select People…", { m.peopleSheetJoin = .intersect; m.peopleSheetLayer = id }),
             ("Select Object…", { m.beginSelectObject(.intersect, layer: id) })],
            [("Brush", { m.intersectMask(id, with: .brush) }),
             ("Linear Gradient", { m.intersectMask(id, with: .gradient) }),
             ("Radial Gradient", { m.intersectMask(id, with: .radial) })],
            [("Color Range", { m.intersectMask(id, with: .eyedropper) }),
             ("Luminance Range", { m.selectedLayerID = id; m.setMask(id) { $0.combine(.intersect, .luminance(lo: 0.6, hi: 1, feather: 0.3)) } })],
        ]
    }
}
