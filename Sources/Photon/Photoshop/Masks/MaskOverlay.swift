import PhotonCore
import SwiftUI

/// What the mask tools draw over the canvas (view coordinates): the red mask overlay, the brush
/// outline, the gradient's guide line, the Object Selection box and a busy label.
struct MaskToolOverlay: View {
    let doc: DocumentModel
    let session: DocumentSession
    let mapping: CanvasMapping

    var body: some View {
        ZStack {
            Canvas { ctx, _ in
                let st = doc.maskToolState
                if [.brush, .pencil, .eraser].contains(session.tool), let h = st.hover {
                    BrushOutline.draw(in: &ctx, at: mapping.toView(h), diameter: session.brushSize * mapping.scale,
                                      hardness: session.brushHardness)
                }
                if session.tool == .gradient, let a = st.gradientStart, let b = st.gradientEnd, a != b {
                    let va = mapping.toView(a), vb = mapping.toView(b)
                    if st.gradientRadial {
                        let r = hypot(vb.x - va.x, vb.y - va.y)
                        let ring = Path(ellipseIn: CGRect(x: va.x - r, y: va.y - r, width: 2 * r, height: 2 * r))
                        ctx.stroke(ring, with: .color(.black.opacity(0.6)), lineWidth: 3)
                        ctx.stroke(ring, with: .color(.white), lineWidth: 1)
                    }
                    var l = Path(); l.move(to: va); l.addLine(to: vb)
                    ctx.stroke(l, with: .color(.black.opacity(0.6)), lineWidth: 3)
                    ctx.stroke(l, with: .color(.white), lineWidth: 1)
                    for (p, c) in [(va, session.foreground), (vb, session.background)] {
                        let dot = Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
                        ctx.fill(dot, with: .color(Color(red: c.r, green: c.g, blue: c.b)))
                        ctx.stroke(dot, with: .color(.gray), lineWidth: 1)
                    }
                }
                if let box = st.objectBox {
                    let pts = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                               CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)].map(mapping.toView)
                    var p = Path(); p.addLines(pts); p.closeSubpath()
                    ctx.stroke(p, with: .color(.black.opacity(0.7)), lineWidth: 2.5)
                    ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                }
            }
            if let busy = doc.maskToolState.busy { BusyBadge(text: busy + "…") }
            if doc.maskToolState.pickingColorRange { BusyBadge(text: "Click the colour to select", spinner: false) }
        }
        .allowsHitTesting(false)
    }
}

enum BrushOutline {
    /// Photoshop's round brush cursor ("Normal Brush Tip"): the brush's size, with an inner ring
    /// for soft brushes. The system cursor marks the centre (PSCursors' brush centre).
    static func draw(in ctx: inout GraphicsContext, at c: CGPoint, diameter: CGFloat, hardness: Double) {
        guard !PSCursorState.precise else { return }       // Caps Lock: Photoshop's precise cursor, no outline
        let r = max(diameter / 2, 1)
        let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        ctx.stroke(ring, with: .color(.black.opacity(0.7)), lineWidth: 2.5)
        ctx.stroke(ring, with: .color(.white), lineWidth: 1)
        if hardness < 95, r > 6 {
            let inner = r * max(0.05, hardness / 100)
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - inner, y: c.y - inner, width: 2 * inner, height: 2 * inner)),
                       with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        if r < 4 {      // tiny brushes: a crosshair so the spot stays visible
            var p = Path()
            p.move(to: CGPoint(x: c.x - 6, y: c.y)); p.addLine(to: CGPoint(x: c.x + 6, y: c.y))
            p.move(to: CGPoint(x: c.x, y: c.y - 6)); p.addLine(to: CGPoint(x: c.x, y: c.y + 6))
            ctx.stroke(p, with: .color(.white), lineWidth: 1)
        }
    }
}

struct BusyBadge: View {
    let text: String
    var spinner = true
    var body: some View {
        VStack {
            HStack(spacing: 6) {
                if spinner { ProgressView().controlSize(.small) }
                Text(text).font(.system(size: 11))
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, 10)
            Spacer()
        }
    }
}

/// Photoshop's \ overlay: the active layer's mask as translucent red where it hides. Drawn on the
/// canvas whatever the tool (the canvas view shows it when `maskToolState.showOverlay` is on).
struct DocMaskRedOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    @State private var image: CGImage?

    private struct Key: Equatable { var revision: Int; var layer: UUID?; var scale: CGFloat }

    /// Render scale: about the screen's resolution, in powers of two so zooming doesn't re-render.
    private var renderScale: CGFloat {
        let c = doc.document.canvas
        let want = min(1, mapping.scale * 2, 2048 / CGFloat(max(c.width, c.height)))
        return pow(2, ceil(log2(max(want, 1e-3))))
    }

    var body: some View {
        let c = doc.document.canvas
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: CGFloat(c.width) * mapping.scale, height: CGFloat(c.height) * mapping.scale)
                    .rotationEffect(.radians(mapping.rotation))
                    .position(mapping.center)
            }
        }
        .allowsHitTesting(false)
        .task(id: Key(revision: doc.revision, layer: doc.activeLayerID, scale: min(renderScale, 1))) {
            guard let id = doc.activeLayerID else { image = nil; return }
            let d = doc.document, r = doc.renderer, s = min(renderScale, 1)
            image = await Task.detached(priority: .userInitiated) {
                DocMaskEngine.redOverlay(id, doc: d, renderer: r, scale: s)
            }.value
        }
    }
}
