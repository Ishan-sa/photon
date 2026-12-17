import PhotonCore
import SwiftUI

/// Photoshop's transform/crop box drawn over the canvas, in view points: the outline, 8 square
/// handles, an optional centre reference point, the rule of thirds and the dimmed outside (Crop).
struct BoxOverlayView: View {
    /// Corners in view points (top-left, top-right, bottom-right, bottom-left).
    var corners: [CGPoint]
    var handles: [CGPoint] = []
    var reference: CGPoint?
    var dimOutside = false
    var thirds = false
    var tint = Color(red: 0.17, green: 0.55, blue: 0.95)
    /// Extra outlines (e.g. each selected layer inside a multi-layer box).
    var outlines: [[CGPoint]] = []
    /// A label near the box (W × H while cropping, angle while rotating).
    var label: String?

    var body: some View {
        Canvas { ctx, size in
            guard corners.count == 4 else { return }
            var quad = Path()
            quad.addLines(corners)
            quad.closeSubpath()
            if dimOutside {
                var shade = Path(CGRect(origin: .zero, size: size).insetBy(dx: -4000, dy: -4000))
                shade.addPath(quad)
                ctx.fill(shade, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
            }
            if thirds {
                var g = Path()
                for f in [1.0 / 3, 2.0 / 3] {
                    g.move(to: lerp(corners[0], corners[1], f)); g.addLine(to: lerp(corners[3], corners[2], f))
                    g.move(to: lerp(corners[0], corners[3], f)); g.addLine(to: lerp(corners[1], corners[2], f))
                }
                ctx.stroke(g, with: .color(.white.opacity(0.45)), lineWidth: 0.5)
            }
            for o in outlines where o.count == 4 {
                var p = Path(); p.addLines(o); p.closeSubpath()
                ctx.stroke(p, with: .color(tint.opacity(0.5)), lineWidth: 0.5)
            }
            // a dark hairline under the coloured one keeps the box readable on any photo
            ctx.stroke(quad, with: .color(.black.opacity(0.35)), lineWidth: 2)
            ctx.stroke(quad, with: .color(dimOutside ? .white : tint), lineWidth: 1)
            for h in handles {
                let r = CGRect(x: h.x - 3.5, y: h.y - 3.5, width: 7, height: 7)
                ctx.fill(Path(r), with: .color(.white))
                ctx.stroke(Path(r), with: .color(dimOutside ? .black.opacity(0.6) : tint), lineWidth: 1)
            }
            if let c = reference {
                let r = CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)
                ctx.stroke(Path(ellipseIn: r), with: .color(.white), lineWidth: 2)
                ctx.stroke(Path(ellipseIn: r), with: .color(tint), lineWidth: 1)
                var cross = Path()
                cross.move(to: CGPoint(x: c.x - 7, y: c.y)); cross.addLine(to: CGPoint(x: c.x + 7, y: c.y))
                cross.move(to: CGPoint(x: c.x, y: c.y - 7)); cross.addLine(to: CGPoint(x: c.x, y: c.y + 7))
                ctx.stroke(cross, with: .color(tint), lineWidth: 1)
            }
            if let label {
                let top = corners.min { $0.y < $1.y } ?? corners[0]
                let text = Text(label).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.white)
                let resolved = ctx.resolve(text)
                let s = resolved.measure(in: CGSize(width: 300, height: 30))
                let bg = CGRect(x: top.x - s.width / 2 - 6, y: max(2, top.y - s.height - 14), width: s.width + 12, height: s.height + 4)
                ctx.fill(Path(roundedRect: bg, cornerRadius: 4), with: .color(.black.opacity(0.75)))
                ctx.draw(resolved, at: CGPoint(x: bg.midX, y: bg.midY))
            }
        }
        .allowsHitTesting(false)
    }

    private func lerp(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
}

extension TransformBox {
    /// The overlay for this box under `mapping`.
    @MainActor func overlay(_ mapping: CanvasMapping, reference: Bool = true, dim: Bool = false, thirds: Bool = false,
                            outlines: [[CGPoint]] = [], label: String? = nil) -> BoxOverlayView {
        BoxOverlayView(corners: corners.map(mapping.toView),
                       handles: Handle.allCases.map { mapping.toView(position(of: $0)) },
                       reference: reference ? mapping.toView(center) : nil,
                       dimOutside: dim, thirds: thirds,
                       outlines: outlines.map { $0.map(mapping.toView) }, label: label)
    }
}
