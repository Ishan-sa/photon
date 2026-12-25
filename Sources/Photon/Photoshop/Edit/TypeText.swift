import AppKit
import PhotonCore

// Copying, pasting and typing text into the type being edited, and the Type menu's document-wide commands.

extension TypeEditor {
    /// Copies the selected characters with their formatting.
    func copyText() {
        guard let tv = textView, editing != nil else { return }
        syncFromStorage()
        let r = tv.selectedRange()
        guard r.length > 0, let t = content else { return }
        PSClipboard.copy(t.part(r))
    }

    /// `formatted`: type copied in Photon brings its fonts, sizes and colours; otherwise it takes the caret's.
    func pasteText(formatted: Bool) {
        guard editing != nil else { return }
        if formatted, var runs = PSClipboard.runs {
            // a character style of another document isn't here
            let known = Set((editingDoc?.document.typeStyles?.character ?? []).map(\.id))
            for i in runs.indices where runs[i].characterStyle.map({ !known.contains($0) }) == true { runs[i].characterStyle = nil }
            insert(runs)
        } else if let s = PSClipboard.pasteboard.string(forType: .string) { type(s) }
    }

    /// As if typed at the caret (over the selection).
    func type(_ s: String) {
        guard let tv = textView, editing != nil else { return }
        let plain = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        tv.breakUndoCoalescing()
        tv.insertText(plain, replacementRange: tv.selectedRange())
        tv.breakUndoCoalescing()
    }

    private func insert(_ runs: [TextRun]) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        let at = tv.selectedRange(), text = runs.map(\.text).joined()
        guard tv.shouldChangeText(in: at, replacementString: text) else { return }
        let s = NSMutableAttributedString()
        for r in runs { s.append(NSAttributedString(string: r.text, attributes: [.photonTypeStyle: TypeStyleBox(r)])) }
        if let p = tv.typingAttributes[.photonParagraphStyle] { s.addAttribute(.photonParagraphStyle, value: p, range: NSRange(location: 0, length: s.length)) }
        tv.breakUndoCoalescing()
        storage.replaceCharacters(in: at, with: s)
        tv.didChangeText()
        tv.setSelectedRange(NSRange(location: at.location + s.length, length: 0))
        if let last = runs.last { setTyping(run: last) }
        tv.breakUndoCoalescing()
    }
}

extension DocumentModel {
    /// Type that came with a PSD and still shows the way Photoshop drew it.
    var hasForeignType: Bool { document.allLayers.contains { if case .text(let t) = $0.content { t.psd != nil } else { false } } }

    func updateAllTextLayers() {
        TypeEditor.shared.commit()
        change(label: "Update All Text Layers") { DocumentFonts.updateAll(in: &$0) }
    }
}
