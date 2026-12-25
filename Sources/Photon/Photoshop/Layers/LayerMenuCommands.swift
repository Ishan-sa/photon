import AppKit
import PhotonCore
import SwiftUI

// The Select and Layer menus' smaller commands: Deselect, Find and Isolate Layers, Grow and
// Similar, Delete Hidden Layers, Rename Layer, Layer Content Options, From Transparency, Combine
// Shapes, Matting, Copy CSS and SVG, Mask All Objects and New Layer Based Slice.

@MainActor enum LayerMenuCommands {
    private static var panel: LayersPanelState { .shared }

    static func action(_ id: String, _ doc: DocumentModel?) -> PSShortcutActions.Action? {
        func on(_ ok: @escaping (DocumentModel) -> Bool, _ run: @escaping (DocumentModel) -> Void) -> PSShortcutActions.Action {
            PSShortcutActions.Action(enabled: { doc.map(ok) ?? false }) { _ in if let doc { run(doc) } }
        }
        let layered: (DocumentModel) -> Bool = { !$0.canvas.isFlat }
        switch id {
        case "layer.deselect": return on({ layered($0) && !$0.selectedLayerIDs.isEmpty }) { $0.select([]) }
        case "layer.find": return on(layered) { find($0) }
        case "layer.isolate": return on({ panel.isIsolating($0) || layered($0) && !$0.selectedLayerIDs.isEmpty }) { isolate($0) }
        case "select.grow": return on(canGrow) { d in Task { await d.growSelection(contiguous: true) } }
        case "select.similar": return on(canGrow) { d in Task { await d.growSelection(contiguous: false) } }
        case "layer.deleteHidden":
            return on({ d in let h = DocumentLayerOps.hiddenLayers(in: d.document); return !h.isEmpty && DocumentLayerOps.canDelete(h, in: d.document) }) { $0.deleteHiddenLayers() }
        case "layer.rename": return on({ $0.activeLayer?.isBackground == false }) { rename($0) }
        case "layer.contentOptions": return on({ contentOptions($0) != nil }) { contentOptions($0)?() }
        case "layer.reverse": return on({ DocumentLayerOps.canReverse($0.selectedLayerIDs, in: $0.document) }) { $0.arrangeSelected(.reverse) }
        case "layerMask.fromTransparency":
            return on({ d in d.activeLayer.map { PixelAdjust.transparencyBlocker($0) == nil } == true && d.selectedLayerIDs.count == 1 && !d.transformState.isActive }) { d in
                let r = d.renderer
                PixelAdjustCommands.run("Add Layer Mask", d) { try PixelAdjust.maskFromTransparency($1, in: &$0, renderer: r) }
            }
        case "matting.decontaminate": return on(canMatte) { MattingDialog.present($0, .decontaminate) }
        case "matting.defringe": return on(canMatte) { MattingDialog.present($0, .defringe) }
        case "matting.black": return on(canMatte) { PixelAdjustCommands.run(.matting(.removeBlackMatte), $0, rasterize: false) }
        case "matting.white": return on(canMatte) { PixelAdjustCommands.run(.matting(.removeWhiteMatte), $0, rasterize: false) }
        case "shapes.unite", "shapes.subtract", "shapes.intersect", "shapes.exclude":
            let op: PathOperation = switch id { case "shapes.unite": .combine; case "shapes.subtract": .subtract; case "shapes.intersect": .intersect; default: .exclude }
            return on({ DocumentLayerOps.combinableShapes($0.selectedLayerIDs, in: $0.document) != nil }) { $0.combineShapes(op) }
        case "smartFilter.enable": return on(hasFilters) { d in if let id = d.activeLayerID { d.toggleAllSmartFilters(id) } }
        case "smartFilter.mask":
            return on(hasFilters) { d in
                guard let l = d.activeLayer else { return }
                if l.filterMask == nil { d.addFilterMask(l.id) } else { d.deleteFilterMask(l.id) }
            }
        case "smartFilter.maskEnable": return on({ $0.activeLayer?.filterMask != nil }) { d in if let id = d.activeLayerID { d.toggleFilterMaskEnabled(id) } }
        case "smartFilter.clear": return on(hasFilters) { d in if let id = d.activeLayerID { d.clearSmartFilters(id) } }
        case "layer.copyCSS": return on(canCopyCode) { copyCode(.css, $0) }
        case "layer.copySVG": return on(canCopyCode) { copyCode(.svg, $0) }
        case "layer.maskObjects":
            return on({ layered($0) && $0.selectedLayerIDs.count == 1 && ObjectMasks.canRun($0.activeLayer) && !$0.transformState.isActive }) { maskObjects($0) }
        case "layer.newSlice": return on({ layered($0) && SliceOps.canSlice($0.selectedLayerIDs, in: $0.document) }) { $0.newLayerSlices() }
        default: return nil
        }
    }

