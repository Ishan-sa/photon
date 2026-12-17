import AppKit
import PhotonCore
import SwiftUI

// Owner: painting agent. Brush/Pencil/Eraser/Gradient on paint layers (and on masks via the
// existing MaskPaintToolHandler), Paint Bucket, the Color Picker, brush settings, opacity keys.

/// Decides what Brush, Pencil, Eraser and Gradient act on (paint pixels, a mask, Quick Mask) and paints.
final class PaintToolHandler: CanvasToolHandler {
    static let shared = PaintToolHandler()
    // stub: everything goes to the mask painter as before
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { MaskPaintToolHandler.shared.down(e, doc: doc, session: session) }
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { MaskPaintToolHandler.shared.drag(e, doc: doc, session: session) }
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { MaskPaintToolHandler.shared.up(e, doc: doc, session: session) }
    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) { MaskPaintToolHandler.shared.hover(e, doc: doc, session: session) }
    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool { MaskPaintToolHandler.shared.key(event, doc: doc, session: session) }
    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        MaskPaintToolHandler.shared.overlay(doc: doc, session: session, mapping: mapping)
    }
    var cursor: NSCursor { MaskPaintToolHandler.shared.cursor }
}

final class PaintBucketToolHandler: CanvasToolHandler {
    static let shared = PaintBucketToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

/// Photoshop's Color Picker (click a swatch).
struct PSColorPickerSheet: View {
    @Bindable var session: DocumentSession
    let foreground: Bool
    @Environment(\.dismiss) private var dismiss
    var body: some View { Text("Color Picker").padding().frame(width: 520) }   // stub
}

extension PSHarness {
    /// --ps-paint x1,y1,x2,y2[,#hex] · --ps-bucket x,y[,#hex] · --ps-paint-gradient x1,y1,x2,y2
    static func painting(_ a: [String], session: DocumentSession) async {}   // stub
}
