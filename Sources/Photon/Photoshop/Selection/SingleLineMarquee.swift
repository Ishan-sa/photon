import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Single Row and Single Column Marquee (in the M group, no key of their own): a click
// selects a 1-pixel row (or column) right across the canvas at the pointer. ⇧ adds, ⌥ subtracts,
// ⇧⌥ intersects (or the options bar's mode); the line follows the pointer until the button comes
// up; dragging inside the selection in New mode moves its outline, as with the other marquees.
// Feather doesn't apply (Photoshop greys it out for these two).

final class SingleLineMarqueeHandler: CanvasToolHandler {
    static let shared = SingleLineMarqueeHandler()

    private var op: SelectionOp = .replace
    private var drawing = false
    private var moving: OutlineDrag?
    private var column = false

    /// The 1-px rect a click at canvas px `p` selects (row: across the canvas at p.y; column: down it at p.x).
    static func line(at p: CGPoint, column: Bool, canvas: CGSize) -> CGRect {
        if column {
            let x = min(max(floor(p.x), 0), max(canvas.width - 1, 0))
            return CGRect(x: x, y: 0, width: 1, height: canvas.height)
        }
        let y = min(max(floor(p.y), 0), max(canvas.height - 1, 0))
        return CGRect(x: 0, y: y, width: canvas.width, height: 1)
    }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        moving = nil
        if OutlineDrag.begins(e, doc: doc) { moving = OutlineDrag(start: e.point); return }
        op = SelectionOp.from(shift: e.modifiers.contains(.shift), option: e.modifiers.contains(.option)) ?? SelectionUI.shared.options.mode
        column = session.tool == .singleColumnMarquee
        drawing = true
        var st = doc.selectionTool
        st.ellipse = false
        st.marquee = Self.line(at: e.point, column: column, canvas: doc.document.size)
        doc.selectionTool = st
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if let m = moving { m.drag(e, doc: doc); return }
        guard drawing else { return }
        doc.selectionTool.marquee = Self.line(at: e.point, column: column, canvas: doc.document.size)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if let m = moving { moving = nil; m.end(doc: doc); return }
        guard drawing else { return }
        drawing = false
        let r = Self.line(at: e.point, column: column, canvas: doc.document.size)
        doc.selectionTool.marquee = nil
        guard r.width >= 1, r.height >= 1 else { return }
        // no feather: Photoshop's single-line marquees ignore it
        doc.setSelection(DocumentSelection.rect(r, canvas: doc.document.size), op: op,
                         label: column ? "Single Column Marquee" : "Single Row Marquee")
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard event.keyCode == 53, drawing else { return false }       // Esc drops the line
        drawing = false
        doc.selectionTool.marquee = nil
        return true
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(SelectionToolOverlay(doc: doc, mapping: mapping))
    }

    var cursor: NSCursor { PSCursors.cursor(.crosshair) }

    /// The marquees' crosshair with the op's badge; inside the selection in New mode, the move arrow.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(session.tool, mode: SelectionUI.shared.options.mode) { i in
            i.insideSelection = c.point.map(doc.selectionContains) ?? false
        }
    }
}
