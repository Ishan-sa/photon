import CoreGraphics
import Foundation

// Photoshop's Warp (owner: warp agent): Free Transform ▸ Warp and Type ▸ Warp Text.
//
// A warp is one bicubic Bézier patch: 4×4 control points (4 corners, 8 edge handles, 4 inner
// points), normalised to the layer's content box (0…1, top-left origin). The patch maps the
// content's own (u, v) ∈ [0, 1]² onto warped content px; the layer's placement (centre, scale,
// rotation, Skew / Distort / Perspective) then takes those to the canvas. So moving, scaling
// or distorting a warped layer carries its warp along, and its linked mask warps with it.
//
// The presets (Arc, Flag, Twist…) are shapes fitted by a patch for the content's aspect ratio,
// with Bend, Horizontal / Vertical Distortion and an orientation, as in Photoshop. Custom
// stores its 16 points.

/// Photoshop's warp styles (Custom only for Free Transform ▸ Warp; Warp Text has the other 15).
public enum WarpStyle: String, Codable, CaseIterable, Sendable {
    case custom, arc, arcLower, arcUpper, arch, bulge, shellLower, shellUpper, flag, wave, fish, rise, fisheye, inflate, squeeze, twist

    public var label: String {
        switch self {
        case .custom: "Custom"
        case .arc: "Arc"
        case .arcLower: "Arc Lower"
        case .arcUpper: "Arc Upper"
        case .arch: "Arch"
        case .bulge: "Bulge"
        case .shellLower: "Shell Lower"
        case .shellUpper: "Shell Upper"
        case .flag: "Flag"
        case .wave: "Wave"
        case .fish: "Fish"
        case .rise: "Rise"
        case .fisheye: "Fisheye"
        case .inflate: "Inflate"
        case .squeeze: "Squeeze"
        case .twist: "Twist"
        }
    }

    /// The 15 Warp Text styles, in Photoshop's menu order.
    public static var presets: [WarpStyle] { allCases.filter { $0 != .custom } }

    /// Lenient: "arc lower", "arc-lower", "arcLower", "ArcLower", "fish eye".
    public static func named(_ s: String) -> WarpStyle? {
        let k = s.lowercased().filter { $0.isLetter }
        return allCases.first { $0.rawValue.lowercased() == k }
    }

    /// The CLI spelling (arc-lower).
    public var cliName: String {
        rawValue.reduce(into: "") { out, c in
            if c.isUppercase { out += "-" + c.lowercased() } else { out.append(c) }
        }
    }
}

/// A layer's warp: a preset style with Bend / Horizontal / Vertical Distortion (−100…100 %) and
/// an orientation, or a Custom patch.
public struct LayerWarp: Codable, Equatable, Hashable, Sendable {
    public var style: WarpStyle
    /// −100…100 %. Photoshop's default is 50.
    public var bend: Double
    public var horizontalDistortion: Double
    public var verticalDistortion: Double
    /// Photoshop's "Vertical" orientation: the preset bends across the other axis.
    public var vertical: Bool
    /// Custom: the control points as numbers x, y normalised to the content box (top-left
    /// origin), row by row from the top, left to right: 16 points, or (3C + 1) × (3R + 1) for a
    /// split warp (WarpMesh.swift). nil for presets.
    public var points: [Double]?
    /// Split Warp: the vertical and horizontal split lines (interior u / v positions, increasing);
    /// nil for an unsplit warp.
    public var columns: [Double]?
    public var rows: [Double]?

    public init(style: WarpStyle, bend: Double = 50, horizontalDistortion: Double = 0, verticalDistortion: Double = 0,
                vertical: Bool = false, points: [Double]? = nil, columns: [Double]? = nil, rows: [Double]? = nil) {
        self.style = style
        self.bend = LayerWarp.clamp(bend); self.horizontalDistortion = LayerWarp.clamp(horizontalDistortion)
        self.verticalDistortion = LayerWarp.clamp(verticalDistortion)
        self.vertical = vertical
        if style == .custom {
            let cs = LayerWarp.validSplits(columns), rs = LayerWarp.validSplits(rows)
            let n = (3 * (cs.count + 1) + 1) * (3 * (rs.count + 1) + 1) * 2
            if let p = points, p.count == n, p.allSatisfy(\.isFinite) {
                self.points = p; self.columns = cs.isEmpty ? nil : cs; self.rows = rs.isEmpty ? nil : rs
            } else if cs.isEmpty && rs.isEmpty {
                self.points = LayerWarp.validPoints(points) ?? WarpPatch.identity.numbers
            } else {
                let m = WarpMesh.identity(columns: cs, rows: rs)
                self.points = m.p.flatMap { [Double($0.x), Double($0.y)] }; self.columns = cs; self.rows = rs
            }
        } else {
            self.points = nil
        }
    }

