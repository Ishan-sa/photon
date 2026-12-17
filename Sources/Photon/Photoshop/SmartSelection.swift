import AppKit
import PhotonCore
import SwiftUI

// Owner: smart-selection agent. Magic Wand, Quick Selection, Select ▸ Color Range…, Select ▸
// Modify (Expand, Contract, Feather ⇧F6, Smooth, Border), Select ▸ Subject / Sky / Focus Area-ish.

/// Magic Wand (W): tolerance, contiguous, anti-alias, sample all layers.
final class MagicWandToolHandler: CanvasToolHandler {
    static let shared = MagicWandToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

/// Quick Selection (W): paint to grow a selection along edges.
final class QuickSelectionToolHandler: CanvasToolHandler {
    static let shared = QuickSelectionToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

enum SelectionModify { case expand(Double), contract(Double), feather(Double), smooth(Double), border(Double) }

extension DocumentModel {
    /// Select ▸ Modify (pixel amounts at 100%).
    func modifySelection(_ m: SelectionModify) {}
    /// Select ▸ Subject / Sky (whole composite, frozen into the package like AI masks).
    func selectSubject() {}
    func selectSky() {}
}

/// Select ▸ Color Range… sheet.
struct ColorRangeSheet: View {
    @Bindable var doc: DocumentModel
    @Environment(\.dismiss) private var dismiss
    var body: some View { Text("Color Range").padding().frame(width: 420) }   // stub
}

/// Select ▸ Modify ▸ … amount sheet.
struct ModifySelectionSheet: View {
    @Bindable var doc: DocumentModel
    let kind: String
    @Environment(\.dismiss) private var dismiss
    var body: some View { Text(kind).padding().frame(width: 300) }   // stub
}

extension PSHarness {
    /// --ps-wand x,y[,tolerance] · --ps-quick-select x1,y1,x2,y2 · --ps-modify expand:10|contract:10|feather:8|smooth:4|border:6 · --ps-select-subject · --ps-color-range #hex,fuzziness
    static func smartSelections(_ a: [String], session: DocumentSession) async {}   // stub
}
