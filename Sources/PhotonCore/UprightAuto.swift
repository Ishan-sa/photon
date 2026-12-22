import Foundation

/// Lightroom's Upright buttons in the Transform panel.
public enum UprightMode: String, Codable, CaseIterable, Sendable {
    case off, auto, guided, level, vertical, full

    public var label: String { rawValue.capitalized }

    /// Worked out from the photo's own lines (not Off, nor Guided's).
    public var isAutomatic: Bool { self != .off && self != .guided }
}

/// Upright's part of a photo's Transform: the mode, and the correction worked out for it. The
/// sliders go on top of it, as in Lightroom.
public struct UprightCorrection: Codable, Equatable, Hashable, Sendable {
    public var mode: UprightMode = .off
    /// The photo → the corrected photo, a 3 × 3 matrix by rows, from the photo's centre in units of
    /// half its long side, so it's the same at every size. Nil: not worked out yet (settings
    /// pasted or synced from another photo, whose lines are its own).
    public var matrix: [Double]?
    /// Looked, and there were no strong lines to go by: the photo stays as it is.
    public var noLines = false
    /// The lens corrections the photo had when its lines were found: with others, Update finds them again.
    public var distortion: Double = 0
    public var profile = true

    public init(mode: UprightMode = .off) { self.mode = mode }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decodeIfPresent(UprightMode.self, forKey: .mode)) ?? .off
        let m = (try? c.decodeIfPresent([Double].self, forKey: .matrix)) ?? nil
        // a damaged matrix is worked out again rather than drawn
        matrix = m.flatMap { $0.count == 9 && $0.allSatisfy(\.isFinite) && abs(Matrix3($0).determinant) > 1e-6 ? $0 : nil }
        noLines = (try? c.decodeIfPresent(Bool.self, forKey: .noLines)) ?? false
        distortion = (try? c.decodeIfPresent(Double.self, forKey: .distortion)) ?? 0
        profile = (try? c.decodeIfPresent(Bool.self, forKey: .profile)) ?? true
    }

    /// Changes nothing about the photo.
    public var isIdentity: Bool { mode == .off || matrix == nil || Matrix3(matrix!).isApproximatelyIdentity() }

    /// A mode is chosen, but its correction isn't worked out for this photo yet.
    public var isPending: Bool { mode != .off && matrix == nil }

    /// The correction in an image of this size, from its centre in pixels.
    func pixels(width W: Double, height H: Double) -> Matrix3 {
        guard mode != .off, let m = matrix else { return .identity }
        let h = max(W, H) / 2
        return Matrix3.scale(h, h) * Matrix3(m) * Matrix3.scale(1 / h, 1 / h)
    }
}

extension Upright {
    /// Lightroom allows four guides.
    public static let maxGuides = 4

    /// A line as the camera saw it: the plane through the camera and the line, by its unit normal.
    struct Ray {
        var n: SIMD3<Double>
        /// Its middle and direction in the picture plane (focal length 1).
        var mx, my, ux, uy: Double
        /// Length as a share of the photo's long side.
        var length: Double
        /// Degrees from vertical.
        var lean: Double

        init?(_ s: LineSegment, width W: Double, height H: Double, focal f: Double) {
            let L = s.length
            guard L > 0 else { return nil }
            let a = SIMD3((s.x1 - W / 2) / f, (s.y1 - H / 2) / f, 1), b = SIMD3((s.x2 - W / 2) / f, (s.y2 - H / 2) / f, 1)
            n = unit(cross(a, b))
            mx = (a.x + b.x) / 2; my = (a.y + b.y) / 2
            ux = (s.x2 - s.x1) / L; uy = (s.y2 - s.y1) / L
            length = L / max(W, H)
            lean = s.lean
        }

        /// Degrees in the photo between the line and the direction, at its middle, to the point where
        /// lines along `v` meet.
        func miss(_ v: SIMD3<Double>) -> Double {
            let dx = v.x - mx * v.z, dy = v.y - my * v.z
            let c = ux * dy - uy * dx, d = ux * dx + uy * dy
            guard c != 0 || d != 0 else { return 90 }
            return abs(atan(c / (d == 0 ? 1e-12 : d))) * 180 / .pi
        }
    }

