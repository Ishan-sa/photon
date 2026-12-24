import PhotonCore
import SwiftUI

/// The two colour bars at the foot of Hue/Saturation, as in Photoshop: the colours as they are, the
/// colours as the adjustment makes them, and between them the chosen range's sliders. The range's own
/// colour is in the middle of the bars.
struct HueRangeStrip: View {
    let gesture: EditGesture
    let value: Binding<HueSaturation>
    /// Master: just the bars.
    let range: Int?
    @State private var held: (grip: HueRangeGrip, stops: [Double])?

    static let bar: CGFloat = 10, rail: CGFloat = 13

    private var middle: Double { range.flatMap { ColorRange(rawValue: $0)?.hue } ?? 180 }

    /// Where a hue is on the bar, 0…1.
    static func place(_ hue: Double, middle: Double) -> Double {
        let d = (hue - middle + 180).truncatingRemainder(dividingBy: 360)
        return (d < 0 ? d + 360 : d) / 360
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let range {
                Text(value.wrappedValue.stopsText(range))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Range")
            }
            GeometryReader { geo in
                Canvas { ctx, size in draw(ctx, size) }
                    .contentShape(Rectangle())
                    .gesture(drag(width: geo.size.width))
                    .simultaneousGesture(TapGesture(count: 2).onEnded { reset() })
            }
            .frame(height: Self.bar * 2 + Self.rail)
            .background { if StripSpot.on { StripSpot.Marker() } }
            .help(range == nil ? "The colours before (top) and after (bottom)"
                : "Drag the middle to move the range, an upright bar to widen it, a triangle to soften its edge. Double-click to reset it.")
        }
    }

    private func reset() {
        guard let range, value.wrappedValue.isMoved(range), let own = ColorRange(rawValue: range)?.stops else { return }
        gesture.begin(); value.wrappedValue.setStops(range, own); gesture.end()
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { g in
                guard let range, width > 0 else { return }
                if held == nil {
                    let s = value.wrappedValue.stops(range)
                    guard let grip = Self.grip(at: g.startLocation.x, stops: s, middle: middle, width: width) else { return }
                    held = (grip, s)
                    gesture.begin()
                }
                guard let held else { return }
                let by = (Double(g.translation.width / width) * 360).rounded()
                value.wrappedValue.setStops(range, HueSaturation.dragging(held.stops, held.grip, by: by))
            }
            .onEnded { _ in
                guard held != nil else { return }
                held = nil
                gesture.end()
            }
    }

    /// What's under the pointer: a slider within 5 points, else the part of the range it's in.
    static func grip(at x: CGFloat, stops: [Double], middle: Double, width: CGFloat) -> HueRangeGrip? {
        let at = stops.map { CGFloat(place($0, middle: middle)) * width }
        // the outer ones win where a fade is closed up, so that it can be opened again
        let near = [0, 3, 1, 2].filter { abs(at[$0] - x) <= 5 }.min { abs(at[$0] - x) < abs(at[$1] - x) }
        if let near { return .stop(near) }
        let s = HueSaturation.unrolled(stops)
        let hue = middle - 180 + Double(x / width) * 360
        let h = HueSaturation.unrolled([s[0], hue, hue, hue])[1]
        if h < s[1] { return .fade(leading: true) }
        if h <= s[2] { return .middle }
        return h <= s[3] ? .fade(leading: false) : nil
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let w = size.width, n = 72
        let lut = value.wrappedValue
        func colour(_ i: Int, after: Bool) -> Color {
            let hue = middle - 180 + Double(i) / Double(n) * 360
            let c = lut.preview(hue: hue, adjusted: after)
            return Color(.sRGB, red: c.r, green: c.g, blue: c.b)
        }
        for after in [false, true] {
            let r = CGRect(x: 0, y: after ? Self.bar + Self.rail : 0, width: w, height: Self.bar)
            let g = Gradient(colors: (0...n).map { colour($0, after: after) })
            ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .linearGradient(g, startPoint: .zero, endPoint: CGPoint(x: w, y: 0)))
        }
        guard let range else { return }
        let s = HueSaturation.unrolled(lut.stops(range))
        let first = CGFloat(Self.place(s[0], middle: middle)) * w
        let top = Self.bar + 2, tall = Self.rail - 4
        // the range is drawn once more to the left and right, for the part that runs off an end
        for turn in [-w, 0, w] {
            let x = s.map { first + CGFloat(($0 - s[0]) / 360) * w + turn }
            ctx.fill(Path(CGRect(x: x[0], y: top, width: x[3] - x[0], height: tall)), with: .color(.primary.opacity(0.16)))
            ctx.fill(Path(CGRect(x: x[1], y: top, width: x[2] - x[1], height: tall)), with: .color(.primary.opacity(0.32)))
            for i in [1, 2] { ctx.fill(Path(CGRect(x: x[i] - 1, y: top - 1, width: 2, height: tall + 2)), with: .color(.primary)) }
            for i in [0, 3] {
                var t = Path()
                t.move(to: CGPoint(x: x[i], y: top)); t.addLine(to: CGPoint(x: x[i] + 4, y: top + tall)); t.addLine(to: CGPoint(x: x[i] - 4, y: top + tall)); t.closeSubpath()
                ctx.fill(t, with: .color(.primary))
            }
        }
    }
}
