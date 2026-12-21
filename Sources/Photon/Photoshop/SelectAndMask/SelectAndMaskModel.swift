import AppKit
import CoreImage
import Observation
import PhotonCore

// Owner: select-and-mask agent. Photoshop's Select and Mask workspace: a mode that takes over the
// Photoshop window (its own tool strip, canvas and Properties) to refine the selection, or a
// layer mask when opened from the mask's Properties. Select ▸ Select and Mask… (⌥⌘R).
//
// Everything interactive runs on a copy of the picture and the matte at ≤ 2048 px; the engine is
// PhotonCore's `RefineEdge`. OK recomputes at full raster size (≤ 4096 px, like frozen selections)
// off the main thread, with progress, then writes the output (selection, layer mask, new layer…)
// as one History step.

/// The workspace's view modes (F cycles them; each has Photoshop's key).
enum SMViewMode: String, CaseIterable, Identifiable {
    case onionSkin, marchingAnts, overlay, onBlack, onWhite, blackWhite, onLayers
    var id: String { rawValue }

    var label: String {
        switch self {
        case .onionSkin: "Onion Skin"
        case .marchingAnts: "Marching Ants"
        case .overlay: "Overlay"
        case .onBlack: "On Black"
        case .onWhite: "On White"
        case .blackWhite: "Black & White"
        case .onLayers: "On Layers"
        }
    }

    var key: Character {
        switch self {
        case .onionSkin: "o"
        case .marchingAnts: "m"
        case .overlay: "v"
        case .onBlack: "a"
        case .onWhite: "t"
        case .blackWhite: "k"
        case .onLayers: "y"
        }
    }

    /// The slider under the view menu ("Transparency" for Onion Skin), nil when the mode has none.
    var amountTitle: String? {
        switch self {
        case .onionSkin: "Transparency"
        case .overlay, .onBlack, .onWhite, .onLayers: "Opacity"
        case .marchingAnts, .blackWhite: nil
        }
    }

    var defaultAmount: Double {
        switch self {
        case .onionSkin, .overlay: 50
        case .onBlack, .onWhite: 75
        default: 100
        }
    }
}

/// The workspace's tools (its own strip, Photoshop's keys).
enum SMTool: String, CaseIterable, Identifiable {
    case quickSelection, refineEdge, brush, objectSelection, lasso, hand, zoom
    var id: String { rawValue }

    var label: String {
        switch self {
        case .quickSelection: "Quick Selection Tool"
        case .refineEdge: "Refine Edge Brush Tool"
        case .brush: "Brush Tool"
        case .objectSelection: "Object Selection Tool"
        case .lasso: "Lasso Tool"
        case .hand: "Hand Tool"
        case .zoom: "Zoom Tool"
        }
    }

    var symbol: String {
        switch self {
        case .quickSelection: "wand.and.stars"
        case .refineEdge: "paintbrush.pointed"
        case .brush: "paintbrush"
        case .objectSelection: "person.crop.rectangle"
        case .lasso: "lasso"
        case .hand: "hand.raised"
        case .zoom: "magnifyingglass"
        }
    }

    var key: Character {
        switch self {
        case .quickSelection, .objectSelection: "w"
        case .refineEdge: "r"
        case .brush: "b"
        case .lasso: "l"
        case .hand: "h"
        case .zoom: "z"
        }
    }

    var hasBrush: Bool { self == .quickSelection || self == .refineEdge || self == .brush }
}

/// The open workspace, if any (one at a time, over the active document's window).
@MainActor @Observable
final class SelectAndMask {
    static let shared = SelectAndMask()
    var model: SelectAndMaskModel?

    static var isOpen: Bool { shared.model != nil }

    /// Opens the workspace on the selection, or on `maskOf`'s layer mask (from the mask's Properties).
    static func open(_ doc: DocumentModel?, maskOf layer: UUID? = nil) {
        guard let doc, shared.model == nil else { return }
        if doc.transformState.isActive { doc.commitTransform() }
        let m = SelectAndMaskModel(doc: doc, maskOf: layer)
        shared.model = m
        Task { await m.load() }
    }

    static func close() { shared.model = nil }
}

@MainActor @Observable
final class SelectAndMaskModel {
    enum Target: Equatable { case selection, mask(UUID) }

    let doc: DocumentModel
    let target: Target
    /// The layer the outputs act on (the mask's layer, else the active layer).
    let layerID: UUID?

