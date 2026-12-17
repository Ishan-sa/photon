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

/// A gradient: its preview (click it for the Gradient Editor), a menu of presets, and its two
/// end colours.
struct FXGradientPicker: View {
    @Binding var gradient: GradientFill
    @State private var editing = false

    var body: some View {
        HStack(spacing: 6) {
            swatch.frame(width: 150, height: 18)
                .contentShape(Rectangle())
                .onTapGesture { editing = true }
                .help("Click to edit the gradient")
                .popover(isPresented: $editing) { GradientEditorView(gradient: $gradient) }
            Menu {
                let fg = DocumentSession.shared.foreground, bg = DocumentSession.shared.background
                ForEach(GradientPreset.builtIn(foreground: fg, background: bg) + GradientPresetLibrary.shared.saved) { p in
                    Button(p.name) {
                        gradient.stops = p.gradient.stops; gradient.opacities = p.gradient.opacities
                        gradient.midpoints = p.gradient.midpoints; gradient.opacityStops = p.gradient.opacityStops
                    }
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

    /// The first and last stops by location.
    private func stop(_ n: Int) -> Binding<RGB> {
        Binding(get: {
            let s = gradient.sortedStops
            return n == 0 ? (s.first?.color ?? .black) : (s.last?.color ?? .white)
        }, set: { c in
            let order = gradient.stops.indices.sorted { gradient.stops[$0].location < gradient.stops[$1].location }
            guard let i = n == 0 ? order.first : order.last else { return }
            gradient.stops[i].color = c
        })
    }

    private var swatch: some View {
        FXGradientBar(gradient: gradient)
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.4)))
    }
}

/// Style, angle, scale and reverse of a gradient (Gradient Overlay, gradient Stroke; a Stroke
/// also offers Shape Burst).
struct FXGradientFields: View {
    @Binding var gradient: GradientFill
    @Binding var align: Bool
    var shapeBurst: Binding<Bool>?

    var body: some View {
        FXRow(label: "Gradient:") {
            FXGradientPicker(gradient: $gradient)
            Toggle("Reverse", isOn: $gradient.reverse).toggleStyle(.checkbox)
        }
        FXRow(label: "Style:") {
            Picker("", selection: Binding(get: { shapeBurst?.wrappedValue == true ? "shapeBurst" : gradient.style.rawValue },
                                          set: { v in
                                              if v == "shapeBurst" { shapeBurst?.wrappedValue = true; return }
                                              shapeBurst?.wrappedValue = false
                                              if let st = GradientStyle(rawValue: v) { gradient.style = st }
                                          })) {
                ForEach(GradientStyle.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0.rawValue) }
                if shapeBurst != nil { Text("Shape Burst").tag("shapeBurst") }
            }
            .labelsHidden().frame(width: 110)
            Toggle("Align with Layer", isOn: $align).toggleStyle(.checkbox)
        }
        if shapeBurst?.wrappedValue != true {
            FXAngle(label: "Angle:", angle: $gradient.angle)
            FXSlider(label: "Scale:", value: $gradient.scale, range: 10...150, unit: "%")
        }
    }
}

/// A pattern from the Patterns library with its scale (and angle), Link with Layer and Snap to
/// Origin (Pattern Overlay, a pattern Stroke, Bevel's Texture).
struct FXPatternFields: View {
    @Binding var pattern: PatternFill
    var angle = true

    var body: some View {
        FXRow(label: "Pattern:") {
            PatternPickerButton(selection: $pattern, size: 26)
            Text(pattern.name).foregroundStyle(.secondary).lineLimit(1)
            Button("Snap to Origin") { pattern.snapToOrigin() }.controlSize(.small)
                .disabled(pattern.offsetX == 0 && pattern.offsetY == 0)
        }
        if angle { FXAngle(label: "Angle:", angle: $pattern.angle) }
        FXSlider(label: "Scale:", value: $pattern.scale, range: 1...1000, unit: "%")
        FXRow(label: "") { Toggle("Link with Layer", isOn: $pattern.linked).toggleStyle(.checkbox) }
    }
}
