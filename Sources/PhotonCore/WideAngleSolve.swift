import Accelerate
import Foundation
import simd

// The maths of Adaptive Wide Angle, after Carroll, Agrawala and Agarwala, "Optimizing Content-Preserving
// Projections for Wide-Angle Images" (SIGGRAPH 2009).
//
// The picture is put back on the sphere round the camera, which the lens type and the focal length say how to do,
// and the sphere is laid flat again so that
//   · small shapes keep their shape (each small piece is only turned and scaled),
//   · neighbouring pieces are turned and scaled alike,
//   · what lies along a constraint lies on a straight line, at its angle when it has one,
//   · what's inside a polygon is one flat thing seen by an ordinary camera.
// The first two are quadratic in the map, which is a uniform cubic B-spline over the picture. A line's own angle
// and place, and the camera a polygon is seen by, are unknowns as well, solved with the map by Gauss–Newton. Without a constraint a small object looks
// like itself wherever it stands; the constraints then buy back the straight lines that matter.
//
// Lengths are half-diagonals of the frame, from its middle, y down.

/// Picture ↔ sphere.
struct WideAngleLens: Equatable, Hashable {
    enum Kind: Hashable { case fisheye, perspective, spherical }
    var kind: Kind
    /// The focal length.
    var f: Double
    /// Half the frame's width and height (w² + h² = 1).
    var w: Double, h: Double
    /// A lens profile's own bend, with its centre and focal length in these units.
    var radial: LensRadialModel?
    var centre = SIMD2<Double>(0, 0), focal = SIMD2<Double>(1, 1)

    /// 35 mm film's half-diagonal, mm: a focal length × its crop factor is measured against it.
    static let film = 43.266615305567875 / 2

    init(_ kind: Kind, focal mm: Double, crop: Double, aspect: Double) {
        let d = (1 + aspect * aspect).squareRoot()
        self.kind = kind; w = 1 / d; h = aspect / d
        f = kind == .spherical ? w / .pi : max(mm * crop, 0.1) / Self.film
    }

    /// Unit direction (x right, y down, z ahead) of a place in the picture.
    func direction(_ p: SIMD2<Double>) -> SIMD3<Double> {
        switch kind {
        case .perspective:
            guard let radial else { return simd_normalize(SIMD3(p.x / f, p.y / f, 1)) }
            // the ideal place the lens moved here
            let q = SIMD2((p.x - centre.x) / focal.x, (p.y - centre.y) / focal.y)
            var u = q
            for _ in 0..<20 {
                let (x, y) = radial.distort(u.x, u.y), e = q - SIMD2(x, y)
                u += e * 0.9
                if simd_length_squared(e) < 1e-22 { break }
            }
            return simd_normalize(SIMD3(u.x, u.y, 1))
        case .fisheye:
            // equisolid angle, as fisheye lenses for photographs are built: r = 2 f sin(θ / 2)
            let r = simd_length(p)
            guard r > 1e-12 else { return SIMD3(0, 0, 1) }
            let t = 2 * asin(min(r / (2 * f), 0.9990)), s = sin(t) / r
            return SIMD3(p.x * s, p.y * s, cos(t))
        case .spherical:
            let l = p.x / w * .pi, v = p.y / h * .pi / 2
            return SIMD3(cos(v) * sin(l), sin(v), cos(v) * cos(l))
        }
    }

    /// Where the lens puts a direction; nil where it can't see.
    func place(_ d: SIMD3<Double>) -> SIMD2<Double>? {
        switch kind {
        case .perspective:
            guard d.z > 1e-4 else { return nil }
            let u = SIMD2(d.x / d.z, d.y / d.z)
            guard let radial else { return u * f }
            let (x, y) = radial.distort(u.x, u.y)
            return SIMD2(centre.x + x * focal.x, centre.y + y * focal.y)
        case .fisheye:
            let s = simd_length(SIMD2(d.x, d.y))
            guard s > 1e-12 else { return d.z > 0 ? .zero : nil }
            return SIMD2(d.x, d.y) / s * (2 * f * sin(atan2(s, d.z) / 2))
        case .spherical:
            return SIMD2(atan2(d.x, d.z) / .pi * w, asin(min(max(d.y, -1), 1)) / (.pi / 2) * h)
        }
    }