    private static func canCopyCode(_ d: DocumentModel) -> Bool {
        !d.canvas.isFlat && !d.transformState.isActive && d.selectedLayers.contains(where: LayerWebCode.canCopy)
    }

    /// Copy CSS and Copy SVG: the selected layers as text on the clipboard.
    static func copyCode(_ kind: LayerWebCode.Kind, _ doc: DocumentModel) {
        let d = doc.document, ids = doc.selectedLayerIDs, r = doc.renderer
        ContentAwareUI.shared.busy = kind == .css ? "Copy CSS…" : "Copy SVG…"
        PixelAdjustCommands.lastTask = Task {
            let text = await Task.detached(priority: .userInitiated) {
                kind == .css ? LayerWebCode.css(ids, in: d, renderer: r) : LayerWebCode.svg(ids, in: d, renderer: r)
            }.value
            ContentAwareUI.shared.busy = nil
            guard let text, !text.isEmpty else { DocumentSession.shared.alert = "The selected layers show nothing to copy."; return }
            let pb = PSClipboard.pasteboard
            pb.clearContents()
            pb.setString(text, forType: .string)
            if kind == .svg { pb.setString(text, forType: NSPasteboard.PasteboardType("public.svg-image")) }
        }
    }

    static func maskObjects(_ doc: DocumentModel) {
        guard let id = doc.activeLayerID else { return }
        let d = doc.document, r = doc.renderer
        ContentAwareUI.shared.busy = "Mask All Objects…"
        PixelAdjustCommands.lastTask = Task {
            let found = await Task.detached(priority: .userInitiated) { Result { try ObjectMasks.groups(for: id, in: d, renderer: r) } }.value
            ContentAwareUI.shared.busy = nil
            switch found {
            case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
            case .success(let g):
                guard doc.document.layer(id) != nil else { return }                  // it was deleted meanwhile
                doc.change(label: "Mask All Objects") { ObjectMasks.insert(g, above: id, in: &$0) }
                doc.select(g.first.map { [$0.id] } ?? [])
            }
        }
    }

    private static func hasFilters(_ d: DocumentModel) -> Bool { d.activeLayer?.filters.isEmpty == false }
    /// Grow and Similar aren't in Bitmap or 32-bit documents, as the Magic Wand isn't.
    private static func canGrow(_ d: DocumentModel) -> Bool { d.selection != nil && !d.canvas.isBitmap && !d.canvas.isFloat }
    private static func canMatte(_ d: DocumentModel) -> Bool {
        guard let l = d.activeLayer, d.selectedLayerIDs.count == 1, !d.transformState.isActive, !d.canvas.isFloat else { return false }
        return !l.isBackground && PixelAdjust.blocker(l) == nil
    }

    static func find(_ doc: DocumentModel) {
        TypeMenuActions.showPanel(PanelID.layers)
        if panel.filter(doc).family != .name || !panel.isOn(doc) { panel.set(.name(""), for: doc) }
        panel.findSerial += 1
    }

    /// Isolate Layers: only the selected ones in the panel, and again to list them all.
    static func isolate(_ doc: DocumentModel) {
        if panel.isIsolating(doc) { panel.clear(doc) } else { panel.set(.selected(Set(doc.selectedLayerIDs)), for: doc) }
    }

    static func rename(_ doc: DocumentModel) {
        guard let id = doc.activeLayerID else { return }
        TypeMenuActions.showPanel(PanelID.layers)
        // a filtered or folded away row couldn't show the field
        if let f = panel.active(doc), let l = doc.activeLayer, !f.matches(l, in: doc.document, package: doc.package) { panel.clear(doc) }
        doc.unfoldGroups(around: id)
        panel.rename = id
    }

