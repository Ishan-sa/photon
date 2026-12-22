import AppKit
import PhotonCore
import SwiftUI

/// Lightroom's Color Grading: shadows, midtones, highlights and global wheels, shown together
/// (3-Way) or one at a time, with Blending and Balance below.
struct ColorGradingSection: View {
    @Bindable var model: LibraryModel
    @AppStorage("panel.colorGrading.tab") private var tab = GradeTab.threeWay.rawValue

    private var current: GradeTab { GradeTab(rawValue: tab) ?? .threeWay }

    var body: some View {
        PanelSection(title: "Color Grading", reset: { model.change { $0.colorGrading = ColorGradingParams() } }) {
            GradeTabBar(selection: $tab, model: model)
            if current == .threeWay {
                threeWay
            } else if let key = current.key {
                single(key, title: current.label)
            }
            Divider()
            SliderRow(model: model, title: "Blending", key: \.colorGrading.blending, range: 0...100, defaultValue: 50)
            SliderRow(model: model, title: "Balance", key: \.colorGrading.balance, range: -100...100)
        }
    }

    /// Midtones on top, Shadows and Highlights below, like Lightroom.
    private var threeWay: some View {
        VStack(spacing: 10) {
            WheelCell(model: model, title: "Midtones", key: \.colorGrading.midtones, size: 112)
            HStack(alignment: .top, spacing: 12) {
                WheelCell(model: model, title: "Shadows", key: \.colorGrading.shadows, size: 112)
                WheelCell(model: model, title: "Highlights", key: \.colorGrading.highlights, size: 112)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private func single(_ key: WritableKeyPath<EditSettings, GradeWheel>, title: String) -> some View {
        let w = model.edit[keyPath: key]
        return VStack(spacing: 8) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(w.isDefault ? .secondary : .primary)
                .onTapGesture(count: 2) { model.change { $0[keyPath: key] = GradeWheel() } }
                .help("Double-click to reset this wheel")
            ColorWheel(model: model, key: key, size: 176)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            SliderRow(model: model, title: "Hue", key: key.appending(path: \.hue), range: 0...360,
                      dot: w.saturation > 0 ? ColorWheel.swatch(w) : nil,
                      track: ColorWheel.hueRing(saturation: 0.75, brightness: 0.85, reversed: false))
            SliderRow(model: model, title: "Saturation", key: key.appending(path: \.saturation), range: 0...100)
            SliderRow(model: model, title: "Luminance", key: key.appending(path: \.luminance), range: -100...100)
        }
    }
}

enum GradeTab: Int, CaseIterable {
    case threeWay, shadows, midtones, highlights, global

    var label: String { ["3-Way", "Shadows", "Midtones", "Highlights", "Global"][rawValue] }

    var key: WritableKeyPath<EditSettings, GradeWheel>? {
        switch self {
        case .threeWay: nil
        case .shadows: \.colorGrading.shadows
        case .midtones: \.colorGrading.midtones
        case .highlights: \.colorGrading.highlights
        case .global: \.colorGrading.global
        }
    }
}

/// Lightroom-style icon tabs: 3-Way, Shadows, Midtones, Highlights, Global. A dot under a tab
/// marks a wheel that is in use.
private struct GradeTabBar: View {
    @Binding var selection: Int
    let model: LibraryModel

    var body: some View {
        HStack(spacing: 2) {
            ForEach(GradeTab.allCases, id: \.rawValue) { t in
                let on = t.rawValue == selection
                Button { selection = t.rawValue } label: {
                    VStack(spacing: 3) {
                        GradeTabIcon(tab: t, active: on).frame(width: 18, height: 18)
                        Circle().fill(Color.accentColor)
                            .frame(width: 3, height: 3)
                            .opacity(inUse(t) ? 1 : 0)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 5).padding(.bottom, 2)
                    .background(RoundedRectangle(cornerRadius: 5).fill(on ? Color.white.opacity(0.12) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(t.label)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.22)))
    }

    private func inUse(_ t: GradeTab) -> Bool {
        let g = model.edit.colorGrading
        switch t {
        case .threeWay: return false
        case .shadows: return !g.shadows.isDefault
        case .midtones: return !g.midtones.isDefault
        case .highlights: return !g.highlights.isDefault
        case .global: return !g.global.isDefault
        }
    }
}

/// Small drawn icons, after Lightroom's: three rings, then dark / half / light / colour discs.
private struct GradeTabIcon: View {
    let tab: GradeTab
    let active: Bool

    var body: some View {
        let ink = Color.white.opacity(active ? 0.9 : 0.5)
        switch tab {
        case .threeWay:
            ZStack {
                Circle().stroke(ink, lineWidth: 1).frame(width: 8, height: 8).offset(y: -4)
                Circle().stroke(ink, lineWidth: 1).frame(width: 8, height: 8).offset(x: -4.5, y: 3.5)
                Circle().stroke(ink, lineWidth: 1).frame(width: 8, height: 8).offset(x: 4.5, y: 3.5)
            }
        case .shadows:
            Circle().fill(Color(white: 0.08)).overlay(Circle().stroke(ink, lineWidth: 1)).frame(width: 14, height: 14)
        case .midtones:
            Circle().fill(LinearGradient(colors: [Color(white: 0.1), Color(white: 0.85)], startPoint: .leading, endPoint: .trailing))
                .overlay(Circle().stroke(ink, lineWidth: 1)).frame(width: 14, height: 14)
        case .highlights:
            Circle().fill(Color(white: 0.92).opacity(active ? 1 : 0.6)).overlay(Circle().stroke(ink, lineWidth: 1)).frame(width: 14, height: 14)
        case .global:
            Circle().fill(AngularGradient(colors: ColorWheel.hueRing(saturation: 0.7, brightness: 0.85), center: .center))
                .overlay(Circle().stroke(ink, lineWidth: 1)).frame(width: 14, height: 14)
                .opacity(active ? 1 : 0.65)
        }
    }
}

/// One wheel of the 3-Way view: name, wheel, a compact luminance slider.
private struct WheelCell: View {
    @Bindable var model: LibraryModel
    let title: String
    let key: WritableKeyPath<EditSettings, GradeWheel>
    let size: CGFloat

    var body: some View {
        let w = model.edit[keyPath: key]
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Text(title).font(.caption.weight(.medium))
                    .foregroundStyle(w.isDefault ? .secondary : .primary)
            }
            .onTapGesture(count: 2) { model.change { $0[keyPath: key] = GradeWheel() } }
            .help("Double-click to reset this wheel")
            ColorWheel(model: model, key: key, size: size)
            Text(w.saturation > 0 ? "H \(Int(w.hue.rounded()))  S \(Int(w.saturation.rounded()))" : " ")
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            LuminanceSlider(model: model, key: key.appending(path: \.luminance))
                .frame(width: size + 8)
        }
    }
}

/// A slim luminance slider for the 3-Way cells: sun icons at the ends, value on hover/drag.
private struct LuminanceSlider: View {
    @Bindable var model: LibraryModel
    let key: WritableKeyPath<EditSettings, Double>

    private var value: Double { model.edit[keyPath: key] }
    @State private var dragging = false

    var body: some View {
        let _ = dragging ? model.followLive() : ()
        HStack(spacing: 3) {
            Image(systemName: "sun.min").font(.system(size: 8)).foregroundStyle(.secondary)
            Slider(value: Binding(get: { value }, set: { v in
                guard abs(v - value) > 1e-9 else { return }       // a layout echo, not a move
                var e = model.edit
                e[keyPath: key] = v.rounded()
                model.edit = e
            }), in: -100...100) { editing in
                PanelsWait.isOn = editing
                if editing { model.beginChange() } else { model.endChange() }
                dragging = editing
            }
            .controlSize(.mini)
            .tint(Color(white: 0.62))
            .resetsOnDoubleClick { model.change { $0[keyPath: key] = 0 } }
            Image(systemName: "sun.max").font(.system(size: 8)).foregroundStyle(.secondary)
        }
        .help("Luminance \(Int(value))  ·  double-click to reset")
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.change { $0[keyPath: key] = 0 } })
    }
}


