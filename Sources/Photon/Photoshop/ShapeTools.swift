import AppKit
import PhotonCore
import SwiftUI

// Owner: shapes agent. Rectangle, Ellipse, Polygon, Line (U) making shape layers; live shape
// properties; fill/stroke options; Pen in Shape mode.

final class ShapeToolHandler: CanvasToolHandler {
    static let shared = ShapeToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

extension PSHarness {
    /// --ps-shape rect|ellipse|polygon|line:x,y,w,h · --ps-shape-fill #hex|none · --ps-shape-stroke #hex,width,align
    static func shapes(_ a: [String], session: DocumentSession) async {}   // stub
}
