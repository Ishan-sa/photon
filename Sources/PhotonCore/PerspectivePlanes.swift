import CoreGraphics
import Foundation
import simd

// Vanishing Point's planes. The first of a set is four corners put on the picture; the others hang on an
// edge of another at an angle. A set is one camera's view of flat rectangles joined at their edges, so it
// also unfolds onto one sheet of paper ("flat" coordinates, about canvas px where the first plane is):
// what is copied, painted or measured there runs round the corners as it does on the real thing.

public struct PerspectivePlane: Codable, Equatable, Identifiable, Sendable {
    /// Where a plane hangs on another.
    public struct Fold: Codable, Equatable, Sendable {
        public var parent: UUID
        /// The parent's edge: 0 from its first corner to its second, and so on round.
        public var edge: Int
        /// The part of the edge it covers, 0…1.
        public var from: Double, to: Double
        /// How far it reaches from the edge, in edge lengths.
        public var depth: Double
        /// Degrees between the two: 90 and 270 square to each other (going away and coming closer), 180 one flat plane.
        public var angle: Double
        public init(parent: UUID, edge: Int, from: Double = 0, to: Double = 1, depth: Double = 0.5, angle: Double = 90) {
            self.parent = parent; self.edge = edge; self.from = from; self.to = to; self.depth = depth; self.angle = angle
        }
    }

    public var id = UUID()
    /// Canvas px, in order round it. Empty for one that hangs on another.
    public var corners: [CGPoint]
    public var fold: Fold?
    /// The middle of the camera's view, canvas px, when that isn't the canvas's middle (a picture cropped since).
    public var centre: CGPoint?
    /// The lens, canvas px, for when the corners alone don't tell (a wall whose uprights are upright): nil, the canvas's longer side.
    public var lens: Double?

    public init(_ corners: [CGPoint]) { self.corners = corners }
    public init(_ fold: Fold) { corners = []; self.fold = fold }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        corners = (try? c.decodeIfPresent([CGPoint].self, forKey: .corners)) ?? []
        fold = try? c.decodeIfPresent(Fold.self, forKey: .fold)
        centre = try? c.decodeIfPresent(CGPoint.self, forKey: .centre)
        lens = (try? c.decodeIfPresent(Double.self, forKey: .lens)).flatMap { $0.isFinite && $0 > 1 ? $0 : nil }
        guard fold != nil || (corners.count == 4 && corners.allSatisfy { $0.x.isFinite && $0.y.isFinite && abs($0.x) < 1e7 && abs($0.y) < 1e7 }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "A plane has four corners or hangs on another."))
        }
    }

    /// Whether four corners can be a rectangle seen in perspective.
    public enum Quality: String, Sendable {
        /// Blue in Photoshop: a good plane; yellow: no camera sees a rectangle so; red: not a plane at all.
        case good, doubtful, invalid
    }
}

/// A set of joined planes, worked out for a canvas.
public struct PerspectiveSet: Sendable {
    public struct Face: Sendable, Equatable {
        /// nil: the canvas itself.
        public var id: UUID?
        /// Its size in flat units; (0, 0) is its first corner.
        public var width: Double, height: Double
        /// Its own (a, b) → canvas px, and back.
        public var toCanvas: Matrix3, fromCanvas: Matrix3
        /// Its first corner and its two directions on the flat sheet.
        var p: SIMD2<Double>, u: SIMD2<Double>, v: SIMD2<Double>
        /// The same in space, seen from the camera; `n` points away from it, off the plane.
        var O: SIMD3<Double>, U: SIMD3<Double>, V: SIMD3<Double>, N: SIMD3<Double>

        @inline(__always) func local(_ w: SIMD2<Double>) -> SIMD2<Double> { let d = w - p; return SIMD2(simd_dot(d, u), simd_dot(d, v)) }
        @inline(__always) func flat(_ l: SIMD2<Double>) -> SIMD2<Double> { p + l.x * u + l.y * v }
        var flatToLocal: Matrix3 { Matrix3([u.x, u.y, -simd_dot(p, u), v.x, v.y, -simd_dot(p, v), 0, 0, 1]) }
        var localToFlat: Matrix3 { Matrix3([u.x, v.x, p.x, u.y, v.y, p.y, 0, 0, 1]) }
        /// How far outside its rectangle a point is (0 inside).
        @inline(__always) func outside(_ l: SIMD2<Double>) -> Double { max(-l.x, l.x - width, -l.y, l.y - height, 0) }

