import AppKit
import PhotonCore
import SwiftUI

/// One Blend If bar: a black and a white triangle over a 0…255 ramp. Dragging moves a triangle;
/// ⌥-dragging (or dragging a half once split) moves only the half under the pointer, so the
/// blend fades between the halves, as in Photoshop.
struct BlendIfSlider: View {
    let title: String
    let channel: BlendIfChannel
    @Binding var range: BlendIfRange
    /// A CMYK document's: from the ink to none of it.
    var ink = false
    /// A Lab document's: a from green to red, b from blue to yellow.
    var lab = false

    enum Handle { case blackLow, blackHigh, whiteLow, whiteHigh }
    @State private var dragging: [Handle] = []

    static let width: CGFloat = 256
    static let barHeight: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).frame(width: FXLayout.label, alignment: .trailing)
                Text(label(range.blackLow, range.blackHigh)).monospacedDigit()
                Spacer().frame(width: 150)
                Text(label(range.whiteLow, range.whiteHigh)).monospacedDigit()
            }
            .font(.system(size: 12))
            HStack(spacing: 8) {
                Color.clear.frame(width: FXLayout.label, height: 1)
                bar
            }
        }
    }

    private func label(_ a: Double, _ b: Double) -> String {
        Int(a) == Int(b) ? "\(Int(a))" : "\(Int(a)) / \(Int(b))"
    }

    private var ramp: LinearGradient {
        if ink, channel != .gray {
            let full: Color = switch channel {
            case .red: Color(red: 0, green: 0.68, blue: 0.94)
            case .green: Color(red: 0.93, green: 0, blue: 0.55)
            case .blue: Color(red: 1, green: 0.95, blue: 0)
            default: .black
            }
            return LinearGradient(colors: [full, .white], startPoint: .leading, endPoint: .trailing)
        }
        if lab, channel == .green || channel == .blue {
            let ends = channel == .green ? [Color(red: 0, green: 0.6, blue: 0.45), Color(white: 0.5), Color(red: 0.85, green: 0.1, blue: 0.45)]
                : [Color(red: 0.1, green: 0.35, blue: 0.9), Color(white: 0.5), Color(red: 0.9, green: 0.75, blue: 0)]
            return LinearGradient(colors: ends, startPoint: .leading, endPoint: .trailing)
        }
        let end: Color = switch lab ? .gray : channel {
        case .gray, .black: .white
        case .red: Color(red: 1, green: 0, blue: 0)
        case .green: Color(red: 0, green: 1, blue: 0)
        case .blue: Color(red: 0, green: 0, blue: 1)
        }
        return LinearGradient(colors: [.black, end], startPoint: .leading, endPoint: .trailing)
    }

    private func x(_ v: Double) -> CGFloat { CGFloat(v / 255) * Self.width }

    private var bar: some View {
        ZStack(alignment: .topLeading) {
            ramp.frame(width: Self.width, height: Self.barHeight)
                .overlay(Rectangle().stroke(Color(white: 0.4)))
            triangle(black: true, half: range.blackLow == range.blackHigh ? nil : .left).offset(x: x(range.blackLow) - 5)
            if range.blackLow != range.blackHigh {
                triangle(black: true, half: .right).offset(x: x(range.blackHigh) - 5)
            }
            triangle(black: false, half: range.whiteLow == range.whiteHigh ? nil : .left).offset(x: x(range.whiteLow) - 5)
            if range.whiteLow != range.whiteHigh {
                triangle(black: false, half: .right).offset(x: x(range.whiteHigh) - 5)
            }
        }
        .frame(width: Self.width + 10, height: Self.barHeight + 12, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                let v = min(max(Double(g.location.x / Self.width * 255), 0), 255).rounded()
                if dragging.isEmpty { dragging = pick(Double(g.startLocation.x / Self.width * 255), split: NSEvent.modifierFlags.contains(.option)) }
                move(dragging, to: v)
            }
            .onEnded { _ in dragging = [] })
    }

    /// The handle(s) nearest `v`; together unless split or ⌥ is held.
    private func pick(_ v: Double, split: Bool) -> [Handle] {
        let all: [(Handle, Double)] = [(.blackLow, range.blackLow), (.blackHigh, range.blackHigh), (.whiteLow, range.whiteLow), (.whiteHigh, range.whiteHigh)]
        guard let near = all.min(by: { abs($0.1 - v) < abs($1.1 - v) }) else { return [] }
        let black = near.0 == .blackLow || near.0 == .blackHigh
        let joined = black ? range.blackLow == range.blackHigh : range.whiteLow == range.whiteHigh
        if joined && !split { return black ? [.blackLow, .blackHigh] : [.whiteLow, .whiteHigh] }
        if joined && split {
            // ⌥ on a joined triangle: pull out the inner half (the one toward the middle)
            return black ? [.blackHigh] : [.whiteLow]
        }
        return [near.0]
    }

    private func move(_ hs: [Handle], to v: Double) {
        var r = range
        for h in hs {
            switch h {
            case .blackLow: r.blackLow = min(v, r.whiteLow)
            case .blackHigh: r.blackHigh = min(v, r.whiteLow)
            case .whiteLow: r.whiteLow = max(v, r.blackHigh)
            case .whiteHigh: r.whiteHigh = max(v, r.blackHigh)
            }
        }
        if r.blackHigh < r.blackLow { if hs.contains(.blackLow) { r.blackHigh = r.blackLow } else { r.blackLow = r.blackHigh } }
        if r.whiteHigh < r.whiteLow { if hs.contains(.whiteHigh) { r.whiteLow = r.whiteHigh } else { r.whiteHigh = r.whiteLow } }
        if r != range { range = r }
    }

    enum Half { case left, right }

    private func triangle(black: Bool, half: Half?) -> some View {
        Canvas { ctx, size in
            var p = Path()
            let top = Self.barHeight + 1
            switch half {
            case nil:
                p.move(to: CGPoint(x: 5, y: top)); p.addLine(to: CGPoint(x: 10, y: top + 9)); p.addLine(to: CGPoint(x: 0, y: top + 9))
            case .left?:
                p.move(to: CGPoint(x: 5, y: top)); p.addLine(to: CGPoint(x: 5, y: top + 9)); p.addLine(to: CGPoint(x: 0, y: top + 9))
            case .right?:
                p.move(to: CGPoint(x: 5, y: top)); p.addLine(to: CGPoint(x: 10, y: top + 9)); p.addLine(to: CGPoint(x: 5, y: top + 9))
            }
            p.closeSubpath()
            ctx.fill(p, with: .color(black ? .black : .white))
            ctx.stroke(p, with: .color(Color(white: 0.6)), lineWidth: 0.75)
        }
        .frame(width: 10, height: Self.barHeight + 12)
        .allowsHitTesting(false)
    }
}
