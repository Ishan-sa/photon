import AppKit
import PhotonCore
import SwiftUI

// Small controls for the Layer Style dialog, laid out like Photoshop's: a right-aligned label,
// a slider, a number field and its unit.

enum FXLayout {
    static let label: CGFloat = 92
    static let field: CGFloat = 46
}

/// "Size: ——o—— [ 5 ] px"
struct FXSlider: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...100
    var unit = "px"
    var decimals = 0

    var body: some View {
        HStack(spacing: 8) {
            Text(label).frame(width: FXLayout.label, alignment: .trailing)
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { value = round($0) }), in: range)
                .controlSize(.small)
            TextField("", value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }),
                      format: .number.precision(.fractionLength(0...decimals)))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                .frame(width: FXLayout.field)
            Text(unit).foregroundStyle(.secondary).frame(width: 18, alignment: .leading)
        }
        .font(.system(size: 12))
    }

    private func round(_ v: Double) -> Double {
        let p = pow(10, Double(decimals))
        return (v * p).rounded() / p
    }
}

/// An opacity (0…1 in the model) shown as a percent slider.
struct FXPercent: View {
    let label: String
    @Binding var value: Double
    var body: some View {
        FXSlider(label: label, value: Binding(get: { (value * 100).rounded() }, set: { value = $0 / 100 }), range: 0...100, unit: "%")
    }
}

/// A labelled row for other controls.
struct FXRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 8) {
            Text(label).frame(width: FXLayout.label, alignment: .trailing)
            content
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
    }
}

/// A titled group ("Structure", "Shading"…).
struct FXSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 5).stroke(Color(white: 0.3)))
        }
    }
}

/// A colour swatch that opens the system colour panel.
struct FXColorWell: View {
    @Binding var color: RGB
    var body: some View {
        ColorPicker("", selection: Binding(get: { Color(.sRGB, red: color.r, green: color.g, blue: color.b) },
                                           set: { color = RGB(fxPicked: $0) }), supportsOpacity: false)
            .labelsHidden()
            .frame(width: 44)
    }
}

extension RGB {
    init(fxPicked c: Color) {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .black
        self.init(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent))
    }
}

/// Blend mode popup (no Pass Through).
struct FXModePopup: View {
    @Binding var mode: PhotonCore.BlendMode
    var body: some View {
        Picker("", selection: $mode) {
            ForEach(Array(BlendMenu.groups.enumerated()), id: \.offset) { i, g in
                if i > 0 { Divider() }
                ForEach(g, id: \.self) { m in Text(m.label).tag(m) }
            }
        }
        .labelsHidden()
        .frame(width: 130)
    }
}

/// Photoshop's angle control: a dial with a line pointing at the angle (0° = right, counter-
/// clockwise), a degree field, and optionally Use Global Light.
struct FXAngle: View {
    let label: String
    @Binding var angle: Double
    var global: Binding<Bool>?

    var body: some View {
        FXRow(label: label) {
            FXDial(angle: $angle).frame(width: 30, height: 30)
            TextField("", value: Binding(get: { angle.rounded() }, set: { angle = LayerStyleEditor.wrap($0) }), format: .number)
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: FXLayout.field)
            Text("°").foregroundStyle(.secondary)
            if let global {
                Toggle("Use Global Light", isOn: global).toggleStyle(.checkbox)
            }
        }
    }
}

struct FXDial: View {
    @Binding var angle: Double
    var body: some View {
        GeometryReader { g in
            let r = min(g.size.width, g.size.height) / 2
            let c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            let a = angle * .pi / 180
            ZStack {
                Circle().fill(Color(white: 0.22)).overlay(Circle().stroke(Color(white: 0.45)))
                Path { p in
                    p.move(to: c)
                    p.addLine(to: CGPoint(x: c.x + cos(a) * (r - 2), y: c.y - sin(a) * (r - 2)))
                }
                .stroke(Color.white, lineWidth: 1.5)
                Circle().fill(Color.white).frame(width: 3, height: 3).position(c)
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let dx = v.location.x - c.x, dy = c.y - v.location.y
                guard dx * dx + dy * dy > 1 else { return }
                angle = (atan2(dy, dx) * 180 / .pi).rounded()
            })
        }
    }
}