    /// Two directions across and down at `d`, turned from the middle's without a twist (for a panorama, along its
    /// own rows and columns): pieces are "turned alike" when they are against these.
    func frame(_ d: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
        if kind == .spherical {
            let n = simd_length(SIMD2(d.x, d.z)), c = n > 1e-9 ? SIMD2(d.z, -d.x) / n : SIMD2(1, 0)
            let e = SIMD3(c.x, 0, c.y)
            return (e, simd_cross(d, e))
        }
        let k = 1 / max(1 + d.z, 1e-6)
        return (SIMD3(1 - d.x * d.x * k, -d.x * d.y * k, -d.x), SIMD3(-d.x * d.y * k, 1 - d.y * d.y * k, -d.y))
    }
}

/// A line to straighten: places on it in the picture, and its angle when that's given.
struct WideAngleTrack: Equatable, Hashable {
    var points: [SIMD2<Double>]
    /// Radians clockwise from level.
    var angle: Double?
}

/// A piece to keep flat: places on it in the picture, and where they lie on a plane it is taken for.
struct WideAnglePiece: Equatable, Hashable {
    var points: [SIMD2<Double>]
    var plane: [SIMD2<Double>]

    /// What's inside `corners` (places in the picture), on a plane facing its middle. nil when the lens can't see all
    /// of it, or it goes half round the camera.
    init?(_ corners: [SIMD2<Double>], sides: [[SIMD2<Double>]], _ lens: WideAngleLens) {
        let all = sides.flatMap { $0 }, d = all.map { lens.direction($0) }, sum = d.reduce(.zero, +)
        guard corners.count > 2, simd_length(sum) > 1e-6 else { return nil }
        let n = simd_normalize(sum), (e1, e2) = lens.frame(n)
        guard d.allSatisfy({ simd_dot($0, n) > 0.05 }) else { return nil }
        func flat(_ d: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(d, e1), simd_dot(d, e2)) / simd_dot(d, n) }
        let c = corners.map { flat(lens.direction($0)) }
        var lo = c[0], hi = c[0]
        for q in c { lo = simd_min(lo, q); hi = simd_max(hi, q) }
        guard hi.x - lo.x > 1e-4, hi.y - lo.y > 1e-4 else { return nil }
        var places = all, on = d.map(flat)
        let across = 28
        for j in 0..<across { for i in 0..<across {
            let q = lo + (hi - lo) * SIMD2(Double(i) + 0.5, Double(j) + 0.5) / Double(across)
            var inside = false
            for k in c.indices {
                let a = c[k], b = c[(k + 1) % c.count]
                if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            }
            guard inside, let p = lens.place(simd_normalize(e1 * q.x + e2 * q.y + n)) else { continue }
            places.append(p); on.append(q)
        } }
        let kept = places.indices.filter { abs(places[$0].x) <= lens.w * 1.0001 && abs(places[$0].y) <= lens.h * 1.0001 }
        guard kept.count > 8 else { return nil }
        points = kept.map { places[$0] }; plane = kept.map { on[$0] }
    }

    /// The plane as a camera would see it: a place on it through the eight numbers, and how each changes that.
    static func seen(_ q: SIMD2<Double>, _ h: [Double]) -> (SIMD2<Double>, [Double], [Double]) {
        let d = 1 / (h[6] * q.x + h[7] * q.y + 1), u = (h[0] * q.x + h[1] * q.y + h[2]) * d, v = (h[3] * q.x + h[4] * q.y + h[5]) * d
        return (SIMD2(u, v), [q.x * d, q.y * d, d, 0, 0, 0, -u * q.x * d, -u * q.y * d], [0, 0, 0, q.x * d, q.y * d, d, -v * q.x * d, -v * q.y * d])
    }
}

