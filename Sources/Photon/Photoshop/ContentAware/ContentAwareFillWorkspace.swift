import AppKit
import PhotonCore
import SwiftUI

// Owner: content-aware agent. Edit ▸ Content-Aware Fill…: Photoshop's workspace, lite. The
// document with the sampling area in green (Auto / Rectangular / Custom, and a Sampling Brush to
// add or take away), the fill settings, a live preview, and Output To. The result is a pixel
// layer masked by the selection (New Layer), or baked into the current / a duplicate layer.

/// The open workspace, if any (one at a time, over the active document's window).
@MainActor @Observable
final class ContentAwareFillWorkspace {
    static let shared = ContentAwareFillWorkspace()
    var model: CAFModel?
    /// Settings carry over between uses, as in Photoshop.
    var lastSettings = ContentAwareFillSettings()

    static var isOpen: Bool { shared.model != nil }

    static func open(_ doc: DocumentModel?) {
        guard let doc, shared.model == nil else { return }
        guard let sel = doc.selection else { NSSound.beep(); DocumentSession.shared.alert = ContentAwareError.noSelection.localizedDescription; return }
        if doc.transformState.isActive { doc.commitTransform() }
        let m = CAFModel(doc: doc, selection: sel, settings: shared.lastSettings)
        shared.model = m
        m.load()
    }

    static func close() {
        if let m = shared.model { shared.lastSettings = m.settings }
        shared.model = nil
    }

    /// The workspace's keys: Return applies, Esc cancels, [ ] brush size, ⌥ subtracts, ⌘Z undoes a stroke.
    static func handleKey(_ e: NSEvent, down: Bool) -> Bool {
        guard let m = shared.model else { return false }
        if NSApp.keyWindow?.firstResponder is NSTextView { return false }
        guard down else { return true }
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        switch e.keyCode {
        case 36, 76: m.apply()
        case 53: close()
        case 33: m.brushSize = max(2, m.brushSize / 1.2)          // [
        case 30: m.brushSize = min(4000, m.brushSize * 1.2)       // ]
        case 6 where mods == [.command]: if !m.strokes.isEmpty { m.strokes.removeLast() }   // ⌘Z
        default: return mods.contains(.command) ? false : true
        }
        return true
    }

    /// Edit ▸ Fill ▸ Contents: Content-Aware — the same engine, straight onto a new layer that has the
    /// dialog's Mode and Opacity. With alpha channels or a layer mask selected, it changes those.
    static func quickFill(_ doc: DocumentModel, mode: PhotonCore.BlendMode = .normal, opacity: Double = 1) {
        guard let sel = doc.selection else { NSSound.beep(); DocumentSession.shared.alert = ContentAwareError.noSelection.localizedDescription; return }
        var s = shared.lastSettings
        s.output = .newLayer
        s.sampling = .auto
        if !doc.greyTargets.isEmpty {
            if let id = doc.greyMask, let l = doc.document.layer(id), l.locks.all { DocumentSession.shared.alert = "“\(l.name)” is locked."; return }
            let set = s
            doc.runOnAlphas("Fill") { try DocumentChannels.contentAwareFill(sel, settings: set, mode: mode, opacity: opacity, on: $0, in: &$1, renderer: $2) }
            return
        }
        CAFModel.run(doc: doc, selection: sel, settings: s, strokes: [], engine: nil, label: "Fill", mode: mode, opacity: opacity)
    }
}

@MainActor @Observable
final class CAFModel {
    let doc: DocumentModel
    let selection: Mask
    var settings: ContentAwareFillSettings { didSet { if settings != oldValue { schedulePreview(fillChanged: settings.output == oldValue.output) } } }
    var strokes: [ContentAwareSamplingStroke] = [] { didSet { schedulePreview() } }
    /// Sampling Brush: diameter (canvas px), and whether it takes away (⌥ flips it while painting).
    var brushSize: Double
    var subtract = false
    var showSampling = true
    var overlayOpacity = 0.5
    var hover: CGPoint?
    var current: ContentAwareSamplingStroke?

    // loaded pictures
    @ObservationIgnored private(set) var composite: CIImage?
    @ObservationIgnored private(set) var selectionGrey: CIImage?
    private(set) var picture: CGImage?
    private(set) var samplingOverlay: CGImage?
    private(set) var holeOverlay: CGImage?
    private(set) var overlayBox: CGRect = .zero
    private(set) var preview: CGImage?
    private(set) var previewBox: CGRect = .zero
    private(set) var busy: String?
    private(set) var previewing = false
    private(set) var error: String?

