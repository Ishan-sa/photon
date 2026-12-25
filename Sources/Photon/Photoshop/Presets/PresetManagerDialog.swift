import PhotonCore
import SwiftUI

// Edit ▸ Presets ▸ Preset Manager…: one kind of preset at a time, to rename, delete, reorder, load and
// save. What's done here is done at once, as in the panels.

@MainActor enum PresetManagerDialog {
    static private(set) var model: PresetManagerModel?

    static func present(_ kind: PresetKind? = nil) {
        let m = PresetManagerModel()
        if let kind { m.kind = kind }
        if PSDialog.present({ close in PresetManagerView(model: m) { model = nil; close() } }) { model = m }
    }
    static func close() { model = nil; PSDialog.closeCurrent() }
}

@MainActor @Observable final class PresetManagerModel {
    private static var last = PresetKind.brushes
    var kind = PresetManagerModel.last { didSet { if kind != oldValue { Self.last = kind; picked = []; stop(); reload(); note = nil } } }
    private(set) var items: [PresetItem] = []
    @ObservationIgnored private(set) var pictures: [String: PresetPicture] = [:]
    var picked: Set<String> = [] { didSet { if picked != oldValue { stop() } } }
    /// The name being typed.
    var naming: String?
    /// Delete was clicked and waits for a yes.
    private(set) var asking = false
    private(set) var note: String?
    private(set) var failed = false

    init() { reload() }

    func reload() {
        items = PresetLibraries.items(kind)
        pictures = kind == .patterns ? Dictionary(PatternLibrary.shared.all.map { ($0.patternID, .pattern($0)) }, uniquingKeysWith: { a, _ in a })
            : PresetPicture.all(kind, in: PresetLibraries.listed(kind)).merging(PresetPicture.all(kind, in: .builtIn([kind]))) { a, _ in a }
        picked.formIntersection(items.map(\.id))
    }

    private func stop() { naming = nil; asking = false }

    struct Section: Identifiable { let id: String, title: String?, items: [PresetItem] }
    /// The user's by group, then Photon's own.
    var sections: [Section] {
        var out: [Section] = []
        for i in items {
            let title = i.builtIn ? "Photon's Own" : i.group ?? (kind.hasGroups && items.contains { !$0.builtIn && $0.group != nil } ? "In No Group" : nil)
            let id = (i.builtIn ? "own " : "mine ") + (title ?? "")
            if out.last?.id == id { out[out.count - 1] = Section(id: id, title: title, items: out.last!.items + [i]) } else { out.append(Section(id: id, title: title, items: [i])) }
        }
        return out
    }

    /// The picked ones, in order.
    var chosen: [PresetItem] { items.filter { picked.contains($0.id) } }
    private var mine: [PresetItem] { chosen.filter { !$0.builtIn } }
    var canChange: Bool { !picked.isEmpty && chosen.allSatisfy { !$0.builtIn } }
    var canRename: Bool { canChange && picked.count == 1 }
    func canMove(up: Bool) -> Bool {
        guard kind.hasOrder, canChange, Set(mine.map(\.group)).count == 1 else { return false }
        let peers = items.filter { !$0.builtIn && $0.group == mine[0].group }
        return up ? !picked.contains(peers[0].id) || !peers.prefix(picked.count).allSatisfy { picked.contains($0.id) }
            : !picked.contains(peers.last!.id) || !peers.suffix(picked.count).allSatisfy { picked.contains($0.id) }
    }

    @discardableResult private func attempt(_ body: () throws -> String?) -> Bool {
        do {
            note = try body(); failed = false
            PresetPanels.reload(kind == .patterns ? [.patterns] : [kind, .patterns])
            reload()
            return true
        } catch { note = error.localizedDescription; failed = true; reload(); return false }
    }

    func rename() { if canRename { asking = false; naming = mine[0].name } }
    func finishNaming() {
        guard let n = naming, let i = mine.first else { return }
        if attempt({ try PresetLibraries.rename(kind, i.id, to: n); return nil }) {
            naming = nil
            // a preset known by its name has another id now
            if kind.uniqueNames, let new = items.first(where: { !$0.builtIn && $0.name == n.trimmingCharacters(in: .whitespacesAndNewlines) }) { picked = [new.id] }
        }
    }

    func delete() { if canChange { naming = nil; asking = true } }
    func keep() { asking = false }
    func reallyDelete() {
        let n = mine.count
        asking = false
        attempt { try PresetLibraries.delete(kind, mine.map(\.id)); return "\(kind.count(n)) deleted." }
    }

