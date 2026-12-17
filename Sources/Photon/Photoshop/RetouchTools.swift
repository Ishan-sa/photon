import AppKit
import PhotonCore
import SwiftUI

// Owner: masks agent. Spot Healing, Healing, Remove and Clone Stamp painting onto a Retouch layer
// ("sample all layers"), created above the active layer when needed.

struct RetouchToolState {
    /// Clone/heal source (canvas px), set with ⌥-click.
    var source: CGPoint?
    var aligned = true
}

final class RetouchToolHandler: CanvasToolHandler {
    static let shared = RetouchToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}
