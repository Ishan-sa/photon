import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Background Eraser and Magic Eraser (E, with the Eraser). The work is PhotonCore's
// (DocumentErasers.swift); this is the pointer, the picture while dragging, the options bars and
// what each does to which layer. Nothing is rubbed out for good: undo, or the layer's own history,
// has every pixel back.

@MainActor @Observable final class EraserSettings {
    static let shared = EraserSettings()
    // Background Eraser
    var sampling: BackgroundEraser.Sampling = .continuous
    var limits: BackgroundEraser.Limits = .contiguous
    var tolerance: Double = 50             // 1…100 %
    var protectForeground = false
    // Magic Eraser
    var magicTolerance: Double = 32        // 0…255
    var antiAlias = true
    var contiguous = true
    var sampleAll = false
    var magicOpacity: Double = 100         // %

    func background(_ session: DocumentSession) -> BackgroundEraser.Options {
        var o = BackgroundEraser.Options()
        o.sampling = sampling; o.limits = limits; o.tolerance = tolerance; o.protectForeground = protectForeground
        o.foreground = session.foreground; o.background = session.background; o.hardness = session.brushHardness
        return o
    }

    var magic: PaintBucket.Options {
        PaintBucket.Options(tolerance: Int(magicTolerance), contiguous: contiguous, antiAlias: antiAlias, sampleAll: sampleAll)
    }
}

extension DocumentModel {
    /// The layer the Background or Magic Eraser works on, or why it can't.
    func eraserLayer(_ tool: PSTool) -> Result<UUID, ErasedNothing> {
        let name = tool.shortName
        if quickMask { return .failure(ErasedNothing("Could not use the \(name) because Quick Mask is on.")) }
        if targetsAlpha || targetsMask || targetsFilterMask || mixesChannels || partialColors != nil {
            return .failure(ErasedNothing("Could not use the \(name) because the target channels do not cover the composite."))
        }
        if let l = activeLayer, !l.visible { return .failure(ErasedNothing("Could not use the \(name) because the target layer is hidden.")) }
        if let no = DocumentErasers.refusal(activeLayerID, tool: name, in: document) { return .failure(ErasedNothing(no.localizedDescription)) }
        return .success(activeLayerID!)
    }

    /// What the tool will do here, for the options bar.
    func eraserHint(_ tool: PSTool) -> String {
        switch eraserLayer(tool) {
        case .failure(let no): return no.message
        case .success(let id):
            guard let l = document.layer(id) else { return "" }
            if l.isBackground { return "The Background becomes “Layer 0”, so it can be transparent" }
            if l.locks.transparency, tool == .magicEraser { return "Transparent pixels locked: paints the background colour on “\(l.name)”" }
            return "Erasing “\(l.name)”"
        }
    }
}

struct ErasedNothing: Error { let message: String; init(_ m: String) { message = m } }

// MARK: - Background Eraser

final class BackgroundEraserToolHandler: CanvasToolHandler {
    static let shared = BackgroundEraserToolHandler()