    /// What a photo's lines say about how the camera was held.
    public struct Scene: Sendable {
        public var segments: [LineSegment]
        public var width: Double
        public var height: Double
        /// In these pixels; nil when the file doesn't say (Full then tries a few).
        public var focal: Double?

        public init(segments: [LineSegment], width: Double, height: Double, focal: Double? = nil) {
            self.segments = segments; self.width = width; self.height = height; self.focal = focal
        }
    }

    /// How the camera was held, from the lines: `down` is where plumb lines point, in the camera's
    /// own axes (x right, y down, z ahead); `yaw` how far the wall ahead is turned (degrees).
    struct Pose { var down: SIMD3<Double>; var hasVerticals: Bool; var yaw: Double?; var focal: Double }

    // How far a hand-held or tripod shot is taken to be off, for telling plumb lines from others.
    static let maxPitch = 35.0, maxRoll = 15.0
    /// The most a wall is turned to face the camera: beyond it the far side is stretched beyond use.
    static let maxYaw = 35.0

    // MARK: Finding

    /// The camera's pose, or nil when the lines don't agree on one.
    static func pose(_ s: Scene, horizontals: Bool) -> Pose? {
        let long = max(s.width, s.height), diagonal = hypot(s.width, s.height)
        let usual = 28 / 43.267 * diagonal                // most interiors are shot around here
        let f = s.focal ?? usual
        func rays(_ f: Double) -> [Ray] { s.segments.compactMap { Ray($0, width: s.width, height: s.height, focal: f) } }
        let all = rays(f)
        guard let down = plumb(all) else {
            // no upright lines to speak of (the sea, a field): a horizon still says how far to turn it. With
            // upright lines that don't agree, level edges are likely ones going away, which slope by themselves.
            guard all.reduce(0, { abs($1.lean) <= 25 ? $0 + $1.length : $0 }) < 0.4 * s.height / long, let tilt = horizon(all, width: s.width / long) else { return nil }
            let r = tilt * .pi / 180
            return Pose(down: SIMD3(-sin(r), cos(r), 0), hasVerticals: false, yaw: nil, focal: f)
        }
        guard horizontals else { return Pose(down: down, hasVerticals: true, yaw: nil, focal: f) }
        if s.focal != nil { return Pose(down: down, hasVerticals: true, yaw: wall(all, down: down)?.yaw, focal: f) }
        // the focal length isn't known: the one at which level lines agree best
        var best: (score: Double, pose: Pose)?
        for mm in [18.0, 21, 24, 28, 35, 45, 60, 85] {
            let f = mm / 43.267 * diagonal, r = rays(f)
            guard let d = plumb(r), let w = wall(r, down: d) else { continue }
            let score = w.score * (mm == 28 ? 1.02 : 1)
            if best == nil || score > best!.score { best = (score, Pose(down: d, hasVerticals: true, yaw: w.yaw, focal: f)) }
        }
        return best?.pose ?? Pose(down: down, hasVerticals: true, yaw: nil, focal: f)
    }

