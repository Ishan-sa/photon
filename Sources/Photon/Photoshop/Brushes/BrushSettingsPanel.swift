import AppKit
import PhotonCore
import SwiftUI

// Window ▸ Brush Settings (F5): the sections of Photoshop's panel with their ticks and locks, the open
// section's controls, and the brush's stroke along the bottom. Wide enough (a floating panel, a wide
// dock) the sections are beside the controls, as in Photoshop; in a dock they're above them.

@MainActor @Observable final class BrushSettingsPanelModel {
    static let shared = BrushSettingsPanelModel()
    var section = BrushSection.tip
}

struct BrushSettingsPanel: View {
    @Bindable var session: DocumentSession
    @Bindable private var ui = BrushSettingsPanelModel.shared
    @Bindable private var brushes = Brushes.shared
    @State private var naming = false
    @Environment(\.panelWidth) private var panelWidth

    var body: some View {
        PanelSection(title: "Brush Settings", accessory: AnyView(menu)) {
            let w = max((panelWidth.flatMap { $0 > 0 ? $0 : nil } ?? 324) - 24, 200)            // (the card is padded by 12)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Brushes") { WorkspaceController.shared.toggle(PanelID.brushes) }.controlSize(.small).help("Window ▸ Brushes")
                    Text(brushes.picked.map { $0.name + (brushes.isPicked ? "" : " (changed)") } ?? "").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                }
                if w > 420 {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(spacing: 0) { ForEach(BrushSection.allCases) { row($0) } }.frame(width: 150)
                        page(w - 162)
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 0) { ForEach(BrushSection.allCases) { row($0) } }
                    Divider()
                    page(w)
                }
                BrushPicture(brush: colourless(brushes.settings), width: w, height: 70)
                    .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("Brush stroke preview")
                    .suiteSpot("Brush preview")
                HStack(spacing: 9) {
                    Spacer()
                    PresetPanelButton(icon: "plus.square", help: "Create new brush") { naming = true }
                }
            }
            .font(.system(size: 11))
            .popover(isPresented: $naming) { NewBrushPrompt { naming = false } }
        }
    }

    /// (the preview is in grey, as Photoshop's)
    private func colourless(_ s: BrushSettings) -> BrushSettings { var s = s; s.color = nil; return s }

    private var menu: some View {
        PresetPanelMenu {
            Button("New Brush Preset…") { naming = true }
            Divider()
            Button("Clear Brush Controls") { brushes.clearControls() }
            Button("Reset All Locked Settings") { brushes.locked = [] }.disabled(brushes.locked.isEmpty)
            Divider()
            Button("Brushes") { WorkspaceController.shared.toggle(PanelID.brushes) }
        }
    }

    // MARK: The sections

    private func row(_ s: BrushSection) -> some View {
        let on = brushes.isOn(s), locked = brushes.locked.contains(s)
        return HStack(spacing: 5) {
            if s == .tip { Color.clear.frame(width: 14, height: 14) } else {
                Toggle("", isOn: Binding(get: { on }, set: { brushes.set(s, $0); if $0, s.hasPage { ui.section = s } }))
                    .labelsHidden().toggleStyle(.checkbox).controlSize(.small).frame(width: 14).suiteSpot(s.label + " on").accessibilityLabel(s.label)
            }
            Button {
                if !s.hasPage { brushes.set(s, !on); return }
                ui.section = s
                if !on { brushes.set(s, true) }
            } label: {
                Text(s.label).lineLimit(1).frame(maxWidth: .infinity, minHeight: 18, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).suiteSpot(s.label)
            Button { if locked { brushes.locked.remove(s) } else { brushes.locked.insert(s) } } label: {
                Image(systemName: locked ? "lock.fill" : "lock.open").font(.system(size: 9)).foregroundStyle(locked ? .primary : .tertiary)
                    .frame(width: 14, height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain).suiteSpot(s.label + " lock")
            .help(locked ? "Unlock: presets change \(s.label) again" : "Lock: \(s.label) stays as it is when another preset is picked")
        }
        .frame(height: 20).padding(.horizontal, 3)
        .background(ui.section == s && s.hasPage ? DocLayerRow.selection : .clear, in: RoundedRectangle(cornerRadius: 3))
    }

    // MARK: The pages

    @ViewBuilder private func page(_ w: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch ui.section {
            case .shape: ShapeDynamicsPage(v: part(\.shape, ShapeDynamics()))
            case .scatter: ScatteringPage(v: part(\.scatter, BrushScatter()))
            case .texture: TexturePage(v: part(\.texture, BrushTexture(PatternFill(.noise))))
            case .dual: DualBrushPage(v: part(\.dual, DualBrush(BrushTip())), width: w)
            case .color: ColorDynamicsPage(v: part(\.color, ColorDynamics()))
            case .transfer: TransferPage(v: part(\.transfer, BrushTransfer()))
            case .pose: BrushPosePage(v: part(\.pose, BrushPose()))
            default: TipShapePage(session: session, tip: Binding(get: { brushes.settings.tip }, set: { t in var s = brushes.settings; s.tip = t; brushes.settings = s }), width: w)
            }
        }
        .disabled(!brushes.isOn(ui.section))
        .opacity(brushes.isOn(ui.section) ? 1 : 0.45)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func part<T>(_ k: WritableKeyPath<BrushSettings, T?>, _ or: T) -> Binding<T> {
        Binding(get: { brushes.settings[keyPath: k] ?? or }, set: { v in var s = brushes.settings; s[keyPath: k] = v; brushes.settings = s })
    }
}

// MARK: - Rows

/// A slider with its name and a number to type. The binding is what the row shows.
struct BrushRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var unit = "%"
    /// Small values get most of the slider (Size, Spacing).
    var curved = false
    @FocusState private var focused: Bool
    @State private var text = ""

    private var span: Double { range.upperBound - range.lowerBound }
    private func format(_ v: Double) -> String { FieldStepping.format(v, decimals: 0, trim: true) }

    var body: some View {
        HStack(spacing: 6) {
            Text(title).lineLimit(1).minimumScaleFactor(0.85).frame(width: 96, alignment: .leading)
            Slider(value: Binding(get: { let t = (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / span; return curved ? cbrt(t) : t },
                                  set: { t in value = (range.lowerBound + (curved ? t * t * t : t) * span).rounded() }), in: 0...1)
                .controlSize(.mini).suiteSpot(title)
            TextField("", text: $text).textFieldStyle(.plain).multilineTextAlignment(.trailing).monospacedDigit().focused($focused)
                .onSubmit { submit(); focused = false }
                .onExitCommand { text = format(value); focused = false }
                .onChange(of: focused) { _, f in if !f { submit() } }
                .psArrowSteps(focused: focused) { up, shift in value = FieldStepping.arrow(value, up: up, shift: shift, in: range); text = format(value) }
                .padding(.horizontal, 4).frame(width: 40, height: 18)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
                .accessibilityLabel(title)
            Text(unit).foregroundStyle(.secondary).frame(width: 14, alignment: .leading)
        }
        .frame(height: 20)
        .onAppear { text = format(value) }
        .onChange(of: value) { _, v in if !focused { text = format(v) } }
    }

    private func submit() {
        guard text != format(value) else { return }
        guard let typed = FieldStepping.parse(text) else { text = format(value); return }
        value = FieldStepping.clamp(typed.rounded(), range)
        text = format(value)
    }
}

extension Binding where Value == Double {
    /// A fraction shown as a percentage.
    var percent: Binding<Double> { Binding(get: { (wrappedValue * 100).rounded() }, set: { wrappedValue = $0 / 100 }) }
}

/// Control: what drives the value, and Fade's steps.
struct BrushControlRow: View {
    @Binding var dynamic: BrushDynamic
    var choices = BrushControl.amounts

    var body: some View {
        HStack(spacing: 6) {
            Text("Control:").foregroundStyle(.secondary).frame(width: 96, alignment: .trailing)
            Picker("", selection: $dynamic.control) { ForEach(choices, id: \.self) { Text($0.label).tag($0) } }
                .labelsHidden().controlSize(.small).frame(maxWidth: 140)
            if dynamic.control == .fade {
                TextField("", value: Binding(get: { dynamic.fade }, set: { dynamic.fade = min(max($0, 1), 9999) }), format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 46).help("Over how many dabs it fades")
            }
            Spacer(minLength: 0)
        }
    }
}

private struct BrushTick: View {
    let title: String
    @Binding var on: Bool
    init(_ title: String, _ on: Binding<Bool>) { self.title = title; _on = on }
    var body: some View { Toggle(title, isOn: $on).toggleStyle(.checkbox).controlSize(.small).suiteSpot(title) }
}

private struct MixPicker: View {
    @Binding var mode: BrushMix
    var modes = BrushMix.allCases
    var body: some View {
        HStack(spacing: 6) {
            Text("Mode:").frame(width: 96, alignment: .leading)
            Picker("", selection: $mode) { ForEach(modes, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().controlSize(.small).frame(maxWidth: 140)
        }
    }
}

// MARK: - Pages

/// The tips to choose from: the two round ones, then every sampled one the presets have.
struct TipGrid: View {
    let sample: String?
    let width: CGFloat
    let pick: (BrushTip) -> Void
    @Bindable private var shelf = BrushShelf.shared

    private var tips: [BrushTip] {
        var seen: Set<String> = [], out = [BrushTip(diameter: 30, hardness: 0, spacing: 0.1), BrushTip(diameter: 30, hardness: 1, spacing: 0.1)]
        for p in shelf.sheet.all { for t in [p.brush.tip, p.brush.dual?.tip].compactMap({ $0 }) { if let s = t.sample, seen.insert(s).inserted { out.append(t) } } }
        return out
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 38, maximum: 38), spacing: 3)], alignment: .leading, spacing: 3) {
                ForEach(Array(tips.enumerated()), id: \.offset) { i, t in
                    Button { pick(t) } label: {
                        VStack(spacing: 0) {
                            BrushPicture(brush: BrushSettings(tip: BrushTip(diameter: t.diameter, hardness: t.hardness, sample: t.sample)), width: 26, height: 24, tip: true)
                            Text("\(Int(t.diameter.rounded()))").font(.system(size: 8)).foregroundStyle(.secondary)
                        }
                        .frame(width: 38, height: 38)
                        .background(Color(white: 0.16))
                        .overlay(Rectangle().strokeBorder(t.sample != nil && t.sample == sample ? Color.white : .white.opacity(0.08)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).suiteSpot("Tip \(i)")
                    .help(t.sample == nil ? (t.hardness < 0.5 ? "Soft Round" : "Hard Round") : "\(Int(t.diameter.rounded())) px")
                }
            }
            .padding(3)
        }
        .frame(width: width, height: 88)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 4))
    }
}

