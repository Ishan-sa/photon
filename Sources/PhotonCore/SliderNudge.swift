import Foundation

/// How Lightroom's Develop sliders move from the keyboard while the pointer is over them (↑ / ↓,
/// ⇧ for a bigger step) and when their number is dragged left or right (scrubbing).
public enum SliderNudge {
    /// The small and large arrow-key steps for a slider over `range` that snaps to `step`:
    /// 5 and 20 on ±100-style sliders, Exposure's 0.1 and ⅓ EV, finer sliders in proportion.
    public static func steps(range: ClosedRange<Double>, step: Double) -> (small: Double, large: Double) {
        let span = range.upperBound - range.lowerBound
        if span >= 100 { return (5, 20) }
        if range == -5...5 { return (0.1, 1.0 / 3) }
        let small = max(step, ((span / 50) / step).rounded() * step)
        return (small, small * 4)
    }

    /// The value after one ↑ or ↓.
    public static func value(_ v: Double, range: ClosedRange<Double>, step: Double, up: Bool, large: Bool) -> Double {
        let s = steps(range: range, step: step)
        let d = large ? s.large : s.small
        return snap(v + (up ? d : -d), range: range, step: min(step, d))
    }

    /// Scrubbing: the value `dx` points right of where the drag started (left is less).
    /// About 200 points cover the whole range, never finer than the slider's own step.
    public static func scrubbed(_ start: Double, dx: Double, range: ClosedRange<Double>, step: Double) -> Double {
        let perPoint = max(step, (range.upperBound - range.lowerBound) / 200)
        return snap(start + dx * perPoint, range: range, step: step)
    }

    static func snap(_ v: Double, range: ClosedRange<Double>, step: Double) -> Double {
        let s = step > 0 ? (v / step).rounded() * step : v
        let r = (s * 1e6).rounded() / 1e6                     // no 0.30000000000000004
        return min(max(r, range.lowerBound), range.upperBound)
    }
}
