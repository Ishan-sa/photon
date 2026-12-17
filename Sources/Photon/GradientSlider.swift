import SwiftUI

/// A slider whose track is the colour strip itself, like Lightroom's Temp, Tint and
/// Calibration sliders: the knob rides on the gradient instead of a grey line above it.
/// Click anywhere to jump, drag to move, hold ⌥ while dragging for fine control.
struct GradientSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let colors: [Color]
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var drag: (startX: CGFloat, startValue: Double, fine: Bool)?

    private let knob: CGFloat = 13
    private let trackHeight: CGFloat = 5

    private var span: Double { range.upperBound - range.lowerBound }
    private func fraction(_ v: Double) -> Double { span > 0 ? (min(max(v, range.lowerBound), range.upperBound) - range.lowerBound) / span : 0 }

    var body: some View {
        GeometryReader { geo in
            let usable = max(1, geo.size.width - knob)
            ZStack(alignment: .leading) {
                LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                    .frame(height: trackHeight)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(.black.opacity(0.35), lineWidth: 0.5))
                    .padding(.horizontal, 1)
                Circle()
                    .fill(Color(white: 0.96))
                    .overlay(Circle().strokeBorder(.black.opacity(0.25), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.45), radius: 1.5, y: 0.5)
                    .frame(width: knob, height: knob)
                    .offset(x: usable * fraction(value))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let fine = NSEvent.modifierFlags.contains(.option)
                        if drag == nil {
                            onEditingChanged(true)
                            // a click jumps the knob to the pointer; with ⌥ it keeps the value and the drag is slow
                            let start = fine ? value
                                : range.lowerBound + span * Double(min(max(g.location.x - knob / 2, 0), usable) / usable)
                            drag = (g.location.x, start, fine)
                        } else if drag?.fine != fine {
                            drag = (g.location.x, value, fine)       // ⌥ pressed or released mid-drag: carry on from here
                        }
                        guard let d = drag else { return }
                        let dx = Double(g.location.x - d.startX) / Double(usable) * span * (d.fine ? 0.1 : 1)
                        let v = min(max(d.startValue + dx, range.lowerBound), range.upperBound)
                        if abs(v - value) > 1e-9 { value = v }
                    }
                    .onEnded { _ in
                        drag = nil
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 16)
        .accessibilityElement()
        .accessibilityValue(Text("\(Int(value.rounded()))"))
        .accessibilityAdjustableAction { dir in
            let step = span / 100
            onEditingChanged(true)
            value = min(max(value + (dir == .increment ? step : -step), range.lowerBound), range.upperBound)
            onEditingChanged(false)
        }
    }
}
