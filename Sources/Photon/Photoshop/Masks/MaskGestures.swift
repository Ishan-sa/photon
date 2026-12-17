import AppKit
import PhotonCore
import SwiftUI

// Owner: mask-gestures agent. Photoshop's Layers-panel gestures on masks, as document commands
// (each one History step named as Photoshop names it). The panel, the Properties panel, the
// Layer menu and the harness call these; the maths lives in PhotonCore's `DocumentMasks`.

/// Which thumbnail of a row a gesture is on.
enum LayerThumbPart: Equatable { case content, mask, vector }

extension DocumentModel {
    private var isHarness: Bool { CommandLine.arguments.contains("--harness") }

    private func report(_ error: Error) { DocumentSession.shared.alert = error.localizedDescription }

    // MARK: Targets

    /// The active layer's vector mask thumbnail is targeted (its own white frame).
    var targetsVectorMask: Bool {
        guard let id = activeLayerID, !targetsMask else { return false }
        return maskToolState.vectorTarget == id && activeLayer?.vectorMask != nil
    }

    /// A plain click on a thumbnail: selects the layer and targets that part.
    func target(_ part: LayerThumbPart, of id: UUID) {
        if selectedLayerIDs != [id] { select([id]) }
        let l = document.layer(id)
        switch part {
        case .content:
            targetsMask = false
            maskToolState.vectorTarget = nil
            maskToolState.viewMaskOnly = false
        case .mask:
            targetsMask = l?.mask != nil
            maskToolState.vectorTarget = nil
        case .vector:
            targetsMask = false
            maskToolState.vectorTarget = l?.vectorMask != nil ? id : nil
            maskToolState.viewMaskOnly = false
        }
    }

    /// ⌘\ : target the active layer's mask.
    func targetLayerMask() {
        guard let l = activeLayer, l.mask != nil else { NSSound.beep(); return }
        target(.mask, of: l.id)
    }

    /// ⌘2 : target the layer's pixels (Photoshop's composite channel); leaves the mask view.
    func targetComposite() {
        guard let l = activeLayer else { return }
        target(.content, of: l.id)
    }

    // MARK: Thumbnail gestures

    /// ⇧-click a mask thumbnail: Disable / Enable Layer Mask (a red X over the thumbnail).
    func toggleMaskEnabled(_ id: UUID, vector: Bool = false) {
        guard let l = document.layer(id) else { return }
        if vector {
            guard let vm = l.vectorMask else { return }
            change(label: vm.enabled ? "Disable Vector Mask" : "Enable Vector Mask") { $0.update(id) { $0.vectorMask?.enabled.toggle() } }
        } else {
            guard let m = l.mask else { return }
            change(label: m.enabled ? "Disable Layer Mask" : "Enable Layer Mask") { $0.update(id) { $0.mask?.enabled.toggle() } }
        }
    }

    /// The chain between the thumbnails: links or unlinks the mask, moving its items between the
    /// layer's space and the canvas so nothing moves on screen.
    func setMaskLinked(_ id: UUID, _ linked: Bool, vector: Bool = false) {
        var failure: Error?
        let what = vector ? "Vector Mask" : "Layer Mask"
        change(label: linked ? "Link \(what)" : "Unlink \(what)") { d in
            guard var l = d.layer(id) else { return }
            do {
                if vector { try DocumentMaskOps.setVectorMaskLinked(linked, layer: &l, in: d) }
                else { try DocumentMaskOps.setMaskLinked(linked, layer: &l, in: d, package: package) }
                d.update(id) { $0 = l }
            } catch { failure = error }
        }
        if let failure { report(failure) }
    }

    func toggleMaskLinked(_ id: UUID, vector: Bool = false) {
        guard let l = document.layer(id) else { return }
        let now = vector ? l.vectorMask?.linked : l.mask?.linked
        if let now { setMaskLinked(id, !now, vector: vector) }
    }

    /// ⌥-click a mask thumbnail: show the mask alone on the canvas (again: back to the image).
    func toggleViewMaskOnly(_ id: UUID) {
        guard document.layer(id)?.mask != nil else { return }
        let on = !(maskToolState.viewMaskOnly && activeLayerID == id)
        target(.mask, of: id)
        maskToolState.viewMaskOnly = on
    }

    /// ⌘-click a thumbnail (⇧ add, ⌥ subtract, ⇧⌥ intersect): its pixels or mask as a selection.
    func loadAsSelection(_ id: UUID, part: LayerThumbPart, op: SelectionOp) {
        guard let l = document.layer(id) else { return }
        switch part {
        case .content: loadLayerAsSelection(id, mask: false, op: op)
        case .mask: if l.mask != nil { loadLayerAsSelection(id, mask: true, op: op) }
        case .vector:
            guard let vm = l.vectorMask else { return }
            setSelection(DocumentMasks.selection(from: vm, layer: l, in: document), op: op, label: "Load Selection")
        }
    }