/// A hue/saturation disc: the angle is the hue (red at 3 o'clock, counter-clockwise like
/// Lightroom), the distance from the centre is the saturation. Click to jump, drag the handle
/// to move it (hold ⌥ for fine control), double-click to reset. A drag is one undo step.
struct ColorWheel: View {
    @Bindable var model: LibraryModel
    let key: WritableKeyPath<EditSettings, GradeWheel>
    let size: CGFloat

    @State private var dragStart: (handle: CGPoint, relative: Bool)?

    private var wheel: GradeWheel { model.edit[keyPath: key] }

    var body: some View {
        let _ = dragStart != nil ? model.followLive() : ()
        let r = size / 2
        let w = wheel
        let handle = Self.point(w, radius: r)
        ZStack {
            disc
            // centre cross, like Lightroom's
            Path { p in
                p.move(to: CGPoint(x: r - 5, y: r)); p.addLine(to: CGPoint(x: r + 5, y: r))
                p.move(to: CGPoint(x: r, y: r - 5)); p.addLine(to: CGPoint(x: r, y: r + 5))
            }
            .stroke(Color.white.opacity(0.35), lineWidth: 0.75)
            if w.saturation > 0 {
                Path { p in p.move(to: CGPoint(x: r, y: r)); p.addLine(to: handle) }
                    .stroke(Color.white.opacity(0.28), lineWidth: 0.75)
            }
            Circle()
                .fill(Self.swatch(w))
                .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                .frame(width: 11, height: 11)
                .shadow(color: .black.opacity(0.55), radius: 1.5, y: 0.5)
                .position(handle)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(drag(radius: r))
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            model.change { $0[keyPath: key].hue = 0; $0[keyPath: key].saturation = 0 }
        })
        .help("Drag to set hue and saturation  ·  ⌥ for fine moves  ·  double-click to reset")
    }

    private var disc: some View {
        ZStack {
            Circle().fill(AngularGradient(colors: Self.hueRing(saturation: 0.78, brightness: 0.8), center: .center))
            // fades to a neutral grey in the middle: the centre is "no tint", the rim full saturation
            Circle().fill(RadialGradient(stops: [.init(color: Color(white: 0.4), location: 0),
                                                 .init(color: Color(white: 0.4).opacity(0.85), location: 0.25),
                                                 .init(color: Color(white: 0.4).opacity(0.45), location: 0.65),
                                                 .init(color: Color(white: 0.4).opacity(0), location: 1)],
                                         center: .center, startRadius: 0, endRadius: size / 2))
            Circle().strokeBorder(Color.black.opacity(0.45), lineWidth: 1)
            Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 1).padding(1)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.4), radius: 4, y: 1.5)
    }

    private func drag(radius r: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                if dragStart == nil {
                    let h = Self.point(wheel, radius: r)
                    // grabbing the handle moves it relatively; a click elsewhere jumps there
                    let onHandle = hypot(g.startLocation.x - h.x, g.startLocation.y - h.y) < 9
                    dragStart = (h, onHandle)
                    PanelsWait.isOn = true
                    model.beginChange()
                }
                guard let s = dragStart else { return }
                let fine: CGFloat = NSEvent.modifierFlags.contains(.option) ? 0.25 : 1
                let p = s.relative
                    ? CGPoint(x: s.handle.x + g.translation.width * fine, y: s.handle.y + g.translation.height * fine)
                    : g.location
                set(p, radius: r)
            }
            .onEnded { _ in
                PanelsWait.isOn = false
                model.endChange()
                dragStart = nil
            }
    }

    private func set(_ p: CGPoint, radius r: CGFloat) {
        let dx = p.x - r, dy = r - p.y
        var hue = atan2(dy, dx) * 180 / .pi
        if hue < 0 { hue += 360 }
        let sat = min(1, hypot(dx, dy) / r) * 100
        var e = model.edit
        e[keyPath: key].saturation = sat.rounded()
        if sat >= 0.5 { e[keyPath: key].hue = hue.rounded().truncatingRemainder(dividingBy: 360) }
        model.edit = e
    }

    static func point(_ w: GradeWheel, radius r: CGFloat) -> CGPoint {
        let a = w.hue * .pi / 180, d = min(1, max(0, w.saturation / 100)) * r
        return CGPoint(x: r + cos(a) * d, y: r - sin(a) * d)
    }

    /// The colour a wheel setting stands for (for the handle and chips).
    static func swatch(_ w: GradeWheel) -> Color {
        Color(hue: w.hue / 360, saturation: 0.85 * min(1, max(0, w.saturation) / 100), brightness: 0.92)
    }

    /// Hue stops around the wheel. `AngularGradient` runs clockwise on screen, so the hues are
    /// listed backwards to make them increase counter-clockwise from 3 o'clock.
    static func hueRing(saturation: Double, brightness: Double, reversed: Bool = true) -> [Color] {
        (0...24).map { i in
            let h = Double(i) / 24
            return Color(hue: reversed ? (1 - h).truncatingRemainder(dividingBy: 1) : h, saturation: saturation, brightness: brightness)
        }
    }
}
