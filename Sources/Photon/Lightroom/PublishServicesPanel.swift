import AppKit
import PhotonCore
import SwiftUI

/// Lightroom's Publish Services panel (Library, left, under Collections): each service with its
/// published folders, how many photos they have and how many of them are to be published.
struct PublishServicesPanel: View {
    let model: LibraryModel

    var body: some View {
        let p = model.publish
        PanelSection(title: "Publish Services", accessory: AnyView(plus)) {
            if p.lib.services.isEmpty {
                Button { p.dialog = .service(nil) } label: {
                    Label("Set Up Hard Drive…", systemImage: "externaldrive").font(.callout).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Keep a folder on disk the same as folders of photos here: Publish exports only what's new or changed")
            }
            ForEach(p.lib.services) { s in
                ServiceRow(model: model, service: s)
                if !p.collapsed.contains(s.id) {
                    let sets = Set(s.folders.collections.filter { $0.kind == .set }.map(\.id))
                    ForEach(s.folders.rows(expanded: sets.subtracting(p.collapsed)), id: \.collection.id) { row in
                        PublishedFolderRow(model: model, service: s.id, folder: row.collection, depth: row.depth + 1)
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                p.refresh(model)
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private var plus: some View {
        Menu {
            Button("Set Up Hard Drive…") { model.publish.dialog = .service(nil) }
            if let s = model.publish.lib.services.first, model.publish.lib.services.count == 1 {
                Divider()
                PublishCreateItems(model: model, service: s.id, parent: nil)
            }
        } label: { Image(systemName: "plus").font(.system(size: 11, weight: .semibold)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Set up a publish service")
    }
}

private struct PublishCreateItems: View {
    let model: LibraryModel
    let service: UUID
    let parent: UUID?
    var body: some View {
        Button("Create Published Folder…") { model.publish.dialog = .folder(service: service, parent: parent) }
        Button("Create Published Smart Folder…") { model.publish.dialog = .smart(service: service, parent: parent) }
        Button("Create Published Folder Set…") { model.publish.dialog = .set(service: service, parent: parent) }
    }
}

/// "to publish" beside a row.
private struct ToDoBadge: View {
    let n: Int
    let busy: Bool
    var body: some View {
        if busy { ProgressView().controlSize(.mini) } else if n > 0 {
            Label("\(n)", systemImage: "arrow.up.circle.fill").labelStyle(.titleAndIcon).font(.system(size: 10).monospacedDigit()).foregroundStyle(.orange)
                .help("\(n) to publish").accessibilityLabel("\(n) to publish")
        }
    }
}

private struct ServiceRow: View {
    let model: LibraryModel
    let service: PublishService

    var body: some View {
        let p = model.publish, ids = p.folders(under: service.id)
        HStack(spacing: 4) {
            Image(systemName: p.collapsed.contains(service.id) ? "chevron.right" : "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary).frame(width: 10)
            Image(systemName: "externaldrive").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
            Text(service.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            ToDoBadge(n: ids.reduce(0) { $0 + (p.status[$1]?.toDo ?? 0) }, busy: false)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture { p.collapsed.formSymmetricDifference([service.id]) }
        .help("Publishes to \((service.path as NSString).abbreviatingWithTildeInPath)")
        .contextMenu {
            Button("Edit Settings…") { p.dialog = .service(service.id) }
            Button("Publish Now") { p.publish(service.id, model: model) }.disabled(!p.running.isEmpty || ids.isEmpty)
            Divider()
            PublishCreateItems(model: model, service: service.id, parent: nil)
            Divider()
            Button("Show in Finder") { p.showInFinder(service.id) }
            Button("Delete Publish Service…") { p.confirmDelete(service: service.id, model: model) }
        }
    }
}

private struct PublishedFolderRow: View {
    let model: LibraryModel
    let service: UUID
    let folder: PhotoCollection
    let depth: Int
    @State private var dropping = false

    var body: some View {
        let p = model.publish, set = folder.kind == .set, t = p.status[folder.id]
        HStack(spacing: 4) {
            if set {
                Image(systemName: p.collapsed.contains(folder.id) ? "chevron.right" : "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary).frame(width: 10)
            } else { Color.clear.frame(width: 10, height: 1) }
            Image(systemName: set ? "shippingbox" : folder.kind == .smart ? "folder.badge.gearshape" : "folder").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
            Text(folder.name).font(.callout).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            ToDoBadge(n: t?.toDo ?? 0, busy: p.running.contains(folder.id))
            if !set { Text(t.map { "\($0.photos.count)" } ?? "…").font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .padding(.leading, CGFloat(depth) * 12)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(dropping ? Color.accentColor.opacity(0.35) : model.collections.shownPublished == folder.id ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onTapGesture { p.click(folder.id, model: model) }
        .help(set ? "Published folder set: click to open or close" : folder.kind == .smart ? "Click to show its photos. They follow its rules." : "Click to show its photos. Drop photos here to add them.")
        .contextMenu {
            if folder.kind == .smart { Button("Edit Published Smart Folder…") { p.dialog = .editSmart(folder.id) } }
            Button("Rename…") { p.dialog = .rename(folder.id) }
            Button("Delete…") { p.confirmDelete(folder: folder.id, model: model) }
            Divider()
            Button("Publish Now") { p.publish(folder.id, model: model) }.disabled(!p.running.isEmpty)
            Button("Republish All Photos") { p.publish(folder.id, again: true, model: model) }.disabled(!p.running.isEmpty)
            if folder.kind == .collection, let n = t?.missing.count, n > 0 {
                Divider()
                Button("Locate \(n) Missing Photo\(n == 1 ? "" : "s")…") { p.locateMissing(in: folder.id, model: model) }
                Button("Remove Missing Photos from Published Folder") { p.removeMissing(from: folder.id, model: model) }
            }
            Divider()
            PublishCreateItems(model: model, service: service, parent: set ? folder.id : folder.parent)
            Divider()
            Button("Show in Finder") { p.showInFinder(folder.id) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard folder.kind == .collection, let first = urls.first else { return false }
            let all = model.visibleItems, dragged = all.first { LibrarySort.same($0.id, first) }
            p.add(dragged.map { d in model.selection.contains(d.id) ? all.filter { model.selection.contains($0.id) }.map(\.id) : [d.id] } ?? urls, to: folder.id, model: model)
            return true
        } isTargeted: { dropping = $0 && folder.kind == .collection }
    }
}

/// Over the Grid while a published folder is shown: how many photos are new, modified and published
/// (a click shows only those), how many files Publish takes away, and Publish.
struct PublishBar: View {
    let model: LibraryModel

    var body: some View {
        let p = model.publish
        if let c = p.shown(model) {
            let t = p.status[c.id], busy = p.running.contains(c.id)
            HStack(spacing: 8) {
                ForEach(PublishState.allCases, id: \.self) { s in
                    let n = (s == .new ? t?.new : s == .modified ? t?.modified : t?.published)?.count ?? 0
                    if n > 0 || p.only == s {
                        Button { p.show(only: s, model: model) } label: {
                            Text("\(s.rawValue): \(n)").font(.system(size: 11).monospacedDigit())
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(p.only == s ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.07), in: Capsule())
                        }
                        .buttonStyle(.plain).help(p.only == s ? "Show every photo" : "Show only these")
                    }
                }
                if let t, !t.removed.isEmpty {
                    Text("Deleted Photos to Remove: \(t.removed.count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(.orange)
                        .help("Publish moves these files to the Trash:\n" + t.removed.prefix(20).map(\.name).joined(separator: "\n"))
                }
                if let t, !t.missing.isEmpty {
                    Label("\(t.missing.count) missing", systemImage: "exclamationmark.circle.fill").font(.system(size: 11)).foregroundStyle(.orange)
                        .help("These photos can't be found now. What's published of them stays as it is.")
                }
                Spacer(minLength: 6)
                Button(busy ? "Publishing…" : "Publish") { p.publish(c.id, model: model) }
                    .controlSize(.small).disabled(!p.running.isEmpty || (t?.toDo ?? 0) == 0)
            }
            .lineLimit(1)
            .padding(.horizontal, 10).frame(height: 28)
            .background(Color(white: 0.12))
        }
    }
}

// MARK: - Dialogs

struct PublishDialogView: View {
    let model: LibraryModel
    let dialog: PublishDialog

    var body: some View {
        let p = model.publish
        Group {
            switch dialog {
            case .service(let id): PublishServiceSheet(model: model, editing: id)
            case .folder(let s, let parent):
                PublishNameSheet(model: model, title: "Create Published Folder", name: "Photos", button: "Create", offersSelection: true) { name, selected in
                    p.create(name, kind: .collection, in: s, parent: parent, photos: selected ? model.libraryTargets.map(\.id) : [], model: model) != nil
                }
            case .set(let s, let parent):
                PublishNameSheet(model: model, title: "Create Published Folder Set", name: "Folder Set", button: "Create") { name, _ in p.create(name, kind: .set, in: s, parent: parent, model: model) != nil }
            case .rename(let id):
                PublishNameSheet(model: model, title: "Rename Published Folder", name: p.folder(id)?.name ?? "", button: "Rename",
                                 note: "Its folder on disk gets the new name with the next Publish.") { name, _ in p.edit(id, name: name, model: model) }
            case .smart(let s, let parent):
                SmartCollectionSheet(model: model, editing: nil, parent: nil, elsewhere: .init(title: "Create Published Smart Folder", name: "Smart Folder", rules: nil, button: "Create") { name, rules in
                    if p.create(name, kind: .smart, in: s, parent: parent, rules: rules, model: model) != nil { p.dialog = nil }
                } cancel: { p.dialog = nil })
            case .editSmart(let id):
                SmartCollectionSheet(model: model, editing: nil, parent: nil, elsewhere: .init(title: "Edit Published Smart Folder", name: p.folder(id)?.name ?? "", rules: p.folder(id)?.rules, button: "Save") { name, rules in
                    if p.edit(id, name: name, rules: rules, model: model) { p.dialog = nil }
                } cancel: { p.dialog = nil })
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct PublishNameSheet: View {
    let model: LibraryModel
    let title: String
    @State var name: String
    let button: String
    var offersSelection = false
    var note: String?
    let done: (String, Bool) -> Bool
    @State private var selected = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            LabeledContent("Name:") { TextField("", text: $name).frame(width: 260) }
            if offersSelection { Toggle("Include selected photos", isOn: $selected).disabled(model.libraryTargets.isEmpty) }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { model.publish.dialog = nil }.keyboardShortcut(.cancelAction)
                Button(button) { if done(name, selected) { model.publish.dialog = nil } }.keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18).frame(width: 400)
    }
}

/// Lightroom's Publishing Manager for one Hard Drive service: its name, where it publishes to, and
/// Export's settings.
private struct PublishServiceSheet: View {
    let model: LibraryModel
    let editing: UUID?
    @State private var name: String
    @State private var session: ExportSession

    init(model: LibraryModel, editing: UUID?) {
        self.model = model; self.editing = editing
        let s = editing.flatMap { model.publish.lib[$0] }, e = ExportSession()
        e.options = s?.options ?? ExportOptions()
        e.destination = ExportDestination(.folder, path: s?.root.path ?? "", subfolder: "")
        _name = State(initialValue: s?.name ?? "Hard Drive")
        _session = State(initialValue: e)
    }

    var body: some View {
        let scope = model.libraryTargets.isEmpty ? model.items : model.libraryTargets
        VStack(alignment: .leading, spacing: 12) {
            Text(editing == nil ? "Set Up Hard Drive" : "Publishing Manager").font(.title2.bold())
            HStack {
                LabeledContent("Name:") { TextField("", text: $name).frame(width: 260) }
                Spacer()
                Menu("Use Preset") {
                    ForEach(ExportPreset.groups, id: \.name) { g in Section(g.name) { ForEach(g.presets) { q in Button(q.name) { session.options = q.options } } } }
                    if !session.presets.isEmpty { Section("User Presets") { ForEach(session.presets) { q in Button(q.name) { session.options = q.options } } } }
                }
                .fixedSize()
            }
            ExportForm(session: session, model: model, onlySelected: .constant(false), scope: scope, publishing: true) { session.editingTemplate = true }
                .frame(height: 480)
            if let p = session.problem { Text(p).foregroundStyle(.red).font(.caption) }
            HStack {
                if editing != nil { Text("Photos published with other settings are published again next time.").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { model.publish.dialog = nil }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if model.publish.save(editing, name: name, path: session.destination.path, options: session.options, model: model) { model.publish.dialog = nil }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || session.destination.path.isEmpty || session.options.naming?.problem != nil)
            }
        }
        .padding(20).frame(width: 620)
        .sheet(isPresented: Bindable(session).editingTemplate) {
            FileNameTemplateSheet(template: session.options.naming ?? FileNameTemplate(), example: { t in
                var o = session.options
                o.naming = t
                return scope.first.map { t.render(ExportNaming.facts($0, options: o, total: scope.count)) } ?? ""
            }) { session.options.naming = $0 }
        }
    }
}
