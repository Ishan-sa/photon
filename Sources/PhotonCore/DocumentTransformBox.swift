import CoreGraphics
import Foundation

/// The Free Transform / Crop box: a centre, a signed size (negative = flipped) and a rotation
/// (degrees, clockwise on screen), in canvas px. Its local space is the unit square centred on
/// 0 (−0.5…0.5), so the 8 handles sit at ±0.5 / 0.
public struct TransformBox: Equatable, Sendable {
    public var center: CGPoint
    public var width: Double
    public var height: Double
    public var rotation: Double

    public init(center: CGPoint, width: Double, height: Double, rotation: Double = 0) {
        self.center = center; self.width = width; self.height = height; self.rotation = rotation
    }

    /// Axis-aligned box around `rect`.
    public init(rect: CGRect) {
        self.init(center: CGPoint(x: rect.midX, y: rect.midY), width: Double(rect.width), height: Double(rect.height))
    }

    /// The box hugging one placed layer (turned and flipped with it).
    public init(layer t: LayerTransform, content: CGSize) {
        self.init(center: CGPoint(x: t.x, y: t.y), width: Double(content.width) * t.scaleX,
                  height: Double(content.height) * t.scaleY, rotation: t.rotation)
    }

    /// The box hugging `part` (content px) of a placed layer.
    public init(layer t: LayerTransform, content: CGSize, part r: CGRect) {
        let full = TransformBox(layer: t, content: content), w = max(content.width, 1e-6), h = max(content.height, 1e-6)
        self.init(center: full.point(CGPoint(x: r.midX / w - 0.5, y: r.midY / h - 0.5)), width: full.width * Double(r.width / w),
                  height: full.height * Double(r.height / h), rotation: full.rotation)
    }

