import AppKit
import PhotonCore
import SwiftUI

// Owner: selections agent. The selection model on documents, marching ants, Select menu actions
// and what a selection does to layers (⌘J, ⇧⌘J, Delete, Fill, Stroke, Crop to Selection, masks).

/// How a new selection combines with the current one (⇧ add, ⌥ subtract, ⇧⌥ intersect).
enum SelectionOp: String, CaseIterable { case replace, add, subtract, intersect }

extension DocumentModel {
    /// Sets or combines the selection (canvas-normalised mask) as one History step named `label`.
    func setSelection(_ mask: Mask?, op: SelectionOp = .replace, label: String = "Selection") {
        // stub: replace only
        selection = mask
    }
    func selectAll() {}
    func deselect() {}
    func reselect() {}
    func inverseSelection() {}
    /// ⌘J / ⇧⌘J
    func layerViaCopy() {}
    func layerViaCut() {}
    /// Delete with a selection: hides the selected area of the active layer (mask or erase).
    func clearSelectedArea() {}
    /// Adds a layer mask that reveals the selection (⌥: hides it).
    func maskFromSelection(hide: Bool) {}
    func cropToSelection() {}
    /// Select ▸ Save Selection / Load Selection.
    func saveSelection(name: String) {}
    func loadSelection(_ id: UUID, op: SelectionOp) {}
    /// ⌘-click a layer/mask thumbnail: its pixels or mask as a selection.
    func loadLayerAsSelection(_ id: UUID, mask: Bool, op: SelectionOp) {}
}

/// Rectangular / Elliptical Marquee (M).
final class MarqueeToolHandler: CanvasToolHandler {
    static let shared = MarqueeToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

/// Lasso / Polygonal Lasso (L).
final class LassoToolHandler: CanvasToolHandler {
    static let shared = LassoToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

/// Marching ants for `doc.selection`, and the Quick Mask overlay. Drawn by the canvas for any tool.
struct SelectionOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    var body: some View { EmptyView() }   // stub
}

extension PSHarness {
    /// --ps-select-rect x,y,w,h · --ps-select-ellipse x,y,w,h · --ps-select-all · --ps-deselect · --ps-inverse · --ps-layer-via-copy · --ps-mask-from-selection
    static func selections(_ a: [String], session: DocumentSession) async {}   // stub
}