    @ObservationIgnored private var generation = 0
    let engines: [InpaintEngine]

    var canvasSize: CGSize { doc.document.size }

    init(doc: DocumentModel, selection: Mask, settings: ContentAwareFillSettings) {
        self.doc = doc
        self.selection = selection
        self.settings = settings
        let c = doc.document.canvas
        brushSize = Double(max(c.width, c.height)) * 0.04
        var list: [InpaintEngine] = [ContentAwareEngine()]
        for e in DocumentSession.shared.library?.engines ?? [] where !list.contains(where: { $0.id == e.id }) { list.append(e) }
        engines = list
        if !list.contains(where: { $0.id == settings.engine }) { self.settings.engine = ContentAwareEngine().id }
    }

    var engine: InpaintEngine? { engines.first { $0.id == settings.engine } }
    var usesSampling: Bool { settings.engine == ContentAwareEngine().id }

    func load() {
        let d = doc.document, renderer = doc.renderer, active = doc.activeLayerID, sel = selection
        busy = "Loading"
        Task {
            let (comp, grey, pic) = await Task.detached(priority: .userInitiated) { () -> (CIImage, CIImage, CGImage?) in
                let comp = ContentAwareDocument.composite(d, upTo: active, renderer: renderer)
                let grey = ContentAwareDocument.selectionImage(sel, doc: d, package: renderer.package)
                let k = min(1, 1600 / CGFloat(max(d.canvas.width, d.canvas.height)))
                let small = comp.transformed(by: CGAffineTransform(scaleX: k, y: k))
                let flat = small.composited(over: CIImage(color: .white).cropped(to: small.extent))
                let pic = renderer.cgImage(flat.cropped(to: CGRect(x: 0, y: 0, width: (CGFloat(d.canvas.width) * k).rounded(), height: (CGFloat(d.canvas.height) * k).rounded())),
                                           colorSpace: d.canvas.colorSpace)
                return (comp, grey, pic)
            }.value
            composite = comp; selectionGrey = grey; picture = pic
            busy = nil
            schedulePreview()
        }
    }

    // MARK: Preview

