import CoreImage
import MetalKit
import SwiftUI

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

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: context.coordinator.device)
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
        context.coordinator.fullSize = fullSize
        context.coordinator.transform = transform
        v.needsDisplay = true
        // A view that got its first update before it was in a window can stop answering
        // needsDisplay (a photo opened from Finder stayed blank), so also draw directly,
        // at most once per run-loop pass.
        let c = context.coordinator
        if !c.drawQueued {
            c.drawQueued = true
            DispatchQueue.main.async {
                c.drawQueued = false
                if v.window != nil, v.drawableSize.width > 0 { v.draw() }
            }
        }
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let device = MTLCreateSystemDefaultDevice()!
        lazy var queue = device.makeCommandQueue()!
        lazy var ctx = CIContext(mtlDevice: device, options: [.cacheIntermediates: true, .workingFormat: CIFormat.RGBAh])
        var image: CIImage?
        var fullSize: CGSize = .zero
        var transform = ViewTransform(center: .zero, scale: 1, rotation: 0, size: .zero)
        var drawQueued = false
        let background = CIImage(color: CIColor(red: 0.09, green: 0.09, blue: 0.1))

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.needsDisplay = true }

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
                out = placed.composited(over: out).cropped(to: CGRect(origin: .zero, size: ds))
            }
            return out
        }

        func draw(in view: MTKView) {
            guard let drawable = view.currentDrawable, let cb = queue.makeCommandBuffer() else { return }
            let ds = view.drawableSize
            let backing = view.bounds.width > 0 ? ds.width / view.bounds.width : 2
            // CIContext handles the y-up → texture orientation itself; flipping here drew photos upside down.
            let out = compose(drawableSize: ds, backing: backing)
            ctx.render(out, to: drawable.texture, commandBuffer: cb, bounds: CGRect(origin: .zero, size: ds),
                       colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
            cb.present(drawable)
            cb.commit()
        }
    }
}
