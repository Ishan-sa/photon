import AppKit
import PhotonCore
import SwiftUI

// Owner: layers agent. Layer commands (Layer menu, Layers panel buttons, shortcuts). Each command
// is one History step named as Photoshop names it; the tree logic lives in PhotonCore's
// `DocumentLayerOps` so photon-cli shares it.

enum ArrangeMove { case forward, backward, front, back, reverse }

/// Layers-panel state that isn't part of the document: what a second ⌥-click on an eye restores.
@MainActor enum LayerPanelMemory {
    static var solo: [UUID: (layer: UUID, saved: [UUID: Bool])] = [:]
}

extension DocumentModel {
    private typealias Ops = DocumentLayerOps

    // MARK: Selection

    /// Makes `ids` the selection with `active` last (the one Properties shows and tools act on).
    func select(_ ids: [UUID], active: UUID? = nil) {
        var s = ids.filter { document.layer($0) != nil }
        if s.isEmpty, document.canvas.isFlat { s = document.layers.suffix(1).map(\.id) }       // what was made went into the one layer
        if let a = active ?? s.last { s.removeAll { $0 == a }; s.append(a) }
        let changed = s.last != activeLayerID
        selectedLayerIDs = s
        if !document.canvas.isMultichannel { channels.selectPicture() }     // a layer was picked: edits go to it again
        if changed {
            targetsMask = defaultTargetsMask
            maskToolState.viewMaskOnly = false
            targetsVectorMask = false
        }
    }

    /// Adjustment and fill layers have nothing to paint but their mask, so Photoshop targets it.
    var defaultTargetsMask: Bool {
        guard let l = activeLayer, l.mask != nil else { return false }
        switch l.content {
        case .adjustment, .fill: return true
        default: return false
        }
    }

    /// Click (plain), ⌘-click (toggle) and ⇧-click (range over `rows`, top to bottom) in the Layers panel.
    func clickLayer(_ id: UUID, toggle: Bool, range: Bool, rows: [UUID]) {
        if toggle {
            if selectedLayerIDs.contains(id) {
                guard selectedLayerIDs.count > 1 else { return }
                select(selectedLayerIDs.filter { $0 != id })
            } else {
                select(selectedLayerIDs + [id])
            }
        } else if range, let anchor = activeLayerID, let a = rows.firstIndex(of: anchor), let b = rows.firstIndex(of: id) {
            let span = Array(rows[min(a, b)...max(a, b)])
            select(Array(Set(selectedLayerIDs).union(span)).sorted { (rows.firstIndex(of: $0) ?? 0) > (rows.firstIndex(of: $1) ?? 0) }, active: id)
        } else if selectedLayerIDs != [id] {
            select([id])
        }
    }

    /// Select ▸ All Layers (⌥⌘A): every layer but the Background.
    func selectAllLayers() {
        let ids = DocumentLayerOps.topmost(document.allLayers.filter { !$0.isBackground }.map(\.id), in: document)
        guard !ids.isEmpty else { return }
        select(ids.reversed(), active: activeLayerID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first)
    }

    // MARK: New layers

    private func addNew(_ label: String, targetMask: Bool, below: Bool = false, _ make: (PhotonDocument) -> DocLayer) {
        var newID: UUID?
        change(label: label) { d in
            newID = below ? Ops.insertNewBelow(make(d), active: activeLayerID, in: &d) : Ops.insertNew(make(d), active: activeLayerID, in: &d)
        }
        if let newID { selectedLayerIDs = [newID]; targetsMask = targetMask }
    }

    /// ⇧⌘N: an empty pixel (paint) layer above the active one; `below` (⌘-click on the Layers
    /// panel's New Layer button): under it instead.
    func newPixelLayer(below: Bool = false) {
        addNew("New Layer", targetMask: false, below: below) { Ops.makePixelLayer(in: $0) }
    }

    /// Whether the document's mode has this adjustment (Grayscale lacks the ones that need colour).
    func has(_ kind: Adjustment.Kind) -> Bool { kind.available(in: document.canvas) }

