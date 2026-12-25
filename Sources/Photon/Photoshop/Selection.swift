import AppKit
import PhotonCore
import SwiftUI

// Owner: selections agent. The selection model on documents, marching ants, Select menu actions
// and what a selection does to layers (⌘J, ⇧⌘J, Delete, Fill, Stroke, Crop to Selection, masks).
//
// The selection is `doc.selection`: a canvas-normalised `Mask` (base 0 = nothing), nil when
// nothing is selected. It isn't saved in the file, but every change is a History step (the steps
// carry a selection snapshot). Geometry stays geometry (marquee/lasso paths); anything that has
// to be combined pixel by pixel (intersect, feather, moving a raster) becomes one frozen raster
// in the package's `masks/`, like Photoshop's image-derived masks. Tools: Selection/.

extension DocumentModel {
    /// Loads frozen rasters a selection refers to (memory first, then the package).
    var selectionRasters: (String) -> CIImage? { DocumentSelection.rasters(package) }

    // MARK: Setting and combining

    /// Sets or combines the selection (canvas-normalised mask) as one History step named `label`.
    /// `faint`: a loaded channel's, kept (with Photoshop's warning) when nothing in it reaches 50%.
    func setSelection(_ mask: Mask?, op: SelectionOp = .replace, label: String = "Selection", faint: Bool = false) {
        let before = selection
        guard let new = combined(selection, mask, op: op) else { return }
        applySelection(new, label: label, before: before, faint: faint)
    }

    /// The result of combining (`.some(nil)` = nothing selected), or nil if that failed (alerted).
    private func combined(_ a: Mask?, _ b: Mask?, op: SelectionOp) -> Mask?? {
        do { return .some(try DocumentSelection.combined(a, b, op: op, canvas: document.size, package: package)) } catch {
            DocumentSession.shared.alert = error.localizedDescription
            return nil
        }
    }

    /// Makes `new` the selection (nil if it selects nothing) and records the step.
    func applySelection(_ new: Mask?, label: String, before: Mask?, faint: Bool = false) {
        var m = new
        if let x = m, DocumentSelection.isEmpty(x, canvas: document.size, rasters: selectionRasters) {
            if faint, !DocumentSelection.isEmpty(x, canvas: document.size, rasters: selectionRasters, threshold: 1) {
                DocumentSession.shared.alert = "No pixels are more than 50% selected. The selection edges will not be visible."
            } else { m = nil }
        }
        if transformState.isActive { commitTransform() }
        selection = m
        if m == nil, let b = before { previousSelection = b }
        recordSelectionStep(label: label, before: before)
    }

    /// ⌘A
    func selectAll() { setSelection(DocumentSelection.all, label: "Select All") }

    /// ⌘D
    func deselect() {
        guard selection != nil else { return }
        let before = selection
        quickMask = false
        applySelection(nil, label: "Deselect", before: before)
    }

    /// ⇧⌘D: the selection before the last Deselect.
    func reselect() {
        guard let p = previousSelection else { NSSound.beep(); return }
        setSelection(p, label: "Reselect")
    }

    /// ⇧⌘I
    func inverseSelection() {
        guard let s = selection else { return }
        let before = selection
        applySelection(DocumentSelection.inverse(s), label: "Select Inverse", before: before)
    }

    /// Moves the selection outline by canvas px (marquee drag, arrow nudges).
    func moveSelection(dx: Double, dy: Double, label: String = "Move Selection") {
        guard let s = selection, dx != 0 || dy != 0 else { return }
        do {
            applySelection(try DocumentSelection.moved(s, dx: dx, dy: dy, canvas: document.size, package: package), label: label, before: s)
        } catch { DocumentSession.shared.alert = error.localizedDescription }
    }

    /// Arrows with a selection tool: 1 px (⇧ 10 px).
    func nudgeSelection(dx: Double, dy: Double) { moveSelection(dx: dx, dy: dy, label: "Nudge Outline") }

    /// True if the canvas point is inside the selection (at 50%).
    func selectionContains(_ p: CGPoint) -> Bool {
        guard let s = selection else { return false }
        if let o = SelectionOutlines.shared.cached(doc: self) { return o.contains(p, using: .evenOdd) }
        return DocumentSelection.value(s, at: p, canvas: document.size, rasters: selectionRasters) >= 0.5
    }

