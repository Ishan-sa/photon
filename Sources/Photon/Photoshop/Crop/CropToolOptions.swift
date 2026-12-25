import AppKit
import PhotonCore
import SwiftUI

/// The Crop tool's options bar: what stays set from one crop to the next.
@MainActor @Observable final class CropToolOptions {
    static let shared = CropToolOptions()
    private static let key = "ps.crop.options"

    var settings: CropSettings {
        didSet {
            guard settings != oldValue, !DocumentFileState.isHarness, let d = try? JSONEncoder().encode(settings) else { return }
            UserDefaults.standard.set(d, forKey: Self.key)
        }
    }
    /// Presets made with New Crop Preset….
    private(set) var saved: [CropPreset] = CropPresetLibrary.shared.saved
    /// A crop that has pixels to draw (Content-Aware Fill, Delete Cropped Pixels) is under way.
    var working = false

    private init() {
        let d = DocumentFileState.isHarness ? nil : UserDefaults.standard.data(forKey: Self.key)
        settings = d.flatMap { try? JSONDecoder().decode(CropSettings.self, from: $0) } ?? CropSettings()
    }

    func reloadPresets() { saved = CropPresetLibrary.shared.saved }

    func save(_ p: CropPreset) {
        do { try CropPresetLibrary.shared.add(p) } catch { DocumentSession.shared.alert = "Couldn't save the crop preset: \(error.localizedDescription)" }
        reloadPresets()
    }

    func delete(_ name: String) {
        do { try CropPresetLibrary.shared.remove(name) } catch { DocumentSession.shared.alert = "Couldn't delete the crop preset: \(error.localizedDescription)" }
        reloadPresets()
    }

    /// What the preset menu shows: the preset the fields match, else their mode.
    func title(canvas: DocCanvas) -> String {
        let s = settings.spec
        guard !s.isEmpty else { return s.mode.label }
        let known = saved + CropPreset.ratios + CropPreset.sizes
        if let p = known.first(where: { $0.spec == s }) ?? known.first(where: { $0.spec == s.swapped }) { return p.name }
        if s == CropPreset.original(canvas) { return "Original Ratio" }
        if s == CropPreset.frontImage(canvas) { return "Front Image" }
        return s.mode.label
    }
}

/// The Crop tool's box on one document. Nil until something is dragged or set: the tool then shows
/// the whole canvas, or the largest box of the ratio in the options bar.
struct PSCropState {
    /// Where the box is and how far its centre is from the middle of the view.
    struct Placement: Equatable { var box: TransformBox; var offset: CGSize }

    var box: TransformBox?
    var drag: Drag?
    /// Photoshop's own way of cropping (Classic Mode off): the box stays upright on screen and the
    /// picture moves and turns under it. The box centre's distance from the view's middle, in view
    /// points; nil in Classic Mode and before the first drag.
    var viewOffset: CGSize?
    /// The box's size before turning made it smaller: turned back, it grows again.
    var wanted: CGSize?
    /// The Straighten button is down: the next drag draws the line.
    var straightening = false
    /// The line being drawn (canvas px).
    var line: (from: CGPoint, to: CGPoint)?
    /// The Crop tool is showing this box (the Hand, Zoom and Rotate View tools keep it on screen).
    var shown = false
    /// The box before each change, for ⌘Z while cropping.
    private(set) var steps: [Step] = []

    struct Step { var box: TransformBox?; var wanted: CGSize?; var viewOffset: CGSize? }

    var isActive: Bool { box != nil }
    var placement: Placement? { box.flatMap { b in viewOffset.map { Placement(box: b, offset: $0) } } }

    enum Drag {
        case draw(from: CGPoint)
        case move(from: CGPoint, box: TransformBox)
        case scale(TransformBox.Handle, box: TransformBox)
        case rotate(from: CGPoint, box: TransformBox)
        case straighten(from: CGPoint)
    }

    mutating func remember() {
        shown = true
        steps.append(Step(box: box, wanted: wanted, viewOffset: viewOffset))
        if steps.count > 100 { steps.removeFirst() }
    }
    /// Forgets the last step: the drag changed nothing.
    mutating func forgetUnchanged() { if let s = steps.last, s.box == box { steps.removeLast() } }

    /// While the box is on screen; with another tool ⌘Z is the document's.
    var canStepBack: Bool { shown && !steps.isEmpty && drag == nil }

    mutating func stepBack() -> Bool {
        guard canStepBack, let s = steps.popLast() else { return false }
        box = s.box; wanted = s.wanted; viewOffset = s.viewOffset
        return true
    }

    mutating func centreView() { if viewOffset != nil { viewOffset = .zero } }
}

// MARK: - The view while cropping

