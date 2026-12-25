import AppKit
import PhotonCore
import QuartzCore

/// --perf-brush [WxH]: how smooth painting and moving around in Compose are (docs/performance.md).
/// Real mouse events go to the canvas 120 times a second, as a fast mouse or trackpad sends them;
/// each one is timed until the window is drawn, and the canvas's own renders are counted.
/// --perf-brush-only a,b: only those phases.
/// --perf-brush-gray, --perf-brush-cmyk, --perf-brush-lab: in a document of that mode instead of RGB.
@MainActor enum PerfBrush {
    static func run(_ s: DocumentSession, spec: String?, photos: [URL]) async {
        // a hidden window's app is put to sleep between events: not what's measured
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "timing")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let dims = (spec ?? "").split(separator: "x").compactMap { Int($0) }
        func has(_ mode: String) -> Bool { CommandLine.arguments.contains("--perf-brush-\(mode)") }
        let space: DocColorSpace = has("gray") ? .grayGamma22 : has("cmyk") ? .workingCMYK : has("lab") ? .lab : .sRGB
        s.newDocument(width: dims.first ?? 6000, height: dims.count > 1 ? dims[1] : 4000, ppi: 300, background: .white, color: RGB(1, 1, 1),
                      colorSpace: space, bitDepth: 8)
        guard let d = s.active else { return }
        if let p = photos.first { s.place([p], into: d, at: nil) }
        d.newAdjustmentLayer(.curves)
        let curves = d.activeLayerID
        d.newPixelLayer()
        let pixels = d.activeLayerID
        PerfHarness.flush()
        _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
        guard let v = DocCanvasNSView.live.allObjects.first(where: { $0.doc === d && $0.window != nil }) else { print("perf: no canvas"); return }
        CanvasClock.shared.watch()
        s.foreground = RGB(0.1, 0.3, 0.9)
        s.brushHardness = 50; s.brushOpacity = 100; s.brushFlow = 100

