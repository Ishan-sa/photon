import AppKit
import PhotonCore
import SwiftUI

/// The Liquify window's content: tool strip | preview | Properties.
struct LiquifyView: View {
    @Bindable var model: LiquifyModel
    let ok: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            LiquifyToolStrip(model: model)
            Rectangle().fill(PSLook.line).frame(width: 1)
            ZStack(alignment: .bottomLeading) {
                LiquifyCanvas(model: model)
                HStack(spacing: 8) {
                    Text(model.zoomLabel)
                    Text(model.tool.label + (model.tool.isBrush ? " · \(Int(model.brush.size)) px" : ""))
                }
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(PSLook.bar.opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
                .padding(8)
                .allowsHitTesting(false)
                if !model.loaded {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            Rectangle().fill(PSLook.line).frame(width: 1)
            LiquifyProperties(model: model, ok: ok, cancel: cancel)
                .frame(width: 290)
        }
        .background(PSLook.deep)
        .preferredColorScheme(.dark)
    }
}

extension LiquifyTool {
    var symbol: String {
        switch self {
        case .forwardWarp: "hand.draw"
        case .reconstruct: "arrow.uturn.backward.circle"
        case .smooth: "water.waves"
        case .twirlClockwise: "arrow.clockwise.circle"
        case .pucker: "arrow.down.right.and.arrow.up.left"
        case .bloat: "arrow.up.left.and.arrow.down.right"
        case .pushLeft: "arrow.left.to.line"
        case .freezeMask: "snowflake"
        case .thawMask: "drop"
        case .face: "face.smiling"
        case .hand: "hand.raised"
        case .zoom: "magnifyingglass"
        }
    }

    var help: String {
        switch self {
        case .twirlClockwise: "\(label) (C); hold ⌥ for counter-clockwise"
        case .pushLeft: "\(label) (O); drag up to push left, down to push right; ⌥ reverses"
        default: "\(label) (\(String(key).uppercased()))"
        }
    }
}

private struct LiquifyToolStrip: View {
    @Bindable var model: LiquifyModel

    var body: some View {
        VStack(spacing: 4) {
            ForEach(LiquifyTool.allCases, id: \.self) { t in
                if t == .freezeMask || t == .hand { Divider().frame(width: 26).padding(.vertical, 2) }
                Button { model.tool = t } label: {
                    Image(systemName: t.symbol).font(.system(size: 14))
                        .frame(width: 30, height: 28)
                        .background(model.tool == t ? Color(white: 0.3) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(t.help)
            }
            Spacer()
        }
        .padding(.top, 8)
        .frame(width: PSLook.toolBarWidth)
        .background(PSLook.bar)
    }
}

// MARK: - Properties

private struct LiquifyProperties: View {
    @Bindable var model: LiquifyModel
    let ok: () -> Void
    let cancel: () -> Void
    private var open: Set<String> {
        get { model.openSections }
        nonmutating set { model.openSections = newValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Properties").font(.system(size: 12, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 12).frame(height: 30)
            .background(PSLook.bar)
            Rectangle().fill(PSLook.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    section("brush", "Brush Tool Options") { brushOptions }
                    section("face", "Face-Aware Liquify") { faceAware }
                    section("mesh", "Load Mesh Options") { meshOptions }
                    section("mask", "Mask Options") { maskOptions }
                    section("view", "View Options") { viewOptions }
                    section("reconstruct", "Brush Reconstruct Options") { reconstruct }
                }
                .padding(12)
            }
            Rectangle().fill(PSLook.line).frame(height: 1)
            footer
        }
        .background(PSLook.dock)
        .font(.system(size: 11))
        .sheet(isPresented: Binding(get: { model.revertBase != nil }, set: { if !$0 { model.cancelRevert() } })) {
            RevertReconstructionSheet(model: model)
        }
    }

    private func section<C: View>(_ id: String, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            disclosure(id, title, bold: true)
            if open.contains(id) { content().padding(.leading, 14) }
            Divider()
        }
    }