    /// A Custom warp from a patch.
    public init(custom patch: WarpPatch) {
        self.init(style: .custom, bend: 0, points: patch.numbers)
    }

    /// A Custom warp from a (possibly split) mesh.
    public init(custom mesh: WarpMesh) {
        self.init(style: .custom, bend: 0, points: mesh.p.flatMap { [Double($0.x), Double($0.y)] },
                  columns: Array(mesh.us.dropFirst().dropLast()), rows: Array(mesh.vs.dropFirst().dropLast()))
    }

    /// Interior split positions, sorted, without near-duplicates.
    static func validSplits(_ s: [Double]?) -> [Double] {
        var out: [Double] = []
        for x in (s ?? []).filter({ $0.isFinite && $0 > 1e-4 && $0 < 1 - 1e-4 }).sorted() where out.last.map({ x - $0 > 1e-4 }) ?? true { out.append(x) }
        return out
    }

    enum CodingKeys: String, CodingKey { case style, bend, horizontalDistortion, verticalDistortion, vertical, points, columns, rows }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let style = ((try? c.decodeIfPresent(String.self, forKey: .style)) ?? nil).flatMap(WarpStyle.named) ?? .custom
        func n(_ k: CodingKeys, _ d: Double) -> Double { ((try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil).flatMap { $0.isFinite ? $0 : nil } ?? d }
        self.init(style: style, bend: n(.bend, 50), horizontalDistortion: n(.horizontalDistortion, 0),
                  verticalDistortion: n(.verticalDistortion, 0), vertical: ((try? c.decodeIfPresent(Bool.self, forKey: .vertical)) ?? nil) ?? false,
                  points: (try? c.decodeIfPresent([Double].self, forKey: .points)) ?? nil,
                  columns: (try? c.decodeIfPresent([Double].self, forKey: .columns)) ?? nil,
                  rows: (try? c.decodeIfPresent([Double].self, forKey: .rows)) ?? nil)
    }

    static func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, -100), 100) : 0 }

    static func validPoints(_ p: [Double]?) -> [Double]? {
        guard let p, p.count == 32, p.allSatisfy(\.isFinite) else { return nil }
        return p
    }

    /// No visible change (a preset at bend 0 with no distortion, or the flat Custom grid).
    public var isIdentity: Bool {
        if style == .custom { return customMesh?.isIdentity(1e-9) ?? true }
        return abs(bend) < 1e-9 && abs(horizontalDistortion) < 1e-9 && abs(verticalDistortion) < 1e-9
    }

    /// The patch for a content box of `content` px (presets depend on its aspect ratio).
    public func patch(content: CGSize) -> WarpPatch {
        if style == .custom { return customMesh.map { $0.patch(0, 0) } ?? .identity }
        let k = Double(max(content.height, 1e-6) / max(content.width, 1e-6))
        return WarpPresets.patch(self, aspect: k)
    }

    /// The Custom warp's grid (nil for presets).
    public var customMesh: WarpMesh? {
        guard style == .custom, let n = points, n.count % 2 == 0 else { return nil }
        let pts = stride(from: 0, to: n.count, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
        return WarpMesh(us: [0] + (columns ?? []) + [1], vs: [0] + (rows ?? []) + [1], points: pts)
    }

    /// The warp as a grid of patches (one patch for presets and unsplit warps).
    public func mesh(content: CGSize) -> WarpMesh {
        if style == .custom { return customMesh ?? WarpMesh(.identity) }
        return WarpMesh(patch(content: content))
    }

    /// True for a Split Warp.
    public var isSplit: Bool { style == .custom && ((columns?.isEmpty == false) || (rows?.isEmpty == false)) }

    /// A short description (CLI, History).
    public var summary: String {
        if style == .custom { return isSplit ? "custom split \((columns?.count ?? 0) + 1)×\((rows?.count ?? 0) + 1)" : "custom" }
        var s = "\(style.cliName) bend=\(fmt(bend))"
        if horizontalDistortion != 0 { s += " h=\(fmt(horizontalDistortion))" }
        if verticalDistortion != 0 { s += " v=\(fmt(verticalDistortion))" }
        if vertical { s += " vertical" }
        return s
    }

    private func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
}