        s.tool = .brush
        s.brushSize = 120
        await stroke("brush-hover", v, d, s, press: false)
        s.brushSize = 2500                                    // too big for a cursor: the ring is drawn over the canvas
        await stroke("brush-hover-big", v, d, s, press: false)
        s.brushSize = 120
        await stroke("brush-stroke", v, d, s)
        s.brushSize = 600
        await stroke("brush-stroke-big", v, d, s)
        // a sampled tip whose every dab is its own size, angle, place and flow
        for (size, name) in [(120.0, "brush-sampled"), (600.0, "brush-sampled-big")] where wanted(name) {
            Brushes.shared.choose(dynamic(size), remember: false)
            await stroke(name, v, d, s)
        }
        for (preset, name) in [("Chalk", "brush-chalk"), ("Watercolor", "brush-watercolor")] where wanted(name) {
            Brushes.shared.choose(BrushSheet.standard.named(preset)!, remember: false)
            s.brushSize = 120
            await stroke(name, v, d, s)
        }
        Brushes.shared.reset()
        s.brushHardness = 50; PaintSettings.shared.spacing = 10
        d.setZoom(1); PerfHarness.flush()
        _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
        s.brushSize = 120
        await stroke("brush-stroke-100pct", v, d, s)
        d.fitOnScreen(); PerfHarness.flush()
        _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
        // on the Background itself: twice, the first turns its plain colour into pixels
        if wanted("background-stroke"), let bg = d.document.layers.first, bg.isBackground {
            d.selectedLayerIDs = [bg.id]
            await stroke("background-stroke", v, d, s)
            await stroke("background-stroke", v, d, s)
            print("perf-note: painted \(d.activeLayer?.name ?? "-"), \(d.document.layers.count) layers")
            if let pixels { d.selectedLayerIDs = [pixels] }
        }
        s.tool = .eraser
        await stroke("eraser-stroke", v, d, s)
        if wanted("background-eraser"), let photo = d.document.layers.last(where: { if case .image = $0.content { true } else { false } })?.id {
            d.selectedLayerIDs = [photo]
            s.tool = .backgroundEraser; s.brushSize = 300
            await stroke("background-eraser", v, d, s)
            GreysWork.shared.land(); d.undo()
            s.brushSize = 120
            if let pixels { d.selectedLayerIDs = [pixels] }
        }
        s.tool = .brush
        if let curves { d.selectedLayerIDs = [curves]; d.targetsMask = true }
        s.foreground = RGB(0, 0, 0)
        await stroke("mask-stroke", v, d, s)
        if let pixels { d.selectedLayerIDs = [pixels]; d.targetsMask = false }
        // only Red selected, then an alpha channel (the Channels panel)
        if wanted("red-stroke") {
            d.clickChannel(.color(.red))
            await stroke("red-stroke", v, d, s)
        }
        if ["alpha-stroke", "alpha-dodge", "alpha-blur", "alpha-smudge", "alpha-move"].contains(where: wanted) {
            d.newChannel(name: "Alpha")
            s.foreground = .white
            await stroke("alpha-stroke", v, d, s)
            // the tools that change what the channel holds
            for (t, name) in [(PSTool.dodge, "alpha-dodge"), (.blur, "alpha-blur"), (.smudge, "alpha-smudge"), (.move, "alpha-move")] where wanted(name) {
                s.tool = t
                await stroke(name, v, d, s)
            }
            s.tool = .brush
        }
        d.clickChannel(.composite)
        s.brushSize = 300
        // the photo's own layer mask, with the tools that change what a mask holds
        if ["mask-burn", "mask-blur", "mask-smudge", "mask-clone", "mask-history"].contains(where: wanted), let id = d.document.layers.last(where: { if case .image = $0.content { true } else { false } })?.id {
            d.change(label: "Mask") { $0.update(id) { $0.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(VectorPath.rectangle(CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.8))))])) } }
            d.select([id]); d.targetsMask = true
            d.historyBrushSource = DocumentModel.BrushSource(label: "Mask", document: d.document, snapshotID: nil)
            for (t, name) in [(PSTool.burn, "mask-burn"), (.blur, "mask-blur"), (.smudge, "mask-smudge"), (.cloneStamp, "mask-clone"), (.historyBrush, "mask-history")] where wanted(name) {
                s.tool = t
                CloneSources.shared.set(CGPoint(x: CGFloat(d.document.canvas.width) / 2, y: CGFloat(d.document.canvas.height) / 2), in: d)
                let n = MaskPreview.shared.draws
                await stroke(name, v, d, s)
                for _ in 0..<200 where d.undoLabel != (t == .historyBrush ? "History Brush" : t.label) { try? await Task.sleep(for: .milliseconds(20)) }
                print("perf-note: \(name) drew the mask \(MaskPreview.shared.draws - n) times, step \(d.undoLabel ?? "-")")
            }
            d.targetsMask = false
            d.historyBrushSource = nil
            if let pixels { d.selectedLayerIDs = [pixels] }       // Blur on the photo would ask whether to rasterize it, and wait
        }
        for (t, name) in [(PSTool.blur, "blur-stroke"), (.smudge, "smudge-stroke"), (.cloneStamp, "clone-stroke"), (.move, "move-layer"), (.rectMarquee, "marquee-drag"), (.lasso, "lasso-drag")] {
            s.tool = t
            if t == .cloneStamp { CloneSources.shared.set(CGPoint(x: CGFloat(d.document.canvas.width) / 2, y: CGFloat(d.document.canvas.height) / 2), in: d) }
            // the layer the photo is in, with nothing locked
            if t == .move, let id = d.document.layers.last(where: { if case .image = $0.content { true } else { false } })?.id { d.selectedLayerIDs = [id] }
            if t == .move { print("perf-note: moving \(d.document.movableLayers(for: d.selectedLayerIDs).count) of \(d.selectedLayerIDs.compactMap { d.document.layer($0)?.name })") }
            await stroke(name, v, d, s)
            d.selection = nil
        }
        // the photo in Free Transform: dragged, then the layer's opacity and an adjustment's slider
        // the way Layers and Properties set them
        if let photo = d.document.layers.last(where: { if case .image = $0.content { true } else { false } })?.id {
            d.selectedLayerIDs = [photo]
            s.tool = .move
            if wanted("transform-drag") {
                d.beginFreeTransform()
                await stroke("transform-drag", v, d, s)
                d.cancelTransform()
            }
            d.beginGesture(label: "Opacity"); PanelsWait.isOn = true
            await steps("opacity-slider", d) { t in d.live { $0.update(photo) { $0.opacity = 0.2 + 0.8 * t } } }
            PanelsWait.isOn = false; d.endGesture()
        }
        if let curves {
            d.selectedLayerIDs = [curves]
            d.beginGesture(label: "Brightness"); PanelsWait.isOn = true
            await steps("adjustment-slider", d) { t in
                d.live { $0.update(curves) { l in
                    var b = BrightnessContrast(); b.brightness = 100 * t; l.content = .adjustment(.brightnessContrast(b))
                } }
            }
            PanelsWait.isOn = false; d.endGesture()
        }
        let middle = CGPoint(x: v.bounds.midX, y: v.bounds.midY)
        // Crop: turned from outside a corner, then the picture moved under the box
        if wanted("crop-rotate") || wanted("crop-move") {
            s.tool = .crop; PerfHarness.flush()
            let c = d.mapping.toView(CGPoint(x: Double(d.document.canvas.width), y: 0))
            let r = hypot(c.x - middle.x, c.y - middle.y) + 25, a0 = atan2(c.y - middle.y, c.x - middle.x)
            await stroke("crop-rotate", v, d, s) { t in
                let a = a0 + sin(t * 4 * .pi) * 0.4
                return CGPoint(x: middle.x + cos(a) * r, y: middle.y + sin(a) * r)
            }
            if !d.isCropping { d.setCropAngle(8) }
            await stroke("crop-move", v, d, s) { t in CGPoint(x: middle.x + sin(t * 4 * .pi) * 60, y: middle.y + sin(t * 6 * .pi) * 40) }
            d.cancelCrop()
            s.tool = .move
        }
        await steps("zoom-pinch", d) { t in d.zoom(by: t < 0.5 ? 1.02 : 1 / 1.02, anchor: middle) }
        d.setZoom(1); PerfHarness.flush()
        _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
        await steps("scroll-100pct", d) { t in d.panBy(t < 0.5 ? 14 : -14, t < 0.5 ? 9 : -9) }
        s.tool = .brush
        await steps("brush-size", d) { t in s.brushSize = 20 + 400 * t }
        d.fitOnScreen()
        s.tool = .hand
        d.setZoom(1); PerfHarness.flush()
        _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
        await stroke("hand-pan-100pct", v, d, s)
        d.fitOnScreen()
    }

    private static func wanted(_ name: String) -> Bool {
        guard let i = CommandLine.arguments.firstIndex(of: "--perf-brush-only"), i + 1 < CommandLine.arguments.count else { return true }
        return CommandLine.arguments[i + 1].split(separator: ",").contains { name == $0 }
    }

    /// Two seconds of a slider or a gesture at 120 steps a second; `t` goes from 0 to 1 and back.
    private static func steps(_ name: String, _ d: DocumentModel, _ body: (Double) -> Void) async {
        guard wanted(name) else { return }
        PerfHarness.flush()
        try? await Task.sleep(for: .milliseconds(300))
        var work: [Double] = []
        CanvasClock.shared.shows = 0
        await PerfHarness.phase(name) {
            let n = 240, t0 = CACurrentMediaTime()
            var i = 1
            while i < n {
                let due = t0 + Double(i) / 120, now = CACurrentMediaTime()
                if now < due { try? await Task.sleep(for: .seconds(due - now)) } else { await Task.yield() }
                i = max(i, min(n - 1, Int((CACurrentMediaTime() - t0) * 120)))
                let t = CACurrentMediaTime(), x = Double(i) / Double(n)
                body(x < 0.5 ? 2 * x : 2 - 2 * x)
                PerfHarness.flush()
                work.append((CACurrentMediaTime() - t) * 1000)
                i += 1
            }
            let seconds = CACurrentMediaTime() - t0
            var out = PerfHarness.stats(work).reduce(into: [String: Any]()) { $0["event_" + $1.key] = $1.value }
            out["missedFrames120"] = work.filter { $0 > 8.3 }.count
            out["eventsPerSecond"] = Double(work.count) / seconds
            out["canvasRendersPerSecond"] = Double(CanvasClock.shared.shows) / seconds
            return out
        }
        _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
    }

    /// Two loops round the middle of the view in two seconds, or along `path` (0…1).
    /// A sampled tip with Shape Dynamics, Scattering and Transfer.
    private static func dynamic(_ size: Double) -> BrushPreset {
        var b = BrushSettings(tip: BrushTip(diameter: size, spacing: 0.15, sample: BuiltInBrushTip.grit.image.id))
        var shape = ShapeDynamics(); shape.size = BrushDynamic(jitter: 0.5, control: .penPressure, minimum: 0.2); shape.angle.jitter = 1; b.shape = shape
        b.scatter = BrushScatter(0.6, bothAxes: true, count: 2)
        var t = BrushTransfer(); t.opacity.jitter = 0.3; t.flow = BrushDynamic(jitter: 0.3, control: .penPressure); b.transfer = t
        return BrushPreset("Dynamic", b)
    }

    private static func stroke(_ name: String, _ v: DocCanvasNSView, _ d: DocumentModel, _ s: DocumentSession, press: Bool = true,
                               path: ((Double) -> CGPoint)? = nil) async {
        guard let w = v.window else { return }
        guard wanted(name) else { return }
        let n = 240, b = v.bounds
        func event(_ type: NSEvent.EventType, _ i: Int) -> NSEvent? {
            let a = Double(i) / Double(n) * 4 * .pi
            let p = path?(Double(i) / Double(n)) ?? CGPoint(x: b.midX + cos(a) * b.width * 0.3, y: b.midY + sin(a * 1.5) * b.height * 0.3)
            return NSEvent.mouseEvent(with: type, location: v.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: i, clickCount: 1, pressure: 1)
        }
        // the first use of a size builds its cursor and so on: not what's measured
        if let e = event(.mouseMoved, 0) { v.mouseMoved(with: e) }
        PerfHarness.flush()
        try? await Task.sleep(for: .milliseconds(300))
        var work: [Double] = [], release: [String: Any] = [:]
        CanvasClock.shared.shows = 0
        ChannelsPicture.draws = 0
        await PerfHarness.phase(name, extra: ["brush": Int(s.brushSize)]) {
            if press, let e = event(.leftMouseDown, 0) {
                let t = CACurrentMediaTime()
                v.mouseDown(with: e); PerfHarness.flush()
                release["downMs"] = (CACurrentMediaTime() - t) * 1000
            }
            let t0 = CACurrentMediaTime()
            var i = 1
            // as the system does: events that came while the app was busy are joined into one
            while i < n {
                let due = t0 + Double(i) / 120
                let now = CACurrentMediaTime()
                // always give the main queue its turn, as the run loop does between events
                if now < due { try? await Task.sleep(for: .seconds(due - now)) } else { await Task.yield() }
                i = max(i, min(n - 1, Int((CACurrentMediaTime() - t0) * 120)))
                let t = CACurrentMediaTime()
                if let e = event(press ? .leftMouseDragged : .mouseMoved, i) { if press { v.mouseDragged(with: e) } else { v.mouseMoved(with: e) } }
                PerfHarness.flush()
                work.append((CACurrentMediaTime() - t) * 1000)
                i += 1
            }
            let seconds = CACurrentMediaTime() - t0
            let shows = CanvasClock.shared.shows, channels = ChannelsPicture.draws
            if press, let e = event(.leftMouseUp, n) {
                let t = CACurrentMediaTime()
                v.mouseUp(with: e); PerfHarness.flush()
                release["upMs"] = (CACurrentMediaTime() - t) * 1000
                release["upShownMs"] = await CanvasClock.shared.waitForRender(of: d, since: t, settle: true)
            }
            var out = PerfHarness.stats(work).reduce(into: [String: Any]()) { $0["event_" + $1.key] = $1.value }
            out["missedFrames120"] = work.filter { $0 > 8.3 }.count
            out["eventsPerSecond"] = Double(work.count) / seconds
            out["canvasRendersPerSecond"] = Double(shows) / seconds
            if channels > 0 { out["channelDrawsPerSecond"] = Double(channels) / seconds }
            return out.merging(release) { a, _ in a }
        }
    }
}