    /// An adjustment layer (with a white mask) above the active layer, or inside its group.
    func newAdjustmentLayer(_ kind: Adjustment.Kind) {
        guard has(kind) else { NSSound.beep(); return }
        addNew("New \(kind.label) Layer", targetMask: true) { Ops.makeAdjustmentLayer(kind, in: $0) }
        TypeMenuActions.showPanel(PanelID.properties)          // Photoshop: its settings come up in Properties
    }

    func newFillLayer(_ kind: FillContent.Kind) {
        addNew(kind.isGradient ? "New Gradient Fill Layer" : "New Color Fill Layer", targetMask: true) { Ops.makeFillLayer(kind, in: $0) }
        TypeMenuActions.showPanel(PanelID.properties)
    }

    /// The Layers panel's folder button: an empty group above the active layer.
    func newGroup() {
        addNew("New Group", targetMask: false) { Ops.makeGroup(in: $0) }
    }

    // MARK: Duplicate / delete / group / arrange

    /// ⌘J
    func duplicateSelected() {
        var copies: [UUID] = []
        change(label: selectedLayerIDs.count > 1 ? "Duplicate Layers" : "Duplicate Layer") { d in
            copies = Ops.duplicate(selectedLayerIDs, in: &d)
        }
        if !copies.isEmpty { select(copies) }
    }

    /// ⌥-drag of Layers-panel rows: copies of `ids` dropped into `parent` at `index` (bottom to
    /// top), the copies selected.
    func duplicateLayers(_ ids: [UUID], into parent: UUID?, at index: Int) {
        var copies: [UUID] = []
        change(label: ids.count > 1 ? "Duplicate Layers" : "Duplicate Layer") { d in
            copies = Ops.duplicate(ids, into: parent, at: index, in: &d)
        }
        if !copies.isEmpty { select(copies); targetsMask = false }
    }

    var canDeleteSelected: Bool { Ops.canDelete(selectedLayerIDs, in: document) }

    func deleteSelected() {
        guard canDeleteSelected else { NSSound.beep(); return }
        var next: UUID?
        change(label: selectedLayerIDs.count > 1 ? "Delete Layers" : "Delete Layer") { d in
            next = Ops.delete(selectedLayerIDs, in: &d)
        }
        select(next.map { [$0] } ?? document.layers.last.map { [$0.id] } ?? [])
    }

    /// The Layers panel's Trash button. Photoshop asks first ("Delete the layer “X”?", with Don't
    /// show again; a group: Group and Contents / Group Only); ⌥-click deletes without asking.
    /// Dragging layers onto the Trash and the Delete key call `deleteSelected` and never ask.
    func trashButton(option: Bool) {
        guard canDeleteSelected else { NSSound.beep(); return }
        let suppressed = UserDefaults.standard.bool(forKey: LayerDeletePrompt.suppressKey)
        guard let prompt = LayerDeletePrompt.forTrash(selectedLayerIDs, in: document, option: option, suppressed: suppressed) else {
            deleteSelected(); return
        }
        // The harness can't answer a modal alert: it takes the first answer (delete) and says so.
        if CommandLine.arguments.contains("--harness") {
            print("ps-trash-asked:", prompt.message)
            deleteSelected(); return
        }
        let a = NSAlert()
        a.messageText = prompt.message
        a.alertStyle = .warning
        switch prompt {
        case .group:
            a.addButton(withTitle: "Group and Contents")
            a.addButton(withTitle: "Group Only")
            a.addButton(withTitle: "Cancel")
        case .layer, .layers:
            a.addButton(withTitle: "Yes")
            a.addButton(withTitle: "No")
            a.showsSuppressionButton = true
            a.suppressionButton?.title = "Don't show again"
        }
        let answer = a.runModal()
        if prompt.canSuppress, answer == .alertFirstButtonReturn, a.suppressionButton?.state == .on {
            UserDefaults.standard.set(true, forKey: LayerDeletePrompt.suppressKey)
        }
        switch answer {
        case .alertFirstButtonReturn: deleteSelected()
        case .alertSecondButtonReturn: if case .group = prompt { deleteGroupOnly() }
        default: break
        }
    }

