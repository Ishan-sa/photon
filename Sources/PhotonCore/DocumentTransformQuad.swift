import CoreGraphics
import Foundation

// Projective placements (owner: transform agent): Free Transform's Skew, Distort and Perspective.
//
// A distorted layer maps its content rectangle onto a convex quad on the canvas with a
// homography (3×3, column vectors: p' = M·[x, y, 1]). `LayerTransform.distortion` stores the quad
// as corner offsets in content px before scale and rotation, so moving, scaling and rotating the
// layer carry its distortion along unchanged.

// MARK: - 3×3 helpers

extension Matrix3 {
    /// An affine map as a 3×3.
    public init(_ t: CGAffineTransform) {
        self.init([Double(t.a), Double(t.c), Double(t.tx), Double(t.b), Double(t.d), Double(t.ty), 0, 0, 1])
    }

    /// The point mapped (nil behind the horizon, where w ≤ 0).
    public func map(_ p: CGPoint) -> CGPoint? {
        let r = apply(Double(p.x), Double(p.y))
        guard r.w > 1e-12, r.x.isFinite, r.y.isFinite else { return nil }
        return CGPoint(x: r.x, y: r.y)
    }

    /// Scaled so the bottom-right entry is 1 (when it can be).
    public var normalized: Matrix3 {
        abs(m[8]) > 1e-15 ? Matrix3(m.map { $0 / m[8] }) : self
    }

    /// True when the map is affine (no perspective row).
    public var isAffine: Bool {
        let n = normalized.m
        return abs(n[6]) < 1e-12 && abs(n[7]) < 1e-12
    }

    /// The affine map, when it is one.
    public var affine: CGAffineTransform? {
        guard isAffine else { return nil }
        let n = normalized.m
        return CGAffineTransform(a: n[0], b: n[3], c: n[1], d: n[4], tx: n[2], ty: n[5])
    }

    /// The affine map that agrees with this one at `p` to first order (its tangent map there).
    public func tangent(at p: CGPoint) -> CGAffineTransform {
        let x = Double(p.x), y = Double(p.y)
        let X = m[0] * x + m[1] * y + m[2], Y = m[3] * x + m[4] * y + m[5], W = m[6] * x + m[7] * y + m[8]
        let w2 = W * W
        let a = (m[0] * W - X * m[6]) / w2, c = (m[1] * W - X * m[7]) / w2
        let b = (m[3] * W - Y * m[6]) / w2, d = (m[4] * W - Y * m[7]) / w2
        let q = CGPoint(x: X / W, y: Y / W)
        // q = J·p + t
        return CGAffineTransform(a: a, b: b, c: c, d: d, tx: Double(q.x) - (a * x + c * y), ty: Double(q.y) - (b * x + d * y))
    }

    /// The unit square (0,0) (1,0) (1,1) (0,1) → `q` (4 points, same order). nil if `q` is degenerate.
    public static func squareToQuad(_ q: [CGPoint]) -> Matrix3? {
        guard q.count == 4 else { return nil }
        let x0 = Double(q[0].x), y0 = Double(q[0].y), x1 = Double(q[1].x), y1 = Double(q[1].y)
        let x2 = Double(q[2].x), y2 = Double(q[2].y), x3 = Double(q[3].x), y3 = Double(q[3].y)
        let dx1 = x1 - x2, dx2 = x3 - x2, dx3 = x0 - x1 + x2 - x3
        let dy1 = y1 - y2, dy2 = y3 - y2, dy3 = y0 - y1 + y2 - y3
        var g = 0.0, h = 0.0
        if abs(dx3) > 1e-12 || abs(dy3) > 1e-12 {
            let den = dx1 * dy2 - dx2 * dy1
            guard abs(den) > 1e-12 else { return nil }
            g = (dx3 * dy2 - dx2 * dy3) / den
            h = (dx1 * dy3 - dx3 * dy1) / den
        }
        let M = Matrix3([x1 - x0 + g * x1, x3 - x0 + h * x3, x0,
                         y1 - y0 + g * y1, y3 - y0 + h * y3, y0,
                         g, h, 1])
        let det = M.m[0] * (M.m[4] * M.m[8] - M.m[5] * M.m[7]) - M.m[1] * (M.m[3] * M.m[8] - M.m[5] * M.m[6])
            + M.m[2] * (M.m[3] * M.m[7] - M.m[4] * M.m[6])
        return abs(det) > 1e-12 && det.isFinite ? M : nil
    }

    /// The rectangle `r` → quad `q` (corners top-left, top-right, bottom-right, bottom-left).
    public static func rect(_ r: CGRect, to q: [CGPoint]) -> Matrix3? {
        guard r.width > 0, r.height > 0, let S = squareToQuad(q) else { return nil }
        let toUnit = Matrix3([1 / Double(r.width), 0, -Double(r.minX) / Double(r.width),
                              0, 1 / Double(r.height), -Double(r.minY) / Double(r.height),
                              0, 0, 1])
        return S * toUnit
    }

    /// Quad `a` → quad `b` (corners in the same order).
    public static func quad(_ a: [CGPoint], to b: [CGPoint]) -> Matrix3? {
        guard let A = squareToQuad(a), let B = squareToQuad(b) else { return nil }
        return B * A.inverse()
    }
}

// MARK: - Quads

public enum Quad {
    /// True if the 4 points (in order) make a convex quad with some area: the only shapes Free
    /// Transform allows (anything else would fold the image over itself).
    public static func isConvex(_ q: [CGPoint]) -> Bool {
        guard q.count == 4 else { return false }
        var sign = 0.0
        for i in 0..<4 {
            let a = q[i], b = q[(i + 1) % 4], c = q[(i + 2) % 4]
            let cross = Double((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x))
            let scale = Double(hypot(b.x - a.x, b.y - a.y) * hypot(c.x - b.x, c.y - b.y))
            guard scale > 1e-9, abs(cross) > scale * 1e-6 else { return false }
            if sign == 0 { sign = cross } else if (sign > 0) != (cross > 0) { return false }
        }
        return true
    }