    /// The selection op for a ⌘-click with these modifiers.
    static func selectionOp(_ m: NSEvent.ModifierFlags) -> SelectionOp {
        switch (m.contains(.shift), m.contains(.option)) {
        case (true, true): .intersect
        case (true, false): .add
        case (false, true): .subtract
        default: .replace
        }
    }

    /// Dropping a dragged mask thumbnail on another row: moves it (⌥: copies it). Asks before
    /// replacing a mask the target already has, as Photoshop does.
    func transferMask(from src: UUID, to dst: UUID, copy: Bool, vector: Bool = false) {
        guard src != dst, let d = document.layer(dst), document.layer(src) != nil else { return }
        guard !d.isBackground else { NSSound.beep(); return }
        let has = vector ? d.vectorMask != nil : d.mask != nil
        if has && !isHarness {
            let a = NSAlert()
            a.messageText = vector ? "Replace vector mask?" : "Replace layer mask?"
            a.addButton(withTitle: "Yes")
            a.addButton(withTitle: "No")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        var failure: Error?
        let label = vector ? (copy ? "Duplicate Vector Mask" : "Move Vector Mask") : (copy ? "Duplicate Layer Mask" : "Move Layer Mask")
        change(label: label) { doc in
            do { try DocumentMasks.transfer(from: src, to: dst, copy: copy, vector: vector, in: &doc, package: package) } catch { failure = error }
        }
        if let failure { report(failure); return }
        select([dst])
        if vector { target(.vector, of: dst) } else { target(.mask, of: dst) }
    }

    // MARK: Add Mask button and vector masks

    /// The Add Mask button: a mask from the selection when there is one, else reveal all (⌥: hide
    /// all). Clicked again on a layer that has a layer mask, it adds a vector mask.
    func addMaskButton(hide: Bool) {
        guard let l = activeLayer else { return }
        if l.mask == nil {
            if selection != nil { maskFromSelection(hide: hide) } else { addMask(revealAll: !hide) }
        } else if l.vectorMask == nil {
            addVectorMask(revealAll: !hide)          // the paths agent's Layer ▸ Vector Mask
            if activeLayer?.vectorMask != nil { target(.vector, of: l.id) }
        } else {
            NSSound.beep()
        }
    }

    /// Changes the active layer's vector mask (Properties: density, feather); one History step.
    func updateVectorMask(label: String, _ body: (inout VectorMask) -> Void) {
        guard let l = activeLayer, l.vectorMask != nil else { return }
        change(label: label) { d in d.update(l.id) { x in if var m = x.vectorMask { body(&m); x.vectorMask = m } } }
    }

    // MARK: Apply Mask

    var canApplyMask: Bool { activeLayer.map(DocumentMasks.canApply) ?? false }

    /// Properties ▸ Apply Mask / Layer ▸ Layer Mask ▸ Apply: bakes the mask into the layer's pixels.
    func applyMask() {
        guard let l = activeLayer, DocumentMasks.canApply(l) else { NSSound.beep(); return }
        var failure: Error?
        let r = renderer
        change(label: "Apply Layer Mask") { d in
            do { try DocumentMasks.apply(l.id, in: &d, renderer: r) } catch { failure = error }
        }
        if let failure { report(failure); return }
        targetsMask = false
        maskToolState.viewMaskOnly = false
    }

    // MARK: Color Range and selections into the mask

    /// Properties ▸ Color Range…: Select ▸ Color Range, with its OK writing to this mask.
    func openColorRangeForMask() {
        guard activeLayer != nil else { return }
        maskToolState.colorRangeForMask = true
        DocumentSession.shared.sheet = .colorRange
    }

    /// For the Color Range sheet when `maskToolState.colorRangeForMask`: a colour range on the active
    /// layer's mask (a blank mask becomes just the range; ⌥ subtracts).
    func applyColorRangeToMask(color: RGB, range: Double, subtract: Bool = false) {
        maskToolState.colorRangeForMask = false
        guard let l = activeLayer else { return }
        change(label: "Color Range") { d in
            Self.makeMaskable(&d, l.id)
            d.update(l.id) { x in
                var lm = x.mask ?? LayerMask(Mask(base: subtract ? 1 : 0))
                if !subtract && lm.mask.isTrivial { lm.mask.base = 0 }
                lm.mask.items.append(MaskItem(subtract ? .subtract : .add, .colorRange(color: color, range: range)))
                x.mask = lm
            }
        }
        targetsMask = true
    }

    /// For the Color Range sheet (or any canvas-normalised result) when it targets the mask: the
    /// selection becomes the active layer's mask (replacing what it had, as Photoshop's OK does).
    func applySelectionToMask(_ sel: Mask, label: String = "Color Range") {
        maskToolState.colorRangeForMask = false
        guard let l = activeLayer else { return }
        var failure: Error?
        change(label: label) { d in
            Self.makeMaskable(&d, l.id)
            guard let cur = d.layer(l.id) else { return }
            let linked = cur.mask?.linked ?? true
            do {
                let m = try DocumentMasks.maskItems(fromSelection: sel, layer: cur, linked: linked, in: d, package: package)
                d.update(l.id) { x in
                    var lm = x.mask ?? LayerMask(linked: linked)
                    lm.mask = m
                    lm.recipes = [:]
                    x.mask = lm
                }
            } catch { failure = error }
        }
        if let failure { report(failure) }
        targetsMask = true
    }

    // MARK: Clipping

    /// ⌥-click on the line under `upper`'s row: clip it to the layer below, or release it.
    func toggleClipLine(above upper: UUID) {
        guard let l = document.layer(upper) else { return }
        guard l.clipped || DocumentLayerOps.canClip(upper, in: document) else { NSSound.beep(); return }
        change(label: l.clipped ? "Release Clipping Mask" : "Create Clipping Mask") { _ = DocumentLayerOps.toggleClipLine(above: upper, in: &$0) }
    }
}

// MARK: - View mask only

/// ⌥-click on a mask thumbnail: the active layer's mask alone, in grey, over the whole canvas.
/// Drawn by the canvas whatever the tool; painting keeps it live.
struct DocMaskViewOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    @State private var image: CGImage?