struct TipShapePage: View {
    @Bindable var session: DocumentSession
    @Binding var tip: BrushTip
    let width: CGFloat

    var body: some View {
        TipGrid(sample: tip.sample, width: width) { t in
            tip.sample = t.sample
            if t.sample == nil { tip.hardness = t.hardness } else { tip.diameter = t.diameter; tip.spacing = t.spacing ?? 0.25 }
        }
        BrushRow(title: "Size", value: $tip.diameter, range: 1...5000, unit: "px", curved: true)
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) { BrushTick("Flip X", $tip.flipX); BrushTick("Flip Y", $tip.flipY) }
            Spacer()
            TipDial(angle: $tip.angle, roundness: $tip.roundness).frame(width: 64, height: 64)
        }
        BrushRow(title: "Angle", value: $tip.angle, range: -180...180, unit: "°")
        BrushRow(title: "Roundness", value: Binding(get: { (tip.roundness * 100).rounded() }, set: { tip.roundness = max($0, 1) / 100 }), range: 1...100)
        BrushRow(title: "Hardness", value: $tip.hardness.percent, range: 0...100).disabled(tip.sample != nil).opacity(tip.sample == nil ? 1 : 0.45)
        HStack(spacing: 4) {
            Toggle("", isOn: Binding(get: { tip.spacing != nil }, set: { tip.spacing = $0 ? 0.25 : nil })).labelsHidden().toggleStyle(.checkbox).controlSize(.small)
                .suiteSpot("Spacing on").help("Off: dabs come as fast as the pointer moves")
            BrushRow(title: "Spacing", value: Binding(get: { ((tip.spacing ?? 0.25) * 100).rounded() }, set: { tip.spacing = max($0, 1) / 100 }), range: 1...1000, curved: true)
                .disabled(tip.spacing == nil).opacity(tip.spacing == nil ? 0.45 : 1)
        }
    }
}