    /// Layer Content Options…: what a double-click on a fill or adjustment layer's thumbnail opens.
    static func contentOptions(_ doc: DocumentModel) -> (() -> Void)? {
        guard let l = doc.activeLayer, doc.selectedLayerIDs.count == 1 else { return nil }
        switch l.content {
        case .adjustment: return { TypeMenuActions.showPanel(PanelID.properties) }
        case .fill(let f): return { if case .pattern = f.kind { PatternFillDialog.edit(l.id, in: doc) } else { TypeMenuActions.showPanel(PanelID.properties) } }
        default: return nil
        }
    }
}

extension DocumentModel {
    /// Select ▸ Grow and Similar, by the Magic Wand's Tolerance, Anti-alias and Sample All Layers.
    func growSelection(contiguous: Bool) async {
        let st = SmartSelectionState.shared, label = contiguous ? "Grow" : "Similar"
        guard let sel = selection, st.busy == nil else { return }
        st.busy = label
        defer { st.busy = nil }
        let src = await selectionSource(sampleAll: st.sampleAllLayers, maxEdge: SmartSelectionEngine.wandEdge)
        let d = document, r = renderer, pkg = package, tol = st.tolerance, aa = st.antiAlias
        let result: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            let s = SmartSelectionEngine.grown(sel, contiguous: contiguous, on: src, tolerance: tol, antiAlias: aa, doc: d, renderer: r)
            return Result { try SmartSelectionEngine.freeze(s, into: pkg) }
        }.value
        guard selection == sel else { return }                       // it was changed meanwhile
        applyFrozenSelection(result, op: .replace, label: label)
    }

    func deleteHiddenLayers() {
        let ids = DocumentLayerOps.hiddenLayers(in: document)
        guard !ids.isEmpty, DocumentLayerOps.canDelete(ids, in: document) else { NSSound.beep(); return }
        let keep = selectedLayerIDs
        var next: UUID?
        change(label: "Delete Hidden Layers") { next = DocumentLayerOps.delete(ids, in: &$0) }
        let left = keep.filter { document.layer($0) != nil }
        select(left.isEmpty ? next.map { [$0] } ?? [] : left)
    }

    func combineShapes(_ op: PathOperation) {
        let title: String = switch op {
        case .combine: "Unite Shapes"
        case .subtract: "Subtract Front Shape"
        case .intersect: "Unite Shapes at Overlap"
        case .exclude: "Subtract Shapes at Overlap"
        }
        let ids = selectedLayerIDs
        var made: UUID?
        change(label: title) { made = DocumentLayerOps.combineShapes(ids, op, in: &$0) }
        if let made { select([made]) }
    }

    /// Opens every folded group `id` sits in.
    func unfoldGroups(around id: UUID) {
        let folded = DocumentLayerOps.ancestors(of: id, in: document).filter { if case .group(let g) = document.layer($0)?.content { g.collapsed } else { false } }
        guard !folded.isEmpty else { return }
        for g in folded { setCollapsed(g, false) }
    }
}

// MARK: - Matting's dialogs

@MainActor enum MattingDialog {
    enum Kind { case decontaminate, defringe }
    static func present(_ doc: DocumentModel, _ kind: Kind) {
        PSDialog.present { close in
            MattingView(kind: kind) { m in
                close()
                if let m { PixelAdjustCommands.run(.matting(m), doc, rasterize: false) }
            }
        }
    }
}

struct MattingView: View {
    let kind: MattingDialog.Kind
    let finish: (Matting?) -> Void
    @State private var amount = 100.0
    @State private var width = 1.0

    private var made: Matting {
        kind == .defringe ? .defringe(min(max(width.rounded(), Matting.widths.lowerBound), Matting.widths.upperBound)) : .decontaminate(min(max(amount, 0), 100) / 100)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text(made.label).font(.headline)
                HStack {
                    if kind == .defringe {
                        Text("Width:")
                        TextField("", value: $width, format: .number.precision(.fractionLength(0))).textFieldStyle(.roundedBorder).frame(width: 56)
                        Text("pixels").foregroundStyle(.secondary)
                    } else {
                        Text("Amount:")
                        Slider(value: $amount, in: 0...100).frame(width: 130)
                        TextField("", value: $amount, format: .number.precision(.fractionLength(0))).textFieldStyle(.roundedBorder).frame(width: 48)
                        Text("%").foregroundStyle(.secondary)
                    }
                }
            }
            VStack(spacing: 8) {
                Button("OK") { finish(made) }.keyboardShortcut(.defaultAction).frame(width: 90)
                PSCancelButton(cancel: { finish(nil) }, reset: { amount = 100; width = 1 }).frame(width: 90)
            }
        }
    }
}
