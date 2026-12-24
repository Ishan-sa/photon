import Foundation

// Hue/Saturation's colour bar: a range's four stops as Photoshop's sliders move them.

/// What a drag on the bar has hold of.
public enum HueRangeGrip: Equatable, Hashable, Sendable {
    /// One stop: the outer ones (0 and 3, the triangles) change the fade, the inner ones (1 and 2,
    /// the upright bars) how much of the range is in full.
    case stop(Int)
    /// Between a triangle and its bar: that side moves, its fade stays as wide.
    case fade(leading: Bool)
    /// Between the bars: the whole range.
    case middle
}

extension HueSaturation {
    /// Four stops as they read along the bar: each at or after the one before it, from the first (0…360).
    public static func unrolled(_ s: [Double]) -> [Double] {
        guard s.count == 4 else { return [0, 0, 0, 0] }
        var out = [s[0]]
        for v in s.dropFirst() {
            var gap = (v - out[out.count - 1]).truncatingRemainder(dividingBy: 360)
            if gap < 0 { gap += 360 }
            out.append(out[out.count - 1] + gap)
        }
        return out
    }

    /// `stops` with the part held moved by `by` degrees. Stops never pass each other, and the range
    /// never reaches round to itself. Unrolled: `setStops` brings them back into 0…360.
    public static func dragging(_ stops: [Double], _ grip: HueRangeGrip, by: Double) -> [Double] {
        var s = unrolled(stops)
        let low = s[3] - 359, high = s[0] + 359                // the furthest the outer ones go
        switch grip {
        case .stop(let i):
            guard s.indices.contains(i) else { return s }
            s[i] = min(max(s[i] + by, i == 0 ? low : s[i - 1]), i == 3 ? high : s[i + 1])
        case .fade(leading: true):
            let d = min(max(by, low - s[0]), s[2] - s[1])
            s[0] += d; s[1] += d
        case .fade(leading: false):
            let d = max(min(by, high - s[3]), s[1] - s[2])
            s[2] += d; s[3] += d
        case .middle:
            s = s.map { $0 + by }
        }
        return s
    }

    /// Photoshop's readout over the bar: 195°/225° \ 255°/285°.
    public func stopsText(_ range: Int) -> String {
        let s = stops(range).map { "\(Int($0.rounded()) % 360)°" }
        return "\(s[0])/\(s[1]) \\ \(s[2])/\(s[3])"
    }
}

extension HueSaturation {
    /// A pure colour of a hue (degrees), as it is or as the adjustment makes it: the panel's two bars.
    /// The same steps as the kernel (Adjustments.swift, `hueSat`).
    public func preview(hue: Double, adjusted: Bool) -> RGB {
        func turn(_ h: Double) -> Double { let d = h.truncatingRemainder(dividingBy: 360); return d < 0 ? d + 360 : d }
        func colour(_ h: Double, _ sat: Double) -> [Double] {
            [0.0, 120, 240].map { primary in
                let away = abs(turn(h - primary + 180) - 180)   // 0…180° from this channel's own hue
                return 0.5 + sat * (min(max(2 - away / 60, 0), 1) - 0.5)
            }
        }
        func lit(_ c: [Double], _ l: Double) -> [Double] { c.map { l >= 0 ? $0 + (1 - $0) * l : $0 * (1 + l) } }
        guard adjusted else { let c = colour(hue, 1); return RGB(c[0], c[1], c[2]) }
        let light = min(max(master.lightness / 100, -1), 1)
        if colorize {
            let c = lit(colour(master.hue, master.saturation == 0 ? 0.25 : min(max(master.saturation / 100, 0), 1)), light)
            return RGB(c[0], c[1], c[2])
        }
        var d = [master.hue, master.saturation / 100, 0.0]
        for i in 0..<min(6, ranges.count) {
            let w = weight(of: turn(hue), in: i)
            d[0] += ranges[i].hue * w; d[1] += ranges[i].saturation / 100 * w; d[2] += ranges[i].lightness / 100 * w
        }
        var q = colour(hue + d[0], min(max(d[1] >= 0 ? 1 + d[1] * 1.5 : 1 + d[1], 0), 1))
        let l = min(max(d[2], -1), 1)                           // the pure colour runs from 0 to 1
        q = l < 0 ? q.map { $0 * (1 + l) } : q.map { $0 + (1 - $0) * l }
        q = lit(q, light)
        return RGB(q[0], q[1], q[2])
    }
}