// MARK: - The patch

/// A bicubic Bézier patch on the unit square: `p[j * 4 + i]` is the control point in column i
/// (along u, left to right) and row j (along v, top to bottom), normalised (top-left origin).
public struct WarpPatch: Equatable, Hashable, Sendable {
    public var p: [CGPoint]

    public init(_ p: [CGPoint]) {
        precondition(p.count == 16)
        self.p = p
    }

    public init?(numbers n: [Double]) {
        guard n.count == 32, n.allSatisfy(\.isFinite) else { return nil }
        p = (0..<16).map { CGPoint(x: n[$0 * 2], y: n[$0 * 2 + 1]) }
    }

    public var numbers: [Double] { p.flatMap { [Double($0.x), Double($0.y)] } }

    /// The flat grid (each point at thirds): the identity map.
    public static let identity = WarpPatch((0..<16).map { CGPoint(x: Double($0 % 4) / 3, y: Double($0 / 4) / 3) })

    public func isIdentity(_ tol: Double) -> Bool {
        zip(p, WarpPatch.identity.p).allSatisfy { abs($0.x - $1.x) <= tol && abs($0.y - $1.y) <= tol }
    }

    public subscript(i: Int, j: Int) -> CGPoint {
        get { p[j * 4 + i] }
        set { p[j * 4 + i] = newValue }
    }

    /// Cubic Bernstein basis and its derivative at t.
    @inline(__always) static func basis(_ t: Double) -> (b: (Double, Double, Double, Double), d: (Double, Double, Double, Double)) {
        let s = 1 - t
        return ((s * s * s, 3 * t * s * s, 3 * t * t * s, t * t * t),
                (-3 * s * s, 3 * s * s - 6 * t * s, 6 * t * s - 3 * t * t, 3 * t * t))
    }

    @inline(__always) static func arr(_ b: (Double, Double, Double, Double)) -> [Double] { [b.0, b.1, b.2, b.3] }

    /// The patch at (u, v) (normalised; outside [0, 1]² it extends the polynomial).
    public func point(_ u: Double, _ v: Double) -> CGPoint { eval(u, v).p }

    /// The point and its partial derivatives along u and v.
    public func eval(_ u: Double, _ v: Double) -> (p: CGPoint, du: CGPoint, dv: CGPoint) {
        let bu = WarpPatch.basis(u), bv = WarpPatch.basis(v)
        let Bu = WarpPatch.arr(bu.b), Du = WarpPatch.arr(bu.d), Bv = WarpPatch.arr(bv.b), Dv = WarpPatch.arr(bv.d)
        var x = 0.0, y = 0.0, xu = 0.0, yu = 0.0, xv = 0.0, yv = 0.0
        for j in 0..<4 {
            for i in 0..<4 {
                let q = p[j * 4 + i]
                let w = Bu[i] * Bv[j], wu = Du[i] * Bv[j], wv = Bu[i] * Dv[j]
                x += w * q.x; y += w * q.y
                xu += wu * q.x; yu += wu * q.y
                xv += wv * q.x; yv += wv * q.y
            }
        }
        return (CGPoint(x: x, y: y), CGPoint(x: xu, y: yu), CGPoint(x: xv, y: yv))
    }

