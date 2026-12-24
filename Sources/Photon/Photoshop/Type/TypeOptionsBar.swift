import AppKit
import PhotonCore
import SwiftUI

// Owner: type agent. The Type tools' options bar: orientation, font family and style, size,
// anti-alias, alignment, colour, and ✓ / ⊘ while editing.

struct TypeOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var editor = TypeEditor.shared

    var body: some View {
        let styles = editor.currentStyles(doc: doc)
        let para = editor.currentParagraph(doc: doc)
        let aligns = editor.currentParagraphStyles(doc: doc).map(\.alignment)
        let font = uniform(styles) { $0.font }
        let family = font.map(TypeFonts.family)
        HStack(spacing: 10) {
            TypeToggleButton(symbol: "arrow.left.and.right.text.vertical", on: false,
                             help: "Toggle text orientation (horizontal / vertical)") {
                if editor.editing != nil || !editor.textLayers(doc).isEmpty {
                    let v: TextOrientation = para.orientation == .horizontal ? .vertical : .horizontal
                    editor.applyParagraph("Orientation") { $0.orientation = v }
                } else {
                    session.tool = switch session.tool { case .type: .verticalType; case .typeMask: .verticalTypeMask; case .verticalTypeMask: .typeMask; default: .type }
                }
            }
            divider
            FontFamilyPopup(family: family) { f in
                editor.applyCharacter("Font") { r in
                    if let ps = TypeFonts.font(family: f, style: TypeFonts.style(of: r.font)) { r.font = ps }
                }
            }
            .frame(width: 170, height: 22)
            FontStylePopup(family: family, style: font.map(TypeFonts.style)) { ps in
                editor.applyCharacter("Font") { $0.font = ps }
            }
            divider
            TypeNumberField(symbol: "textformat.size", value: uniform(styles) { $0.size }, unit: "pt", range: 0.5...1296, step: 1,
                            help: "Font size (drag the icon to scrub; ⇧⌘> / ⇧⌘< while editing)",
                            commit: { v in if let v { editor.applyCharacter("Font Size") { $0.size = v } } },
                            scrub: { v in editor.applyCharacter("Font Size", live: true) { $0.size = v } },
                            scrubEnded: { editor.endLive("Font Size") })
            Menu {
                ForEach(TextAntiAlias.allCases, id: \.self) { aa in
                    Button(TypeMenuActions.label(aa)) { editor.applyParagraph("Anti-Alias") { $0.antiAlias = aa } }
                }
            } label: {
                Text("aa  " + TypeMenuActions.label(para.antiAlias)).font(.system(size: 11))
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Anti-aliasing method")
            divider
            HStack(spacing: 2) {
                ForEach([PhotonCore.TextAlignment.left, .center, .right], id: \.self) { a in
                    TypeToggleButton(symbol: a.symbol, on: aligns.allSatisfy { $0 == a }, help: a.label + (a.shortcut.map { " (\($0))" } ?? "")) {
                        editor.applyParagraphStyle("Paragraph Alignment") { $0.alignment = a }
                    }
                }
            }
            divider
            TypeColorWell(color: uniform(styles) { $0.color })
            PSBarButton(title: "", symbol: "character.textbox", help: "Character and Paragraph panels") {
                TypeMenuActions.showPanel(PanelID.character); TypeMenuActions.showPanel(PanelID.paragraph)
            }
            if let d = doc, editor.isEditing(d) {
                divider
                PSBarButton(title: "", symbol: "nosign", help: "Cancel all current edits (Esc)") { editor.cancel() }
                PSBarButton(title: "", symbol: "checkmark", help: "Commit all current edits (⌘Return)") { editor.commit() }
            } else {
                Text(session.tool.isTypeMask ? "Click or drag, type, then ⌘Return: the letters become the selection."
                     : session.tool.isVerticalType ? "Click to type a column, drag for a box." : "Click to type, drag for a paragraph box, click text to edit.")
                    .foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }
}
