import AppKit
import Observation
import PhotonCore

/// Which photos the bar over a published folder shows.
enum PublishState: String, CaseIterable {
    case new = "New Photos to Publish", modified = "Modified Photos to Re-Publish", published = "Published Photos"
}

/// Lightroom's Publish Services on the app side: the services (`publish.json`), what each published
/// folder has to publish (looked at in the background), and Publish.
@MainActor @Observable
final class LibraryPublish {
    private(set) var lib: PublishLibrary
    private(set) var status: [UUID: PublishStatus] = [:]
    /// Services and sets folded shut in the panel.
    var collapsed: Set<UUID> = []
    var dialog: PublishDialog?
    /// The bar shows only these.
    private(set) var only: PublishState?
    /// Published folders being published.
    private(set) var running: Set<UUID> = []
    /// What the last Publish did (harness runs read it).
    @ObservationIgnored private(set) var last = (added: 0, updated: 0, removed: 0, problems: [String]())
    @ObservationIgnored let store = PublishStore()
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var lookAgain = false
    /// It's being looked at what there is to publish (harness runs wait for it).
    var isLooking: Bool { looking != nil }

    init() { lib = PublishStore().load() }

    func folder(_ id: UUID) -> PhotoCollection? { lib.service(of: id)?.folders[id] }
    /// The published folder being shown.
    func shown(_ model: LibraryModel) -> PhotoCollection? { model.collections.shownPublished.flatMap(folder) }

    // MARK: Keeping up

    @discardableResult
    private func change<T>(_ model: LibraryModel, _ body: (inout PublishLibrary) throws -> T) -> T? {
        do {
            let r = try store.update(body)
            lib = store.load()
            refresh(model)
            return r
        } catch { model.alert = error.localizedDescription; return nil }
    }