    public enum Handle: CaseIterable, Sendable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
        public var local: CGPoint {
            switch self {
            case .topLeft: CGPoint(x: -0.5, y: -0.5)
            case .top: CGPoint(x: 0, y: -0.5)
            case .topRight: CGPoint(x: 0.5, y: -0.5)
            case .right: CGPoint(x: 0.5, y: 0)
            case .bottomRight: CGPoint(x: 0.5, y: 0.5)
            case .bottom: CGPoint(x: 0, y: 0.5)
            case .bottomLeft: CGPoint(x: -0.5, y: 0.5)
            case .left: CGPoint(x: -0.5, y: 0)
            }
        }
        public var isCorner: Bool { local.x != 0 && local.y != 0 }
    }

    /// Local unit square → canvas px.
    public var affine: CGAffineTransform {
        CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: rotation * .pi / 180)
            .scaledBy(x: Self.nonZero(width), y: Self.nonZero(height))
    }

    static func nonZero(_ v: Double) -> Double { abs(v) < 1e-6 ? (v < 0 ? -1e-6 : 1e-6) : v }

    public func point(_ local: CGPoint) -> CGPoint { local.applying(affine) }
    public func local(_ canvasPoint: CGPoint) -> CGPoint { canvasPoint.applying(affine.inverted()) }

    /// Top-left, top-right, bottom-right, bottom-left (of the box as drawn, flips included).
    public var corners: [CGPoint] { [Handle.topLeft, .topRight, .bottomRight, .bottomLeft].map { point($0.local) } }
    public func position(of h: Handle) -> CGPoint { point(h.local) }

    /// The rect and angle this box stands for when unflipped (Crop's `rect` + `angle`).
    public var uprightRect: CGRect {
        CGRect(x: center.x - abs(width) / 2, y: center.y - abs(height) / 2, width: abs(width), height: abs(height))
    }

    /// The canvas map that takes `start` to this box: apply it to layers transformed with the box.
    public func map(from start: TransformBox) -> CGAffineTransform {
        start.affine.inverted().concatenating(affine)
    }

    /// True if `p` (canvas px) is inside the box.
    public func contains(_ p: CGPoint) -> Bool {
        let l = local(p)
        return abs(l.x) <= 0.5 && abs(l.y) <= 0.5
    }

    /// The handle within `radius` canvas px of `p`, nearest first.
    public func handle(at p: CGPoint, radius: Double) -> Handle? {
        Handle.allCases
            .map { ($0, hypot(Double(position(of: $0).x - p.x), Double(position(of: $0).y - p.y))) }
            .filter { $0.1 <= radius }
            .min { $0.1 < $1.1 }?.0
    }

    // MARK: Gestures (each computed from the box as it was when the drag began)

    public func moved(by d: CGPoint) -> TransformBox {
        var b = self
        b.center = CGPoint(x: center.x + d.x, y: center.y + d.y)
        return b
    }

    /// Dragging `handle` to `p`. `proportional` keeps the aspect (Photoshop's default; ⇧ frees
    /// it); `fromCenter` (⌥) scales about the centre instead of the opposite handle.
    public func resized(_ handle: Handle, to p: CGPoint, proportional: Bool, fromCenter: Bool) -> TransformBox {
        resized(handle, to: p, proportional: proportional, about: fromCenter ? .zero : nil)
    }

    /// As above, scaling about `anchor` (box-local; nil = the opposite handle), e.g. the reference point.
    public func resized(_ handle: Handle, to p: CGPoint, proportional: Bool, about anchor: CGPoint?) -> TransformBox {
        let h = handle.local
        let a = anchor ?? CGPoint(x: -h.x, y: -h.y)
        let q = local(p)
        var fx = h.x != 0 && abs(h.x - a.x) > 1e-9 ? Double((q.x - a.x) / (h.x - a.x)) : 1
        var fy = h.y != 0 && abs(h.y - a.y) > 1e-9 ? Double((q.y - a.y) / (h.y - a.y)) : 1
        if proportional {
            let f: Double
            if handle.isCorner {
                // follow the axis the pointer has moved further along (in px)
                f = abs(fx * width) - abs(width) > abs(fy * height) - abs(height) ? fx : fy
            } else {
                f = h.x != 0 ? fx : fy
            }
            fx = f; fy = f
        }
        var b = self
        b.width = width * fx
        b.height = height * fy
        b.center = point(CGPoint(x: a.x * (1 - fx), y: a.y * (1 - fy)))
        return b
    }

    /// Rotating about `pivot` as the pointer goes from `from` to `to`; `snap` rounds the box's
    /// angle to 15° steps (⇧).
    public func rotated(from: CGPoint, to: CGPoint, pivot: CGPoint? = nil, snap: Bool) -> TransformBox {
        let c = pivot ?? center
        let a0 = atan2(Double(from.y - c.y), Double(from.x - c.x)), a1 = atan2(Double(to.y - c.y), Double(to.x - c.x))
        var target = rotation + (a1 - a0) * 180 / .pi
        if snap { target = (target / 15).rounded() * 15 }
        target = target.truncatingRemainder(dividingBy: 360)
        if target > 180 { target -= 360 }
        if target <= -180 { target += 360 }
        let delta = (target - rotation) * .pi / 180
        var b = self
        b.rotation = target
        let r = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: delta).translatedBy(x: -c.x, y: -c.y)
        b.center = center.applying(r)
        return b
    }
}

// MARK: - Skew, Distort and Perspective (on the box's local quad)

/// Free Transform's corner gestures on a quad held in a box's local space (the unit square
/// −0.5…0.5 when undistorted; corners top-left, top-right, bottom-right, bottom-left). Deltas are
/// local too. Each returns nil when the result would fold over itself.
public enum QuadGesture {
    /// The unit square's corners.
    public static let square = [CGPoint(x: -0.5, y: -0.5), CGPoint(x: 0.5, y: -0.5), CGPoint(x: 0.5, y: 0.5), CGPoint(x: -0.5, y: 0.5)]

    /// Corner index of a corner handle; the two corners of a side handle.
    public static func corners(of h: TransformBox.Handle) -> [Int] {
        switch h {
        case .topLeft: [0]
        case .topRight: [1]
        case .bottomRight: [2]
        case .bottomLeft: [3]
        case .top: [0, 1]
        case .right: [1, 2]
        case .bottom: [2, 3]
        case .left: [3, 0]
        }
    }

    /// Where each handle sits on a quad (corners, then side midpoints).
    public static func position(of h: TransformBox.Handle, in q: [CGPoint]) -> CGPoint {
        let c = corners(of: h)
        if c.count == 1 { return q[c[0]] }
        return CGPoint(x: (q[c[0]].x + q[c[1]].x) / 2, y: (q[c[0]].y + q[c[1]].y) / 2)
    }

    /// The handle of quad `q` within `radius` of `p`, nearest first.
    public static func handle(at p: CGPoint, in q: [CGPoint], radius: Double) -> TransformBox.Handle? {
        TransformBox.Handle.allCases
            .map { h in (h, Double(hypot(position(of: h, in: q).x - p.x, position(of: h, in: q).y - p.y))) }
            .filter { $0.1 <= radius }
            .min { $0.1 < $1.1 }?.0
    }

