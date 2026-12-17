import AppKit
import PhotonCore
import SwiftUI

// Owner: paths agent. Pen (P), Freeform Pen, Add/Delete Anchor, Convert Point, Path Selection and
// Direct Selection (A), the Paths panel, vector masks (Layer ▸ Vector Mask), path → selection/fill/stroke.

/// Pen, Freeform Pen, Add/Delete Anchor, Convert Point.
final class PenToolHandler: CanvasToolHandler {
    static let shared = PenToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

/// Path Selection / Direct Selection.
final class PathSelectionToolHandler: CanvasToolHandler {
    static let shared = PathSelectionToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

extension DocumentModel {
    /// Layer ▸ Vector Mask ▸ Reveal All / Hide All / Current Path.
    func addVectorMask(revealAll: Bool) {}
    func vectorMaskFromCurrentPath() {}
    func deleteVectorMask() {}
    /// Rasterize ▸ Vector Mask (merge into the layer mask).
    func rasterizeVectorMask() {}
    /// Paths panel actions on the current path.
    func selectionFromPath(op: SelectionOp) {}
    func saveWorkPath(name: String) {}
    func deletePath(_ id: UUID?) {}
}

/// Window ▸ Paths.
struct DocPathsPanel: View {
    @Bindable var session: DocumentSession
    var body: some View { Text("Paths").foregroundStyle(.secondary) }   // stub
}

extension PSHarness {
    /// --ps-pen x,y;x,y;…[;close] · --ps-vector-mask reveal|hide|path · --ps-path-selection · --ps-save-path name
    static func paths(_ a: [String], session: DocumentSession) async {}   // stub
}