/// A gradient: its preview (a menu of presets) and its two end colours.
struct FXGradientPicker: View {
    @Binding var gradient: GradientFill

    struct Preset { let name: String; let stops: [GradientStop]; let opacities: [Double] }
    static var presets: [Preset] {
        let fg = DocumentSession.shared.foreground, bg = DocumentSession.shared.background
        return [
            Preset(name: "Foreground to Background", stops: [GradientStop(0, fg), GradientStop(1, bg)], opacities: []),
            Preset(name: "Foreground to Transparent", stops: [GradientStop(0, fg), GradientStop(1, fg)], opacities: [1, 0]),
            Preset(name: "Black, White", stops: [GradientStop(0, .black), GradientStop(1, .white)], opacities: []),
            Preset(name: "Violet, Orange", stops: [GradientStop(0, RGB(0.16, 0.04, 0.55)), GradientStop(1, RGB(1, 0.43, 0))], opacities: []),
            Preset(name: "Blue, Red, Yellow", stops: [GradientStop(0, RGB(0.04, 0, 0.72)), GradientStop(0.5, RGB(1, 0, 0)), GradientStop(1, RGB(1, 0.98, 0))], opacities: []),
            Preset(name: "Spectrum", stops: [GradientStop(0, RGB(1, 0, 0)), GradientStop(0.17, RGB(1, 1, 0)), GradientStop(0.33, RGB(0, 1, 0)),
                                             GradientStop(0.5, RGB(0, 1, 1)), GradientStop(0.67, RGB(0, 0, 1)), GradientStop(0.83, RGB(1, 0, 1)),
                                             GradientStop(1, RGB(1, 0, 0))], opacities: []),
        ]
    }

    var body: some View {
        HStack(spacing: 6) {
            swatch.frame(width: 150, height: 18)
            Menu {
                ForEach(Self.presets, id: \.name) { p in
                    Button(p.name) { gradient.stops = p.stops; gradient.opacities = p.opacities }
                }
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Gradient presets")
            FXColorWell(color: stop(0))
            FXColorWell(color: stop(gradient.stops.count - 1))
        }
    }

    private func stop(_ i: Int) -> Binding<RGB> {
        Binding(get: { gradient.stops.indices.contains(i) ? gradient.stops[i].color : .black },
                set: { if gradient.stops.indices.contains(i) { gradient.stops[i].color = $0 } })
    }

    private var swatch: some View {
        ZStack {
            Checkerboard(cell: 4)
            LinearGradient(stops: gradient.stops.enumerated().map { i, s in
                let a = i < gradient.opacities.count ? gradient.opacities[i] : 1
                return Gradient.Stop(color: Color(.sRGB, red: s.color.r, green: s.color.g, blue: s.color.b, opacity: a), location: s.location)
            }, startPoint: .leading, endPoint: .trailing)
        }
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.4)))
    }
}

/// Style, angle, scale and reverse of a gradient (Gradient Overlay, gradient Stroke).
struct FXGradientFields: View {
    @Binding var gradient: GradientFill
    @Binding var align: Bool

    var body: some View {
        FXRow(label: "Gradient:") {
            FXGradientPicker(gradient: $gradient)
            Toggle("Reverse", isOn: $gradient.reverse).toggleStyle(.checkbox)
        }
        FXRow(label: "Style:") {
            Picker("", selection: $gradient.style) {
                ForEach(GradientStyle.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .labelsHidden().frame(width: 110)
            Toggle("Align with Layer", isOn: $align).toggleStyle(.checkbox)
        }
        FXAngle(label: "Angle:", angle: $gradient.angle)
        FXSlider(label: "Scale:", value: $gradient.scale, range: 10...150, unit: "%")
    }
}
