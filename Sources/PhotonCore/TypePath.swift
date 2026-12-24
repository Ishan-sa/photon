import CoreGraphics
import Foundation

// Type on a path and type inside a shape: the text layer keeps its own copy of the path
// (`TextContent.path`), so it doesn't change when the path it was made from does. TypeLayoutPath.swift
// sets the letters along it.

/// The path a text layer runs along, or the shape it fills.
public struct TextPath: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Along the outline (the letters stand on it).
        case onPath
        /// Area type: lines wrap inside the closed shape.
        case inside
    }
    /// Content px; its bounds start at (0,0). An `inside` shape is stretched to the text's box
    /// (`boxWidth` × `boxHeight`), so dragging the box's handles reshapes it.
    public var path: VectorPath
    public var kind: Kind = .onPath
    /// The start and end marks: segment number + how far along that segment's curve (0…1). On a
    /// closed path `end` may pass the last segment (start + segment count = all the way round).
    public var start: Double = 0
    public var end: Double = 0
    /// On the other side of the path, running the other way.
    public var flipped = false

    public init(path: VectorPath, kind: Kind, start: Double = 0, end: Double = 0, flipped: Bool = false) {
        self.path = path; self.kind = kind; self.start = start; self.end = end; self.flipped = flipped
    }

    enum CodingKeys: String, CodingKey { case path, kind, start, end, flipped }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(VectorPath.self, forKey: .path)
        kind = ((try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? nil) ?? .onPath
        start = (((try? c.decodeIfPresent(Double.self, forKey: .start)) ?? nil) ?? 0).within(1e6)
        end = (((try? c.decodeIfPresent(Double.self, forKey: .end)) ?? nil) ?? 0).within(1e6)
        flipped = ((try? c.decodeIfPresent(Bool.self, forKey: .flipped)) ?? nil) ?? false
    }

    /// Something letters can run along: a component with two anchors or more.
    public static func usable(_ p: VectorPath) -> Bool { p.subpaths.contains { $0.nodes.count > 1 } }

    /// The component the text runs along (the first one with two anchors).
    public var line: VectorPath.Subpath? { path.subpaths.first { $0.nodes.count > 1 } }
}

/// Where things are along a subpath: positions as arc length (px) and as segment parameters.
public struct PathRuler: Sendable {
    /// Samples: distance from the start, point, parameter (segment + t).
    private var s: [CGFloat] = [], p: [CGPoint] = [], u: [Double] = []
    public let closed: Bool
    public let segments: Int
    public var length: CGFloat { s.last ?? 0 }

    public init(_ sub: VectorPath.Subpath) {
        closed = sub.closed
        segments = PathEditing.segmentCount(sub)
        guard let first = sub.nodes.first else { return }
        s = [0]; p = [first.anchor]; u = [0]
        for i in 0..<segments {
            let b = PathEditing.segment(sub, i)
            let n = b.isStraight ? 1 : max(16, min(400, Int(b.length() / 2)))
            for j in 1...n {
                let t = CGFloat(j) / CGFloat(n), q = b.isStraight ? (j == n ? b.p3 : b.point(at: t)) : b.point(at: t)
                s.append(s[s.count - 1] + q.distance(to: p[p.count - 1])); p.append(q); u.append(Double(i) + Double(t))
            }
        }
    }

    private static func below<T: Comparable>(_ a: [T], _ v: T) -> Int {
        var lo = 0, hi = max(0, a.count - 2)
        while lo < hi { let m = (lo + hi + 1) / 2; if a[m] <= v { lo = m } else { hi = m - 1 } }
        return lo
    }

    /// Arc length at a parameter (past the last segment it goes round again).
    public func distance(at param: Double) -> CGFloat {
        guard s.count > 1, segments > 0 else { return 0 }
        let n = Double(segments)
        if closed, param >= n || param < 0 {
            let turns = (param / n).rounded(.down)
            return CGFloat(turns) * length + distance(at: param - turns * n)
        }
        let v = min(max(param, 0), n), i = Self.below(u, v), d = u[i + 1] - u[i]
        return s[i] + (s[i + 1] - s[i]) * CGFloat(d > 0 ? min(1, (v - u[i]) / d) : 0)
    }

    public func param(at distance: CGFloat) -> Double {
        guard s.count > 1, length > 0 else { return 0 }
        if closed, distance >= length || distance < 0 {
            let turns = (distance / length).rounded(.down)
            return Double(turns) * Double(segments) + param(at: distance - turns * length)
        }
        let v = min(max(distance, 0), length), i = Self.below(s, v), d = s[i + 1] - s[i]
        return u[i] + (u[i + 1] - u[i]) * Double(d > 0 ? min(1, (v - s[i]) / d) : 0)
    }

    /// The point at an arc length and the path's direction there (radians, y down). An open path
    /// goes on straight past its ends.
    public func point(at distance: CGFloat) -> (point: CGPoint, angle: CGFloat) {
        guard s.count > 1, length > 0 else { return (p.first ?? .zero, 0) }
        var v = distance
        if closed { v -= (v / length).rounded(.down) * length }
        let i = Self.below(s, min(max(v, 0), length))
        let a = p[i], b = p[i + 1], d = s[i + 1] - s[i]
        let dir = b - a
        let f = d > 0 ? (v - s[i]) / d : 0
        return (CGPoint(x: a.x + dir.x * f, y: a.y + dir.y * f), atan2(dir.y, dir.x))
    }