    /// Where the photo's plumb lines point (door frames, windows, wall corners): the direction most
    /// line length agrees on. Lines that lean their own way (furniture, stair rails, leaves) don't
    /// agree with each other and are left out.
    static func plumb(_ all: [Ray]) -> SIMD3<Double>? {
        let near = all.filter { abs($0.lean) <= 40 }.sorted { $0.length > $1.length }
        guard !near.isEmpty else { return nil }
        // one long edge doesn't outvote three others
        func weight(_ r: Ray) -> Double { min(r.length, 0.235) }
        func angles(_ v: SIMD3<Double>) -> (pitch: Double, roll: Double) {
            (asin(max(-1, min(1, v.z))) * 180 / .pi, atan2(v.x, v.y) * 180 / .pi)
        }
        func prior(_ v: SIMD3<Double>) -> Double {
            let a = angles(v)
            guard abs(a.pitch) <= maxPitch, abs(a.roll) <= maxRoll else { return 0 }
            return exp(-0.5 * (pow(a.pitch / 20, 2) + pow(a.roll / 7, 2)))
        }
        func support(_ v: SIMD3<Double>, _ tolerance: Double) -> Double {
            near.reduce(0) { sum, r in
                let e = r.miss(v) / tolerance
                return e < 1 ? sum + weight(r) * (1 - e * e) : sum
            }
        }
        var found: [(v: SIMD3<Double>, score: Double)] = []
        func consider(_ v: SIMD3<Double>) {
            let d = v.y < 0 ? -v : v
            let p = prior(d)
            guard p > 0 else { return }
            found.append((d, support(d, 1.2) * p))
        }
        consider(SIMD3(0, 1, 0))
        let lead = Array(near.prefix(70))
        for i in lead.indices {
            // the camera level (not pitched), this line plumb
            let c = cross(lead[i].n, SIMD3(0, 0, 1))
            if length(c) > 1e-9 { consider(unit(c)) }
            for j in 0..<i {
                let v = cross(lead[i].n, lead[j].n)
                if length(v) > 1e-6 { consider(unit(v)) }
            }
        }
        // several directions can have a few lines each (a floorboard and a lamp's stem happen to
        // agree): the right one also has the level edges (skirting, floorboards, shelves) square to it
        found.sort { $0.score > $1.score }
        guard let top = found.first?.score, top > 0 else { return nil }
        let ranked = found.prefix(300).filter { $0.score > top * 0.3 }.map { (v: $0.v, score: $0.score * (0.3 + square(all, to: $0.v).share)) }
        guard let first = ranked.max(by: { $0.score < $1.score }) else { return nil }
        // another direction, well away from it, almost as good: the lines don't say which
        if ranked.contains(where: { $0.score > first.score * 0.93 && dot($0.v, first.v) < cos(4 * .pi / 180) }) { return nil }
        var best = first.v
        // refined on the lines that agree: least squares of how far each misses, a long line being
        // the surer the longer it is; barely held to a level camera, for when they're all in one place
        for round in 0..<8 {
            let tolerance = round < 3 ? 1.2 : 0.7
            var m = Sym3()
            let noise = 0.0008                  // about a pixel at the size lines are found at
            for r in near {
                let e = r.miss(best) / tolerance
                guard e < 1 else { continue }
                let w = pow(r.length / noise, 2) * pow(1 - e * e, 2)
                m.add(r.n, w)
            }
            m.add(SIMD3(0, 0, 1), 1 / pow(12 * .pi / 180, 2))
            m.add(SIMD3(1, 0, 0), 1 / pow(5 * .pi / 180, 2))
            let v = m.smallest()
            let d = v.y < 0 ? -v : v
            guard prior(d) > 0 else { break }
            best = d
        }
        // strong enough to go by? enough length, and clearly more of it than lines lying any way would
        // give by chance (floorboards running away from the camera lie the room's way: they don't count against it)
        let inliers = near.filter { $0.miss(best) < 0.8 }
        let e1 = unit(SIMD3(1, 0, 0) - best * best.x), e2 = cross(e1, best), a = square(all, to: best).yaw * .pi / 180
        let one = e1 * cos(a) + e2 * sin(a), other = e2 * cos(a) - e1 * sin(a)
        let agreed = inliers.reduce(0) { $0 + weight($1) }
        let total = near.reduce(0) { sum, r in r.miss(best) >= 0.8 && min(r.miss(one), r.miss(other)) < 2 ? sum : sum + weight(r) }
        guard inliers.count >= 2, agreed >= 0.3, agreed >= 0.22 * total else { return nil }
        return best
    }

    /// How much of the other lines runs level in one direction or at a right angle to it, if `down` is
    /// plumb (0…1; in most rooms, most of them), and which way that is (degrees, as `wall`'s yaw).
    static func square(_ all: [Ray], to down: SIMD3<Double>) -> (share: Double, yaw: Double) {
        let e1 = unit(SIMD3(1, 0, 0) - down * down.x), e2 = cross(e1, down)
        var bins = [Double](repeating: 0, count: 90), total = 0.0
        for r in all where r.miss(down) > 3 {
            let v = cross(r.n, down), sure = min(1, length(v) / 0.3)
            guard sure > 0.2 else { continue }           // it lies along the horizon: level whichever way it runs
            var a = atan2(dot(v, e2), dot(v, e1)) * 180 / .pi
            a = (a + 360).truncatingRemainder(dividingBy: 90)
            let w = min(r.length, 0.35) * sure
            bins[min(89, Int(a))] += w
            total += w
        }
        guard total > 0 else { return (0, 0) }
        var peak = 0.0, yaw = 0.0
        for i in 0..<90 {
            let near = bins[i] + bins[(i + 1) % 90] + bins[(i + 2) % 90]
            if near > peak { peak = near; yaw = Double(i) + 1.5 }
        }
        return (peak / total, yaw)
    }

