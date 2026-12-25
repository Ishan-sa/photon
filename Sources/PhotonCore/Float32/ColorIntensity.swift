import Foundation

/// A colour's intensity in a 32 Bits/Channel document, as the Color Picker's slider sets it: stops of light
/// over (or under) the colour the fields show. The colour itself stays between black and white.
public enum ColorIntensity {
    public static let range = -20.0...20.0

    /// `c` (a colour layers keep) with its light doubled `stops` times.
    public static func apply(_ stops: Double, to c: RGB, in space: DocColorSpace) -> RGB {
        guard stops != 0, stops.isFinite else { return c }
        let k = pow(2, min(max(stops, range.lowerBound), range.upperBound)), l = DocumentPixels.lightNumbers(c.plain, in: space)
        return DocumentPixels.compositorColor(light: RGB(l.r * k, l.g * k, l.b * k), from: space)
    }

    /// A colour brighter than white as the colour at its foot and the stops above it; any other as it is, at 0.
    public static func split(_ c: RGB, in space: DocColorSpace) -> (color: RGB, stops: Double) {
        let l = DocumentPixels.lightNumbers(c.plain, in: space), most = max(l.r, l.g, l.b)
        guard most > 1.0005, most.isFinite else { return (c, 0) }
        return (DocumentPixels.compositorColor(light: RGB(l.r / most, l.g / most, l.b / most), from: space), min(log2(most), range.upperBound))
    }

    /// "#ffcc00+2.5" (or -1): a colour and its intensity in stops, as the commands take them. nil when no stops are written.
    public static func parse(_ s: String) -> (color: String, stops: Double)? {
        let t = s.trimmingCharacters(in: .whitespaces)
        // a sign inside lab(50/20/-30) belongs to the colour
        let from = t.lastIndex(of: ")").map { t.index(after: $0) } ?? t.index(t.startIndex, offsetBy: min(1, t.count))
        guard let i = t[from...].firstIndex(where: { $0 == "+" || $0 == "-" }), i > t.startIndex, let v = Double(t[i...]), v.isFinite else { return nil }
        return (String(t[..<i]).trimmingCharacters(in: .whitespaces), v)
    }
}