    /// "Group Only": the selected group goes, its layers stay where it was.
    func deleteGroupOnly() {
        var freed: [UUID] = []
        change(label: "Delete Layer") { d in freed = Ops.ungroup(selectedLayerIDs, in: &d) }
        if !freed.isEmpty { select(freed) }
    }

    /// ⌘G / ⇧⌘G
    func groupSelected() {
        var g: UUID?
        change(label: "Group Layers") { d in g = Ops.group(selectedLayerIDs, in: &d) }
        if let g { select([g]); targetsMask = false }
    }

    var canUngroupSelected: Bool { selectedLayers.contains(where: \.isGroup) }

    func ungroupSelected() {
        guard canUngroupSelected else { return }
        var freed: [UUID] = []
        change(label: "Ungroup Layers") { d in freed = Ops.ungroup(selectedLayerIDs, in: &d) }
        if !freed.isEmpty { select(freed) }
    }

    /// ⌘] ⌘[ ⇧⌘] ⇧⌘[
    func arrangeSelected(_ move: ArrangeMove) {
        let m: DocumentLayerOps.Arrange = switch move {
        case .forward: .forward
        case .backward: .backward
        case .front: .front
        case .back: .back
        case .reverse: .reverse
        }
        change(label: "Layer Order") { Ops.arrange(selectedLayerIDs, m, in: &$0) }
    }

    /// Dropping dragged rows: into `parent` (nil = top level) at `index`, bottom to top.
    func moveLayers(_ ids: [UUID], into parent: UUID?, at index: Int) {
        change(label: "Layer Order") { _ = Ops.move(ids, into: parent, at: index, in: &$0) }
    }

    /// ⌥⌘G: Create / Release Clipping Mask (decided by the active layer, as the menu title says).
    func toggleClipping() {
        guard canToggleClipping else { NSSound.beep(); return }
        let release = clippingReleases
        change(label: release ? "Release Clipping Mask" : "Create Clipping Mask") {
            Ops.toggleClipping(selectedLayerIDs, active: activeLayerID, in: &$0)
        }
    }

    /// The Layer menu's title for ⌥⌘G: true = "Release Clipping Mask".
    var clippingReleases: Bool { Ops.clippingReleases(selectedLayerIDs, active: activeLayerID, in: document) }
    var canToggleClipping: Bool { Ops.canToggleClipping(selectedLayerIDs, active: activeLayerID, in: document) }

    // MARK: Merging

    /// What ⌘E does now (for the menu title), nil when disabled.
    var mergePlan: DocumentLayerOps.MergePlan? { Ops.mergePlan(selectedLayerIDs, in: document) }

    private func rendering(_ label: String, _ body: (inout PhotonDocument) throws -> UUID?) {
        var result: UUID?
        var failure: Error?
        change(label: label) { d in
            do { result = try body(&d) } catch { failure = error }
        }
        if let failure { DocumentSession.shared.alert = failure.localizedDescription; return }
        if let result { select([result]); targetsMask = false }
    }

    /// ⌘E (Merge Down / Merge Group / Merge Layers) — rendered into an embedded bitmap layer.
    func mergeDown() {
        guard let plan = mergePlan else { NSSound.beep(); return }
        rendering(plan.label) { try Ops.merge(selectedLayerIDs, in: &$0, renderer: renderer) }
    }

    /// ⇧⌘E
    func mergeVisible() {
        rendering("Merge Visible") { try Ops.mergeVisible(in: &$0, renderer: renderer) }
    }

    /// ⌥⇧⌘E
    func stampVisible() {
        rendering("Stamp Visible") { try Ops.stampVisible(active: activeLayerID, in: &$0, renderer: renderer) }
    }

    func flatten() {
        rendering("Flatten Image") { try Ops.flatten(in: &$0, renderer: renderer) }
    }

    // MARK: Visibility, Background, names

    func toggleVisibility(_ id: UUID) {
        guard let l = document.layer(id) else { return }
        LayerPanelMemory.solo[self.id] = nil
        change(label: l.visible ? "Hide Layer" : "Show Layer") { $0.update(id) { $0.visible.toggle() } }
    }