    /// The nearest place on the path: arc length and how far away it is.
    public func nearest(to q: CGPoint) -> (distance: CGFloat, away: CGFloat) {
        var best: (CGFloat, CGFloat) = (0, .infinity)
        for i in 0..<max(0, s.count - 1) {
            let a = p[i], d = p[i + 1] - a, l2 = d.dot(d)
            let f = l2 > 0 ? min(max((q - a).dot(d) / l2, 0), 1) : 0
            let away = q.distance(to: a + d * f)
            if away < best.1 { best = (s[i] + (s[i + 1] - s[i]) * f, away) }
        }
        return best
    }
}

/// The room inside a shape, line by line (even-odd over all its components, so a component
/// inside another is a hole).
struct ShapeRoom {
    private var edges: [(CGPoint, CGPoint)] = []
    let bounds: CGRect

    init(_ path: VectorPath) {
        bounds = path.bounds
        let gap = max(1, max(bounds.width, bounds.height) / 400)
        for s in path.subpaths where s.nodes.count > 2 {
            let pts = PathEditing.flattened(s, spacing: gap)
            for i in pts.indices { edges.append((pts[i], pts[(i + 1) % pts.count])) }
        }
    }

    /// Inside spans of a straight cut: y = `v` (or x = `v` when `vertical`).
    private func cut(_ v: CGFloat, vertical: Bool) -> [ClosedRange<CGFloat>] {
        var xs: [CGFloat] = []
        for (a, b) in edges {
            let (a0, a1, b0, b1) = vertical ? (a.x, a.y, b.x, b.y) : (a.y, a.x, b.y, b.x)
            guard (a0 <= v) != (b0 <= v) else { continue }
            xs.append(a1 + (b1 - a1) * (v - a0) / (b0 - a0))
        }
        xs.sort()
        return stride(from: 0, to: xs.count - 1, by: 2).map { xs[$0]...xs[$0 + 1] }
    }

    /// The spans that are inside all the way from `lo` to `hi` (a line from its ascent to its descent).
    func spans(_ lo: CGFloat, _ hi: CGFloat, vertical: Bool = false) -> [ClosedRange<CGFloat>] {
        // just inside the ends, so a line may touch the shape's own flat top or bottom
        let a = lo + 0.01, b = max(a, hi - 0.01), n = max(2, Int((b - a) / 3))
        var out = cut(a, vertical: vertical)
        for i in 1...n where !out.isEmpty {
            let next = cut(a + (b - a) * CGFloat(i) / CGFloat(n), vertical: vertical)
            var both: [ClosedRange<CGFloat>] = []
            for x in out { for y in next { let l = max(x.lowerBound, y.lowerBound), h = min(x.upperBound, y.upperBound); if h > l { both.append(l...h) } } }
            out = both
        }
        return out
    }
}

// MARK: - A text layer's path on the canvas

extension TextContent {
    public var isOnPath: Bool { path?.kind == .onPath && path?.line != nil }
    public var isInShape: Bool { path?.kind == .inside && isParagraph }

    /// The path in content px as the text uses it (a shape stretched to the text's box).
    public var contentPath: VectorPath? {
        guard let tp = path else { return nil }
        guard tp.kind == .inside, let w = boxWidth, let h = boxHeight else { return tp.path }
        let b = tp.path.bounds
        guard b.width > 0, b.height > 0 else { return tp.path }
        return tp.path.applying(CGAffineTransform(scaleX: CGFloat(w) / b.width, y: CGFloat(h) / b.height))
    }

    /// The size of the content box a path gives (never nothing: a straight line is 1 px tall).
    static func pathBox(_ p: VectorPath) -> CGSize {
        let b = p.bounds
        return CGSize(width: max(b.width, 1), height: max(b.height, 1))
    }

    /// The path on the canvas (canvas px).
    public var canvasPath: VectorPath? {
        guard let tp = path, let p = contentPath else { return nil }
        let size = tp.kind == .inside ? CGSize(width: boxWidth ?? 1, height: boxHeight ?? 1) : Self.pathBox(tp.path)
        return p.applying(transform.affine(content: size))
    }

