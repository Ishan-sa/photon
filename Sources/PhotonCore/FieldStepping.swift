import Foundation

// Photoshop's number fields and scrubby labels, as plain arithmetic:
// - with a field focused, ↑ / ↓ add or take away one step (1, or 0.1 for a field showing one
//   decimal); ⇧ makes it ten steps. The result lands on the step's grid and inside the range.
// - dragging a field's label scrubs; ⌥ scrubs ten times finer, ⇧ ten times coarser (in tens).
// The app's fields (Compose mode's ScrubbyField, PSNumberField, TypeNumberField, PSValueField)
// call these so every field steps the same way.

public enum FieldStepping {
    /// A field's natural step: 1 for whole numbers, 0.1 for one decimal, 0.01 for two…
    public static func naturalStep(decimals: Int) -> Double {
        decimals <= 0 ? 1 : pow(10, -Double(decimals))
    }

    /// One ↑ (`up`) or ↓ press: ±step, ±10 steps with ⇧, snapped to the step and clamped.
    public static func arrow(_ value: Double, up: Bool, step: Double = 1, shift: Bool,
                             in range: ClosedRange<Double>? = nil) -> Double {
        let s = step > 0 ? step : 1
        let delta = (up ? 1.0 : -1.0) * s * (shift ? 10 : 1)
        return clamp(snap(value + delta, to: s), range)
    }

    /// A scrub: the value at drag start plus the drag (`points` across, `pointsPerUnit` per step
    /// of 1). ⌥ (`fine`) moves ten times slower, ⇧ (`coarse`) ten times faster in whole tens of
    /// steps. Snapped to the step and clamped.
    public static func scrub(start: Double, points: Double, pointsPerUnit: Double, step: Double = 1,
                             fine: Bool = false, coarse: Bool = false, in range: ClosedRange<Double>? = nil) -> Double {
        let s = step > 0 ? step : 1
        let ppu = pointsPerUnit > 0 ? pointsPerUnit : 1
        var units = points / ppu
        var quantum = s
        if coarse { units *= 10; quantum = s * 10 }
        else if fine { units /= 10 }
        let delta = (units / quantum).rounded() * quantum
        return clamp(snap(start + delta, to: s), range)
    }

    /// `v` on the grid of `step` (0.1 → one decimal), without binary leftovers like 0.30000000000000004.
    public static func snap(_ v: Double, to step: Double) -> Double {
        guard step > 0, v.isFinite else { return v }
        let k = (v / step).rounded()
        let inverse = 1 / step
        if step < 1, abs(inverse - inverse.rounded()) < 1e-9 { return k / inverse.rounded() }
        return k * step
    }

    public static func clamp(_ v: Double, _ range: ClosedRange<Double>?) -> Double {
        guard let range else { return v }
        return min(max(v, range.lowerBound), range.upperBound)
    }

    /// A typed value: "12", "12.5 px", "45%", "-3", "−3" (minus sign), "1,200" (grouping).
    /// nil when there are no digits.
    public static func parse(_ text: String) -> Double? {
        let t = text.replacingOccurrences(of: "\u{2212}", with: "-")
        var out = ""
        for c in t {
            if c.isASCII, c.isNumber { out.append(c) }
            else if c == ".", !out.contains(".") { out.append(c) }
            else if c == "-", out.isEmpty { out.append(c) }
        }
        guard out.contains(where: { $0.isNumber }) else { return nil }
        return Double(out)
    }

    /// The text a field shows: `decimals` places, without a trailing ".0" when `trim` is on.
    public static func format(_ v: Double, decimals: Int, trim: Bool = false) -> String {
        let d = max(0, decimals)
        let snapped = snap(v, to: naturalStep(decimals: d))
        if d == 0 || (trim && abs(snapped - snapped.rounded()) < 1e-9) {
            let r = snapped.rounded()
            return String(Int(r == 0 ? 0 : r))
        }
        let s = String(format: "%.\(d)f", snapped)
        return s == "-" + String(format: "%.\(d)f", 0.0) ? String(format: "%.\(d)f", 0.0) : s
    }
}