/// Photoshop's crosshair: drag the arrow for the angle, a dot for the roundness.
struct TipDial: View {
    @Binding var angle: Double
    @Binding var roundness: Double
    @State private var onDot: Bool?

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height), c = CGPoint(x: g.size.width / 2, y: g.size.height / 2), r = s / 2 - 5
            let a = -angle * .pi / 180
            let dot = CGPoint(x: c.x + sin(a) * r * roundness, y: c.y - cos(a) * r * roundness)
            let other = CGPoint(x: 2 * c.x - dot.x, y: 2 * c.y - dot.y)
            let tip = CGPoint(x: c.x + cos(a) * (r + 3), y: c.y + sin(a) * (r + 3))
            ZStack {
                Path { p in p.move(to: CGPoint(x: c.x - r, y: c.y)); p.addLine(to: CGPoint(x: c.x + r, y: c.y)); p.move(to: CGPoint(x: c.x, y: c.y - r)); p.addLine(to: CGPoint(x: c.x, y: c.y + r)) }
                    .stroke(Color.white.opacity(0.18), lineWidth: 1)
                Ellipse().stroke(Color.white.opacity(0.8), lineWidth: 1).frame(width: 2 * r, height: 2 * r * roundness).rotationEffect(.radians(a)).position(c)
                Path { p in
                    p.move(to: CGPoint(x: 2 * c.x - tip.x, y: 2 * c.y - tip.y)); p.addLine(to: tip)
                    for d in [2.6, -2.6] { p.move(to: tip); p.addLine(to: CGPoint(x: tip.x + cos(a + d) * 6, y: tip.y + sin(a + d) * 6)) }
                }
                .stroke(Color.accentColor, lineWidth: 1.2)
                ForEach([dot, other], id: \.x) { Circle().fill(.white).frame(width: 5, height: 5).position($0) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if onDot == nil { onDot = [dot, other].contains { hypot($0.x - v.startLocation.x, $0.y - v.startLocation.y) < 8 } }
                let x = v.location.x - c.x, y = v.location.y - c.y
                if onDot == true { roundness = min(max(abs(-sin(a) * x + cos(a) * y) / r, 0.01), 1); return }
                guard hypot(x, y) > 2 else { return }
                var d = (atan2(-y, x) * 180 / .pi).rounded()
                if NSEvent.modifierFlags.contains(.shift) { d = (d / 15).rounded() * 15 }
                angle = d
            }.onEnded { _ in onDot = nil })
        }
        .suiteSpot("Angle dial")
        .help("Drag to turn the tip (⇧: steps of 15°); drag a dot to flatten it")
        .accessibilityLabel("Angle and roundness")
    }
}

