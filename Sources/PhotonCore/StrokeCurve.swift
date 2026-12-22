import CoreGraphics

/// Turns the pointer's positions into a smooth line while it moves. The pointer is only seen
/// now and then, so joining its positions with straight segments gives a fast curve corners.
/// This runs a curve through the middles of the segments, each position pulling it round
/// (quadratic Béziers), and adds only the points the bend needs: a straight line stays as it was.
public struct StrokeCurve: Sendable {
    /// How far (canvas px) the points may lie off the true curve.
    public var tolerance: CGFloat
    private var a: (p: CGPoint, pressure: Double)?       // where the curve has got to
    private var c: (p: CGPoint, pressure: Double)?       // the last position

    public init(tolerance: CGFloat = 0.25) { self.tolerance = max(tolerance, 0.01) }

    /// The next position; returns the points to add to the stroke. The curve reaches halfway to
    /// it: `finish` goes the rest of the way.
    public mutating func add(_ p: CGPoint, pressure: Double = 1) -> [(CGPoint, Double)] {
        guard let a, let c else {
            a = (p, pressure); c = (p, pressure)
            return [(p, pressure)]
        }
        guard p != c.p else { return [] }
        let m = CGPoint(x: (c.p.x + p.x) / 2, y: (c.p.y + p.y) / 2), mp = (c.pressure + pressure) / 2
        defer { self.a = (m, mp); self.c = (p, pressure) }
        let bend = hypot(a.p.x - 2 * c.p.x + m.x, a.p.y - 2 * c.p.y + m.y) / 4
        // evenly spaced and in line: nothing between is needed
        let cross = abs((c.p.x - a.p.x) * (m.y - a.p.y) - (c.p.y - a.p.y) * (m.x - a.p.x)), len = hypot(m.x - a.p.x, m.y - a.p.y)
        let off = len > 0 ? cross / len : hypot(c.p.x - a.p.x, c.p.y - a.p.y)
        let n = off <= tolerance / 2 ? 1 : min(32, max(1, Int((bend / tolerance).squareRoot().rounded(.up))))
        return (1...n).map { i in
            let t = CGFloat(i) / CGFloat(n), u = 1 - t
            return (CGPoint(x: u * u * a.p.x + 2 * u * t * c.p.x + t * t * m.x, y: u * u * a.p.y + 2 * u * t * c.p.y + t * t * m.y),
                    Double(u) * a.pressure + Double(t) * mp)
        }
    }

    /// The end of the stroke: on to the last position.
    public mutating func finish() -> [(CGPoint, Double)] {
        guard let a, let c, a.p != c.p else { return [] }
        self.a = c
        return [(c.p, c.pressure)]
    }
}
