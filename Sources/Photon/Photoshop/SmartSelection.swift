import AppKit
import PhotonCore
import SwiftUI

// Owner: smart-selection agent. Magic Wand, Quick Selection, Select ▸ Color Range…, Select ▸
// Modify (Expand, Contract, Feather ⇧F6, Smooth, Border), Select ▸ Subject / Sky, and Object
// Selection making a selection. The tools live in SmartSelection/, the pixel work in PhotonCore
// (SmartSelection*.swift).
//
// Every image-derived selection is frozen: the result is a grey PNG in the package's masks/
// folder and the selection is `Mask(base: 0, items: [.add .raster(id)])`, like the AI masks.

extension DocumentModel {
    /// The picture smart selections read (composite, or the active layer with Sample All Layers
    /// off) at ≤ `maxEdge`, cached until the document changes.
    func selectionSource(sampleAll: Bool, maxEdge: CGFloat) async -> RGBABitmap {
        let layer = sampleAll ? nil : activeLayerID
        let key = "\(id)|\(revision)|\(layer?.uuidString ?? "all")|\(Int(maxEdge))"
        let st = SmartSelectionState.shared
        if let hit = st.cachedSource(key) { return hit }
        let d = document, r = renderer
        let bmp = await Task.detached(priority: .userInitiated) {
            SmartSelectionEngine.source(doc: d, renderer: r, layer: layer, maxEdge: maxEdge)
        }.value
        st.cacheSource(key, bmp)
        return bmp
    }

    /// Makes a frozen raster the selection (or combines it), reporting a failure.
    func applyFrozenSelection(_ result: Result<String, Error>, op: SelectionOp, label: String) {
        switch result {
        case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
        case .success(let id): setSelection(SmartSelectionEngine.mask(id), op: op, label: label)
        }
    }

    /// Magic Wand at a canvas point.
    func magicWand(at p: CGPoint, op: SelectionOp) async {
        let st = SmartSelectionState.shared
        let src = await selectionSource(sampleAll: st.sampleAllLayers, maxEdge: SmartSelectionEngine.wandEdge)
        let c = document.canvas
        let tol = st.tolerance, contiguous = st.contiguous, aa = st.antiAlias, pkg = package
        let result: Result<String, Error>? = await Task.detached(priority: .userInitiated) {
            SmartSelectionEngine.wand(src, at: p, canvas: c, tolerance: tol, contiguous: contiguous, antiAlias: aa)
                .map { s in Result { try SmartSelectionEngine.freeze(s, into: pkg) } }
        }.value
        if let result { applyFrozenSelection(result, op: op, label: "Magic Wand") }
    }

    /// Select ▸ Modify (pixel amounts at 100%).
    func modifySelection(_ m: SelectionModify) {
        Task { await modifySelectionNow(m) }
    }

    func modifySelectionNow(_ m: SelectionModify) async {
        guard let sel = selection, m.amount > 0 else { return }
        let st = SmartSelectionState.shared
        guard st.busy == nil else { return }
        st.busy = m.label
        defer { st.busy = nil }
        let d = document, r = renderer, pkg = package
        let result: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            let out = SmartSelectionEngine.modified(sel, m, doc: d, renderer: r)
            return Result { try SmartSelectionEngine.freeze(out, into: pkg) }
        }.value
        applyFrozenSelection(result, op: .replace, label: m.label)
    }

    /// Select ▸ Subject / Sky (whole composite, frozen into the package like AI masks).
    func selectSubject() { Task { await aiSelection(.subject, label: "Select Subject") } }
    func selectSky() { Task { await aiSelection(.sky, label: "Select Sky") } }

    /// Object Selection with nothing mask-targeted: the object in `box` (canvas px) as a selection.
    func selectObjectAsSelection(_ box: CGRect, op: SelectionOp) {
        let c = document.canvas
        let W = Double(c.width), H = Double(c.height)
        let x0 = max(0, box.minX / W), y0 = max(0, box.minY / H), x1 = min(1, box.maxX / W), y1 = min(1, box.maxY / H)
        guard x1 > x0, y1 > y0 else { return }
        Task { await aiSelection(.object(x: x0, y: y0, w: x1 - x0, h: y1 - y0), label: "Object Selection", op: op) }
    }

    /// Runs an AI mask on the composite and makes it the selection. Select Subject (and
    /// anything reading the subject) runs on the engine chosen in Settings or the options bar's
    /// Cloud / Device menu, or on `subject` when given.
    func aiSelection(_ shape: MaskShape, label: String, op: SelectionOp = .replace, subject: SubjectEngineChoice = .auto) async {
        let st = SmartSelectionState.shared
        guard st.busy == nil else { return }
        st.busy = DocumentMasks.usesSubject(shape) ? SubjectEngineUI.busyLabel(label, choice: subject) : label
        defer { st.busy = nil }
        let d = document, r = renderer, pkg = package
        let result: Result<(String, Bool, String?), Error> = await Task.detached(priority: .userInitiated) {
            let (m, notice) = await SmartSelectionEngine.ai(shape, doc: d, renderer: r, subject: subject)
            return Result { (try SmartSelectionEngine.freeze(m, into: pkg), !m.isEmpty, notice) }
        }.value
        if case .success(let (_, _, notice)) = result { DocumentSession.shared.showNotice(notice) }
        switch result {
        case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
        case .success(let (id, found, _)):
            // Photoshop leaves the selection alone when there's nothing to select
            guard found else { DocumentSession.shared.alert = "\(label): nothing was found to select."; return }
            setSelection(SmartSelectionEngine.mask(id), op: op, label: label)
        }
    }

    /// Select ▸ Color Range… on the composite.
    /// With `intoMask` (opened from the mask's Properties) the result becomes the active layer's mask instead.
    func colorRangeSelect(mode: ColorRangeSelect.Mode, add: [RGB], subtract: [RGB], fuzziness: Double, invert: Bool,
                          intoMask: Bool = false) async {
        let st = SmartSelectionState.shared
        guard st.busy == nil else { return }
        st.busy = "Color Range"
        defer { st.busy = nil }
        let src = await selectionSource(sampleAll: true, maxEdge: SmartSelectionEngine.wandEdge)
        let pkg = package
        let result: Result<(String, Bool), Error> = await Task.detached(priority: .userInitiated) {
            let s = SmartSelectionEngine.colorRange(src, mode: mode, add: add, subtract: subtract, fuzziness: fuzziness, invert: invert)
            return Result { (try SmartSelectionEngine.freeze(s, into: pkg), s.isEmpty) }
        }.value
        switch result {
        case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
        case .success(let (id, empty)):
            if empty { DocumentSession.shared.alert = "No pixels are more than 50% selected."; return }
            if intoMask { applySelectionToMask(SmartSelectionEngine.mask(id), label: "Color Range") }
            else { setSelection(SmartSelectionEngine.mask(id), op: .replace, label: "Color Range") }
        }
    }
}