/// The solved map: picture → result, and back.
final class WideAngleMap: @unchecked Sendable {
    let lens: WideAngleLens
    let nx: Int, ny: Int
    /// Control points across, x then y of each.
    fileprivate(set) var control: [Double]
    /// How many rounds it took (0 with nothing to straighten).
    fileprivate(set) var rounds = 0
    private var stepX: Double { 2 * lens.w / Double(nx) }
    private var stepY: Double { 2 * lens.h / Double(ny) }

    init(lens: WideAngleLens, nx: Int, ny: Int, control: [Double]) { self.lens = lens; self.nx = nx; self.ny = ny; self.control = control }

    static func weights(_ t: Double) -> (SIMD4<Double>, SIMD4<Double>) {
        let s = 1 - t, t2 = t * t
        return (SIMD4(s * s * s, 3 * t2 * t - 6 * t2 + 4, -3 * t2 * t + 3 * t2 + 3 * t + 1, t2 * t) / 6,
                SIMD4(-s * s, 3 * t2 - 4 * t, -3 * t2 + 2 * t + 1, t2) / 2)
    }

    /// The cell of a place, and how far into it.
    func cell(_ p: SIMD2<Double>) -> (Int, Int, Double, Double) {
        let u = (p.x + lens.w) / stepX, v = (p.y + lens.h) / stepY
        let i = min(max(Int(u.rounded(.down)), 0), nx - 1), j = min(max(Int(v.rounded(.down)), 0), ny - 1)
        return (i, j, u - Double(i), v - Double(j))
    }

    /// The result's place of a place in the picture, and how it changes there. Past the picture's edge the map
    /// goes on as it left it.
    func forward(_ p: SIMD2<Double>) -> (SIMD2<Double>, simd_double2x2) {
        let q = SIMD2(min(max(p.x, -lens.w), lens.w), min(max(p.y, -lens.h), lens.h))
        let (i, j, tu, tv) = cell(q)
        let (bu, du) = Self.weights(tu), (bv, dv) = Self.weights(tv)
        var v = SIMD2<Double>.zero, x = SIMD2<Double>.zero, y = SIMD2<Double>.zero
        control.withUnsafeBufferPointer { c in
            for b in 0..<4 {
                for a in 0..<4 {
                    let k = 2 * ((j + b) * (nx + 3) + i + a), z = SIMD2(c[k], c[k + 1])
                    v += z * (bu[a] * bv[b]); x += z * (du[a] * bv[b]); y += z * (bu[a] * dv[b])
                }
            }
        }
        let m = simd_double2x2(x / stepX, y / stepY)
        return (v + m * (p - q), m)
    }

    /// The picture's place of a place in the result: from a guess, nil where nothing lands or the map folds.
    func back(_ q: SIMD2<Double>, from guess: SIMD2<Double>) -> SIMD2<Double>? {
        var p = guess
        for _ in 0..<40 {
            let (v, m) = forward(p), e = q - v, d = m.determinant
            guard d > 1e-5 else { return nil }
            var s = m.inverse * e
            let l = simd_length(s)
            if l > 0.25 { s *= 0.25 / l }
            p += s
            guard abs(p.x) < 4, abs(p.y) < 4 else { return nil }
            if l < 1e-9 { return forward(p).1.determinant > 1e-5 ? p : nil }
        }
        return nil
    }

    /// The picture's place of a result's place, found from the nearest of a coarse net of places.
    func back(_ q: SIMD2<Double>) -> SIMD2<Double>? {
        var best = SIMD2<Double>.zero, d = Double.infinity
        for j in 0...12 { for i in 0...12 {
            let p = SIMD2((Double(i) / 6 - 1) * lens.w, (Double(j) / 6 - 1) * lens.h), e = simd_length_squared(forward(p).0 - q)
            if e < d { d = e; best = p }
        } }
        return back(q, from: best) ?? back(q, from: .zero)
    }