    /// The (u, v) the patch maps to `q` (normalised), by Newton's method from the nearest point of
    /// a coarse grid (or `guess`). It may lie outside [0, 1]² (the polynomial extended): callers
    /// test that. nil if it doesn't converge (far outside a strongly bent patch).
    public func inverse(_ q: CGPoint, guess: CGPoint? = nil, tolerance: Double = 1e-10) -> CGPoint? {
        var starts: [CGPoint] = []
        if let guess { starts.append(guess) }
        // nearest samples of a coarse grid (a bit past the square, for points just outside)
        var cands: [(d: Double, uv: CGPoint)] = []
        let n = 10
        for j in 0...n {
            for i in 0...n {
                let u = -0.2 + 1.4 * Double(i) / Double(n), v = -0.2 + 1.4 * Double(j) / Double(n)
                let s = point(u, v)
                cands.append((Double(hypot(s.x - q.x, s.y - q.y)), CGPoint(x: u, y: v)))
            }
        }
        cands.sort { $0.d < $1.d }
        starts += cands.prefix(5).map(\.uv)
        // a bent patch's polynomial can reach a spot twice (once from outside the square): keep
        // the answer inside [0, 1]², or the one nearest to it
        func outside(_ p: CGPoint) -> Double {
            max(0, -Double(p.x), Double(p.x) - 1) + max(0, -Double(p.y), Double(p.y) - 1)
        }
        var best: (o: Double, r: Double, uv: CGPoint)?
        for s in starts {
            guard let r = newton(q, from: s, tolerance: tolerance), r.r < 1e-6 else { continue }
            let o = outside(r.uv)
            if o == 0, r.r <= tolerance { return r.uv }
            if best == nil || o < best!.o - 1e-9 || (abs(o - best!.o) <= 1e-9 && r.r < best!.r) { best = (o, r.r, r.uv) }
        }
        return best?.uv
    }

    func newton(_ q: CGPoint, from s: CGPoint, tolerance: Double) -> (r: Double, uv: CGPoint)? {
        var u = Double(s.x), v = Double(s.y)
        var e = eval(u, v)
        var rx = Double(q.x - e.p.x), ry = Double(q.y - e.p.y)
        var r = (rx * rx + ry * ry).squareRoot()
        for _ in 0..<40 {
            if r <= tolerance { break }
            let a = Double(e.du.x), b = Double(e.dv.x), c = Double(e.du.y), d = Double(e.dv.y)
            let det = a * d - b * c
            guard abs(det) > 1e-14 else { return nil }
            let du = (d * rx - b * ry) / det, dv = (-c * rx + a * ry) / det
            // damped: halve the step until the residual drops
            var step = 1.0
            var accepted = false
            for _ in 0..<12 {
                let nu = u + du * step, nv = v + dv * step
                let ne = eval(nu, nv)
                let nrx = Double(q.x - ne.p.x), nry = Double(q.y - ne.p.y)
                let nr = (nrx * nrx + nry * nry).squareRoot()
                if nr < r {
                    u = nu; v = nv; e = ne; rx = nrx; ry = nry; r = nr
                    accepted = true
                    break
                }
                step *= 0.5
            }
            if !accepted { break }
            if abs(u) > 50 || abs(v) > 50 { return nil }
        }
        return (r, CGPoint(x: u, y: v))
    }

