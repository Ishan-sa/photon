import AppKit
import PhotonCore
import SwiftUI

// View ▸ 200%, Fit Layer(s) on Screen, Fit Artboard on Screen, Print Size, Actual Size and Flip Horizontal.

extension DocumentModel {
    /// Zooms to a part of the canvas (canvas px), its middle in the middle of the view where the canvas allows it.
    func fit(_ r: CGRect) {
        let r = r.intersection(document.canvasRect.insetBy(dx: -document.size.width, dy: -document.size.height))
        guard !r.isNull, r.width > 0, r.height > 0, viewSize.width > 0 else { NSSound.beep(); return }
        zoom = min(Self.maxZoom, ViewTransform.fitScale(r.size, in: viewSize, rotation: viewRotation) * PSView.backing)
        let s = (zoom ?? 1) / PSView.backing
        let q = CanvasMapping.turned(CGPoint(x: (r.midX - canvasSize.width / 2) * s, y: (r.midY - canvasSize.height / 2) * s), viewRotation, viewFlipped)
        setPan(CGSize(width: -q.x, height: -q.y))
    }

    /// What the selected layers show, all of them together.
    func fitLayers() {
        let boxes = selectedLayerIDs.compactMap { id -> CGRect? in
            guard let l = document.layer(id) else { return nil }
            return l.artboardRect ?? (l.isBackground ? document.canvasRect : renderer.visibleBounds(of: l, in: document))
        }
        // an adjustment or an empty layer has no place of its own
        guard let first = boxes.first else { fitOnScreen(); return }
        fit(boxes.dropFirst().reduce(first) { $0.union($1) })
    }

    func fitArtboard() {
        guard let id = activeArtboardID, let r = document.layer(id)?.artboardRect else { NSSound.beep(); return }
        fit(r)
    }

    /// An inch of the document takes an inch of a screen with Preferences ▸ Screen Resolution.
    func printSize() { setZoom(CGFloat(PSPreferences.shared.screenResolution / max(document.canvas.ppi, 1))) }

    /// … of the screen the window is on, by its own measurements.
    func actualSize() { setZoom(ScreenInches.pixelsPerInch / CGFloat(max(document.canvas.ppi, 1))) }

    func flipView() {
        let m = mapping
        viewFlipped.toggle()
        // the canvas point in the middle of the view stays there
        setPan(CGSize(width: -(m.center.x - viewSize.width / 2), height: m.center.y - viewSize.height / 2))
    }
}

@MainActor enum ScreenInches {
    /// The pixels in an inch of the canvas's screen; 109 a point-sized pixel when the screen doesn't tell.
    static var pixelsPerInch: CGFloat {
        let screen = DocCanvasNSView.live.allObjects.compactMap { $0.window?.screen }.first ?? NSScreen.main
        guard let s = screen, let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return 109 * PSView.backing }
        let mm = CGDisplayScreenSize(CGDirectDisplayID(n.uint32Value)).width
        guard mm > 50 else { return 109 * s.backingScaleFactor }
        return s.frame.width * s.backingScaleFactor / (mm / 25.4)
    }
}
