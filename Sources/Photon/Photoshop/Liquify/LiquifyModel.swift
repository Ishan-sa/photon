import AppKit
import CoreImage
import PhotonCore

/// The Liquify workspace's state: the mesh being edited, the tools, the view, its own undo, and
/// the preview. The layer is rendered once (with the smart filters below this one) at preview
/// resolution; each brush dab changes the mesh on the CPU and the kernel re-warps that preview.
@MainActor @Observable final class LiquifyModel {
    let doc: DocumentModel
    let layerID: UUID
    /// The filter being edited (its index in the layer's stack), nil for a new one.
    let editIndex: Int?
    let layerName: String
    /// Canvas size, document px.
    let canvasSize: CGSize
    /// What the mesh spans, document px (the layer's bounds).
    let meshRect: CGRect
    /// Preview px per document px.
    let k: CGFloat

    var mesh: LiquifyMesh { didSet { meshRevision &+= 1 } }
    /// Bumped whenever the mesh changes (caches of the face handles key on it).
    @ObservationIgnored private(set) var meshRevision = 0
    /// The mesh as the workspace opened (⌥ Cancel = Reset goes back to it).
    var initialMesh: LiquifyMesh
    var tool: LiquifyTool = .forwardWarp
    var brush: LiquifyBrush = LiquifyModel.lastBrush { didSet { Self.lastBrush = brush } }
    /// Brush Reconstruct Options ▸ Reconstruct…'s Revert Reconstruction Amount (%).
    var reconstructAmount: Double = 100
    /// Revert Reconstruction is open: the mesh it started from (its Amount previews live).
    var revertBase: LiquifyMesh?

    // Face-Aware Liquify
    /// Select Face: the face the sliders show (index into `mesh.faces`).
    var selectedFace = 0
    /// Vision has looked for faces (the Face-Aware controls say "No faces found" until it finds some).
    var facesSearched = false
    /// The Face tool's hovered feature handles and the one under the pointer.
    var faceHover: LiquifyFaceHover?
    @ObservationIgnored var faceDrag: (handle: LiquifyFaceHandle, start: CGPoint, value: Double)?
    @ObservationIgnored var geometryCache: [String: LiquifyFaceGeometry] = [:]

    /// Properties' open sections (disclosure triangles), kept with the model so the harness can set them.
    var openSections: Set<String> = ["brush", "face", "face.eyes", "face.nose", "face.mouth", "face.faceShape", "mesh", "mask", "view", "reconstruct"]

    // View options
    var showGuides = false
    var showFaceOverlay = true
    var showImage = true
    var showMesh = false { didSet { if showMesh != oldValue { render() } } }
    var meshSize = 1 { didSet { if meshSize != oldValue { render() } } }    // 0 small, 1 medium, 2 large
    var meshColor: LiquifyOverlayColor = .gray { didSet { if meshColor != oldValue { render() } } }
    var showMask = true
    var maskColor: LiquifyOverlayColor = .red
    var showBackdrop = false
    var backdropOpacity: Double = 50
    /// Show Backdrop ▸ Use: nil = All Layers, else one layer.
    var backdropLayer: UUID? { didSet { if backdropLayer != oldValue { Task { await loadBackdrop() } } } }
    var backdropMode: LiquifyBackdropMode = .behind
    /// Show Backdrop ▸ Use's choices: the document's other layers, top first.
    private(set) var backdropChoices: [(id: UUID, name: String)] = []
    /// Preview off: the layer as it was.
    var preview = true

    // Preview
    private(set) var input: CIImage?
    private(set) var original: CGImage?
    private(set) var rendered: CGImage?
    /// Show Mesh: a grid through the mesh nodes, warped by the same kernel (exact, unlike lines
    /// through moved nodes).
    private(set) var meshOverlay: CGImage?
    private(set) var backdrop: CGImage?
    private(set) var loaded = false
    @ObservationIgnored private var rendering = false
    @ObservationIgnored private var dirty = false

    // Pointer and view
    var hover: CGPoint?
    var spaceHand = false
    /// ⌃⌥ held (the brush resize drag) and the pen's pressure in the stroke (Stylus Pressure).
    var ctrlDown = false
    @ObservationIgnored var penPressure: Double?
    /// ⌥ held: Twirl counter-clockwise, Push right, Pucker ↔ Bloat.
    var altDown = false
    var zoom: CGFloat?                // view points per document px; nil = fit
    var pan: CGSize = .zero
    var viewSize: CGSize = CGSize(width: 900, height: 700)

