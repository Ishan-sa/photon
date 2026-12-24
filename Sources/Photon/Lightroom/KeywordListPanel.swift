import CoreTransferable
import PhotonCore
import SwiftUI

/// Lightroom's Keyword List panel (Library, right): every keyword in the library, nested, with how
/// many photos have it. The tick puts it on the selected photos, the arrow shows its photos, a
/// double-click edits it; photos dropped on it get it, and a keyword dropped on it goes inside.
struct KeywordListPanel: View {
    @Bindable var model: LibraryModel

    var body: some View {
        let k = model.keywords
        PanelSection(title: "Keyword List", accessory: AnyView(buttons)) {
            TextField("Filter Keywords", text: Bindable(k).filter)
                .textFieldStyle(.roundedBorder).controlSize(.small)
            let rows = k.rows, targets = model.libraryTargets, on = k.onPhotos(targets, model)
            if rows.isEmpty {
                Text(!k.filter.isEmpty ? "No keywords with “\(k.filter)”" : k.isCounted ? "No keywords" : "Reading keywords…").font(.caption).foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 0) {
                ForEach(rows) { KeywordRow(model: model, row: $0, has: k.has($0.name, targets, on), selectable: !targets.isEmpty) }
            }
        }
        .task {
            model.collections.keywords = k
            model.collections.count(model)
            while !Task.isCancelled {
                model.collections.keepFresh(model)
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .onChange(of: model.catalog.marksChanged) { model.collections.marksChanged(model) }
    }

    private var buttons: some View {
        let k = model.keywords
        return HStack(spacing: 8) {
            Button { if let s = k.selected { k.confirmDelete(s, model: model) } } label: { Image(systemName: "minus").frame(width: 12, height: 14).contentShape(Rectangle()) }
                .disabled(k.selected == nil).help("Delete the chosen keyword")
            Button { k.dialog = .create(inside: nil) } label: { Image(systemName: "plus").frame(width: 12, height: 14).contentShape(Rectangle()) }
                .help("Create Keyword Tag")
        }
        .buttonStyle(.plain).font(.system(size: 11, weight: .semibold))
    }
}

/// What can be dropped on a keyword: photos from the Grid, or another keyword.
private enum KeywordDrop: Transferable {
    case photo(URL), keyword(String)
    static let prefix = "photon-keyword:"

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (u: URL) in KeywordDrop.photo(u) })
        ProxyRepresentation(importing: { (s: String) in KeywordDrop.keyword(s) })
    }
}

private struct KeywordRow: View {
    let model: LibraryModel
    let row: KeywordTally.Row
    let has: LibraryKeywords.Has
    let selectable: Bool
    @State private var hovering = false
    @State private var dropping = false

