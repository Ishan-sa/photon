import AppKit
import PhotonCore
import SwiftUI

// Owner: type agent. Horizontal/Vertical Type (T), on-canvas editing, Character & Paragraph panels, Type menu.

final class TypeToolHandler: CanvasToolHandler {
    static let shared = TypeToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

extension PSHarness {
    /// --ps-type x,y,"text"[,size] · --ps-type-box x,y,w,h,"text" · --ps-type-set key=value (font, size, color, tracking, leading, alignment)
    static func typeTool(_ a: [String], session: DocumentSession) async {}   // stub
}
