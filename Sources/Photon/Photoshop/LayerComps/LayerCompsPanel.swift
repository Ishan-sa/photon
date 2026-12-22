import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Layer Comps panel (Window ▸ Layer Comps): Last Document State first, then the comps.
// The mark at a row's left shows which one the document has; clicking there applies it. Previous,
// next, the Update buttons, New (⌥-click skips the options) and Delete along the bottom.

extension DocumentModel {
    func newLayerComp(ask: Bool = true) {
        guard ask else { change(label: "New Layer Comp") { $0.addComp() }; return }
        LayerCompOptions.present(self, nil)
    }

    func applyLayerComp(_ id: UUID?) {
        guard let id else { NSSound.beep(); return }
        change(label: "Apply Layer Comp") { $0.applyComp(id) }
    }

    func stepLayerComp(_ by: Int, among ids: Set<UUID> = []) {
        // with several comps picked, the arrows go through those only
        var d = document
        if ids.count > 1 { d.comps.removeAll { !ids.contains($0.id) } }
        applyLayerComp(d.comp(after: document.appliedComp, by: by))
    }

    func restoreLastDocumentState() {
        guard document.lastState != nil else { return }
        change(label: "Restore Last Document State") { $0.restoreLastState() }
    }

    func updateLayerComps(_ ids: Set<UUID>, _ parts: LayerComp.Parts = .all) {
        change(label: "Update Layer Comp") { $0.updateComps(ids, parts) }
    }

    func duplicateLayerComp(_ id: UUID) {
        change(label: "Duplicate Layer Comp") { d in
            guard let i = d.comps.firstIndex(where: { $0.id == id }) else { return }
            var c = d.comps[i]
            c.id = UUID(); c.name += " copy"
            d.comps.insert(c, at: i + 1)
        }
    }

    func deleteLayerComps(_ ids: Set<UUID>) {
        change(label: "Delete Layer Comp") { d in d.comps.removeAll { ids.contains($0.id) } }
    }

    func editLayerComp(_ id: UUID, _ label: String = "Layer Comp Options", _ body: (inout LayerComp) -> Void) {
        change(label: label) { d in if let i = d.comps.firstIndex(where: { $0.id == id }) { body(&d.comps[i]) } }
    }
}