    /// Bounds of the patch over (u, v) ∈ `domain` (sampled: the curve itself, not its hull).
    public func bounds(domain: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), steps: Int = 16) -> CGRect {
        var r = CGRect.null
        for j in 0...steps {
            for i in 0...steps where j == 0 || j == steps || i == 0 || i == steps {
                let u = Double(domain.minX) + Double(domain.width) * Double(i) / Double(steps)
                let v = Double(domain.minY) + Double(domain.height) * Double(j) / Double(steps)
                r = r.union(CGRect(origin: point(u, v), size: .zero))
            }
        }
        // a bend can push the inside past the outline (twist, fisheye)
        for j in 1..<4 {
            for i in 1..<4 {
                let q = point(Double(domain.minX) + Double(domain.width) * Double(i) / 4, Double(domain.minY) + Double(domain.height) * Double(j) / 4)
                r = r.union(CGRect(origin: q, size: .zero))
            }
        }
        return r
    }

    /// The outline (top, right, bottom, left edges, clockwise), `steps` segments per edge.
    public func outline(steps: Int = 24) -> [CGPoint] {
        var out: [CGPoint] = []
        for i in 0..<steps { out.append(point(Double(i) / Double(steps), 0)) }
        for i in 0..<steps { out.append(point(1, Double(i) / Double(steps))) }
        for i in 0..<steps { out.append(point(1 - Double(i) / Double(steps), 1)) }
        for i in 0..<steps { out.append(point(0, 1 - Double(i) / Double(steps))) }
        return out
    }

    /// Largest stretch of the patch in normalised units per (u, v) unit, along u and v
    /// (for rendering resolution).
    public func maxStretch() -> (u: Double, v: Double) {
        var su = 0.0, sv = 0.0
        for j in 0...6 {
            for i in 0...6 {
                let e = eval(Double(i) / 6, Double(j) / 6)
                su = max(su, Double(hypot(e.du.x, e.du.y))); sv = max(sv, Double(hypot(e.dv.x, e.dv.y)))
            }
        }
        return (su, sv)
    }

    // MARK: Editing (Custom)

    /// The control point indices of the corners (top-left, top-right, bottom-right, bottom-left).
    public static let cornerIndices = [0, 3, 15, 12]

    /// Is index `k` a corner, an edge handle or an inner point?
    public enum Role { case corner, handle, inner }
    public static func role(_ k: Int) -> Role {
        let i = k % 4, j = k / 4
        let edgeI = i == 0 || i == 3, edgeJ = j == 0 || j == 3
        if edgeI && edgeJ { return .corner }
        if edgeI || edgeJ { return .handle }
        return .inner
    }

    /// The handles that move with a corner (its two edge handles).
    public static func handles(ofCorner k: Int) -> [Int] {
        switch k {
        case 0: [1, 4]
        case 3: [2, 7]
        case 15: [14, 11]
        case 12: [13, 8]
        default: []
        }
    }

    /// The patch with control point `k` moved by `d` (normalised). A corner carries its handles.
    public func moving(point k: Int, by d: CGPoint) -> WarpPatch {
        var out = self
        guard p.indices.contains(k) else { return out }
        out.p[k] = CGPoint(x: p[k].x + d.x, y: p[k].y + d.y)
        for h in WarpPatch.handles(ofCorner: k) { out.p[h] = CGPoint(x: p[h].x + d.x, y: p[h].y + d.y) }
        return out
    }

    /// Dragging the surface itself at (u, v) by `d`: the smallest change of the control points
    /// that moves that spot of the patch exactly by `d` (each point by its influence there).
    public func bending(at u: Double, _ v: Double, by d: CGPoint) -> WarpPatch {
        let Bu = WarpPatch.arr(WarpPatch.basis(u).b), Bv = WarpPatch.arr(WarpPatch.basis(v).b)
        var w = [Double](repeating: 0, count: 16)
        var ss = 0.0
        for j in 0..<4 { for i in 0..<4 { w[j * 4 + i] = Bu[i] * Bv[j]; ss += w[j * 4 + i] * w[j * 4 + i] } }
        guard ss > 1e-12 else { return self }
        var out = self
        for k in 0..<16 {
            let f = w[k] / ss
            out.p[k] = CGPoint(x: p[k].x + d.x * f, y: p[k].y + d.y * f)
        }
        return out
    }

    /// Normalised → content px.
    public func scaled(to size: CGSize) -> WarpPatch {
        WarpPatch(p.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) })
    }
}

// MARK: - Presets

/// The 15 preset shapes, fitted by a patch. Each is a map of the content box (width 1, height
/// `k` = height / width, y down) built from Bend; then H / V Distortion taper it like a
/// perspective. The corners land exactly on the shape's corners; the rest is a least-squares fit
/// (the edges weighted up so the outline follows the shape closely).
enum WarpPresets {
    static func patch(_ w: LayerWarp, aspect k0: Double) -> WarpPatch {
        let b = w.bend / 100
        let k = min(max(k0, 1e-3), 1e3)
        // in the frame of the bend: width 1, height kk (transposed for Vertical)
        let kk = w.vertical ? 1 / k : k
        let shape: (Double, Double) -> CGPoint = { u, v in
            // normalised (u, v) → frame → bent → normalised
            if w.vertical {
                let q = bend(w.style, b, x: v, y: u * kk, k: kk)
                return CGPoint(x: Double(q.y) / kk, y: Double(q.x))
            }
            let q = bend(w.style, b, x: u, y: v * kk, k: kk)
            return CGPoint(x: Double(q.x), y: Double(q.y) / kk)
        }
        let taper = WarpPresets.taper(h: w.horizontalDistortion / 100, v: w.verticalDistortion / 100)
        let f: (Double, Double) -> CGPoint = { u, v in
            let q = shape(u, v)
            return taper.flatMap { $0.map(q) } ?? q
        }
        if w.style == .custom { return .identity }
        if abs(b) < 1e-12 && taper == nil { return .identity }
        return fit(f)
    }

