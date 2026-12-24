import AppKit
import Observation
import PhotonCore

/// A change to the Keyword List and to the photos that had those keywords, for ⌘Z.
struct KeywordStep {
    var name: String
    /// A keyword's old and new name.
    var renamed: (old: String, new: String)?
    var before: KeywordList, after: KeywordList
    /// The keyword shortcut and Recent Keywords, when keywords were deleted.
    var sets: (before: KeywordSets, after: KeywordSets)?
    /// The photos open when it was made, and the rest of the library's.
    var open: [(item: PhotoItem, before: LibraryMetadata, after: LibraryMetadata)] = []
    var others: [KeywordPhotos.Change] = []
}

/// The keyword dialog that's open.
enum KeywordDialog: Identifiable {
    case create(inside: String?), edit(String)
    var id: String { switch self { case .create(let p): "create \(p ?? "")"; case .edit(let n): "edit \(n)" } }
}

/// Lightroom's Keyword List panel on the app side: the list (`keywords.json`), how many photos have
/// each keyword (counted with the smart collections, over every folder the library knows), and
/// changes to it, which reach every photo with the keyword and are one step to undo.
@MainActor @Observable
final class LibraryKeywords {
    private(set) var list = KeywordStore().load() { didSet { catalog?.keywordChains = KeywordChains(list) } }
    private(set) var tally = KeywordTally()
    /// True once the library's photos have been counted.
    private(set) var isCounted = false
    var filter = ""
    /// Keywords folded shut, lowercased.
    var closed: Set<String> = []
    /// The keyword the panel's − takes out.
    var selected: String?
    var dialog: KeywordDialog?
    /// The keyword sets and the keyword shortcut.
    let sets = LibraryKeywordSets()
    /// Photos being changed in the background (the harness waits for it).
    private(set) var working = 0
    @ObservationIgnored private let store = KeywordStore()
    /// The Library Filter and smart collections go by how the keywords nest.
    @ObservationIgnored weak var catalog: LibraryCatalog? { didSet { catalog?.keywordChains = KeywordChains(list) } }

    /// Worked out again only when something in it changed: the panel is drawn at every selection.
    var rows: [KeywordTally.Row] {
        let now = (list, tally, closed, filter)
        if let m = memo, m.list == now.0, m.tally == now.1, m.closed == now.2, m.filter == now.3 { return m.rows }
        let r = tally.rows(list, closed: closed, filter: filter)
        memo = (now.0, now.1, now.2, now.3, r)
        return r
    }
    @ObservationIgnored private var memo: (list: KeywordList, tally: KeywordTally, closed: Set<String>, filter: String, rows: [KeywordTally.Row])?

    func counted(_ t: KeywordTally) {
        if t != tally { tally = t }
        if !isCounted { isCounted = true }
        reload()
    }

    /// Reads the list again (photon-cli may have changed it).
    func reload() { let l = store.load(); if l != list { list = l }; sets.reload() }

    /// Changes the list and saves it; nil, and the reason shown, when it can't be.
    private func change<T>(_ model: LibraryModel, _ body: (inout KeywordList) throws -> T) -> T? {
        do { return try changing(model, body) } catch { model.alert = error.localizedDescription; return nil }
    }

    /// The same, for a dialog that shows the reason itself.
    func changing<T>(_ model: LibraryModel, _ body: (inout KeywordList) throws -> T) throws -> T {
        var now = list
        let r = try store.update { l -> T in let r = try body(&l); now = l; return r }
        if now != list {
            let order = model.visibleItems.map(\.id), nesting = model.catalog.keywordChains
            list = now
            // a keyword put inside another can take photos out of what's shown
            if nesting != model.catalog.keywordChains, model.catalog.isFiltering || model.catalog.collectionFilter != nil { model.keepCurrentVisible(order: order) }
        }
        model.collections.count(model)
        return r
    }

    /// Keywords typed into the panel or ⌘K, "Places > Dubai" nesting them; returns the photo's.
    func take(_ text: String, model: LibraryModel) -> [String] { change(model) { $0.take(text) } ?? [] }

