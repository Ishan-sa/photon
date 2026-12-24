import CoreGraphics
import Foundation

/// The Ruler tool's line, canvas px, with a second one from the same point when it's a protractor.
public struct RulerMeasure: Equatable, Sendable {
    /// Where the line starts; a protractor's two lines meet here.
    public var start: CGPoint
    public var end: CGPoint
    /// The end of the protractor's second line.
    public var arm: CGPoint?

    public init(_ start: CGPoint, _ end: CGPoint, arm: CGPoint? = nil) { self.start = start; self.end = end; self.arm = arm }

    /// How far it goes across and down (a protractor has none, as in Photoshop).
    public var size: CGSize? { arm == nil ? CGSize(width: end.x - start.x, height: end.y - start.y) : nil }
    public var length: Double { Self.distance(start, end) }
    public var armLength: Double? { arm.map { Self.distance(start, $0) } }

    /// A line: its angle from level, −180…180°, counter-clockwise up (what goes up to the right is
    /// positive). A protractor: the angle between its lines, 0…180°.
    public var angle: Double {
        func deg(_ p: CGPoint) -> Double { p == start ? 0 : atan2(Double(start.y - p.y), Double(p.x - start.x)) * 180 / .pi }
        guard let arm else { let a = deg(end); return a == 0 || a <= -180 ? abs(a) : a }
        let d = abs(deg(end) - deg(arm))
        return d > 180 ? 360 - d : d
    }

    /// The turn, degrees clockwise, that makes the line level, or upright if that's nearer. ±45°.
    public var leveling: Double {
        let r = AutoStraighten.rotation(leveling: start, end, from: 0)
        return r == 0 ? 0 : r
    }

    /// `p` as ⇧ has it: the same distance from `from`, on the nearest multiple of 45°.
    public static func constrained(_ p: CGPoint, from o: CGPoint) -> CGPoint {
        let dx = Double(p.x - o.x), dy = Double(p.y - o.y), step = Int((atan2(dy, dx) / (.pi / 4)).rounded())
        switch ((step % 4) + 4) % 4 {
        case 0: return CGPoint(x: p.x, y: o.y)
        case 2: return CGPoint(x: o.x, y: p.y)
        default:
            let r = max(abs(dx), abs(dy)).rounded()
            return CGPoint(x: o.x + (dx < 0 ? -r : r), y: o.y + (dy < 0 ? -r : r))
        }
    }

    public func moved(by d: CGSize) -> RulerMeasure { mapped { CGPoint(x: $0.x + d.width, y: $0.y + d.height) } }
    public func mapped(_ f: (CGPoint) -> CGPoint) -> RulerMeasure { RulerMeasure(f(start), f(end), arm: arm.map(f)) }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(Double(b.x - a.x), Double(b.y - a.y)) }
}

extension DocumentOps {
    /// Image ▸ Image Rotation ▸ Arbitrary: the picture turned `degrees` clockwise, the canvas grown
    /// to hold all of it.
    public static func arbitraryRotateRemap(_ doc: PhotonDocument, degrees: Double) -> CanvasRemap {
        let turns = degrees / 90
        if turns == turns.rounded(), abs(turns) < 1e6 { return rotateRemap(doc, quarterTurns: Int(turns)) }
        let W = Double(doc.canvas.width), H = Double(doc.canvas.height), a = degrees * .pi / 180
        let c = abs(cos(a)), s = abs(sin(a))
        let w = (W * c + H * s).rounded(), h = (W * s + H * c).rounded()
        return cropRemap(doc, to: CGRect(x: (W - w) / 2, y: (H - h) / 2, width: w, height: h), angle: -degrees)
    }

    /// The Ruler's Straighten Layer: turns the layers together about the centre of what they show
    /// (`renderer` finds a pixel layer's pixels), `degrees` clockwise. The canvas stays; a Background becomes an ordinary layer first, as in Photoshop.
    /// Gives back the layers that turned (none: nothing there can move).
    @discardableResult
    public static func turnLayers(_ ids: [UUID], degrees: Double, renderer: DocumentRenderer? = nil, in doc: inout PhotonDocument) -> [UUID] {
        var d = doc
        if let bg = DocumentLayerOps.background(of: d), ids.contains(bg.id) { DocumentLayerOps.convertBackground(in: &d) }
        let moving = d.movableLayers(for: ids)
        guard !moving.isEmpty, let b = renderer?.visibleBounds(of: moving, in: d) ?? d.bounds(of: moving) else { return [] }
        d.transformLayers(moving, by: CGAffineTransform(translationX: -b.midX, y: -b.midY)
            .concatenating(CGAffineTransform(rotationAngle: degrees * .pi / 180))
            .concatenating(CGAffineTransform(translationX: b.midX, y: b.midY)))
        doc = d
        return moving
    }
}