    func move(up: Bool) { attempt { try PresetLibraries.nudge(kind, mine.map(\.id), up: up); return nil } }
    /// A drag in the list: rows of a section, to in front of its `to`th.
    func move(_ s: Section, _ from: IndexSet, _ to: Int) {
        let ids = from.map { s.items[$0].id }
        attempt { try PresetLibraries.move(kind, ids, before: s.items.indices.contains(to) ? s.items[to...].first { !ids.contains($0.id) }?.id : nil); return nil }
    }

    func load(_ u: URL) { attempt { try PresetLibraries.load(kind, from: u).summary } }
    func askLoad() {
        if let u = PresetPanels.open("Choose \(kind.label.lowercased()) to add to yours. Nothing you have is replaced.", PresetFile.extensions(kind)) { load(u) }
    }

    /// The picked ones, or all of the user's.
    var toSave: [PresetItem] { picked.isEmpty ? items.filter { !$0.builtIn } : chosen }
    func save(to u: URL) {
        attempt {
            try PresetFile.write(PresetLibraries.set([kind: Set(toSave.map(\.id))]), to: u)
            return "\(kind.count(toSave.count)) saved in “\(u.lastPathComponent)”."
        }
    }
    func askSave() {
        let ext = PresetFile.extensions(kind)
        if let u = PresetPanels.save("\(kind.label).\(ext[0])", ext) { save(to: u) }
    }
}

struct PresetManagerView: View {
    @Bindable var model: PresetManagerModel
    let close: () -> Void
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Preset Manager").font(.headline)
            Picker("Preset Type:", selection: $model.kind) { ForEach(PresetKind.allCases) { Text($0.label).tag($0) } }.fixedSize()
            HStack(alignment: .top, spacing: 14) {
                list
                buttons.frame(width: 130)
            }
            .frame(height: 380)
            bottom
            HStack {
                Text(count).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { close() }.keyboardShortcut(model.naming == nil ? .defaultAction : nil)
            }
        }
        .frame(width: 560)
    }

    private var count: String {
        let n = model.items.filter { !$0.builtIn }.count
        return model.picked.isEmpty ? "\(model.kind.count(n)) of yours" : "\(model.picked.count) selected"
    }

    private var list: some View {
        List(selection: $model.picked) {
            ForEach(model.sections) { s in
                if let t = s.title { Section(t) { rows(s) } } else { rows(s) }
            }
        }
        .listStyle(.bordered)
        .overlay { if model.items.isEmpty { Text("There are no \(model.kind.label.lowercased()).").foregroundStyle(.secondary) } }
        .onDeleteCommand { model.delete() }
    }

    private func rows(_ s: PresetManagerModel.Section) -> some View {
        ForEach(s.items) { i in
            HStack(spacing: 10) {
                PresetPictureView(picture: model.pictures[i.id])
                Text(i.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .tag(i.id)
            .moveDisabled(i.builtIn || !model.kind.hasOrder)
        }
        .onMove { from, to in model.move(s, from, to) }
    }

    private var buttons: some View {
        VStack(spacing: 8) {
            wide("Load…") { model.askLoad() }.help("Add a file's presets after yours")
            wide("Save Set…") { model.askSave() }.disabled(model.toSave.isEmpty).help("Save the selected presets, or all of yours, in a file")
            wide("Rename…") { model.rename() }.disabled(!model.canRename)
            wide("Delete") { model.delete() }.disabled(!model.canChange)
            Spacer().frame(height: 6)
            wide("Move Up") { model.move(up: true) }.disabled(!model.canMove(up: true))
            wide("Move Down") { model.move(up: false) }.disabled(!model.canMove(up: false))
            Spacer()
        }
    }

    private func wide(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).frame(maxWidth: .infinity) }
    }

    private var bottom: some View {
        HStack {
            if model.naming != nil {
                Text("Name:")
                TextField("Name", text: Binding(get: { model.naming ?? "" }, set: { if model.naming != nil { model.naming = $0 } }))
                    .textFieldStyle(.roundedBorder).frame(width: 260).focused($typing)
                    .onSubmit { model.finishNaming() }.onAppear { typing = true }
                Button("Rename") { model.finishNaming() }.keyboardShortcut(.defaultAction)
                Button("Cancel") { model.naming = nil }.keyboardShortcut(.cancelAction)
            } else if model.asking {
                Text("Delete \(model.kind.count(model.chosen.count))? This can't be undone.")
                Button("Delete") { model.reallyDelete() }
                Button("Keep") { model.keep() }.keyboardShortcut(.cancelAction)
            }
            if let n = model.note, !model.asking {
                if model.failed { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow) }
                Text(n).foregroundStyle(model.failed ? .primary : .secondary).fixedSize(horizontal: false, vertical: true)
            } else if model.naming == nil, !model.asking {
                Text(model.kind.hasOrder ? "⌘-click or ⇧-click for several. Drag to reorder." : "⌘-click or ⇧-click for several. These are listed by name.").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
    }
}