    /// Horizontal / Vertical Distortion: the unit square onto a trapezoid (perspective), nil for none.
    static func taper(h: Double, v: Double) -> Matrix3? {
        guard abs(h) > 1e-12 || abs(v) > 1e-12 else { return nil }
        let c = 0.8
        let lh = 1 - h * c, rh = 1 + h * c       // left / right side heights
        let tw = 1 - v * c, bw = 1 + v * c       // top / bottom widths
        let s = max(lh, rh, tw, bw)              // keep it inside about the same box
        let q = [CGPoint(x: 0.5 - 0.5 * tw / s, y: 0.5 - 0.5 * lh / s), CGPoint(x: 0.5 + 0.5 * tw / s, y: 0.5 - 0.5 * rh / s),
                 CGPoint(x: 0.5 + 0.5 * bw / s, y: 0.5 + 0.5 * rh / s), CGPoint(x: 0.5 - 0.5 * bw / s, y: 0.5 + 0.5 * lh / s)]
        return Matrix3.squareToQuad(q)
    }

    /// One style's shape at bend `b` (−1…1): a point of the frame (width 1, height k, y down) → where it goes.
    static func bend(_ style: WarpStyle, _ b: Double, x: Double, y: Double, k: Double) -> CGPoint {
        let X = x - 0.5, s = 2 * X                 // −0.5…0.5, −1…1
        let t = y / k                              // 0 top … 1 bottom
        let Yc = y - k / 2
        let dy = 2 * Yc / k                        // −1…1
        let amp = b * min(0.9 * k, 0.4)            // edge displacement at 100 %, in widths
        let hump = 1 - s * s
        switch style {
        case .custom:
            return CGPoint(x: x, y: y)
        case .arc:
            if b < 0 {   // the mirror image: bends down
                let q = bend(.arc, -b, x: x, y: k - y, k: k)
                return CGPoint(x: q.x, y: k - q.y)
            }
            var th = b * .pi                       // 100 % sweeps half a circle (wide content)
            // tall content: the inner edge keeps about a third of the middle's radius (no fan to a point)
            let thMax = 1.3 / k
            th = thMax * tanh(th / thMax)
            guard th > 1e-9 else { return CGPoint(x: x, y: y) }
            let R = 1 / th                         // the middle line keeps its length
            let phi = X * th
            let r = R + (k / 2 - y)
            return CGPoint(x: 0.5 + r * sin(phi), y: k / 2 + R - r * cos(phi))
        case .arcLower:
            return CGPoint(x: x, y: y + t * amp * hump)
        case .arcUpper:
            return CGPoint(x: x, y: y - (1 - t) * amp * hump)
        case .arch:
            return CGPoint(x: x + X * 0.15 * b * (t - 0.5), y: y - amp * hump)
        case .bulge:
            return CGPoint(x: x, y: y + (2 * t - 1) * amp * hump)
        case .shellLower:
            let c = min(max(0.6 * b, -1), 0.9)
            return CGPoint(x: 0.5 + X * (1 + 0.25 * b * t), y: y * (1 - c * s * s))
        case .shellUpper:
            let c = min(max(0.6 * b, -1), 0.9)
            return CGPoint(x: 0.5 + X * (1 + 0.25 * b * (1 - t)), y: k - (k - y) * (1 - c * s * s))
        case .flag:
            return CGPoint(x: x, y: y - 0.8 * amp * sin(2 * .pi * x))
        case .wave:
            // the top waves more than the bottom: the band's thickness waves too, the ends stay put
            return CGPoint(x: x, y: y - 0.8 * amp * sin(2 * .pi * x) * (1.25 - 0.75 * t))
        case .fish:
            return CGPoint(x: x, y: k / 2 + Yc * (1 + 0.5 * b * sin(2 * .pi * x)))
        case .rise:
            return CGPoint(x: x, y: y - 0.8 * amp * sin(.pi * X))
        case .fisheye:
            let r2 = (s * s + dy * dy) / 2
            let f = 1 + 0.55 * b * (1 - r2)       // more and a single patch folds near the corners
            return CGPoint(x: 0.5 + X * f, y: k / 2 + Yc * f)
        case .inflate:
            return CGPoint(x: 0.5 + X * (1 + 0.5 * b * (1 - dy * dy)), y: k / 2 + Yc * (1 + 0.5 * b * hump))
        case .squeeze:
            return CGPoint(x: 0.5 + X * (1 - 0.5 * b * (1 - dy * dy)), y: k / 2 + Yc * (1 + 0.5 * b * hump))
        case .twist:
            let rmax = (0.25 + k * k / 4).squareRoot()
            let r = min((X * X + Yc * Yc).squareRoot() / rmax, 1)
            let a = b * (.pi / 2) * (1 - r) * (1 - r)
            let ca = cos(a), sa = sin(a)
            return CGPoint(x: 0.5 + X * ca - Yc * sa, y: k / 2 + X * sa + Yc * ca)
        }
    }