    /// Recomputes the sampling overlay at once and the fill preview after it.
    func schedulePreview(fillChanged: Bool = true) {
        guard let comp = composite, let grey = selectionGrey else { return }
        generation += 1
        let gen = generation
        let s = settings, st = strokes, canvas = canvasSize, eng = engine
        let cs = doc.document.canvas.colorSpace.cgSpace, fmt = doc.document.canvas.pixelFormat
        previewing = true
        Task {
            let planned: Result<ContentAwareFillOp.Plan, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try ContentAwareFillOp.plan(selection: grey, canvas: canvas, settings: s, strokes: st, maxEdge: ContentAwareFillOp.previewEdge, composite: comp, format: fmt)) }
                catch { return .failure(error) }
            }.value
            guard gen == generation else { return }
            switch planned {
            case .failure(let e): error = e.localizedDescription; previewing = false; return
            case .success(let plan):
                error = nil
                overlayBox = plan.frame.box
                samplingOverlay = Self.overlay(plan.sample, plan.frame, color: (0.1, 0.85, 0.25))
                holeOverlay = Self.overlay(plan.hole, plan.frame, color: (0.9, 0.15, 0.15))
                guard fillChanged || preview == nil else { previewing = false; return }
                let filled: Result<CGImage?, Error> = await Task.detached(priority: .userInitiated) {
                    do {
                        let r = try await ContentAwareFillOp.fill(plan, composite: comp, settings: s, engine: eng, format: fmt)
                        return .success(r.result.cgImage(mask: [Float](repeating: 1, count: r.result.count), colorSpace: cs))
                    } catch { return .failure(error) }
                }.value
                guard gen == generation else { return }
                previewing = false
                switch filled {
                case .failure(let e): error = e.localizedDescription
                case .success(let img): preview = img; previewBox = plan.frame.box
                }
            }
        }
    }

    /// A work-size area as a coloured overlay image.
    static func overlay(_ area: [Bool], _ f: ContentAwareFrame, color: (Float, Float, Float)) -> CGImage? {
        let img = CAImage(width: f.width, height: f.height, color: color)
        return img.cgImage(mask: area.map { $0 ? 1 : 0 })
    }

    // MARK: Sampling Brush

    func strokeBegan(at p: CGPoint, option: Bool) {
        let c = canvasSize
        let add = !(subtract != option)
        current = ContentAwareSamplingStroke(add: add, stroke: BrushStroke(points: [CurvePoint(p.x / c.width, p.y / c.height)],
                                                                            size: brushSize / c.width, hardness: 1))
    }

    func strokeMoved(to p: CGPoint) {
        let c = canvasSize
        current?.stroke.points.append(CurvePoint(p.x / c.width, p.y / c.height))
    }

    func strokeEnded() {
        if let s = current { strokes.append(s) }
        current = nil
    }

    func reset() {
        strokes = []
        settings = ContentAwareFillSettings()
    }

    // MARK: Apply

    func apply() {
        guard busy == nil else { return }
        let s = settings
        ContentAwareFillWorkspace.close()
        Self.run(doc: doc, selection: selection, settings: s, strokes: strokes, engine: engine, label: "Content-Aware Fill")
    }

    /// The fill at full quality, placed as the settings' output says, as one History step.
    static func run(doc: DocumentModel, selection sel: Mask, settings s: ContentAwareFillSettings, strokes st: [ContentAwareSamplingStroke],
                    engine eng: InpaintEngine?, label: String, mode: PhotonCore.BlendMode = .normal, opacity: Double = 1) {
        let d = doc.document, renderer = doc.renderer, active = doc.activeLayerID
        let fmt = d.canvas.pixelFormat, channels = doc.partialColors
        let ui = ContentAwareUI.shared
        ui.busy = "Content-Aware Fill…"
        Task {
            let result: Result<ContentAwarePatch, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let comp = ContentAwareDocument.composite(d, upTo: active, renderer: renderer)
                    let grey = ContentAwareDocument.selectionImage(sel, doc: d, package: renderer.package)
                    let plan = try ContentAwareFillOp.plan(selection: grey, canvas: d.size, settings: s, strokes: st, maxEdge: ContentAwareFillOp.fullQualityEdge, composite: comp, format: fmt)
                    return .success(try await ContentAwareFillOp.fill(plan, composite: comp, settings: s, engine: eng, format: fmt).patch)
                } catch { return .failure(error) }
            }.value
            ui.busy = nil
            switch result {
            case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
            case .success(let p):
                var x = doc.document
                do {
                    let id = try ContentAwareDocument.applyFill(p, selection: sel, output: s.output, active: active, in: &x, renderer: renderer)
                    if s.output == .newLayer { x.update(id) { $0 = d.holding($0, to: channels); $0.blend = mode; $0.opacity = opacity } }
                    doc.change(label: label) { $0 = x }
                    doc.activeLayerID = id
                    doc.targetsMask = false
                    ui.lastMessage = "\(label): \(s.output.label)"
                } catch { DocumentSession.shared.alert = error.localizedDescription }
            }
        }
    }
}

// MARK: - Views

/// Laid over the Photoshop window: the Content-Aware Fill workspace when it's open, Content-Aware
/// Scale's bar while scaling, and a badge while a content-aware result is computing.
struct ContentAwareOverlay: View {
    var host = ContentAwareFillWorkspace.shared
    var ui = ContentAwareUI.shared
    var scale = ContentAwareScaleMode.shared

    var body: some View {
        ZStack {
            if let s = scale.session, host.model == nil {
                VStack { ContentAwareScaleBar(session: s).padding(.top, 44); Spacer() }
            }
            if let b = ui.busy, host.model == nil {
                VStack { Spacer(); BusyBadge(text: b).frame(height: 40); Spacer().frame(height: 40) }.allowsHitTesting(false)
            }
            if let m = host.model { CAFWorkspaceView(model: m).transition(.opacity) }
        }
    }
}

struct CAFWorkspaceView: View {
    @Bindable var model: CAFModel