struct LayerCompsPanel: View {
    @Bindable var session: DocumentSession
    var body: some View {
        PanelSection(title: "Layer Comps") {
            if let doc = session.active {
                LayerCompsBody(doc: doc).id(ObjectIdentifier(doc))
            } else {
                Text("No document open.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct LayerCompsBody: View {
    @Bindable var doc: DocumentModel
    @State private var picked: Set<UUID> = []
    @State private var renaming: UUID?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    private var comps: [LayerComp] { doc.document.comps }
    private var chosen: Set<UUID> { picked.intersection(comps.map(\.id)) }

    var body: some View {
        let shown = doc.document.currentComp
        VStack(spacing: 6) {
            VStack(spacing: 0) {
                row(mark: shown == nil, dim: false, picked: false, apply: { doc.restoreLastDocumentState() }) {
                    Text("Last Document State").font(.system(size: 12)).lineLimit(1)
                    Spacer()
                }
                .help(doc.document.lastState == nil ? "The layers as they are" : "Click the box to put the layers back as they were before a comp was applied")
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(comps) { c in compRow(c, shown: shown == c.id) } }
                }
                .frame(height: min(CGFloat(comps.count) * 26, 208))
            }
            .background(Color(white: 0.15))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            buttons
        }
    }

    private var buttons: some View {
        let ids = chosen
        return HStack(spacing: 9) {
            tool("arrowtriangle.left.fill", "Apply Previous Selected Layer Comp", comps.isEmpty) { doc.stepLayerComp(-1, among: ids) }
            tool("arrowtriangle.right.fill", "Apply Next Selected Layer Comp", comps.isEmpty) { doc.stepLayerComp(1, among: ids) }
            Spacer()
            tool("eye", "Update Visibility", ids.isEmpty) { doc.updateLayerComps(ids, .visibility) }
            tool("arrow.up.and.down.and.arrow.left.and.right", "Update Position", ids.isEmpty) { doc.updateLayerComps(ids, .position) }
            tool("fx", "Update Appearance", ids.isEmpty) { doc.updateLayerComps(ids, .appearance) }
            tool("arrow.triangle.2.circlepath", "Update Layer Comp", ids.isEmpty) { doc.updateLayerComps(ids) }
            tool("plus.square", "Create New Layer Comp (⌥-click: without the options)", false) { doc.newLayerComp(ask: !NSEvent.modifierFlags.contains(.option)) }
            tool("trash", "Delete Layer Comp", ids.isEmpty) { doc.deleteLayerComps(ids); picked = [] }
        }
        .buttonStyle(.borderless)
    }

    private func tool(_ icon: String, _ help: String, _ off: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Group { if icon == "fx" { Text("fx").font(.system(size: 12, weight: .medium)).italic() } else { Image(systemName: icon) } }
                .frame(minWidth: 16, minHeight: 18).contentShape(Rectangle())
        }
        .help(help).accessibilityLabel(help).disabled(off)
    }

    private func row<C: View>(mark: Bool, dim: Bool, picked: Bool, apply: @escaping () -> Void, @ViewBuilder content: () -> C) -> some View {
        HStack(spacing: 6) {
            Button(action: apply) {
                Image(systemName: "list.bullet.rectangle.fill").font(.system(size: 10))
                    .foregroundStyle(mark ? Color(white: 0.9) : .clear)
                    .frame(width: 24, height: 26).background(Color.white.opacity(0.04)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(mark ? "Shown" : "Apply")
            content()
        }
        .padding(.trailing, 8).frame(height: 26)
        .foregroundStyle(Color(white: 0.9))
        .background(picked ? DocLayerRow.selection : .clear)
        .contentShape(Rectangle())
    }

    private func compRow(_ c: LayerComp, shown: Bool) -> some View {
        let gone = c.missing(in: doc.document)
        return row(mark: shown, dim: false, picked: picked.contains(c.id), apply: { doc.applyLayerComp(c.id) }) {
            if renaming == c.id {
                TextField("", text: $newName).textFieldStyle(.plain).font(.system(size: 12)).focused($nameFocused)
                    .onSubmit { rename(c) }
                    .onExitCommand { renaming = nil }
                    .onChange(of: nameFocused) { _, f in if !f { rename(c) } }
            } else {
                Text(c.name).font(.system(size: 12)).lineLimit(1)
                    .onTapGesture(count: 2) { newName = c.name; renaming = c.id; nameFocused = true }
                    .simultaneousGesture(TapGesture().onEnded { pick(c.id) })
            }
            Spacer(minLength: 4)
            if gone > 0 {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 10)).foregroundStyle(.yellow)
                    .help("\(gone == 1 ? "A layer" : "\(gone) layers") of this comp \(gone == 1 ? "is" : "are") gone, so it can't be fully restored. Update it to clear this.")
            }
            HStack(spacing: 4) {
                part("eye", c.visibility, "Visibility") { doc.editLayerComp(c.id) { $0.visibility.toggle() } }
                part("arrow.up.and.down.and.arrow.left.and.right", c.position, "Position") { doc.editLayerComp(c.id) { $0.position.toggle() } }
                part("fx", c.appearance, "Appearance") { doc.editLayerComp(c.id) { $0.appearance.toggle() } }
            }
        }
        .help(c.comment)
        .onTapGesture(count: 2) { LayerCompOptions.present(doc, c.id) }
        .simultaneousGesture(TapGesture().onEnded { pick(c.id) })
        .contextMenu {
            Button("Apply Layer Comp") { doc.applyLayerComp(c.id) }
            Button("Update Layer Comp") { doc.updateLayerComps([c.id]) }
            Divider()
            Button("Duplicate Layer Comp") { doc.duplicateLayerComp(c.id) }
            Button("Delete Layer Comp") { doc.deleteLayerComps([c.id]) }
            Divider()
            Button("Layer Comp Options…") { LayerCompOptions.present(doc, c.id) }
        }
        .draggable(c.id.uuidString)
        .dropDestination(for: String.self) { ids, _ in
            guard let from = ids.first.flatMap(UUID.init), from != c.id, comps.contains(where: { $0.id == from }) else { return false }
            doc.change(label: "Reorder Layer Comps") { d in
                guard let i = d.comps.firstIndex(where: { $0.id == from }), let j = d.comps.firstIndex(where: { $0.id == c.id }) else { return }
                d.comps.insert(d.comps.remove(at: i), at: j)
            }
            return true
        }
    }

    private func part(_ icon: String, _ on: Bool, _ name: String, _ toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            Group { if icon == "fx" { Text("fx").font(.system(size: 10)).italic() } else { Image(systemName: icon).font(.system(size: 9)) } }
                .foregroundStyle(on ? Color(white: 0.85) : Color(white: 0.35)).frame(width: 15, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(name): \(on ? "on" : "off")").accessibilityLabel(name)
    }

    private func rename(_ c: LayerComp) {
        guard renaming == c.id else { return }
        renaming = nil
        let n = newName.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty, n != c.name { doc.editLayerComp(c.id, "Rename Layer Comp") { $0.name = n } }
    }

    private func pick(_ id: UUID) {
        let f = NSEvent.modifierFlags
        if f.contains(.command) { if picked.contains(id) { picked.remove(id) } else { picked.insert(id) } }
        else if f.contains(.shift), let a = comps.firstIndex(where: { picked.contains($0.id) }), let b = comps.firstIndex(where: { $0.id == id }) {
            picked = Set(comps[min(a, b)...max(a, b)].map(\.id))
        } else { picked = [id] }
    }
}

/// New Layer Comp / Layer Comp Options: name, Apply to Layers, comment.
struct LayerCompOptions: View {
    static func present(_ doc: DocumentModel, _ id: UUID?) {
        guard id == nil || doc.document.comp(id) != nil else { return }
        PSDialog.present { close in LayerCompOptions(doc: doc, id: id, start: doc.document.comp(id), close: close) }
    }

    @Bindable var doc: DocumentModel
    let id: UUID?
    let start: LayerComp?
    let close: () -> Void
    @State private var name: String
    @State private var comment: String
    @State private var visibility: Bool
    @State private var position: Bool
    @State private var appearance: Bool

    init(doc: DocumentModel, id: UUID?, start: LayerComp?, close: @escaping () -> Void) {
        self.doc = doc; self.id = id; self.start = start; self.close = close
        _name = State(initialValue: start?.name ?? doc.document.nextCompName)
        _comment = State(initialValue: start?.comment ?? "")
        _visibility = State(initialValue: start?.visibility ?? true)
        _position = State(initialValue: start?.position ?? true)
        _appearance = State(initialValue: start?.appearance ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(id == nil ? "New Layer Comp" : "Layer Comp Options").font(.headline)
            HStack { Text("Name:").frame(width: 74, alignment: .trailing); TextField("", text: $name) }
            HStack(alignment: .top) {
                Text("Apply to Layers:").frame(width: 74, alignment: .trailing).multilineTextAlignment(.trailing)
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Visibility", isOn: $visibility)
                    Toggle("Position", isOn: $position)
                    Toggle("Appearance (Layer Style)", isOn: $appearance)
                }
            }
            HStack(alignment: .top) {
                Text("Comment:").frame(width: 74, alignment: .trailing)
                TextEditor(text: $comment).font(.system(size: 12)).scrollContentBackground(.hidden).padding(4).frame(height: 60)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.15)))
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: {
                    name = start?.name ?? doc.document.nextCompName; comment = start?.comment ?? ""
                    visibility = start?.visibility ?? true; position = start?.position ?? true; appearance = start?.appearance ?? true
                })
                Button("OK") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 360)
    }

    private func save() {
        var p: LayerComp.Parts = []
        if visibility { p.insert(.visibility) }
        if position { p.insert(.position) }
        if appearance { p.insert(.appearance) }
        let n = name.trimmingCharacters(in: .whitespaces)
        if let id { doc.editLayerComp(id) { c in if !n.isEmpty { c.name = n }; c.comment = comment; c.parts = p } }
        else { doc.change(label: "New Layer Comp") { $0.addComp(name: n, comment: comment, parts: p) } }
        close()
    }
}
