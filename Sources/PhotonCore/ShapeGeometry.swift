import CoreGraphics
import Foundation

// Shape layers (owner: shapes agent): live shapes → paths, a shape's path on the canvas and back,
// and how far a stroke reaches past the path.
//
// A shape's `path` lives in content px with its bounds at (0, 0); the layer transform places the
// centre of those bounds on the canvas (as the compositor draws it). Live shapes are generated
// centred on (0, 0) ("raw" coordinates) and then moved so their bounds start at (0, 0); the
// geometric centre (a polygon's centre, not its bounds' centre) is what stays put when a live
// property changes.

/// Ends of open strokes (Photoshop's Caps).
public enum StrokeCap: String, Codable, CaseIterable, Sendable { case butt, round, square }
/// Stroke corners (Photoshop's Corners).
public enum StrokeJoin: String, Codable, CaseIterable, Sendable { case miter, round, bevel }

/// The Line tool's arrowheads. Sizes are percent of the line weight, as in Photoshop.
public struct LineArrows: Codable, Equatable, Hashable, Sendable {
    public var start = false
    public var end = true
    public var width: Double = 500
    public var length: Double = 1000
    /// −50…50 %: how far the back of the head is pulled towards the tip.
    public var concavity: Double = 0
    public init(start: Bool = false, end: Bool = true) { self.start = start; self.end = end }
    public var any: Bool { start || end }
}

public enum ShapeGeometry {
    /// Miter joins stop at 4 × half the width (keeps star points from spiking off).
    public static let miterLimit: CGFloat = 4

    // MARK: Live shapes

    public static func label(_ live: LiveShape) -> String {
        switch live {
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .polygon: "Polygon"
        case .line: "Line"
        case .triangle: "Triangle"
        }
    }

    /// The live shape centred on (0, 0).
    public static func rawPath(_ live: LiveShape, arrows: LineArrows? = nil) -> VectorPath {
        switch live {
        case .rectangle(let w, let h, let radii):
            let r = CGRect(x: -w / 2, y: -h / 2, width: max(w, 0), height: max(h, 0))
            return .rectangle(r, radii: radii.count == 4 ? radii : [0, 0, 0, 0])
        case .ellipse(let w, let h):
            return .ellipse(in: CGRect(x: -w / 2, y: -h / 2, width: max(w, 0), height: max(h, 0)))
        case .polygon(let radius, let sides, let star, let corner):
            let pts = polygonPoints(radius: radius, sides: sides, starRatio: star)
            let outer = star < 1 ? pts.indices.map { $0 % 2 == 0 } : pts.map { _ in true }
            return VectorPath(subpaths: [roundedPolygon(pts, radii: outer.map { $0 ? CGFloat(max(corner, 0)) : 0 })])
        case .line(let length, let weight):
            return linePath(length: length, weight: weight, arrows: arrows)
        case .triangle(let w, let h, let corner):
            let pts = [CGPoint(x: 0, y: -h / 2), CGPoint(x: w / 2, y: h / 2), CGPoint(x: -w / 2, y: h / 2)]
            return VectorPath(subpaths: [roundedPolygon(pts, radii: [CGFloat(max(corner, 0)), CGFloat(max(corner, 0)), CGFloat(max(corner, 0))])])
        }
    }