    /// The selection's bounds on the canvas (px), nil if nothing is selected.
    var selectionBounds: CGRect? {
        DocumentSelection.bounds(selection, canvas: document.size, rasters: selectionRasters)
    }

    /// Q: show the selection as a red overlay; Brush, Eraser and Gradient then paint it.
    func toggleQuickMask() {
        if quickMask {
            quickMask = false
            if let s = selection, DocumentSelection.isEmpty(s, canvas: document.size, rasters: selectionRasters) {
                let before = selection
                applySelection(nil, label: "Clear Quick Mask", before: before)
            }
        } else {
            quickMask = true
            channels.select(.composite)
        }
        SelectionOutlines.shared.touch()
    }

    // MARK: What a selection does to layers (DocumentSelection+Layers does the work)

    private func fail(_ error: Error) { DocumentSession.shared.alert = error.localizedDescription }

    /// Runs `body` on a copy of the document and, if it changed, makes that one History step.
    private func edit(_ label: String, _ body: (inout PhotonDocument) throws -> Void) -> Bool {
        var d = document
        do { try body(&d) } catch { fail(error); return false }
        let result = d
        change(label: label) { $0 = result }
        return true
    }

    private func activeForEdit(pixels: Bool = false) -> DocLayer? {
        guard let l = activeLayer else { DocumentSession.shared.alert = "Select a layer first."; return nil }
        if mixesChannels { DocumentSession.shared.alert = Self.mixedChannels; return nil }
        if l.locks.all || (pixels && !l.locks.canPaint) { DocumentSession.shared.alert = "“\(l.name)” is locked."; return nil }
        return l
    }

    /// ⌘J: with a selection, a copy of the active layer showing only the selected area (a mask
    /// from the selection); without one, Duplicate Layer.
    func layerViaCopy() { viaCopy(cut: false) }

    /// ⇧⌘J: as ⌘J, and the area is hidden on the original (through its mask; the Background takes the background colour).
    func layerViaCut() { viaCopy(cut: true) }

    private func viaCopy(cut: Bool) {
        guard let sel = selection else {
            if cut { NSSound.beep() } else { duplicateSelected() }
            return
        }
        guard let layer = activeForEdit(pixels: cut) else { return }
        var newID: UUID?
        let ok = edit(cut ? "Layer via Cut" : "Layer via Copy") { d in
            newID = try DocumentSelection.layerVia(cut: cut, layer: layer.id, selection: sel, in: &d, package: package, background: DocumentSession.shared.background)
        }
        if ok, let newID { selectedLayerIDs = [newID]; targetsMask = false }
    }

    /// Whether Delete / Fill go to the active layer's mask rather than its pixels.
    func paintsMask(_ l: DocLayer) -> Bool {
        if l.isPlainBackground { return false }                 // a new document's Background: pixels, in Photoshop
        return switch l.content {
        case .adjustment, .fill, .group: true
        default: targetsMask && l.mask != nil
        }
    }

    /// The Delete key with a selection. The Background can't have a hole, so there Photoshop asks what goes in
    /// it: Edit ▸ Fill, set to Content-Aware. A mask, a channel and any other layer are cleared straight away.
    func deleteSelectedArea() {
        if let l = activeLayer, l.isBackground, !l.locks.all, selectedLayerIDs.count <= 1, !targetsMask, !targetsAlpha, partialColors == nil {
            SelectionUI.shared.sheet = .clearBackground
        } else { clearSelectedArea() }
    }

    /// Delete with a selection: hides the selected area of the active layer (its mask; on a
    /// targeted mask that is painting black).
    /// An alpha channel, some colour channels, or the Background get the background colour, as in Photoshop.
    func clearSelectedArea() {
        if targetsAlpha { fillAlphas(DocumentSession.shared.background, label: "Clear"); return }
        guard let sel = selection, let layer = activeForEdit() else { return }
        if partialColors != nil || (layer.isPixelBackground && !targetsMask) {
            if let why = Self.fillRefusal(layer, label: "Clear") { DocumentSession.shared.alert = why; return }
            paintFill(sel, color: DocumentSession.shared.background, opacity: 1, onto: layer, label: "Clear", preserve: true)
            return
        }
        // a photo that is the Background too
        let hole: RGB? = targetsMask ? nil : DocumentSession.shared.background
        _ = edit("Clear") { d in try DocumentSelection.clear(sel, layer: layer.id, in: &d, package: package, background: hole) }
    }

