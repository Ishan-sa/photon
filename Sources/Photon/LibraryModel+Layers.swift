import Foundation
import PhotonCore

/// Layer and mask editing on the current photo.
extension LibraryModel {
    var selectedLayer: Layer? {
        guard let id = selectedLayerID else { return nil }
        return edit.layers.first { $0.id == id }
    }

    var selectedLayerIndex: Int? {
        guard let id = selectedLayerID else { return nil }
        return edit.layers.firstIndex { $0.id == id }
    }

    /// Eraser paints the opposite colour of the brush.
    var effectivePaintReveals: Bool { tool == .eraser ? !paintReveals : paintReveals }

    // MARK: Layers

    /// Adds a layer above the selected one (or on top) and selects it.
    func addLayer(_ kind: Adjustment.Kind) {
        let count = edit.layers.filter { $0.adjustment.kind == kind }.count
        let layer = Layer(kind.defaultAdjustment, name: count == 0 ? kind.label : "\(kind.label) \(count + 1)")
        change { e in
            let at = selectedLayerIndex.map { $0 + 1 } ?? e.layers.count
            e.layers.insert(layer, at: min(at, e.layers.count))
        }
        selectedLayerID = layer.id
    }

    func updateLayer(_ id: UUID, _ body: (inout Layer) -> Void) {
        change { e in
            guard let i = e.layers.firstIndex(where: { $0.id == id }) else { return }
            body(&e.layers[i])
        }
    }

    /// Changes a layer without an undo step; wrap in beginChange()/endChange() (sliders do).
    func updateLayerLive(_ id: UUID, _ body: (inout Layer) -> Void) {
        var e = edit
        guard let i = e.layers.firstIndex(where: { $0.id == id }) else { return }
        body(&e.layers[i])
        edit = e
    }

    func deleteSelectedLayer() {
        guard let i = selectedLayerIndex else { return }
        change { $0.layers.remove(at: i) }
        let layers = edit.layers
        selectedLayerID = layers.isEmpty ? nil : layers[max(0, min(i, layers.count) - 1)].id
        if layers.isEmpty { showMaskOverlay = false }
    }

    func duplicateSelectedLayer() {
        guard let i = selectedLayerIndex else { return }
        var copy = edit.layers[i]
        copy.id = UUID()
        copy.name += " copy"
        change { $0.layers.insert(copy, at: i + 1) }
        selectedLayerID = copy.id
    }

    /// Moves the selected layer up (+1) or down (−1) the stack.
    func moveSelectedLayer(_ delta: Int) {
        guard let i = selectedLayerIndex else { return }
        let j = i + delta
        guard j >= 0, j < edit.layers.count else { return }
        change { $0.layers.swapAt(i, j) }
    }

    /// Moves layers shown top-first (the panel's order) like List.onMove.
    func moveLayers(fromDisplay source: IndexSet, toDisplay destination: Int) {
        change { e in
            var shown = Array(e.layers.reversed())
            shown.move(fromOffsets: source, toOffset: destination)
            e.layers = shown.reversed()
        }
    }

    // MARK: Masks

    func setMask(_ id: UUID, _ body: (inout Mask) -> Void) {
        updateLayer(id) { l in
            var m = l.mask ?? Mask()
            body(&m)
            l.mask = m
        }
    }

    func removeMask(_ id: UUID) {
        updateLayer(id) { $0.mask = nil }
        showMaskOverlay = false
    }

    /// Select Subject: replaces the mask with the subject (or adds/subtracts it). The subject
    /// comes from the engine chosen in Settings (Cloud or Device), worked out first when it isn't
    /// Apple Vision.
    func selectSubject(_ op: SelectionOp?, layer id: UUID) {
        withSubject("Select Subject") { [weak self] in
            self?.setMask(id) { m in
                m.combine(op ?? .replace, .subject)
            }
        }
    }

    /// The layer a mask tool paints on. With Develop selected, painting starts a new
    /// Light & Color layer whose mask is empty (Lightroom-style local adjustment).
    private func paintTarget() -> UUID {
        if let l = selectedLayer { return l.id }
        let layer = Layer(.develop(LocalDevelop()), name: "Local Light & Color")
        var e = edit
        var l = layer
        l.mask = Mask(base: 0)
        e.layers.append(l)
        edit = e
        selectedLayerID = layer.id
        paintReveals = true
        return layer.id
    }

    /// Intersect Mask With: the tool's next drag (with the Brush: its strokes, until another tool) keeps the
    /// mask within what it draws.
    func intersectMask(_ id: UUID, with t: Tool) {
        goToDevelop()
        selectedLayerID = id
        tool = t
        intersecting = MaskIntersect(layer: id, tool: t)
    }

    /// Whether the tool draws what the selected mask is kept within.
    var isIntersecting: Bool {
        guard let i = intersecting, i.layer == selectedLayerID else { return false }
        return i.tool == tool || i.tool == .brush && tool == .eraser
    }

    /// Picking a mask tool ends an Intersect, except between the brush and its eraser. The hand and the
    /// zoom don't.
    func toolChanged(from old: Tool) {
        guard let i = intersecting, tool.paintsMask || tool == .eyedropper else { return }
        if i.tool == .brush, tool == .eraser || tool == .brush && old == .eraser { return }
        intersecting = nil
    }

