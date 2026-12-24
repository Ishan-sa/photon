import AppKit
import PhotonCore
import SwiftUI

// Window ▸ Paragraph Styles and Window ▸ Character Styles. Click a style: the text gets it.
// Double-click: its options. The + is the text's own changes on top of the style (overrides):
// the arrow button clears them, the check mark writes them into the style.

struct TypeStylesPanel: View {
    @Bindable var session: DocumentSession
    let kind: TypeStyleKind
    var body: some View {
        PanelSection(title: kind == .paragraph ? "Paragraph Styles" : "Character Styles") {
            if let doc = session.active { TypeStylesBody(doc: doc, kind: kind).id(ObjectIdentifier(doc)) }
            else { Text("No document open.").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct TypeStylesBody: View {
    @Bindable var doc: DocumentModel
    let kind: TypeStyleKind
    @Bindable private var editor = TypeEditor.shared
    @State private var renaming: UUID?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    private var items: [(id: UUID, name: String)] {
        kind == .paragraph ? doc.document.styles.paragraph.map { ($0.id, $0.name) } : doc.document.styles.character.map { ($0.id, $0.name) }
    }

    var body: some View {
        let shown = editor.shownStyle(kind, doc: doc)
        let current: UUID? = shown.id ?? nil
        VStack(spacing: 6) {
            VStack(spacing: 0) {
                row(nil, kind == .paragraph ? "Basic Paragraph" : "None", on: shown.id == .some(nil), plus: false)
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(items, id: \.id) { s in row(s.id, s.name, on: current == s.id, plus: current == s.id && shown.overridden) } }
                }
                .frame(height: min(CGFloat(max(items.count, 1)) * 24, 192))
            }
            .background(Color(white: 0.15))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            HStack(spacing: 9) {
                menu(current, overridden: shown.overridden)
                Spacer()
                tool("arrow.uturn.backward", "Clear Override", current == nil || !shown.overridden) { editor.clearOverrides(kind) }
                tool("checkmark", "Redefine Style by merging the override", current == nil || !shown.overridden) { editor.redefineStyle(kind) }
                tool("plus.square", kind == .paragraph ? "Create New Paragraph Style" : "Create New Character Style", false) { editor.newStyle(kind) }
                tool("trash", "Delete Style", current == nil) { if let current { editor.deleteStyles([current]) } }
            }
            .buttonStyle(.borderless)
        }
    }

    private func menu(_ current: UUID?, overridden: Bool) -> some View {
        Menu {
            Button(kind == .paragraph ? "New Paragraph Style" : "New Character Style") { editor.newStyle(kind) }
            Button("Style Options…") { if let current { TypeStyleOptions.present(kind, current, doc) } }.disabled(current == nil)
            Button("Duplicate Style") { if let current { editor.duplicateStyle(current) } }.disabled(current == nil)
            Button("Delete Style") { if let current { editor.deleteStyles([current]) } }.disabled(current == nil)
            Divider()
            Button("Clear Override") { editor.clearOverrides(kind) }.disabled(!overridden)
            Button("Redefine Style") { editor.redefineStyle(kind) }.disabled(!overridden)
            Divider()
            Button(kind == .paragraph ? "Load Paragraph Styles…" : "Load Character Styles…") { editor.loadStyles(kind) }
            Button("Save Default Type Styles") { editor.saveDefaultStyles() }
            Button("Load Default Type Styles") { editor.loadDefaultStyles() }
        } label: { Image(systemName: "line.3.horizontal") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Panel menu")
    }

    private func tool(_ icon: String, _ help: String, _ off: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).frame(minWidth: 16, minHeight: 18).contentShape(Rectangle()) }
            .help(help).accessibilityLabel(help).disabled(off)
    }

    @ViewBuilder private func row(_ id: UUID?, _ name: String, on: Bool, plus: Bool) -> some View {
        let label = HStack(spacing: 6) {
            Text("¶").font(.system(size: 11)).foregroundStyle(.secondary).opacity(kind == .paragraph ? 1 : 0)
                .overlay { if kind == .character { Text("A").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary) } }
            if let id, renaming == id {
                TextField("", text: $newName).textFieldStyle(.plain).font(.system(size: 12)).focused($nameFocused)
                    .onSubmit { rename(id) }
                    .onExitCommand { renaming = nil }
                    .onChange(of: nameFocused) { _, f in if !f { rename(id) } }
            } else {
                Text(name + (plus ? "+" : "")).font(.system(size: 12)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).frame(height: 24)
        .foregroundStyle(Color(white: 0.9))
        .background(on ? DocLayerRow.selection : .clear)
        .contentShape(Rectangle())
        if let id {
            label
                .onTapGesture(count: 2) { TypeStyleOptions.present(kind, id, doc) }
                .simultaneousGesture(TapGesture().onEnded { editor.applyStyle(kind, id) })
                .contextMenu {
                    Button("Style Options…") { TypeStyleOptions.present(kind, id, doc) }
                    Button("Rename Style") { newName = name; renaming = id; nameFocused = true }
                    Button("Duplicate Style") { editor.duplicateStyle(id) }
                    Button("Delete Style") { editor.deleteStyles([id]) }
                }
                .help(plus ? "The text has changes of its own on top of “\(name)”" : "Click to apply, double-click for its options")
        } else {
            label.onTapGesture { editor.applyStyle(kind, nil) }.help("No style: the text keeps how it looks")
        }
    }

    private func rename(_ id: UUID) {
        guard renaming == id else { return }
        renaming = nil
        editor.renameStyle(id, newName)
    }
}