    /// ⌥-click on an eye: show only this layer; ⌥-click it again to bring the others back.
    func showOnly(_ id: UUID) {
        if let s = LayerPanelMemory.solo[self.id], s.layer == id, Ops.isShowingOnly(id, in: document) {
            change(label: "Show/Hide Layers") { Ops.restoreVisibility(s.saved, in: &$0) }
            LayerPanelMemory.solo[self.id] = nil
        } else {
            var saved: [UUID: Bool] = [:]
            change(label: "Show/Hide Layers") { saved = Ops.showOnly(id, in: &$0) }
            LayerPanelMemory.solo[self.id] = (id, saved)
        }
    }

    /// Dragging down the eye column: the first eye pressed flips its layer and every row passed
    /// takes that state; the whole stroke is one History step.
    func beginEyeStroke(_ stroke: LayerEyeStroke) {
        LayerPanelMemory.solo[self.id] = nil
        beginGesture(label: stroke.visible ? "Show Layer" : "Hide Layer")
        live { _ = Ops.setVisible(stroke.passed, stroke.visible, in: &$0) }
    }

    func continueEyeStroke(_ ids: [UUID], visible: Bool) {
        guard !ids.isEmpty else { return }
        live { _ = Ops.setVisible(ids, visible, in: &$0) }
    }

    func endEyeStroke(_ stroke: LayerEyeStroke) {
        endGesture(label: stroke.passed.count > 1 ? (stroke.visible ? "Show Layers" : "Hide Layers") : nil)
    }

    /// Layer ▸ New ▸ Layer from Background (the lock on Background).
    func convertBackground() {
        var id: UUID?
        change(label: "Layer From Background") { id = Ops.convertBackground(in: &$0) }
        if let id { select([id]) }
    }

    func rename(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, document.layer(id)?.name != n else { return }
        change(label: "Rename Layer") { $0.update(id) { $0.name = n } }
    }

    // MARK: Properties (top bar of the Layers panel)

    /// Selected layers that can take Opacity / Fill / blend changes.
    var blendableSelection: [UUID] { selectedLayers.filter(DocumentLayerOps.canChangeBlending).map(\.id) }

    /// Opacity or Fill (0…1) on every selected layer. Inside a gesture it's live.
    func setOpacity(_ v: Double, fill: Bool) {
        let ids = blendableSelection
        change(label: fill ? "Fill Opacity Change" : "Master Opacity Change") { d in
            for id in ids { d.update(id) { if fill { $0.fill = v } else { $0.opacity = v } } }
        }
    }

    /// nil = Pass Through (groups).
    func setBlend(_ mode: PhotonCore.BlendMode?) {
        let ids = blendableSelection
        change(label: "Blending Change") { d in
            for id in ids {
                d.update(id) { l in
                    if case .group(var g) = l.content { g.passThrough = mode == nil; l.content = .group(g) }
                    if let mode { l.blend = mode }
                }
            }
        }
    }

    enum LockKind { case transparency, pixels, position, all }

    func setLock(_ kind: LockKind, _ on: Bool) {
        let ids = selectedLayers.filter { !$0.isBackground }.map(\.id)
        change(label: on ? "Lock Layer" : "Unlock Layer") { d in
            for id in ids {
                d.update(id) { l in
                    switch kind {
                    case .transparency: l.locks.transparency = on
                    case .pixels: l.locks.pixels = on
                    case .position: l.locks.position = on
                    case .all: l.locks.all = on
                    }
                }
            }
        }
    }

    func setColorLabel(_ label: LayerColorLabel) {
        let ids = selectedLayerIDs
        change(label: "Layer Properties") { d in for id in ids { d.update(id) { $0.colorLabel = label } } }
    }

    /// Folding a group isn't a History step (Photoshop doesn't record it), but it is saved.
    /// `nested` (⌥-click on the triangle): the groups inside it too.
    func setCollapsed(_ id: UUID, _ collapsed: Bool, nested: Bool = false) {
        var d = document
        Ops.setCollapsed(id, collapsed, nested: nested, in: &d)
        if d != document { document = d }
    }