    /// Interaction size: ≤ 2048 px.
    nonisolated static let workEdge: CGFloat = 2048
    private(set) var width = 0
    private(set) var height = 0
    /// Work px per canvas px.
    private(set) var k: CGFloat = 1
    var canvasSize: CGSize { doc.document.size }

    @ObservationIgnored private(set) var source: RGBABitmap?
    private(set) var sourceImage: CGImage?
    @ObservationIgnored private var sourceCI: CIImage?
    @ObservationIgnored private var underlayCI: CIImage?
    /// The input matte as it came in, the edited one, and what the Refine Edge Brush painted.
    @ObservationIgnored private(set) var initial = SelectionMatte(width: 1, height: 1)
    @ObservationIgnored private(set) var base = SelectionMatte(width: 1, height: 1)
    @ObservationIgnored private(set) var zone = SelectionMatte(width: 1, height: 1)
    /// The refined matte on screen, and the refinement area.
    @ObservationIgnored private(set) var result = SelectionMatte(width: 1, height: 1)
    @ObservationIgnored private(set) var band = SelectionMatte(width: 1, height: 1)
    private(set) var loaded = false

    // Properties
    var settings = RefineEdgeSettings() { didSet { if settings != oldValue { settingsChanged(oldValue) } } }
    var view: SMViewMode = .onionSkin { didSet { if view != oldValue { refreshPreview(); if view == .marchingAnts { updateAnts() } } } }
    var amounts: [SMViewMode: Double] = Dictionary(uniqueKeysWithValues: SMViewMode.allCases.map { ($0, $0.defaultAmount) })
    var overlayColor = RGB(1, 0, 0) { didSet { refreshPreview() } }
    var showEdge = false { didSet { refreshPreview() } }
    var showOriginal = false { didSet { refreshPreview(); if view == .marchingAnts { updateAnts() } } }
    var rememberSettings = UserDefaults.standard.bool(forKey: SelectAndMaskModel.rememberKey)

    // Tools
    var tool: SMTool = .quickSelection
    /// Add (+) or subtract (−) for the selection tools; the Refine Edge Brush expands or erases its area.
    var subtract = false
    /// Brush size, canvas px at 100%.
    var brushSize: Double = 40
    var brushHardness: Double = 100

    // Canvas view: nil = fit; view points per canvas px.
    var zoom: CGFloat?
    var pan = CGSize.zero
    var viewSize = CGSize.zero
    /// Pointer over the canvas (canvas px), for the brush outline.
    var hover: CGPoint?
    var spaceHand = false

    // Feedback
    private(set) var preview: CGImage?
    private(set) var ants: CGPath?
    var busy: String?
    var progress: Double?
    /// The stroke being drawn (canvas px): Refine Edge Brush trail, lasso outline, object box.
    var liveStroke: [CGPoint] = []
    var liveBox: CGRect?

    @ObservationIgnored private var undoStack: [(SelectionMatte, SelectionMatte)] = []
    @ObservationIgnored private var redoStack: [(SelectionMatte, SelectionMatte)] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private(set) var running = false
    @ObservationIgnored private(set) var pendingRefine = false
    @ObservationIgnored private var mattingCache: (key: String, m: RefineEdgeMatting)?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var quick: QuickSelection?
    @ObservationIgnored private var quickScale: CGFloat = 1
    @ObservationIgnored private var strokeStart: SelectionMatte?
    @ObservationIgnored private var lastDab: CGPoint?
    @ObservationIgnored private var lastLive = Date.distantPast
    @ObservationIgnored private var committing = false