    private struct Key: Equatable { var revision: Int; var layer: UUID?; var scale: CGFloat }

    private var renderScale: CGFloat {
        let c = doc.document.canvas
        let want = min(1, mapping.scale * 2, 2048 / CGFloat(max(c.width, c.height)))
        return min(1, pow(2, ceil(log2(max(want, 1e-3)))))
    }

    var body: some View {
        let c = doc.document.canvas
        ZStack {
            if let image, doc.activeLayer?.mask != nil {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: CGFloat(c.width) * mapping.scale, height: CGFloat(c.height) * mapping.scale)
                    .rotationEffect(.radians(mapping.rotation))
                    .position(mapping.center)
            }
        }
        .allowsHitTesting(false)
        .task(id: Key(revision: doc.revision, layer: doc.activeLayerID, scale: renderScale)) {
            guard let id = doc.activeLayerID else { image = nil; return }
            let d = doc.document, r = doc.renderer, s = renderScale
            image = await Task.detached(priority: .userInitiated) {
                DocMaskEngine.greyMask(id, doc: d, renderer: r, scale: s)
            }.value
        }
    }
}

extension DocMaskEngine {
    /// The layer's mask as an opaque grey picture of the canvas at `scale` (Photoshop's mask view):
    /// the mask's own values, uncorrected, so 50% grey is 128 as in Photoshop.
    static func greyMask(_ layerID: UUID, doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat) -> CGImage? {
        maskOnCanvas(layerID, doc: doc, renderer: renderer, scale: scale).flatMap(MaskRaster.cgImage)
    }
}

// MARK: - Harness

