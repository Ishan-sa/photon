import AppKit
import PhotonCore
import SwiftUI

// Owner: files agent. New / Open / Save / Save As / Close / recovery / outside-change reload,
// Edit in Photoshop Mode, Place Embedded / drag / paste, Export As / Quick Export.

extension DocumentSession {
    func newDocument(width: Int, height: Int, ppi: Double, background: DocumentBackground, color: RGB, colorSpace: DocColorSpace) {}
    /// ⌘O in Photoshop mode: documents open; photos become documents beside them.
    func presentOpenPanel() {}
    func open(_ url: URL) {}
    /// ⌘E in Lightroom mode on the current photo.
    func editInPhotoshop(from library: LibraryModel) {}
    @discardableResult func save(_ doc: DocumentModel) -> Bool { false }
    @discardableResult func saveAs(_ doc: DocumentModel) -> Bool { false }
    /// Asks to save unsaved changes; false if the user cancelled.
    @discardableResult func close(_ doc: DocumentModel) -> Bool { remove(doc); return true }
    /// Before quitting: asks for each unsaved document; false cancels the quit.
    func closeAllForQuit() -> Bool { true }
    func placeEmbedded(into doc: DocumentModel) {}
    func place(_ files: [URL], into doc: DocumentModel, at point: CGPoint?) {}
    /// ⌘V with an image on the pasteboard.
    func paste(into doc: DocumentModel) {}
    func quickExportPNG(_ doc: DocumentModel) {}
    /// Offers back unsaved work after a crash (called at launch).
    func offerRecovery() {}
}

/// File ▸ New… (⌘N in Photoshop mode)
struct NewDocumentSheet: View {
    @Bindable var session: DocumentSession
    @Environment(\.dismiss) private var dismiss
    var body: some View { Text("New Document").padding().frame(width: 420) }   // stub
}

/// File ▸ Export ▸ Export As… (⌥⇧⌘W)
struct DocExportSheet: View {
    @Bindable var doc: DocumentModel
    @Environment(\.dismiss) private var dismiss
    var body: some View { Text("Export As").padding().frame(width: 420) }   // stub
}

extension PSHarness {
    static func files(_ a: [String], session: DocumentSession, library: LibraryModel) async {}   // stub: this feature's harness flags
}
