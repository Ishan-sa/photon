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
        guard selection != nil else { return false }
        guard let o = SelectionOutlines.shared.outline(doc: self, scale: viewScale, wait: true) else { return false }
        return o.contains(p, using: .evenOdd)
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

    // MARK: Selections as masks on layers

    /// The selection normalised to `space`: its own items when they map, else one frozen raster.
    func selectionMask(_ sel: Mask, in space: DocumentMaskSpace) throws -> Mask {
        if let m = DocumentSelection.mapped(sel, canvas: document.size, to: space) { return m }
        let img = DocumentSelection.image(sel, canvas: document.size, in: space, rasters: selectionRasters)
        return try DocumentSelection.frozenSelection(img, into: package)
    }

    /// Paints `sel` onto a mask in `space`: `.add` reveals it, `.subtract` hides it.
    func paint(_ sel: Mask, _ op: MaskOp, onto m: inout Mask, space: DocumentMaskSpace) throws {
        if DocumentSelection.isAll(sel) { m = Mask(base: op == .add ? 1 : 0); return }
        var s = try selectionMask(sel, in: space)
        if !DocumentSelection.isUnion(s) {
            let img = DocumentSelection.image(s, width: rasterW(space), height: rasterH(space), rasters: selectionRasters)
            s = try DocumentSelection.frozenSelection(img, into: package)
        }
        m.items += s.items.map { MaskItem(op, $0.shape) }
    }

    private func rasterW(_ sp: DocumentMaskSpace) -> Int { DocumentSelection.rasterSize(canvas: sp.size).width }
    private func rasterH(_ sp: DocumentMaskSpace) -> Int { DocumentSelection.rasterSize(canvas: sp.size).height }

    /// The space a new linked mask on `layer` would use.
    func linkedMaskSpace(_ layer: DocLayer, in d: PhotonDocument) -> DocumentMaskSpace {
        var l = layer
        l.mask = LayerMask(Mask(), linked: true)
        return DocumentMaskSpace(layer: l, in: d)
    }

    /// The space `layer`'s existing (or new, linked) mask uses.
    func maskSpace(_ layer: DocLayer, in d: PhotonDocument) -> DocumentMaskSpace {
        layer.mask == nil ? linkedMaskSpace(layer, in: d) : DocumentMaskSpace(layer: layer, in: d)
    }

    private func fail(_ error: Error) { DocumentSession.shared.alert = error.localizedDescription }

    // MARK: ⌘J / ⇧⌘J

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
        guard let layer = activeLayer else { DocumentSession.shared.alert = "Select a layer first."; return }
        if cut, !layer.locks.canPaint || layer.locks.all { DocumentSession.shared.alert = "“\(layer.name)” is locked."; return }
        var copyMask: LayerMask
        var cutMask: LayerMask?
        do {
            let d = document
            switch layer.content {
            case .adjustment, .fill, .group:
                // the adjustment (fill, group) limited to the selection, within its own mask
                let space = DocumentMaskSpace(canvas: d.canvas)
                var lm = layer.mask ?? LayerMask(Mask(base: 1), linked: false)
                if lm.mask.isTrivial { lm.mask = try selectionMask(sel, in: space); lm.recipes = [:] }
                else { try paint(DocumentSelection.inverse(sel), .subtract, onto: &lm.mask, space: maskSpace(layer, in: d)) }
                copyMask = lm
            default:
                // Photoshop copies the layer's pixels, not its mask: the copy's mask is the selection
                copyMask = LayerMask(try selectionMask(sel, in: linkedMaskSpace(layer, in: d)), linked: true)
            }
            if cut {
                let space = maskSpace(layer, in: d)
                var lm = layer.mask ?? LayerMask(Mask(base: 1), linked: true)
                try paint(sel, .subtract, onto: &lm.mask, space: space)
                cutMask = lm
            }
        } catch { fail(error); return }
        var newID: UUID?
        change(label: cut ? "Layer via Cut" : "Layer via Copy") { d in
            var c = DocumentLayerOps.freshCopy(layer)
            c.name = d.nextLayerName()
            if c.isBackground { c.isBackground = false; c.locks = LayerLocks() }
            c.mask = copyMask
            if cut, let cutMask {
                Self.makeMaskable(&d, layer.id)
                d.update(layer.id) { $0.mask = cutMask }
            }
            d.insert(c, above: layer.id)
            newID = c.id
        }
        if let newID { selectedLayerIDs = [newID]; targetsMask = false }
    }

    // MARK: Delete, Fill, Stroke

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
        guard let sel = selection else { return }
        guard let layer = activeLayer else { DocumentSession.shared.alert = "Select a layer first."; return }
        guard !layer.locks.all else { DocumentSession.shared.alert = "“\(layer.name)” is locked."; return }
        let d = document
        var lm = layer.mask ?? LayerMask(Mask(base: 1), linked: true)
        do { try paint(sel, .subtract, onto: &lm.mask, space: maskSpace(layer, in: d)) } catch { fail(error); return }
        let mask = lm
        change(label: "Clear") { d in
            Self.makeMaskable(&d, layer.id)
            d.update(layer.id) { $0.mask = mask }
        }
    }

    /// Edit ▸ Fill: `color` at `opacity` into the selection (everything without one). A targeted
    /// mask (and adjustment/fill layers) get its grey; a paint layer gets a `PaintFill`; other
    /// layers get a new paint layer above holding the fill.
    func fillSelection(_ color: RGB, opacity: Double = 1, label: String = "Fill") {
        let sel = selection ?? DocumentSelection.all
        guard let layer = activeLayer else { DocumentSession.shared.alert = "Select a layer first."; return }
        guard !layer.locks.all else { DocumentSession.shared.alert = "“\(layer.name)” is locked."; return }
        let d = document
        let o = min(max(opacity, 0), 1)
        if paintsMask(layer) {
            let space = maskSpace(layer, in: d)
            var lm = layer.mask ?? LayerMask(Mask(base: 1), linked: true)
            let g = DocumentMasks.grey(color)
            do {
                if o >= 1, g <= 0.001 { try paint(sel, .subtract, onto: &lm.mask, space: space) }
                else if o >= 1, g >= 0.999 { try paint(sel, .add, onto: &lm.mask, space: space) }
                else {
                    // m(1 − oS), then + o·g·S
                    let s = DocumentSelection.image(sel, canvas: d.size, in: space, rasters: selectionRasters)
                    func scaled(_ k: Double) -> CIImage {
                        s.applyingFilter("CIColorMatrix", parameters: [
                            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: k, y: 0, z: 0, w: 0),
                            "inputBVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                        ]).cropped(to: s.extent)
                    }
                    lm.mask.items.append(MaskItem(.subtract, .raster(id: try DocumentSelection.freeze(scaled(o), into: package))))
                    if g > 0.001 { lm.mask.items.append(MaskItem(.add, .raster(id: try DocumentSelection.freeze(scaled(o * g), into: package)))) }
                }
            } catch { fail(error); return }
            let mask = lm
            change(label: label) { d in
                Self.makeMaskable(&d, layer.id)
                d.update(layer.id) { $0.mask = mask }
            }
            return
        }
        paintFill(sel, color: color, opacity: o, onto: layer, label: label)
    }

    /// A `PaintFill` of `area` (canvas-normalised) onto `layer` if it is a paint layer that can be
    /// painted, else onto a new paint layer above it.
    private func paintFill(_ area: Mask, color: RGB, opacity: Double, onto layer: DocLayer, label: String) {
        let d = document
        var target: DocLayer
        var isNew = false
        if case .paint = layer.content, layer.locks.canPaint {
            target = layer
        } else {
            target = DocumentLayerOps.makePixelLayer(in: d)
            isNew = true
        }
        let space = DocumentMaskSpace(layer: target, in: d, linked: true)
        let fill: PaintFill
        do { fill = PaintFill(color: color, area: try selectionMask(area, in: space), opacity: opacity) } catch { fail(error); return }
        var newID: UUID?
        change(label: label) { d in
            if isNew {
                target.content = Self.adding(fill, to: target.content)
                newID = DocumentLayerOps.insertNew(target, active: layer.id, in: &d)
            } else {
                d.update(target.id) { $0.content = Self.adding(fill, to: $0.content) }
            }
        }
        if let newID { selectedLayerIDs = [newID]; targetsMask = false }
    }

    private static func adding(_ f: PaintFill, to c: LayerContent) -> LayerContent {
        guard case .paint(var p) = c else { return c }
        p.fills.append(f)
        return .paint(p)
    }

    /// Edit ▸ Stroke: a band `width` px wide along the selection edge (inside, centred or
    /// outside) in `color`, onto the active paint layer or a new one.
    func strokeSelection(width: Double, color: RGB, alignment: StrokeAlignment, opacity: Double = 1) {
        guard let sel = selection else { NSSound.beep(); return }
        guard let layer = activeLayer else { DocumentSession.shared.alert = "Select a layer first."; return }
        let size = document.size
        let r = DocumentSelection.rasterSize(canvas: size)
        let k = Double(r.width) / Double(size.width)
        let grey = DocumentSelection.image(sel, width: r.width, height: r.height, rasters: selectionRasters)
        let band = DocumentSelection.strokeBand(grey, width: width * k, alignment: alignment)
        let area: Mask
        do { area = try DocumentSelection.frozenSelection(band, into: package) } catch { fail(error); return }
        paintFill(area, color: color, opacity: min(max(opacity, 0), 1), onto: layer, label: "Stroke")
    }

    // MARK: Masks, crop, saved selections

    /// Adds a layer mask that reveals the selection (`hide`: hides it), then deselects.
    func maskFromSelection(hide: Bool) {
        guard let sel = selection else { addMask(revealAll: !hide); return }
        guard let layer = activeLayer else { DocumentSession.shared.alert = "Select a layer first."; return }
        if let m = layer.mask, !m.mask.isTrivial {
            DocumentSession.shared.alert = "“\(layer.name)” already has a layer mask."
            return
        }
        let d = document
        let lm: LayerMask
        do {
            let space = layer.mask.map { _ in DocumentMaskSpace(layer: layer, in: d) } ?? linkedMaskSpace(layer, in: d)
            var x = layer.mask ?? LayerMask(Mask(), linked: true)
            x.mask = try selectionMask(hide ? DocumentSelection.inverse(sel) : sel, in: space)
            x.recipes = [:]
            lm = x
        } catch { fail(error); return }
        change(label: hide ? "Hide Selection" : "Reveal Selection") { d in
            Self.makeMaskable(&d, layer.id)
            d.update(layer.id) { $0.mask = lm }
        }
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