        /// Its corners on the canvas.
        public var quad: [CGPoint] { [(0, 0), (width, 0), (width, height), (0, height)].map { let q = toCanvas.apply($0.0, $0.1); return CGPoint(x: q.x, y: q.y) } }
        /// An edge's ends in its own coordinates.
        func ends(_ e: Int) -> (SIMD2<Double>, SIMD2<Double>) {
            let c = [SIMD2(0, 0), SIMD2(width, 0), SIMD2(width, height), SIMD2(0, height)]
            return (c[e & 3], c[(e + 1) & 3])
        }
    }

    public private(set) var faces: [Face]
    public private(set) var quality: PerspectivePlane.Quality
    var focal: Double, centre: CGPoint

    public var root: UUID? { faces.first?.id }

    /// The canvas as a plane of its own, seen straight on: where a pasted picture floats before it's on a plane.
    public static func canvas(_ size: CGSize) -> PerspectiveSet {
        let f = Face(id: nil, width: size.width, height: size.height, toCanvas: .identity, fromCanvas: .identity, p: .zero, u: SIMD2(1, 0), v: SIMD2(0, 1),
                     O: SIMD3(0, 0, 1), U: SIMD3(1, 0, 0), V: SIMD3(0, 1, 0), N: SIMD3(0, 0, 1))
        return PerspectiveSet(faces: [f], quality: .good, focal: 1, centre: .zero)
    }

    private init(faces: [Face], quality: PerspectivePlane.Quality, focal: Double, centre: CGPoint) {
        self.faces = faces; self.quality = quality; self.focal = focal; self.centre = centre
    }

    /// Every set among `planes`; one whose corners aren't a plane is left out.
    public static func all(_ planes: [PerspectivePlane], canvas: CGSize) -> [PerspectiveSet] {
        planes.filter { $0.fold == nil }.compactMap { PerspectiveSet($0, with: planes, canvas: canvas) }
    }

    /// The unit square's map onto four corners.
    static func square(to q: [CGPoint]) -> Matrix3? {
        let (x0, y0, x1, y1) = (q[0].x, q[0].y, q[1].x, q[1].y), (x2, y2, x3, y3) = (q[2].x, q[2].y, q[3].x, q[3].y)
        let dx1 = x1 - x2, dx2 = x3 - x2, dx3 = x0 - x1 + x2 - x3, dy1 = y1 - y2, dy2 = y3 - y2, dy3 = y0 - y1 + y2 - y3
        let det = dx1 * dy2 - dx2 * dy1
        guard abs(det) > 1e-9 else { return nil }
        let g = (dx3 * dy2 - dx2 * dy3) / det, h = (dx1 * dy3 - dx3 * dy1) / det
        return Matrix3([x1 - x0 + g * x1, x3 - x0 + h * x3, x0, y1 - y0 + g * y1, y3 - y0 + h * y3, y0, g, h, 1])
    }

    private static func area(_ q: [CGPoint]) -> Double { (0..<4).reduce(0) { $0 + q[$1].x * q[($1 + 1) % 4].y - q[($1 + 1) % 4].x * q[$1].y } / 2 }

    /// Corners all turning the same way, none of them nearly straight or on another.
    static func isConvex(_ q: [CGPoint]) -> Bool {
        guard q.count == 4 else { return false }
        let t = (0..<4).map { i -> Double in
            let a = q[i], b = q[(i + 1) % 4], c = q[(i + 2) % 4]
            let l = hypot(b.x - a.x, b.y - a.y) * hypot(c.x - b.x, c.y - b.y)
            return l > 1 ? ((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)) / l : 0
        }
        return t.allSatisfy { $0 > 0.01 } || t.allSatisfy { $0 < -0.01 }
    }