    var body: some View {
        VStack(spacing: 0) {
            CAFOptionsBar(model: model)
            Rectangle().fill(PSLook.line).frame(height: 1)
            HStack(spacing: 0) {
                CAFCanvas(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                Rectangle().fill(PSLook.line).frame(width: 1)
                CAFPreviewPane(model: model)
                    .frame(width: 340)
                Rectangle().fill(PSLook.line).frame(width: 1)
                CAFSettingsPanel(model: model)
                    .frame(width: 270)
            }
        }
        .background(PSLook.deep)
        .contentShape(Rectangle())
    }
}

private struct CAFOptionsBar: View {
    @Bindable var model: CAFModel
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "paintbrush.pointed").font(.system(size: 13))
                .frame(width: 30, height: 22).background(Color.accentColor.opacity(0.35), in: RoundedRectangle(cornerRadius: 4))
                .help("Sampling Brush")
            Text("Content-Aware Fill").font(.system(size: 12, weight: .semibold))
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18)
            HStack(spacing: 2) {
                ForEach([false, true], id: \.self) { sub in
                    Button { model.subtract = sub } label: {
                        Image(systemName: sub ? "minus.circle" : "plus.circle").font(.system(size: 12)).frame(width: 24, height: 20)
                            .background(model.subtract == sub ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 3))
                    }
                    .buttonStyle(.plain)
                    .help(sub ? "Subtract from the sampling area (⌥)" : "Add to the sampling area")
                }
            }
            PSValueField(title: "Size", value: $model.brushSize, range: 2...2000, unit: "px", help: "[ and ]")
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18)
            Text(model.usesSampling ? "Paint the green sampling area: the fill copies only from there. ⌥ subtracts."
                 : "\(model.engine?.name ?? "This engine") fills on its own; the sampling area doesn't apply.")
                .foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 10)
        .frame(height: PSLook.barHeight)
        .background(PSLook.bar)
    }
}

/// The document with the sampling area (green) and the area to fill (red).
private struct CAFCanvas: View {
    @Bindable var model: CAFModel

    /// Canvas px ↔ pane points (the picture fitted with a margin).
    struct Fit {
        var rect: CGRect
        var s: CGFloat
        init(canvas c: CGSize, pane: CGSize) {
            s = min((pane.width - 40) / max(c.width, 1), (pane.height - 40) / max(c.height, 1))
            rect = CGRect(x: (pane.width - c.width * s) / 2, y: (pane.height - c.height * s) / 2, width: c.width * s, height: c.height * s)
        }
        func view(_ p: CGPoint) -> CGPoint { CGPoint(x: rect.minX + p.x * s, y: rect.minY + p.y * s) }
        func canvas(_ v: CGPoint) -> CGPoint { CGPoint(x: (v.x - rect.minX) / s, y: (v.y - rect.minY) / s) }
    }

    var body: some View {
        GeometryReader { g in content(Fit(canvas: model.canvasSize, pane: g.size)) }
    }

    private func content(_ fit: Fit) -> some View {
        let c = model.canvasSize, s = fit.s, rect = fit.rect
        let view = fit.view, canvas = fit.canvas
        return ZStack(alignment: .topLeading) {
                Color.clear
                if let pic = model.picture {
                    Image(decorative: pic, scale: 1).resizable().interpolation(.medium)
                        .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                }
                let b = model.overlayBox
                if model.showSampling, model.usesSampling, let ov = model.samplingOverlay {
                    Image(decorative: ov, scale: 1).resizable().interpolation(.low).opacity(model.overlayOpacity)
                        .frame(width: b.width * s, height: b.height * s).offset(x: rect.minX + b.minX * s, y: rect.minY + b.minY * s)
                }
                if let hole = model.holeOverlay {
                    Image(decorative: hole, scale: 1).resizable().interpolation(.low).opacity(0.35)
                        .frame(width: b.width * s, height: b.height * s).offset(x: rect.minX + b.minX * s, y: rect.minY + b.minY * s)
                }
                Canvas { ctx, _ in
                    if let cur = model.current {
                        var p = Path()
                        p.addLines(cur.stroke.points.map { view(CGPoint(x: $0.x * c.width, y: $0.y * c.height)) })
                        if cur.stroke.points.count == 1, let f = p.currentPoint { p.addLine(to: CGPoint(x: f.x + 0.1, y: f.y)) }
                        ctx.stroke(p, with: .color((cur.add ? Color.green : Color.red).opacity(0.5)),
                                   style: StrokeStyle(lineWidth: cur.stroke.size * c.width * s, lineCap: .round, lineJoin: .round))
                    }
                    if let h = model.hover {
                        let v = view(h), r = model.brushSize * s / 2
                        ctx.stroke(Path(ellipseIn: CGRect(x: v.x - r, y: v.y - r, width: 2 * r, height: 2 * r)), with: .color(.white), lineWidth: 1)
                        ctx.stroke(Path(ellipseIn: CGRect(x: v.x - r - 1, y: v.y - r - 1, width: 2 * r + 2, height: 2 * r + 2)), with: .color(.black.opacity(0.5)), lineWidth: 0.5)
                    }
                }
                .allowsHitTesting(false)
                if model.busy != nil { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let p = canvas(v.location)
                model.hover = p
                if model.current == nil { model.strokeBegan(at: canvas(v.startLocation), option: NSEvent.modifierFlags.contains(.option)) }
                model.strokeMoved(to: p)
            }.onEnded { _ in model.strokeEnded() })
            .onContinuousHover { phase in
                if case .active(let v) = phase { model.hover = canvas(v) } else { model.hover = nil }
            }
    }
}