    /// The picture's place for each of `cols` × `rows` places over `rect` (x, y, width, height in the result): x, y and
    /// whether there is one. Places with none take on their neighbours', so what's drawn between them stays in order.
    func net(cols: Int, rows: Int, origin: SIMD2<Double>, size: SIMD2<Double>) -> [SIMD3<Float>] {
        let n = cols * rows
        var out = [SIMD2<Double>](repeating: .zero, count: n), state = [UInt8](repeating: 0, count: n)
        func at(_ k: Int) -> SIMD2<Double> { origin + SIMD2(Double(k % cols) / Double(cols - 1) * size.x, Double(k / cols) / Double(rows - 1) * size.y) }
        // outwards from the one nearest the middle, each from the neighbour before it
        let mid = forward(.zero).0
        let first = (0..<n).min { simd_length_squared(at($0) - mid) < simd_length_squared(at($1) - mid) }!
        var queue = [first], head = 0
        if let p = back(at(first)) { out[first] = p; state[first] = 1 } else { state[first] = 2 }
        while head < queue.count {
            let k = queue[head]; head += 1
            let x = k % cols, y = k / cols
            for (a, b) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where a >= 0 && b >= 0 && a < cols && b < rows {
                let m = b * cols + a
                guard state[m] == 0 else { continue }
                let from = out[k]
                let m2 = forward(from).1
                let guess = m2.determinant > 1e-5 ? from + m2.inverse * (at(m) - at(k)) : from
                if let p = back(at(m), from: guess) ?? back(at(m), from: from) { out[m] = p; state[m] = 1 } else { out[m] = out[k]; state[m] = 2 }
                queue.append(m)
            }
        }
        return (0..<n).map { SIMD3(Float(out[$0].x), Float(out[$0].y), state[$0] == 1 ? 1 : 0) }
    }
}

/// Finds the map.
enum WideAngleSolver {
    /// Cells along the frame's longer side.
    static let cells = 30
    /// How much neighbours want to be alike, against keeping their shape; how hard a constraint holds.
    static let smooth = 0.05, hold = 3e3

    /// The normal equations, lower half: for each unknown its 90 possible partners (a B-spline's reach and one
    /// sample more), then the lines' own unknowns.
    private struct Equations {
        let cols: Int, n: Int
        var a: [Double], used: [Bool], b: [Double]
        static let slots = 90
        init(cols: Int, count: Int) {
            self.cols = cols; n = count
            a = Array(repeating: 0, count: count * Self.slots); used = Array(repeating: false, count: count * Self.slots); b = Array(repeating: 0, count: count)
        }
        /// Adds (Σ value · unknown − rhs)².
        mutating func add(_ at: UnsafeBufferPointer<Int>, _ v: UnsafeBufferPointer<Double>, _ rhs: Double) {
            let c2 = cols * 2, cols = cols
            a.withUnsafeMutableBufferPointer { a in used.withUnsafeMutableBufferPointer { used in b.withUnsafeMutableBufferPointer { b in
                for i in 0..<at.count {
                    let c = at[i], ci = (c % c2) >> 1, cj = c / c2, vi = v[i]
                    b[c] += vi * rhs
                    for k in 0..<at.count where at[k] >= c {
                        let r = at[k], di = (r % c2) >> 1 - ci, dj = r / c2 - cj
                        let s = c * Equations.slots + (dj * 9 + di + 4) * 2 + (r & 1)
                        a[s] += vi * v[k]; used[s] = true
                    }
                }
            } } }
            _ = cols
        }
    }

    private struct Base { var eq: Equations; var start: [Double] }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var bases: [(WideAngleLens, Bool, Base)] = []

    static func size(_ l: WideAngleLens) -> (Int, Int) {
        l.w >= l.h ? (cells, max(6, Int((Double(cells) * l.h / l.w).rounded()))) : (max(6, Int((Double(cells) * l.w / l.h).rounded())), cells)
    }

