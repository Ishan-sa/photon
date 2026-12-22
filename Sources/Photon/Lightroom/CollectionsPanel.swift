import AppKit
import PhotonCore
import SwiftUI

extension LibraryModel {
    /// Create Collection's "Make new virtual copies": a new copy of each photo, with its settings.
    func makeVirtualCopies(of targets: [PhotoItem]) -> [PhotoItem] {
        if isChanging { endChange() }
        LibraryCatalog.finishWrites()
        var made: [PhotoItem] = []
        for item in targets {
            let taken = Set(VirtualCopy.indices(of: item.master)).union(items.filter { $0.master == item.master }.compactMap(\.copyIndex))
            let copy = item.virtualCopy((taken.max() ?? 0) + 1)
            let s = settings(for: item.id)
            do { try Sidecar.save(s, snapshots: [], for: copy.id) } catch { alert = error.localizedDescription; continue }
            insertVirtualCopy(copy, settings: s)
            made.append(copy)
        }
        return made
    }
}

/// Lightroom's Collections panel (Library, left): sets, collections and smart collections with their
/// counts, a filter field, the + menu (Create Collection… ⌘N, Create Smart Collection…, Create
/// Collection Set…, Sort by Name / Kind, Import Smart Collection Settings…), the target
/// collection's "+", photos dropped on a collection, and each row's right-click menu.
struct CollectionsPanel: View {
    @Bindable var model: LibraryModel

