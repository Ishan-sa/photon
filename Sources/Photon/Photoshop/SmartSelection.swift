import AppKit
import CoreImage
import PhotonCore
import SwiftUI

// Owner: smart-selection agent. Magic Wand, Quick Selection, Select ▸ Color Range…, Select ▸
// Modify (Expand, Contract, Feather ⇧F6, Smooth, Border), Select ▸ Subject / Sky, and Object
// Selection making a selection. The tools live in SmartSelection/, the pixel work in PhotonCore
// (SmartSelection*.swift).
//
// Every image-derived selection is frozen: the result is a grey PNG in the package's masks/
// folder and the selection is `Mask(base: 0, items: [.add .raster(id)])`, like the AI masks.

enum SelectionModify: Equatable {
    case expand(Double), contract(Double), feather(Double), smooth(Double), border(Double)

    /// From the sheet's kind ("expand", "contract", "feather", "smooth", "border").
    init?(kind: String, amount: Double) {
        switch kind {
        case "expand": self = .expand(amount)
        case "contract": self = .contract(amount)
        case "feather": self = .feather(amount)
        case "smooth": self = .smooth(amount)
        case "border": self = .border(amount)
        default: return nil
        }
    }

    var amount: Double {
        switch self { case .expand(let a), .contract(let a), .feather(let a), .smooth(let a), .border(let a): a }
    }

    /// The History step's name, as Photoshop has it.
    var label: String {
        switch self {
        case .expand: "Expand"
        case .contract: "Contract"
        case .feather: "Feather"
        case .smooth: "Smooth"
        case .border: "Border"
        }
    }

    /// Applies to a bitmap whose pixels are `k` canvas px each.
    func apply(_ s: SelectionMatte, k: Double) -> SelectionMatte {
        let a = amount * k
        switch self {
        case .expand: return SelectionMorphology.expand(s, by: a)
        case .contract: return SelectionMorphology.contract(s, by: a)
        case .feather: return SelectionMorphology.feather(s, radius: a)
        case .smooth: return SelectionMorphology.smooth(s, radius: max(1, Int(a.rounded())))
        case .border: return SelectionMorphology.border(s, width: a)
        }
    }
}

/// Pixel jobs for the smart selections: plain functions on values, so they run off the main thread.
enum SmartSelectionEngine {
    /// Long edge Magic Wand and Color Range work at.
    static let wandEdge: CGFloat = 2048
    /// Long edge Quick Selection works at (it runs while you drag).
    static let quickEdge: CGFloat = 1024
    /// Long edge Select ▸ Modify works at (like frozen AI masks).
    static let modifyEdge: CGFloat = 2048

    static func size(_ c: DocCanvas, maxEdge: CGFloat) -> (w: Int, h: Int, k: CGFloat) {
        let W = CGFloat(c.width), H = CGFloat(c.height)
        let k = min(1, maxEdge / max(W, H, 1))
        return (max(1, Int((W * k).rounded())), max(1, Int((H * k).rounded())), k)
    }

    /// What the tools sample: the composite, or one layer (on transparency), in sRGB at ≤ `maxEdge`.
    static func source(doc: PhotonDocument, renderer: DocumentRenderer, layer: UUID?, maxEdge: CGFloat) -> RGBABitmap {
        let s = size(doc.canvas, maxEdge: maxEdge)
        let img = layer.map { renderer.render(doc, layers: [$0], scale: s.k) } ?? renderer.render(doc, scale: s.k)
        return RGBABitmap(ciImage: img.cropped(to: CGRect(x: 0, y: 0, width: s.w, height: s.h)))
    }

    /// The selection `sel` (canvas-normalised) as a `w × h` matte (via `DocumentSelection`).
    static func bitmap(_ sel: Mask, doc: PhotonDocument, renderer: DocumentRenderer, width w: Int, height h: Int) -> SelectionMatte {
        SelectionMatte(DocumentSelection.bitmap(sel, width: w, height: h, rasters: DocumentSelection.rasters(renderer.package)))
    }

    /// Freezes the matte as a selection raster (in the package's masks/ and in memory, so the live
    /// selection survives garbage collection) and returns its id.
    static func freeze(_ s: SelectionMatte, into package: DocumentPackage) throws -> String {
        try DocumentSelection.freeze(s.bitmap, into: package)
    }

    /// A selection made of one frozen raster.
    static func mask(_ id: String) -> Mask { Mask(base: 0, items: [MaskItem(.add, .raster(id: id))]) }

    /// A grey picture of a selection (white = selected), for previews.
    static func greyImage(_ s: SelectionMatte) -> CGImage? { s.cgImage() }

    /// The selection as a translucent tint (blue, or red for subtracting), for live previews.
    static func tint(_ s: SelectionMatte, subtract: Bool) -> CGImage? {
        let n = s.width * s.height
        guard n > 0 else { return nil }
        var px = [UInt8](repeating: 0, count: n * 4)
        let (r, g, b): (Float, Float, Float) = subtract ? (235, 60, 60) : (40, 140, 255)
        s.values.withUnsafeBufferPointer { v in
            px.withUnsafeMutableBufferPointer { p in
                for i in 0..<n where v[i] > 0 {
                    let a = v[i] * 0.45
                    p[i * 4] = UInt8(r * a); p[i * 4 + 1] = UInt8(g * a); p[i * 4 + 2] = UInt8(b * a); p[i * 4 + 3] = UInt8(255 * a)
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: s.width, height: s.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: s.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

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
        let x = Int((p.x * CGFloat(src.width) / CGFloat(c.width)).rounded(.down))
        let y = Int((p.y * CGFloat(src.height) / CGFloat(c.height)).rounded(.down))
        guard x >= 0, y >= 0, x < src.width, y < src.height else { return }
        let tol = Int(st.tolerance.rounded()), contiguous = st.contiguous, aa = st.antiAlias, pkg = package
        let result: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            var s = MagicWand.select(src, x: x, y: y, tolerance: tol, contiguous: contiguous)
            if aa { s = s.antialiased() }
            return Result { try SmartSelectionEngine.freeze(s, into: pkg) }
        }.value
        applyFrozenSelection(result, op: op, label: "Magic Wand")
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
            let s = SmartSelectionEngine.size(d.canvas, maxEdge: SmartSelectionEngine.modifyEdge)
            let bmp = SmartSelectionEngine.bitmap(sel, doc: d, renderer: r, width: s.w, height: s.h)
            let out = m.apply(bmp, k: Double(s.k))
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
            let s = SmartSelectionEngine.size(d.canvas, maxEdge: DocumentMasks.frozenMaxEdge)
            let base = r.render(d, scale: s.k).cropped(to: CGRect(x: 0, y: 0, width: s.w, height: s.h))
            let (grey, notice) = await DocumentMasks.compute(shape, base: base, key: UUID().uuidString, subject: subject)
            let m = SelectionMatte(ciImage: grey.cropped(to: base.extent))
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
            let s = ColorRangeSelect.select(LabImage(src), mode: mode, add: add.map(LabImage.lab), subtract: subtract.map(LabImage.lab),
                                            fuzziness: fuzziness, invert: invert)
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
