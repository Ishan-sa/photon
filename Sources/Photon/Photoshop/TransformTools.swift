import AppKit
import PhotonCore
import SwiftUI

// Owner: transform agent. Move tool, Free Transform (⌘T), nudges, align/distribute.

/// Free Transform in progress (the box, handles, the layers being transformed and their start transforms).
struct TransformToolState {
    var isActive: Bool { false }   // stub
}

final class MoveToolHandler: CanvasToolHandler {
    static let shared = MoveToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

final class TransformToolHandler: CanvasToolHandler {
    static let shared = TransformToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

enum AlignEdge { case left, horizontalCenter, right, top, verticalCenter, bottom }

extension DocumentModel {
    /// ⌘T on the selected layers.
    func beginFreeTransform() {}
    func commitTransform() {}
    func cancelTransform() {}
    /// Arrow keys with Move (⇧ = 10 px).
    func nudge(dx: Double, dy: Double) {}
    func align(_ edge: AlignEdge) {}
    func distribute(_ edge: AlignEdge) {}
    /// Edit ▸ Transform ▸ Flip / Rotate 90° on the selected layers.
    func flipSelected(horizontal: Bool) {}
    func rotateSelected90(clockwise: Bool) {}
}

extension PSHarness {
    static func transform(_ a: [String], session: DocumentSession) async {}   // stub: this feature's harness flags
}
