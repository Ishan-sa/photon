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
        let h = handle.local
        let a = fromCenter ? CGPoint.zero : CGPoint(x: -h.x, y: -h.y)
        let q = local(p)
        var fx = h.x != 0 ? Double((q.x - a.x) / (h.x - a.x)) : 1
        var fy = h.y != 0 ? Double((q.y - a.y) / (h.y - a.y)) : 1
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