extension DocumentModel {
    /// The canvas placed so the crop box is upright, its centre `viewOffset` from the view's middle.
    func cropMapping(view: CGSize, scale: CGFloat) -> CanvasMapping? {
        guard let p = cropState.placement else { return nil }
        let turn = viewRotation - CGFloat(p.box.rotation) * .pi / 180
        let q = CanvasMapping.turned(CGPoint(x: (p.box.center.x - canvasSize.width / 2) * scale,
                                             y: (p.box.center.y - canvasSize.height / 2) * scale), turn, viewFlipped)
        return CanvasMapping(scale: scale, center: CGPoint(x: view.width / 2 + p.offset.width - q.x, y: view.height / 2 + p.offset.height - q.y),
                             rotation: turn, canvasSize: canvasSize, flipped: viewFlipped)
    }

    /// `setPan` while the picture is under a crop box: the same move, kept as the box's offset.
    func panCropView(_ pan: CGSize, scale: CGFloat) -> Bool {
        guard let p = cropState.placement else { return false }
        let turn = viewRotation - CGFloat(p.box.rotation) * .pi / 180
        let q = CanvasMapping.turned(CGPoint(x: (p.box.center.x - canvasSize.width / 2) * scale,
                                             y: (p.box.center.y - canvasSize.height / 2) * scale), turn, viewFlipped)
        // the box's middle stays in sight
        let limit = CGSize(width: viewSize.width / 2, height: viewSize.height / 2)
        cropState.viewOffset = CGSize(width: min(limit.width, max(-limit.width, pan.width + q.x)),
                                      height: min(limit.height, max(-limit.height, pan.height + q.y)))
        return true
    }

    /// Starts showing the picture under the box, without a jump: the box's centre stays where it is.
    func holdCropView(_ m: CanvasMapping) {
        guard !CropToolOptions.shared.settings.classic, let b = cropState.box else { cropState.viewOffset = nil; return }
        let c = m.toView(b.center)
        cropState.viewOffset = CGSize(width: c.x - viewSize.width / 2, height: c.y - viewSize.height / 2)
    }

    /// Auto Center Preview: after a drag the box comes back to the middle.
    func centreCropView() {
        guard CropToolOptions.shared.settings.autoCenter, let from = cropState.viewOffset, from != .zero else { return }
        if DocumentFileState.isHarness || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { cropState.viewOffset = .zero; return }
        Task { @MainActor in
            for i in 1...10 {
                try? await Task.sleep(for: .milliseconds(16))
                guard cropState.drag == nil, cropState.viewOffset != nil else { return }
                let k = pow(1 - CGFloat(i) / 10, 3)
                cropState.viewOffset = CGSize(width: from.width * k, height: from.height * k)
            }
        }
    }

    // MARK: The box

    /// The box on screen: the one being worked on, or what the options bar starts from.
    var cropBox: TransformBox { cropState.box ?? CropBoxGeometry.start(CropToolOptions.shared.settings.spec, canvas: document.canvas) }

    /// There's something to commit or cancel: a box that was changed, or a ratio's smaller than the canvas.
    var isCropping: Bool { cropState.isActive || TransformBox(rect: document.canvasRect) != cropBox }

    private var keepsCropSize: Bool { CropToolOptions.shared.settings.fill.fills }

    /// Turns the box to `angle`; it stays on the picture unless what's empty gets filled.
    func turnedCrop(_ b: TransformBox, to angle: Double) -> TransformBox {
        var full = b
        if let w = cropState.wanted { full.width = w.width; full.height = w.height }
        let onPicture = CropBoxGeometry.isInside(b, document.canvasRect)
        guard !CropToolOptions.shared.settings.classic, onPicture, !keepsCropSize else {
            full = b
            full.rotation = CropBoxGeometry.normal(angle)
            return full
        }
        full.rotation = CropBoxGeometry.normal(angle)
        return CropBoxGeometry.shrunk(full, into: document.canvasRect)
    }

    /// Sets the crop's angle (the options bar, Straighten).
    func setCropAngle(_ angle: Double) {
        let b = cropBox, m = mapping
        guard abs(b.rotation - CropBoxGeometry.normal(angle)) > 1e-9 else { return }
        cropState.remember()
        if cropState.wanted == nil { cropState.wanted = CGSize(width: b.width, height: b.height) }
        if cropState.box == nil { cropState.box = b }
        if cropState.viewOffset == nil { holdCropView(m) }
        cropState.box = turnedCrop(b, to: angle)
        cropState.shown = true
        centreCropView()
    }

