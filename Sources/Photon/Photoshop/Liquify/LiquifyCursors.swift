import AppKit
import PhotonCore

// Liquify's pointers, as Photoshop's: the brush tools show the brush itself (its size, a dashed
// ring for the Density core, a crosshair at the centre) as the cursor; Hand the open hand
// (Space too); Zoom the magnifier, − with ⌥. A brush too big for a cursor image falls back to
// the precise crosshair, with its outline drawn on the canvas (LiquifyCanvasNSView.draw).

@MainActor enum LiquifyCursors {
    /// The brush's diameter on screen, points.
    static func diameter(_ m: LiquifyModel) -> Double { m.brush.size * m.scale }

    static func cursor(_ m: LiquifyModel) -> NSCursor {
        if m.spaceHand || m.tool == .hand { return .openHand }
        if m.tool == .zoom { return PSCursors.cursor(.zoom(m.altDown ? .zoomOut : .zoomIn)) }
        if m.tool == .face {
            // over a feature's handle: the double arrow along its drag; elsewhere the arrow
            guard let h = m.faceHover, let i = h.active else { return .arrow }
            let ax = h.handles[i].axis
            let deg = Int((atan2(ax.dy, ax.dx) * 180 / .pi / 15).rounded()) * 15
            return PSCursors.cursor(.scale(angle: (deg + 360) % 180))
        }
        switch PSBrushTip.liquify(diameter: diameter(m), density: m.brush.density) {
        case .tip(let s): return BrushTipCursors.cursor(s)
        case .precise, .tooBig, .standard: return PSCursors.cursor(.precise)
        }
    }

    /// The outline is drawn on the canvas only when the brush is too big to be the cursor.
    static func outlineOnCanvas(_ m: LiquifyModel) -> Bool {
        if case .tooBig = PSBrushTip.liquify(diameter: diameter(m), density: m.brush.density) { return true }
        return false
    }
}
