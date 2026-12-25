import AppKit
import Observation
import PhotonCore

// Owner: smart filters agent. Smart Filters as document commands, each one History step named as
// Photoshop names it. The Filter menu, the dialogs, the Layers panel rows and the harness call
// these; rendering lives in PhotonCore (SmartFilterRender.swift, SmartFilterEngine.swift).
//
// Photoshop's rules, as they apply here:
// - Filters go on layers with pixels (image, paint, text, shape); every filter is a smart filter
//   (Convert for Smart Filters is implicit). The first filter brings a white filter mask.
// - Each filter has its own eye and blending options; the "Smart Filters" row's eye hides them all.
// - The filter mask is painted like a layer mask once its thumbnail is targeted.
// - Filter ▸ Last Filter (⌃⌘F) applies the last filter again with its values.

/// Smart-filter view state that isn't in the file: folded rows, the last filter, which layer's
/// filter mask is targeted (per document).
@MainActor @Observable final class SmartFilterUI {
    static let shared = SmartFilterUI()
    /// Layers whose Smart Filters rows are folded.
    var collapsed: Set<UUID> = []
    /// Filter ▸ Last Filter: the last filter applied with OK (or by Last Filter), values included.
    var last: SmartFilter?
    /// The document it was used in, which holds its files (Displace's map).
    private(set) var lastPackage: DocumentPackage?
    func remember(_ f: SmartFilter, from p: DocumentPackage) { last = f; lastPackage = p }
    /// Document id → the layer whose filter mask is targeted.
    var maskTarget: [UUID: UUID] = [:]

    func isOpen(_ id: UUID) -> Bool { !collapsed.contains(id) }
    func toggle(_ id: UUID) { if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) } }
}

extension DocumentModel {
    /// Painting goes into the active layer's filter mask (its thumbnail was clicked). Cleared by
    /// clicking any other thumbnail of a row (`target(_:of:)`), or when another layer is active.
    var targetsFilterMask: Bool {
        get {
            guard let id = activeLayerID, SmartFilterUI.shared.maskTarget[self.id] == id, !targetsMask, !targetsVectorMask else { return false }
            return activeLayer?.filterMask != nil
        }
        set {
            if newValue, let id = activeLayerID {
                SmartFilterUI.shared.maskTarget[self.id] = id
                targetsMask = false
                targetsVectorMask = false
            } else {
                SmartFilterUI.shared.maskTarget[self.id] = nil
            }
        }
    }

    /// Whether the Filter menu's filters can run on the active layer.
    var canAddSmartFilter: Bool {
        guard channels.alphas.isEmpty, let l = activeLayer, selectedLayerIDs.count == 1 else { return false }
        return l.canHaveSmartFilters && !l.locks.all
    }

    /// A filter on top of `layerID`'s stack (one History step named after the filter).
    func addSmartFilter(_ f: SmartFilter, to layerID: UUID? = nil) {
        guard let id = layerID ?? activeLayerID, let l = document.layer(id), l.canHaveSmartFilters else { NSSound.beep(); return }
        let sel = selection
        var f = f
        f.channels = partialColors                                  // the Channels panel's, when only some are selected
        change(label: f.label) { Self.append(f, to: id, in: &$0, selection: sel) }
        SmartFilterUI.shared.remember(f, from: package)
    }

    /// The first filter brings Photoshop's white filter mask, or with a selection one that shows
    /// the filter inside it.
    static func append(_ f: SmartFilter, to id: UUID, in d: inout PhotonDocument, selection: Mask? = nil) {
        d.update(id) { l in
            l.filters.append(f)
            if l.filterMask == nil { l.filterMask = selection.map { LayerMask($0, linked: false) } ?? LayerMask(Mask(base: 1)) }
        }
    }

    /// Filter ▸ Last Filter: the last filter again, with its values, on the active layer.
    func applyLastFilter() {
        guard var f = SmartFilterUI.shared.last, canRunFilter(f.kind) else { NSSound.beep(); return }
        f.id = UUID()
        f.enabled = true
        let stark = f.values["stark"]
        f.paintsWithToolColors()
        f.values["stark"] = stark
        if let m = f.displaceMap, let from = SmartFilterUI.shared.lastPackage {           // this document may lack the map
            do { try m.copied(from: from, to: package) } catch {
                DocumentSession.shared.alert = "“\(m.name)”, the displacement map, isn't there any more. Choose Filter ▸ Distort ▸ Displace to pick one."
                return
            }
        }
        if let why = f.plugInNotice { DocumentSession.shared.alert = why; return }
        if filtersGreys(f.kind) { filterAlphas(f); return }
        if let c = f.lensProfile, let l = activeLayer {          // a lens profile is resolved for this layer's photo
            f.lensProfile = LensProfileOptions.reresolved(c, context: LensProfileContext.layer(l, in: document, package: package))
        }
        if f.wideAngle?.profile != nil, let l = activeLayer {    // and so is Auto's
            guard let p = WideAngle.profile(for: LensProfileContext.layer(l, in: document, package: package)) else {
                DocumentSession.shared.alert = WideAngle.problem(.auto, size: .zero, profile: nil)
                return
            }
            f.wideAngle?.profile = p
        }
        addSmartFilter(f)
    }

