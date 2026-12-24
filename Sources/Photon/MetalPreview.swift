import AppKit
import CoreImage
import MetalKit
import SwiftUI

/// The Core Image contexts the photo preview draws with. A RAW is decoded in the background, before
/// its first frame, in the context its frames are then drawn in (LibraryModel.loadSource): what it
/// decoded stays in that context's caches, so the first frame on the main thread finds it.
enum PreviewContext {
    nonisolated static let device = MTLCreateSystemDefaultDevice()!
    /// Photos other than RAWs, and a RAW's embedded preview while it loads.
    nonisolated static let shared = make()

    /// A RAW's own context: Core Image fills a context's caches one picture at a time and a draw
    /// waits for a fill going on, so decoding the next RAW in the background in the context the
    /// current one draws in would hold up its frames.
    nonisolated static func make() -> CIContext {
        let c = CIContext(mtlDevice: device, options: [.cacheIntermediates: true, .workingFormat: CIFormat.RGBAh])
        if FrameClock.enabled { lock.lock(); made.add(c); lock.unlock() }        // --perf-*: how many are alive
        return c
    }

    /// The RAW contexts still alive (counted only in perf runs).
    nonisolated static var alive: Int { lock.lock(); defer { lock.unlock() }; return made.allObjects.count }
    nonisolated(unsafe) private static let made = NSHashTable<CIContext>.weakObjects()
    nonisolated private static let lock = NSLock()
}

/// Draws a CIImage with Metal at a given view transform.
struct MetalPreview: NSViewRepresentable {
    /// The live preview view, for debug snapshots.
    @MainActor static var current: (view: MTKView, coordinator: Coordinator)?
    /// Every live preview view and the model it shows, so window events find their own canvas.
    @MainActor static let owners = NSMapTable<MTKView, LibraryModel>.weakToWeakObjects()


    var image: CIImage?
    var fullSize: CGSize
    var transform: ViewTransform
    var owner: LibraryModel
    /// The context to draw with (the photo's: `LibraryModel.previewContext`).
    var context: CIContext = PreviewContext.shared
    /// The Loupe's background (Lightroom's Background Options), in sRGB 0…1.
    var background: (r: Double, g: Double, b: Double) = (0.09, 0.09, 0.1)
    /// Photoshop's checkerboard behind a see-through picture (Camera Raw on a layer).
    var checkerboard = false
    /// `image` has light above SDR white to show: the view draws in floating point and asks for the screen's range.
    var hdr = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        let v = PreviewMTKView(frame: .zero, device: context.coordinator.device)
        MetalPreview.current = (v, context.coordinator)
        MetalPreview.owners.setObject(owner, forKey: v)
        v.delegate = context.coordinator
        v.framebufferOnly = false
        v.isPaused = true
        v.enableSetNeedsDisplay = true
        v.colorPixelFormat = .bgra8Unorm
        v.clearColor = MTLClearColor(red: 0.09, green: 0.09, blue: 0.1, alpha: 1)
        (v.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        return v
    }