    /// Everything but the constraints: the same for a lens whatever is drawn, so it's kept.
    private static func base(_ lens: WideAngleLens, turns: Bool) -> Base {
        lock.lock()
        if let i = bases.firstIndex(where: { $0.0 == lens && $0.1 == turns }) { let b = bases.remove(at: i); bases.append(b); lock.unlock(); return b.2 }
        lock.unlock()
        let (nx, ny) = size(lens), cols = nx + 3, count = 2 * cols * (ny + 3)
        var eq = Equations(cols: cols, count: count)
        let hx = 2 * lens.w / Double(nx), hy = 2 * lens.h / Double(ny)
        // two samples a cell each way
        let sx = nx * 2, sy = ny * 2
        struct Sample { var at = [Int](repeating: 0, count: 16), gx = [Double](repeating: 0, count: 16), gy = [Double](repeating: 0, count: 16); var lx = 0.0, ly = 0.0, area = 0.0 }
        var samples: [Sample] = []
        samples.reserveCapacity(sx * sy)
        let e = 1e-5
        for j in 0..<sy { for i in 0..<sx {
            let p = SIMD2((Double(i) + 0.5) * hx / 2 - lens.w, (Double(j) + 0.5) * hy / 2 - lens.h)
            let d = lens.direction(p), (e1, e2) = lens.frame(d)
            let dx = (lens.direction(p + SIMD2(e, 0)) - lens.direction(p - SIMD2(e, 0))) / (2 * e)
            let dy = (lens.direction(p + SIMD2(0, e)) - lens.direction(p - SIMD2(0, e))) / (2 * e)
            // picture → the sphere's own flat piece here, in focal lengths
            let m = simd_double2x2(SIMD2(simd_dot(dx, e1), simd_dot(dx, e2)), SIMD2(simd_dot(dy, e1), simd_dot(dy, e2))) * lens.f
            var s = Sample()
            s.lx = max(simd_length(m.columns.0), 1e-4); s.ly = max(simd_length(m.columns.1), 1e-4)
            s.area = abs(m.determinant) * hx * hy / 4
            // a panorama's rows are laid out as a Mercator map does, up to a point: its poles would never end
            let inv = (abs(m.determinant) > 1e-9 ? m.inverse : simd_double2x2(0)) * (lens.kind == .spherical ? max(cos(p.y / lens.h * .pi / 2), 0.05) : 1)
            let ci = i / 2, cj = j / 2
            let (bu, du) = WideAngleMap.weights(i % 2 == 0 ? 0.25 : 0.75), (bv, dv) = WideAngleMap.weights(j % 2 == 0 ? 0.25 : 0.75)
            for b in 0..<4 { for a in 0..<4 {
                let k = b * 4 + a, gu = du[a] * bv[b] / hx, gv = bu[a] * dv[b] / hy
                s.at[k] = (cj + b) * cols + ci + a
                s.gx[k] = gu * inv.columns.0.x + gv * inv.columns.0.y        // along e1
                s.gy[k] = gu * inv.columns.1.x + gv * inv.columns.1.y        // along e2
            } }
            samples.append(s)
        } }
        var at = [Int](), v = [Double]()
        func put(_ rhs: Double, _ w: Double) {
            for i in v.indices { v[i] *= w }
            at.withUnsafeBufferPointer { a in v.withUnsafeBufferPointer { eq.add(a, $0, rhs * w) } }
            at.removeAll(keepingCapacity: true); v.removeAll(keepingCapacity: true)
        }
        // shapes stay: x along e1 = y along e2, y along e1 = −(x along e2)
        for s in samples {
            let w = s.area.squareRoot()
            for k in 0..<16 { at.append(2 * s.at[k]); v.append(s.gx[k]); at.append(2 * s.at[k] + 1); v.append(-s.gy[k]) }
            put(0, w)
            for k in 0..<16 { at.append(2 * s.at[k] + 1); v.append(s.gx[k]); at.append(2 * s.at[k]); v.append(s.gy[k]) }
            put(0, w)
        }
        // neighbours alike: the scaling ((x along e1 + y along e2) / 2) and the turn ((y along e1 − x along e2) / 2)
        func alike(_ a: Sample, _ b: Sample, _ w: Double) {
            for turn in [false, true] {
                for (s, sign) in [(a, 0.5), (b, -0.5)] { for k in 0..<16 {
                    let ix = 2 * s.at[k] + (turn ? 1 : 0), iy = 2 * s.at[k] + (turn ? 0 : 1)
                    for (q, g) in [(ix, s.gx[k] * sign), (iy, s.gy[k] * (turn ? -sign : sign))] {
                        if let z = at.firstIndex(of: q) { v[z] += g } else { at.append(q); v.append(g) }
                    }
                } }
                put(0, w)
            }
        }
        for j in 0..<sy { for i in 0..<sx {
            let s = samples[j * sx + i]
            if i + 1 < sx { let t = samples[j * sx + i + 1]; alike(s, t, (smooth * min(max((s.ly * hy) / (s.lx * hx), 0.05), 20)).squareRoot()) }
            if j + 1 < sy { let t = samples[(j + 1) * sx + i]; alike(s, t, (smooth * min(max((s.lx * hx) / (s.ly * hy), 0.05), 20)).squareRoot()) }
        } }
        // the middle stays where and as big as it is, and level unless a constraint says how it lies
        do {
            let u = Double(nx) / 2, t = Double(ny) / 2
            let ci = min(Int(u), nx - 1), cj = min(Int(t), ny - 1)
            let (bu, du) = WideAngleMap.weights(u - Double(ci)), (bv, dv) = WideAngleMap.weights(t - Double(cj))
            var g = [(Int, Double, Double, Double)]()
            for b in 0..<4 { for a in 0..<4 { g.append(((cj + b) * cols + ci + a, bu[a] * bv[b], du[a] * bv[b] / hx, bu[a] * dv[b] / hy)) } }
            for c in 0..<2 { for (k, w, _, _) in g { at.append(2 * k + c); v.append(w) }; put(0, 100) }
            for (k, _, x, y) in g { at.append(2 * k); v.append(x / 2); at.append(2 * k + 1); v.append(y / 2) }
            put(1, 100)
            for (k, _, x, y) in g { at.append(2 * k + 1); v.append(x / 2); at.append(2 * k); v.append(-y / 2) }
            put(0, turns ? 0.02 : 100)
        }
        // the corners' outermost points hardly matter to any of this: they stay near where they started
        var start = [Double](repeating: 0, count: count)
        for j in 0..<(ny + 3) { for i in 0..<cols {
            let k = 2 * (j * cols + i)
            start[k] = (Double(i) - 1) * hx - lens.w; start[k + 1] = (Double(j) - 1) * hy - lens.h
            for c in 0..<2 { at.append(k + c); v.append(1); put(start[k + c], 1e-4) }
        } }
        let b = Base(eq: eq, start: start)
        lock.lock(); bases.append((lens, turns, b)); if bases.count > 4 { bases.removeFirst() }; lock.unlock()
        return b
    }