    private func disclosure(_ id: String, _ title: String, bold: Bool) -> some View {
        Button {
            if open.contains(id) { open.remove(id) } else { open.insert(id) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: open.contains(id) ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                Text(title).font(.system(size: 11, weight: bold ? .semibold : .regular))
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Brush Tool Options

    @ViewBuilder private var brushOptions: some View {
        LiquifySlider(title: "Size", value: $model.brush.size, range: LiquifyBrush.sizeRange, curved: true)
        LiquifySlider(title: "Density", value: $model.brush.density, range: 0...100)
        LiquifySlider(title: "Pressure", value: $model.brush.pressure, range: LiquifyBrush.pressureRange)
        LiquifySlider(title: "Rate", value: $model.brush.rate, range: 0...100)
        HStack(spacing: 14) {
            Toggle("Stylus Pressure", isOn: $model.brush.stylusPressure).toggleStyle(.checkbox)
                .help("A tablet pen's pressure scales the brush Pressure")
            Toggle("Pin Edges", isOn: $model.brush.pinEdges).toggleStyle(.checkbox)
        }
    }

    // MARK: Face-Aware Liquify

    @ViewBuilder private var faceAware: some View {
        if model.faceCount == 0 {
            Text(model.facesSearched ? "No faces were found in this layer." : "Looking for faces…")
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 6) {
                Text("Select Face:").fixedSize()
                Picker("", selection: $model.selectedFace) {
                    ForEach(Array(model.faceNames.enumerated()), id: \.offset) { i, n in Text(n).tag(i) }
                }
                .labelsHidden().controlSize(.small).frame(width: 84)
                Spacer(minLength: 0)
                Button("Reset") { model.resetFace() }.controlSize(.small).fixedSize().help("Sets this face's sliders back to 0")
                Button("All") { model.resetAllFaces() }.controlSize(.small).fixedSize().help("Sets every face's sliders back to 0")
            }
            ForEach(LiquifyFaceGroup.allCases, id: \.self) { g in
                disclosure("face." + g.rawValue, g.label, bold: false)
                if open.contains("face." + g.rawValue) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(g.sliders, id: \.self) { s in faceSlider(s) }
                    }
                    .padding(.leading, 14)
                }
            }
        }
    }

    @ViewBuilder private func faceSlider(_ s: LiquifyFaceSlider) -> some View {
        if s.isPerEye {
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    Text(s.label)
                    Spacer()
                    FaceField(model: model, slider: s, eye: .left)
                    Button { model.setFaceLinked(s, !model.faceLinked(s)) } label: {
                        Image(systemName: model.faceLinked(s) ? "link" : "link.badge.plus")
                            .foregroundStyle(model.faceLinked(s) ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(model.faceLinked(s) ? "Linked: both eyes change together (click to unlink)" : "Link the eyes")
                    FaceField(model: model, slider: s, eye: .right)
                }
                HStack(spacing: 8) {
                    FaceSliderBar(model: model, slider: s, eye: .left)
                    FaceSliderBar(model: model, slider: s, eye: .right)
                }
            }
        } else {
            VStack(spacing: 1) {
                HStack {
                    Text(s.label)
                    Spacer()
                    FaceField(model: model, slider: s, eye: nil)
                }
                FaceSliderBar(model: model, slider: s, eye: nil)
            }
        }
    }

    // MARK: Load Mesh Options