    // MARK: Changes that can be undone

    /// Create Keyword Tag; `onPhotos` puts it on the selected photos.
    @discardableResult
    func create(_ tag: KeywordTag, onPhotos: Bool, model: LibraryModel) -> Bool {
        let before = list
        if list[tag.name] == nil, tally.used.contains(where: { $0.caseInsensitiveCompare(tag.name) == .orderedSame }) {
            model.alert = KeywordError.taken(tag.name).localizedDescription; return false
        }
        guard change(model, { try $0.create(tag) }) != nil else { return false }
        let marks = onPhotos ? toggled(tag.name, on: true, model) : []
        if !marks.isEmpty { sets.used([tag.name], model: model) }
        finish(KeywordStep(name: "Create Keyword", before: before, after: list, open: marks), model)
        if let p = tag.parent { closed.remove(p.lowercased()) }
        selected = tag.name
        return true
    }

    /// Edit Keyword Tag: a new name reaches every photo that has it.
    @discardableResult
    func edit(_ name: String, to tag: KeywordTag, model: LibraryModel) -> Bool {
        let before = list, new = tag.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if new.lowercased() != name.lowercased(), tally.used.contains(where: { $0.lowercased() == new.lowercased() }) {
            model.alert = KeywordError.taken(new).localizedDescription; return false
        }
        guard change(model, { try $0.edit(name, to: tag) }) != nil else { return false }
        if selected?.lowercased() == name.lowercased() { selected = new }
        if new != name { sets.change(model) { $0.renamed(name, to: new) } }
        let step = KeywordStep(name: new == name ? "Edit Keyword" : "Rename Keyword", renamed: new == name ? nil : (name, new), before: before, after: list)
        if new == name { finish(step, model) } else { model.collections.renamed(keyword: name, to: new, model: model); onEveryPhoto(KeywordPhotos.renaming(name, to: new), step, model) }
        return true
    }

    func move(_ name: String, into parent: String?, model: LibraryModel) {
        let before = list
        guard name.lowercased() != parent?.lowercased(), change(model, { try $0.move(name, into: parent) }) != nil else { return }
        if let parent { closed.remove(parent.lowercased()) }
        if list != before { finish(KeywordStep(name: "Move Keyword", before: before, after: list), model) }
    }

    /// Takes the keyword, and those inside it, off every photo and out of the list.
    func delete(_ name: String, model: LibraryModel) {
        let before = list, had = sets.sets
        guard let gone = change(model, { $0.delete([name]) }) else { return }
        selected = nil
        sets.change(model) { $0.deleted(gone) }
        onEveryPhoto(KeywordPhotos.deleting(gone), KeywordStep(name: "Delete Keyword", before: before, after: list, sets: (had, sets.sets)), model)
    }

    func confirmDelete(_ name: String, model: LibraryModel) {
        let n = tally.count(name), inside = list.descendants(of: name).count
        guard n > 0 || inside > 0 else { delete(name, model: model); return }
        let a = NSAlert()
        a.messageText = "Delete the keyword “\(name)”?"
        a.informativeText = (inside > 0 ? "The \(inside) keyword\(inside == 1 ? "" : "s") inside it \(inside == 1 ? "goes" : "go") too. " : "")
            + (n > 0 ? "\(n) photo\(n == 1 ? " has" : "s have") it and will lose it. The photos themselves stay." : "No photo has it.")
        a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { delete(name, model: model) }
    }

    func purge(model: LibraryModel) {
        // counted now, not from the panel, which may have been closed for a while
        let folders = model.collections.lib.catalogFolders, live = model.collections.liveMetadata(model), cache = model.collections.cache
        working += 1
        Task {
            let used = await Task.detached(priority: .userInitiated) {
                Set(SmartCatalog.items(inFolders: folders).flatMap {
                    (live[CollectionLibrary.key($0.id)] ?? SmartCatalog.fact($0, needs: [], membership: [:], cache: cache).metadata).keywords
                } + live.values.flatMap(\.keywords))
            }.value
            working -= 1
            let before = list
            guard let gone = change(model, { $0.purge(used: used) }) else { return }
            if !gone.isEmpty { finish(KeywordStep(name: "Purge Unused Keywords", before: before, after: list), model) }
            model.catalog.showToast(gone.isEmpty ? "Every keyword is used" : "\(gone.count) unused keyword\(gone.count == 1 ? "" : "s") deleted")
        }
    }