    /// The live shape in content px (bounds at the origin): what `ShapeContent.path` holds.
    public static func path(for live: LiveShape, arrows: LineArrows? = nil) -> VectorPath {
        let raw = rawPath(live, arrows: arrows)
        let b = raw.bounds
        return raw.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY))
    }

    /// A polygon's (or star's) corners around (0, 0), the first pointing straight up. A star
    /// (ratio < 1) alternates outer and inner corners, the inner ones at `radius × starRatio`.
    public static func polygonPoints(radius: Double, sides: Int, starRatio: Double = 1) -> [CGPoint] {
        let n = max(3, sides)
        let ratio = min(max(starRatio, 0.01), 1)
        let count = ratio < 1 ? 2 * n : n
        return (0..<count).map { i in
            let a = -Double.pi / 2 + Double(i) * 2 * .pi / Double(count)
            let r = ratio < 1 && i % 2 == 1 ? radius * ratio : radius
            return CGPoint(x: r * cos(a), y: r * sin(a))
        }
    }

    /// A closed polygon with each corner rounded by a circular arc of radius `radii[i]` (clamped so
    /// neighbouring arcs never overlap).
    public static func roundedPolygon(_ pts: [CGPoint], radii: [CGFloat]) -> VectorPath.Subpath {
        let n = pts.count
        guard n >= 3 else { return VectorPath.Subpath(nodes: pts.map { PathNode($0) }, closed: true) }
        var nodes: [PathNode] = []
        for i in 0..<n {
            let p = pts[i], a = pts[(i - 1 + n) % n], b = pts[(i + 1) % n]
            let r = i < radii.count ? radii[i] : 0
            let la = hypot(a.x - p.x, a.y - p.y), lb = hypot(b.x - p.x, b.y - p.y)
            guard r > 0, la > 1e-9, lb > 1e-9 else { nodes.append(PathNode(p)); continue }
            let u1 = CGPoint(x: (a.x - p.x) / la, y: (a.y - p.y) / la), u2 = CGPoint(x: (b.x - p.x) / lb, y: (b.y - p.y) / lb)
            let cosA = min(max(u1.x * u2.x + u1.y * u2.y, -1), 1)
            let alpha = acos(cosA)                       // the corner's inside angle
            guard alpha > 1e-4, alpha < .pi - 1e-4 else { nodes.append(PathNode(p)); continue }
            let t = tan(alpha / 2)
            let d = min(r / t, 0.5 * min(la, lb))         // tangent distance from the corner
            let re = d * t                                // the radius that fits
            let L = 4.0 / 3.0 * tan((.pi - alpha) / 4) * re
            let t1 = CGPoint(x: p.x + u1.x * d, y: p.y + u1.y * d), t2 = CGPoint(x: p.x + u2.x * d, y: p.y + u2.y * d)
            nodes.append(PathNode(t1, out: CGPoint(x: t1.x - u1.x * L, y: t1.y - u1.y * L)))
            nodes.append(PathNode(t2, in: CGPoint(x: t2.x - u2.x * L, y: t2.y - u2.y * L)))
        }
        return VectorPath.Subpath(nodes: nodes, closed: true)
    }

    /// A line `length` long and `weight` thick along x, centred on (0, 0), with arrowheads that
    /// end exactly at the line's ends.
    public static func linePath(length: Double, weight: Double, arrows: LineArrows?) -> VectorPath {
        let L = CGFloat(max(length, 0)), w = CGFloat(max(weight, 0.01))
        let hl = L / 2, hw = w / 2
        let a = arrows?.any == true ? arrows! : nil
        let aw = max(CGFloat((a?.width ?? 500) / 100) * w, w) / 2
        let alen = min(CGFloat((a?.length ?? 1000) / 100) * w, a.map { $0.start && $0.end ? L / 2 : L } ?? L)
        let conc = CGFloat(min(max(a?.concavity ?? 0, -50), 50) / 100) * alen
        var pts: [CGPoint] = []
        // top edge, left to right (y down)
        if a?.start == true {
            pts += [CGPoint(x: -hl, y: 0), CGPoint(x: -hl + alen, y: -aw), CGPoint(x: -hl + alen - conc, y: -hw)]
        } else {
            pts.append(CGPoint(x: -hl, y: -hw))
        }
        if a?.end == true {
            pts += [CGPoint(x: hl - alen + conc, y: -hw), CGPoint(x: hl - alen, y: -aw), CGPoint(x: hl, y: 0),
                    CGPoint(x: hl - alen, y: aw), CGPoint(x: hl - alen + conc, y: hw)]
        } else {
            pts += [CGPoint(x: hl, y: -hw), CGPoint(x: hl, y: hw)]
        }
        if a?.start == true {
            pts += [CGPoint(x: -hl + alen - conc, y: hw), CGPoint(x: -hl + alen, y: aw)]
        } else {
            pts.append(CGPoint(x: -hl, y: hw))
        }
        return .polygon(pts)
    }

    /// The live shape's centre in content px (where `path(for:)` puts the raw origin).
    public static func centreInContent(_ live: LiveShape, arrows: LineArrows? = nil) -> CGPoint {
        let b = rawPath(live, arrows: arrows).bounds
        return CGPoint(x: -b.minX, y: -b.minY)
    }

    /// A new shape whose live centre sits at `centre` (canvas px), turned by `rotation` degrees.
    public static func make(_ live: LiveShape, centre: CGPoint, rotation: Double = 0, fill: FillContent?,
                            stroke: ShapeStroke?, arrows: LineArrows? = nil) -> ShapeContent {
        var s = ShapeContent(path: path(for: live, arrows: arrows), live: live, fill: fill, stroke: stroke,
                             transform: LayerTransform(x: Double(centre.x), y: Double(centre.y), rotation: rotation))
        s.arrows = live.isLine ? arrows : nil
        place(&s, contentPoint: centreInContent(live, arrows: s.arrows), at: centre)
        return s
    }

    // MARK: Placement

    /// The size the compositor gives a shape's content box.
    public static func contentSize(_ s: ShapeContent) -> CGSize {
        let b = s.path.bounds
        return CGSize(width: max(b.width, 1), height: max(b.height, 1))
    }

    /// Path px (whatever its origin) → canvas px, as the compositor places the shape.
    public static func toCanvas(_ s: ShapeContent) -> CGAffineTransform {
        let b = s.path.bounds
        return CGAffineTransform(translationX: -b.minX, y: -b.minY).concatenating(s.transform.affine(content: contentSize(s)))
    }

    /// The shape's outline on the canvas. A distorted placement (Skew/Distort/Perspective) maps
    /// each anchor and handle through its homography (close for curves, exact for corners).
    public static func canvasPath(_ s: ShapeContent) -> VectorPath {
        guard s.transform.isDistorted else { return s.path.applying(toCanvas(s)) }
        let b = s.path.bounds, size = contentSize(s)
        return map(s.path) { s.transform.toCanvas(CGPoint(x: $0.x - b.minX, y: $0.y - b.minY), content: size) }
    }

    static func map(_ p: VectorPath, _ f: (CGPoint) -> CGPoint) -> VectorPath {
        var v = p
        for i in v.subpaths.indices {
            for j in v.subpaths[i].nodes.indices {
                var n = v.subpaths[i].nodes[j]
                n.anchor = f(n.anchor); n.inHandle = f(n.inHandle); n.outHandle = f(n.outHandle)
                v.subpaths[i].nodes[j] = n
            }
        }
        return v
    }

    /// Moves the placement so that `p` (path px) lands on `canvas`, keeping rotation and scale.
    public static func place(_ s: inout ShapeContent, contentPoint p: CGPoint, at canvas: CGPoint) {
        let now = p.applying(toCanvas(s))
        s.transform.x += Double(canvas.x - now.x)
        s.transform.y += Double(canvas.y - now.y)
    }

    /// Sets the outline from a canvas-px path. The path is stored in the shape's own space (its
    /// rotation and scale kept), moved so its bounds start at the origin. Stays live when the
    /// outline only moved; returns whether it did.
    @discardableResult
    public static func setCanvasPath(_ p: VectorPath, on s: inout ShapeContent) -> Bool {
        let A = toCanvas(s)
        guard abs(A.a * A.d - A.b * A.c) > 1e-12 else { return false }
        let old = s.path.applying(CGAffineTransform(translationX: -s.path.bounds.minX, y: -s.path.bounds.minY))
        var q = p.applying(A.inverted())
        if s.transform.isDistorted {
            // back through the homography; the distortion stays as it is (approximate if the bounds change)
            let b = s.path.bounds, size = contentSize(s)
            q = map(p) { c in
                let x = s.transform.toContent(c, content: size) ?? c.applying(A.inverted())
                return CGPoint(x: x.x + b.minX, y: x.y + b.minY)
            }
        }
        let nb = q.bounds
        let size = CGSize(width: max(nb.width, 1), height: max(nb.height, 1))
        let centre = CGPoint(x: nb.minX + size.width / 2, y: nb.minY + size.height / 2).applying(A)
        s.path = q.applying(CGAffineTransform(translationX: -nb.minX, y: -nb.minY))
        s.transform.x = Double(centre.x); s.transform.y = Double(centre.y)
        let kept = s.live != nil && same(old, s.path)
        if !kept { s.live = nil; s.arrows = nil }
        return kept
    }

    /// Whether setting `p` would keep the shape live (it only moves the outline).
    public static func keepsLive(_ p: VectorPath, on s: ShapeContent) -> Bool {
        guard s.live != nil else { return true }
        var c = s
        return setCanvasPath(p, on: &c)
    }

    /// Changes a live shape's geometry, keeping its centre where it is on the canvas.
    public static func setLive(_ live: LiveShape, arrows: LineArrows? = nil, on s: inout ShapeContent) {
        let oldCentre: CGPoint
        if let old = s.live {
            oldCentre = centreInContent(old, arrows: s.arrows).applying(CGAffineTransform(translationX: s.path.bounds.minX, y: s.path.bounds.minY))
        } else {
            oldCentre = CGPoint(x: s.path.bounds.midX, y: s.path.bounds.midY)
        }
        let canvas = oldCentre.applying(toCanvas(s))
        s.arrows = live.isLine ? (arrows ?? s.arrows) : nil
        s.live = live
        s.path = path(for: live, arrows: s.arrows)
        place(&s, contentPoint: centreInContent(live, arrows: s.arrows), at: canvas)
    }

    /// Sets the shape's own width and/or height (content px, before the layer's scale), keeping
    /// its centre: a live rectangle or ellipse takes them exactly, a polygon scales evenly, a
    /// line takes width as its length and height as its weight, and a plain path is stretched.
    public static func resize(_ s: inout ShapeContent, width: Double? = nil, height: Double? = nil) {
        let size = contentSize(s)
        let w = max(width ?? Double(size.width), 0.5), h = max(height ?? Double(size.height), 0.5)
        switch s.live {
        case .rectangle(_, _, let r)?: setLive(.rectangle(width: w, height: h, radii: r), on: &s)
        case .ellipse?: setLive(.ellipse(width: w, height: h), on: &s)
        case .polygon(let r, let n, let st, let c)?:
            let k = width != nil ? w / Double(size.width) : h / Double(size.height)
            setLive(.polygon(radius: r * k, sides: n, starRatio: st, cornerRadius: c), on: &s)
        case .line(let l, let wt)?:
            setLive(.line(length: width.map { _ in w } ?? l, weight: height.map { _ in h } ?? wt), on: &s)
        case .triangle(let tw, let th, let c)?: setLive(.triangle(width: width != nil ? w : tw, height: height != nil ? h : th, cornerRadius: c), on: &s)
        case nil:
            let b = s.path.bounds
            let centre = CGPoint(x: b.midX, y: b.midY).applying(toCanvas(s))
            let sx = b.width > 1e-9 ? CGFloat(w) / b.width : 1, sy = b.height > 1e-9 ? CGFloat(h) / b.height : 1
            s.path = s.path.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY).concatenating(CGAffineTransform(scaleX: sx, y: sy)))
            place(&s, contentPoint: CGPoint(x: s.path.bounds.midX, y: s.path.bounds.midY), at: centre)
        }
    }

    static func same(_ a: VectorPath, _ b: VectorPath, tolerance: CGFloat = 1e-3) -> Bool {
        guard a.subpaths.count == b.subpaths.count else { return false }
        for (x, y) in zip(a.subpaths, b.subpaths) {
            guard x.nodes.count == y.nodes.count, x.closed == y.closed, x.operation == y.operation else { return false }
            for (m, n) in zip(x.nodes, y.nodes) {
                for (p, q) in [(m.anchor, n.anchor), (m.inHandle, n.inHandle), (m.outHandle, n.outHandle)]
                where abs(p.x - q.x) > tolerance || abs(p.y - q.y) > tolerance { return false }
            }
        }
        return true
    }

    // MARK: Strokes

    /// How far the stroke reaches outside the path, content px (miters and square caps included).
    public static func strokeOutset(_ st: ShapeStroke?) -> CGFloat {
        guard let st, st.width > 0 else { return 0 }
        let w = CGFloat(st.width)
        let reach: CGFloat = switch st.alignment {
        case .inside: 0
        case .center: w / 2
        case .outside: w
        }
        let corner: CGFloat = (st.join ?? .miter) == .miter ? miterLimit : 1
        let cap: CGFloat = (st.cap ?? .butt) == .square ? 1.415 : 1
        return reach * max(corner, cap)
    }

    /// The shape's visible extent in content px (bounds at the origin), its stroke included.
    public static func visualBounds(_ s: ShapeContent) -> CGRect {
        let size = contentSize(s)
        let st = s.stroke.flatMap { $0.width > 0 ? $0 : nil }
        let reach: CGFloat = switch st?.alignment {
        case .center?: CGFloat(st!.width) / 2
        case .outside?: CGFloat(st!.width)
        default: 0
        }
        return CGRect(origin: .zero, size: size).insetBy(dx: -reach, dy: -reach)
    }

    /// Photoshop's dash presets, in multiples of the stroke width.
    public static let solid: [Double] = []
    public static let dashed: [Double] = [4, 2]
    public static let dotted: [Double] = [0, 2]
}

extension LiveShape {
    public var isLine: Bool { if case .line = self { return true }; return false }

    /// Width and height of the live geometry (content px, before the layer's scale).
    public var size: CGSize {
        switch self {
        case .rectangle(let w, let h, _), .ellipse(let w, let h): CGSize(width: w, height: h)
        case .polygon(let r, _, _, _): CGSize(width: 2 * r, height: 2 * r)
        case .line(let l, let w): CGSize(width: l, height: w)
        case .triangle(let w, let h, _): CGSize(width: w, height: h)
        }
    }
}

extension DocumentRenderer {
    /// Raster px per content px for vector content (shapes): √2 steps like `bucket`, but allowed
    /// above 1 so a shape scaled up by its placement stays sharp. Capped so the raster stays
    /// under ~64 MP.
    static func vectorBucket(_ r: CGFloat, area: CGFloat) -> CGFloat {
        guard r.isFinite, r > 0 else { return 1 }
        let k = (log2(r) * 2).rounded(.up) / 2
        var b = min(max(pow(2, k), 1.0 / 256), 16)
        let cap: CGFloat = 64_000_000
        while b > 1, area * b * b > cap { b /= CGFloat(2).squareRoot() }
        return b
    }
}
