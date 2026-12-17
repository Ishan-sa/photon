import CoreGraphics
import Foundation

/// Point-curve editing as Lightroom does it with the mouse: find the point under the pointer,
/// delete it (double-click, or right-click ▸ Delete Control Point; the end points stay), ⌥-drag
/// for fine moves, and the Point Curve menu's Linear / Medium Contrast / Strong Contrast.
/// Points are in 0…255 on both axes; view points are top-left in a square `side` points wide.
public enum CurveEditing {
    /// Lightroom's Point Curve presets.
    public static let linear = [CurvePoint(0, 0), CurvePoint(255, 255)]
    public static let mediumContrast = [CurvePoint(0, 0), CurvePoint(32, 22), CurvePoint(64, 56), CurvePoint(128, 128),
                                        CurvePoint(192, 196), CurvePoint(255, 255)]
    public static let strongContrast = [CurvePoint(0, 0), CurvePoint(32, 16), CurvePoint(64, 50), CurvePoint(128, 128),
                                        CurvePoint(192, 202), CurvePoint(255, 255)]

    /// (name, points) in the menu's order.
    public static let presets: [(name: String, points: [CurvePoint])] = [
        ("Linear", linear), ("Medium Contrast", mediumContrast), ("Strong Contrast", strongContrast),
    ]

    /// The point in view space.
    public static func view(_ p: CurvePoint, side: Double) -> CGPoint {
        CGPoint(x: p.x / 255 * side, y: (1 - p.y / 255) * side)
    }

    /// The index (in `pts` sorted by x) of the point nearest `location`, if within `radius` view points.
    public static func pointIndex(near location: CGPoint, in pts: [CurvePoint], side: Double, radius: Double = 10) -> Int? {
        let s = pts.sorted { $0.x < $1.x }
        func d(_ i: Int) -> Double {
            let v = view(s[i], side: side)
            return hypot(v.x - location.x, v.y - location.y)
        }
        guard let i = s.indices.min(by: { d($0) < d($1) }), d(i) < radius else { return nil }
        return i
    }

    /// Whether the point at `index` (sorted by x) may go: never the two ends.
    public static func canRemove(_ index: Int, from pts: [CurvePoint]) -> Bool {
        pts.count > 2 && index > 0 && index < pts.count - 1
    }

    /// The points without the one at `index` (sorted by x); unchanged for an end point.
    public static func removing(_ index: Int, from pts: [CurvePoint]) -> [CurvePoint] {
        var s = pts.sorted { $0.x < $1.x }
        guard canRemove(index, from: s) else { return s }
        s.remove(at: index)
        return s
    }

    /// ⌥-drag: the point moves a quarter of the pointer's way (`delta` in view points, y down).
    public static func fineMove(_ origin: CurvePoint, by delta: CGSize, side: Double, factor: Double = 0.25) -> CurvePoint {
        CurvePoint(origin.x + delta.width / side * 255 * factor, origin.y - delta.height / side * 255 * factor)
    }

    /// The preset these points are, if any.
    public static func presetName(_ pts: [CurvePoint]) -> String? {
        let s = pts.sorted { $0.x < $1.x }
        if ToneCurve.isIdentity(s) { return "Linear" }
        return presets.first { $0.points == s }?.name
    }
}