extension PSHarness {
    /// Mask gestures, applied in this order (layer names; the active layer unless named):
    ///   --ps-vector-test reveal|hide|rect    a vector mask on the active layer (until the Pen lands; rect = the middle third)
    ///   --ps-mask-link on|off  --ps-vector-link on|off   the chain icon (converts the items' space)
    ///   --ps-mask-nudge dx,dy                 moves the active layer (to show what linking does)
    ///   --ps-mask-move <from>,<to>  --ps-mask-copy <from>,<to>  --ps-vector-move <from>,<to>
    ///   --ps-mask-disable  --ps-vector-disable   ⇧-click on the thumbnail (toggles)
    ///   --ps-clip-line <upper>                ⌥-click on the line under that layer
    ///   --ps-apply-mask                       Properties ▸ Apply Mask
    ///   --ps-target layer|mask|vector         ⌘2 / ⌘\ / a click on the vector thumbnail
    ///   --ps-mask-view                        ⌥-click on the active layer's mask thumbnail
    ///   --ps-mask-panels <out.png>            the layer panels in a window after all that (with --ps-panels-click/drag)
    static func maskGestures(_ a: [String], doc: DocumentModel, session: DocumentSession) async {
        func named(_ n: String) -> UUID? { doc.document.allLayers.last { $0.name == n }?.id }
        func pair(_ v: String) -> (UUID, UUID)? {
            let p = v.split(separator: ",").map(String.init)
            guard p.count == 2, let x = named(p[0]), let y = named(p[1]) else { print("ps-mask: no layers", v); return nil }
            return (x, y)
        }
        if let v = value(a, "--ps-vector-test"), let l = doc.activeLayer {
            let c = doc.document.canvas
            var vm = VectorMask(path: VectorPath())
            if v == "rect" {
                let r = CGRect(x: Double(c.width) / 3, y: Double(c.height) / 3, width: Double(c.width) / 3, height: Double(c.height) / 3)
                vm = VectorMask(path: .rectangle(r))
                vm.linked = false
            } else {
                vm.invert = v != "hide"
            }
            doc.change(label: "Add Vector Mask") { $0.update(l.id) { $0.vectorMask = vm } }
        }
        if let v = value(a, "--ps-mask-link"), let id = doc.activeLayerID { doc.setMaskLinked(id, v != "off") }
        if let v = value(a, "--ps-vector-link"), let id = doc.activeLayerID { doc.setMaskLinked(id, v != "off", vector: true) }
        if let v = value(a, "--ps-mask-nudge"), let n = numbers(v), n.count == 2, let id = doc.activeLayerID {
            doc.updateLayer(id, label: "Move") { l in
                if var t = l.content.transform { t.x += Double(n[0]); t.y += Double(n[1]); l.content.transform = t }
            }
        }
        if let v = value(a, "--ps-mask-move"), let (s, t) = pair(v) { doc.transferMask(from: s, to: t, copy: false) }
        if let v = value(a, "--ps-mask-copy"), let (s, t) = pair(v) { doc.transferMask(from: s, to: t, copy: true) }
        if let v = value(a, "--ps-vector-move"), let (s, t) = pair(v) { doc.transferMask(from: s, to: t, copy: false, vector: true) }
        if a.contains("--ps-mask-disable"), let id = doc.activeLayerID { doc.toggleMaskEnabled(id) }
        if a.contains("--ps-vector-disable"), let id = doc.activeLayerID { doc.toggleMaskEnabled(id, vector: true) }
        if let v = value(a, "--ps-clip-line") {
            if let id = named(v) { doc.toggleClipLine(above: id) } else { print("ps-clip-line: no layer named", v) }
        }
        if a.contains("--ps-apply-mask") { doc.applyMask() }
        if let v = value(a, "--ps-target"), let id = doc.activeLayerID {
            switch v {
            case "mask": doc.targetLayerMask()
            case "vector": doc.target(.vector, of: id)
            default: doc.targetComposite()
            }
        }
        if a.contains("--ps-mask-view"), let id = doc.activeLayerID { doc.toggleViewMaskOnly(id) }
        if let out = value(a, "--ps-mask-panels") {
            // the layer panels after the mask gestures (plays --ps-panels-click / --ps-panels-drag too)
            await LayersHarnessWindow.snapshot(session: session, to: URL(fileURLWithPath: out), args: a)
        }
        let flags = ["--ps-mask-panels", "--ps-vector-test", "--ps-mask-link", "--ps-vector-link", "--ps-mask-move", "--ps-mask-copy", "--ps-vector-move",
                     "--ps-mask-disable", "--ps-vector-disable", "--ps-clip-line", "--ps-apply-mask", "--ps-target", "--ps-mask-view"]
        guard a.contains(where: flags.contains) || a.contains("--ps-clip") else { return }
        for l in doc.document.allLayers {
            var parts: [String] = []
            if let m = l.mask { parts.append("mask(\(m.enabled ? "on" : "off"),\(m.linked ? "linked" : "unlinked"),\(m.mask.items.count) items)") }
            if let v = l.vectorMask { parts.append("vector(\(v.enabled ? "on" : "off"),\(v.linked ? "linked" : "unlinked"))") }
            if l.clipped { parts.append("clipped") }
            if DocumentLayerOps.isClippingBase(l.id, in: doc.document) { parts.append("clip-base") }
            print("ps-mask-layer:", l.name, "[\(l.kindLabel)]", parts.joined(separator: " "))
        }
        print("ps-mask-state: active:", doc.activeLayer?.name ?? "-", "targetsMask:", doc.targetsMask, "targetsVector:", doc.targetsVectorMask,
              "viewMaskOnly:", doc.maskToolState.viewMaskOnly, "history:", doc.historyLabels)
    }
}