    public init?(_ first: PerspectivePlane, with planes: [PerspectivePlane], canvas: CGSize) {
        let q = first.corners
        guard Self.isConvex(q), let H = Self.square(to: q) else { return nil }
        let c = first.centre ?? CGPoint(x: canvas.width / 2, y: canvas.height / 2), long = max(canvas.width, canvas.height)
        // the camera: the plane's two directions are square to each other
        func column(_ j: Int, _ f: Double) -> SIMD3<Double> { SIMD3((H.m[j] - c.x * H.m[6 + j]) / f, (H.m[3 + j] - c.y * H.m[6 + j]) / f, H.m[6 + j]) }
        var f = first.lens ?? long, good = true
        let h1 = column(0, 1), h2 = column(1, 1)
        if abs(h1.z) > 0.02, abs(h2.z) > 0.02 {                      // seen straight on along either, any lens would do
            let f2 = -(h1.x * h2.x + h1.y * h2.y) / (h1.z * h2.z)
            if f2 > (0.15 * long) * (0.15 * long) { f = min(f2.squareRoot(), 15 * long) } else { good = false }
        }
        let a = column(0, f), b = column(1, f), la = simd_length(a), lb = simd_length(b)
        let area = abs(Self.area(q)), W = (area * la / lb).squareRoot(), h = area / W, s = la / W
        guard W.isFinite, h.isFinite, W > 0, h > 0, s > 0 else { return nil }
        let O = column(2, f) / s, U = a / la, V = b / lb
        var N = simd_normalize(simd_cross(U, V))
        if simd_dot(N, O + U * (W / 2) + V * (h / 2)) < 0 { N = -N }
        let to = H * Matrix3.scale(1 / W, 1 / h)
        faces = [Face(id: first.id, width: W, height: h, toCanvas: to, fromCanvas: to.inverse(), p: .zero, u: SIMD2(1, 0), v: SIMD2(0, 1), O: O, U: U, V: V, N: N)]
        quality = good ? .good : .doubtful
        focal = f; centre = c
        // the planes that hang on it, and on those
        var left = planes.filter { $0.fold != nil }
        while let i = left.firstIndex(where: { p in faces.contains { $0.id == p.fold!.parent } }) {
            let p = left.remove(at: i), fold = p.fold!
            guard !faces.contains(where: { $0.id == p.id }), let on = faces.first(where: { $0.id == fold.parent }), let n = hung(p.id, fold, on: on) else { continue }
            faces.append(n)
        }
    }

    /// A plane that hangs on `on`; nil when it would reach behind the camera.
    func hung(_ id: UUID, _ fold: PerspectivePlane.Fold, on: Face) -> Face? {
        let (s, e) = on.ends(fold.edge), L = simd_length(e - s), dir = (e - s) / L
        guard [fold.from, fold.to, fold.depth, fold.angle].allSatisfy(\.isFinite), fold.to - fold.from > 1e-4, fold.depth > 1e-4, L > 0 else { return nil }
        let start = s + dir * (L * fold.from), t = (180 - fold.angle) * .pi / 180
        // away from the parent, in it
        let mid = (s + e) / 2, middle = SIMD2(on.width / 2, on.height / 2), out = simd_normalize(mid - middle)
        let E = dir.x * on.U + dir.y * on.V, raw = out.x * on.U + out.y * on.V, across = simd_normalize(raw - simd_dot(raw, E) * E)
        let D = cos(t) * across + sin(t) * on.N, O = on.O + start.x * on.U + start.y * on.V
        let w = L * (fold.to - fold.from), h = L * fold.depth
        let M = Matrix3([focal * E.x + centre.x * E.z, focal * D.x + centre.x * D.z, focal * O.x + centre.x * O.z,
                         focal * E.y + centre.y * E.z, focal * D.y + centre.y * D.z, focal * O.y + centre.y * O.z, E.z, D.z, O.z])
        // in front of the camera, and not seen edge-on
        let depths = [0, E.z * w, D.z * h, E.z * w + D.z * h].map { O.z + $0 }
        guard depths.allSatisfy({ $0 > 0.02 * max(abs(O.z), 1e-9) }), abs(M.determinant) > 1e-9 else { return nil }
        let z = M.m[8], to = Matrix3(M.m.map { $0 / z })
        return Face(id: id, width: w, height: h, toCanvas: to, fromCanvas: to.inverse(), p: on.flat(start), u: on.flat(dir) - on.p, v: on.flat(out) - on.p,
                    O: O, U: E, V: D, N: -sin(t) * across + cos(t) * on.N)
    }

    // MARK: Places

    /// The plane seen at a canvas point; those hung later lie over the earlier.
    public func face(at q: CGPoint) -> Int? { faces.indices.reversed().first { on($0, q) != nil } }

    /// A canvas point in face `i`'s own coordinates, if it's on it.
    func on(_ i: Int, _ q: CGPoint) -> SIMD2<Double>? {
        guard let l = seen(i, q), faces[i].outside(l) <= 0 else { return nil }
        return l
    }

    /// The same on the plane carried on past its edges; nil past its horizon.
    func seen(_ i: Int, _ q: CGPoint) -> SIMD2<Double>? {
        let l = faces[i].fromCanvas.apply(q.x, q.y)
        guard l.x.isFinite, l.y.isFinite, faces[i].toCanvas.m[6] * l.x + faces[i].toCanvas.m[7] * l.y + faces[i].toCanvas.m[8] > 0 else { return nil }
        return SIMD2(l.x, l.y)
    }

