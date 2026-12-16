import CoreImage
import MetalKit
import SwiftUI

/// Draws a CIImage with Metal at a given view transform.
struct MetalPreview: NSViewRepresentable {
    /// The live preview view, for debug snapshots.
    @MainActor static var current: (view: MTKView, coordinator: Coordinator)?

    var image: CIImage?
    var fullSize: CGSize
    var transform: ViewTransform

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: context.coordinator.device)
        MetalPreview.current = (v, context.coordinator)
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
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let device = MTLCreateSystemDefaultDevice()!
        lazy var queue = device.makeCommandQueue()!
        lazy var ctx = CIContext(mtlDevice: device, options: [.cacheIntermediates: true, .workingFormat: CIFormat.RGBAh])
        var image: CIImage?
        var fullSize: CGSize = .zero
        var transform = ViewTransform(origin: .zero, scale: 1)
        let background = CIImage(color: CIColor(red: 0.09, green: 0.09, blue: 0.1))

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.needsDisplay = true }

        /// The frame in Core Image space (bottom-up), `ds` = drawable size in pixels.
        func compose(drawableSize ds: CGSize, backing: CGFloat) -> CIImage {
            var out = background.cropped(to: CGRect(origin: .zero, size: ds))
            if let image, image.extent.width > 0, fullSize.width > 0 {
                // proxy pixels → output pixels → view points → drawable pixels (CI is y-up)
                let k = fullSize.width / image.extent.width
                let s = transform.scale * k * backing
                let tx = transform.origin.x * backing
                let ty = ds.height - (transform.origin.y * backing) - image.extent.height * s
                let placed = image
                    .transformed(by: CGAffineTransform(scaleX: s, y: s).concatenating(CGAffineTransform(translationX: tx, y: ty)))
                out = placed.composited(over: out).cropped(to: CGRect(origin: .zero, size: ds))
            }
            return out
        }

        func draw(in view: MTKView) {
            guard let drawable = view.currentDrawable, let cb = queue.makeCommandBuffer() else { return }
            let ds = view.drawableSize
            let backing = view.bounds.width > 0 ? ds.width / view.bounds.width : 2
            var out = compose(drawableSize: ds, backing: backing)
            // Metal textures are top-down; Core Image is bottom-up.
            out = out.transformed(by: CGAffineTransform(scaleX: 1, y: -1).concatenating(CGAffineTransform(translationX: 0, y: ds.height)))
            ctx.render(out, to: drawable.texture, commandBuffer: cb, bounds: CGRect(origin: .zero, size: ds),
                       colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
            cb.present(drawable)
            cb.commit()
        }
    }
}
