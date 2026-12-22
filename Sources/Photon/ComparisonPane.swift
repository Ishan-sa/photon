import AppKit
import CoreImage
import MetalKit
import Observation
import PhotonCore
import SwiftUI

// MARK: Sources

/// Decoded photos for the comparison panes, loaded off the main thread and kept for reuse.
/// Each SourceImage is built on a background task and only touched on the main thread after
/// it arrives (one thread at a time, as SourceImage needs). The photo being edited uses the
/// model's own source instead.
@MainActor @Observable
final class PaneSourceCache {
    private(set) var sources: [URL: SourceImage] = [:]
    private(set) var failed: Set<URL> = []
    @ObservationIgnored private var loading: Set<URL> = []
    @ObservationIgnored private var recent: [URL] = []          // least recently used first
    /// How many decoded photos to keep; Survey raises it to cover every photo it shows.
    @ObservationIgnored var capacity = 10

    /// The decoded photo if it's ready; otherwise starts loading it and returns nil.
    func source(for item: PhotoItem) -> SourceImage? {
        let id = item.master
        if let s = sources[id] {
            if recent.last != id { recent.removeAll { $0 == id }; recent.append(id) }
            return s
        }
        load(item)
        return nil
    }

    func isFailed(_ item: PhotoItem) -> Bool { failed.contains(item.master) }

    private func load(_ item: PhotoItem) {
        let id = item.master
        guard !loading.contains(id), !failed.contains(id) else { return }
        loading.insert(id)
        Task.detached(priority: .userInitiated) { [weak self] in
            let src = try? SourceImage(url: item.master, isRAW: item.isRAW)
            _ = src?.image(light: LightParams(), maxDimension: LibraryModel.proxyEdge)   // warm the proxy here, not on the main thread
            await self?.arrived(id, src)
        }
    }

    private func arrived(_ id: URL, _ src: SourceImage?) {
        loading.remove(id)
        guard let src else { failed.insert(id); return }
        sources[id] = src
        recent.removeAll { $0 == id }
        recent.append(id)
        while recent.count > max(2, capacity), let old = recent.first {
            recent.removeFirst()
            sources[old] = nil
        }
    }
}

// MARK: Drawing

/// What one pane draws: a photo at a view transform, or (split view) two photos under the same
/// transform with a divider between them.
struct PaneFrame {
    var image: CIImage?
    var fullSize: CGSize = .zero
    var transform = ViewTransform(center: .zero, scale: 1, rotation: 0, size: .zero)
    var split: PaneSplit?
}

struct PaneSplit {
    /// Shown on the leading (left or top) side of the divider.
    var before: CIImage
    /// Divider position, 0…1 across (left/right) or down (top/bottom) the pane.
    var fraction: CGFloat
    var leftRight: Bool
}

/// One Metal device, queue and Core Image context for every pane (Survey can show dozens).
@MainActor enum PaneGPU {
    static let device = MTLCreateSystemDefaultDevice()!
    static let queue = device.makeCommandQueue()!
    static let context = CIContext(mtlDevice: device, options: [.cacheIntermediates: true, .workingFormat: CIFormat.RGBAh])
    static let backdrop = CIImage(color: CIColor(red: 0.09, green: 0.09, blue: 0.1))
    static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// The frame in Core Image space (bottom-up); `ds` = drawable size in pixels.
    static func compose(_ f: PaneFrame, drawableSize ds: CGSize, backing: CGFloat) -> CIImage {
        let bounds = CGRect(origin: .zero, size: ds)
        var out = backdrop.cropped(to: bounds)
        // proxy pixels → output pixels → view points → drawable pixels (CI is y-up, so the turn flips)
        func place(_ image: CIImage) -> CIImage? {
            guard image.extent.width > 0, f.fullSize.width > 0 else { return nil }
            let k = f.fullSize.width / image.extent.width
            let s = f.transform.scale * k * backing
            let w = image.extent.width * s, h = image.extent.height * s
            let cx = f.transform.center.x * backing, cy = ds.height - f.transform.center.y * backing
            let t = CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)
                .concatenating(CGAffineTransform(scaleX: s, y: s))
                .concatenating(CGAffineTransform(translationX: -w / 2, y: -h / 2))
                .concatenating(CGAffineTransform(rotationAngle: -f.transform.rotation))
                .concatenating(CGAffineTransform(translationX: cx, y: cy))
            return image.transformed(by: t)
        }
        if let img = f.image, let placed = place(img) { out = placed.composited(over: out) }
        if let s = f.split, let before = place(s.before) {
            let clip = s.leftRight
                ? CGRect(x: 0, y: 0, width: (ds.width * s.fraction).rounded(), height: ds.height)
                : CGRect(x: 0, y: (ds.height * (1 - s.fraction)).rounded(), width: ds.width, height: ds.height)
            out = before.composited(over: backdrop).cropped(to: clip).composited(over: out)
        }
        return out.cropped(to: bounds)
    }
}