    func updateNSView(_ v: MTKView, context: Context) {
        context.coordinator.image = image
        context.coordinator.ctx = self.context
        context.coordinator.fullSize = fullSize
        context.coordinator.transform = transform
        context.coordinator.checkerboard = checkerboard
        context.coordinator.setHDR(hdr, v)
        context.coordinator.background = CIImage(color: CIColor(red: background.r, green: background.g, blue: background.b))
        context.coordinator.drawn = false
        v.needsDisplay = true
        // A view that got its first update before it was in a window can stop answering
        // needsDisplay (a photo opened from Finder stayed blank), so also draw directly,
        // at most once per run-loop pass, and
        // not when it was drawn already (that made every frame twice).
        let c = context.coordinator
        if !c.drawQueued {
            c.drawQueued = true
            DispatchQueue.main.async {
                c.drawQueued = false
                if !c.drawn, v.window != nil, v.drawableSize.width > 0 { v.draw() }
            }
        }
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let device = PreviewContext.device
        lazy var queue = device.makeCommandQueue()!
        var ctx = PreviewContext.shared
        var image: CIImage?
        var fullSize: CGSize = .zero
        var transform = ViewTransform(center: .zero, scale: 1, rotation: 0, size: .zero)
        var drawQueued = false
        /// The last update has been drawn.
        var drawn = false
        var checkerboard = false
        private(set) var hdr = false
        /// What the layer's numbers are in: Display P3, or its linear form without an end for HDR.
        var space: CGColorSpace { CGColorSpace(name: hdr ? CGColorSpace.extendedLinearDisplayP3 : CGColorSpace.displayP3)! }

        /// Changes the layer only when a photo goes into or out of HDR: SDR photos draw as they always did.
        func setHDR(_ on: Bool, _ v: MTKView) {
            guard on != hdr else { return }
            hdr = on
            v.colorPixelFormat = on ? .rgba16Float : .bgra8Unorm
            let l = v.layer as? CAMetalLayer
            l?.colorspace = space
            l?.wantsExtendedDynamicRangeContent = on
        }

        var background = CIImage(color: CIColor(red: 0.09, green: 0.09, blue: 0.1))

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { drawn = false; view.needsDisplay = true }

        /// The frame in Core Image space (bottom-up), `ds` = drawable size in pixels.
        func compose(drawableSize ds: CGSize, backing: CGFloat) -> CIImage {
            var out = background.cropped(to: CGRect(origin: .zero, size: ds))
            if let image, image.extent.width > 0, fullSize.width > 0 {
                // proxy pixels → output pixels → view points → drawable pixels (CI is y-up, so the turn flips)
                let k = fullSize.width / image.extent.width
                let s = transform.scale * k * backing
                let w = image.extent.width * s, h = image.extent.height * s
                let cx = transform.center.x * backing, cy = ds.height - transform.center.y * backing
                let t = CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)
                    .concatenating(CGAffineTransform(scaleX: s, y: s))
                    .concatenating(CGAffineTransform(translationX: -w / 2, y: -h / 2))
                    .concatenating(CGAffineTransform(rotationAngle: -transform.rotation))
                    .concatenating(CGAffineTransform(translationX: cx, y: cy))
                let placed = image.transformed(by: t)
                if checkerboard, let f = CIFilter(name: "CICheckerboardGenerator", parameters: [
                    "inputColor0": CIColor(red: 1, green: 1, blue: 1), "inputColor1": CIColor(red: 0.8, green: 0.8, blue: 0.8),
                    "inputWidth": 8 * backing, "inputSharpness": 1, kCIInputCenterKey: CIVector(x: 0, y: 0)]), let board = f.outputImage {
                    out = board.cropped(to: placed.extent.insetBy(dx: 0.5, dy: 0.5)).composited(over: out)
                }
                out = placed.composited(over: out).cropped(to: CGRect(origin: .zero, size: ds))
            }
            return out
        }

        func draw(in view: MTKView) {
            // MTKView's own turn comes after the direct draw: nothing new to show (each frame was
            // drawn twice, and a drag kept up with only half the screen's frames)
            guard !drawn else { return }
            guard let drawable = view.currentDrawable, let cb = queue.makeCommandBuffer() else { return }
            drawn = true
            let ds = view.drawableSize
            let backing = view.bounds.width > 0 ? ds.width / view.bounds.width : 2
            // CIContext handles the y-up → texture orientation itself; flipping here drew photos upside down.
            let out = compose(drawableSize: ds, backing: backing)
            ctx.render(out, to: drawable.texture, commandBuffer: cb, bounds: CGRect(origin: .zero, size: ds),
                       colorSpace: space)
            cb.present(drawable)
            if FrameClock.enabled { cb.addCompletedHandler { _ in FrameClock.shared.completed() } }   // --perf-* timing
            cb.commit()
        }
    }
}

/// The Loupe's Metal view. Automated runs post clicks to a window that is never key (they must not
/// take focus), so there it takes the first click; for a person the first click only focuses.
final class PreviewMTKView: MTKView {
    /// The screen's HDR headroom, told to the photo's model when the window comes to a screen or it changes.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let nc = NotificationCenter.default
        nc.removeObserver(self)
        guard let window else { return }
        nc.addObserver(self, selector: #selector(screenChanged), name: NSWindow.didChangeScreenNotification, object: window)
        nc.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        screenChanged()
    }

    @objc private func screenChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let model = MetalPreview.owners.object(forKey: self) else { return }
            let h = HDRScreen.headroom(window?.screen)
            if model.displayHeadroom != h { model.displayHeadroom = h }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { LRSystem.harness }

    /// Right-click (or ⌃-click): Lightroom's photo menu on the photo, Background Options round it.
    /// Built here, where the click's position is known.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model = MetalPreview.owners.object(forKey: self), WorkspaceController.shared.mode != .photoshop,
              let coordinator = delegate as? MetalPreview.Coordinator else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
        let vt = coordinator.transform
        let onPhoto = vt.unrotated.rect.contains(vt.unrotate(point))
        guard onPhoto, let cur = model.current else { return LRMenuNS.menu(LRContextMenu.background()) }
        if let id = model.pin(at: point, vt: vt), let layer = model.edit.layers.first(where: { $0.id == id }) {
            return LRMenuNS.menu(LRContextMenu.maskPin(model, layer))
        }
        return LRMenuNS.menu(LRContextMenu.photo(model, cur, place: .loupe))
    }
}