    /// Starts a mask item from a tool gesture (inside beginChange/endChange).
    /// `erase` (⌥ held, Lightroom's erase) paints the other way.
    func beginMaskItem(_ shape: MaskShape, erase: Bool = false) {
        beginChange()
        let id = paintTarget()
        let op: MaskOp = effectivePaintReveals != erase ? .add : .subtract
        let intersects = isIntersecting, rubs = erase || tool == .eraser
        if intersects, intersecting?.tool != .brush { intersecting = nil }           // one gradient, then as before
        updateLayerLive(id) { l in
            var m = l.mask ?? Mask()
            if intersects, case .stroke(let s) = shape { m.intersectBrush(s, erase: rubs) }
            else if intersects { m.combine(.intersect, shape) }
            else { m.paint(op, shape) }              // white reveals and black hides, after an Invert too
            l.mask = m
        }
    }

    /// Replaces the item the current gesture is drawing.
    func updateLastMaskItem(_ shape: MaskShape) {
        guard let id = selectedLayerID else { return }
        updateLayerLive(id) { l in
            guard var m = l.mask, !m.items.isEmpty else { return }
            m.items[m.items.count - 1].shape = shape
            l.mask = m
        }
    }

    var lastMaskShape: MaskShape? { selectedLayer?.mask?.items.last?.shape }
}

/// A mask being intersected with what a tool draws.
struct MaskIntersect: Equatable {
    var layer: UUID
    var tool: Tool
}

extension LibraryModel {
    /// Eyedropper click at a normalised point: picks a colour range for the selected layer's
    /// mask, or (on Develop) sets white balance so that spot becomes neutral.
    func eyedropper(at p: CGPoint) {
        guard let src = source, src.url == current?.master, p.x >= 0, p.y >= 0, p.x <= 1, p.y <= 1 else { return }
        let e = edit
        if let layer = selectedLayer {
            let c = AutoWhiteBalance.sampleColor(src, e, at: p)
            let intersects = isIntersecting
            intersecting = nil
            setMask(layer.id) { m in
                if intersects { m.combine(.intersect, .colorRange(color: c, range: 0.3)) } else { m.addRange(.colorRange(color: c, range: 0.3)) }
            }
        } else {
            let wb = AutoWhiteBalance.estimate(src, e, at: p)
            change { $0.light.temperature = wb.temperature; $0.light.tint = wb.tint }
        }
    }
}

// MARK: - Clone Stamp / Healing Brush

extension LibraryModel {
    /// ⌥-click: where clone/heal strokes copy from.
    func setCloneSource(_ p: CGPoint) {
        cloneSource = p
        cloneOffset = nil
    }

    /// The Retouch layer strokes go on: the selected one, or a new one above the selection.
    private func retouchTarget() -> UUID {
        if let l = selectedLayer, case .retouch = l.adjustment { return l.id }
        let layer = Layer(.retouch(Retouch()))
        var e = edit
        let at = selectedLayerIndex.map { $0 + 1 } ?? e.layers.count
        e.layers.insert(layer, at: min(at, e.layers.count))
        edit = e
        selectedLayerID = layer.id
        return layer.id
    }

    /// Starts a clone/heal stroke at `p` (inside beginChange/endChange). Returns false when
    /// the Clone Stamp has no source yet.
    @discardableResult
    func beginRetouch(at p: CGPoint, imageWidth: Double) -> Bool {
        let heal = tool == .heal
        var offset: CGPoint
        if let o = cloneOffset, cloneAligned {
            offset = o
        } else if let s = cloneSource {
            offset = CGPoint(x: s.x - p.x, y: s.y - p.y)
        } else if heal {
            offset = .zero          // spot heal: the source is chosen when the stroke ends
        } else {
            alert = "⌥-click where the Clone Stamp should copy from first."
            return false
        }
        if cloneSource != nil { cloneOffset = offset }
        beginChange()
        let id = retouchTarget()
        let stroke = BrushStroke(points: [CurvePoint(p.x, p.y)], size: brushSize / imageWidth,
                                 hardness: brushHardness / 100, flow: 1, opacity: brushOpacity / 100)
        updateLayerLive(id) { l in
            guard case .retouch(var r) = l.adjustment else { return }
            r.strokes.append(RetouchStroke(heal: heal, stroke: stroke, dx: offset.x, dy: offset.y))
            l.adjustment = .retouch(r)
        }
        return true
    }

    var lastRetouchStroke: RetouchStroke? {
        guard let l = selectedLayer, case .retouch(let r) = l.adjustment else { return nil }
        return r.strokes.last
    }

    func updateLastRetouch(_ body: (inout RetouchStroke) -> Void) {
        guard let id = selectedLayerID else { return }
        updateLayerLive(id) { l in
            guard case .retouch(var r) = l.adjustment, !r.strokes.isEmpty else { return }
            body(&r.strokes[r.strokes.count - 1])
            l.adjustment = .retouch(r)
        }
    }
}

extension LibraryModel {
    /// Spot healing: picks a source for the last heal stroke from nearby texture.
    func autoHealLastStroke() {
        guard let src = source, src.url == current?.master, let s = lastRetouchStroke, s.heal, s.dx == 0, s.dy == 0 else { return }
        var e = edit
        // the composite under the retouch layer is what the stroke samples
        if let i = selectedLayerIndex { e.layers = Array(e.layers.prefix(i)) }
        e.crop = CropRect()
        let off = SpotHeal.bestOffset(for: s.stroke, in: Pipeline.render(src, e, maxDimension: 1024))
        updateLastRetouch { $0.dx = off.x; $0.dy = off.y; $0.finds = true }
    }
}