    // Undo (inside the workspace, as in Photoshop)
    private var undoStack: [LiquifyMesh] = []
    private var redoStack: [LiquifyMesh] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// The brush options carry over between openings.
    static var lastBrush = LiquifyBrush(size: 100, density: 50, pressure: 100, rate: 80)

    init(doc: DocumentModel, layer l: DocLayer, editIndex: Int?) {
        self.doc = doc
        self.layerID = l.id
        self.editIndex = editIndex
        self.layerName = l.name
        let d = doc.document
        canvasSize = CGSize(width: d.canvas.width, height: d.canvas.height)
        meshRect = LiquifyRender.meshRect(of: l, in: d)
        k = min(1, 2400 / max(canvasSize.width, canvasSize.height, 1))
        let m: LiquifyMesh
        if let i = editIndex, l.filters.indices.contains(i), let f = l.filters[i].liquify {
            m = f
        } else {
            m = LiquifyRender.newMesh(for: l, in: d)
        }
        mesh = m
        initialMesh = m
        backdropChoices = d.allLayers.filter { $0.id != l.id }.reversed().map { ($0.id, $0.name) }
    }

    var title: String { "Liquify (\(layerName))" }

    // MARK: Loading and rendering

    /// Renders the layer (with the filters below this one) and the backdrop, then the preview.
    func load() async {
        let d = doc.document, renderer = doc.renderer, id = layerID, k = k
        guard let l = d.layer(id) else { return }
        let below = Array(l.filters.prefix(editIndex ?? l.filters.count))
        let rect = CGRect(origin: .zero, size: canvasSize)
        let cs = d.canvas.colorSpace
        let (orig, back) = await Task.detached(priority: .userInitiated) { () -> (CGImage?, CGImage?) in
            let full = CGRect(x: 0, y: 0, width: rect.width * k, height: rect.height * k).integral
            let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: full)
            let layer = renderer.filterPreview(id, in: d, filters: below, scale: k, rect: rect).map { $0.composited(over: clear) }
            var hidden = d
            hidden.update(id) { $0.visible = false }
            let backdrop = renderer.cgImage(renderer.render(hidden, scale: k).cropped(to: full), colorSpace: cs)
            return (layer.flatMap { renderer.cgImage($0, colorSpace: cs) }, backdrop)
        }.value
        original = orig
        backdrop = back
        input = orig.map { CIImage(cgImage: $0) }
        loaded = true
        render()
        await findFaces()
    }

    /// Show Backdrop ▸ Use: All Layers (the document without this layer) or one layer alone.
    func loadBackdrop() async {
        let d = doc.document, renderer = doc.renderer, id = layerID, k = k, only = backdropLayer
        let rect = CGRect(origin: .zero, size: canvasSize), cs = d.canvas.colorSpace
        let img = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let full = CGRect(x: 0, y: 0, width: rect.width * k, height: rect.height * k).integral
            var shown = d
            if let only {
                func has(_ l: DocLayer) -> Bool { l.id == only || l.children.contains(where: has) }
                func visit(_ l: DocLayer) {
                    if l.id == only { return }
                    if has(l) { l.children.forEach(visit) } else { shown.update(l.id) { $0.visible = false } }
                }
                d.layers.forEach(visit)
            } else {
                shown.update(id) { $0.visible = false }
            }
            return renderer.cgImage(renderer.render(shown, scale: k).cropped(to: full), colorSpace: cs)
        }.value
        if backdropLayer == only { backdrop = img }
    }

    /// The mesh's rectangle in the preview's working space (y up).
    private var frame: CGRect {
        CGRect(x: meshRect.minX * k, y: (canvasSize.height - meshRect.maxY) * k, width: meshRect.width * k, height: meshRect.height * k)
    }

    /// Re-warps the preview; coalesces while one is running (dabs come faster than renders).
    func render() {
        guard let input else { return }
        if rendering { dirty = true; return }
        rendering = true
        dirty = false
        let m = mesh, f = frame, renderer = doc.renderer, cs = doc.document.canvas.colorSpace
        let every = showMesh ? meshEvery : 0
        let gridColor = meshColor.cgColor
        Task {
            let (img, grid) = await Task.detached(priority: .userInitiated) { () -> (CGImage?, CGImage?) in
                let out = LiquifyRender.apply(m, to: input, frame: f, extent: input.extent)
                var grid: CGImage?
                if every > 0, let g = Self.gridImage(m, frame: f, extent: input.extent, every: every, color: gridColor) {
                    let warped = LiquifyRender.apply(m, to: CIImage(cgImage: g), frame: f, extent: input.extent)
                    grid = renderer.cgImage(warped, colorSpace: cs)
                }
                return (renderer.cgImage(out, colorSpace: cs), grid)
            }.value
            rendered = img
            meshOverlay = grid
            rendering = false
            if dirty { render() }
        }
    }

    /// The preview is up to date with the mesh.
    var settled: Bool { loaded && !rendering && !dirty }

    // MARK: Brush

    @ObservationIgnored private var strokeLast: CGPoint?
    @ObservationIgnored private var strokeAlt = false
    @ObservationIgnored private var ticker: Timer?

    /// Document px → mesh px.
    func toMesh(_ p: CGPoint) -> CGPoint { LiquifyRender.toMesh(p, mesh, rect: meshRect) }

    /// The brush in mesh px (Pressure scaled by the pen with Stylus Pressure on).
    private var meshBrush: LiquifyBrush {
        var b = brush.withPen(penPressure)
        b.size = brush.size * LiquifyRender.meshScale(mesh, rect: meshRect)
        return b
    }

    func strokeBegan(at p: CGPoint, alt: Bool, pen: Double? = nil) {
        guard tool.isBrush else { return }
        penPressure = pen
        pushUndo()
        strokeLast = p
        strokeAlt = alt
        if !(tool == .forwardWarp || tool == .pushLeft) {
            mesh.dab(tool, at: toMesh(p), brush: meshBrush, alt: alt)
            render()
        }
        if tool.isContinuous {
            ticker?.invalidate()
            ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
    }

    func strokeDragged(to p: CGPoint, alt: Bool, pen: Double? = nil) {
        guard let a = strokeLast, tool.isBrush else { return }
        if let pen { penPressure = pen }
        strokeAlt = alt
        mesh.stroke(tool, from: toMesh(a), to: toMesh(p), brush: meshBrush, alt: alt)
        strokeLast = p
        render()
    }

    func strokeEnded() {
        ticker?.invalidate()
        ticker = nil
        strokeLast = nil
        penPressure = nil
    }

    /// The tools that keep working while the pointer is held still.
    private func tick() {
        guard let p = strokeLast, tool.isContinuous else { return }
        mesh.dab(tool, at: toMesh(p), brush: meshBrush, alt: strokeAlt)
        render()
    }

    /// A whole stroke at once (harness, tests): through the same calls as the pointer.
    func stroke(_ points: [CGPoint], alt: Bool = false, ticks: Int = 0) {
        guard let first = points.first else { return }
        strokeBegan(at: first, alt: alt)
        ticker?.invalidate()
        for _ in 0..<ticks { mesh.dab(tool, at: toMesh(first), brush: meshBrush, alt: alt) }
        for p in points.dropFirst() { strokeDragged(to: p, alt: alt) }
        strokeEnded()
        render()
    }

    // MARK: Commands

    func pushUndo(_ before: LiquifyMesh? = nil) {
        undoStack.append(before ?? mesh)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack = []
    }

    func undo() {
        guard let m = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(mesh)
        mesh = m
        render()
    }

    func redo() {
        guard let m = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(mesh)
        mesh = m
        render()
    }

    func reconstruct() {
        guard !mesh.isIdentity else { return }
        pushUndo()
        mesh.reconstruct(amount: reconstructAmount)
        render()
    }

    func restoreAll() {
        guard !mesh.isIdentity else { return }
        pushUndo()
        mesh.restoreAll()
        render()
    }

    func maskNone() { pushUndo(); mesh.thawAll() }
    func maskAll() { pushUndo(); mesh.freezeAll() }
    func maskInvert() { pushUndo(); mesh.invertFreeze() }

    // MARK: View

    /// View points per document px.
    var scale: CGFloat { zoom ?? fitScale }
    var fitScale: CGFloat {
        max(0.01, min((viewSize.width - 40) / canvasSize.width, (viewSize.height - 40) / canvasSize.height))
    }
    /// The canvas's top-left corner in the view.
    var origin: CGPoint {
        let s = scale
        return CGPoint(x: (viewSize.width - canvasSize.width * s) / 2 + pan.width, y: (viewSize.height - canvasSize.height * s) / 2 + pan.height)
    }
    func toView(_ p: CGPoint) -> CGPoint { let o = origin, s = scale; return CGPoint(x: o.x + p.x * s, y: o.y + p.y * s) }
    func toCanvas(_ v: CGPoint) -> CGPoint { let o = origin, s = scale; return CGPoint(x: (v.x - o.x) / s, y: (v.y - o.y) / s) }

    var zoomLabel: String { "\(Int((scale * PSView.backing * 100).rounded()))%" }

    func setZoom(_ z: CGFloat, anchor: CGPoint? = nil) {
        let a = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let c = toCanvas(a)
        let nz = min(max(z, 0.02), 32)
        zoom = nz
        pan = .zero
        let o = origin
        pan = CGSize(width: a.x - c.x * nz - o.x, height: a.y - c.y * nz - o.y)
    }

    func zoomStep(_ dir: Int, anchor: CGPoint? = nil) {
        let steps: [CGFloat] = [0.0625, 0.125, 0.25, 1.0 / 3, 0.5, 2.0 / 3, 1, 2, 3, 4, 8, 16]
        let px = scale * PSView.backing
        let next = dir > 0 ? steps.first { $0 > px * 1.01 } ?? 16 : steps.last { $0 < px * 0.99 } ?? 0.0625
        setZoom(next / PSView.backing, anchor: anchor)
    }

    func fit() { zoom = nil; pan = .zero }

    /// Grid lines every this many nodes (Mesh Size: small, medium, large).
    private var meshEvery: Int {
        let n = max(mesh.cols, mesh.rows)
        return max(1, [n / 64, n / 32, n / 16][min(max(meshSize, 0), 2)])
    }

    /// The unwarped grid: lines through every `every`th node over `frame` (working space, y up).
    nonisolated static func gridImage(_ m: LiquifyMesh, frame f: CGRect, extent: CGRect, every: Int,
                                      color: CGColor = CGColor(gray: 0.75, alpha: 0.8)) -> CGImage? {
        let w = Int(extent.width), h = Int(extent.height)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: -extent.minX, y: -extent.minY)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(max(1, min(f.width, f.height) / 1400))
        let cw = f.width / CGFloat(m.cols - 1), ch = f.height / CGFloat(m.rows - 1)
        var i = 0
        while i < m.cols { let x = f.minX + CGFloat(i) * cw; ctx.move(to: CGPoint(x: x, y: f.minY)); ctx.addLine(to: CGPoint(x: x, y: f.maxY)); i += every }
        var j = 0
        while j < m.rows { let y = f.maxY - CGFloat(j) * ch; ctx.move(to: CGPoint(x: f.minX, y: y)); ctx.addLine(to: CGPoint(x: f.maxX, y: y)); j += every }
        ctx.strokePath()
        return ctx.makeImage()
    }

    /// The deformed mesh lines (every few nodes), document px: an approximation (the CLI's
    /// description and tests; the workspace draws `meshOverlay`).
    func meshPath() -> CGPath {
        let m = mesh
        let every = meshEvery
        let sx = meshRect.width / m.width, sy = meshRect.height / m.height
        func at(_ i: Int, _ j: Int) -> CGPoint {
            // where the content at the node went (the backward map, inverted to first order)
            let n = m.node(i, j), o = m.offset(i, j)
            return CGPoint(x: meshRect.minX + (n.x - o.dx) * sx, y: meshRect.minY + (n.y - o.dy) * sy)
        }
        let p = CGMutablePath()
        var js = Array(stride(from: 0, to: m.rows, by: every)); if js.last != m.rows - 1 { js.append(m.rows - 1) }
        var iss = Array(stride(from: 0, to: m.cols, by: every)); if iss.last != m.cols - 1 { iss.append(m.cols - 1) }
        for j in js { p.addLines(between: (0..<m.cols).map { at($0, j) }) }
        for i in iss { p.addLines(between: (0..<m.rows).map { at(i, $0) }) }
        return p
    }

    @ObservationIgnored private var maskCache: (freeze: [UInt8], color: LiquifyOverlayColor, image: CGImage?)?

    /// The freeze mask as a red overlay (one pixel per node), for Show Mask.
    func maskImage() -> CGImage? {
        guard mesh.hasFreeze else { return nil }
        if let c = maskCache, c.freeze == mesh.freeze, c.color == maskColor { return c.image }
        let f = mesh.freeze
        var px = [UInt8](repeating: 0, count: f.count * 4)
        let c = maskColor.rgb
        for (n, v) in f.enumerated() {
            let a = Double(v) * 128 / 255                      // premultiplied, half opacity
            px[n * 4] = UInt8(a * c.0); px[n * 4 + 1] = UInt8(a * c.1); px[n * 4 + 2] = UInt8(a * c.2); px[n * 4 + 3] = UInt8(a)
        }
        let img = CGContext(data: &px, width: mesh.cols, height: mesh.rows, bitsPerComponent: 8, bytesPerRow: mesh.cols * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        maskCache = (f, maskColor, img)
        return img
    }
}
