import AppKit
import PhotonCore
import SwiftUI

// Owner: info agent. The Color Sampler tool (I group): click to fix a sampler (up to 10); drag a
// sampler to move it; ⌥-click one to delete it. The Info panel reads them out.

final class ColorSamplerToolHandler: CanvasToolHandler {
    static let shared = ColorSamplerToolHandler()
    private var dragging: Int?

    /// The sampler under a view point (within 8 points), if any.
    @MainActor private func hit(_ e: CanvasEvent, doc: DocumentModel) -> Int? {
        let k = max(doc.viewScale, 1e-3)
        return ColorSamplers.shared.of(doc).indices.last { i in
            let p = ColorSamplers.shared.of(doc)[i]
            return hypot((p.x - e.point.x) * k, (p.y - e.point.y) * k) <= 8
        }
    }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let s = ColorSamplers.shared
        if let i = hit(e, doc: doc) {
            if e.modifiers.contains(.option) { s.remove(i, from: doc); dragging = nil } else { dragging = i }
            return
        }
        let c = doc.document.canvas
        guard e.point.x >= 0, e.point.y >= 0, e.point.x < CGFloat(c.width), e.point.y < CGFloat(c.height) else { return }
        let p = CGPoint(x: floor(e.point.x) + 0.5, y: floor(e.point.y) + 0.5)
        if s.add(p, to: doc) {
            dragging = s.of(doc).count - 1
            WorkspaceController.shared.update(animated: true) { l in if !l.isShowing(PanelID.info) { l.show(PanelID.info) } }
        } else {
            session.alert = "Only \(ColorSamplers.limit) colour samplers can be placed. ⌥-click one to delete it."
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let i = dragging else { return }
        let c = doc.document.canvas
        let p = CGPoint(x: min(max(floor(e.point.x), 0), CGFloat(c.width - 1)) + 0.5, y: min(max(floor(e.point.y), 0), CGFloat(c.height - 1)) + 0.5)
        ColorSamplers.shared.move(i, to: p, in: doc)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { dragging = nil }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(ColorSamplerOverlay(doc: doc, samplers: .shared, mapping: mapping))
    }

    var cursor: NSCursor { PSCursors.cursor(.colorSampler) }

    /// The sampler eyedropper; over a placed sampler the arrow (drag moves it) or, with ⌥, the
    /// scissors (click deletes it), as in Photoshop. Caps Lock: precise.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if let p = c.point, let v = c.viewPoint, hit(CanvasEvent(point: p, viewPoint: v, modifiers: c.modifiers), doc: doc) != nil {
            return PSCursors.cursor(c.modifiers.contains(.option) ? .scissors : .blackArrow)
        }
        return c.standard(.colorSampler)
    }
}

/// The samplers' targets with their numbers. Shown while the Color Sampler tool is active (as in
/// Photoshop, where they show with the Eyedropper tools too).
struct ColorSamplerOverlay: View {
    let doc: DocumentModel
    @Bindable var samplers: ColorSamplers
    let mapping: CanvasMapping

    var body: some View {
        Canvas { ctx, _ in
            for (i, p) in samplers.of(doc).enumerated() {
                let v = mapping.toView(p)
                var ring = Path(ellipseIn: CGRect(x: v.x - 5, y: v.y - 5, width: 10, height: 10))
                ring.move(to: CGPoint(x: v.x - 9, y: v.y)); ring.addLine(to: CGPoint(x: v.x - 2, y: v.y))
                ring.move(to: CGPoint(x: v.x + 2, y: v.y)); ring.addLine(to: CGPoint(x: v.x + 9, y: v.y))
                ring.move(to: CGPoint(x: v.x, y: v.y - 9)); ring.addLine(to: CGPoint(x: v.x, y: v.y - 2))
                ring.move(to: CGPoint(x: v.x, y: v.y + 2)); ring.addLine(to: CGPoint(x: v.x, y: v.y + 9))
                ctx.stroke(ring, with: .color(.black.opacity(0.7)), lineWidth: 3)
                ctx.stroke(ring, with: .color(.white), lineWidth: 1)
                let label = Text("\(i + 1)").font(.system(size: 10, weight: .bold)).foregroundColor(.white)
                ctx.draw(label, at: CGPoint(x: v.x + 12, y: v.y + 10), anchor: .topLeading)
            }
        }
        .allowsHitTesting(false)
    }
}
