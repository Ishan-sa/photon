import Foundation

/// Row-major 3×3 matrix used for homographies (points are column vectors [x, y, 1]).
public struct Matrix3: Equatable, Sendable {
    public var m: [Double]

    public init(_ m: [Double]) {
        precondition(m.count == 9)
        self.m = m
    }

    public static let identity = Matrix3([1, 0, 0, 0, 1, 0, 0, 0, 1])

    public static func translate(_ x: Double, _ y: Double) -> Matrix3 { Matrix3([1, 0, x, 0, 1, y, 0, 0, 1]) }
    public static func scale(_ sx: Double, _ sy: Double) -> Matrix3 { Matrix3([sx, 0, 0, 0, sy, 0, 0, 0, 1]) }

    public static func * (a: Matrix3, b: Matrix3) -> Matrix3 {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 {
                r[i * 3 + j] = a.m[i * 3] * b.m[j] + a.m[i * 3 + 1] * b.m[3 + j] + a.m[i * 3 + 2] * b.m[6 + j]
            }
        }
        return Matrix3(r)
    }

    public var determinant: Double {
        m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6])
    }

    public func inverse() -> Matrix3 {
        let a = m
        let A = a[4] * a[8] - a[5] * a[7]
        let B = -(a[3] * a[8] - a[5] * a[6])
        let C = a[3] * a[7] - a[4] * a[6]
        let det = a[0] * A + a[1] * B + a[2] * C
        let inv = 1 / det
        return Matrix3([
            A * inv, -(a[1] * a[8] - a[2] * a[7]) * inv, (a[1] * a[5] - a[2] * a[4]) * inv,
            B * inv, (a[0] * a[8] - a[2] * a[6]) * inv, -(a[0] * a[5] - a[2] * a[3]) * inv,
            C * inv, -(a[0] * a[7] - a[1] * a[6]) * inv, (a[0] * a[4] - a[1] * a[3]) * inv,
        ])
    }

    /// Homogeneous apply. Returns projected x, y and the w term (w ≤ 0 means behind the horizon).
    public func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double, w: Double) {
        let X = m[0] * x + m[1] * y + m[2]
        let Y = m[3] * x + m[4] * y + m[5]
        let W = m[6] * x + m[7] * y + m[8]
        return (X / W, Y / W, W)
    }

    public func isApproximatelyIdentity(_ eps: Double = 1e-9) -> Bool {
        zip(m, Matrix3.identity.m).allSatisfy { abs($0 - $1) < eps }
    }
}
