import AppKit
import SwiftUI

/// The preview's last layout: output size, view size (points) and screen backing scale.
struct CanvasGeometry: Equatable {
    var full: CGSize = .zero
    var view: CGSize = .zero
    var backing: CGFloat = 2
}

/// A ⌥-drag (or ⌃⌥-drag) brush resize: horizontal = size, vertical = hardness.
struct BrushResize: Equatable {
    var anchor: CGPoint          // view point the ring is centred on
    var startSize: Double
    var startHardness: Double
}

/// Photoshop-style view navigation: zoom, pan and rotate the canvas without touching the edit.
extension LibraryModel {
    /// Photoshop's zoom presets (1 = 100%).
    static let zoomSteps: [CGFloat] = [1.0 / 16, 1.0 / 12, 1.0 / 8, 1.0 / 6, 1.0 / 4, 1.0 / 3, 1.0 / 2, 2.0 / 3,
                                       1, 2, 3, 4, 5, 6, 7, 8, 12, 16, 32]
    static let maxZoom: CGFloat = 32

    /// The view transform for the current zoom, pan and rotation.
    func viewTransform(full: CGSize, view: CGSize, backing: CGFloat) -> ViewTransform {
        let fit = ViewTransform.fitScale(full, in: view, rotation: viewRotation)
        let scale = zoom.map { $0 / backing } ?? fit
        let lim = ViewTransform.panLimit(full, in: view, scale: scale, rotation: viewRotation)
        let p = CGSize(width: min(lim.width, max(-lim.width, pan.width)), height: min(lim.height, max(-lim.height, pan.height)))
        return ViewTransform(center: CGPoint(x: view.width / 2 + p.width, y: view.height / 2 + p.height),
                             scale: scale, rotation: viewRotation, size: full)
    }

    var currentViewTransform: ViewTransform { viewTransform(full: canvas.full, view: canvas.view, backing: canvas.backing) }

    /// Current zoom as a fraction of 100%, fit included.
    var effectiveZoom: CGFloat { zoom ?? ViewTransform.fitScale(canvas.full, in: canvas.view, rotation: viewRotation) * canvas.backing }

    private var fitZoom: CGFloat { ViewTransform.fitScale(canvas.full, in: canvas.view, rotation: viewRotation) * canvas.backing }

    /// Sets the zoom keeping the photo point under `anchor` (view points; default: the view centre) where it is.
    func setZoom(_ z: CGFloat, anchor: CGPoint? = nil) {
        guard canvas.full.width > 0, canvas.view.width > 0 else { return }
        let vt = currentViewTransform
        let a = anchor ?? CGPoint(x: canvas.view.width / 2, y: canvas.view.height / 2)
        let p = vt.toImage(a)
        let nz = min(Self.maxZoom, max(min(fitZoom, 1) / 4, z))
        let s = nz / canvas.backing
        let q = ViewTransform.rotate(CGPoint(x: (p.x - canvas.full.width / 2) * s, y: (p.y - canvas.full.height / 2) * s), viewRotation)
        zoom = nz
        setPan(CGSize(width: a.x - canvas.view.width / 2 - q.x, height: a.y - canvas.view.height / 2 - q.y))
    }

    func zoom(by factor: CGFloat, anchor: CGPoint? = nil) { setZoom(effectiveZoom * factor, anchor: anchor) }

    /// ⌘+ / ⌘−: the next Photoshop preset in or out.
    func zoomStep(_ direction: Int, anchor: CGPoint? = nil) {
        let z = effectiveZoom
        let next = direction > 0
            ? Self.zoomSteps.first { $0 > z * 1.01 } ?? Self.maxZoom
            : Self.zoomSteps.last { $0 < z * 0.99 } ?? Self.zoomSteps[0]
        setZoom(next, anchor: anchor)
    }

    func fitOnScreen() { zoom = nil; pan = .zero }

    func actualPixels(anchor: CGPoint? = nil) { setZoom(1, anchor: anchor) }

    /// F / the toolbar button: fit ↔ 100%.
    func toggleFit() { zoom == nil ? actualPixels() : fitOnScreen() }

    /// Stores a pan, clamped so the photo keeps covering the view where it can.
    func setPan(_ p: CGSize) {
        let vt = viewTransform(full: canvas.full, view: canvas.view, backing: canvas.backing)
        let lim = ViewTransform.panLimit(canvas.full, in: canvas.view, scale: vt.scale, rotation: viewRotation)
        pan = CGSize(width: min(lim.width, max(-lim.width, p.width)), height: min(lim.height, max(-lim.height, p.height)))
    }

    func panBy(_ dx: CGFloat, _ dy: CGFloat) {
        let vt = currentViewTransform
        setPan(CGSize(width: vt.center.x - canvas.view.width / 2 + dx, height: vt.center.y - canvas.view.height / 2 + dy))
    }

    /// Turns the view about the window centre (the photo itself is not rotated).
    func setViewRotation(_ angle: CGFloat) {
        var a = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if a > .pi { a -= 2 * .pi } else if a < -.pi { a += 2 * .pi }
        let vt = currentViewTransform
        let off = ViewTransform.rotate(CGPoint(x: vt.center.x - canvas.view.width / 2, y: vt.center.y - canvas.view.height / 2), a - viewRotation)
        viewRotation = a
        setPan(CGSize(width: off.x, height: off.y))
    }

    func resetViewRotation() { setViewRotation(0) }

    /// Rotation in whole degrees, for the options bar.
    var viewRotationDegrees: Int { Int((viewRotation * 180 / .pi).rounded()) }

    // MARK: Brush resize

    /// Tools whose brush ⌥-drag resizes.
    var toolHasBrush: Bool { refining != nil || [.brush, .eraser, .remove, .heal, .clone].contains(tool) }
    var toolHasHardness: Bool { refining != nil || [.brush, .eraser, .heal, .clone].contains(tool) }

    func updateBrushResize(to p: CGPoint) {
        guard let r = brushResize else { return }
        let scale = max(0.0001, currentViewTransform.scale)
        let dx = p.x - r.anchor.x, dy = p.y - r.anchor.y
        brushSize = min(1500, max(2, r.startSize + 2 * dx / scale))
        if toolHasHardness { brushHardness = min(100, max(0, r.startHardness - dy * 0.5)) }
    }
}
