import PhotonCore
import SwiftUI

extension DocumentSession {
    /// The name Image ▸ Duplicate offers: "scan copy", past the open documents' names.
    func copyName(of doc: DocumentModel) -> String {
        DuplicateDocument.name(of: doc.title) { n in documents.contains { $0.title == n } }
    }

    /// Opens a document made from another as a new, unsaved one.
    @discardableResult func open(_ document: PhotonDocument, in package: DocumentPackage, named name: String) -> DocumentModel {
        DocumentFileState.shared.noteCreatedUntitled(package)
        let m = DocumentModel(document: document, package: package, fileURL: nil)
        m.untitledName = name
        m.markDirty()
        add(m)
        DocumentFileState.shared.didOpen(m, session: self)
        return m
    }

    /// Image ▸ Duplicate: the document as it is now, saved or not.
    @discardableResult func duplicate(_ doc: DocumentModel, as name: String? = nil, merged: Bool = false) -> DocumentModel? {
        if doc.transformState.isActive { doc.commitTransform() }
        let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = n.isEmpty ? copyName(of: doc) : n
        do {
            let to = DocumentPackage.untitledDirectory.appendingPathComponent("\(UUID().uuidString).\(DocumentPackage.pathExtension)", isDirectory: true)
            try FileManager.default.createDirectory(at: DocumentPackage.untitledDirectory, withIntermediateDirectories: true)
            let made = try DuplicateDocument.make(doc.document, in: doc.package, to: to, merged: merged)
            return open(made.document, in: made.package, named: title)
        } catch {
            alert = "“\(doc.title)” couldn't be duplicated. \(error.localizedDescription)"
            return nil
        }
    }
}

/// Image ▸ Duplicate…: the copy's name, and Duplicate Merged Layers Only.
struct DuplicateDocumentDialog: View {
    let doc: DocumentModel
    let close: () -> Void
    @State private var name: String
    @State private var merged = false
    private let offered: String

    static func present(_ doc: DocumentModel?) {
        guard let doc else { return }
        PSDialog.present { close in DuplicateDocumentDialog(doc: doc, close: close) }
    }

    init(doc: DocumentModel, close: @escaping () -> Void) {
        self.doc = doc; self.close = close
        offered = DocumentSession.shared.copyName(of: doc)
        _name = State(initialValue: offered)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Duplicate Image").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow { Text("Duplicate:").gridColumnAlignment(.trailing); Text(doc.title).lineLimit(1).truncationMode(.middle) }
                GridRow { Text("As:"); TextField("", text: $name).labelsHidden() }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Toggle("Duplicate Merged Layers Only", isOn: $merged).disabled(doc.document.layers.count < 2)
                }
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { name = offered; merged = false })
                Button("OK") { close(); DocumentSession.shared.duplicate(doc, as: name, merged: merged) }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 380)
    }
}