    /// A canvas point on the flat sheet: through the plane it's on, else through face `i` carried on.
    public func flat(_ q: CGPoint, past i: Int? = nil) -> CGPoint? {
        guard let k = face(at: q) ?? i, let l = seen(k, q) else { return nil }
        let w = faces[k].flat(l)
        return CGPoint(x: w.x, y: w.y)
    }

    /// The plane a flat point is on, or the nearest one.
    func face(flat w: SIMD2<Double>) -> Int {
        var best = 0, far = Double.infinity
        for i in faces.indices.reversed() {
            let d = faces[i].outside(faces[i].local(w))
            if d <= 0 { return i }
            if d < far { far = d; best = i }
        }
        return best
    }

    /// A flat point on the canvas; nil past a horizon.
    public func canvas(_ w: CGPoint, on i: Int? = nil) -> CGPoint? {
        let k = i ?? face(flat: SIMD2(w.x, w.y)), l = faces[k].local(SIMD2(w.x, w.y)), q = faces[k].toCanvas.apply(l.x, l.y)
        return q.w > 1e-6 && q.x.isFinite && q.y.isFinite ? CGPoint(x: q.x, y: q.y) : nil
    }

    /// A flat rectangle's pieces on the planes it crosses, as outlines on the canvas (what's off every plane is left out).
    public func outlines(_ r: CGRect, _ t: CGAffineTransform = .identity) -> [[CGPoint]] {
        let c = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { $0.applying(t) }
        return faces.indices.compactMap { i in
            let p = piece(c, on: i)
            return p.count > 2 ? p : nil
        }
    }

    /// A flat polygon cut to face `i` (`past`: carried on that many of its sizes past its edges), on the canvas.
    func piece(_ poly: [CGPoint], on i: Int, past: Double = 0) -> [CGPoint] {
        let f = faces[i], m = f.toCanvas.m
        var p = poly.map { f.local(SIMD2(Double($0.x), Double($0.y))) }
        func cut(_ side: (SIMD2<Double>) -> Double) {
            var out: [SIMD2<Double>] = []
            for k in p.indices {
                let a = p[k], b = p[(k + 1) % p.count], da = side(a), db = side(b)
                if da >= 0 { out.append(a) }
                if (da >= 0) != (db >= 0) { out.append(a + (b - a) * (da / (da - db))) }
            }
            p = out
        }
        let x = past * f.width, y = past * f.height
        cut { $0.x + x }; cut { f.width + x - $0.x }; cut { $0.y + y }; cut { f.height + y - $0.y }
        if past > 0 { cut { m[6] * $0.x + m[7] * $0.y + m[8] - 0.02 } }                                         // short of the horizon
        return p.map { let q = f.toCanvas.apply($0.x, $0.y); return CGPoint(x: q.x, y: q.y) }
    }

    // MARK: Tearing off and sizing

    /// The fold for a new plane pulled out of edge `edge` of `parent` to `q`: square to it, towards the pointer.
    public func fold(from parent: UUID, edge: Int, to q: CGPoint) -> PerspectivePlane.Fold? {
        guard let on = faces.first(where: { $0.id == parent }) else { return nil }
        var best: (fold: PerspectivePlane.Fold, off: Double)?
        for angle in [90.0, 270] {
            guard let d = reach(on, edge, angle, toward: q), d.depth > 1e-3 else { continue }
            let f = PerspectivePlane.Fold(parent: parent, edge: edge, depth: d.depth, angle: angle)
            guard hung(UUID(), f, on: on) != nil else { continue }
            if best == nil || d.off < best!.off { best = (f, d.off) }
        }
        return best?.fold
    }

    /// How far (edge lengths) a plane on that edge reaches when its far edge's middle follows `q`, and how far off it stays, px.
    func reach(_ on: Face, _ edge: Int, _ angle: Double, from: Double = 0, to: Double = 1, toward q: CGPoint) -> (depth: Double, off: Double)? {
        let fold = PerspectivePlane.Fold(parent: on.id ?? UUID(), edge: edge, from: from, to: to, depth: 0.01, angle: angle)
        guard let f = hung(UUID(), fold, on: on) else { return nil }
        // along the middle: x(t) = (A + tB) / (a + tb), nearest to q on its line
        let m = f.toCanvas.m, mid = f.width / 2, (s, e) = on.ends(edge), L = simd_length(e - s)
        let A = SIMD2(m[0] * mid + m[2], m[3] * mid + m[5]), B = SIMD2(m[1], m[4]), a = m[6] * mid + m[8], b = m[7]
        let start = A / a, dir = simd_normalize((B * a - A * b) / (a * a))
        guard dir.x.isFinite, dir.y.isFinite else { return nil }
        let along = simd_dot(SIMD2(q.x, q.y) - start, dir), p = start + dir * max(along, 0)
        let i = abs(dir.x) > abs(dir.y) ? 0 : 1, under = p[i] * b - B[i]
        guard abs(under) > 1e-12 else { return nil }
        let t = (A[i] - p[i] * a) / under
        return t.isFinite && t > 0 ? (t / L, simd_length(SIMD2(q.x, q.y) - p)) : nil
    }
}