private struct CAFPreviewPane: View {
    @Bindable var model: CAFModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Preview").font(.system(size: 12, weight: .semibold))
                Spacer()
                if model.previewing { ProgressView().controlSize(.mini) }
            }
            GeometryReader { g in
                ZStack {
                    Rectangle().fill(Color.black.opacity(0.25))
                    if let p = model.preview {
                        Image(decorative: p, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
                            .frame(width: g.size.width, height: g.size.height)
                            .opacity(model.previewing ? 0.6 : 1)
                    } else if model.error == nil {
                        Text("Filling…").foregroundStyle(.secondary)
                    }
                    if let e = model.error { Text(e).foregroundStyle(.secondary).multilineTextAlignment(.center).padding() }
                }
            }
            Text(model.preview == nil ? " " : "Live preview at a reduced size; OK fills at full quality.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(PSLook.dock)
    }
}

private struct CAFSettingsPanel: View {
    @Bindable var model: CAFModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("Sampling Area Options") {
                        Toggle("Show Sampling Area", isOn: $model.showSampling).toggleStyle(.checkbox)
                        HStack {
                            Text("Opacity").foregroundStyle(.secondary)
                            Slider(value: $model.overlayOpacity, in: 0.1...1).controlSize(.small)
                            Text("\(Int(model.overlayOpacity * 100))%").monospacedDigit().frame(width: 36, alignment: .trailing)
                        }
                        Picker("", selection: $model.settings.sampling) {
                            ForEach(ContentAwareFillSettings.Sampling.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        .disabled(!model.usesSampling)
                    }
                    section("Fill Settings") {
                        row("Color Adaptation") {
                            Picker("", selection: $model.settings.colorAdaptation) {
                                ForEach(ContentAwareFillSettings.ColorAdaptation.allCases) { Text($0.label).tag($0) }
                            }.labelsHidden()
                        }
                        row("Rotation Adaptation") {
                            Picker("", selection: $model.settings.rotation) {
                                ForEach(ContentAwareFillSettings.RotationAdaptation.allCases) { Text($0.label).tag($0) }
                            }.labelsHidden()
                        }
                        HStack(spacing: 16) {
                            Toggle("Scale", isOn: $model.settings.scale).toggleStyle(.checkbox)
                            Toggle("Mirror", isOn: $model.settings.mirror).toggleStyle(.checkbox)
                        }
                        row("Engine") {
                            Picker("", selection: $model.settings.engine) {
                                ForEach(model.engines, id: \.id) { Text($0.name).tag($0.id) }
                            }.labelsHidden()
                        }
                    }
                    .disabled(false)
                    section("Output Settings") {
                        row("Output To") {
                            Picker("", selection: $model.settings.output) {
                                ForEach(ContentAwareFillSettings.Output.allCases) { Text($0.label).tag($0) }
                            }.labelsHidden()
                        }
                        Text(outputNote).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
            }
            Divider()
            HStack {
                Button { model.reset() } label: { Image(systemName: "arrow.counterclockwise") }.help("Reset to the defaults")
                Spacer()
                Button("Cancel") { ContentAwareFillWorkspace.close() }
                Button("OK") { model.apply() }.buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .font(.system(size: 11))
        .background(PSLook.dock)
    }

    private var outputNote: String {
        switch model.settings.output {
        case .newLayer: "A new pixel layer with the fill, masked by the selection: paint the mask to adjust it."
        case .currentLayer: "Bakes the fill into the active pixel layer (other layers get a copy instead)."
        case .duplicateLayer: "A copy of the active layer with the fill baked in."
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold))
            c()
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack { Text(label).foregroundStyle(.secondary).frame(width: 110, alignment: .leading); c() }
    }
}
