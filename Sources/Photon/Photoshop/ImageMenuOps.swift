import AppKit
import PhotonCore
import SwiftUI

// Owner: transform agent. Image menu (Image Size, Canvas Size, Image Rotation, Trim, Reveal All)
// and the Crop tool on the canvas.

/// The Crop tool's box (nil until the user starts cropping; the overlay shows the whole canvas then).
struct PSCropState {
    var box: TransformBox?
    var drag: Drag?
    var isActive: Bool { box != nil }

    enum Drag {
        case draw(from: CGPoint)
        case move(from: CGPoint, box: TransformBox)
        case scale(TransformBox.Handle, box: TransformBox)
        case rotate(from: CGPoint, box: TransformBox)
    }
}

final class PSCropToolHandler: CanvasToolHandler {
    static let shared = PSCropToolHandler()

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if e.clickCount >= 2, let b = doc.cropState.box, b.contains(e.point) { doc.commitCrop(); return }
        let box = doc.cropState.box ?? TransformBox(rect: doc.document.canvasRect)
        let r = 8 / Double(max(doc.viewScale, 0.0001))
        if let h = box.handle(at: e.point, radius: r) {
            doc.cropState.box = box
            doc.cropState.drag = .scale(h, box: box)
        } else if doc.cropState.box != nil, box.contains(e.point) {
            doc.cropState.drag = .move(from: e.point, box: box)
        } else if doc.cropState.box != nil {
            doc.cropState.drag = .rotate(from: e.point, box: box)
        } else {
            doc.cropState.drag = .draw(from: PSSnap.point(e.point, doc: doc))
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let drag = doc.cropState.drag else { return }
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        let sp = PSSnap.point(e.point, doc: doc)                  // View ▸ Snap (shortcuts agent)
        switch drag {
        case .draw(let from):
            var w = sp.x - from.x, h = sp.y - from.y
            if shift { let s = max(abs(w), abs(h)); w = s * (w < 0 ? -1 : 1); h = s * (h < 0 ? -1 : 1) }
            let rect = option ? CGRect(x: from.x - abs(w), y: from.y - abs(h), width: abs(w) * 2, height: abs(h) * 2)
                              : CGRect(x: from.x, y: from.y, width: w, height: h).standardized
            if rect.width >= 1, rect.height >= 1 { doc.cropState.box = TransformBox(rect: rect) }
        case .move(let from, let box):
            var d = CGPoint(x: e.point.x - from.x, y: e.point.y - from.y)
            if shift { d = constrainTo45(d) }
            doc.cropState.box = box.moved(by: d)
        case .scale(let h, let box):
            // Crop is free by default; ⇧ keeps the aspect.
            doc.cropState.box = box.resized(h, to: sp, proportional: shift, fromCenter: option)
        case .rotate(let from, let box):
            doc.cropState.box = box.rotated(from: from, to: e.point, snap: shift)
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.cropState.drag = nil
        // a box flipped by dragging past its edge is the same crop, unflipped
        if var b = doc.cropState.box { b.width = abs(b.width); b.height = abs(b.height); doc.cropState.box = b }
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        switch event.keyCode {
        case 36, 76: guard doc.cropState.isActive else { return false }; doc.commitCrop(); return true
        case 53: guard doc.cropState.isActive else { return false }; doc.cancelCrop(); return true
        case 7 where event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty:
            // X: Photoshop swaps the crop box between landscape and portrait, about its centre
            guard var b = doc.cropState.box else { return false }
            swap(&b.width, &b.height)
            doc.cropState.box = b
            return true
        default:
            guard var b = doc.cropState.box, let (dx, dy) = arrowDelta(event) else { return false }
            b = b.moved(by: CGPoint(x: dx, y: dy))
            doc.cropState.box = b
            return true
        }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        let box = doc.cropState.box ?? TransformBox(rect: doc.document.canvasRect)
        var label: String?
        switch doc.cropState.drag {
        case .rotate: label = String(format: "%.1f°", box.rotation)
        case .some: label = "W: \(Int(abs(box.width).rounded())) px  H: \(Int(abs(box.height).rounded())) px"
        case nil: break
        }
        return AnyView(box.overlay(mapping, reference: false, dim: doc.cropState.isActive, thirds: doc.cropState.isActive, label: label))
    }

    var cursor: NSCursor { PSCursors.cursor(.crop) }

    /// The crop icon (Caps Lock: precise) where a drag draws a box; on the box's handles the
    /// resize arrow, inside the black arrowhead (move), outside the curved arrow (rotate).
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        guard let p = c.point else { return c.standard(.crop) }
        let box = doc.cropState.box ?? TransformBox(rect: doc.document.canvasRect)
        let r = 8 / Double(max(doc.viewScale, 0.0001))
        if let h = box.handle(at: p, radius: r) {
            return PSCursors.cursor(.scale(angle: handleViewAngle(box.corners, h, c.mapping) % 180))
        }
        guard doc.cropState.box != nil else { return c.standard(.crop) }
        if box.contains(p) { return PSCursors.cursor(.blackArrow) }
        return PSCursors.cursor(.rotate(angle: PSCursorLogic.handleAngle(from: c.mapping.toView(box.center), to: c.viewPoint ?? .zero)))
    }
}

