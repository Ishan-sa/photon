import AppKit
import PhotonCore
import SwiftUI

// Owner: masks agent. Phase 1: today's mask features on document layers — Brush/Eraser/Gradient
// on the targeted mask, AI selects (frozen into the package), luminance/colour range, overlay.

struct MaskToolState {
    /// Show the active mask as a red overlay (\).
    var showOverlay = false
}

final class MaskPaintToolHandler: CanvasToolHandler {
    static let shared = MaskPaintToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

/// Object Selection (W): drag a box, the object becomes the active layer's mask.
final class ObjectSelectToolHandler: CanvasToolHandler {
    static let shared = ObjectSelectToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

enum AISelectKind { case subject, sky, background, people }

extension DocumentModel {
    /// Layer ▸ Layer Mask ▸ Reveal All / Hide All.
    func addMask(revealAll: Bool) {}
    func deleteMask() {}
    func invertMask() {}
    /// Select ▸ Subject / Sky / Background / People on the active layer's mask (frozen raster).
    func aiMask(_ kind: AISelectKind, subtract: Bool) {}
    /// Luminance / colour range items on the active layer's mask.
    func addLuminanceRange() {}
}

extension PSHarness {
    static func masks(_ a: [String], session: DocumentSession) async {}   // stub: this feature's harness flags
}
