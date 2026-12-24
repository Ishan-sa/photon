import PhotonCore
import SwiftUI

/// Lens Corrections panel, in Lightroom's two tabs. Profile: Remove Chromatic Aberration and the RAW
/// decoder's lens profile. Manual: Distortion, Defringe (with the Fringe Color Selector),
/// Chromatic Aberration and Vignetting.
struct LensSection: View {
    @Bindable var model: LibraryModel
    @AppStorage("panel.lens.tab") private var tab = 0

    private var lens: LensParams { model.edit.lens }

    var body: some View {
        PanelSection(title: "Lens Corrections", reset: { model.change { $0.lens = LensParams() } }) {
            Picker("", selection: $tab) {
                Text("Profile").tag(0)
                Text("Manual").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            if tab == 0 { profile } else { manual }
        }
    }

    @ViewBuilder private var profile: some View {
        Toggle("Remove Chromatic Aberration", isOn: Binding(get: { lens.removeChromaticAberration },
                                                            set: { v in model.change { $0.lens.removeChromaticAberration = v } }))
            .controlSize(.small)
            .help("Remove colour fringes along high-contrast edges by itself. For fringes it leaves, use Defringe under Manual.")
        LensProfileToggle(model: model)
    }

    @ViewBuilder private var manual: some View {
        SliderRow(model: model, title: "Distortion", key: \.lens.distortion, range: -100...100)
            .help("Right fixes barrel (lines bowing out), left fixes pincushion; the photo is zoomed to fill the frame")
        Divider()
        DefringeControls(model: model)
        Divider()
        LensGroupLabel("Chromatic Aberration") {
            model.change(label: "Reset Chromatic Aberration") { $0.lens.redCyan = 0; $0.lens.blueYellow = 0 }
        }
        SliderRow(model: model, title: "Red / Cyan", key: \.lens.redCyan, range: -100...100,
                  track: [Color(red: 0.25, green: 0.75, blue: 0.8), Color(white: 0.55), Color(red: 0.9, green: 0.35, blue: 0.25)])
            .help("For red, orange or cyan edges that get wider towards the corners: move it until the edges line up")
        SliderRow(model: model, title: "Blue / Yellow", key: \.lens.blueYellow, range: -100...100,
                  track: [Color(red: 0.88, green: 0.8, blue: 0.25), Color(white: 0.55), Color(red: 0.3, green: 0.4, blue: 0.95)])
            .help("For blue or yellow edges that get wider towards the corners: move it until the edges line up")
        Divider()
        LensGroupLabel("Vignetting") {
            model.change(label: "Reset Vignetting") { $0.lens.vignetting = 0; $0.lens.vignettingMidpoint = 50 }
        }
        SliderRow(model: model, title: "Amount", key: \.lens.vignetting, range: -100...100)
            .help("Right brightens the corners, left darkens them")
        SliderRow(model: model, title: "Midpoint", key: \.lens.vignettingMidpoint, range: 0...100, defaultValue: 50)
            .disabled(lens.vignetting == 0)
            .help("How far the vignetting correction reaches in from the corners")
    }
}

/// A group's name inside the Manual tab; a double-click resets the group.
private struct LensGroupLabel: View {
    let title: String
    let reset: () -> Void
    init(_ title: String, reset: @escaping () -> Void) { self.title = title; self.reset = reset }

    var body: some View {
        Text(title).font(.caption).foregroundStyle(.secondary)
            .onTapGesture(count: 2, perform: reset)
            .help("Double-click to reset")
    }
}

/// Defringe: the Fringe Color Selector, then an amount and a range of hues for purple and for green.
private struct DefringeControls: View {
    @Bindable var model: LibraryModel
    @State private var nothingThere = false

    static let prompt = "Click a purple or green fringe"
    private var picking: Bool { model.pendingPick?.prompt == Self.prompt }

