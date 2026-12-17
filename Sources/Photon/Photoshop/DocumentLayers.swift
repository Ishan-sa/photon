import AppKit
import PhotonCore
import SwiftUI

// Owner: layers agent. Layer commands (Layer menu, Layers panel buttons, shortcuts).

enum ArrangeMove { case forward, backward, front, back }

extension DocumentModel {
    /// ⇧⌘N: an empty pixel (paint) layer above the active one.
    func newPixelLayer() {}
    func newAdjustmentLayer(_ kind: Adjustment.Kind) {}
    func newFillLayer(_ kind: FillContent.Kind) {}
    /// ⌘J
    func duplicateSelected() {}
    func deleteSelected() {}
    /// ⌘G / ⇧⌘G
    func groupSelected() {}
    func ungroupSelected() {}
    /// ⌘] ⌘[ ⇧⌘] ⇧⌘[
    func arrangeSelected(_ move: ArrangeMove) {}
    /// ⌘E / ⇧⌘E / ⌥⇧⌘E / Flatten Image — render to an embedded bitmap layer.
    func mergeDown() {}
    func mergeVisible() {}
    func stampVisible() {}
    func flatten() {}
    func toggleVisibility(_ id: UUID) {}
    /// Layer ▸ New ▸ Layer from Background (the lock on Background).
    func convertBackground() {}
    func rename(_ id: UUID, to name: String) {}
    func selectAllLayers() {}
}

extension PSHarness {
    static func layers(_ a: [String], session: DocumentSession) async {}   // stub: this feature's harness flags
}