    /// ⌘-drag: the corner (or a side's two corners) moves freely.
    public static func distort(_ q: [CGPoint], corners idx: [Int], by d: CGPoint) -> [CGPoint]? {
        var r = q
        for i in idx { r[i] = CGPoint(x: q[i].x + d.x, y: q[i].y + d.y) }
        return Quad.isConvex(r) ? r : nil
    }

    /// ⇧⌘-drag a side: it slides along its own direction (the opposite side stays).
    public static func skew(_ q: [CGPoint], side h: TransformBox.Handle, by d: CGPoint) -> [CGPoint]? {
        let c = corners(of: h)
        guard c.count == 2 else { return distort(q, corners: c, by: d) }
        let a = q[c[0]], b = q[c[1]]
        let len = hypot(b.x - a.x, b.y - a.y)
        guard len > 1e-12 else { return nil }
        let u = CGPoint(x: (b.x - a.x) / len, y: (b.y - a.y) / len)
        let k = d.x * u.x + d.y * u.y
        return distort(q, corners: c, by: CGPoint(x: u.x * k, y: u.y * k))
    }

    /// ⌥⇧⌘-drag a corner: it moves along the side the drag mostly follows and the corner at that
    /// side's other end moves the opposite way, so the box tapers symmetrically. `aspect` is the
    /// box's width / height in px, to compare the two directions fairly.
    public static func perspective(_ q: [CGPoint], corner i: Int, by d: CGPoint, aspect: Double) -> [CGPoint]? {
        var r = q
        if abs(Double(d.x) * aspect) >= abs(Double(d.y)) {
            let j = [1, 0, 3, 2][i]                   // the corner across the top or bottom side
            r[i].x += d.x; r[j].x -= d.x
        } else {
            let j = [3, 2, 1, 0][i]                   // across the left or right side
            r[i].y += d.y; r[j].y -= d.y
        }
        return Quad.isConvex(r) ? r : nil
    }

    /// The unit square skewed by `horizontal` and `vertical` degrees (the options bar's H and V
    /// fields): positive H slides the top edge right, positive V slides the right edge down.
    /// `aspect` = width / height in px.
    public static func skewed(horizontal: Double, vertical: Double, aspect: Double) -> [CGPoint] {
        let th = tan(horizontal * .pi / 180), tv = tan(vertical * .pi / 180)
        let k = max(abs(aspect), 1e-9)
        return square.map { p in
            let x = Double(p.x) - th * Double(p.y) / k
            return CGPoint(x: x, y: Double(p.y) + tv * x * k)
        }
    }

    /// The H and V skew (degrees) of a quad made by `skewed` (an estimate for any other quad).
    public static func skewAngles(_ q: [CGPoint], aspect: Double) -> (horizontal: Double, vertical: Double) {
        let k = max(abs(aspect), 1e-9)
        // the left edge's sideways lean per unit of height (exact for `skewed`, whatever V is)
        let h = atan(Double(q[0].x - q[3].x) * k) * 180 / .pi
        let v = atan2(Double(q[1].y - q[0].y) / k, Double(q[1].x - q[0].x)) * 180 / .pi
        func clean(_ a: Double) -> Double { abs(a) < 1e-9 ? 0 : a }
        return (clean(h), clean(v))
    }

    /// True when `q` is (still) the unit square.
    public static func isSquare(_ q: [CGPoint], tolerance: Double = 1e-9) -> Bool {
        zip(q, square).allSatisfy { abs(Double($0.x - $1.x)) < tolerance && abs(Double($0.y - $1.y)) < tolerance }
    }
}

/// ⇧ on a move: the nearest of horizontal, vertical and 45°.
public func constrainTo45(_ d: CGPoint) -> CGPoint {
    let len = hypot(d.x, d.y)
    guard len > 0 else { return d }
    let step = Double.pi / 4
    let a = (atan2(Double(d.y), Double(d.x)) / step).rounded() * step
    let proj = Double(d.x) * cos(a) + Double(d.y) * sin(a)
    let x = proj * cos(a), y = proj * sin(a)
    return CGPoint(x: abs(x) < 1e-9 ? 0 : x, y: abs(y) < 1e-9 ? 0 : y)
}
