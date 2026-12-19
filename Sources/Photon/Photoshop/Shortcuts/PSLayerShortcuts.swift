import AppKit
import CoreImage
import PhotonCore

// Layer and edit commands that exist for their Photoshop shortcuts: blend-mode keys, layer
// stepping, ⌘/ ⌘, /, Toggle Last State, fills that keep transparency, and Image ▸ Adjustments as
// clipped adjustment layers.

extension DocumentModel {
    // MARK: Blend modes (⇧⌥ letters, ⇧+ / ⇧−)

    /// ⇧⌥N, ⇧⌥M…: the mode on every selected layer that takes one.
    func setBlendFromKeys(_ mode: PhotonCore.BlendMode) {
        guard !blendableSelection.isEmpty else { NSSound.beep(); return }
        setBlend(mode)
    }

    /// ⇧+ / ⇧−: the next/previous mode in Photoshop's menu order, from the active layer's.
    func cycleBlend(by step: Int) {
        guard let l = activeLayer ?? selectedLayers.last, !blendableSelection.isEmpty else { NSSound.beep(); return }
        let current: PhotonCore.BlendMode? = {
            if case .group(let g) = l.content, g.passThrough { return nil }
            return l.blend
        }()
        setBlend(PSBlendCycle.next(current, by: step, group: l.isGroup))
    }

    // MARK: Layer selection (⌥] ⌥[ ⇧⌥] ⇧⌥[ ⌥. ⌥,)

    func stepLayerSelection(up: Bool, add: Bool) {
        if add {
            let r = PSLayerNavigation.extend(selectedLayerIDs, active: activeLayerID, up: up, in: document)
            select(r.selection, active: r.active)
        } else if let next = PSLayerNavigation.step(from: activeLayerID, up: up, in: document) {
            select([next])
        }
    }

    func selectEndLayer(top: Bool) {
        let rows = PSLayerNavigation.rows(document)
        if let id = top ? rows.first : rows.last { select([id]) }
    }

    // MARK: Locks and visibility (⌘/ ⌘, /)

    /// ⌘/: Lock All on the selected layers, or off when they're all locked.
    func toggleLockAll() {
        let ls = selectedLayers.filter { !$0.isBackground }
        guard !ls.isEmpty else { NSSound.beep(); return }
        setLock(.all, !ls.allSatisfy(\.locks.all))
    }

    /// /: Lock Transparent Pixels on the selected layers (off when they all have it).
    func toggleLockTransparency() {
        let ls = selectedLayers.filter { !$0.isBackground }
        guard !ls.isEmpty else { NSSound.beep(); return }
        setLock(.transparency, !ls.allSatisfy(\.locks.transparency))
    }

    /// ⌘,: hides the selected layers (shows them when they're all hidden).
    func toggleHideSelected() {
        let ids = selectedLayerIDs
        guard !ids.isEmpty else { return }
        let show = selectedLayers.allSatisfy { !$0.visible }
        change(label: show ? "Show Layers" : "Hide Layers") { d in for id in ids { d.update(id) { $0.visible = show } } }
    }

    // MARK: Fill, preserving transparency (⇧⌥⌫ / ⇧⌘⌫)

    /// The colour into the selection (everything without one), only where the active layer has
    /// pixels. Masks and adjustment/fill layers have no transparency to keep: a plain fill there.
    func fillPreservingTransparency(_ color: RGB) {
        guard let layer = activeLayer else { return }
        let paintsMask: Bool = {
            switch layer.content {
            case .adjustment, .fill, .group: return true
            default: return targetsMask && layer.mask != nil
            }
        }()
        if paintsMask || layer.isBackground { fillSelection(color); return }
        guard layer.locks.canPaint else { NSSound.beep(); return }
        // a pixel layer: a fill that keeps its alpha exactly (painting agent)
        if case .paint = layer.content { fillSelection(color, preserveTransparency: true); return }
        let size = document.size
        let r = DocumentSelection.rasterSize(canvas: size)
        let k = CGFloat(r.width) / size.width
        let ext = CGRect(x: 0, y: 0, width: r.width, height: r.height)
        let alpha = DocumentSelection.alphaAsGrey(renderer.render(document, layers: [layer.id], scale: k))
            .composited(over: CIImage(color: .black)).cropped(to: ext)
        let sel = DocumentSelection.image(selection ?? DocumentSelection.all, width: r.width, height: r.height, rasters: selectionRasters)
        let area = DocumentSelection.combineImages(sel, alpha, op: .intersect).cropped(to: ext)
        let pkg = package, id = layer.id
        var failure: Error?
        var target: UUID?
        do {
            let m = try DocumentSelection.frozenSelection(area, into: pkg)
            change(label: "Fill") { d in
                do { target = try DocumentSelection.paintFill(m, color: color, opacity: 1, layer: id, in: &d, package: pkg) } catch { failure = error }
            }
        } catch { failure = error }
        if let failure { DocumentSession.shared.alert = failure.localizedDescription; return }
        if let target, target != id { selectedLayerIDs = [target]; targetsMask = false }
    }

