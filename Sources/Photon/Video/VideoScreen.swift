import AVFoundation
import AppKit
import CoreImage
import PhotonCore
import QuartzCore
import SwiftUI

/// Where a clip is drawn in the Loupe: takes the player's frames as they come due, develops them with
/// the clip's settings and shows them, on a thread of its own, so a busy window never holds a frame up.
final class VideoScreen: @unchecked Sendable {
    let layer = CAMetalLayer()

    /// What it did since playing began.
    struct Counts {
        var shown = 0, dropped = 0
        /// Seconds: from Play to the first frame; drawing the slowest frame and all of them; the longest wait for the display.
        var started = 0.0, slowest = 0.0, total = 0.0, waited = 0.0
    }

    private struct State {
        var playback: VideoPlayback?
        var output: AVPlayerItemVideoOutput?
        var settings = EditSettings()
        var size = CGSize.zero
        var background = CIColor(red: 0.09, green: 0.09, blue: 0.1)
        var playing = false
        var changed = false
    }

    private let lock = NSLock()
    private var state = State()
    private var tally = Counts()
    private var frame: CVPixelBuffer?
    private var frameTime = -1.0
    private var lastCounted: Double?
    private var playedAt = 0.0
    private let queue = DispatchQueue(label: "photon.video.screen", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private let context = CIContext(mtlDevice: PreviewContext.device, options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh, .name: "video"])
    private lazy var commands = PreviewContext.device.makeCommandQueue()!
    /// The time of each new frame shown, on the main thread.
    @MainActor var onFrame: ((Double) -> Void)?

    init() {
        layer.device = PreviewContext.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        layer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        layer.isOpaque = true
    }

    func open(_ p: VideoPlayback, _ output: AVPlayerItemVideoOutput, settings: EditSettings) {
        lock.withLock { state.playback = p; state.output = output; state.settings = settings; state.playing = false; frame = nil; frameTime = -1; lastCounted = nil; tally = Counts() }
        run(every: 1.0 / 30)
    }

    func close() {
        timer?.cancel(); timer = nil
        lock.withLock { state.playback = nil; state.output = nil; frame = nil; frameTime = -1; state.changed = true }
        queue.async { [self] in draw() }
    }

    /// Looks for a new frame this often: well above the clip's own rate while it plays.
    private func run(every s: Double) {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: s, leeway: .milliseconds(s < 0.02 ? 1 : 10))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    func set(playing: Bool) {
        lock.withLock { state.playing = playing; lastCounted = nil; if playing { tally = Counts(); playedAt = CACurrentMediaTime() } }
        if lock.withLock({ state.playback != nil }) { run(every: playing ? 1.0 / 120 : 1.0 / 30) }
    }

    func set(_ e: EditSettings) { lock.withLock { if state.settings != e { state.settings = e; state.changed = true } } }
    func set(background c: (r: Double, g: Double, b: Double)) {
        let c = CIColor(red: c.r, green: c.g, blue: c.b)
        lock.withLock { if state.background != c { state.background = c; state.changed = true } }
    }

    @MainActor func resize(_ size: CGSize, scale: CGFloat) {
        let px = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        layer.contentsScale = scale
        guard lock.withLock({ state.size != px }) else { return }
        layer.drawableSize = px
        lock.withLock { state.size = px; state.changed = true }
    }

    var counts: Counts { lock.withLock { tally } }