    /// Edit ▸ Fill: `color` at `opacity` into the selection (everything without one). A targeted
    /// mask (and adjustment/fill layers) get its grey; a paint layer gets a `PaintFill`; other
    /// layers get a new paint layer above holding the fill.
    /// `preserveTransparency` (the dialog's checkbox; always on for a layer with Lock Transparent
    /// Pixels) keeps a paint layer's alpha. A paint layer with its pixels locked refuses, as Photoshop.
    func fillSelection(_ color: RGB, opacity: Double = 1, label: String = "Fill", preserveTransparency: Bool = false, how: FillMode = .normal) {
        if targetsAlpha { fillAlphas(color, opacity: opacity, label: label, mode: how.blend); return }
        let sel = selection ?? DocumentSelection.all
        guard let layer = activeForEdit() else { return }
        if paintsMask(layer) {
            if how.blend != .normal { fillMask(layer, label, color, opacity: opacity, mode: how.blend, area: sel); return }
            _ = edit(label) { d in
                try DocumentSelection.fillMask(sel, color: color, opacity: opacity, layer: layer.id, in: &d, package: package)
            }
            return
        }
        if let why = Self.fillRefusal(layer, label: label) { DocumentSession.shared.alert = why; return }
        paintFill(sel, color: color, opacity: opacity, onto: layer, label: label, preserve: preserveTransparency, how: how)
    }

    /// Fill or Stroke on a layer's mask in a Mode, or with a pattern (embedded already).
    func fillMask(_ layer: DocLayer, _ label: String, _ color: RGB, pattern: PatternFill? = nil, opacity: Double, mode: PhotonCore.BlendMode, area: Mask) {
        let r = renderer
        _ = edit(label) { d in
            try DocumentChannels.fillMask(of: layer.id, in: &d, renderer: r) {
                try DocumentChannels.fill($0, with: color, pattern: pattern, opacity: opacity, mode: mode, selection: area, in: &$1, package: r.package)
            }
        }
    }

    /// Edit ▸ Fill ▸ History: the area as it was in the History Brush's source state. A pixel layer gets
    /// its own earlier pixels; a layer mask or alpha channel its earlier greys; for any other layer the
    /// picture as it was goes onto a new layer at the top, as the History Brush paints it.
    func fillFromHistory(opacity: Double = 1, preserveTransparency: Bool = false, how: FillMode = .normal) {
        let src = HistoryBrushToolHandler.sourceDocument(self), sel = selection ?? DocumentSelection.all, r = renderer
        if targetsAlpha {
            let sel = selection
            editAlphas("Fill") { try DocumentChannels.fill($0, from: src, opacity: opacity, mode: how.blend, selection: sel, in: &$1, renderer: r) }
            return
        }
        guard let layer = activeForEdit() else { return }
        if targetsMask, layer.mask != nil {
            _ = edit("Fill") { d in
                try DocumentChannels.onMask(of: layer.id, in: &d, renderer: r) {
                    try DocumentChannels.fill($0, from: src, opacity: opacity, mode: how.blend, selection: sel, in: &$1, renderer: r)
                }
            }
            return
        }
        if let why = Self.fillRefusal(layer, label: "Fill") { DocumentSession.shared.alert = why; return }
        var made: UUID?
        let channels = partialColors
        let ok = edit("Fill") { d in
            made = try DocHistoryBrush.fill(sel, active: layer.id, source: src, opacity: opacity, preserveTransparency: preserveTransparency, how: how,
                                            channels: channels, in: &d, renderer: r)
        }
        if ok, let made, made != layer.id { selectedLayerIDs = [made]; targetsMask = false }
    }