    // The fit: samples on a grid, corners fixed.
    static let n = 9
    static let samples: [(u: Double, v: Double, w: Double)] = {
        var s: [(Double, Double, Double)] = []
        for j in 0..<n {
            for i in 0..<n {
                let edge = i == 0 || j == 0 || i == n - 1 || j == n - 1
                s.append((Double(i) / Double(n - 1), Double(j) / Double(n - 1), edge ? 3 : 1))
            }
        }
        return s
    }()
    static let free: [Int] = (0..<16).filter { !WarpPatch.cornerIndices.contains($0) }

    /// Basis weights per sample (16 each).
    static let basis: [[Double]] = samples.map { s in
        let bu = WarpPatch.arr(WarpPatch.basis(s.u).b), bv = WarpPatch.arr(WarpPatch.basis(s.v).b)
        return (0..<16).map { bu[$0 % 4] * bv[$0 / 4] }
    }

    /// (BᵀWB)⁻¹BᵀW for the 12 free points: 12 × samples.
    static let solver: [[Double]] = {
        let m = free.count, ns = samples.count
        var A = [[Double]](repeating: [Double](repeating: 0, count: m), count: m)
        for a in 0..<m { for c in 0..<m { var acc = 0.0; for s in 0..<ns { acc += samples[s].w * basis[s][free[a]] * basis[s][free[c]] }; A[a][c] = acc } }
        let inv = invert(A)
        var out = [[Double]](repeating: [Double](repeating: 0, count: ns), count: m)
        for a in 0..<m {
            for s in 0..<ns {
                var acc = 0.0
                for c in 0..<m { acc += inv[a][c] * basis[s][free[c]] }
                out[a][s] = acc * samples[s].w
            }
        }
        return out
    }()

    static func fit(_ f: (Double, Double) -> CGPoint) -> WarpPatch {
        var p = WarpPatch.identity.p
        // corners exactly
        for c in WarpPatch.cornerIndices { p[c] = f(Double(c % 4) / 3, Double(c / 4) / 3) }
        // the rest: least squares on what the corners don't already give
        let res: [CGPoint] = samples.indices.map { s in
            let q = f(samples[s].u, samples[s].v)
            var x = Double(q.x), y = Double(q.y)
            for c in WarpPatch.cornerIndices { x -= basis[s][c] * Double(p[c].x); y -= basis[s][c] * Double(p[c].y) }
            return CGPoint(x: x, y: y)
        }
        for (a, k) in free.enumerated() {
            var x = 0.0, y = 0.0
            for s in samples.indices { x += solver[a][s] * Double(res[s].x); y += solver[a][s] * Double(res[s].y) }
            p[k] = CGPoint(x: x, y: y)
        }
        return WarpPatch(p)
    }

    /// Gauss–Jordan with partial pivoting (small, well-conditioned systems).
    static func invert(_ a: [[Double]]) -> [[Double]] {
        let n = a.count
        var m = a.map { $0 + [Double](repeating: 0, count: n) }
        for i in 0..<n { m[i][n + i] = 1 }
        for c in 0..<n {
            var piv = c
            for r in c..<n where abs(m[r][c]) > abs(m[piv][c]) { piv = r }
            m.swapAt(c, piv)
            let d = m[c][c]
            guard abs(d) > 1e-300 else { continue }
            for j in 0..<(2 * n) { m[c][j] /= d }
            for r in 0..<n where r != c {
                let f = m[r][c]
                if f != 0 { for j in 0..<(2 * n) { m[r][j] -= f * m[c][j] } }
            }
        }
        return m.map { Array($0[n...]) }
    }
}

// MARK: - Placements

extension LayerTransform {
    /// True when a warp (other than the flat grid) bends the content.
    public var isWarped: Bool { warp.map { !$0.isIdentity } ?? false }

    /// The warp's patches in normalised content coordinates (nil without a warp).
    public func warpMesh(content: CGSize) -> WarpMesh? {
        guard let w = warp, !w.isIdentity else { return nil }
        return w.mesh(content: content)
    }