    private func tick() {
        let (out, playing) = lock.withLock { (state.output, state.playing) }
        if let out {
            let t = out.itemTime(forHostTime: CACurrentMediaTime())
            if out.hasNewPixelBuffer(forItemTime: t) {
                var at = CMTime.invalid
                if let pb = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: &at) {
                    let s = at.isNumeric ? at.seconds : t.seconds
                    lock.withLock {
                        if playing, let p = state.playback {
                            if let last = lastCounted, s > last, p.info.frameRate > 0 { tally.dropped += max(0, Int(((s - last) * p.info.frameRate).rounded()) - 1) }
                            if lastCounted == nil { tally.started = CACurrentMediaTime() - playedAt }
                            lastCounted = s
                            tally.shown += 1
                        }
                        frame = pb; frameTime = s; state.changed = true
                    }
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.onFrame?(s) } }
                }
            }
        }
        if lock.withLock({ state.changed }) { draw() }
    }

    /// The clip in a view of `size` pixels, fitted.
    private func picture(_ s: State, _ pb: CVPixelBuffer?, size: CGSize) -> CIImage {
        let all = CGRect(origin: .zero, size: size)
        let back = CIImage(color: s.background).cropped(to: all)
        guard let pb, let p = s.playback, p.info.size.width > 0, p.info.size.height > 0 else { return back }
        let k = min(size.width / p.info.size.width, size.height / p.info.size.height)
        let w = p.info.size.width * k, h = p.info.size.height * k
        let img = p.developed(pb, s.settings, maxDimension: min(max(w, h).rounded(.up), max(p.info.size.width, p.info.size.height)))
        guard img.extent.width > 0, img.extent.height > 0 else { return back }
        return img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY)
            .concatenating(CGAffineTransform(scaleX: w / img.extent.width, y: h / img.extent.height))
            .concatenating(CGAffineTransform(translationX: ((size.width - w) / 2).rounded(), y: ((size.height - h) / 2).rounded())))
            .composited(over: back).cropped(to: all)
    }

    private func draw() {
        let (s, pb) = lock.withLock { () -> (State, CVPixelBuffer?) in state.changed = false; return (state, frame) }
        guard s.size.width > 1, s.size.height > 1 else { return }
        autoreleasepool {
            let asked = CACurrentMediaTime()
            guard let drawable = layer.nextDrawable(), let cb = commands.makeCommandBuffer() else { return }
            let from = CACurrentMediaTime()
            context.render(picture(s, pb, size: s.size), to: drawable.texture, commandBuffer: cb, bounds: CGRect(origin: .zero, size: CGSize(width: drawable.texture.width, height: drawable.texture.height)),
                           colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
            cb.present(drawable)
            cb.commit()
            if s.playing { let d = CACurrentMediaTime() - from; lock.withLock { tally.slowest = max(tally.slowest, d); tally.total += d; tally.waited = max(tally.waited, from - asked) } }
        }
    }

    /// What it shows now, for the harness's pictures.
    func snapshot(size: CGSize) -> CIImage {
        let (s, pb) = lock.withLock { (state, frame) }
        return picture(s, pb, size: size)
    }
}

/// The view the clip is drawn in.
struct VideoScreenView: NSViewRepresentable {
    let screen: VideoScreen
    let settings: EditSettings
    let background: (r: Double, g: Double, b: Double)
    let model: LibraryModel

    final class Host: NSView {
        let screen: VideoScreen
        weak var model: LibraryModel?
        init(_ s: VideoScreen) { screen = s; super.init(frame: .zero); wantsLayer = true; layerContentsRedrawPolicy = .never }
        required init?(coder: NSCoder) { nil }
        override func makeBackingLayer() -> CALayer { screen.layer }
        override func layout() { super.layout(); fit() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); fit() }
        override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); fit() }
        private func fit() { screen.resize(bounds.size, scale: window?.backingScaleFactor ?? 2) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { LRSystem.harness }
        override func menu(for event: NSEvent) -> NSMenu? {
            guard let model, let cur = model.current else { return nil }
            return LRMenuNS.menu(LRContextMenu.photo(model, cur, place: .loupe))
        }
    }

    /// The live one, for the harness's snapshots.
    @MainActor static weak var current: Host?

    func makeNSView(context: Context) -> Host { let v = Host(screen); v.model = model; Self.current = v; return v }
    func updateNSView(_ v: Host, context: Context) { screen.set(background: background); screen.set(settings) }
}