    /// Gives the text a path (canvas px): the text's scale and turn stay, and the path goes where
    /// it is on the canvas. The marks stay on their segments while the anchors are only moved;
    /// after anchors were added or removed they go to the nearest place on the new path.
    public mutating func setCanvasPath(_ canvas: VectorPath, kind: TextPath.Kind? = nil) {
        guard TextPath.usable(canvas) else { path = nil; return }
        let old = path, oldLine = old?.line, oldCanvas = canvasPath
        var t = transform
        t.x = 0; t.y = 0; t.distortion = nil
        let back = t.affine(content: .zero).inverted()
        let local = canvas.applying(back)
        let b = local.bounds
        let norm = local.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY))
        let size = Self.pathBox(norm)
        let k = kind ?? old?.kind ?? .onPath
        var tp = TextPath(path: norm, kind: k, flipped: old?.flipped ?? false)
        if let line = tp.line {
            let n = Double(PathEditing.segmentCount(line))
            if let o = old, let ol = oldLine, old?.kind == .onPath {
                let on = Double(PathEditing.segmentCount(ol))
                if on == n, ol.closed == line.closed {
                    tp.start = o.start; tp.end = o.end
                } else if let oc = oldCanvas?.subpaths.first(where: { $0.nodes.count > 1 }), let nc = canvas.subpaths.first(where: { $0.nodes.count > 1 }) {
                    let from = PathRuler(oc), to = PathRuler(nc)
                    let whole = ol.closed ? o.end - o.start >= on - 1e-6 : o.start <= 1e-6 && o.end >= on - 1e-6
                    tp.start = to.param(at: to.nearest(to: from.point(at: from.distance(at: o.start)).point).distance)
                    tp.end = to.param(at: to.nearest(to: from.point(at: from.distance(at: o.end)).point).distance)
                    if whole { if !line.closed { tp.start = 0; tp.end = n } else { tp.end = tp.start + n } }
                    else if line.closed, tp.end <= tp.start { tp.end += n }
                    else if tp.end < tp.start { swap(&tp.start, &tp.end) }
                }
            } else {
                tp.start = 0; tp.end = n
            }
        }
        path = tp
        if k == .inside { boxWidth = Double(size.width); boxHeight = Double(size.height) } else { boxWidth = nil; boxHeight = nil }
        transform.distortion = nil
        transform = Self.placing(transform, contentPoint: .zero, size: size, at: b.origin.applying(t.affine(content: .zero)))
    }

    /// Puts the start mark at `param` (a click on the path): the text runs from there to the
    /// path's end, or all the way round a closed one.
    public mutating func startPath(at param: Double) {
        guard var tp = path, let line = tp.line else { return }
        let n = Double(PathEditing.segmentCount(line))
        if line.closed {
            tp.start = param - (param / n).rounded(.down) * n
            tp.end = tp.start + n
        } else {
            tp.start = min(max(param, 0), n); tp.end = n
        }
        path = tp
    }

    /// Path Selection's marks. `param` is where the pointer is on the path; the other mark stays.
    /// An open path's marks don't pass each other; a closed path's go round.
    public mutating func movePathMark(start moveStart: Bool, to param: Double) {
        guard var tp = path, let line = tp.line else { return }
        let n = Double(PathEditing.segmentCount(line)), least = 1e-3
        if line.closed {
            let v = param - (param / n).rounded(.down) * n
            var a = moveStart ? v : tp.start, b = moveStart ? tp.end : v
            a -= (a / n).rounded(.down) * n
            while b <= a + least { b += n }
            while b > a + n { b -= n }
            tp.start = a; tp.end = b
        } else {
            let v = min(max(param, 0), n)
            if moveStart { tp.start = min(v, tp.end - least) } else { tp.end = max(v, tp.start + least) }
        }
        path = tp
    }

    /// Dragging the text itself along the path by `distance` content px (along the path's own
    /// direction): the stretch between the marks goes with it. On an open path the text moves
    /// away from the path's end it is set against, and that mark alone moves; a stretch between
    /// two marks of one's own keeps its length and stops at the ends.
    public mutating func slidePath(by distance: CGFloat) {
        guard var tp = path, let line = tp.line else { return }
        let r = PathRuler(line), L = r.length
        var a = r.distance(at: tp.start), b = r.distance(at: tp.end), d = distance
        if line.closed {
            a += d; b += d
            let whole = tp.end - tp.start >= Double(r.segments) - 1e-6
            let turns = (a / L).rounded(.down) * L
            tp.start = r.param(at: a - turns)
            tp.end = whole ? tp.start + Double(r.segments) : r.param(at: b - turns)
        } else {
            let atStart = a < 0.01, atEnd = b > L - 0.01, least = min(1, L)
            var f = paragraphStyle(0).alignment.lineFraction
            if tp.flipped { f = 1 - f }
            if atEnd, f == 0 { a = min(max(a + d, 0), L - least) }
            else if atStart, f == 1 { b = max(min(b + d, L), least) }
            else if atStart, atEnd { if d > 0 { a = min(2 * d, L - least) } else { b = max(L + 2 * d, least) } }
            else { d = min(max(d, -a), L - b); a += d; b += d }
            tp.start = r.param(at: a); tp.end = r.param(at: b)
        }
        path = tp
    }

    /// The text without its path, as ordinary type in the same place: point text, or the box the
    /// shape filled.
    public func withoutPath(ppi: Double) -> TextContent {
        guard path != nil else { return self }
        let old = TypeLayout(self, ppi: ppi)
        var t = self
        t.path = nil
        if isInShape { return t }
        let new = TypeLayout(t, ppi: ppi)
        t.transform = Self.moving(transform, contentPoint: old.anchor, size: old.size, to: new.anchor, size: new.size)
        return t
    }
}
