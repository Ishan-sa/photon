import AppKit
import PhotonCore
import SwiftUI

// Edit ▸ Purge: gives back the memory undo, the clipboard and the History panel hold.

@MainActor enum Purge: String {
    case undo, clipboard, histories, all

    private static var session: DocumentSession { .shared }

    var canRun: Bool {
        switch self {
        case .undo: Self.session.active.map { !$0.undoStack.isEmpty || !$0.redoStack.isEmpty } ?? false
        case .clipboard: PSClipboard.hasOwn
        case .histories: Self.session.documents.contains { !$0.undoStack.isEmpty || !$0.redoStack.isEmpty }
        case .all: Self.clipboard.canRun || Self.histories.canRun
        }
    }

    func run() {
        TypeEditor.shared.commit()
        switch self {
        case .undo: Self.session.active?.purgeHistory()
        case .clipboard: PSClipboard.purge()
        case .histories: for d in Self.session.documents { d.purgeHistory() }
        case .all: PSClipboard.purge(); for d in Self.session.documents { d.purgeHistory() }
        }
    }

    var question: String {
        switch self {
        case .undo: "Purge this document's undo steps?"
        case .clipboard: "Purge the clipboard?"
        case .histories: "Purge the history of every open document?"
        case .all: "Purge the clipboard and the history of every open document?"
        }
    }
}

@MainActor enum PurgeDialog {
    static func present(_ k: Purge) {
        PSDialog.present { close in
            VStack(alignment: .leading, spacing: 10) {
                Text(k.question).font(.headline)
                Text("This can't be undone. The documents themselves stay as they are.").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                    Button("OK") { close(); k.run() }.keyboardShortcut(.defaultAction)
                }
            }
            .frame(width: 380)
        }
    }
}