    var body: some View {
        HStack {
            LensGroupLabel("Defringe") { model.change(label: "Reset Defringe") { Self.reset(&$0.lens) } }
            Spacer()
            Toggle(isOn: Binding(get: { picking }, set: { $0 ? pick() : (model.pendingPick = nil) })) {
                Image(systemName: "eyedropper")
            }
            .toggleStyle(.button).controlSize(.small)
            .help("Fringe Color Selector: click a purple or green fringe in the photo to set the sliders for it (zoom in first)")
        }
        if nothingThere {
            Text("No purple or green fringe there. Zoom in and click right on the fringe.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        SliderRow(model: model, title: "Purple Amount", key: \.lens.purpleAmount, range: LensFringe.amountRange)
            .help("How strongly purple fringes are removed")
        HueRangeRow(model: model, title: "Purple Hue", low: \.lens.purpleHueLow, high: \.lens.purpleHueHigh, kind: .purple, defaults: (30, 70))
        SliderRow(model: model, title: "Green Amount", key: \.lens.greenAmount, range: LensFringe.amountRange)
            .help("How strongly green fringes are removed")
        HueRangeRow(model: model, title: "Green Hue", low: \.lens.greenHueLow, high: \.lens.greenHueHigh, kind: .green, defaults: (40, 60))
    }

    static func reset(_ l: inout LensParams) {
        let d = LensParams()
        l.purpleAmount = d.purpleAmount; l.purpleHueLow = d.purpleHueLow; l.purpleHueHigh = d.purpleHueHigh
        l.greenAmount = d.greenAmount; l.greenHueLow = d.greenHueLow; l.greenHueHigh = d.greenHueHigh
    }

    private func pick() {
        nothingThere = false
        let photo = model.currentID
        model.pendingPick = .point(prompt: Self.prompt) { [model] p in
            guard let src = model.source, model.currentID == photo else { return }
            let edit = model.edit
            Task {
                // full size: a fringe is a few sensor pixels wide
                let found = await Task.detached(priority: .userInitiated) { LensFringe.picked(src, edit, at: p) }.value
                guard model.currentID == photo else { return }
                guard let found else { nothingThere = true; return }
                model.change(label: "Defringe") { $0.lens = found }
            }
        }
    }
}

/// Two handles on a strip of hues: the fringe colours an amount works on. Dragging between the
/// handles moves both.
private struct HueRangeRow: View {
    @Bindable var model: LibraryModel
    let title: String
    let low: WritableKeyPath<EditSettings, Double>
    let high: WritableKeyPath<EditSettings, Double>
    let kind: LensFringe.Kind
    let defaults: (Double, Double)

    private enum Part { case low, high, both }
    @State private var drag: (part: Part, startX: CGFloat, low: Double, high: Double)?
    private let knob: CGFloat = 11

    private var colors: [Color] {
        (0...8).map { Color(hue: LensFringe.hue(Double($0) * 12.5, kind) / 360, saturation: 0.75, brightness: 0.85) }
    }

    var body: some View {
        let lo = model.edit[keyPath: low], hi = model.edit[keyPath: high]
        VStack(spacing: 1) {
            HStack {
                Text(title).font(.callout).onTapGesture(count: 2, perform: reset)
                Spacer()
                Text("\(Int(lo.rounded())) / \(Int(hi.rounded()))").font(.callout.monospacedDigit())
                    .foregroundStyle(lo == defaults.0 && hi == defaults.1 ? .secondary : .primary)
            }
            GeometryReader { geo in
                let usable = max(1, geo.size.width - knob)
                let x0 = usable * lo / 100, x1 = usable * hi / 100
                ZStack(alignment: .leading) {
                    LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                        .frame(height: 6).clipShape(Capsule()).padding(.horizontal, 1)
                        .overlay(alignment: .leading) { Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, x0 + knob / 2), height: 6) }
                        .overlay(alignment: .trailing) { Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, usable - x1 + knob / 2), height: 6) }
                        .clipShape(Capsule())
                    handle.offset(x: x0)
                    handle.offset(x: x1)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in move(g, usable: usable, x0: x0 + knob / 2, x1: x1 + knob / 2) }
                    .onEnded { _ in drag = nil; model.endChange() })
            }
            .frame(height: 16)
            .resetsOnDoubleClick(reset)
        }
        .help("The colours that count as a \(kind == .purple ? "purple" : "green") fringe: narrow it if it takes colour from things that should keep it")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(Int(lo.rounded())) to \(Int(hi.rounded()))")
    }

    private var handle: some View {
        RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.96))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.35), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.4), radius: 1.5, y: 0.5)
            .frame(width: knob, height: 14)
    }

    private func move(_ g: DragGesture.Value, usable: CGFloat, x0: CGFloat, x1: CGFloat) {
        if drag == nil {
            model.beginChange()
            let x = g.startLocation.x, grab = knob * 0.8
            let part: Part = x < x0 + grab && abs(x - x0) <= abs(x - x1) ? .low : x > x1 - grab ? .high : .both
            drag = (part, g.startLocation.x, model.edit[keyPath: low], model.edit[keyPath: high])
        }
        guard let d = drag else { return }
        let dx = Double((g.location.x - d.startX) / usable) * 100, gap = LensFringe.minimumSpan
        var e = model.edit
        switch d.part {
        case .low: e[keyPath: low] = min(max(0, d.low + dx), d.high - gap).rounded()
        case .high: e[keyPath: high] = max(min(100, d.high + dx), d.low + gap).rounded()
        case .both:
            let s = min(max(dx, -d.low), 100 - d.high)
            e[keyPath: low] = (d.low + s).rounded(); e[keyPath: high] = (d.high + s).rounded()
        }
        if e != model.edit { model.edit = e }
    }

    private func reset() { model.change(label: title) { $0[keyPath: low] = defaults.0; $0[keyPath: high] = defaults.1 } }
}

/// Enable Profile Corrections, and why it can't be used for this photo: its own view, as it
/// depends on the photo's file (it updates when one loads, not the whole panel).
private struct LensProfileToggle: View {
    @Bindable var model: LibraryModel

    /// Why the profile checkbox is off-limits for this photo, or nil when it can be used.
    private var profileUnavailable: String? {
        guard let s = model.source else { return nil }
        if !s.isRAW { return "RAW files only" }
        if !s.lensCorrectionSupported { return "No lens profile for this camera" }
        return nil
    }

    var body: some View {
        let unavailable = profileUnavailable
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Enable Profile Corrections", isOn: Binding(get: { model.edit.lens.profile && unavailable == nil },
                                                               set: { v in model.change { $0.lens.profile = v } }))
                .controlSize(.small)
                .disabled(unavailable != nil)
                .help("Use the lens's own correction data: distortion, and vignetting where the RAW says how much")
            if let why = unavailable {
                Text(why).font(.caption2).foregroundStyle(.secondary).padding(.leading, 20)
            } else if model.source?.lensShading != nil {
                SliderRow(model: model, title: "Vignetting", key: \.lens.profileVignetting, range: LensShading.amountRange, defaultValue: 100)
                    .disabled(!model.edit.lens.profile)
                    .help("How much of the light the lens loses towards the corners comes back: 100 is the profile's own amount, 0 is off")
            }
        }
    }
}