    static func solve(_ lens: WideAngleLens, _ tracks: [WideAngleTrack], pieces: [WideAnglePiece] = []) -> WideAngleMap {
        let tracks = tracks.filter { $0.points.count > 2 }
        let held = tracks.contains { $0.angle != nil }
        let base = base(lens, turns: held), (nx, ny) = size(lens)
        let map = WideAngleMap(lens: lens, nx: nx, ny: ny, control: base.start)
        guard let free = solved(base.eq, extra: [], extraB: []) else { return map }
        map.control = Array(free.prefix(base.eq.n))
        guard !tracks.isEmpty || !pieces.isEmpty else { return map }

        // each line's angle to start with: the one its places have now
        var angle = tracks.map { t -> Double in
            if let a = t.angle { return a }
            let q = t.points.map { map.forward($0).0 }, m = q.reduce(.zero, +) / Double(q.count)
            var xx = 0.0, xy = 0.0, yy = 0.0
            for z in q { let d = z - m; xx += d.x * d.x; xy += d.x * d.y; yy += d.y * d.y }
            return atan2(2 * xy, xx - yy) / 2
        }
        // each piece's plane to start with: the middle one's, laid on the map without a slant
        var views = pieces.map { p -> [Double] in
            let to = p.points.map { map.forward($0).0 }, k = Double(to.count)
            let mq = p.plane.reduce(.zero, +) / k, mt = to.reduce(.zero, +) / k
            var a = simd_double2x2(0), b = simd_double2x2(0)
            for (q, t) in zip(p.plane, to) {
                let x = q - mq, y = t - mt
                a += simd_double2x2(x * x.x, x * x.y); b += simd_double2x2(y * x.x, y * x.y)
            }
            let m = b * a.inverse, o = mt - m * mq
            return [m.columns.0.x, m.columns.1.x, o.x, m.columns.0.y, m.columns.1.y, o.y, 0, 0]
        }
        let n = base.eq.n
        for round in 1...20 {
            var eq = base.eq
            // a line: where it lies, how much more it turns; a piece: how its eight numbers change
            let count = tracks.count * 2 + pieces.count * 8
            var extra = [[Double]](repeating: [Double](repeating: 0, count: n + count), count: count)
            var extraB = [Double](repeating: 0, count: count)
            for (k, t) in tracks.enumerated() {
                let nrm = SIMD2(-sin(angle[k]), cos(angle[k])), dir = SIMD2(cos(angle[k]), sin(angle[k]))
                let now = t.points.map { map.forward($0).0 }, mean = now.reduce(.zero, +) / Double(now.count)
                let w = hold / Double(t.points.count).squareRoot()
                let d = 2 * k, r = d + 1, turns = t.angle == nil
                for (p, q) in zip(t.points, now) {
                    let (i, j, tu, tv) = map.cell(p), (bu, _) = WideAngleMap.weights(tu), (bv, _) = WideAngleMap.weights(tv)
                    var at = [Int](), v = [Double]()
                    at.reserveCapacity(32); v.reserveCapacity(32)
                    for b in 0..<4 { for a in 0..<4 {
                        let c = 2 * ((j + b) * (nx + 3) + i + a), g = bu[a] * bv[b] * w
                        at.append(c); v.append(g * nrm.x); at.append(c + 1); v.append(g * nrm.y)
                    } }
                    at.withUnsafeBufferPointer { a in v.withUnsafeBufferPointer { eq.add(a, $0, 0) } }
                    // (across the line) − where it lies + turn × (how far along)
                    let lie = -w, turn = turns ? -w * simd_dot(dir, q - mean) : 0
                    for (c, g) in zip(at, v) { extra[d][c] += g * lie; if turns { extra[r][c] += g * turn } }
                    extra[d][n + d] += lie * lie
                    if turns { extra[r][n + r] += turn * turn; extra[r][n + d] += turn * lie }
                }
                extra[r][n + r] += turns ? 1e-6 : 1
            }
            for (k, p) in pieces.enumerated() {
                let first = tracks.count * 2 + k * 8, w = 3 * hold / Double(p.points.count).squareRoot()
                for (place, q) in zip(p.points, p.plane) {
                    let (i, j, tu, tv) = map.cell(place), (bu, _) = WideAngleMap.weights(tu), (bv, _) = WideAngleMap.weights(tv)
                    let (now, jx, jy) = WideAnglePiece.seen(q, views[k])
                    for (c, (rhs, turn)) in [(now.x, jx), (now.y, jy)].enumerated() {
                        var at = [Int](), v = [Double]()
                        at.reserveCapacity(16); v.reserveCapacity(16)
                        for b in 0..<4 { for a in 0..<4 { at.append(2 * ((j + b) * (nx + 3) + i + a) + c); v.append(bu[a] * bv[b] * w) } }
                        at.withUnsafeBufferPointer { a in v.withUnsafeBufferPointer { eq.add(a, $0, rhs * w) } }
                        for (e, g) in turn.enumerated() where g != 0 {
                            for (c, x) in zip(at, v) { extra[first + e][c] -= x * g * w }
                            for (f, y) in turn.enumerated() where f <= e { extra[first + e][n + first + f] += g * y * w * w }
                            extraB[first + e] -= g * rhs * w * w
                        }
                    }
                }
                for e in 0..<8 { extra[first + e][n + first + e] += 1e-6 }
            }
            guard let x = solved(eq, extra: extra, extraB: extraB) else { break }
            map.control = Array(x.prefix(n)); map.rounds = round
            var most = 0.0
            for (k, t) in tracks.enumerated() where t.angle == nil {
                let s = min(max(x[n + 2 * k + 1], -0.5), 0.5)
                angle[k] += s; most = max(most, abs(s))
            }
            for k in pieces.indices { for e in 0..<8 {
                let s = min(max(x[n + tracks.count * 2 + k * 8 + e], -0.5), 0.5)
                views[k][e] += s; most = max(most, abs(s))
            } }
            if most < 1e-7 { break }
        }
        return map
    }