    static let rememberKey = "SelectAndMask.remember"
    static let settingsKey = "SelectAndMask.settings"
    /// Blends in gamma-encoded sRGB, as Photoshop's view modes do (75 % on black looks 75 % dark).
    nonisolated(unsafe) static let context = CIContext(options: [.cacheIntermediates: false,
                                                                 .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

    init(doc: DocumentModel, maskOf layer: UUID?) {
        self.doc = doc
        if let layer, doc.document.layer(layer)?.mask != nil {
            target = .mask(layer)
            layerID = layer
        } else {
            target = .selection
            layerID = doc.activeLayerID
        }
        if rememberSettings, let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let s = try? JSONDecoder().decode(RefineEdgeSettings.self, from: data) {
            settings = s
        }
        if target != .selection, !rememberSettings { settings.output = .layerMask }
    }

    var title: String {
        switch target {
        case .selection: "Select and Mask"
        case .mask(let id): "Select and Mask: \(doc.document.layer(id)?.name ?? "Layer") mask"
        }
    }

    // MARK: Loading

    /// Renders the picture and the matte at the working size (off the main thread).
    func load() async {
        busy = "Loading"
        let d = doc.document, r = doc.renderer, pkg = doc.package, target = self.target, sel = doc.selection
        let s = RefineEdgeDocument.size(d.canvas, maxEdge: Self.workEdge)
        let sourceLayer: UUID? = if case .mask(let id) = target { id } else { nil }
        let below = underlayLayers(d)
        let loaded = await Task.detached(priority: .userInitiated) { () -> (RGBABitmap, SelectionMatte, CIImage?) in
            let src = RefineEdgeDocument.source(layer: sourceLayer, in: d, renderer: r, maxEdge: Self.workEdge)
            let m: SelectionMatte
            if case .mask(let id) = target {
                m = RefineEdgeDocument.matte(maskOf: id, in: d, renderer: r, width: s.width, height: s.height) ?? SelectionMatte(width: s.width, height: s.height)
            } else {
                m = RefineEdgeDocument.matte(selection: sel, package: pkg, width: s.width, height: s.height)
            }
            var under: CIImage?
            if let below, !below.isEmpty {
                let rect = CGRect(x: 0, y: 0, width: s.width, height: s.height)
                let img = r.render(d, layers: below, scale: s.scale).cropped(to: rect)
                if let cg = Self.context.createCGImage(img, from: rect, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) {
                    under = CIImage(cgImage: cg)
                }
            }
            return (src, m, under)
        }.value
        let (src, m, under) = loaded
        width = src.width; height = src.height; k = s.scale
        source = src
        sourceImage = RefineEdgeDocument.cgImage(src)
        sourceCI = sourceImage.map { CIImage(cgImage: $0) }
        underlayCI = under
        initial = m; base = m; result = m
        zone = SelectionMatte(width: width, height: height)
        band = zone
        self.loaded = true
        busy = nil
        refreshPreview()
        scheduleRefine()
        prepareQuickSelection()
    }

    /// On Layers shows the layers under the one being refined (nil: plain transparency).
    private func underlayLayers(_ d: PhotonDocument) -> Set<UUID>? {
        guard case .mask(let id) = target, let l = d.layer(id), RefineEdgeDocument.hasPixels(l) else { return nil }
        let order = DocumentLayerOps.displayOrder(d)
        guard let i = order.firstIndex(of: id) else { return nil }
        return Set(order[..<i]).subtracting(DocumentLayerOps.withDescendants([id], in: d))
    }

    // MARK: Refining

    private func settingsChanged(_ old: RefineEdgeSettings) {
        var s = settings.clamped
        // Decontaminate Colors writes pixels: Photoshop moves the output to a new layer
        if s.decontaminate, !s.output.allowsDecontaminate {
            // turned on: the output moves; an output that can't take it chosen: it turns off
            if old.decontaminate { s.decontaminate = false } else { s.output = .newLayerWithMask }
        }
        if s != settings { settings = s }
        var a = old, b = s
        a.output = .selection; b.output = .selection
        a.decontaminate = false; b.decontaminate = false
        a.decontaminateAmount = 0; b.decontaminateAmount = 0
        if a != b { scheduleRefine() }
    }

    /// Recomputes the matte from the current inputs (latest wins; one job at a time).
    func scheduleRefine() {
        guard loaded, let src = source else { return }
        if running { pendingRefine = true; return }
        running = true
        pendingRefine = false
        generation += 1
        let gen = generation
        let s = settings.clamped, k = Double(self.k)
        let base = self.base, zone = self.zone
        let key = "\(revision)|\(s.radius)|\(s.smartRadius)"
        let cached = mattingCache?.key == key ? mattingCache?.m : nil
        let hasZone = !zone.isEmpty
        Task {
            let (m, out) = await Task.detached(priority: .userInitiated) { () -> (RefineEdgeMatting, SelectionMatte) in
                let m = cached ?? RefineEdge.matting(image: src, matte: base, zone: hasZone ? zone : nil, radius: s.radius * k, smart: s.smartRadius)
                return (m, RefineEdge.globalRefinements(m.alpha, settings: s, scale: k))
            }.value
            self.running = false
            if gen == self.generation {
                self.mattingCache = (key, m)
                self.result = out
                self.band = m.band
                self.refreshPreview()
                if self.view == .marchingAnts { self.updateAnts() }
            }
            if self.pendingRefine { self.scheduleRefine() }
        }
    }

    /// The inputs changed (a tool stroke): forget the cached matting and refine again.
    private func inputsChanged() {
        revision += 1
        mattingCache = nil
        scheduleRefine()
    }

    // MARK: Preview

    /// Rebuilds the composited picture for the view mode.
    func refreshPreview() {
        guard loaded, let src = sourceCI else { return }
        preview = Self.compose(source: src, underlay: underlayCI, matte: shownMatte(), view: view,
                               amount: (amounts[view] ?? view.defaultAmount) / 100, color: overlayColor)
    }

    /// What the view shows: the refined matte (or the original with Show Original), limited to the
    /// refinement area with Show Edge.
    private func shownMatte() -> SelectionMatte {
        var m = showOriginal ? base : result
        if showEdge, !showOriginal, band.width == m.width, band.height == m.height {
            for i in m.values.indices { m.values[i] *= band.values[i] }
        }
        return m
    }

    nonisolated static func compose(source src: CIImage, underlay: CIImage?, matte: SelectionMatte, view: SMViewMode,
                                    amount: Double, color: RGB) -> CGImage? {
        let ext = src.extent
        guard let a = matte.ciImage()?.cropped(to: ext) else { return nil }
        func blend(_ fg: CIImage, _ bg: CIImage) -> CIImage {
            fg.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: bg, kCIInputMaskImageKey: a]).cropped(to: ext)
        }
        func tint(_ c: CIColor) -> CIImage { CIImage(color: c).cropped(to: ext).composited(over: src) }
        let out: CIImage
        switch view {
        case .onionSkin:
            let faded = src.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(1 - amount))])
            out = blend(src, faded)
        case .marchingAnts:
            out = src
        case .overlay:
            out = blend(src, tint(CIColor(red: color.r, green: color.g, blue: color.b, alpha: amount)))
        case .onBlack:
            out = blend(src, tint(CIColor(red: 0, green: 0, blue: 0, alpha: amount)))
        case .onWhite:
            out = blend(src, tint(CIColor(red: 1, green: 1, blue: 1, alpha: amount)))
        case .blackWhite:
            out = a
        case .onLayers:
            let under = (underlay ?? CIImage(color: .clear)).cropped(to: ext)
            let faded = under.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(amount))])
            out = blend(src, faded)
        }
        return context.createCGImage(out.cropped(to: ext), from: ext, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    /// The marching ants for the shown matte (canvas px), off the main thread.
    private func updateAnts() {
        let m = showOriginal ? base : result
        let s = 1 / k
        let gen = generation
        Task {
            let path = await Task.detached(priority: .utility) { () -> CGPath in
                let p = CGMutablePath()
                for line in DocumentSelection.contours(m.bitmap, threshold: 128, tolerance: 0.5) where line.count > 1 {
                    p.addLines(between: line.map { CGPoint(x: $0.x * s, y: $0.y * s) })
                    p.closeSubpath()
                }
                return p
            }.value
            if gen == self.generation { self.ants = path }
        }
    }

    // MARK: Editing the inputs (tools)

    private func pushUndo() {
        undoStack.append((base, zone))
        if undoStack.count > 30 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    var canUndo: Bool { !undoStack.isEmpty }

    func undo() {
        guard let (b, z) = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append((base, zone))
        base = b; zone = z
        result = b
        inputsChanged()
    }

    func redo() {
        guard let (b, z) = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append((base, zone))
        base = b; zone = z
        inputsChanged()
    }

    /// Replaces the edited matte (a whole-matte command), as one undo step.
    func setBase(_ m: SelectionMatte) {
        pushUndo()
        base = m
        result = m
        refreshPreview()
        inputsChanged()
    }

    /// Properties ▸ Invert / Clear Selection.
    func invert() { setBase(base.inverted()) }
    func clearSelection() { setBase(SelectionMatte(width: width, height: height)) }

    /// Resets the Properties (the reset arrow).
    func resetSettings() {
        let out = settings.output
        settings = RefineEdgeSettings()
        settings.output = out.allowsDecontaminate || target == .selection ? (target == .selection ? .selection : .layerMask) : out
        amounts = Dictionary(uniqueKeysWithValues: SMViewMode.allCases.map { ($0, $0.defaultAmount) })
        refreshPreview()
    }

    /// The working matte px for a canvas point.
    func work(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * k, y: p.y * k) }

    // Brush / Refine Edge Brush

    func brushBegan(at p: CGPoint, subtract sub: Bool) {
        pushUndo()
        lastDab = nil
        liveStroke = [p]
        brushDragged(to: p, subtract: sub)
    }

    func brushDragged(to p: CGPoint, subtract sub: Bool) {
        let r = max(0.5, brushSize / 2 * Double(k))
        let step = max(0.5, r * 0.25)
        let q = work(p)
        var dabs: [CGPoint] = []
        if let l = lastDab {
            let d = hypot(q.x - l.x, q.y - l.y)
            guard d >= step else { return }
            let n = Int((d / step).rounded(.up))
            for i in 1...n { let t = Double(i) / Double(n); dabs.append(CGPoint(x: l.x + (q.x - l.x) * t, y: l.y + (q.y - l.y) * t)) }
        } else {
            dabs = [q]
        }
        lastDab = q
        if tool == .refineEdge {
            liveStroke.append(p)
            for c in dabs { Self.dab(&zone, at: c, radius: r, hardness: 1, subtract: sub) }
        } else {
            for c in dabs {
                Self.dab(&base, at: c, radius: r, hardness: brushHardness / 100, subtract: sub)
                Self.dab(&result, at: c, radius: r, hardness: brushHardness / 100, subtract: sub)
            }
            if Date().timeIntervalSince(lastLive) > 0.06 { refreshPreview(); lastLive = Date() }
        }
    }

    func brushEnded() {
        liveStroke = []
        lastDab = nil
        inputsChanged()
    }

    /// One round dab into a matte: add (max) or subtract.
    static func dab(_ m: inout SelectionMatte, at c: CGPoint, radius r: Double, hardness: Double, subtract: Bool) {
        let x0 = max(0, Int((c.x - r).rounded(.down))), x1 = min(m.width - 1, Int((c.x + r).rounded(.up)))
        let y0 = max(0, Int((c.y - r).rounded(.down))), y1 = min(m.height - 1, Int((c.y + r).rounded(.up)))
        guard x0 <= x1, y0 <= y1 else { return }
        let inner = r * min(max(hardness, 0), 1)
        let w = m.width
        m.values.withUnsafeMutableBufferPointer { v in
            for y in y0...y1 {
                for x in x0...x1 {
                    let d = hypot(Double(x) + 0.5 - c.x, Double(y) + 0.5 - c.y)
                    var a: Double
                    if d <= inner { a = 1 } else if d >= r { a = max(0, 1 - (d - r)) } else {
                        let t = (d - inner) / max(1e-6, r - inner)
                        a = 1 - t * t * (3 - 2 * t)
                    }
                    guard a > 0 else { continue }
                    let i = y * w + x, f = Float(min(1, a))
                    v[i] = subtract ? v[i] * (1 - f) : max(v[i], f)
                }
            }
        }
    }

    // Quick Selection

    private func prepareQuickSelection() {
        guard let src = source else { return }
        Task {
            let (eng, s) = await Task.detached(priority: .utility) { () -> (QuickSelection, CGFloat) in
                let f = max(1, Int((CGFloat(max(src.width, src.height)) / 1024).rounded(.up)))
                let small = f > 1 ? Self.downsample(src, by: f) : src
                return (QuickSelection(small), CGFloat(small.width) / CGFloat(src.width))
            }.value
            self.quick = eng
            self.quickScale = s
        }
    }

    nonisolated static func downsample(_ b: RGBABitmap, by f: Int) -> RGBABitmap {
        let w = max(1, b.width / f), h = max(1, b.height / f)
        var px = [UInt8](repeating: 255, count: w * h * 4)
        let n = f * f
        for y in 0..<h {
            for x in 0..<w {
                var s = (0, 0, 0, 0)
                for yy in 0..<f { for xx in 0..<f {
                    let j = ((y * f + yy) * b.width + x * f + xx) * 4
                    s.0 += Int(b.pixels[j]); s.1 += Int(b.pixels[j + 1]); s.2 += Int(b.pixels[j + 2]); s.3 += Int(b.pixels[j + 3])
                } }
                let i = (y * w + x) * 4
                px[i] = UInt8(s.0 / n); px[i + 1] = UInt8(s.1 / n); px[i + 2] = UInt8(s.2 / n); px[i + 3] = UInt8(s.3 / n)
            }
        }
        return RGBABitmap(width: w, height: h, pixels: px)
    }

    var quickReady: Bool { quick != nil }

    func quickBegan(at p: CGPoint, subtract sub: Bool) {
        guard let q = quick else { NSSound.beep(); return }
        pushUndo()
        strokeStart = base
        q.reset()
        lastDab = nil
        quickDragged(to: p, subtract: sub)
    }

    func quickDragged(to p: CGPoint, subtract sub: Bool) {
        guard let q = quick, let start = strokeStart else { return }
        let r = max(1, brushSize / 2 * Double(k * quickScale))
        let pt = CGPoint(x: p.x * k * quickScale, y: p.y * k * quickScale)
        let step = max(1, r * 0.35)
        if let l = lastDab {
            let d = hypot(pt.x - l.x, pt.y - l.y)
            guard d >= step else { return }
            let n = Int((d / step).rounded(.up))
            for i in 1...n { let t = Double(i) / Double(n); q.addDab(x: l.x + (pt.x - l.x) * t, y: l.y + (pt.y - l.y) * t, radius: r) }
        } else {
            q.addDab(x: pt.x, y: pt.y, radius: r)
        }
        lastDab = pt
        guard Date().timeIntervalSince(lastLive) > 0.08 else { return }
        lastLive = Date()
        var live = start
        live.combine(q.grow().resized(width: width, height: height), sub ? .subtract : .add)
        result = live
        refreshPreview()
    }

    func quickEnded(subtract sub: Bool) {
        guard let q = quick, let start = strokeStart else { return }
        strokeStart = nil
        lastDab = nil
        guard q.hasSeeds else { return }
        var b = start
        b.combine(QuickSelection.cleanUp(q.regrow()).resized(width: width, height: height), sub ? .subtract : .add)
        base = b
        result = b
        refreshPreview()
        inputsChanged()
    }

    // Lasso

    func lassoEnded(subtract sub: Bool) {
        let pts = liveStroke
        liveStroke = []
        guard pts.count > 2 else { return }
        let m = Self.polygon(pts.map(work), width: width, height: height)
        var b = base
        b.combine(m, sub ? .subtract : .add)
        setBase(b)
    }

    /// A filled, anti-aliased polygon (work px, top-left origin) as a matte.
    static func polygon(_ pts: [CGPoint], width w: Int, height h: Int) -> SelectionMatte {
        var grey = [UInt8](repeating: 0, count: w * h)
        grey.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.setShouldAntialias(true)
            ctx.addLines(between: pts); ctx.closePath()
            ctx.fillPath()
        }
        return SelectionMatte(SelectionBitmap(width: w, height: h, pixels: grey))
    }

    // Object Selection / Select Subject

    func objectSelect(_ box: CGRect, subtract sub: Bool) {
        let c = canvasSize
        let x0 = max(0, box.minX / c.width), y0 = max(0, box.minY / c.height)
        let x1 = min(1, box.maxX / c.width), y1 = min(1, box.maxY / c.height)
        guard x1 - x0 > 0.003, y1 - y0 > 0.003 else { return }
        runAI(.object(x: x0, y: y0, w: x1 - x0, h: y1 - y0), label: "Object Selection", op: sub ? .subtract : .add)
    }

    /// The options bar's Select Subject (replaces the matte, as in Photoshop).
    func selectSubject() { runAI(.subject, label: "Select Subject", op: .replace) }

    private func runAI(_ shape: MaskShape, label: String, op: SelectionOp) {
        guard busy == nil, let src = sourceCI else { return }
        busy = DocumentMasks.usesSubject(shape) ? SubjectEngineUI.busyLabel(label) : label
        let w = width, h = height
        Task {
            let (m, notice) = await Task.detached(priority: .userInitiated) { () -> (SelectionMatte, String?) in
                let (grey, notice) = await DocumentMasks.compute(shape, base: src, key: UUID().uuidString, subject: .auto)
                let mm = SelectionMatte(ciImage: grey.cropped(to: src.extent))
                return (mm.width == w && mm.height == h ? mm : mm.resized(width: w, height: h), notice)
            }.value
            self.busy = nil
            DocumentSession.shared.showNotice(notice)
            guard !m.isEmpty else { DocumentSession.shared.alert = "\(label): nothing was found to select."; return }
            var b = self.base
            b.combine(m, op)
            self.setBase(b)
        }
    }

    // MARK: View

    /// View points per canvas px when fitted.
    func fitScale(_ view: CGSize? = nil) -> CGFloat {
        let v = view ?? viewSize
        let c = canvasSize
        guard c.width > 0, c.height > 0, v.width > 0 else { return 1 }
        return min((v.width - 40) / c.width, (v.height - 40) / c.height)
    }

    var scale: CGFloat { zoom ?? fitScale() }

    /// Canvas px → view points (top-left origin) for a view of `viewSize`.
    var origin: CGPoint {
        let s = scale, c = canvasSize
        return CGPoint(x: viewSize.width / 2 + pan.width - c.width * s / 2, y: viewSize.height / 2 + pan.height - c.height * s / 2)
    }

    func toView(_ p: CGPoint) -> CGPoint { let o = origin, s = scale; return CGPoint(x: o.x + p.x * s, y: o.y + p.y * s) }
    func toCanvas(_ p: CGPoint) -> CGPoint { let o = origin, s = scale; return CGPoint(x: (p.x - o.x) / s, y: (p.y - o.y) / s) }

    func setZoom(_ z: CGFloat, anchor: CGPoint? = nil) {
        let a = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let p = toCanvas(a)
        let nz = min(32 / PSView.backing, max(fitScale() / 4, z))
        zoom = nz
        let c = canvasSize
        // keep p under a
        pan = CGSize(width: a.x - viewSize.width / 2 + c.width * nz / 2 - p.x * nz,
                     height: a.y - viewSize.height / 2 + c.height * nz / 2 - p.y * nz)
    }

    func zoomStep(_ dir: Int, anchor: CGPoint? = nil) {
        let z = scale * PSView.backing
        let next = dir > 0 ? DocumentModel.zoomSteps.first { $0 > z * 1.01 } ?? 32 : DocumentModel.zoomSteps.last { $0 < z * 0.99 } ?? DocumentModel.zoomSteps[0]
        setZoom(next / PSView.backing, anchor: anchor)
    }

    func fit() { zoom = nil; pan = .zero }

    var zoomLabel: String { String(format: "%.0f%%", scale * PSView.backing * 100) }

    // MARK: OK / Cancel

    func cancel() { SelectAndMask.close() }

    /// OK: the refinement at full raster size (≤ 4096 px), off the main thread, then the output.
    func commit() {
        guard loaded, !committing, let workSource = source else { return }
        committing = true
        busy = "Applying Select and Mask"
        progress = 0
        if rememberSettings, let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
        UserDefaults.standard.set(rememberSettings, forKey: Self.rememberKey)
        let d = doc.document, r = doc.renderer, pkg = doc.package, sel = doc.selection, target = self.target
        let s = settings.clamped
        let base = self.base, initial = self.initial, zone = self.zone
        let edited = base != initial, hasZone = !zone.isEmpty
        let sourceLayer: UUID? = if case .mask(let id) = target { id } else { nil }
        let needsPixels = s.output == .newLayer || s.output == .newDocument || (s.decontaminate && s.output.allowsDecontaminate)
        let report: @Sendable (Double) -> Void = { p in Task { @MainActor in SelectAndMask.shared.model?.progress = p } }
        Task {
            let (matte, pixels) = await Task.detached(priority: .userInitiated) { () -> (SelectionMatte, RefineEdgeDocument.OutputPixels?) in
                let full = RefineEdgeDocument.size(d.canvas, maxEdge: DocumentSelection.rasterMaxEdge)
                let same = full.width == workSource.width && full.height == workSource.height
                let src = same ? workSource : RefineEdgeDocument.source(layer: sourceLayer, in: d, renderer: r, maxEdge: DocumentSelection.rasterMaxEdge)
                report(0.1)
                var fb: SelectionMatte
                if same {
                    fb = base
                } else {
                    // the full-size input, with the tools' edits laid over it
                    if case .mask(let id) = target {
                        fb = RefineEdgeDocument.matte(maskOf: id, in: d, renderer: r, width: full.width, height: full.height)
                            ?? SelectionMatte(width: full.width, height: full.height)
                    } else {
                        fb = RefineEdgeDocument.matte(selection: sel, package: pkg, width: full.width, height: full.height)
                    }
                    if edited {
                        var diff = base
                        for i in diff.values.indices { diff.values[i] -= initial.values[i] }
                        let up = diff.resized(width: full.width, height: full.height)
                        for i in fb.values.indices { fb.values[i] = min(1, max(0, fb.values[i] + up.values[i])) }
                    }
                }
                let fz = hasZone ? zone.resized(width: full.width, height: full.height) : nil
                let m = RefineEdge.refine(image: src, matte: fb, zone: fz, settings: s, scale: Double(full.scale)) { p in report(0.15 + p * 0.7) }
                // at the document's depth and profile (8-bit sRGB documents: the picture read above)
                let px = needsPixels ? RefineEdgeDocument.outputPixels(source: src, matte: m, settings: s, scale: Double(full.scale),
                                                                       layer: sourceLayer, in: d, renderer: r,
                                                                       maxEdge: DocumentSelection.rasterMaxEdge) : nil
                report(0.95)
                return (m, px)
            }.value
            self.apply(matte, pixels: pixels, settings: s)
        }
    }

    private func apply(_ m: SelectionMatte, pixels: RefineEdgeDocument.OutputPixels?, settings s: RefineEdgeSettings) {
        let doc = self.doc, pkg = doc.package
        var failure: Error?
        let layer = layerID.flatMap { doc.document.layer($0) }
        switch s.output {
        case .selection:
            do { doc.setSelection(try RefineEdgeDocument.selection(m, into: pkg), op: .replace, label: "Select and Mask") } catch { failure = error }
        case .layerMask:
            guard let l = layer else { failure = SMError.needsLayer; break }
            doc.change(label: "Select and Mask") { d in
                do { try RefineEdgeDocument.setMask(m, layer: l.id, in: &d, package: pkg) } catch { failure = error }
            }
            doc.select([l.id])
            doc.targetsMask = true
        case .newLayerWithMask:
            guard let l = layer else { failure = SMError.needsLayer; break }
            var newID: UUID?
            doc.change(label: "Select and Mask") { d in
                do {
                    if let px = pixels {
                        newID = try RefineEdgeDocument.newPixelLayer(px, matte: m, asMask: true, name: DocumentLayerOps.copyName(l.name, in: d),
                                                                     above: l.id, in: &d, package: pkg)
                    } else {
                        newID = try RefineEdgeDocument.newLayerWithMask(m, layer: l.id, in: &d, package: pkg)
                    }
                } catch { failure = error }
            }
            if let newID { doc.select([newID]); doc.targetsMask = true }
        case .newLayer:
            guard let px = pixels else { break }
            var newID: UUID?
            doc.change(label: "Select and Mask") { d in
                let name = layer.map { DocumentLayerOps.copyName($0.name, in: d) } ?? d.nextLayerName()
                do { newID = try RefineEdgeDocument.newPixelLayer(px, matte: m, asMask: false, name: name, above: layer?.id, in: &d, package: pkg) }
                catch { failure = error }
            }
            if let newID { doc.select([newID]) }
        case .newDocument:
            if let px = pixels { failure = newDocument(px, matte: m, mask: s.decontaminate) }
        }
        committing = false
        busy = nil
        progress = nil
        if let failure { DocumentSession.shared.alert = failure.localizedDescription; return }
        // outputs onto layers drop the selection, as in Photoshop (undo brings it back with the step)
        if s.output != .selection, s.output != .newDocument, let sel = doc.selection {
            doc.previousSelection = sel
            doc.selection = nil
        }
        SelectAndMask.close()
    }

    /// Output to New Document: the refined pixels in a new untitled document.
    private func newDocument(_ px: RefineEdgeDocument.OutputPixels, matte m: SelectionMatte, mask: Bool) -> Error? {
        do {
            let pkg = try DocumentPackage.newUntitled()
            DocumentFileState.shared.noteCreatedUntitled(pkg)
            var d = PhotonDocument(canvas: doc.document.canvas)
            try RefineEdgeDocument.newPixelLayer(px, matte: m, asMask: mask, name: "Layer 1", above: nil, in: &d, package: pkg)
            let model = DocumentModel(document: d, package: pkg, fileURL: nil)
            model.untitledName = DocumentFileState.shared.nextUntitledName()
            DocumentSession.shared.add(model)
            return nil
        } catch { return error }
    }

    enum SMError: Error, LocalizedError {
        case needsLayer
        var errorDescription: String? { "Select and Mask: this output needs a layer. Select one in the Layers panel." }
    }
}