    /// Degrees a horizon or level edges fall to the right (nil: none stands out).
    static func horizon(_ all: [Ray], width W: Double) -> Double? {
        let near = all.compactMap { r -> (tilt: Double, w: Double)? in
            var t = atan2(r.uy, r.ux) * 180 / .pi
            if t > 90 { t -= 180 } else if t <= -90 { t += 180 }
            return abs(t) <= maxRoll ? (t, r.length) : nil
        }
        let total = near.reduce(0) { $0 + $1.w }
        guard total > 0 else { return nil }
        func support(_ t: Double) -> Double {
            near.reduce(0) { s, r in let e = (r.tilt - t) / 0.6; return abs(e) < 1 ? s + r.w * (1 - e * e) : s }
        }
        guard let best = near.max(by: { support($0.tilt) < support($1.tilt) }) else { return nil }
        let agree = near.filter { abs($0.tilt - best.tilt) < 0.6 }
        let sum = agree.reduce(0) { $0 + $1.w }
        // most of what's there agrees: an edge going away from the camera slopes too, but alone
        guard sum >= 0.5 * W, sum >= 0.6 * total, sum >= 0.4 * all.reduce(0, { $0 + $1.length }) else { return nil }
        return agree.reduce(0) { $0 + $1.tilt * $1.w * $1.w } / agree.reduce(0) { $0 + $1.w * $1.w }
    }

    /// How far the wall ahead is turned from facing the camera, from level lines: those along it, and
    /// those going away from it at a right angle.
    static func wall(_ all: [Ray], down: SIMD3<Double>) -> (yaw: Double, score: Double)? {
        let e1 = unit(SIMD3(1, 0, 0) - down * down.x), e2 = cross(e1, down)
        let level = all.filter { $0.miss(down) > 3 && length(cross($0.n, down)) > 0.08 }
        let total = level.reduce(0) { $0 + min($1.length, 0.4) }
        guard total > 0 else { return nil }
        func along(_ yaw: Double) -> SIMD3<Double> { let a = yaw * .pi / 180; return e1 * cos(a) + e2 * sin(a) }
        func support(_ v: SIMD3<Double>) -> Double {
            level.reduce(0) { s, r in let e = r.miss(v) / 1.0; return e < 1 ? s + min(r.length, 0.4) * (1 - e * e) : s }
        }
        var best = (yaw: 0.0, score: 0.0)
        for i in stride(from: -45.0, through: 45, by: 0.25) {
            let s = (support(along(i)) + 0.5 * support(along(i + 90))) * exp(-0.5 * pow(i / 28, 2))
            if s > best.score { best = (i, s) }
        }
        // finer, on the lines that agree
        for d in [0.12, 0.06, 0.03] {
            for t in [best.yaw - d, best.yaw + d] {
                let s = (support(along(t)) + 0.5 * support(along(t + 90))) * exp(-0.5 * pow(t / 28, 2))
                if s > best.score { best = (t, s) }
            }
        }
        // the wall itself has to show: lines along it, with ones going away from it (floorboards) as witnesses
        func agreed(_ v: SIMD3<Double>) -> Double { level.reduce(0) { $1.miss(v) < 0.8 ? $0 + min($1.length, 0.4) : $0 } }
        let wall = agreed(along(best.yaw)), away = agreed(along(best.yaw + 90))
        guard wall >= 0.12, wall + 0.5 * away >= 0.35, wall + away >= 0.15 * total else { return nil }
        return best
    }

    // MARK: Correcting