    @ViewBuilder private var meshOptions: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Load Mesh…") { LiquifyWorkspace.current?.chooseMeshToLoad() }.fixedSize()
                Button("Load Last Mesh") { model.loadLastMesh() }.fixedSize().disabled(LiquifyModel.lastMesh == nil)
            }
            Button("Save Mesh…") { LiquifyWorkspace.current?.chooseWhereToSaveMesh() }.fixedSize().disabled(model.mesh.isIdentity)
        }
        .controlSize(.small)
    }

    // MARK: Mask Options

    @ViewBuilder private var maskOptions: some View {
        HStack(spacing: 6) {
            ForEach(LiquifyMaskOp.allCases, id: \.self) { op in
                Menu {
                    ForEach(LiquifyMaskSource.allCases, id: \.self) { src in
                        Button(src.label) { model.applyMask(op, from: src) }.disabled(!model.maskSourceAvailable(src))
                    }
                } label: {
                    Image(systemName: op.symbol)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 40)
                .help(op.label)
            }
        }
        HStack {
            Button("None") { model.maskNone() }.help("Thaws every frozen area")
            Button("Mask All") { model.maskAll() }.help("Freezes the whole image")
            Button("Invert All") { model.maskInvert() }.help("Swaps frozen and thawed areas")
        }
        .controlSize(.small)
    }

    // MARK: View Options

    @ViewBuilder private var viewOptions: some View {
        HStack(spacing: 14) {
            Toggle("Show Guides", isOn: $model.showGuides).toggleStyle(.checkbox)
                .disabled(model.doc.document.guides.isEmpty)
            Toggle("Show Face Overlay", isOn: $model.showFaceOverlay).toggleStyle(.checkbox)
                .disabled(model.faceCount == 0)
        }
        HStack(spacing: 14) {
            Toggle("Show Image", isOn: $model.showImage).toggleStyle(.checkbox)
            Toggle("Show Mesh", isOn: $model.showMesh).toggleStyle(.checkbox)
        }
        if model.showMesh {
            labeled("Mesh Size") {
                Picker("", selection: $model.meshSize) {
                    Text("Small").tag(0); Text("Medium").tag(1); Text("Large").tag(2)
                }
            }
            labeled("Mesh Color") { colorPicker($model.meshColor) }
        }
        Toggle("Show Mask", isOn: $model.showMask).toggleStyle(.checkbox)
        if model.showMask {
            labeled("Mask Color") { colorPicker($model.maskColor) }
        }
        Toggle("Show Backdrop", isOn: $model.showBackdrop).toggleStyle(.checkbox)
        if model.showBackdrop {
            labeled("Use") {
                Picker("", selection: $model.backdropLayer) {
                    Text("All Layers").tag(UUID?.none)
                    ForEach(model.backdropChoices, id: \.id) { c in Text(c.name).tag(UUID?.some(c.id)) }
                }
            }
            labeled("Mode") {
                Picker("", selection: $model.backdropMode) {
                    ForEach(LiquifyBackdropMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            LiquifySlider(title: "Opacity", value: $model.backdropOpacity, range: 0...100, suffix: "%")
        }
    }

    private func labeled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            content().labelsHidden().controlSize(.small).frame(width: 130)
            Spacer()
        }
    }

    private func colorPicker(_ b: Binding<LiquifyOverlayColor>) -> some View {
        Picker("", selection: b) {
            ForEach(LiquifyOverlayColor.allCases, id: \.self) { Text($0.label).tag($0) }
        }
    }

    // MARK: Brush Reconstruct Options

    @ViewBuilder private var reconstruct: some View {
        HStack {
            Button("Reconstruct…") { model.beginRevertReconstruction() }
                .help("Revert Reconstruction: moves the whole distortion back toward the original by an Amount")
            Button("Restore All") { model.restoreAll() }.help("Removes every distortion, frozen areas too")
        }
        .controlSize(.small)
        .disabled(model.mesh.isIdentity)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox)
                Spacer()
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless).disabled(!model.canUndo).help("Undo (⌘Z)")
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .buttonStyle(.borderless).disabled(!model.canRedo).help("Redo (⇧⌘Z)")
            }
            HStack {
                Spacer()
                // ⌥ turns Cancel into Reset, as in Photoshop's dialogs
                Button(model.altDown ? "Reset" : "Cancel", action: cancel)
                Button("OK", action: ok)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.loaded)
            }
            .controlSize(.regular)
        }
        .padding(12)
        .background(PSLook.bar)
    }
}