    private var layer: UUID?
    private var sampling = false
    private var curve = StrokeCurve()
    private var points: [CGPoint] = []
    private var pressures: [Double] = []
    private var lastFed: CGPoint = .zero
    private var radius: CGFloat = 1
    private var options = BackgroundEraser.Options()
    // the picture while dragging, about screen resolution: what is erased shows what is under the layer
    private var k: CGFloat = 1
    private var live: BackgroundEraser?
    private var under: CGImage?
    private var dabber = PaintRaster.Dabber(spacing: 1)

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        layer = nil
        sampling = e.modifiers.contains(.option)
        if sampling { PaintToolHandler.sample(e.point, doc: doc, session: session); return }
        GreysWork.shared.land()
        switch doc.eraserLayer(.backgroundEraser) {
        case .failure(let no): session.alert = no.message; return
        case .success(let id): layer = id
        }
        radius = max(0.5, session.brushSize / 2)
        options = EraserSettings.shared.background(session)
        curve = StrokeCurve(tolerance: 0.25 / min(1, max(doc.viewScale, 0.01)))
        points = []; pressures = []
        lastFed = e.point
        begin(doc: doc)
        _ = curve.add(e.point, pressure: pressure(e))
        extend([(e.point, pressure(e))])
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if sampling { PaintToolHandler.sample(e.point, doc: doc, session: session); return }
        doc.brushSpot.point = e.point
        guard layer != nil, hypot(e.point.x - lastFed.x, e.point.y - lastFed.y) >= 0.5 else { return }
        lastFed = e.point
        extend(curve.add(e.point, pressure: pressure(e)))
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if sampling { sampling = false; return }
        guard let layer else { return }
        extend(curve.finish())
        self.layer = nil; live = nil; under = nil
        doc.maskToolState.lastPoint = points.last
        let s = stroke(), o = options, sel = doc.selection, pkg = doc.package, r = doc.renderer
        nonisolated(unsafe) var found = false
        GreysWork.shared.start(doc) { d in
            found = try DocumentErasers.backgroundErase(s, options: o, layer: layer, selection: sel, in: &d, renderer: r, package: pkg)
        } finish: { made in
            switch made {
            case .success(let d)? where found:
                doc.change(label: "Background Eraser") { now in if let l = d.layer(layer) { now.update(layer) { $0 = l } } }
                PaintPreview.shared.finish(revision: doc.revision)
            case .failure(let err)?: session.alert = err.localizedDescription; PaintPreview.shared.clear()
            default: PaintPreview.shared.clear()
            }
        }
    }

    private func pressure(_ e: CanvasEvent) -> Double { PaintSettings.shared.pressureSize ? e.pressure : 1 }

    private func stroke() -> BackgroundEraser.Stroke {
        .init(points: points, radius: radius, pressures: pressures.contains { $0 < 0.999 } ? pressures : nil, spacing: PaintSettings.shared.spacing / 100)
    }

    // MARK: While dragging

    private func begin(doc: DocumentModel) {
        guard let layer else { return }
        let c = doc.document.canvas
        k = min(1, max(doc.viewScale, 0.01) * PSView.backing, 2048 / CGFloat(max(c.width, c.height, 1)))
        let w = max(1, Int((CGFloat(c.width) * k).rounded())), h = max(1, Int((CGFloat(c.height) * k).rounded()))
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let own = doc.renderer.render(doc.document, layers: [layer], scale: k).composited(over: CIImage(color: .clear)).cropped(to: rect)
        live = BackgroundEraser(RGBABitmap(ciImage: own, colorSpace: c.colorSpace.cgSpace), options: options)
        var rest = doc.document
        rest.update(layer) { $0.visible = false }
        let below = doc.renderer.cgImage(doc.renderer.render(rest, scale: k).cropped(to: rect), colorSpace: .sRGB)
        under = Self.onChecks(below, width: w, height: h, square: PSLook.checkSize * PSView.backing * k / (max(doc.viewScale, 0.01) * PSView.backing))
        dabber = BackgroundEraser.dabber(stroke(), scale: k)
        PaintPreview.shared.begin(doc: doc, k: k, size: rect.size, selection: doc.selection)
    }

    /// A picture on the canvas's checkerboard.
    static func onChecks(_ img: CGImage?, width: Int, height: Int, square: CGFloat) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: width, height: height), n = max(square, 1)
        ctx.setFillColor(PSLook.checkLight.cgColor); ctx.fill(all)
        ctx.setFillColor(PSLook.checkDark.cgColor)
        var squares: [CGRect] = []
        for y in 0...Int(CGFloat(height) / n) { for x in 0...Int(CGFloat(width) / n) where (x + y) % 2 == 1 {
            squares.append(CGRect(x: CGFloat(x) * n, y: CGFloat(height) - CGFloat(y + 1) * n, width: n, height: n))
        } }
        ctx.fill(squares)
        if let img { ctx.draw(img, in: all) }
        return ctx.makeImage()
    }

    private func extend(_ new: [(CGPoint, Double)]) {
        guard let live, let under else { return }
        for (p, pr) in new {
            points.append(p); pressures.append(pr)
            for (c, s) in dabber.add(CGPoint(x: p.x * k, y: p.y * k), pressure: CGFloat(pr)) {
                let r = live.dab(c, radius: radius * k * s)
                guard !r.isEmpty else { continue }
                PaintPreview.shared.replace(r) { ctx, a in
                    guard let m = live.coverImage(a), let part = under.cropping(to: a) else { return }
                    let here = CGRect(origin: .zero, size: a.size)
                    ctx.clip(to: here, mask: m)
                    ctx.draw(part, in: here)
                }
            }
        }
    }

    // MARK: Pointer and keys

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) { doc.brushSpot.point = e?.point }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool { BrushKeys.handle(event, doc: doc, session: session) }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(BrushRing(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor { PSCursors.cursor(.brushCentre) }
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor { c.standard(.backgroundEraser) }
}

// MARK: - Magic Eraser

final class MagicEraserToolHandler: CanvasToolHandler {
    static let shared = MagicEraserToolHandler()

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { Task { await doc.magicErase(at: e.point, session: session) } }
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        doc.maskToolState.busy.map { AnyView(BusyBadge(text: $0 + "…")) }
    }

    var cursor: NSCursor { PSCursors.cursor(.magicEraser) }
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor { c.standard(.magicEraser) }
}