    /// The correction for a mode, from the photo's lines; nil when they don't say (no strong lines).
    static func matrix(_ mode: UprightMode, _ s: Scene) -> Matrix3? {
        guard mode.isAutomatic, let p = pose(s, horizontals: mode == .full || mode == .auto) else { return nil }
        let roll = atan2(p.down.x, p.down.y), pitch = asin(max(-1, min(1, p.down.z)))
        func turned(_ d: SIMD3<Double>, _ yaw: Double) -> Matrix3 { rectify(down: d, along: yaw, focal: p.focal, width: s.width, height: s.height) }
        let level = turned(SIMD3(sin(roll), cos(roll), 0), 0)
        if mode == .level || !p.hasVerticals { return level }
        if mode == .vertical { return keeps(turned(p.down, 0), s) ? turned(p.down, 0) : level }
        if mode == .full {
            if let y = p.yaw, abs(y) <= maxYaw, keeps(turned(p.down, y), s) { return turned(p.down, y) }
            return keeps(turned(p.down, 0), s) ? turned(p.down, 0) : level
        }
        // Auto, the balanced one: plumb lines upright (a camera pointed far up or down is left with a
        // little of it, as an eye expects), and a wall that nearly faces the camera squared up; one
        // seen at an angle keeps its perspective
        let easy = 20 * Double.pi / 180
        let kept = abs(pitch) <= easy ? 0 : (abs(pitch) - easy) * 0.5 * (pitch < 0 ? -1 : 1)
        let d = SIMD3(sin(roll) * cos(pitch - kept), cos(roll) * cos(pitch - kept), sin(pitch - kept))
        var yaw = p.yaw ?? 0
        let t = min(1, max(0, (abs(yaw) - 8) / 8))
        yaw *= 1 - t * t * (3 - 2 * t)
        for m in [turned(d, yaw), turned(d, 0)] where keeps(m, s) { return m }
        return level
    }

    /// Whether enough of the photo is left inside the frame: a correction that throws most of it away is a wild one.
    private static func keeps(_ m: Matrix3, _ s: Scene) -> Bool { keptShare(m, width: s.width, height: s.height) >= 0.3 }

    /// The picture the camera would have taken from the same spot held level: plumb lines (`down`)
    /// straight down, and the wall turned `along` degrees facing it. In units of half the long side,
    /// from the centre; the photo's middle keeps its size, and the largest upright rectangle of
    /// picture is centred.
    static func rectify(down: SIMD3<Double>, along yaw: Double, focal f: Double, width W: Double, height H: Double) -> Matrix3 {
        let e1 = unit(SIMD3(1, 0, 0) - down * down.x), e2 = cross(e1, down)
        let a = yaw * .pi / 180
        let x = e1 * cos(a) + e2 * sin(a), z = cross(x, down)
        return framed(camera(x, down, z, focal: f / (max(W, H) / 2)), width: W, height: H)
    }

    /// K·R·K⁻¹ for the rotation with these rows.
    private static func camera(_ x: SIMD3<Double>, _ y: SIMD3<Double>, _ z: SIMD3<Double>, focal f: Double) -> Matrix3 {
        Matrix3([x.x, x.y, x.z * f, y.x, y.y, y.z * f, z.x / f, z.y / f, z.z])
    }

    /// The correction with the photo's middle at its own size and the usable picture centred.
    static func framed(_ m: Matrix3, width W: Double, height H: Double) -> Matrix3 {
        let e = 1e-4
        let o = m.apply(0, 0), dx = m.apply(e, 0), dy = m.apply(0, e)
        let area = abs((dx.x - o.x) * (dy.y - o.y) - (dx.y - o.y) * (dy.x - o.x)) / (e * e)
        guard area > 1e-9, area.isFinite else { return .identity }
        let k = 1 / area.squareRoot()
        var out = Matrix3.scale(k, k) * Matrix3.translate(-o.x, -o.y) * m
        if let r = largest(out, width: W, height: H) { out = Matrix3.translate(-r.x, -r.y) * out }
        let w = out.m[8]
        return w == 0 ? .identity : Matrix3(out.m.map { $0 / w })
    }