extension LiquifyMaskOp {
    var symbol: String {
        switch self {
        case .replace: "rectangle.dashed"
        case .add: "plus.rectangle"
        case .subtract: "minus.rectangle"
        case .intersect: "square.on.square.intersection.dashed"
        case .invert: "rectangle.righthalf.inset.filled"
        }
    }
}

/// A Face-Aware value field (−100…100); typing a value is one undo step.
private struct FaceField: View {
    let model: LiquifyModel
    let slider: LiquifyFaceSlider
    let eye: LiquifyEye?

    var body: some View {
        TextField("", value: Binding(get: { model.faceValue(slider, eye: eye ?? .left) },
                                     set: { model.setFaceValue(slider, $0, eye: eye, undo: true) }),
                  format: .number.precision(.fractionLength(0)))
            .multilineTextAlignment(.trailing)
            .textFieldStyle(.plain)
            .font(.system(size: 11).monospacedDigit())
            .frame(width: 34)
    }
}

/// A Face-Aware slider (−100…100, 0 in the middle); a drag is one undo step.
private struct FaceSliderBar: View {
    let model: LiquifyModel
    let slider: LiquifyFaceSlider
    let eye: LiquifyEye?

    var body: some View {
        Slider(value: Binding(get: { model.faceValue(slider, eye: eye ?? .left) },
                              set: { model.setFaceValue(slider, $0.rounded(), eye: eye) }),
               in: LiquifyFaceSlider.range) { began in
            if began { model.pushUndo() }
        }
        .controlSize(.mini)
        .help(slider.label + (eye.map { " (\($0 == .left ? "left" : "right") eye)" } ?? ""))
    }
}

/// Brush Reconstruct Options ▸ Reconstruct…: Photoshop's Revert Reconstruction dialog.
private struct RevertReconstructionSheet: View {
    @Bindable var model: LiquifyModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Revert Reconstruction").font(.headline)
            LiquifySlider(title: "Amount", value: Binding(get: { model.reconstructAmount },
                                                          set: { model.reconstructAmount = $0; model.previewRevert() }),
                          range: 0...100)
            HStack {
                Spacer()
                Button("Cancel") { model.cancelRevert() }.keyboardShortcut(.cancelAction)
                Button("OK") { model.commitRevert() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 300)
        .font(.system(size: 11))
    }
}

/// A Properties slider: title, value field, suffix, then the slider (curved for wide ranges).
private struct LiquifySlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var curved = false
    var suffix = ""

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title)
                Spacer()
                TextField("", value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }),
                          format: .number.precision(.fractionLength(0)))
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11).monospacedDigit())
                    .frame(width: 52)
                if !suffix.isEmpty { Text(suffix).foregroundStyle(.secondary).frame(width: 18, alignment: .leading) }
            }
            Slider(value: Binding(get: { t(value) }, set: { value = v($0) }), in: 0...1)
                .controlSize(.mini)
        }
    }

    private func t(_ v: Double) -> Double {
        let x = (v - range.lowerBound) / (range.upperBound - range.lowerBound)
        return curved ? pow(max(x, 0), 1.0 / 3) : x
    }
    private func v(_ t: Double) -> Double {
        let x = curved ? t * t * t : t
        return (range.lowerBound + x * (range.upperBound - range.lowerBound)).rounded()
    }
}

// MARK: - Canvas

struct LiquifyCanvas: NSViewRepresentable {
    let model: LiquifyModel

    func makeNSView(context: Context) -> LiquifyCanvasNSView {
        let v = LiquifyCanvasNSView()
        v.model = model
        return v
    }

    func updateNSView(_ v: LiquifyCanvasNSView, context: Context) {
        // read what the drawing depends on, so SwiftUI redraws when it changes
        _ = (model.rendered, model.meshOverlay, model.backdrop, model.loaded, model.mesh, model.hover, model.zoom, model.pan, model.tool,
             model.brush, model.spaceHand, model.showMesh, model.meshSize, model.showMask, model.showImage, model.showBackdrop,
             model.backdropOpacity, model.backdropMode, model.preview, model.altDown, model.ctrlDown, model.showGuides,
             model.showFaceOverlay, model.faceHover, model.maskColor, model.faceCount, model.selectedFace)
        v.model = model
        v.needsDisplay = true
        v.window?.invalidateCursorRects(for: v)
    }
}