extension DocumentModel {
    /// Runs a canvas change as one History step, converting the selection the same way.
    private func remapCanvas(label: String, _ remap: CanvasRemap?) {
        guard let remap else { return }
        if transformState.isActive { commitTransform() }
        NudgeBurst.finish(self)
        cropState = PSCropState()
        change(label: label) { $0 = remap.apply(to: $0) }
        selection = selection.map { remap.apply(to: $0) }
    }

    func rotateCanvas(quarterTurns: Int) {
        let q = ((quarterTurns % 4) + 4) % 4
        guard q != 0 else { return }
        remapCanvas(label: "Rotate Canvas", DocumentOps.rotateRemap(document, quarterTurns: q))
    }

    func flipCanvas(horizontal: Bool) {
        remapCanvas(label: horizontal ? "Flip Canvas Horizontal" : "Flip Canvas Vertical",
                    DocumentOps.rotateRemap(document, quarterTurns: 0, flipHorizontal: horizontal, flipVertical: !horizontal))
    }

    func trim(basis: TrimBasis = .transparent) {
        guard let r = DocumentOps.trimRect(document, renderer: renderer, basis: basis) else { NSSound.beep(); return }
        remapCanvas(label: "Trim", DocumentOps.cropRemap(document, to: r))
    }

    func revealAll() {
        remapCanvas(label: "Reveal All", DocumentOps.revealAllRemap(document))
    }

    func crop(to rect: CGRect, angle: Double = 0) {
        guard rect.width >= 1, rect.height >= 1 else { return }
        remapCanvas(label: "Crop", DocumentOps.cropRemap(document, to: rect, angle: angle))
    }

    func resizeCanvas(width: Int, height: Int, anchor: CanvasAnchor) {
        guard width != document.canvas.width || height != document.canvas.height else { return }
        remapCanvas(label: "Canvas Size", DocumentOps.canvasSizeRemap(document, width: width, height: height, anchor: anchor))
    }

    /// Image Size: px (resampling every layer from its source) and/or ppi.
    func resizeImage(width: Int, height: Int, ppi: Double? = nil) {
        if transformState.isActive { commitTransform() }
        NudgeBurst.finish(self)
        cropState = PSCropState()
        change(label: "Image Size") { d in
            d = DocumentOps.resizeImage(d, width: width, height: height)
            if let ppi { d.canvas.ppi = ppi }
        }
        // the selection is canvas-normalised, so it already fits the new size
    }

    /// Enter with the Crop tool.
    func commitCrop() {
        guard let b = cropState.box else { return }
        let rect = b.uprightRect, angle = b.rotation
        cropState = PSCropState()
        crop(to: rect, angle: angle)
    }

    func cancelCrop() { cropState = PSCropState() }
}

// MARK: - Sheets

/// Image ▸ Image Size… (⌥⌘I)
struct ImageSizeSheet: View {
    @Bindable var doc: DocumentModel
    @Environment(\.dismiss) private var dismiss

    enum Unit: String, CaseIterable { case pixels = "Pixels", percent = "Percent", inches = "Inches", cm = "Centimeters" }

    @State private var width: Double = 0
    @State private var height: Double = 0
    @State private var ppi: Double = 300
    @State private var unit: Unit = .pixels
    @State private var constrain = true
    @State private var resample = true
    @State private var loaded = false