extension [PerspectivePlane] {
    /// The planes with one, and all that hang on it, taken out.
    public func removing(_ id: UUID) -> [PerspectivePlane] {
        var gone: Set<UUID> = [id], grew = true
        while grew { grew = false; for p in self where !gone.contains(p.id) && p.fold.map({ gone.contains($0.parent) }) == true { gone.insert(p.id); grew = true } }
        return filter { !gone.contains($0.id) }
    }

    /// The first plane of the set `id` belongs to.
    public func root(of id: UUID) -> UUID? {
        var at = id
        for _ in indices { guard let p = first(where: { $0.id == at }) else { return nil }; guard let f = p.fold else { return at }; at = f.parent }
        return nil
    }

    /// Plane `id` given another rectangle in its own coordinates (moved, or an edge pulled along its perspective). What hangs on it stays put.
    public mutating func resize(_ id: UUID, to r: CGRect, canvas: CGSize) {
        guard let i = firstIndex(where: { $0.id == id }), let root = root(of: id), let first = first(where: { $0.id == root }),
              let set = PerspectiveSet(first, with: self, canvas: canvas), let f = set.faces.first(where: { $0.id == id }), r.width > 1, r.height > 1 else { return }
        if var fold = self[i].fold {
            guard let on = set.faces.first(where: { $0.id == fold.parent }) else { return }
            let (s, e) = on.ends(fold.edge), L = simd_length(e - s), was = fold
            fold.from = Swift.min(Swift.max(was.from + r.minX / L, 0), 1); fold.to = Swift.min(Swift.max(was.from + r.maxX / L, fold.from + 0.001), 1); fold.depth = r.maxY / L
            guard set.hung(id, fold, on: on) != nil else { return }
            self[i].fold = fold
        } else {
            let c = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            let q = c.map { f.toCanvas.apply($0.x, $0.y) }
            guard q.allSatisfy({ $0.w > 0.02 }) else { return }
            self[i].corners = q.map { CGPoint(x: $0.x, y: $0.y) }
        }
        // edge lengths changed: the children's shares of them follow
        let was = [f.width, f.height, f.width, f.height], now = [r.width, r.height, r.width, r.height], shift = [-r.minX, -r.minY, r.maxX - f.width, r.maxY - f.height]
        for k in indices { if var c = self[k].fold, c.parent == id {
            let e = c.edge & 3, a = (c.from * was[e] + shift[e]) / now[e], b = (c.to * was[e] + shift[e]) / now[e]
            c.from = Swift.min(Swift.max(a, 0), 0.999); c.to = Swift.min(Swift.max(b, c.from + 0.001), 1); c.depth *= was[e] / now[e]
            self[k].fold = c
        } }
    }
}

extension PhotonDocument {
    /// Vanishing Point's planes put where `map` sends the picture (a crop, a resize, a turn).
    mutating func movePlanes(from old: CGSize, _ map: (CGPoint) -> CGPoint?) {
        let middle = CGPoint(x: old.width / 2, y: old.height / 2)
        var gone: [UUID] = []
        for i in planes.indices where planes[i].fold == nil {
            let c = planes[i].corners.compactMap(map)
            guard c.count == 4, PerspectiveSet.isConvex(c) else { gone.append(planes[i].id); continue }
            planes[i].corners = c
            let m = planes[i].centre ?? middle, a = map(m), x = map(CGPoint(x: m.x + 1, y: m.y)), y = map(CGPoint(x: m.x, y: m.y + 1))
            planes[i].centre = a
            if let a, let x, let y { planes[i].lens = (planes[i].lens ?? max(old.width, old.height)) * abs((x.x - a.x) * (y.y - a.y) - (x.y - a.y) * (y.x - a.x)).squareRoot() }
        }
        for g in gone { planes = planes.removing(g) }
    }
}