    /// The largest rectangle of the photo's shape inside the corrected photo: its centre and size (1:
    /// the photo's own). Nil when a corner is behind the camera.
    static func largest(_ m: Matrix3, width W: Double, height H: Double) -> (x: Double, y: Double, scale: Double)? {
        let h = max(W, H) / 2, a = W / 2 / h, b = H / 2 / h
        var q: [(x: Double, y: Double)] = []
        for (x, y) in [(-a, -b), (a, -b), (a, b), (-a, b)] {
            let p = m.apply(x, y)
            guard p.w > 1e-6 else { return nil }
            q.append((p.x, p.y))
        }
        // each edge keeps the rectangle's nearest corner inside: n·c + t·reach ≤ d. The best (c, t)
        // is where three of the four edges touch.
        var edges: [(nx: Double, ny: Double, reach: Double, d: Double)] = []
        for i in 0..<4 {
            let p = q[i], r = q[(i + 1) % 4], L = hypot(r.x - p.x, r.y - p.y)
            guard L > 1e-9 else { return nil }
            let nx = (r.y - p.y) / L, ny = -(r.x - p.x) / L       // outwards (corners run clockwise, y down)
            edges.append((nx, ny, abs(nx) * a + abs(ny) * b, nx * p.x + ny * p.y))
        }
        var best: (x: Double, y: Double, scale: Double)?
        for skip in 0..<4 {
            let e = (0..<4).filter { $0 != skip }.map { edges[$0] }
            let M = Matrix3([e[0].nx, e[0].ny, e[0].reach, e[1].nx, e[1].ny, e[1].reach, e[2].nx, e[2].ny, e[2].reach])
            guard abs(M.determinant) > 1e-9 else { continue }
            let i = M.inverse().m
            let x = i[0] * e[0].d + i[1] * e[1].d + i[2] * e[2].d
            let y = i[3] * e[0].d + i[4] * e[1].d + i[5] * e[2].d
            let t = i[6] * e[0].d + i[7] * e[1].d + i[8] * e[2].d
            guard t > 0, edges.allSatisfy({ $0.nx * x + $0.ny * y + t * $0.reach <= $0.d + 1e-7 }) else { continue }
            if best == nil || t > best!.scale { best = (x, y, t) }
        }
        return best
    }

    /// How much of the photo Constrain Crop would leave (0…1 of its area).
    static func keptShare(_ m: Matrix3, width W: Double, height H: Double) -> Double {
        guard let r = largest(m, width: W, height: H) else { return 0 }
        let h = max(W, H) / 2, a = W / 2 / h * r.scale, b = H / 2 / h * r.scale, inv = m.inverse()
        let p = [(-a, -b), (a, -b), (a, b), (-a, b)].map { inv.apply(r.x + $0.0, r.y + $0.1) }
        guard p.allSatisfy({ $0.w * p[0].w > 0 }) else { return 0 }
        var twice = 0.0
        for i in 0..<4 { let u = p[i], v = p[(i + 1) % 4]; twice += u.x * v.y - v.x * u.y }
        return abs(twice) / 2 / (4 * (W / 2 / h) * (H / 2 / h))
    }

    // MARK: Guided