extension DocumentModel {
    /// The Magic Eraser at a canvas point: the pixels like the one there go (within the selection).
    func magicErase(at p: CGPoint, session: DocumentSession) async {
        guard maskToolState.busy == nil else { return }
        GreysWork.shared.land()
        let layer: UUID
        switch eraserLayer(.magicEraser) {
        case .failure(let no): session.alert = no.message; return
        case .success(let id): layer = id
        }
        let s = EraserSettings.shared, opts = s.magic, opacity = s.magicOpacity / 100
        let doc = document, renderer = renderer, pkg = package, sel = selection
        maskToolState.busy = "Magic Eraser"
        let area: Result<Mask?, Error> = await Task.detached(priority: .userInitiated) {
            Result { try PaintBucket.area(at: p, layer: layer, selection: sel, options: opts, doc: doc, renderer: renderer, package: pkg) }
        }.value
        maskToolState.busy = nil
        do {
            guard let a = try area.get() else { return }
            var made = document
            try DocumentErasers.erase(a, opacity: opacity, layer: layer, locked: session.background, tool: "magic eraser", in: &made, package: pkg)
            change(label: "Magic Eraser") { $0 = made }
        } catch { session.alert = error.localizedDescription }
    }
}

// MARK: - Options bars

@MainActor enum EraserOptions {
    static func install() {
        PSOptionsBar.register(.backgroundEraser) { s, d in AnyView(BackgroundEraserOptionsBar(session: s, doc: d)) }
        PSOptionsBar.register(.magicEraser) { s, d in AnyView(MagicEraserOptionsBar(session: s, doc: d)) }
    }
}

struct BackgroundEraserOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var s = EraserSettings.shared
    @Bindable private var paint = PaintSettings.shared

    var body: some View {
        HStack(spacing: 10) {
            PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: psBrushSizeHelp("⌃⌥-drag on the canvas"))
            PSValueField(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%", help: psBrushHardnessHelp)
            PSValueField(title: "Spacing", value: $paint.spacing, range: 1...1000, unit: "%", help: "Distance between brush dabs, % of the size")
            PressureButton(isOn: $paint.pressureSize, help: "Always use pressure for size (a pen tablet)")
            bar
            HStack(spacing: 2) {
                sampling(.continuous, "eyedropper", "Sampling: Continuous. The colour under the brush's centre goes, all along the stroke")
                sampling(.once, "eyedropper.halffull", "Sampling: Once. Only the colour where the stroke begins goes")
                sampling(.backgroundSwatch, "square.fill.on.square", "Sampling: Background Swatch. Only the background colour goes")
            }
            Text("Limits:").foregroundStyle(.secondary)
            Picker("", selection: $s.limits) { ForEach(BackgroundEraser.Limits.allCases, id: \.self) { Text($0.label).tag($0) } }
                .labelsHidden().controlSize(.small).fixedSize()
            PSValueField(title: "Tolerance", value: $s.tolerance, range: 1...100, unit: "%", help: "How unlike the sampled colour can be and still go")
            Toggle("Protect Foreground Color", isOn: $s.protectForeground).toggleStyle(.checkbox).controlSize(.small)
                .help("Colours like the foreground colour stay")
            if s.protectForeground || s.sampling == .backgroundSwatch { PSColorChip(session: session, foreground: s.protectForeground) }
            bar
            Text((doc?.eraserHint(.backgroundEraser) ?? "") + "  ·  ⌥: eyedropper").foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var bar: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }

    private func sampling(_ v: BackgroundEraser.Sampling, _ symbol: String, _ help: String) -> some View {
        Toggle(isOn: Binding(get: { s.sampling == v }, set: { if $0 { s.sampling = v } })) { Image(systemName: symbol) }
            .toggleStyle(.button).controlSize(.small).help(help).accessibilityLabel(v.label)
    }
}

struct MagicEraserOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var s = EraserSettings.shared

    var body: some View {
        HStack(spacing: 10) {
            PSValueField(title: "Tolerance", value: $s.magicTolerance, range: 0...255, unit: "", help: "How unlike the clicked colour can be and still go")
            Toggle("Anti-alias", isOn: $s.antiAlias).toggleStyle(.checkbox).controlSize(.small)
            Toggle("Contiguous", isOn: $s.contiguous).toggleStyle(.checkbox).controlSize(.small)
                .help("Only pixels touching the one clicked; off, the whole layer's")
            Toggle("Sample All Layers", isOn: $s.sampleAll).toggleStyle(.checkbox).controlSize(.small)
                .help("Looks at the merged picture; still erases the active layer only")
            PSValueField(title: "Opacity", value: $s.magicOpacity, range: 1...100, unit: "%", help: "1…0 set it; type two digits for an exact value")
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18)
            Text(doc?.eraserHint(.magicEraser) ?? "").foregroundStyle(.secondary).lineLimit(1)
        }
    }
}