    /// New width, height or resolution fields: the box takes their shape.
    func setCropSpec(_ s: CropSpec, showBox: Bool = false) {
        let had = cropState.box, m = mapping
        CropToolOptions.shared.settings.spec = s
        guard had != nil || showBox, s.aspect(ppi: document.canvas.ppi) != nil else { return }
        let from = had ?? TransformBox(rect: document.canvasRect)
        guard let n = CropBoxGeometry.applying(s, to: from, canvas: document.canvas), n != had else { return }
        cropState.remember()
        cropState.wanted = nil
        cropState.box = n
        cropState.shown = true
        if cropState.viewOffset != nil { holdCropView(m); centreCropView() }
    }

    /// ⇄ and X: width and height change places, about the box's centre.
    func swapCrop() {
        let spec = CropToolOptions.shared.settings.spec
        if var b = cropState.box {
            cropState.remember()
            swap(&b.width, &b.height)
            cropState.box = b
            cropState.wanted = nil
        }
        if spec.width != nil || spec.height != nil { CropToolOptions.shared.settings.spec = spec.swapped }
    }

    // MARK: Commit, cancel, reset

    /// Return, the ✓ button or a double-click inside. A crop that only moves layers is done at
    /// once; one that draws pixels works in the background and lands as one History step.
    func commitCrop() {
        guard isCropping, !CropToolOptions.shared.working else { return }
        let b = cropBox, s = CropToolOptions.shared.settings, before = document
        guard abs(b.width) >= 1, abs(b.height) >= 1 else { return }
        var c = CropCommit(rect: b.uprightRect, angle: b.rotation, spec: s.spec, deletePixels: s.deletePixels, fill: s.fill, background: DocumentSession.shared.background)
        if s.fill == .generativeExpand {
            // past the picture: the dialog asks, and nothing is made before its Generate. On it: an ordinary crop
            if !CropBoxGeometry.isInside(b, document.canvasRect) { GenerativeFillDialog.presentExpand(self); return }
            c.fill = .background
        }
        guard c.isSlow else { land(c.geometry(before, renderer: renderer)); return }
        let renderer = renderer, ui = ContentAwareUI.shared
        CropToolOptions.shared.working = true
        ui.busy = "Cropping…"
        Task {
            let r: Result<CropCommit.Result, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try await c.apply(to: before, renderer: renderer)) } catch { return .failure(error) }
            }.value
            ui.busy = nil
            CropToolOptions.shared.working = false
            switch r {
            case .failure(let e): DocumentSession.shared.alert = "Couldn't crop: \(e.localizedDescription)"
            case .success(let x):
                guard document == before else { DocumentSession.shared.alert = "The document changed while it was being cropped, so it was left as it is. Crop it again."; return }
                land(x)
            }
        }
    }

    /// Generate, in the Crop tool's Generative Expand dialog.
    func generativeExpand(prompt: String, done: @escaping () -> Void = {}) {
        guard isCropping, !CropToolOptions.shared.working else { return }
        let b = cropBox, s = CropToolOptions.shared.settings, before = document, renderer = renderer, ui = GenerativeUI.shared
        let c = CropCommit(rect: b.uprightRect, angle: b.rotation, spec: s.spec, deletePixels: s.deletePixels, fill: .generativeExpand,
                           generative: GenerativeRequest(engine: ui.engine, prompt: prompt, count: ui.count))
        ui.start("Generating…") { try await c.apply(to: before, renderer: renderer) } landed: { [weak self] x in
            guard let self else { return }
            if document == before {
                land(x, label: "Generative Expand")
                if let id = x.fillLayer { activeLayerID = id }
            } else { DocumentSession.shared.alert = "The document changed while it was being cropped, so it was left as it is. Crop it again." }
            done()
        }
    }

    /// A canvas change as one History step: `r` took `document` to `new`, which may be resampled too.
    func changeCanvas(label: String, to new: PhotonDocument, _ r: CanvasRemap) {
        let k = CGAffineTransform(scaleX: new.size.width / max(r.newSize.width, 1), y: new.size.height / max(r.newSize.height, 1))
        changeCanvas(label: label, to: new, moved: Matrix3(r.map.concatenating(k)))
    }

    private func land(_ r: CropCommit.Result, label: String = "Crop") {
        if transformState.isActive { commitTransform() }
        NudgeBurst.finish(self)
        cropState = PSCropState()
        perspectiveCrop = PSPerspectiveCrop()
        changeCanvas(label: label, to: r.doc, r.remap)
        selection = selection.map { r.remap.apply(to: $0) }
        fitOnScreen()
    }

    /// Esc and the ⃠ button: the box goes, the options stay.
    func cancelCrop() { cropState = PSCropState() }

    /// The ↺ button: the box, the angle and the width / height fields.
    func resetCrop() {
        cropState = PSCropState()
        let mode = CropToolOptions.shared.settings.spec.mode
        CropToolOptions.shared.settings.spec = CropSpec(mode)
    }
}