    // MARK: The selected photos

    enum Has { case all, some, none }

    /// Whether the selected photos have it (the row's tick, or a dash for some of them).
    func has(_ name: String, _ targets: [PhotoItem], _ on: [String: Int]) -> Has {
        let n = on[name.lowercased()] ?? 0
        return n == 0 ? .none : n == targets.count ? .all : .some
    }

    /// How many of the photos have each keyword, lowercased.
    func onPhotos(_ targets: [PhotoItem], _ model: LibraryModel) -> [String: Int] {
        var out: [String: Int] = [:]
        for t in targets { for k in model.metadata(t.id).keywords { out[k.lowercased(), default: 0] += 1 } }
        return out
    }

    /// The row's tick: puts it on all the selected photos, or takes it off when they all have it.
    func toggle(_ name: String, model: LibraryModel) { toggle([name], model: model) }

    /// The same with several (the keyword shortcut can hold more than one).
    func toggle(_ names: [String], model: LibraryModel) {
        let targets = model.libraryTargets
        guard !targets.isEmpty else { NSSound.beep(); return }
        let on = onPhotos(targets, model)
        put(names, on: targets, has: !names.allSatisfy { has($0, targets, on) == .all }, model: model)
    }

    func put(_ name: String, on photos: [PhotoItem], has on: Bool, model: LibraryModel) { put([name], on: photos, has: on, model: model) }

    /// Puts keywords on photos, or takes them off them.
    func put(_ names: [String], on photos: [PhotoItem], has on: Bool, model: LibraryModel) {
        if on, names.contains(where: { list[$0] == nil }) { change(model) { l in for n in names { l.note(n) } } }
        let order = model.visibleItems.map(\.id), names = names.map { list[$0]?.name ?? $0 }
        if let f = model.changeMarks(marks(names, on: on, photos, model).map { ($0.item, $0.after) }, name: "Keywords") { model.alert = f }
        model.catalog.showToast("Keyword\(names.count == 1 ? "" : "s") \(on ? "added" : "removed"): \(names.joined(separator: ", "))" + (photos.count > 1 ? " (\(photos.count) photos)" : ""))
        model.keepCurrentVisible(order: order)
    }

    private func marks(_ names: [String], on: Bool, _ photos: [PhotoItem], _ model: LibraryModel) -> [(item: PhotoItem, before: LibraryMetadata, after: LibraryMetadata)] {
        let gone = Set(names.map { $0.lowercased() })
        return photos.map { p in
            let m = model.metadata(p.id)
            var n = m
            if on { n.keywords += names } else { n.keywords.removeAll { gone.contains($0.lowercased()) } }
            return (p, m, n)
        }
    }

    private func toggled(_ name: String, on: Bool, _ model: LibraryModel) -> [(item: PhotoItem, before: LibraryMetadata, after: LibraryMetadata)] {
        let list = marks([name], on: on, model.libraryTargets, model)
        if let f = model.catalog.set(list.map { ($0.item, $0.after) }) { model.alert = f }
        return list
    }

    /// The arrow beside the count: the library's photos with it, or one inside it.
    func show(_ name: String, model: LibraryModel) { model.collections.show(keyword: name, inside: list.descendants(of: name), model: model) }

    // MARK: The library's photos

    private func finish(_ step: KeywordStep, _ model: LibraryModel) { model.addKeywordStep(step) }

