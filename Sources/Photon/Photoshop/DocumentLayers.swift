import AppKit
import PhotonCore
import SwiftUI

// Owner: layers agent. Layer commands (Layer menu, Layers panel buttons, shortcuts). Each command
// is one History step named as Photoshop names it; the tree logic lives in PhotonCore's
// `DocumentLayerOps` so photon-cli shares it.

enum ArrangeMove { case forward, backward, front, back }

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
        if let a = active ?? s.last { s.removeAll { $0 == a }; s.append(a) }
        let changed = s.last != activeLayerID
        selectedLayerIDs = s
        if changed {
            targetsMask = defaultTargetsMask
            maskToolState.viewMaskOnly = false
            maskToolState.vectorTarget = nil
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

    private func addNew(_ label: String, targetMask: Bool, _ make: (PhotonDocument) -> DocLayer) {
        var newID: UUID?
        change(label: label) { d in newID = Ops.insertNew(make(d), active: activeLayerID, in: &d) }
        if let newID { selectedLayerIDs = [newID]; targetsMask = targetMask }
    }

    /// ⇧⌘N: an empty pixel (paint) layer above the active one.
    func newPixelLayer() {
        addNew("New Layer", targetMask: false) { Ops.makePixelLayer(in: $0) }
    }

    /// An adjustment layer (with a white mask) above the active layer, or inside its group.
    func newAdjustmentLayer(_ kind: Adjustment.Kind) {
        addNew("New \(kind.label) Layer", targetMask: true) { Ops.makeAdjustmentLayer(kind, in: $0) }
    }

    func newFillLayer(_ kind: FillContent.Kind) {
        addNew(kind.isGradient ? "New Gradient Fill Layer" : "New Color Fill Layer", targetMask: true) { Ops.makeFillLayer(kind, in: $0) }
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

    var canDeleteSelected: Bool { Ops.canDelete(selectedLayerIDs, in: document) }

    func deleteSelected() {
        guard canDeleteSelected else { NSSound.beep(); return }
        var next: UUID?
        change(label: selectedLayerIDs.count > 1 ? "Delete Layers" : "Delete Layer") { d in
            next = Ops.delete(selectedLayerIDs, in: &d)
        }
        select(next.map { [$0] } ?? document.layers.last.map { [$0.id] } ?? [])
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
    func setCollapsed(_ id: UUID, _ collapsed: Bool) {
        var d = document
        d.update(id) { l in if case .group(var g) = l.content { g.collapsed = collapsed; l.content = .group(g) } }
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
            case "--ps-adjustment":
                if let k = v.flatMap(Adjustment.Kind.init(rawValue:)) { d.newAdjustmentLayer(k) } else { print("ps-adjustment: unknown kind", v ?? "") }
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
                      "thumbnails:", d.document.allLayers.filter { LayerThumbnails.of(d).content[$0.id] != nil }.map(\.name))
            }
        }
    }
}