    /// Photoshop's refusal to Fill or Stroke a paint layer whose pixels are locked (painting agent).
    static func fillRefusal(_ l: DocLayer, label: String) -> String? {
        guard case .paint = l.content, !l.locks.canPaint else { return nil }
        return "Could not complete the \(label) command because the layer “\(l.name)” is locked."
    }

    private func paintFill(_ area: Mask, color: RGB, opacity: Double, onto layer: DocLayer, label: String, preserve: Bool = false, how: FillMode = .normal) {
        var target: UUID?
        let channels = partialColors
        let ok = edit(label) { d in
            target = try DocumentSelection.paintFill(area, color: color, opacity: opacity, layer: layer.id, in: &d, package: package,
                                                     preserveTransparency: preserve, channels: channels, how: how)
        }
        if ok, let target, target != layer.id { selectedLayerIDs = [target]; targetsMask = false }
    }

    /// Edit ▸ Stroke: a band `width` px wide along the selection edge (inside, centred or
    /// outside) in `color`, onto the active paint layer or a new one.
    func strokeSelection(width: Double, color: RGB, alignment: StrokeAlignment, opacity: Double = 1, preserveTransparency: Bool = false,
                         how: FillMode = .normal) {
        guard let sel = selection else { NSSound.beep(); return }
        let layer = targetsAlpha ? nil : activeForEdit()
        guard layer != nil || targetsAlpha else { return }
        if let layer, let why = Self.fillRefusal(layer, label: "Stroke") { DocumentSession.shared.alert = why; return }
        let area: Mask
        do { area = try DocumentSelection.strokeArea(sel, width: width, alignment: alignment, canvas: document.size, package: package) }
        catch { fail(error); return }
        guard let layer else { fillAlphas(color, opacity: opacity, area: area, label: "Stroke", mode: how.blend); return }
        if paintsMask(layer) { fillMask(layer, "Stroke", color, opacity: opacity, mode: how.blend, area: area) }
        else { paintFill(area, color: color, opacity: opacity, onto: layer, label: "Stroke", preserve: preserveTransparency, how: how) }
    }

    /// Adds a layer mask that reveals the selection (`hide`: hides it), then deselects.
    func maskFromSelection(hide: Bool) {
        guard let sel = selection else { addMask(revealAll: !hide); return }
        guard let layer = activeForEdit() else { return }
        var added = false
        let ok = edit(hide ? "Hide Selection" : "Reveal Selection") { d in
            added = try DocumentSelection.maskFromSelection(sel, hide: hide, layer: layer.id, in: &d, package: package)
        }
        guard ok else { return }
        guard added else { DocumentSession.shared.alert = "“\(layer.name)” already has a layer mask."; return }
        previousSelection = sel
        selection = nil
        targetsMask = true
    }

    /// Image ▸ Crop with a selection: the canvas cropped to its bounds.
    func cropToSelection() {
        guard selection != nil else { NSSound.beep(); return }
        guard let b = selectionBounds?.integral, b.width >= 1, b.height >= 1 else { NSSound.beep(); return }
        crop(to: b)                                      // the selection goes with the canvas
    }

    /// Select ▸ Save Selection.
    func saveSelection(name: String) {
        guard let s = selection else { NSSound.beep(); return }
        change(label: "Save Selection") { DocumentChannels.add(s, name: name, in: &$0) }
    }

    /// Select ▸ Load Selection.
    func loadSelection(_ id: UUID, op: SelectionOp) {
        guard let s = document.savedSelections.first(where: { $0.id == id }) else { return }
        setSelection(s.mask, op: op, label: "Load Selection")
    }

    /// ⌘-click a layer/mask thumbnail: its pixels' transparency (`mask`: its layer mask; `vector`:
    /// its vector mask) as a selection, combined by `op`.
    func loadLayerAsSelection(_ id: UUID, mask: Bool, op: SelectionOp, vector: Bool = false) {
        guard document.layer(id) != nil else { return }
        guard let img = SmartSelectionEngine.layer(id, part: vector ? .vectorMask : mask ? .mask : .pixels, doc: document, renderer: renderer) else { NSSound.beep(); return }
        do { setSelection(try DocumentSelection.frozenSelection(img, into: package), op: op, label: "Load Selection") } catch { fail(error) }
    }
}