    var body: some View {
        let c = model.collections
        PanelSection(title: "Collections", accessory: AnyView(plusMenu(parent: nil))) {
            TextField("Filter Collections", text: Bindable(c).filter)
                .textFieldStyle(.roundedBorder).controlSize(.small)
            let rows = c.rows
            if rows.isEmpty {
                Text(c.filter.isEmpty ? "No collections" : "No collections named “\(c.filter)”").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.collection.id) { row in
                CollectionRow(model: model, collection: row.collection, depth: row.depth)
            }
        }
        .task {
            // the counts follow edits and other programs' changes too: the library's photos are
            // looked at again now and then (in the background; unchanged files come from the cache)
            while !Task.isCancelled {
                c.refresh(model)
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .onChange(of: model.catalog.marksChanged) { c.scheduleCount(model) }
    }

    func plusMenu(parent: UUID?) -> some View {
        Menu {
            CollectionCreateItems(model: model, parent: parent)
            Divider()
            Button { model.collections.setSortByKind(false, model: model) } label: { check("Sort by Name", !model.collections.lib.sortByKind) }
            Button { model.collections.setSortByKind(true, model: model) } label: { check("Sort by Kind", model.collections.lib.sortByKind) }
            Divider()
            Button("Import Smart Collection Settings…") { model.collections.importSettings(into: parent, model: model) }
        } label: {
            Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Create Collection (⌘N), Smart Collection or Collection Set")
    }

    private func check(_ title: String, _ on: Bool) -> some View {
        on ? AnyView(Label(title, systemImage: "checkmark")) : AnyView(Text(title))
    }
}

/// Create Collection… / Create Smart Collection… / Create Collection Set… (inside `parent`).
struct CollectionCreateItems: View {
    let model: LibraryModel
    let parent: UUID?

    var body: some View {
        Button("Create Collection…") { model.collections.dialog = .collection(parent: parent) }
        Button("Create Smart Collection…") { model.collections.dialog = .smart(parent: parent) }
        Button("Create Collection Set…") { model.collections.dialog = .set(parent: parent) }
    }
}

/// One row: disclosure for a set, the kind's icon, the name ("+" on the target), the count.
private struct CollectionRow: View {
    let model: LibraryModel
    let collection: PhotoCollection
    let depth: Int
    @State private var dropping = false

    var body: some View {
        let c = model.collections
        let on = c.active == collection.id
        let isSet = collection.kind == .set
        HStack(spacing: 4) {
            if isSet {
                Image(systemName: c.collapsedSets.contains(collection.id) && c.filter.isEmpty ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary).frame(width: 10)
            } else {
                Color.clear.frame(width: 10, height: 1)
            }
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
            Text(collection.name + (c.lib.target == collection.id ? " +" : "")).font(.callout).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if let n = c.missing[collection.id]?.count {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 9)).foregroundStyle(.orange)
                    .help("\(n) photo\(n == 1 ? " isn't" : "s aren't") where \(n == 1 ? "it was" : "they were"): moved, deleted, or on a drive that isn't connected. Right-click to locate.")
                    .accessibilityLabel("\(n) missing")
            }
            if let n = c.count(collection) {
                Text("\(n)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            } else if collection.kind == .smart {
                Text("…").font(.callout).foregroundStyle(.tertiary)
            }
        }
        .padding(.leading, CGFloat(depth) * 12)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(dropping ? Color.accentColor.opacity(0.35) : on ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onTapGesture { c.show(collection.id, model: model) }
        .help(help)
        .contextMenu { CollectionContextMenu(model: model, collection: collection) }
        .dropDestination(for: URL.self) { urls, _ in
            guard collection.kind == .collection, let first = urls.first else { return false }
            // the dragged photo, with the rest of the selection when it's selected (Lightroom)
            let shown = model.visibleItems
            let dragged = shown.first { LibrarySort.same($0.id, first) }
            let photos: [URL] = dragged.map { d in model.selection.contains(d.id) ? shown.filter { model.selection.contains($0.id) }.map(\.id) : [d.id] } ?? urls
            c.add(photos, to: collection.id, model: model)
            return true
        } isTargeted: { dropping = $0 && collection.kind == .collection }
    }

    private var icon: String {
        switch collection.kind {
        case .collection: "rectangle.stack"
        case .smart: "gearshape"
        case .set: "shippingbox"
        }
    }

    private var help: String {
        switch collection.kind {
        case .collection: "Click to show its photos. Drop photos here to add them; right-click to make it the target collection (B)."
        case .smart: (collection.rules?.match.label).map { "Match \($0): " } .map { $0 + (collection.rules?.summary ?? "") } ?? ""
        case .set: "Collection set: click to open or close"
        }
    }
}

/// The right-click menu of a collection, smart collection or set (Lightroom's).
struct CollectionContextMenu: View {
    let model: LibraryModel
    let collection: PhotoCollection

    var body: some View {
        let c = model.collections
        if collection.kind == .collection {
            Button { c.toggleTarget(collection.id, model: model) } label: {
                c.lib.target == collection.id ? AnyView(Label("Set as Target Collection", systemImage: "checkmark")) : AnyView(Text("Set as Target Collection"))
            }
            Divider()
        }
        CollectionCreateItems(model: model, parent: collection.kind == .set ? collection.id : collection.parent)
        Divider()
        Button("Rename") { c.dialog = .rename(collection.id) }
        if collection.kind != .set { Button("Duplicate Collection") { c.duplicate(collection.id, model: model) } }
        Button("Delete") { c.confirmDelete(collection.id, model: model) }
        if let n = c.missing[collection.id]?.count {
            Divider()
            Button("Locate \(n) Missing Photo\(n == 1 ? "" : "s")…") { c.locateMissing(in: collection.id, model: model) }
            Button("Remove Missing Photos from Collection") { c.removeMissing(from: collection.id, model: model) }
        }
        if collection.kind == .smart {
            Divider()
            Button("Edit Smart Collection…") { c.dialog = .editSmart(collection.id) }
            Button("Export Smart Collection Settings…") { c.exportSettings(collection.id) }
        }
        Button("Import Smart Collection Settings…") { c.importSettings(into: collection.kind == .set ? collection.id : collection.parent, model: model) }
        if collection.kind != .set {
            Divider()
            Button("Show Photos in Collection") { c.show(collection.id, model: model) }
        }
    }
}

// MARK: - Dialogs

struct CollectionDialogView: View {
    let model: LibraryModel
    let dialog: CollectionDialog

    var body: some View {
        Group {
            switch dialog {
            case .collection(let p): CreateCollectionSheet(model: model, parent: p)
            case .set(let p): CreateSetSheet(model: model, parent: p)
            case .smart(let p): SmartCollectionSheet(model: model, editing: nil, parent: p)
            case .editSmart(let id): SmartCollectionSheet(model: model, editing: id, parent: nil)
            case .rename(let id): RenameCollectionSheet(model: model, id: id)
            case .saveQuick: SaveQuickCollectionSheet(model: model)
            }
        }
        // an opaque background (also so a harness snapshot of the sheet shows its text)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// "Location: ☐ Inside a Collection Set [set ▾]".
private struct LocationBox: View {
    let model: LibraryModel
    @Binding var inside: Bool
    @Binding var parent: UUID?

    var body: some View {
        GroupBox("Location") {
            HStack {
                Toggle("Inside a Collection Set", isOn: $inside)
                Picker("", selection: $parent) {
                    ForEach(model.collections.sets) { s in Text(model.collections.path(s.id)).tag(Optional(s.id)) }
                }
                .labelsHidden().disabled(!inside || model.collections.sets.isEmpty).frame(maxWidth: 220)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct DialogButtons: View {
    let model: LibraryModel
    let title: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button("Cancel") { model.collections.dialog = nil }.keyboardShortcut(.cancelAction)
            Button(title) { action() }.keyboardShortcut(.defaultAction).disabled(!enabled)
        }
    }
}

/// Lightroom's Create Collection dialog.
struct CreateCollectionSheet: View {
    let model: LibraryModel
    @State private var name = "Collection"
    @State private var inside: Bool
    @State private var parent: UUID?
    @State private var includeSelected: Bool
    @State private var virtualCopies = false
    @State private var makeTarget = false

    init(model: LibraryModel, parent: UUID?) {
        self.model = model
        _inside = State(initialValue: parent != nil)
        _parent = State(initialValue: parent ?? model.collections.sets.first?.id)
        _includeSelected = State(initialValue: !model.libraryTargets.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Collection").font(.headline)
            LabeledContent("Name:") { TextField("", text: $name).frame(width: 260) }
            LocationBox(model: model, inside: $inside, parent: $parent)
            GroupBox("Options") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Include selected photos", isOn: $includeSelected).disabled(model.libraryTargets.isEmpty)
                    Toggle("Make new virtual copies", isOn: $virtualCopies).disabled(!includeSelected).padding(.leading, 18)
                    Toggle("Set as target collection", isOn: $makeTarget)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            DialogButtons(model: model, title: "Create", enabled: !name.trimmingCharacters(in: .whitespaces).isEmpty) {
                if model.collections.createCollection(name, in: inside ? parent : nil, includeSelected: includeSelected && !model.libraryTargets.isEmpty,
                                                      virtualCopies: virtualCopies, makeTarget: makeTarget, model: model) != nil {
                    model.collections.dialog = nil
                }
            }
        }
        .padding(18).frame(width: 420)
    }
}

/// Lightroom's Create Collection Set dialog.
struct CreateSetSheet: View {
    let model: LibraryModel
    @State private var name = "Collection Set"
    @State private var inside: Bool
    @State private var parent: UUID?

    init(model: LibraryModel, parent: UUID?) {
        self.model = model
        _inside = State(initialValue: parent != nil)
        _parent = State(initialValue: parent ?? model.collections.sets.first?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Collection Set").font(.headline)
            LabeledContent("Name:") { TextField("", text: $name).frame(width: 260) }
            LocationBox(model: model, inside: $inside, parent: $parent)
            DialogButtons(model: model, title: "Create", enabled: !name.trimmingCharacters(in: .whitespaces).isEmpty) {
                if model.collections.createSet(name, in: inside ? parent : nil, model: model) != nil { model.collections.dialog = nil }
            }
        }
        .padding(18).frame(width: 420)
    }
}

struct RenameCollectionSheet: View {
    let model: LibraryModel
    let id: UUID
    @State private var name: String

    init(model: LibraryModel, id: UUID) {
        self.model = model; self.id = id
        _name = State(initialValue: model.collections.lib[id]?.name ?? "")
    }

    var body: some View {
        let kind = model.collections.lib[id]?.kind.label ?? "Collection"
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename \(kind)").font(.headline)
            LabeledContent("\(kind) Name:") { TextField("", text: $name).frame(width: 240) }
            DialogButtons(model: model, title: "Rename", enabled: !name.trimmingCharacters(in: .whitespaces).isEmpty) {
                model.collections.rename(id, to: name, model: model)
                if model.collections.lib[id]?.name == name.trimmingCharacters(in: .whitespacesAndNewlines) { model.collections.dialog = nil }
            }
        }
        .padding(18).frame(width: 400)
    }
}

/// File ▸ Save Quick Collection… (⌥⌘B).
struct SaveQuickCollectionSheet: View {
    let model: LibraryModel
    @State private var name = "Quick Collection"
    @State private var clear = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Quick Collection").font(.headline)
            LabeledContent("Collection Name:") { TextField("", text: $name).frame(width: 220) }
            Toggle("Clear Quick Collection After Saving", isOn: $clear)
            DialogButtons(model: model, title: "Save", enabled: !name.trimmingCharacters(in: .whitespaces).isEmpty) {
                model.collections.saveQuickCollection(name: name, clear: clear, model: model)
                model.collections.dialog = nil
            }
        }
        .padding(18).frame(width: 400)
    }
}

/// Library ▸ New Collection… / New Smart Collection… / New Collection Set… (Lightroom's Library menu).
struct LibraryCollectionMenu: View {
    let model: LibraryModel

    var body: some View {
        Button("New Collection…  (⌘N)") { model.collections.dialog = .collection(parent: nil) }
        Button("New Smart Collection…") { model.collections.dialog = .smart(parent: nil) }
        Button("New Collection Set…") { model.collections.dialog = .set(parent: nil) }
    }
}

/// Save Quick Collection… (⌥⌘B), Clear Quick Collection (⇧⌘B), Set Quick Collection as Target (⌥⇧⌘B).
struct QuickCollectionMenuItems: View {
    let model: LibraryModel

    var body: some View {
        Button("Save Quick Collection…  (⌥⌘B)") { model.collections.dialog = .saveQuick }
        Button("Clear Quick Collection  (⇧⌘B)") { model.collections.clearQuickCollection(model: model) }
        Button("Set Quick Collection as Target  (⌥⇧⌘B)") { model.collections.toggleTarget(nil, model: model) }
            .disabled(model.collections.target == nil)
    }
}

enum CollectionsMenus {
    /// The photo's right-click Go to Collection: the collections it's in.
    @MainActor static func goTo(_ m: LibraryModel, _ item: PhotoItem) -> LRMenuItem {
        let list = m.collections.collections(containing: item)
        return .menu("Go to Collection", enabled: !list.isEmpty, list.map { c in
            .action(m.collections.path(c.id)) { m.collections.show(c.id, model: m) }
        })
    }
}