    /// Guided: the camera turned so that every guide ends up straight; nil with fewer than two. Two
    /// guides each way are met exactly, whatever the lens; fewer, by the smallest turn that does it.
    static func guided(_ guides: [Guide], width W: Double, height H: Double, focal: Double?) -> Matrix3? {
        guard guides.count >= 2 else { return nil }
        let f = focal ?? 28 / 43.267 * hypot(W, H)
        func ray(_ g: Guide) -> Ray? { Ray(LineSegment(x1: g.x1, y1: g.y1, x2: g.x2, y2: g.y2), width: W, height: H, focal: f) }
        let v = guides.filter(\.isVertical).compactMap(ray), h = guides.filter { !$0.isVertical }.compactMap(ray)
        /// Where the lines of these rays meet.
        func meeting(_ r: [Ray]) -> SIMD3<Double> {
            var m = Sym3()
            for x in r { m.add(x.n, x.length * x.length) }
            return m.smallest()
        }
        let X = SIMD3<Double>(1, 0, 0), Y = SIMD3<Double>(0, 1, 0)
        var down: SIMD3<Double>, along: SIMD3<Double>
        switch (v.count, h.count) {
        case (2..., _):
            down = meeting(v); if down.y < 0 { down = -down }
            along = h.count >= 2 ? meeting(h) : h.count == 1 ? cross(h[0].n, down) : X - down * down.x
        case (_, 2...):
            along = meeting(h); if along.x < 0 { along = -along }
            down = v.count == 1 ? cross(v[0].n, along) : Y - along * along.y
        case (1, 1):
            // one each way: down lies in the upright one's plane, along in the other's, at a right angle
            var best = (cost: Double.infinity, down: Y, along: X)
            let a = unit(Y - v[0].n * v[0].n.y), b = cross(v[0].n, a)
            for i in -800...800 {
                let t = Double(i) / 800 * 60 * .pi / 180
                let d = a * cos(t) + b * sin(t), l = cross(h[0].n, d)
                guard length(l) > 1e-6 else { continue }
                var u = unit(l); if u.x < 0 { u = -u }
                let cost = pow(acos(max(-1, min(1, d.y))), 2) + pow(acos(max(-1, min(1, u.x))), 2)
                if cost < best.cost { best = (cost, d, u) }
            }
            down = best.down; along = best.along
        default: return nil
        }
        guard length(down) > 1e-6, length(along) > 1e-6 else { return nil }
        down = unit(down); if down.y < 0 { down = -down }
        along = unit(along); if along.x < 0 { along = -along }
        let x = unit(along - down * dot(along, down))
        var m = camera(x, down, cross(x, down), focal: f / (max(W, H) / 2))
        // guides that a turn alone can't square (another focal length, or edges that aren't): the rest
        // of the way with a shear, so the level ones are level
        let far = m.m, l = SIMD3(along.x * f / (max(W, H) / 2), along.y * f / (max(W, H) / 2), along.z)
        let px = far[0] * l.x + far[1] * l.y + far[2] * l.z, py = far[3] * l.x + far[4] * l.y + far[5] * l.z, pw = far[6] * l.x + far[7] * l.y + far[8] * l.z
        if abs(px) > 1e-9, abs(pw) < 1e-6 * abs(px) { m = Matrix3([1, 0, 0, -py / px, 1, 0, 0, 0, 1]) * m }
        // beyond this it's a slip of the hand, not an edge that should be straight
        guard down.y > cos(60 * .pi / 180), along.x > cos(65 * .pi / 180), largest(m, width: W, height: H) != nil else { return nil }
        return framed(m, width: W, height: H)
    }
}

// MARK: Vectors

private func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
private func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
private func length(_ a: SIMD3<Double>) -> Double { dot(a, a).squareRoot() }
private func unit(_ a: SIMD3<Double>) -> SIMD3<Double> { let l = length(a); return l > 0 ? a / l : a }

/// A sum of weighted v·vᵀ, and the direction it's smallest along (Jacobi rotations).
private struct Sym3 {
    var a = [Double](repeating: 0, count: 9)
    mutating func add(_ v: SIMD3<Double>, _ w: Double) {
        let c = [v.x, v.y, v.z]
        for i in 0..<3 { for j in 0..<3 { a[i * 3 + j] += w * c[i] * c[j] } }
    }
    func smallest() -> SIMD3<Double> {
        var m = a, v = [1.0, 0, 0, 0, 1, 0, 0, 0, 1]
        for _ in 0..<30 {
            var off = 0.0
            for (p, q) in [(0, 1), (0, 2), (1, 2)] {
                let g = m[p * 3 + q]
                off += abs(g)
                guard abs(g) > 1e-300 else { continue }
                let t0 = (m[q * 3 + q] - m[p * 3 + p]) / (2 * g)
                let t = (t0 >= 0 ? 1.0 : -1.0) / (abs(t0) + (t0 * t0 + 1).squareRoot())
                let c = 1 / (t * t + 1).squareRoot(), s = t * c
                for k in 0..<3 {
                    let x = m[k * 3 + p], y = m[k * 3 + q]
                    m[k * 3 + p] = c * x - s * y; m[k * 3 + q] = s * x + c * y
                }
                for k in 0..<3 {
                    let x = m[p * 3 + k], y = m[q * 3 + k]
                    m[p * 3 + k] = c * x - s * y; m[q * 3 + k] = s * x + c * y
                }
                for k in 0..<3 {
                    let x = v[k * 3 + p], y = v[k * 3 + q]
                    v[k * 3 + p] = c * x - s * y; v[k * 3 + q] = s * x + c * y
                }
            }
            if off < 1e-14 * (abs(m[0]) + abs(m[4]) + abs(m[8])) { break }
        }
        let i = [0, 1, 2].min { m[$0 * 4] < m[$1 * 4] }!
        return SIMD3(v[i], v[3 + i], v[6 + i])
    }
}