    /// True if `p` is inside the convex quad `q`.
    public static func contains(_ q: [CGPoint], _ p: CGPoint) -> Bool {
        guard q.count == 4 else { return false }
        var sign = 0.0
        for i in 0..<4 {
            let a = q[i], b = q[(i + 1) % 4]
            let cross = Double((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x))
            if abs(cross) < 1e-12 { continue }
            if sign == 0 { sign = cross } else if (sign > 0) != (cross > 0) { return false }
        }
        return true
    }

    /// Axis-aligned bounds of some points.
    public static func bounds(_ q: [CGPoint]) -> CGRect {
        guard let f = q.first else { return .null }
        var r = CGRect(origin: f, size: .zero)
        for p in q.dropFirst() { r = r.union(CGRect(origin: p, size: .zero)) }
        return r
    }

    /// The midpoints of the sides: top, right, bottom, left.
    public static func sideMidpoints(_ q: [CGPoint]) -> [CGPoint] {
        (0..<4).map { i in CGPoint(x: (q[i].x + q[(i + 1) % 4].x) / 2, y: (q[i].y + q[(i + 1) % 4].y) / 2) }
    }
}

// MARK: - Layer transforms

extension LayerTransform {
    /// Content px (top-left origin, size `content`) → canvas px, distortion included.
    public func homography(content: CGSize) -> Matrix3 {
        guard isDistorted, let H = Matrix3.rect(CGRect(origin: .zero, size: content), to: corners(content: content)) else {
            return Matrix3(affine(content: content))
        }
        return H
    }

    /// A content px point on the canvas (through the warp first, unless `warp` is false).
    public func toCanvas(_ p: CGPoint, content: CGSize, warp: Bool = true) -> CGPoint {
        let q = warp ? warped(p, content: content) : p
        guard isDistorted else { return q.applying(affine(content: content)) }
        return homography(content: content).map(q) ?? q.applying(affine(content: content))
    }

    /// A canvas px point in the content's own px (nil where the content's plane can't reach it,
    /// or a warp can't be undone there). Through the warp too, unless `warp` is false.
    public func toContent(_ p: CGPoint, content: CGSize, warp: Bool = true) -> CGPoint? {
        let q: CGPoint?
        if isDistorted { q = homography(content: content).inverse().map(p) } else { q = p.applying(affine(content: content).inverted()) }
        guard let q else { return nil }
        return warp ? unwarped(q, content: content) : q
    }

    /// The same placement with its corners moved to `q` (canvas px, top-left, top-right,
    /// bottom-right, bottom-left), keeping centre, scale and rotation. nil if `q` isn't a convex quad.
    public func settingCorners(_ q: [CGPoint], content: CGSize) -> LayerTransform? {
        guard Quad.isConvex(q) else { return nil }
        let inv = affine(content: content).inverted()
        let base = [CGPoint(x: 0, y: 0), CGPoint(x: content.width, y: 0),
                    CGPoint(x: content.width, y: content.height), CGPoint(x: 0, y: content.height)]
        var d: [Double] = []
        for (i, p) in q.enumerated() {
            let l = p.applying(inv)
            d.append(Double(l.x - base[i].x)); d.append(Double(l.y - base[i].y))
        }
        var t = self
        // noise from solving the map isn't a distortion
        let tol = 1e-4 * max(1, Double(max(content.width, content.height)) / 1000)
        t.distortion = d.contains(where: { abs($0) > tol }) ? d : nil
        return t
    }

    /// The same placement without Skew / Distort / Perspective.
    public var undistorted: LayerTransform { var t = self; t.distortion = nil; return t }

    /// The placement after the canvas is mapped by the projective map `H` (canvas px → canvas px).
    /// Exact: the corners land on `H` of the old corners. Centre, scale and rotation follow the
    /// map's tangent at the centre (so for affine maps they're as `applying(_:)` gives), and the
    /// rest becomes distortion. Returns self unchanged if the result would fold.
    public func applying(_ H: Matrix3, content: CGSize) -> LayerTransform {
        let old = corners(content: content)
        let mapped = old.compactMap { H.map($0) }
        guard mapped.count == 4 else { return self }
        let centre = toCanvas(CGPoint(x: content.width / 2, y: content.height / 2), content: content, warp: false)
        var t = undistorted.applying(H.affine ?? H.tangent(at: centre))
        // keep the distortion when the map is affine and similar (no new skew): only re-measure it
        if let s = t.settingCorners(mapped, content: content) { t = s } else { return self }
        return t
    }

    /// The placement after an affine map of the canvas, exactly (a skewing map becomes distortion).
    public func applying(_ m: CGAffineTransform, content: CGSize) -> LayerTransform {
        applying(Matrix3(m), content: content)
    }
}

// MARK: - Vector paths under projective maps

extension VectorPath {
    /// The path mapped by a homography: anchors and handles are mapped (straight segments stay
    /// exact; curves are a close approximation).
    public func applying(_ H: Matrix3) -> VectorPath {
        if let a = H.affine { return applying(a) }
        var v = self
        v.subpaths = subpaths.map { s in
            var s = s
            s.nodes = s.nodes.map { n in
                var n = n
                n.anchor = H.map(n.anchor) ?? n.anchor
                n.inHandle = H.map(n.inHandle) ?? n.inHandle
                n.outHandle = H.map(n.outHandle) ?? n.outHandle
                return n
            }
            return s
        }
        return v
    }
}
