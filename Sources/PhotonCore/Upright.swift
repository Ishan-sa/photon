import Foundation

/// A guide line drawn on an edge that should end up straight. Coordinates are in
/// oriented source pixels.
public struct Guide: Codable, Equatable, Hashable, Sendable {
    public var x1, y1, x2, y2: Double
    public init(x1: Double, y1: Double, x2: Double, y2: Double) {
        self.x1 = x1; self.y1 = y1; self.x2 = x2; self.y2 = y2
    }
    /// Closer to vertical than horizontal.
    public var isVertical: Bool { abs(y2 - y1) >= abs(x2 - x1) }
}

/// Guided upright: finds rotate (+ vertical / horizontal) so every guide becomes straight.
public enum Upright {
    /// Angle (radians) of a guide away from its target direction after the homography.
    public static func residualAngle(_ g: Guide, _ H: Matrix3) -> Double {
        let a = H.apply(g.x1, g.y1), b = H.apply(g.x2, g.y2)
        let dx = b.x - a.x, dy = b.y - a.y
        if g.isVertical {
            return atan2(dx, abs(dy) == 0 ? 1e-9 : abs(dy)) * (dy >= 0 ? 1 : -1)
        }
        return atan2(dy, abs(dx) == 0 ? 1e-9 : abs(dx)) * (dx >= 0 ? 1 : -1)
    }

    public static func solve(_ p: TransformParams, guides: [Guide], width W: Double, height H: Double) -> TransformParams {
        guard !guides.isEmpty else { return p }
        let nV = guides.filter(\.isVertical).count
        let nH = guides.count - nV
        var keys: [WritableKeyPath<TransformParams, Double>] = [\.rotate]
        if nV >= 2 { keys.append(\.vertical) }
        if nH >= 2 { keys.append(\.horizontal) }

        func params(_ v: [Double]) -> TransformParams {
            var q = p
            for (i, k) in keys.enumerated() { q[keyPath: k] = v[i] }
            return q
        }
        func cost(_ v: [Double]) -> Double {
            let Hm = Geometry.buildH(params(v), width: W, height: H, s: 1)
            var c = 0.0
            for g in guides { let a = residualAngle(g, Hm); c += a * a }
            for (i, k) in keys.enumerated() {
                let lim = k == \TransformParams.rotate ? 10.0 : 100.0
                if abs(v[i]) > lim { c += pow(abs(v[i]) - lim, 2) }
            }
            return c
        }

        let n = keys.count
        var simplex: [[Double]] = [keys.map { p[keyPath: $0] }]
        for i in 0..<n {
            var q = simplex[0]
            q[i] += keys[i] == \TransformParams.rotate ? 1 : 10
            simplex.append(q)
        }
        var vals = simplex.map(cost)
        for _ in 0..<600 {
            let order = vals.indices.sorted { vals[$0] < vals[$1] }
            simplex = order.map { simplex[$0] }
            vals = order.map { vals[$0] }
            var cen = [Double](repeating: 0, count: n)
            for i in 0..<n { for j in 0..<n { cen[j] += simplex[i][j] / Double(n) } }
            let worst = simplex[n]
            let xr = (0..<n).map { cen[$0] + (cen[$0] - worst[$0]) }
            let fr = cost(xr)
            if fr < vals[0] {
                let xe = (0..<n).map { cen[$0] + 2 * (cen[$0] - worst[$0]) }
                let fe = cost(xe)
                if fe < fr { simplex[n] = xe; vals[n] = fe } else { simplex[n] = xr; vals[n] = fr }
            } else if fr < vals[n - 1] {
                simplex[n] = xr; vals[n] = fr
            } else {
                let xc = (0..<n).map { cen[$0] + 0.5 * (worst[$0] - cen[$0]) }
                let fc = cost(xc)
                if fc < vals[n] {
                    simplex[n] = xc; vals[n] = fc
                } else {
                    for i in 1...n {
                        simplex[i] = (0..<n).map { simplex[0][$0] + 0.5 * (simplex[i][$0] - simplex[0][$0]) }
                        vals[i] = cost(simplex[i])
                    }
                }
            }
            if abs(vals[n] - vals[0]) < 1e-14 { break }
        }
        let best = simplex[vals.indices.min { vals[$0] < vals[$1] }!]
        var out = p
        for (i, k) in keys.enumerated() { out[keyPath: k] = (best[i] * 100).rounded() / 100 }
        return out
    }
}
