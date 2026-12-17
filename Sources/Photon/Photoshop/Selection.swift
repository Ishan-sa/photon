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
    func setSelection(_ mask: Mask?, op: SelectionOp = .replace, label: String = "Selection") {
        let before = selection
        guard let new = combined(selection, mask, op: op) else { return }
        applySelection(new, label: label, before: before)
    }

    /// The result of combining (`.some(nil)` = nothing selected), or nil if that failed (alerted).
    private func combined(_ a: Mask?, _ b: Mask?, op: SelectionOp) -> Mask?? {
        guard let b else {
            switch op {
            case .replace, .intersect: return .some(nil)
            case .add, .subtract: return .some(a)
            }
        }
        switch DocumentSelection.combine(a, b, op: op) {
        case .mask(let m): return .some(m)
        case .raster:
            let s = DocumentSelection.rasterSize(canvas: document.size)
            let img = DocumentSelection.combineImage(a, b, op: op, width: s.width, height: s.height, rasters: selectionRasters)
            do { return .some(try DocumentSelection.frozenSelection(img, into: package)) } catch {
                DocumentSession.shared.alert = error.localizedDescription
                return nil
            }
        }
    }

    /// Makes `new` the selection (nil if it selects nothing) and records the step.
    func applySelection(_ new: Mask?, label: String, before: Mask?) {
        var m = new
        if let x = m, DocumentSelection.isEmpty(x, canvas: document.size, rasters: selectionRasters) { m = nil }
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
        let size = document.size
        if let m = DocumentSelection.translated(s, dx: dx, dy: dy, canvas: size) {
            applySelection(m, label: label, before: s)
            return
        }
        // frozen rasters: re-render the selection shifted
        let r = DocumentSelection.rasterSize(canvas: size)
        let kx = CGFloat(r.width) / size.width, ky = CGFloat(r.height) / size.height
        let img = DocumentSelection.image(s, width: r.width, height: r.height, rasters: selectionRasters)
            .composited(over: CIImage(color: .black))
            .transformed(by: CGAffineTransform(translationX: dx * kx, y: -dy * ky))
            .cropped(to: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        do { applySelection(try DocumentSelection.frozenSelection(img, into: package), label: label, before: s) } catch {
            DocumentSession.shared.alert = error.localizedDescription
        }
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
        if l.locks.all || (pixels && !l.locks.canPaint) { DocumentSession.shared.alert = "“\(l.name)” is locked."; return nil }
        return l
    }

    /// ⌘J: with a selection, a copy of the active layer showing only the selected area (a mask
    /// from the selection); without one, Duplicate Layer.
    func layerViaCopy() { viaCopy(cut: false) }

    /// ⇧⌘J: as ⌘J, and the area is hidden on the original (through its mask).
    func layerViaCut() { viaCopy(cut: true) }

    private func viaCopy(cut: Bool) {
        guard let sel = selection else {
            if cut { NSSound.beep() } else { duplicateSelected() }
            return
        }
        guard let layer = activeForEdit(pixels: cut) else { return }
        var newID: UUID?
        let ok = edit(cut ? "Layer via Cut" : "Layer via Copy") { d in
            newID = try DocumentSelection.layerVia(cut: cut, layer: layer.id, selection: sel, in: &d, package: package)
        }
        if ok, let newID { selectedLayerIDs = [newID]; targetsMask = false }
    }

    /// Whether Delete / Fill go to the active layer's mask rather than its pixels.
    private func paintsMask(_ l: DocLayer) -> Bool {
        switch l.content {
        case .adjustment, .fill, .group: true
        default: targetsMask && l.mask != nil
        }
    }

    /// Delete with a selection: hides the selected area of the active layer (its mask; on a
    /// targeted mask that is painting black).
    func clearSelectedArea() {
        guard let sel = selection, let layer = activeForEdit() else { return }
        _ = edit("Clear") { d in try DocumentSelection.clear(sel, layer: layer.id, in: &d, package: package) }
    }

    /// Edit ▸ Fill: `color` at `opacity` into the selection (everything without one). A targeted
    /// mask (and adjustment/fill layers) get its grey; a paint layer gets a `PaintFill`; other
    /// layers get a new paint layer above holding the fill.
    /// `preserveTransparency` (the dialog's checkbox; always on for a layer with Lock Transparent
    /// Pixels) keeps a paint layer's alpha. A paint layer with its pixels locked refuses, as Photoshop.
    func fillSelection(_ color: RGB, opacity: Double = 1, label: String = "Fill", preserveTransparency: Bool = false) {
        let sel = selection ?? DocumentSelection.all
        guard let layer = activeForEdit() else { return }
        if paintsMask(layer) {
            _ = edit(label) { d in
                try DocumentSelection.fillMask(sel, color: color, opacity: opacity, layer: layer.id, in: &d, package: package)
            }
            return
        }
        if let why = Self.fillRefusal(layer, label: label) { DocumentSession.shared.alert = why; return }
        paintFill(sel, color: color, opacity: opacity, onto: layer, label: label, preserve: preserveTransparency)
    }

    /// Photoshop's refusal to Fill or Stroke a paint layer whose pixels are locked (painting agent).
    static func fillRefusal(_ l: DocLayer, label: String) -> String? {
        guard case .paint = l.content, !l.locks.canPaint else { return nil }
        return "Could not complete the \(label) command because the layer “\(l.name)” is locked."
    }

    private func paintFill(_ area: Mask, color: RGB, opacity: Double, onto layer: DocLayer, label: String, preserve: Bool = false) {
        var target: UUID?
        let ok = edit(label) { d in
            target = try DocumentSelection.paintFill(area, color: color, opacity: opacity, layer: layer.id, in: &d, package: package,
                                                     preserveTransparency: preserve)
        }
        if ok, let target, target != layer.id { selectedLayerIDs = [target]; targetsMask = false }
    }

    /// Edit ▸ Stroke: a band `width` px wide along the selection edge (inside, centred or
    /// outside) in `color`, onto the active paint layer or a new one.
    func strokeSelection(width: Double, color: RGB, alignment: StrokeAlignment, opacity: Double = 1) {
        guard let sel = selection else { NSSound.beep(); return }
        guard let layer = activeForEdit() else { return }
        if let why = Self.fillRefusal(layer, label: "Stroke") { DocumentSession.shared.alert = why; return }
        let area: Mask
        do { area = try DocumentSelection.strokeArea(sel, width: width, alignment: alignment, canvas: document.size, package: package) }
        catch { fail(error); return }
        paintFill(area, color: color, opacity: opacity, onto: layer, label: "Stroke")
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
        guard let sel = selection else { NSSound.beep(); return }
        guard let b = selectionBounds?.integral, b.width >= 1, b.height >= 1 else { NSSound.beep(); return }
        crop(to: b)
        // geometry was mapped with the canvas; frozen rasters can't be
        if !DocumentSelection.isVector(sel) { previousSelection = selection; selection = nil }
    }

    /// Select ▸ Save Selection.
    func saveSelection(name: String) {
        guard let s = selection else { NSSound.beep(); return }
        let n = name.trimmingCharacters(in: .whitespaces).isEmpty ? "Alpha \(document.savedSelections.count + 1)" : name
        change(label: "Save Selection") { $0.savedSelections.append(NamedSelection(name: n, mask: s)) }
    }

    /// Select ▸ Load Selection.
    func loadSelection(_ id: UUID, op: SelectionOp) {
        guard let s = document.savedSelections.first(where: { $0.id == id }) else { return }
        setSelection(s.mask, op: op, label: "Load Selection")
    }

    /// ⌘-click a layer/mask thumbnail: its pixels' transparency (`mask`: its layer mask; `vector`:
    /// its vector mask) as a selection, combined by `op`.
    func loadLayerAsSelection(_ id: UUID, mask: Bool, op: SelectionOp, vector: Bool = false) {
        guard let layer = document.layer(id) else { return }
        let size = document.size
        let r = DocumentSelection.rasterSize(canvas: size)
        let k = CGFloat(r.width) / size.width
        let d = document
        var grey: CIImage?
        if vector {
            grey = renderer.vectorMaskImage(id, in: d, scale: k)
        } else if mask || layer.content.transform == nil {
            if let m = renderer.maskImage(id, in: d, scale: k) { grey = m }
            else if !mask { grey = DocumentSelection.image(DocumentSelection.all, width: r.width, height: r.height, rasters: nil) }
        } else {
            grey = DocumentSelection.alphaAsGrey(renderer.render(d, layers: [id], scale: k))
        }
        guard let g = grey else { NSSound.beep(); return }
        let ext = CGRect(x: 0, y: 0, width: r.width, height: r.height)
        let img = g.composited(over: CIImage(color: .black)).cropped(to: ext)
        do { setSelection(try DocumentSelection.frozenSelection(img, into: package), op: op, label: "Load Selection") } catch { fail(error) }
    }
}