    private var W: Double { Double(doc.document.canvas.width) }
    private var H: Double { Double(doc.document.canvas.height) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Image Size").font(.headline)
            HStack {
                Text("Image Size:").foregroundStyle(.secondary)
                Text(megabytes(Int(pxWidth), Int(pxHeight), bits: doc.document.canvas.bitDepth))
                Spacer()
                Text("\(Int(pxWidth)) px × \(Int(pxHeight)) px").foregroundStyle(.secondary).monospacedDigit()
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Width:").gridColumnAlignment(.trailing)
                    numberField($width) { v in if constrain { height = v / ratio(of: unit) } }
                    unitPicker
                }
                GridRow {
                    Text("Height:")
                    numberField($height) { v in if constrain { width = v * ratio(of: unit) } }
                    Image(systemName: "link").foregroundStyle(constrain ? AnyShapeStyle(.secondary) : AnyShapeStyle(.quaternary))
                        .help(constrain ? "Proportions are constrained" : "Proportions are free")
                }
                GridRow {
                    Text("Resolution:")
                    numberField($ppi) { _ in }
                    Text("Pixels/Inch").foregroundStyle(.secondary)
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Toggle("Constrain proportions", isOn: $constrain).gridCellColumns(2)
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Toggle("Resample", isOn: $resample).gridCellColumns(2)
                        .onChange(of: resample) { _, on in if !on { unit = .inches; constrain = true; load() } }
                }
            }
            Text(resample
                 ? "Layers re-render from their originals, so making the image smaller and then larger again loses nothing."
                 : "Without resampling the pixels stay the same; only the print size and resolution change.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                PSCancelButton(cancel: { dismiss() }, reset: reset)
                Button("OK") { apply(); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(pxWidth < 1 || pxHeight < 1 || pxWidth > 60000 || pxHeight > 60000)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { if !loaded { ppi = doc.document.canvas.ppi; load(); loaded = true } }
        .onChange(of: unit) { _, _ in load() }
        .onChange(of: ppi) { old, new in
            // without resampling, a new resolution changes the print size, not the pixels
            if !resample, old > 0, new > 0, unit == .inches || unit == .cm { width *= old / new; height *= old / new }
        }
    }

    private var unitPicker: some View {
        Picker("", selection: $unit) {
            ForEach(Unit.allCases, id: \.self) { u in Text(u.rawValue).tag(u).disabled(!resample && (u == .pixels || u == .percent)) }
        }
        .labelsHidden().frame(width: 120)
    }

    /// Width / height of the fields in the current unit.
    private func ratio(of unit: Unit) -> Double { unit == .percent ? 1 : W / H }

    /// ⌥ Reset: the values the dialog opened with.
    private func reset() {
        resample = true; constrain = true; unit = .pixels
        ppi = doc.document.canvas.ppi
        load()
    }

    private func load() {
        switch unit {
        case .pixels: width = W; height = H
        case .percent: width = 100; height = 100
        case .inches: width = W / ppi; height = H / ppi
        case .cm: width = W / ppi * 2.54; height = H / ppi * 2.54
        }
    }

    private func px(_ v: Double, _ full: Double) -> Double {
        switch unit {
        case .pixels: v
        case .percent: full * v / 100
        case .inches: v * ppi
        case .cm: v / 2.54 * ppi
        }
    }
    private var pxWidth: Double { resample ? px(width, W).rounded() : W }
    private var pxHeight: Double { resample ? px(height, H).rounded() : H }

    private func apply() {
        if resample {
            doc.resizeImage(width: Int(pxWidth), height: Int(pxHeight), ppi: ppi)
        } else if ppi != doc.document.canvas.ppi {
            doc.change(label: "Image Size") { $0.canvas.ppi = ppi }
        }
    }

    private func numberField(_ v: Binding<Double>, onEdit: @escaping (Double) -> Void) -> some View {
        TextField("", value: Binding(get: { v.wrappedValue }, set: { v.wrappedValue = $0; onEdit($0) }),
                  format: .number.precision(.fractionLength(0...2)))
            .textFieldStyle(.roundedBorder).frame(width: 110).multilineTextAlignment(.trailing)
    }
}

/// Photoshop's image size: 3 channels at the document's bits per channel.
func megabytes(_ w: Int, _ h: Int, bits: Int = 8) -> String {
    let bytes = Double(w) * Double(h) * 3 * Double(max(bits, 8) / 8)
    return bytes >= 1_048_576 ? String(format: "%.1fM", bytes / 1_048_576) : String(format: "%.0fK", bytes / 1024)
}

/// Image ▸ Canvas Size… (⌥⌘C)
struct CanvasSizeSheet: View {
    @Bindable var doc: DocumentModel
    @Environment(\.dismiss) private var dismiss