final class LiquifyCanvasNSView: NSView {
    weak var model: LiquifyModel?

    private enum Drag { case none, pan(start: CGPoint, pan: CGSize), brush, face, resize(start: CGPoint, size: Double, pressure: Double) }
    private var drag = Drag.none

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// See `AfterLayout`: the model hears of a new size once layout or drawing is over.
    private func publishSize() {
        guard let m = model, m.viewSize != bounds.size else { return }
        AfterLayout.run(self) { v in
            guard let m = v.model, m.viewSize != v.bounds.size else { return }
            m.viewSize = v.bounds.size
            v.needsDisplay = true
        }
    }

    override func layout() {
        super.layout()
        publishSize()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    private static let checker: NSColor = {
        let s = PSLook.checkSize
        let img = NSImage(size: NSSize(width: s * 2, height: s * 2), flipped: false) { r in
            PSLook.checkLight.setFill(); r.fill()
            PSLook.checkDark.setFill()
            NSRect(x: 0, y: 0, width: s, height: s).fill()
            NSRect(x: s, y: s, width: s, height: s).fill()
            return true
        }
        return NSColor(patternImage: img)
    }()

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        PSLook.pasteboard.setFill()
        bounds.fill()
        guard let m = model else { return }
        publishSize()                                   // until the model knows it, drawn at the last size
        guard m.viewSize.width > 0 else { return }
        let c = m.canvasSize, s = m.scale, o = m.origin
        let rect = CGRect(x: o.x, y: o.y, width: c.width * s, height: c.height * s)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.patternPhase = NSPoint(x: rect.minX, y: rect.minY)
        Self.checker.setFill()
        rect.intersection(bounds).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard m.loaded else { return }
        func image(_ img: CGImage?, alpha: CGFloat = 1) {
            guard let img else { return }
            ctx.saveGState()
            ctx.setAlpha(alpha)
            ctx.interpolationQuality = s * PSView.backing / m.k > 2 ? .none : .high
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
        }
        let backdrop = m.showBackdrop ? m.backdrop : nil
        let alpha = CGFloat(m.backdropOpacity / 100)
        let picture = m.preview ? (m.rendered ?? m.original) : m.original
        switch m.backdropMode {
        case .behind:
            image(backdrop, alpha: alpha)
            if m.showImage { image(picture) }
        case .inFront:
            if m.showImage { image(picture) }
            image(backdrop, alpha: alpha)
        case .blend:
            // the two cross-faded: Opacity is how much of the backdrop shows
            if backdrop == nil {
                if m.showImage { image(picture) }
            } else {
                image(backdrop, alpha: alpha)
                if m.showImage { image(picture, alpha: 1 - alpha) }
            }
        }
        let toView = CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: o.x, ty: o.y)
        // the freeze mask, red over frozen areas
        if m.showMask, let mask = m.maskImage() {
            let r = m.meshRect.applying(toView)
            // node centres sit on the rect's edges: the image reaches half a cell past them
            let cw = r.width / CGFloat(m.mesh.cols - 1), ch = r.height / CGFloat(m.mesh.rows - 1)
            let mr = r.insetBy(dx: -cw / 2, dy: -ch / 2)
            ctx.saveGState()
            ctx.clip(to: r)
            ctx.interpolationQuality = .high
            ctx.translateBy(x: mr.minX, y: mr.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(mask, in: CGRect(origin: .zero, size: mr.size))
            ctx.restoreGState()
        }
        if m.showMesh { image(m.meshOverlay) }
        // the document's guides
        if m.showGuides {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor(red: 0, green: 1, blue: 1, alpha: 0.9).cgColor)
            ctx.setLineWidth(1)
            for g in m.doc.document.guides {
                if g.vertical {
                    let x = (o.x + g.position * s).rounded() + 0.5
                    ctx.move(to: CGPoint(x: x, y: rect.minY)); ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
                } else {
                    let y = (o.y + g.position * s).rounded() + 0.5
                    ctx.move(to: CGPoint(x: rect.minX, y: y)); ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
            }
            ctx.strokePath()
            ctx.restoreGState()
        }
        if m.tool == .face, m.showFaceOverlay, !m.spaceHand { drawFaces(ctx, m) }
        // brush outline
        // brush outline: the cursor is the brush (LiquifyCursors) unless it's too big for one
        if m.tool.isBrush, !m.spaceHand, let h = m.hover, LiquifyCursors.outlineOnCanvas(m) {
            let p = m.toView(h), d = max(2, m.brush.size * s)
            let r = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
            ctx.setLineWidth(1)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor); ctx.strokeEllipse(in: r.insetBy(dx: -0.5, dy: -0.5))
            ctx.setStrokeColor(NSColor.white.cgColor); ctx.strokeEllipse(in: r)
            // the dense core
            let core = d * min(max(m.brush.density / 100, 0), 1) * 0.9
            if core > 4 {
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
                ctx.strokeEllipse(in: CGRect(x: p.x - core / 2, y: p.y - core / 2, width: core, height: core))
            }
        }
    }

    /// The Face tool's overlay: brackets around each face; over a feature, its outline and handles,
    /// the one under the pointer filled, with its name beside it (as Photoshop shows them).
    private func drawFaces(_ ctx: CGContext, _ m: LiquifyModel) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineWidth(1.5)
        for i in 0..<m.faceCount {
            guard let g = m.shownGeometry(i) else { continue }
            let r = CGRect(origin: m.toView(g.box.origin), size: CGSize(width: g.box.width * m.scale, height: g.box.height * m.scale))
                .insetBy(dx: -g.eyeDistance * m.scale * 0.25, dy: -g.eyeDistance * m.scale * 0.35)
            let k = min(r.width, r.height) * 0.18
            // white over a dark edge, so the brackets show on light and dark skin and backgrounds alike
            for (color, width) in [(NSColor.black.withAlphaComponent(0.45), 3.0), (NSColor.white.withAlphaComponent(i == m.selectedFace ? 0.95 : 0.6), 1.5)] {
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(width)
                for (c, dx, dy) in [(CGPoint(x: r.minX, y: r.minY), k, k), (CGPoint(x: r.maxX, y: r.minY), -k, k),
                                    (CGPoint(x: r.minX, y: r.maxY), k, -k), (CGPoint(x: r.maxX, y: r.maxY), -k, -k)] {
                    ctx.move(to: CGPoint(x: c.x + dx, y: c.y)); ctx.addLine(to: c); ctx.addLine(to: CGPoint(x: c.x, y: c.y + dy))
                }
                ctx.strokePath()
            }
        }
        guard let h = m.faceHover else { return }
        if h.outline.count > 1 {
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.4).cgColor)
            ctx.setLineWidth(2.5)
            ctx.addLines(between: h.outline.map(m.toView))
            ctx.strokePath()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.addLines(between: h.outline.map(m.toView))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
        let rad = LiquifyModel.handleRadius * 0.7
        for (n, hd) in h.handles.enumerated() {
            let p = m.toView(hd.point)
            let r = CGRect(x: p.x - rad, y: p.y - rad, width: rad * 2, height: rad * 2)
            let filled = n == h.active
            ctx.setFillColor((filled ? NSColor.white : NSColor.black.withAlphaComponent(0.35)).cgColor)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.25)
            if hd.slider.group == .faceShape { ctx.addRect(r) } else { ctx.addEllipse(in: r) }
            ctx.drawPath(using: .fillStroke)
        }
        if let a = h.active {
            let hd = h.handles[a]
            let text = NSAttributedString(string: hd.label, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                                                                         .foregroundColor: NSColor.white])
            let p = m.toView(hd.point)
            let sz = text.size()
            let box = CGRect(x: p.x + 12, y: p.y + 10, width: sz.width + 10, height: sz.height + 4)
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
            text.draw(at: CGPoint(x: box.minX + 5, y: box.minY + 2))
        }
    }

    func snapshotImage() -> CGImage? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    // MARK: Cursor

    override func resetCursorRects() {
        guard let m = model else { addCursorRect(bounds, cursor: .arrow); return }
        addCursorRect(bounds, cursor: LiquifyCursors.cursor(m))
    }

    // MARK: Pointer

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseMoved(with e: NSEvent) {
        guard let m = model else { return }
        let p = m.toCanvas(point(e))
        m.hover = p
        if m.tool == .face { m.faceHovered(at: p); window?.invalidateCursorRects(for: self) }
    }
    override func mouseExited(with e: NSEvent) { model?.hover = nil; model?.faceHovered(at: nil) }

    /// A tablet pen's pressure (nil for a mouse).
    private func pen(_ e: NSEvent) -> Double? { e.subtype == .tabletPoint ? Double(e.pressure) : nil }

    override func mouseDown(with e: NSEvent) {
        guard let m = model, m.loaded else { return }
        window?.makeFirstResponder(self)
        let v = point(e), p = m.toCanvas(v)
        m.hover = p
        let tool: LiquifyTool = m.spaceHand ? .hand : m.tool
        // ⌃⌥-drag: brush Size (right/left) and Pressure (down/up), as Photoshop on the Mac
        if tool.isBrush, e.modifierFlags.contains(.control), e.modifierFlags.contains(.option) {
            drag = .resize(start: v, size: m.brush.size, pressure: m.brush.pressure)
            return
        }
        switch tool {
        case .face:
            drag = m.faceDragBegan(at: p) ? .face : .none
        case .hand:
            if m.zoom == nil { m.zoom = m.scale }
            drag = .pan(start: v, pan: m.pan)
            NSCursor.closedHand.set()
        case .zoom:
            m.zoomStep(e.modifierFlags.contains(.option) ? -1 : 1, anchor: v)
            drag = .none
        default:
            m.strokeBegan(at: p, alt: e.modifierFlags.contains(.option), pen: pen(e))
            drag = .brush
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let m = model else { return }
        let v = point(e), p = m.toCanvas(v)
        m.hover = p
        switch drag {
        case .none: break
        case .pan(let start, let pan): m.pan = CGSize(width: pan.width + v.x - start.x, height: pan.height + v.y - start.y)
        case .brush: m.strokeDragged(to: p, alt: e.modifierFlags.contains(.option), pen: pen(e))
        case .face: m.faceDragged(to: p)
        case .resize(let start, let size, let pressure): m.resizeBrush(from: (size, pressure), dx: v.x - start.x, dy: v.y - start.y)
        }
    }

    override func mouseUp(with e: NSEvent) {
        guard let m = model else { return }
        switch drag {
        case .none: break
        case .pan: NSCursor.openHand.set()
        case .brush: m.strokeEnded()
        case .face: m.faceDragEnded()
        case .resize: break
        }
        drag = .none
    }

    override func scrollWheel(with e: NSEvent) {
        guard let m = model else { return }
        if !e.modifierFlags.intersection([.option, .command]).isEmpty {
            let d = e.scrollingDeltaY == 0 ? e.scrollingDeltaX : e.scrollingDeltaY
            m.setZoom(m.scale * exp(d * (e.hasPreciseScrollingDeltas ? 0.01 : 0.1)), anchor: point(e))
        } else {
            if m.zoom == nil { m.zoom = m.scale }
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
            m.pan = CGSize(width: m.pan.width + e.scrollingDeltaX * k, height: m.pan.height + e.scrollingDeltaY * k)
        }
    }

    override func magnify(with e: NSEvent) {
        guard let m = model else { return }
        m.setZoom(m.scale * (1 + e.magnification), anchor: point(e))
    }
}