    /// Reads the services again (photon-cli may have changed them) and looks at what's to be published.
    func refresh(_ model: LibraryModel) {
        if looking != nil { lookAgain = true; return }
        let l = store.load()
        if l != lib { lib = l }
        if let s = model.collections.shownPublished, folder(s) == nil { model.collections.leave(model: model) }
        guard !l.services.isEmpty else { status = [:]; return }
        let known = model.collections.lib.catalogFolders, cache = model.collections.cache
        looking = Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                var out: [UUID: PublishStatus] = [:]
                for s in l.services { for c in s.folders.collections where c.kind != .set { out[c.id] = Publisher.status(c.id, in: s, known: known, cache: cache) } }
                return out
            }.value
            guard let self else { return }
            self.looking = nil
            self.status = found
            if self.only != nil { self.applyFilter(model) }
            if self.lookAgain { self.lookAgain = false; self.refresh(model) }
        }
    }

    /// Photos moved to the Trash: out of every published folder.
    func forget(_ photos: [URL], model: LibraryModel) {
        guard !lib.services.isEmpty else { return }
        change(model) { $0.removeEverywhere(photos) }
    }

    /// A photo found again: in every published folder that has it, too.
    @discardableResult
    func located(_ key: String, at place: URL, model: LibraryModel) -> Int {
        guard !lib.services.isEmpty else { return 0 }
        return change(model) { $0.locate(key, at: place) } ?? 0
    }

    /// Locate Missing Photos…, as for a collection.
    func locateMissing(in id: UUID, model: LibraryModel) {
        guard !LRSystem.harness else { return }
        var asked = Set<String>()
        while let key = (folder(id)?.photos ?? []).first(where: { !asked.contains($0) && CollectionLibrary.isMissing($0) }) {
            asked.insert(key)
            let old = VirtualCopy.master(of: URL(fileURLWithPath: key)), p = NSOpenPanel()
            p.canChooseDirectories = true
            p.prompt = "Locate"
            p.message = "Where is “\(old.lastPathComponent)” now? It was in \((old.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath). Choose the photo, or a folder to look in."
            guard p.runModal() == .OK, let place = p.url else { return }
            let n = located(key, at: place, model: model)
            if n > 0 { model.collections.change(model) { $0.locate(key, at: place) } }
            model.catalog.showToast(n == 0 ? "“\(old.lastPathComponent)” isn't there" : "Found \(n) photo\(n == 1 ? "" : "s")", seconds: 2.5)
        }
        showAgain(id, model: model)
    }

    func removeMissing(from id: UUID, model: LibraryModel) {
        guard let s = lib.service(of: id) else { return }
        let n = change(model) { $0[s.id]?.folders.removeMissing(from: id) ?? 0 } ?? 0
        if n > 0 { model.catalog.showToast("Took \(n) missing photo\(n == 1 ? "" : "s") out of “\(s.folders[id]?.name ?? "")”") }
    }

    // MARK: Showing

    func click(_ id: UUID, model: LibraryModel) {
        guard let s = lib.service(of: id), let c = s.folders[id], c.kind != .set else { collapsed.formSymmetricDifference([id]); return }
        let known = model.collections.lib.catalogFolders, cache = model.collections.cache
        Task {
            let t = await Task.detached(priority: .userInitiated) { Publisher.status(id, in: s, known: known, cache: cache) }.value
            status[id] = t
            only = nil
            model.collections.show(published: id, name: c.name, photos: t.photos, model: model)
        }
    }

    func show(only s: PublishState?, model: LibraryModel) {
        only = only == s ? nil : s
        applyFilter(model)
    }

    private func applyFilter(_ model: LibraryModel) {
        guard let id = model.collections.shownPublished else { return }
        guard let only, let t = status[id] else { model.catalog.collectionFilter = nil; model.keepCurrentVisible(); return }
        let ids = Set((only == .new ? t.new : only == .modified ? t.modified : t.published).map(\.id))
        model.catalog.collectionFilter = { it, _ in ids.contains(it.id) }
        model.keepCurrentVisible()
    }

    private func showAgain(_ id: UUID, model: LibraryModel) { if model.collections.shownPublished == id { click(id, model: model) } }

    // MARK: Commands

    /// Set Up…, or Edit Settings….
    @discardableResult
    func save(_ id: UUID?, name: String, path: String, options: ExportOptions, model: LibraryModel) -> Bool {
        guard !path.isEmpty else { model.alert = "Choose the folder it publishes to."; return false }
        let u = URL(fileURLWithPath: path, isDirectory: true)
        return change(model) { l in if let id { try l.edit(id, name: name, path: u, options: options) } else { try l.create(name, path: u, options: options) } } != nil
    }

    @discardableResult
    func create(_ name: String, kind: CollectionKind, in service: UUID, parent: UUID?, photos: [URL] = [], rules: SmartRuleGroup? = nil, model: LibraryModel) -> UUID? {
        change(model) { try $0[service]?.folders.create(name, kind: kind, in: parent, photos: photos, rules: rules) } ?? nil
    }

    func edit(_ id: UUID, name: String, rules: SmartRuleGroup? = nil, model: LibraryModel) -> Bool {
        guard let s = lib.service(of: id) else { return false }
        let ok: Bool = change(model) { l -> Bool in
            if let rules { try l[s.id]?.folders.setRules(rules, of: id) }
            if s.folders[id]?.name != name { try l[s.id]?.folders.rename(id, to: name) }
            return true
        } ?? false
        if ok { showAgain(id, model: model) }
        return ok
    }

    func add(_ photos: [URL], to id: UUID, model: LibraryModel) {
        guard let s = lib.service(of: id), let c = s.folders[id], c.kind == .collection else { return }
        guard let n = change(model, { try $0[s.id]?.folders.add(photos, to: id) ?? 0 }) else { return }
        model.catalog.showToast(n == 0 ? "Already in “\(c.name)”" : "Added \(n) photo\(n == 1 ? "" : "s") to “\(c.name)”")
        showAgain(id, model: model)
    }

    /// Delete while a published folder is shown: the photos leave it (their files go with the next Publish).
    func removeSelected(_ model: LibraryModel) {
        guard let c = shown(model), let s = lib.service(of: c.id) else { return }
        guard c.kind == .collection else { NSSound.beep(); return }              // a smart folder follows its rules
        let photos = model.libraryTargets, gone = Set(photos.map(\.id))
        guard !photos.isEmpty, change(model, { try $0[s.id]?.folders.remove(photos.map(\.id), from: c.id) }) != nil else { return }
        model.catalog.showToast("Removed \(photos.count) photo\(photos.count == 1 ? "" : "s") from “\(c.name)”")
        model.collections.show(published: c.id, name: c.name, photos: model.items.filter { !gone.contains($0.id) }, model: model, keepCurrent: true)
        only = nil
    }

    /// Mark as Up-To-Date, Mark to Republish: the selected photos.
    func mark(current: Bool, _ model: LibraryModel) {
        guard let c = shown(model) else { return }
        model.flushSaves()
        do {
            let n = try Publisher.mark(model.libraryTargets.map(\.id), current: current, in: c.id, store: store)
            model.catalog.showToast(n == 0 ? "Not published yet" : current ? "Marked \(n) as up to date" : "Marked \(n) to republish")
            refresh(model)
        } catch { model.alert = error.localizedDescription }
    }

    func confirmDelete(folder id: UUID, model: LibraryModel) {
        guard let s = lib.service(of: id), let c = s.folders[id] else { return }
        let n = ([id] + s.folders.descendants(of: id).map(\.id)).reduce(0) { $0 + s.files($1).count }
        if ask("Delete “\(c.name)”?", n == 0 ? "Nothing in it has been published." : "Its \(n) published file\(n == 1 ? "" : "s") will be moved to the Trash. The photos themselves aren't deleted.") { delete(folder: id, model: model) }
    }

    func delete(folder id: UUID, model: LibraryModel) {
        do { try Publisher.delete(id, store: store) } catch { model.alert = error.localizedDescription }
        refresh(model)
    }

    func confirmDelete(service id: UUID, model: LibraryModel) {
        guard let s = lib[id] else { return }
        if ask("Delete the publish service “\(s.name)”?", "The files it has published stay in “\(s.root.lastPathComponent)”, and the photos aren't deleted.") { change(model) { $0[id] = nil } }
    }

    private func ask(_ title: String, _ text: String) -> Bool {
        guard !LRSystem.harness else { return false }
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        return a.runModal() == .alertFirstButtonReturn
    }

    func showInFinder(_ id: UUID) {
        guard !LRSystem.harness else { return }
        let s = lib[id] ?? lib.service(of: id)
        guard let s else { return }
        let u = s.places[id.uuidString].map { s.root.appendingPathComponent($0, isDirectory: true) } ?? s.root
        NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: u.path) ? u : s.root])
    }

    /// The published folders a row stands for: a service's, a set's, or the one.
    func folders(under id: UUID) -> [UUID] {
        if let s = lib[id] { return s.folders.rows().map(\.collection).filter { $0.kind != .set }.map(\.id) }
        guard let s = lib.service(of: id) else { return [] }
        return ([id] + s.folders.descendants(of: id).map(\.id)).filter { s.folders[$0]?.kind != .set }
    }

    /// Publish Now (`again`: Republish, every photo), in the background, with its progress in the
    /// activity list. What's done is kept when it's cancelled.
    func publish(_ id: UUID, again: Bool = false, model: LibraryModel) {
        let ids = folders(under: id)
        guard running.isEmpty else { model.catalog.showToast("Something is being published already"); return }
        guard !ids.isEmpty else { return }
        model.flushSaves()
        running = Set(ids)
        let name = lib[id]?.name ?? folder(id)?.name ?? "", store = store, known = model.collections.lib.catalogFolders
        let a = ActivityCenter.shared.start("Publishing “\(name)”"), flag = a.flag
        Task {
            var sum = (added: 0, updated: 0, removed: 0, problems: [String]())
            for (i, f) in ids.enumerated() where !flag.isSet {
                do {
                    let r = try await Publisher.publish(f, store: store, again: again, known: known, cancelled: { flag.isSet }) { d, t in
                        Task { @MainActor in a.detail = "\(d) of \(t)"; a.fraction = (Double(i) + Double(d) / Double(max(1, t))) / Double(ids.count) }
                    }
                    sum.added += r.added; sum.updated += r.updated; sum.removed += r.removed
                    sum.problems += r.failed.map { "\($0.name): \($0.error ?? "")" }
                } catch { sum.problems.append("\(folder(f)?.name ?? name): \(error.localizedDescription)") }
            }
            ActivityCenter.shared.end(a)
            running = []
            last = sum
            lib = store.load()
            refresh(model)
            let parts = [(sum.added, "published"), (sum.updated, "updated"), (sum.removed, "removed")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
            model.catalog.showToast(flag.isSet ? "Publishing stopped" + (parts.isEmpty ? "" : ": " + parts.joined(separator: ", "))
                                    : parts.isEmpty ? (sum.problems.isEmpty ? "“\(name)” is up to date" : "Nothing was published") : "“\(name)”: " + parts.joined(separator: ", "), seconds: 2.5)
            if !sum.problems.isEmpty {
                model.alert = "\(sum.problems.count) problem\(sum.problems.count == 1 ? "" : "s") publishing “\(name)”.\n" + sum.problems.prefix(5).joined(separator: "\n") + (sum.problems.count > 5 ? "\n…" : "")
            }
        }
    }
}

/// The Publish Services panel's dialogs.
enum PublishDialog: Identifiable, Equatable {
    case service(UUID?)
    case folder(service: UUID, parent: UUID?)
    case set(service: UUID, parent: UUID?)
    case smart(service: UUID, parent: UUID?)
    case editSmart(UUID)
    case rename(UUID)
    var id: String { "\(self)" }
}