    // MARK: Image ▸ Adjustments as adjustment layers

    /// The adjustment as a layer above the active one, clipped to it (Photon's non-destructive
    /// Image ▸ Adjustments), with its mask targeted and Properties open.
    func addClippedAdjustment(_ adjustment: Adjustment, kind: Adjustment.Kind, name: String? = nil) {
        guard let active = activeLayer else { NSSound.beep(); return }
        let clip: Bool = {
            if active.isBackground || active.isGroup { return false }
            if case .adjustment = active.content { return active.clipped }   // joins a clipping group, never clips to an adjustment
            return true
        }()
        var newID: UUID?
        change(label: "New \(name ?? kind.label) Layer") { d in
            var l = DocumentLayerOps.makeAdjustmentLayer(kind, in: d)
            l.content = .adjustment(adjustment)
            if let name { l.name = name }
            l.clipped = clip
            newID = DocumentLayerOps.insertNew(l, active: active.id, in: &d)
        }
        guard let newID else { return }
        FadeCommand.imageAdjustments[id] = newID          // Edit ▸ Fade can fade it, as Photoshop fades an adjustment
        select([newID])
        targetsMask = true
        TypeMenuActions.showPanel(PanelID.properties)
    }

    /// ⇧⌘L / ⌥⇧⌘L / ⇧⌘B: a clipped Levels layer with values measured on the composite.
    func addAutoLevels(_ kind: PSAutoLevels.Kind) {
        guard let h = compositeHistograms() else { NSSound.beep(); return }
        let name = switch kind {
        case .tone: "Auto Tone"
        case .contrast: "Auto Contrast"
        case .color: "Auto Color"
        }
        addClippedAdjustment(.levels(PSAutoLevels.levels(kind, h)), kind: .levels, name: name)
    }

    /// Histograms of the visible composite, rendered with a 512 px long edge.
    func compositeHistograms() -> PSAutoLevels.Histograms? {
        let c = document.canvas
        let scale = min(1, 512 / CGFloat(max(c.width, c.height)))
        let img = renderer.render(document, scale: scale)
        let ext = CGRect(x: 0, y: 0, width: (CGFloat(c.width) * scale).rounded(.down), height: (CGFloat(c.height) * scale).rounded(.down))
        guard ext.width >= 1, ext.height >= 1 else { return nil }
        let w = Int(ext.width), h = Int(ext.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        DocCanvasNSView.context.render(img.cropped(to: ext), toBitmap: &px, rowBytes: w * 4, bounds: ext, format: .RGBA8,
                                       colorSpace: c.colorSpace.cgSpace)
        return PSAutoLevels.Histograms(rgba: px)
    }
}

// MARK: - Toggle Last State (⌥⌘Z)

/// ⌥⌘Z undoes the last step; pressed again (with nothing changed in between) it redoes it.
@MainActor enum PSToggleLastState {
    /// Per document: the revision right after a ⌥⌘Z undo.
    private static var undone: [UUID: Int] = [:]

    static func canToggle(_ doc: DocumentModel) -> Bool {
        undone[doc.id] == doc.revision ? doc.canRedo : doc.canUndo
    }

    static func toggle(_ doc: DocumentModel) {
        if undone[doc.id] == doc.revision, doc.canRedo {
            doc.redo()
            undone[doc.id] = nil
        } else if doc.canUndo {
            doc.undo()
            undone[doc.id] = doc.revision
        }
    }
}