    /// ⌘-click on a group's triangle: every group in the document.
    func setAllCollapsed(_ collapsed: Bool) {
        var d = document
        Ops.setAllCollapsed(collapsed, in: &d)
        if d != document { document = d }
    }

    /// Changes one layer as a History step (or live inside a gesture).
    func updateLayer(_ id: UUID, label: String, _ body: (inout DocLayer) -> Void) {
        change(label: label) { $0.update(id, body) }
    }
}

// MARK: - Harness

extension PSHarness {
    /// Layer flags, applied in the order given:
    ///   --ps-demo-doc [WxH] [--ps-demo-photo <file>]   a sample document when none is open (until the files feature lands)
    ///   --ps-new-layer  --ps-adjustment <kind>  --ps-fill <hex>  --ps-group  --ps-new-group
    ///   --ps-select-layer <name[,name…]>  --ps-layer-set key=value
    ///   --ps-duplicate  --ps-delete  --ps-ungroup  --ps-arrange forward|backward|front|back
    ///   --ps-merge down|visible|stamp|flatten  --ps-convert-bg  --ps-solo <name>  --ps-clip
    ///   --ps-collapse <name>  --ps-target-mask  --ps-undo  --ps-rename <name>
    ///   --ps-new-layer-below  --ps-new-group-dialog <name>[:mode[:opacity]]  (⌘-click / ⌥-click results)
    ///   --ps-new-group-dialog-png <out.png>
    ///   --ps-panels-snapshot <out.png>  the Layers/Properties/Adjustments/History panels in a window, after
    ///   --ps-panels-click x,y[:cmd|shift|opt|double] / --ps-panels-drag x1,y1,x2,y2 (window points)
    static func layers(_ a: [String], session: DocumentSession) async {
        var i = 0
        func next() -> String? { i + 1 < a.count ? a[i + 1] : nil }
        while i < a.count {
            let flag = a[i]
            if flag == "--ps-demo-doc", session.active == nil {
                let dims = (next().flatMap { $0.hasPrefix("--") ? nil : $0 } ?? "").split(separator: "x").compactMap { Int($0) }
                let photo = value(a, "--ps-demo-photo").map { URL(fileURLWithPath: $0) }
                if let doc = LayersDemo.document(width: dims.first ?? 1600, height: dims.count > 1 ? dims[1] : 1067, photo: photo) { session.add(doc) }
            }
            guard flag.hasPrefix("--ps-"), let d = session.active else { i += 1; continue }
            let v = next()
            switch flag {
            case "--ps-new-layer": d.newPixelLayer()
            case "--ps-new-layer-below": d.newPixelLayer(below: true)
            case "--ps-new-group-dialog":
                let f = (v ?? "").split(separator: ":").map(String.init)
                var g = PSNewGroupDialog.Values(name: f.first ?? "")
                if f.count > 1 { g.mode = PhotonCore.BlendMode(rawValue: f[1]) }
                if f.count > 2, let o = Double(f[2]) { g.opacity = o }
                PSNewGroupDialog.make(g, in: d)
            case "--ps-new-group-dialog-png":
                if let v {
                    PSHarness.viewPNG(PSNewGroupView(values: .init(name: DocumentLayerOps.numberedName("Group", in: d.document)), close: {}, ok: { _ in })
                        .padding(20), to: URL(fileURLWithPath: v), label: "ps-new-group-dialog-png:")
                }
            case "--ps-fold-panel":                    // fold a dock panel (e.g. properties) first
                if let v { WorkspaceController.shared.update(animated: false) { l in if !l.collapsed.contains(v) { l.toggleCollapsed(v) } } }
            case "--ps-adjustment":
                if let k = v.flatMap(Adjustment.Kind.init(rawValue:)) { d.newAdjustmentLayer(k) } else { print("ps-adjustment: unknown kind", v ?? "") }
                let l = WorkspaceController.shared.layout
                print("ps-adjustment: properties showing", l.isShowing(PanelID.properties), "folded", l.collapsed.contains(PanelID.properties))
            case "--ps-fill":
                if let c = v.flatMap(LayersDemo.rgb(hex:)) { d.newFillLayer(.solid(c)) } else { print("ps-fill: bad colour", v ?? "") }
            case "--ps-gradient-fill": d.newFillLayer(.gradient(GradientFill()))
            case "--ps-group": d.groupSelected()
            case "--ps-new-group": d.newGroup()
            case "--ps-ungroup": d.ungroupSelected()
            case "--ps-duplicate": d.duplicateSelected()
            case "--ps-delete": d.deleteSelected()
            case "--ps-clip": d.toggleClipping()
            case "--ps-convert-bg": d.convertBackground()
            case "--ps-target-mask": d.targetsMask = true
            case "--ps-undo": d.undo()
            case "--ps-rename": if let v, let id = d.activeLayerID { d.rename(id, to: v) }
            case "--ps-select-layer":
                let names = (v ?? "").split(separator: ",").map { String($0) }
                let ids = names.compactMap { n in d.document.allLayers.first { $0.name == n }?.id }
                if ids.isEmpty { print("ps-select-layer: no layer named", v ?? "") } else { d.select(ids) }
            case "--ps-solo":
                if let id = d.document.allLayers.first(where: { $0.name == v })?.id { d.showOnly(id) }
            case "--ps-collapse":
                if let l = d.document.allLayers.first(where: { $0.name == v }) { d.setCollapsed(l.id, true) }
            case "--ps-arrange":
                let m: ArrangeMove? = switch v { case "forward": .forward; case "backward": .backward; case "front": .front; case "back": .back; default: nil }
                if let m { d.arrangeSelected(m) }
            case "--ps-merge":
                switch v {
                case "down": d.mergeDown()
                case "visible": d.mergeVisible()
                case "stamp": d.stampVisible()
                case "flatten": d.flatten()
                default: print("ps-merge: down|visible|stamp|flatten")
                }
            case "--ps-layer-set":
                let kv = (v ?? "").split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2, let id = d.activeLayerID {
                    var failure: Error?
                    d.updateLayer(id, label: "Layer Properties") { l in
                        do { try DocumentLayerOps.set(kv[0], kv[1], on: &l) } catch { failure = error }
                    }
                    if let failure { print("ps-layer-set:", failure.localizedDescription) }
                }
            default: break
            }
            i += 1
        }
        if let d = session.active {
            func dump(_ ls: [DocLayer], _ depth: Int) -> [String] {
                ls.reversed().flatMap { l in
                    ["\(String(repeating: "  ", count: depth))\(l.name) [\(l.kindLabel)] \(l.visible ? "" : "hidden ")\(Int(l.opacity * 100))% \(l.blend.rawValue)\(l.mask != nil ? " mask" : "")\(l.clipped ? " clipped" : "")\(l.isBackground ? " background" : "")"]
                        + dump(l.children, depth + 1)
                }
            }
            print("ps-layers:\n" + dump(d.document.layers, 1).joined(separator: "\n"))
            print("ps-selected:", d.selectedLayers.map(\.name), "targetsMask:", d.targetsMask, "history:", d.historyLabels)
        }
        if let out = value(a, "--ps-panels-snapshot") {
            await LayersHarnessWindow.snapshot(session: session, to: URL(fileURLWithPath: out), args: a)
            if let d = session.active {
                print("ps-after-clicks:", DocumentLayerOps.displayOrder(d.document).compactMap { id in d.document.layer(id).map { "\($0.name)\($0.visible ? "" : "(hidden)")" } },
                      "selected:", d.selectedLayers.map(\.name), "targetsMask:", d.targetsMask, "history:", d.historyLabels,
                      "thumbnails:", d.document.allLayers.filter { LayerThumbnails.of(d).content[$0.id] != nil }.map(\.name),
                      "collapsed:", d.document.allLayers.filter { if case .group(let g) = $0.content { g.collapsed } else { false } }.map(\.name),
                      "dialog:", PSDialog.isOpen)
            }
        }
    }
}
