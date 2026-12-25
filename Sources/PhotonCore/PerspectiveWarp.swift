import CoreGraphics
import Foundation

// Edit ▸ Perspective Warp: the planes put on the picture (Layout) and where their corners were dragged to
// (Warp). Every plane is four pins, and planes joined along an edge share the two pins at its ends. What the
// warp does to the picture between them is worked out in PerspectiveWarpSolve.swift and drawn by
// PerspectiveWarpRender.swift.
//
// Places are px of the layer's bounds as they were when it was made (`width` × `height`, top-left origin), so
// the warp follows the layer when it is moved or scaled, as Liquify and Puppet Warp do.

public struct PerspectiveWarp: Codable, Equatable, Hashable, Sendable {
    public struct Pin: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        /// On the picture as it was (Layout).
        public var at: CGPoint
        /// Where it's dragged to (Warp).
        public var to: CGPoint
        public init(at: CGPoint, to: CGPoint? = nil) { self.at = at; self.to = to ?? at }
    }

    /// Four pins clockwise, from the top left one.
    public struct Plane: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        public var pins: [UUID]
        public var edges: [Edge] { (0..<4).map { Edge(pins[$0], pins[($0 + 1) % 4]) } }
    }

    /// The side between two pins, whichever way round.
    public struct Edge: Codable, Equatable, Hashable, Sendable {
        public let a, b: UUID
        public init(_ a: UUID, _ b: UUID) { (self.a, self.b) = a.uuidString < b.uuidString ? (a, b) : (b, a) }
    }

    /// A side ⇧-clicked straight: it stays upright, or level, while pins are dragged.
    public struct Straight: Codable, Equatable, Hashable, Sendable {
        public var edge: Edge
        public var vertical: Bool
        public init(_ edge: Edge, vertical: Bool) { self.edge = edge; self.vertical = vertical }
    }

    public enum Space: Sendable { case layout, warp }

    public var width: Double, height: Double
    public private(set) var pins: [Pin] = []
    public private(set) var planes: [Plane] = []
    public private(set) var straight: [Straight] = []

    /// The most planes there can be.
    public static let most = 32

    public init(width: Double, height: Double) { self.width = max(width, 1); self.height = max(height, 1) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func size(_ k: CodingKeys) throws -> Double { let v = try c.decode(Double.self, forKey: k); return v.isFinite && v >= 1 ? v : 1 }
        width = try size(.width); height = try size(.height)
        let p = ((try? c.decodeIfPresent([Pin].self, forKey: .pins)) ?? nil ?? []).filter { [$0.at.x, $0.at.y, $0.to.x, $0.to.y].allSatisfy { $0.isFinite && abs($0) < 1e7 } }
        let known = Set(p.map(\.id))
        planes = Array((((try? c.decodeIfPresent([Plane].self, forKey: .planes)) ?? nil) ?? []).filter { $0.pins.count == 4 && Set($0.pins).count == 4 && known.isSuperset(of: $0.pins) }.prefix(Self.most))
        pins = p
        straight = (try? c.decodeIfPresent([Straight].self, forKey: .straight)) ?? nil ?? []
        tidy()
        if !isGood(.layout) { planes = []; tidy() } else if !isGood(.warp) { removeWarp() }
    }

    // MARK: Reading

    public func pin(_ id: UUID) -> Pin? { pins.first { $0.id == id } }
    public func place(_ id: UUID, _ s: Space) -> CGPoint { pin(id).map { s == .warp ? $0.to : $0.at } ?? .zero }
    public func corners(_ p: Plane, _ s: Space) -> [CGPoint] { p.pins.map { place($0, s) } }
    public var edges: [Edge] { var seen = Set<Edge>(); return planes.flatMap(\.edges).filter { seen.insert($0).inserted } }
    public func ends(_ e: Edge, _ s: Space) -> (CGPoint, CGPoint) { (place(e.a, s), place(e.b, s)) }
    public func isStraight(_ e: Edge) -> Bool { straight.contains { $0.edge == e } }
    /// The sides two planes share.
    public var joints: [Edge] { edges.filter { e in planes.filter { $0.edges.contains(e) }.count > 1 } }
    public var movedPins: Int { pins.filter { $0.at != $0.to }.count }
    public var isIdentity: Bool { planes.isEmpty || movedPins == 0 }

    public var summary: String {
        guard !planes.isEmpty else { return "no planes" }
        func n(_ c: Int, _ s: String) -> String { "\(c) \(s)\(c == 1 ? "" : "s")" }
        return n(planes.count, "plane") + (movedPins == 0 ? ", not warped" : ", \(n(movedPins, "pin")) moved") + (straight.isEmpty ? "" : ", \(n(straight.count, "straight edge"))")
    }

    // MARK: What planes can be

    static func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double { Double((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) }

    /// Clockwise as seen, every corner turning the same way, no side a speck.
    public static func isPlane(_ q: [CGPoint]) -> Bool {
        guard q.count == 4 else { return false }
        return (0..<4).allSatisfy { i in
            let a = q[i], b = q[(i + 1) % 4], c = q[(i + 2) % 4], l = Double(hypot(b.x - a.x, b.y - a.y)), m = Double(hypot(c.x - b.x, c.y - b.y))
            return l >= 4 && m >= 4 && cross(a, b, c) / (l * m) > 0.02
        }
    }

    /// Four places in any order as a plane's corners: clockwise from the top left one. nil when they aren't one.
    public static func ordered(_ p: [CGPoint]) -> [CGPoint]? {
        guard p.count == 4 else { return nil }
        let c = CGPoint(x: p.map(\.x).reduce(0, +) / 4, y: p.map(\.y).reduce(0, +) / 4)
        var q = p.sorted { atan2($0.y - c.y, $0.x - c.x) < atan2($1.y - c.y, $1.x - c.x) }
        let first = q.indices.min { q[$0].x + q[$0].y < q[$1].x + q[$1].y }!
        q = Array(q[first...] + q[..<first])
        return isPlane(q) ? q : nil
    }

    /// How far apart two planes are along the direction that parts them best (below 0: they overlap).
    static func gap(_ a: [CGPoint], _ b: [CGPoint]) -> Double {
        var best = -Double.infinity
        for (p, q) in [(a, b), (b, a)] {
            for i in 0..<4 {
                let s = p[i], t = p[(i + 1) % 4], l = Double(hypot(t.x - s.x, t.y - s.y))
                guard l > 0 else { continue }
                best = max(best, q.map { -Self.cross(s, t, $0) / l }.min()!)
            }
        }
        return best
    }

    /// Whether the planes can be used where they are: each one a plane, none over another.
    public func isGood(_ s: Space) -> Bool {
        let q = planes.map { corners($0, s) }
        guard q.allSatisfy(Self.isPlane) else { return false }
        for i in q.indices { for j in q.indices where j > i {
            let joined = !Set(planes[i].pins).isDisjoint(with: planes[j].pins)
            // two planes that don't meet need something between them to stretch
            guard Self.gap(q[i], q[j]) >= (joined ? -0.01 : 2) else { return false }
        } }
        return true
    }

    // MARK: Layout

    /// A plane drawn with these corners, those near another plane's (`joins`) put on them. nil when it can't be one.
    @discardableResult public mutating func addPlane(_ corners: [CGPoint], joins: [Int: UUID] = [:]) -> UUID? {
        guard planes.count < Self.most, let q = joins.isEmpty ? Self.ordered(corners) : corners, q.count == 4 else { return nil }
        var w = self, ids: [UUID] = []
        // drawn on a picture that's already warped, it starts on what is there now
        let now = isIdentity ? nil : PerspectiveWarpSolution.of(self)
        for (i, c) in q.enumerated() {
            if let id = joins[i], pin(id) != nil { ids.append(id); continue }
            let p = Pin(at: c, to: now?.forward(c))
            w.pins.append(p); ids.append(p.id)
        }
        guard Set(ids).count == 4 else { return nil }
        let plane = Plane(pins: ids)
        w.planes.append(plane)
        guard w.isGood(.layout) else { return nil }
        w.settle()
        self = w
        return plane.id
    }

    public mutating func removePlane(_ id: UUID) {
        planes.removeAll { $0.id == id }
        tidy()
    }

    /// For corners being dragged (`q`, with the sides between them by their numbers), the other planes' pins they
    /// would join: a side near another plane's side takes both its ends, a corner near a pin takes that. Two corners
    /// never take the same pin.
    public func joins(_ q: [CGPoint], sides: [(Int, Int)], except own: Set<UUID>, within r: Double) -> [Int: UUID] {
        func off(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> (Double, Double) {
            let dx = b.x - a.x, dy = b.y - a.y, t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / max(dx * dx + dy * dy, 1e-9), k = min(max(t, 0), 1)
            return (Double(hypot(p.x - a.x - dx * k, p.y - a.y - dy * k)), Double(t))
        }
        var near: [([(Int, UUID)], Double)] = []
        for (i, j) in sides { for e in edges where !own.contains(e.a) && !own.contains(e.b) {
            let (c, d) = ends(e, .layout), a = q[i], b = q[j], along = [off(a, c, d), off(b, c, d)], back = [off(c, a, b), off(d, a, b)]
            let far = min(along.map(\.0).max()!, back.map(\.0).max()!)
            // beside each other for at least half of the longer one
            func shared(_ t: [Double]) -> Double { max(0, min(max(t[0], t[1]), 1) - max(min(t[0], t[1]), 0)) }
            guard far <= r, min(shared(along.map(\.1)), shared(back.map(\.1))) >= 0.5 else { continue }
            near.append((along[0].1 < along[1].1 ? [(i, e.a), (j, e.b)] : [(i, e.b), (j, e.a)], far))
        } }
        for i in q.indices { for p in pins where !own.contains(p.id) {
            let d = Double(hypot(p.at.x - q[i].x, p.at.y - q[i].y))
            if d <= r { near.append(([(i, p.id)], d + r)) }        // after the sides
        } }
        var out: [Int: UUID] = [:]
        for (pairs, _) in near.sorted(by: { $0.1 < $1.1 }) where pairs.allSatisfy({ i, id in out[i] == nil && !out.values.contains(id) }) {
            for (i, id) in pairs { out[i] = id }
        }
        return out
    }

    /// Pins put somewhere else on the picture; the warp they had goes with them. false when the planes can't be so.
    @discardableResult public mutating func lay(_ places: [UUID: CGPoint]) -> Bool {
        var w = self
        for i in w.pins.indices {
            guard let p = places[w.pins[i].id] else { continue }
            w.pins[i].to.x += p.x - w.pins[i].at.x; w.pins[i].to.y += p.y - w.pins[i].at.y
            w.pins[i].at = p
        }
        guard w.isGood(.layout) else { return false }
        w.settle()
        self = w
        return true
    }

    /// `lay` as far towards the places as the planes can go.
    public mutating func lay(towards places: [UUID: CGPoint]) {
        self = furthest { t in
            var w = self
            return w.lay(places.reduce(into: [:]) { o, e in let a = place(e.key, .layout); o[e.key] = CGPoint(x: a.x + (e.value.x - a.x) * t, y: a.y + (e.value.y - a.y) * t) }) ? w : nil
        }
    }

    /// Pins let go on others: each pair becomes one, and the pins that came along go to `places`. false when the planes can't be so.
    @discardableResult public mutating func join(_ pairs: [UUID: UUID], laying places: [UUID: CGPoint] = [:]) -> Bool {
        var w = self
        for i in w.pins.indices {
            guard pairs[w.pins[i].id] == nil, let p = places[w.pins[i].id] else { continue }
            w.pins[i].to.x += p.x - w.pins[i].at.x; w.pins[i].to.y += p.y - w.pins[i].at.y
            w.pins[i].at = p
        }
        for i in w.planes.indices { w.planes[i].pins = w.planes[i].pins.map { pairs[$0] ?? $0 } }
        guard w.planes.allSatisfy({ Set($0.pins).count == 4 }) else { return false }
        w.tidy()
        guard w.isGood(.layout) else { return false }
        w.settle()
        self = w
        return true
    }

    /// The pins of a plane and of every plane joined to it, one after another.
    public func joined(to plane: Plane) -> Set<UUID> {
        var all = Set(plane.pins), n = 0
        while n != all.count { n = all.count; for p in planes where !all.isDisjoint(with: p.pins) { all.formUnion(p.pins) } }
        return all
    }

    /// The lines drawn over a plane, `n` cells each way, its sides left out: from one side to the other, where they are in `s`.
    public func grid(_ plane: Plane, _ s: Space, cells n: Int) -> [(CGPoint, CGPoint)] {
        guard let H = PerspectiveSet.square(to: corners(plane, .layout)) else { return [] }
        let now = s == .warp && !isIdentity ? PerspectiveWarpSolution.of(self) : nil, k = planes.firstIndex(of: plane)
        func at(_ u: Double, _ v: Double) -> CGPoint {
            let p = H.apply(u, v)
            guard let now, let k, now.faces.indices.contains(k) else { return CGPoint(x: p.x, y: p.y) }
            let q = now.faces[k].forward(SIMD2(p.x, p.y))
            return CGPoint(x: q.x, y: q.y)
        }
        return (1..<max(n, 2)).flatMap { i in let t = Double(i) / Double(n); return [(at(t, 0), at(t, 1)), (at(0, t), at(1, t))] }
    }

    /// ⇧-dragging a side: it slides along the sides next to it, so the plane gets longer or shorter in its own perspective.
    public func stretched(_ plane: Plane, side i: Int, to p: CGPoint) -> [UUID: CGPoint]? {
        let q = corners(plane, .layout), a = q[i], b = q[(i + 1) % 4], d = q[(i + 3) % 4], c = q[(i + 2) % 4]
        guard let H = PerspectiveSet.square(to: [d, a, b, c]) else { return nil }
        // the plane's own coordinates: 0 on the far side, 1 on this one
        let at = H.inverse().apply(p.x, p.y)
        guard at.x.isFinite, at.w > 0, at.x > 0.02 else { return nil }
        let A = H.apply(at.x, 0), B = H.apply(at.x, 1)
        guard A.w > 0.01, B.w > 0.01 else { return nil }
        return [plane.pins[i]: CGPoint(x: A.x, y: A.y), plane.pins[(i + 1) % 4]: CGPoint(x: B.x, y: B.y)]
    }

    // MARK: Warp

    /// Pins dragged by `d`; the sides held straight take what they are tied to along. They stop where a plane would fold.
    public mutating func move(_ ids: Set<UUID>, by d: CGPoint) {
        let (xs, ys) = (ties(vertical: true), ties(vertical: false))
        let x = Set(ids.flatMap { xs[$0] ?? [$0] }), y = Set(ids.flatMap { ys[$0] ?? [$0] })
        self = furthest { t in
            var w = self
            for i in w.pins.indices {
                if x.contains(w.pins[i].id) { w.pins[i].to.x += d.x * t }
                if y.contains(w.pins[i].id) { w.pins[i].to.y += d.y * t }
            }
            return w.isGood(.warp) ? w : nil
        }
    }

    /// A pin put at a place (and what it's tied to with it). false when a plane would fold.
    @discardableResult public mutating func put(_ id: UUID, at p: CGPoint) -> Bool {
        guard let from = pin(id)?.to else { return false }
        move([id], by: CGPoint(x: p.x - from.x, y: p.y - from.y))
        let now = place(id, .warp)
        return hypot(now.x - p.x, now.y - p.y) < 0.01
    }

    /// Pins put at places all at once, whatever holds them; sides kept straight are made so again. false when a plane would fold.
    @discardableResult public mutating func send(_ places: [UUID: CGPoint]) -> Bool {
        var w = self
        for i in w.pins.indices { if let p = places[w.pins[i].id] { w.pins[i].to = p } }
        w.hold()
        guard w.isGood(.warp) else { return false }
        self = w
        return true
    }

    private func furthest(_ f: (Double) -> PerspectiveWarp?) -> PerspectiveWarp {
        if let w = f(1) { return w }
        var lo = 0.0, hi = 1.0, best = self
        for _ in 0..<14 { let m = (lo + hi) / 2; if let w = f(m) { best = w; lo = m } else { hi = m } }
        return best
    }

    /// The pins each pin is tied to by sides held upright (they share an x) or level (a y), itself too.
    private func ties(vertical: Bool) -> [UUID: Set<UUID>] {
        var out: [UUID: Set<UUID>] = [:]
        for s in straight where s.vertical == vertical {
            let u = (out[s.edge.a] ?? [s.edge.a]).union(out[s.edge.b] ?? [s.edge.b])
            for id in u { out[id] = u }
        }
        return out
    }

    /// The sides held straight made so again: what is tied together takes its mean.
    private mutating func hold() {
        for v in [true, false] {
            var done = Set<UUID>()
            for (_, group) in ties(vertical: v).sorted(by: { $0.key.uuidString < $1.key.uuidString }) where done.isDisjoint(with: group) {
                done.formUnion(group)
                let members = pins.indices.filter { group.contains(pins[$0].id) }
                let m = members.map { v ? pins[$0].to.x : pins[$0].to.y }.reduce(0, +) / CGFloat(max(members.count, 1))
                for i in members { if v { pins[i].to.x = m } else { pins[i].to.y = m } }
            }
        }
    }

    /// Whether a side stands more than it lies, where it is now.
    public func isUpright(_ e: Edge) -> Bool { let (a, b) = ends(e, .warp); return abs(a.x - b.x) < abs(a.y - b.y) }

    /// ⇧-click: the side straight and kept so, or free again. false when a plane would fold.
    @discardableResult public mutating func toggleStraight(_ e: Edge) -> Bool {
        if isStraight(e) { straight.removeAll { $0.edge == e }; return true }
        return straighten(e, vertical: isUpright(e))
    }

    @discardableResult public mutating func straighten(_ e: Edge, vertical: Bool) -> Bool {
        guard edges.contains(e) else { return false }
        var w = self
        w.straight.removeAll { $0.edge == e }
        w.straight.append(Straight(e, vertical: vertical))
        w.hold()
        guard w.isGood(.warp) else { return false }
        self = w
        return true
    }

    /// Auto-straighten vertical lines, Auto-level horizontal lines, Auto-warp to both: every side near upright or
    /// near level made so, the nearest first. One that would fold a plane is left.
    public mutating func auto(vertical: Bool, horizontal: Bool) {
        func off(_ e: Edge) -> Double { let (a, b) = ends(e, .warp), x = abs(a.x - b.x), y = abs(a.y - b.y); return Double(atan2(min(x, y), max(x, y))) }
        let sides = edges.map { ($0, isUpright($0), off($0)) }.filter { $0.1 ? vertical : horizontal }.sorted { $0.2 < $1.2 }
        for (e, up, _) in sides { straighten(e, vertical: up) }
    }

    /// Remove Warp: the planes stay, their pins go back.
    public mutating func removeWarp() {
        straight = []
        for i in pins.indices { pins[i].to = pins[i].at }
    }

    /// After the layout changed: the straight sides straight again, and no warp where it can't be kept.
    private mutating func settle() {
        tidy()
        hold()
        if !isGood(.warp) { removeWarp() }
    }

    /// Pins of no plane and what was said about sides that are gone.
    private mutating func tidy() {
        let used = Set(planes.flatMap(\.pins)), sides = Set(planes.flatMap(\.edges))
        pins.removeAll { !used.contains($0.id) }
        straight.removeAll { !sides.contains($0.edge) }
    }
}