private struct ShapeDynamicsPage: View {
    @Binding var v: ShapeDynamics
    var body: some View {
        BrushRow(title: "Size Jitter", value: $v.size.jitter.percent, range: 0...100)
        BrushControlRow(dynamic: $v.size)
        BrushRow(title: "Minimum Diameter", value: $v.size.minimum.percent, range: 0...100)
        BrushRow(title: "Tilt Scale", value: $v.tiltScale.percent, range: 100...200).disabled(v.size.control != .penTilt).opacity(v.size.control == .penTilt ? 1 : 0.45)
        BrushRow(title: "Angle Jitter", value: $v.angle.jitter.percent, range: 0...100)
        BrushControlRow(dynamic: $v.angle, choices: BrushControl.allCases)
        BrushRow(title: "Roundness Jitter", value: $v.roundness.jitter.percent, range: 0...100)
        BrushControlRow(dynamic: $v.roundness)
        BrushRow(title: "Minimum Roundness", value: $v.roundness.minimum.percent, range: 1...100)
        HStack { BrushTick("Flip X Jitter", $v.flipXJitter); BrushTick("Flip Y Jitter", $v.flipYJitter) }
        BrushTick("Brush Projection", $v.projection)
    }
}

private struct ScatteringPage: View {
    @Binding var v: BrushScatter
    var body: some View {
        BrushRow(title: "Scatter", value: $v.scatter.jitter.percent, range: 0...1000, curved: true)
        BrushTick("Both Axes", $v.bothAxes)
        BrushControlRow(dynamic: $v.scatter)
        BrushRow(title: "Count", value: Binding(get: { Double(v.count) }, set: { v.count = Int($0) }), range: 1...16, unit: "")
        BrushRow(title: "Count Jitter", value: $v.countJitter.jitter.percent, range: 0...100)
        BrushControlRow(dynamic: $v.countJitter)
    }
}

