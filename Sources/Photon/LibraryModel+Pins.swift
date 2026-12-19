import CoreGraphics
import Foundation
import PhotonCore

/// Lightroom's mask pins in Photos mode: one per mask on the photo while masking, shown as Show
/// Pins says (Auto / Always / Selected / Never; H hides them all). Click a pin to select its mask,
/// drag it to move the mask, right-click it for Duplicate, Invert, Delete…
extension LibraryModel {
    /// Masking is on: a mask is selected, or a mask tool is in use.
    var maskingActive: Bool { selectedLayer != nil || [.brush, .eraser, .gradient, .radial].contains(tool) }

    /// The pins showing now (normalised mask coordinates), the selected mask's flagged.
    func visiblePins() -> [(id: UUID, at: CGPoint, selected: Bool)] {
        guard showPins, maskingActive, !showOriginal, source != nil else { return [] }
        return edit.layers.compactMap { l in
            guard l.visible || l.id == selectedLayerID, let m = l.mask, let p = MaskPins.pin(for: m) else { return nil }
            let sel = l.id == selectedLayerID
            return pinVisibility.shows(isSelected: sel, pointerOverPhoto: pointerOverPhoto) ? (l.id, p, sel) : nil
        }
    }

    /// Normalised mask point → view point (as the Loupe draws it).
    func maskViewPoint(_ m: CGPoint, vt: ViewTransform) -> CGPoint {
        guard let src = source else { return .zero }
        let ws = edit.workingSize(src.size)
        let c = edit.crop
        let cropped = (mode == .normal || showOriginal) && !c.isFull
        let o = cropped ? CGPoint(x: (m.x - c.x) * ws.width, y: (m.y - c.y) * ws.height) : CGPoint(x: m.x * ws.width, y: m.y * ws.height)
        return vt.toView(o)
    }

    /// The pin under a view point, if any.
    func pin(at p: CGPoint, vt: ViewTransform) -> UUID? {
        MaskPins.hit(p, pins: visiblePins().map { (id: $0.id, at: maskViewPoint($0.at, vt: vt)) }, radius: 8)
    }

    /// Dragging a pin: the mask follows (live; wrap in beginChange()/endChange()).
    func moveMaskLive(_ id: UUID, from start: Mask, dx: Double, dy: Double) {
        updateLayerLive(id) { $0.mask = MaskPins.moved(start, dx: dx, dy: dy) }
    }
}