    /// A content px point after the warp (still content px, before the placement).
    public func warped(_ p: CGPoint, content: CGSize) -> CGPoint {
        guard let W = warpMesh(content: content), content.width > 0, content.height > 0 else { return p }
        let q = W.point(Double(p.x / content.width), Double(p.y / content.height))
        return CGPoint(x: q.x * content.width, y: q.y * content.height)
    }

    /// Back from warped content px to the content's own px (nil where Newton can't find it).
    public func unwarped(_ p: CGPoint, content: CGSize) -> CGPoint? {
        guard let W = warpMesh(content: content), content.width > 0, content.height > 0 else { return p }
        guard let uv = W.inverse(CGPoint(x: p.x / content.width, y: p.y / content.height)) else { return nil }
        return CGPoint(x: uv.x * content.width, y: uv.y * content.height)
    }

    /// The warped outline on the canvas (clockwise from the top-left corner).
    public func warpedOutline(content: CGSize, steps: Int = 24) -> [CGPoint] {
        guard let W = warpMesh(content: content) else { return corners(content: content) }
        return W.outline(steps: steps).map { toCanvas(CGPoint(x: $0.x * content.width, y: $0.y * content.height), content: content, warp: false) }
    }
}

extension LayerContent {
    /// The layer's placement with its warp: a text layer's Warp Text (`TextContent.warp`) wins
    /// over a warp on its transform.
    public var placement: LayerTransform? {
        guard var t = transform else { return nil }
        if case .text(let x) = self, let w = x.warp { t.warp = w }
        return t
    }

    /// The warp the layer shows (Warp Text for text layers, else the transform's).
    public var effectiveWarp: LayerWarp? {
        guard let w = placement?.warp, !w.isIdentity else { return nil }
        return w
    }

    /// Sets the layer's warp where it lives: Warp Text on text layers, the transform otherwise.
    public mutating func setWarp(_ w: LayerWarp?) {
        let v = (w?.isIdentity ?? true) ? nil : w
        switch self {
        case .text(var x):
            x.warp = v
            x.transform.warp = nil
            self = .text(x)
        default:
            guard var t = transform else { return }
            t.warp = v
            transform = t
        }
    }
}

// MARK: - Vector paths through a warp

extension VectorPath {
    /// The path with every point sent through `f`, each segment split in `pieces` so curves
    /// follow a non-linear map closely.
    public func mapped(pieces: Int = 8, _ f: (CGPoint) -> CGPoint) -> VectorPath {
        var v = self
        v.subpaths = subpaths.map { s in
            var s = s
            let ns = s.nodes
            guard ns.count > 1 else {
                s.nodes = ns.map { n in var n = n; n.anchor = f(n.anchor); n.inHandle = f(n.inHandle); n.outHandle = f(n.outHandle); return n }
                return s
            }
            let segs = s.closed ? ns.count : ns.count - 1
            let first = f(ns[0].anchor)
            var out = [PathNode(first, in: f(ns[0].inHandle), out: first)]
            for i in 0..<segs {
                let a = ns[i], b = ns[(i + 1) % ns.count]
                let c = [a.anchor, a.outHandle, b.inHandle, b.anchor]
                for k in 0..<pieces {
                    let piece = VectorPath.sub(c, Double(k) / Double(pieces), Double(k + 1) / Double(pieces)).map(f)
                    out[out.count - 1].outHandle = piece[1]
                    out.append(PathNode(piece[3], in: piece[2], out: piece[3]))
                }
            }
            if s.closed, out.count > 2, let last = out.popLast() {
                out[0].inHandle = last.inHandle   // the last point is the first again
            }
            s.nodes = out
            return s
        }
        return v
    }

    /// The part of a cubic between t0 and t1 (de Casteljau).
    static func sub(_ c: [CGPoint], _ t0: Double, _ t1: Double) -> [CGPoint] {
        func split(_ c: [CGPoint], _ t: Double) -> ([CGPoint], [CGPoint]) {
            func l(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
            let p01 = l(c[0], c[1]), p12 = l(c[1], c[2]), p23 = l(c[2], c[3])
            let p012 = l(p01, p12), p123 = l(p12, p23), m = l(p012, p123)
            return ([c[0], p01, p012, m], [m, p123, p23, c[3]])
        }
        let right = t0 > 0 ? split(c, t0).1 : c
        guard t1 < 1 else { return right }
        let tt = (t1 - t0) / max(1 - t0, 1e-12)
        return split(right, tt).0
    }
}