private struct TexturePage: View {
    @Binding var v: BrushTexture
    var body: some View {
        HStack(spacing: 8) {
            PatternPickerButton(selection: $v.pattern, size: 34)
            Text(v.pattern.name).lineLimit(1)
            Spacer(minLength: 0)
            BrushTick("Invert", $v.invert)
        }
        BrushRow(title: "Scale", value: $v.pattern.scale, range: 1...1000, curved: true)
        BrushRow(title: "Brightness", value: $v.brightness, range: -150...150, unit: "")
        BrushRow(title: "Contrast", value: $v.contrast, range: -50...100, unit: "")
        BrushTick("Texture Each Tip", $v.eachTip)
        MixPicker(mode: $v.mode)
        BrushRow(title: "Depth", value: $v.depth.percent, range: 0...100)
        Group {
            BrushRow(title: "Minimum Depth", value: $v.depthJitter.minimum.percent, range: 0...100)
            BrushRow(title: "Depth Jitter", value: $v.depthJitter.jitter.percent, range: 0...100)
            BrushControlRow(dynamic: $v.depthJitter)
        }
        .disabled(!v.eachTip).opacity(v.eachTip ? 1 : 0.45)
    }
}

private struct DualBrushPage: View {
    @Binding var v: DualBrush
    let width: CGFloat
    var body: some View {
        HStack { MixPicker(mode: $v.mode, modes: BrushMix.dual); Spacer(minLength: 0); BrushTick("Flip", $v.flip) }
        TipGrid(sample: v.tip.sample, width: width) { t in v.tip.sample = t.sample; v.tip.hardness = t.hardness }
        BrushRow(title: "Size", value: $v.tip.diameter, range: 1...5000, unit: "px", curved: true)
        BrushRow(title: "Spacing", value: Binding(get: { ((v.tip.spacing ?? 0.25) * 100).rounded() }, set: { v.tip.spacing = max($0, 1) / 100 }), range: 1...1000, curved: true)
        BrushRow(title: "Scatter", value: $v.scatter.percent, range: 0...1000, curved: true)
        BrushTick("Both Axes", $v.bothAxes)
        BrushRow(title: "Count", value: Binding(get: { Double(v.count) }, set: { v.count = Int($0) }), range: 1...16, unit: "")
    }
}

private struct ColorDynamicsPage: View {
    @Binding var v: ColorDynamics
    var body: some View {
        BrushTick("Apply Per Tip", $v.perTip)
        BrushRow(title: "FG/BG Jitter", value: $v.foregroundBackground.jitter.percent, range: 0...100)
        BrushControlRow(dynamic: $v.foregroundBackground)
        BrushRow(title: "Hue Jitter", value: $v.hue.percent, range: 0...100)
        BrushRow(title: "Saturation Jitter", value: $v.saturation.percent, range: 0...100)
        BrushRow(title: "Brightness Jitter", value: $v.brightness.percent, range: 0...100)
        BrushRow(title: "Purity", value: $v.purity.percent, range: -100...100)
    }
}

private struct TransferPage: View {
    @Binding var v: BrushTransfer
    var body: some View {
        part("Opacity Jitter", $v.opacity)
        part("Flow Jitter", $v.flow)
        Text("Mixer Brush").foregroundStyle(.secondary)
        part("Wetness Jitter", $v.wetness)
        part("Mix Jitter", $v.mix)
    }
    @ViewBuilder private func part(_ t: String, _ d: Binding<BrushDynamic>) -> some View {
        BrushRow(title: t, value: d.jitter.percent, range: 0...100)
        BrushControlRow(dynamic: d)
        BrushRow(title: "Minimum", value: d.minimum.percent, range: 0...100).disabled(d.wrappedValue.control == .off).opacity(d.wrappedValue.control == .off ? 0.45 : 1)
    }
}

private struct BrushPosePage: View {
    @Binding var v: BrushPose
    var body: some View {
        BrushRow(title: "Tilt X", value: $v.tiltX.percent, range: -100...100)
        BrushTick("Override Tilt X", $v.overrideTiltX)
        BrushRow(title: "Tilt Y", value: $v.tiltY.percent, range: -100...100)
        BrushTick("Override Tilt Y", $v.overrideTiltY)
        BrushRow(title: "Rotation", value: $v.rotation, range: 0...360, unit: "°")
        BrushTick("Override Rotation", $v.overrideRotation)
        BrushRow(title: "Pressure", value: $v.pressure.percent, range: 0...100)
        BrushTick("Override Pressure", $v.overridePressure)
    }
}