    func replaceSmartFilter(_ layerID: UUID, at i: Int, with f: SmartFilter, label: String) {
        guard let l = document.layer(layerID), l.filters.indices.contains(i) else { return }
        change(label: label) { $0.update(layerID) { $0.filters[i] = f } }
    }

    /// The eye on one filter's row.
    func toggleSmartFilter(_ layerID: UUID, at i: Int) {
        guard let l = document.layer(layerID), l.filters.indices.contains(i) else { return }
        let on = !l.filters[i].enabled
        change(label: on ? "Enable Smart Filter" : "Disable Smart Filter") { $0.update(layerID) { $0.filters[i].enabled = on } }
    }

    /// The eye on the "Smart Filters" row: every filter off, or all back on.
    func toggleAllSmartFilters(_ layerID: UUID) {
        guard let l = document.layer(layerID), !l.filters.isEmpty else { return }
        let on = !l.filters.contains { $0.enabled }
        change(label: on ? "Enable Smart Filters" : "Disable Smart Filters") {
            $0.update(layerID) { for i in $0.filters.indices { $0.filters[i].enabled = on } }
        }
    }

    /// Delete Smart Filter; the filter mask goes with the last one.
    func deleteSmartFilter(_ layerID: UUID, at i: Int) {
        guard let l = document.layer(layerID), l.filters.indices.contains(i) else { return }
        change(label: "Delete Smart Filter") {
            $0.update(layerID) { l in
                l.filters.remove(at: i)
                if l.filters.isEmpty { l.filterMask = nil }
            }
        }
    }

    /// Clear Smart Filters (every filter and the filter mask).
    func clearSmartFilters(_ layerID: UUID) {
        guard let l = document.layer(layerID), !l.filters.isEmpty || l.filterMask != nil else { return }
        change(label: "Clear Smart Filters") { $0.update(layerID) { $0.filters = []; $0.filterMask = nil } }
        if SmartFilterUI.shared.maskTarget[id] == layerID { targetsFilterMask = false }
    }

    /// Drag a filter row: `from` and `to` are indices in application order (0 = first applied).
    func moveSmartFilter(_ layerID: UUID, from: Int, to: Int) {
        guard let l = document.layer(layerID), l.filters.indices.contains(from) else { return }
        let t = min(max(to, 0), l.filters.count - 1)
        guard t != from else { return }
        change(label: "Move Smart Filter") {
            $0.update(layerID) { l in
                let f = l.filters.remove(at: from)
                l.filters.insert(f, at: t)
            }
        }
    }

    // MARK: Filter mask

    func targetFilterMask(_ layerID: UUID) {
        guard document.layer(layerID)?.filterMask != nil else { NSSound.beep(); return }
        if selectedLayerIDs != [layerID] { select([layerID]) }
        targetsFilterMask = true
        maskToolState.viewMaskOnly = false
    }

    func toggleFilterMaskEnabled(_ layerID: UUID) {
        guard let m = document.layer(layerID)?.filterMask else { return }
        change(label: m.enabled ? "Disable Filter Mask" : "Enable Filter Mask") { $0.update(layerID) { $0.filterMask?.enabled.toggle() } }
    }

    func deleteFilterMask(_ layerID: UUID) {
        guard document.layer(layerID)?.filterMask != nil else { return }
        change(label: "Delete Filter Mask") { $0.update(layerID) { $0.filterMask = nil } }
        if SmartFilterUI.shared.maskTarget[id] == layerID { targetsFilterMask = false }
    }

    /// Add Filter Mask (white), or from the selection when there is one.
    func addFilterMask(_ layerID: UUID) {
        guard let l = document.layer(layerID), l.filterMask == nil, !l.filters.isEmpty else { NSSound.beep(); return }
        var m = LayerMask(Mask(base: 1))
        if let sel = selection {
            m = LayerMask(sel, linked: false)                       // canvas-normalised, like the selection
        }
        change(label: "Add Filter Mask") { $0.update(layerID) { $0.filterMask = m } }
    }

    func invertFilterMask(_ layerID: UUID) {
        guard document.layer(layerID)?.filterMask != nil else { return }
        change(label: "Invert") { $0.update(layerID) { $0.filterMask?.mask.invert.toggle() } }
    }
}