    /// A rename or delete on the open photos now, and on the rest of the library in the background.
    private func onEveryPhoto(_ names: [String: String?], _ step: KeywordStep, _ model: LibraryModel) {
        var step = step
        let order = model.visibleItems.map(\.id)
        step.open = model.items.compactMap { it in
            let m = model.metadata(it.id)
            var n = m
            n.keywords = KeywordPhotos.changed(m.keywords, names)
            return n == m ? nil : (it, m, n)
        }
        if let f = model.catalog.set(step.open.map { ($0.item, $0.after) }) { model.alert = f }
        model.keepCurrentVisible(order: order)
        let open = Set(model.items.map { CollectionLibrary.key($0.id) }), folders = model.collections.lib.catalogFolders
        working += 1
        Task {
            // (Undo waits for it: the step is there once every photo has been changed)
            let done = await Task.detached(priority: .userInitiated) {
                KeywordPhotos.apply(names, to: SmartCatalog.items(inFolders: folders).filter { !open.contains(CollectionLibrary.key($0.id)) })
            }.value
            step.others = done.changed
            finish(step, model)
            working -= 1
            if let f = done.failed.first {
                model.alert = "The keyword couldn't be changed on \(done.failed.count) photo\(done.failed.count == 1 ? "" : "s"), such as \(f.lastPathComponent)."
            }
            model.collections.refresh(model)
        }
    }

    /// Takes a step back, or makes it again; what's been changed in the list since stays.
    func put(_ step: KeywordStep, back: Bool, model: LibraryModel) {
        let from = back ? step.after : step.before, to = back ? step.before : step.after
        change(model) { $0 = $0.changed(from: from, to: to) }
        if let r = step.renamed {
            model.collections.renamed(keyword: back ? r.new : r.old, to: back ? r.old : r.new, model: model)
            sets.change(model) { $0.renamed(back ? r.new : r.old, to: back ? r.old : r.new) }
        }
        // (left alone when they've been changed since)
        if let s = step.sets { sets.change(model) { if $0 == (back ? s.after : s.before) { $0 = back ? s.before : s.after } } }
        let shown = Set(model.items.map(\.id))
        var others = step.others
        var marks: [(PhotoItem, LibraryMetadata)] = []
        for c in step.open {
            if shown.contains(c.item.id) {
                marks.append((c.item, model.metadata(c.item.id).changed(from: back ? c.after : c.before, to: back ? c.before : c.after)))
            } else { others.append(KeywordPhotos.Change(id: c.item.id, before: c.before, after: c.after)) }
        }
        // photos opened since are changed on screen too
        let byID = Dictionary(model.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        others.removeAll { c in
            guard let it = byID[c.id] else { return false }
            marks.append((it, model.metadata(it.id).changed(from: back ? c.after : c.before, to: back ? c.before : c.after)))
            return true
        }
        if let f = model.catalog.set(marks) { model.alert = f }
        guard !others.isEmpty else { return }
        let rest = others
        working += 1
        LibraryCatalog.inOrder {
            KeywordPhotos.put(rest, back: back)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.working -= 1; model.collections.refresh(model) } }
        }
    }

    // MARK: Files

    func exportFile(model: LibraryModel) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Photon Keywords.txt"
        p.allowedContentTypes = [.plainText]
        guard p.runModal() == .OK, let u = p.url else { return }
        export(to: u, model: model)
    }

    func export(to u: URL, model: LibraryModel) {
        do { try Data(list.text(also: tally.used).utf8).write(to: u, options: .atomic) } catch { model.alert = error.localizedDescription }
    }

    func importFile(model: LibraryModel) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.plainText]
        p.message = "Choose a keyword list exported from Lightroom or Photon."
        guard p.runModal() == .OK, let u = p.url else { return }
        importList(u, model: model)
    }

    func importList(_ u: URL, model: LibraryModel) {
        guard let text = try? String(contentsOf: u, encoding: .utf8) else { model.alert = KeywordError.notAList.localizedDescription; return }
        let before = list
        guard let n = change(model, { try $0.read(text) }) else { return }
        if list != before { finish(KeywordStep(name: "Import Keywords", before: before, after: list), model) }
        model.catalog.showToast("\(n) keyword\(n == 1 ? "" : "s") imported")
    }
}
