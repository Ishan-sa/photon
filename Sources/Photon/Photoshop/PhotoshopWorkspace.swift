import AppKit
import PhotonCore
import SwiftUI

// Owner: chrome agent. The Photoshop-mode window: document tabs, options bar, tool bar, canvas,
// docks, status bar, start screen. ContentView shows this in Photoshop mode.

struct PhotoshopWorkspace: View {
    @Bindable var library: LibraryModel
    @Bindable var session: DocumentSession
    var body: some View { Text("Photoshop").frame(maxWidth: .infinity, maxHeight: .infinity) }   // stub
}

/// Eyedropper (I): sets the foreground colour from the composite.
final class EyedropperToolHandler: CanvasToolHandler {
    static let shared = EyedropperToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

/// The sheet for `session.sheet` (each view comes from the feature that owns it).
struct PSSheetView: View {
    let sheet: PSSheet
    @Bindable var session: DocumentSession
    var body: some View {
        switch sheet {
        case .newDocument: NewDocumentSheet(session: session)
        case .imageSize: if let d = session.active { ImageSizeSheet(doc: d) }
        case .canvasSize: if let d = session.active { CanvasSizeSheet(doc: d) }
        case .exportAs: if let d = session.active { DocExportSheet(doc: d) }
        case .layerStyle: Text("Layer Style comes in phase 3").padding()
        }
    }
}

extension PSHarness {
    static func chrome(_ a: [String], session: DocumentSession) async {}   // stub: this feature's harness flags
}