    @State private var width: Double = 0
    @State private var height: Double = 0
    @State private var relative = false
    @State private var anchor: CanvasAnchor = .center
    @State private var loaded = false

    private var W: Int { doc.document.canvas.width }
    private var H: Int { doc.document.canvas.height }
    private var newW: Int { relative ? W + Int(width.rounded()) : Int(width.rounded()) }
    private var newH: Int { relative ? H + Int(height.rounded()) : Int(height.rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Canvas Size").font(.headline)
            GroupBox("Current Size: \(megabytes(W, H, bits: doc.document.canvas.bitDepth))") {
                Text("Width: \(W) px    Height: \(H) px").monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("New Size: \(megabytes(max(newW, 1), max(newH, 1), bits: doc.document.canvas.bitDepth))") {
                HStack(alignment: .top, spacing: 20) {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow { Text("Width:"); field($width); Text("px").foregroundStyle(.secondary) }
                        GridRow { Text("Height:"); field($height); Text("px").foregroundStyle(.secondary) }
                        GridRow {
                            Color.clear.frame(width: 1, height: 1)
                            Toggle("Relative", isOn: $relative).gridCellColumns(2)
                                .onChange(of: relative) { _, r in
                                    width = r ? width - Double(W) : width + Double(W)
                                    height = r ? height - Double(H) : height + Double(H)
                                }
                        }
                    }
                    VStack(spacing: 4) {
                        Text("Anchor:").font(.caption).foregroundStyle(.secondary)
                        AnchorGrid(anchor: $anchor)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("New areas are transparent; a filled Background grows with the canvas.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                PSCancelButton(cancel: { dismiss() }, reset: {
                    anchor = .center
                    // turning Relative off adds the current size back (its onChange): start from 0 then
                    if relative { width = 0; height = 0; relative = false } else { width = Double(W); height = Double(H) }
                })
                Button("OK") { doc.resizeCanvas(width: newW, height: newH, anchor: anchor); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newW < 1 || newH < 1 || newW > 60000 || newH > 60000)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { if !loaded { width = Double(W); height = Double(H); loaded = true } }
    }

    private func field(_ v: Binding<Double>) -> some View {
        TextField("", value: v, format: .number.precision(.fractionLength(0)))
            .textFieldStyle(.roundedBorder).frame(width: 100).multilineTextAlignment(.trailing)
    }
}

/// Photoshop's 3×3 anchor: the chosen cell is filled, arrows point where the canvas grows.
struct AnchorGrid: View {
    @Binding var anchor: CanvasAnchor
    private let order: [CanvasAnchor] = [.topLeft, .top, .topRight, .left, .center, .right, .bottomLeft, .bottom, .bottomRight]

    var body: some View {
        Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { col in
                        let a = order[row * 3 + col]
                        Button { anchor = a } label: {
                            Image(systemName: symbol(for: a))
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 22, height: 22)
                                .background(RoundedRectangle(cornerRadius: 3).fill(a == anchor ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.1)))
                        }
                        .buttonStyle(.plain)
                        .help(a.rawValue)
                    }
                }
            }
        }
    }

    /// The selected cell shows a square; its neighbours show arrows pointing away from it.
    private func symbol(for a: CanvasAnchor) -> String {
        if a == anchor { return "square.fill" }
        let f = a.fraction, g = anchor.fraction
        let dx = f.x - g.x, dy = f.y - g.y
        guard abs(dx) <= 0.5, abs(dy) <= 0.5 else { return "circle" }
        switch (dx.sign == .minus ? -1 : dx > 0 ? 1 : 0, dy.sign == .minus ? -1 : dy > 0 ? 1 : 0) {
        case (-1, -1): return "arrow.up.left"
        case (0, -1): return "arrow.up"
        case (1, -1): return "arrow.up.right"
        case (-1, 0): return "arrow.left"
        case (1, 0): return "arrow.right"
        case (-1, 1): return "arrow.down.left"
        case (0, 1): return "arrow.down"
        case (1, 1): return "arrow.down.right"
        default: return "circle"
        }
    }
}