    private static func solved(_ eq: Equations, extra: [[Double]], extraB: [Double]) -> [Double]? {
        let n = eq.n, all = n + extra.count, c2 = eq.cols * 2
        var starts = [Int](), rows = [Int32](), values = [Double]()
        starts.reserveCapacity(all + 1); rows.reserveCapacity(n * 60); values.reserveCapacity(n * 60)
        for c in 0..<n {
            starts.append(rows.count)
            let ci = (c % c2) >> 1, cj = c / c2
            for s in 0..<Equations.slots where eq.used[c * Equations.slots + s] {
                let r = ((cj + s / 18) * eq.cols + ci + (s % 18) / 2 - 4) * 2 + s % 2
                rows.append(Int32(r)); values.append(eq.a[c * Equations.slots + s])
            }
            for (k, e) in extra.enumerated() where e[c] != 0 { rows.append(Int32(n + k)); values.append(e[c]) }
        }
        for c in extra.indices {
            starts.append(rows.count)
            for r in c..<extra.count { let v = r == c ? extra[r][n + c] : extra[r][n + c] + extra[c][n + r]; if v != 0 || r == c { rows.append(Int32(n + r)); values.append(v) } }
        }
        starts.append(rows.count)
        var x = eq.b + extraB
        guard factorAndSolve(all, &starts, &rows, &values, &x), x.allSatisfy(\.isFinite) else { return nil }
        return x
    }

    /// Accelerate's sparse Cholesky, once.
    private static func factorAndSolve(_ n: Int, _ starts: inout [Int], _ rows: inout [Int32], _ values: inout [Double], _ b: inout [Double]) -> Bool {
        var attributes = SparseAttributes_t()
        attributes.triangle = SparseLowerTriangle
        attributes.kind = SparseSymmetric
        return starts.withUnsafeMutableBufferPointer { cs in rows.withUnsafeMutableBufferPointer { rs in values.withUnsafeMutableBufferPointer { vs in
            let st = SparseMatrixStructure(rowCount: Int32(n), columnCount: Int32(n), columnStarts: cs.baseAddress!, rowIndices: rs.baseAddress!, attributes: attributes, blockSize: 1)
            let f = SparseFactor(SparseFactorizationCholesky, SparseMatrix_Double(structure: st, data: vs.baseAddress!))
            defer { SparseCleanup(f) }
            guard f.status == SparseStatusOK else { return false }
            b.withUnsafeMutableBufferPointer { SparseSolve(f, DenseVector_Double(count: Int32(n), data: $0.baseAddress!)) }
            return true
        } } }
    }
}