/// A pane's Metal view. Scroll and pinch come here (the main canvas's trackpad handling only
/// looks for the Loupe preview); clicks and drags fall through to the SwiftUI gestures above it.
final class PaneNSView: NSView, MTKViewDelegate {
    let mtk = MTKView(frame: .zero, device: PaneGPU.device)
    private let capture = PaneCaptureView()
    var frameData = PaneFrame()
    var onScroll: ((NSEvent, CGPoint) -> Void)?
    var onMagnify: ((NSEvent, CGPoint) -> Void)?
    private var drawQueued = false
    /// The last update has been drawn: MTKView's own turn would draw it again.
    private var drawn = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        mtk.delegate = self
        mtk.framebufferOnly = false
        mtk.isPaused = true
        mtk.enableSetNeedsDisplay = true
        mtk.colorPixelFormat = .bgra8Unorm
        mtk.clearColor = MTLClearColor(red: 0.09, green: 0.09, blue: 0.1, alpha: 1)
        (mtk.layer as? CAMetalLayer)?.colorspace = PaneGPU.displayP3
        for v in [mtk, capture] as [NSView] {
            v.frame = bounds
            v.autoresizingMask = [.width, .height]
            addSubview(v)
        }
        capture.pane = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    /// The whole pane answers hit tests, so scroll and magnify events land here.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func scrollWheel(with e: NSEvent) {
        if let onScroll { onScroll(e, convert(e.locationInWindow, from: nil)) } else { super.scrollWheel(with: e) }
    }

    override func magnify(with e: NSEvent) {
        if let onMagnify { onMagnify(e, convert(e.locationInWindow, from: nil)) } else { super.magnify(with: e) }
    }

    func redraw() {
        drawn = false
        mtk.needsDisplay = true
        // like MetalPreview: a view updated before it reached a window can miss needsDisplay
        guard !drawQueued else { return }
        drawQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.drawQueued = false
            if !self.drawn, self.mtk.window != nil, self.mtk.drawableSize.width > 0 { self.mtk.draw() }
        }
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        MainActor.assumeIsolated { drawn = false; view.needsDisplay = true }
    }

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            guard !drawn, let drawable = view.currentDrawable, let cb = PaneGPU.queue.makeCommandBuffer() else { return }
            drawn = true
            let ds = view.drawableSize
            let backing = view.bounds.width > 0 ? ds.width / view.bounds.width : 2
            let out = PaneGPU.compose(frameData, drawableSize: ds, backing: backing)
            PaneGPU.context.render(out, to: drawable.texture, commandBuffer: cb, bounds: CGRect(origin: .zero, size: ds),
                                   colorSpace: PaneGPU.displayP3)
            cb.present(drawable)
            cb.commit()
        }
    }
}

/// Clear on screen (Metal shows the photo). Window snapshots (`cacheDisplay`, used by the
/// harness's --snapshot) can't see Metal content, so when one is taken this draws the pane's
/// frame itself.
private final class PaneCaptureView: NSView {
    weak var pane: PaneNSView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.isOpaque = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        // On screen AppKit draws layers through a non-bitmap context (Metal shows the photo there);
        // cacheDisplay draws into a bitmap of the window, which is the only time to paint the frame.
        guard let ctx = NSGraphicsContext.current?.cgContext, ctx.width > 0 else { return }
        guard let pane, bounds.width > 0, bounds.height > 0 else { return }
        let backing = window?.backingScaleFactor ?? 2
        let ds = CGSize(width: (bounds.width * backing).rounded(), height: (bounds.height * backing).rounded())
        let frame = PaneGPU.compose(pane.frameData, drawableSize: ds, backing: backing)
        guard let cg = PaneGPU.context.createCGImage(frame, from: CGRect(origin: .zero, size: ds), format: .RGBA8,
                                                      colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { return }
        ctx.draw(cg, in: bounds)
    }
}

/// SwiftUI wrapper for one pane.
struct PaneMetalView: NSViewRepresentable {
    var frame: PaneFrame
    var onScroll: ((NSEvent, CGPoint) -> Void)?
    var onMagnify: ((NSEvent, CGPoint) -> Void)?

    func makeNSView(context: Context) -> PaneNSView { PaneNSView(frame: .zero) }

    func updateNSView(_ v: PaneNSView, context: Context) {
        v.frameData = frame
        v.onScroll = onScroll
        v.onMagnify = onMagnify
        v.redraw()
    }
}
