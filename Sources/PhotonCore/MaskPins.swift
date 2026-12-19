import CoreGraphics
import Foundation

/// Lightroom's mask pins: a small dot on the photo for each mask, at its brush stroke, gradient or
/// radial. Show Pins (the Develop toolbar's popup) picks when they show: Auto (while the pointer
/// is over the photo), Always, Selected (only the selected mask's) or Never. Clicking a pin selects
/// its mask; dragging the selected mask's pin moves the mask.
public enum PinVisibility: String, CaseIterable, Codable, Sendable {
    case auto, always, selected, never

    public var label: String {
        switch self {
        case .auto: "Auto"
        case .always: "Always"
        case .selected: "Selected"
        case .never: "Never"
        }
    }

    /// Whether a pin shows: `isSelected` is its mask's, `pointerOverPhoto` for Auto.
    public func shows(isSelected: Bool, pointerOverPhoto: Bool) -> Bool {
        switch self {
        case .always: true
        case .auto: pointerOverPhoto
        case .selected: isSelected
        case .never: false
        }
    }
}

public enum MaskPins {
    /// Where a mask's pin sits (normalised, top-left origin): its first brush stroke's start, the
    /// middle of its first gradient, its first radial's centre, or its object box's centre. nil
    /// for masks with nothing to place a pin on (Subject, Sky, ranges… whole-photo masks).
    public static func pin(for mask: Mask) -> CGPoint? {
        for item in mask.items {
            switch item.shape {
            case .stroke(let s):
                if let p = s.points.first { return CGPoint(x: p.x, y: p.y) }
            case .linear(let x1, let y1, let x2, let y2): return CGPoint(x: (x1 + x2) / 2, y: (y1 + y2) / 2)
            case .radial(let cx, let cy, _, _, _): return CGPoint(x: cx, y: cy)
            case .object(let x, let y, let w, let h): return CGPoint(x: x + w / 2, y: y + h / 2)
            default: continue
            }
        }
        return nil
    }

    /// The mask moved by (dx, dy) (normalised): its strokes, gradients, radials and object boxes.
    public static func moved(_ mask: Mask, dx: Double, dy: Double) -> Mask {
        var m = mask
        m.items = mask.items.map { item in
            var it = item
            switch item.shape {
            case .stroke(var s):
                s.points = s.points.map { var p = $0; p.x += dx; p.y += dy; return p }
                it.shape = .stroke(s)
            case .linear(let x1, let y1, let x2, let y2): it.shape = .linear(x1: x1 + dx, y1: y1 + dy, x2: x2 + dx, y2: y2 + dy)
            case .radial(let cx, let cy, let rx, let ry, let f): it.shape = .radial(cx: cx + dx, cy: cy + dy, rx: rx, ry: ry, feather: f)
            case .object(let x, let y, let w, let h): it.shape = .object(x: x + dx, y: y + dy, w: w, h: h)
            default: break
            }
            return it
        }
        return m
    }

    /// The pin nearest `point` within `radius` (same units as the points), if any.
    public static func hit<ID>(_ point: CGPoint, pins: [(id: ID, at: CGPoint)], radius: CGFloat) -> ID? {
        pins.map { ($0.id, hypot($0.at.x - point.x, $0.at.y - point.y)) }
            .filter { $0.1 <= radius }
            .min { $0.1 < $1.1 }?.0
    }
}