    var body: some View {
        let k = model.keywords, folded = k.closed.contains(row.id) && k.filter.isEmpty
        HStack(spacing: 4) {
            Button { k.toggle(row.name, model: model) } label: {
                Image(systemName: has == .all ? "checkmark" : has == .some ? "minus" : "square")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(has == .none ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                    .opacity(has != .none || (hovering && selectable) ? 1 : 0)
                    .frame(width: 14, height: 14).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!selectable)
            .help(has == .all ? "Remove “\(row.name)” from the selected photos" : "Add “\(row.name)” to the selected photos")
            .accessibilityLabel("\(row.name) on the selected photos").accessibilityValue(has == .all ? "on" : has == .some ? "mixed" : "off")
            HStack(spacing: 4) {
                if row.hasChildren {
                    Button { if k.closed.remove(row.id) == nil { k.closed.insert(row.id) } } label: {
                        Image(systemName: folded ? "chevron.right" : "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                            .frame(width: 10, height: 14).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(folded ? "Open \(row.name)" : "Close \(row.name)")
                } else { Color.clear.frame(width: 10, height: 1) }
                Text(row.name).font(.callout).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(k.list[row.name]?.export == false ? .secondary : .primary)
                if k.sets.isShortcut(row.name) { Text("+").font(.callout.bold()).foregroundStyle(.secondary).help("The keyword shortcut: ⇧K") }
                Spacer(minLength: 4)
            }
            .padding(.leading, CGFloat(row.depth) * 12)
            Text("\(row.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Button { k.show(row.name, model: model) } label: {
                Image(systemName: "arrow.right.circle.fill").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 14, height: 14).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(row.count == 0)
            .opacity(row.count > 0 && (hovering || shown) ? 1 : 0)
            .help("Show the photos with “\(row.name)”").accessibilityLabel("Show the photos with \(row.name)")
        }
        .padding(.horizontal, 4).padding(.vertical, 3)
        .background(dropping ? Color.accentColor.opacity(0.35) : shown || k.selected?.lowercased() == row.id ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { k.dialog = .edit(row.name) }
        .simultaneousGesture(TapGesture().onEnded { k.selected = row.name })
        .help(help)
        .contextMenu { KeywordContextMenu(model: model, row: row, has: has, selectable: selectable) }
        .draggable(KeywordDrop.prefix + row.name)
        .dropDestination(for: KeywordDrop.self) { drops, _ in drop(drops) } isTargeted: { dropping = $0 }
    }

    private var shown: Bool { model.collections.shownKeyword?.lowercased() == row.id }

    private var help: String {
        let t = model.keywords.list[row.name]
        return ([t.map { _ in model.keywords.list.path(of: row.name).replacingOccurrences(of: "|", with: " > ") } ?? row.name]
            + (t?.synonyms.isEmpty == false ? ["Synonyms: \(t!.synonyms.joined(separator: ", "))"] : [])
            + (t?.export == false ? ["Not exported"] : [])).joined(separator: "\n")
    }

    private func drop(_ drops: [KeywordDrop]) -> Bool {
        switch drops.first {
        case .keyword(let s)?:
            guard s.hasPrefix(KeywordDrop.prefix) else { return false }
            model.keywords.move(String(s.dropFirst(KeywordDrop.prefix.count)), into: row.name, model: model)
        case .photo(let u)?:
            // the dragged photo, with the rest of the selection when it's selected (Lightroom)
            let visible = model.visibleItems
            guard let d = visible.first(where: { LibrarySort.same($0.id, u) }) else { return false }
            model.keywords.put(row.name, on: model.selection.contains(d.id) ? visible.filter { model.selection.contains($0.id) } : [d], has: true, model: model)
        case nil: return false
        }
        return true
    }
}

private struct KeywordContextMenu: View {
    let model: LibraryModel
    let row: KeywordTally.Row
    let has: LibraryKeywords.Has
    let selectable: Bool

    var body: some View {
        let k = model.keywords
        Button("Create Keyword Tag…") { k.dialog = .create(inside: k.list[row.name]?.parent) }
        Button("Create Keyword Tag Inside “\(row.name)”…") { k.dialog = .create(inside: row.name) }
        Divider()
        Button("Edit Keyword Tag…") { k.dialog = .edit(row.name) }
        if k.list[row.name]?.parent != nil { Button("Move to Top of List") { k.move(row.name, into: nil, model: model) } }
        Button("Delete…") { k.confirmDelete(row.name, model: model) }
        Divider()
        Button("Add this Keyword to Selected Photos") { k.put(row.name, on: model.libraryTargets, has: true, model: model) }.disabled(!selectable || has == .all)
        Button("Remove this Keyword from Selected Photos") { k.put(row.name, on: model.libraryTargets, has: false, model: model) }.disabled(!selectable || has == .none)
        Button((k.sets.isShortcut(row.name) ? "✓ " : "") + "Use This as Keyword Shortcut") {
            k.sets.change(model) { $0.setShortcut(k.sets.isShortcut(row.name) ? [] : [row.name]) }
        }
        Divider()
        Button("Show Photos with this Keyword") { k.show(row.name, model: model) }.disabled(row.count == 0)
    }
}

/// Photo ▸ Keyword List (Lightroom has these in its Metadata menu).
struct KeywordListMenu: View {
    let model: LibraryModel

    var body: some View {
        Button("Create Keyword Tag…") { model.keywords.dialog = .create(inside: nil) }
        Button("Purge Unused Keywords") { model.keywords.purge(model: model) }
        Divider()
        Button("Import Keywords…") { model.keywords.importFile(model: model) }
        Button("Export Keywords…") { model.keywords.exportFile(model: model) }
    }
}

/// Lightroom's Create Keyword Tag and Edit Keyword Tag dialogs.
struct KeywordTagSheet: View {
    let model: LibraryModel
    let dialog: KeywordDialog
    @State private var tag: KeywordTag
    @State private var synonyms: String
    @State private var onPhotos = false
    @FocusState private var focused: Bool

    init(model: LibraryModel, dialog: KeywordDialog) {
        self.model = model; self.dialog = dialog
        let t: KeywordTag = switch dialog {
        case .create(let p): KeywordTag("", parent: p)
        case .edit(let n): model.keywords.list[n] ?? KeywordTag(n)
        }
        _tag = State(initialValue: t)
        _synonyms = State(initialValue: t.synonyms.joined(separator: ", "))
    }

    private var editing: String? { if case .edit(let n) = dialog { n } else { nil } }

    /// Where it can go: any keyword but itself and those inside it.
    private var places: [KeywordTally.Row] {
        let k = model.keywords, no = Set((editing.map { [$0] + k.list.descendants(of: $0) } ?? []).map { $0.lowercased() })
        return k.tally.rows(k.list).filter { !no.contains($0.id) }
    }

    var body: some View {
        let n = editing.map { model.keywords.tally.count($0) } ?? 0
        VStack(alignment: .leading, spacing: 12) {
            Text(editing == nil ? "Create Keyword Tag" : "Edit Keyword Tag").font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow { Text("Keyword Name:").gridColumnAlignment(.trailing); TextField("", text: $tag.name).focused($focused) }
                GridRow { Text("Synonyms:"); TextField("Separate with commas", text: $synonyms) }
                GridRow {
                    Text("Inside:")
                    Picker("", selection: $tag.parent) {
                        Text("None (top of the list)").tag(String?.none)
                        Divider()
                        ForEach(places) { Text(String(repeating: "    ", count: $0.depth) + $0.name).tag(Optional($0.name)) }
                    }
                    .labelsHidden()
                }
            }
            GroupBox("Keyword Tag Options") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Include on Export", isOn: $tag.export)
                    Toggle("Export Containing Keywords", isOn: $tag.exportContaining).disabled(!tag.export)
                    Toggle("Export Synonyms", isOn: $tag.exportSynonyms).disabled(!tag.export)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if editing == nil {
                let c = model.libraryTargets.count
                Toggle(c == 1 ? "Add to selected photo" : "Add to \(c) selected photos", isOn: $onPhotos).disabled(c == 0)
            } else if n > 0 {
                Text("A new name changes the \(n == 1 ? "photo that has" : "\(n) photos that have") it.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.keywords.dialog = nil }.keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Create" : "Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(tag.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18).frame(width: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { focused = true }
    }

    private func save() {
        var t = tag
        t.name = t.name.trimmingCharacters(in: .whitespacesAndNewlines)
        t.synonyms = LibraryMetadata.parseKeywords(synonyms)
        let k = model.keywords
        if editing.map({ k.edit($0, to: t, model: model) }) ?? k.create(t, onPhotos: onPhotos && !model.libraryTargets.isEmpty, model: model) { k.dialog = nil }
    }
}
