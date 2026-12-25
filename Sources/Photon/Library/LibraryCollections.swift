import AppKit
import Observation
import PhotonCore

/// Lightroom's Collections panel on the app side: the collections library (`collections.json`),
/// which collection is the source the Grid shows, the target collection (B), and smart collections'
/// counts and photos, worked out in the background over every folder the library knows.
@MainActor @Observable
final class LibraryCollections {
    /// What the panel shows (read from and saved to the library folder).
    private(set) var lib: CollectionLibrary { didSet { tellStacks() } }
    /// The collection (or smart collection) being shown as the source; nil: a folder or photos.
    private(set) var active: UUID? { didSet { tellStacks() } }
    /// Sets folded shut in the panel.
    var collapsedSets: Set<UUID> = []
    /// The panel's filter field.
    var filter = ""
    /// Smart collections' counts (nil until worked out).
    private(set) var smartCounts: [UUID: Int] = [:]
    /// Collections' photos that aren't where they were (moved or deleted in the Finder, a drive not
    /// connected), looked for in the background: not counted, and marked in the panel, as in Lightroom.
    private(set) var missing: [UUID: [String]] = [:]
    /// The dialog that's open.
    var dialog: CollectionDialog?
    /// Read in the background: what the rules test about every photo the library knows.
    private(set) var universe: [SmartPhotoFacts] = []
    @ObservationIgnored private var universeNeeds: SmartNeeds = []
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var countToken = 0
    @ObservationIgnored private var refreshSoon: Task<Void, Never>?
    @ObservationIgnored let cache = SmartCatalog.FactsCache()
    @ObservationIgnored let store = CollectionStore()
    /// What was open before a collection was shown (All Photographs goes back to it).
    @ObservationIgnored private var base: (folder: URL?, photos: [URL]?, name: String?)?
    /// How many photos were open before a collection was shown (All Photographs' count meanwhile).
    private(set) var baseCount: Int?
    @ObservationIgnored private var liveFacts: [URL: SmartPhotoFacts] = [:]
    /// Bumped when a smart collection's photos were worked out (harness and tests wait on it).
    private(set) var evaluations = 0

    /// The keyword whose photos are shown (the arrow beside it in the Keyword List): its name, and
    /// the lowercased names of it and those inside it. `active` is then an id of its own.
    private(set) var keyword: (id: UUID, name: String, names: Set<String>)?
    /// The published folder whose photos are shown, if one is (LibraryPublish shows them): then it's `active`.
    private(set) var published: UUID?
    var shownPublished: UUID? { active != nil && active == published ? published : nil }
    /// The Keyword List panel's counts are worked out with the smart collections'.
    @ObservationIgnored weak var keywords: LibraryKeywords?
    /// Whose photos show the active collection's stacks.
    @ObservationIgnored weak var catalog: LibraryCatalog? { didSet { tellStacks() } }
    @ObservationIgnored private var refreshed = Date.distantPast
    @ObservationIgnored private var marksSeen = -1

    init() { lib = CollectionStore().load() }

    /// The name of the keyword being shown, if one is.
    var shownKeyword: String? { active != nil && active == keyword?.id ? keyword?.name : nil }

    /// Both panels that count photos ask for this now and then: the photos are looked at again
    /// (in the background; unchanged files come from the cache) at most every ten seconds.
    func keepFresh(_ model: LibraryModel) {
        if Date().timeIntervalSince(refreshed) > 9 { refresh(model) }
    }

    /// The open photos' marks changed: counts again, once however many panels say so.
    func marksChanged(_ model: LibraryModel) {
        guard marksSeen != model.catalog.marksChanged else { return }
        marksSeen = model.catalog.marksChanged
        scheduleCount(model)
    }

    var activeCollection: PhotoCollection? { active.flatMap { lib[$0] } }
    var target: PhotoCollection? { lib.targetCollection }

    /// Photos can be stacked in a folder and in a collection; a smart collection, a keyword's photos and a published folder have no stacks.
    var canStack: Bool { active == nil || activeCollection?.kind == .collection }

    private func tellStacks() {
        catalog?.collectionStacks = active == nil ? nil : activeCollection.flatMap { $0.kind == .collection ? $0.stacks : nil } ?? [:]
    }
    var sets: [PhotoCollection] { lib.collections.filter { $0.kind == .set }.sorted { lib.path(of: $0.id).localizedStandardCompare(lib.path(of: $1.id)) == .orderedAscending } }

    func path(_ id: UUID) -> String { lib.path(of: id) }

    /// The panel's rows (sets folded shut leave their contents out, unless the filter is on).
    var rows: [(collection: PhotoCollection, depth: Int)] {
        let all = Set(lib.collections.filter { $0.kind == .set }.map(\.id))
        return lib.rows(expanded: all.subtracting(collapsedSets), filter: filter)
    }

    func count(_ c: PhotoCollection) -> Int? {
        switch c.kind {
        case .collection: c.photos.count - (missing[c.id]?.count ?? 0)
        case .smart: smartCounts[c.id]
        case .set: nil
        }
    }

    // MARK: Saving

    /// Changes the library and saves it; a failure is shown. Returns the body's result.
    @discardableResult
    func change<T>(_ model: LibraryModel?, _ body: (inout CollectionLibrary) throws -> T) -> T? {
        do {
            var l = lib
            let r = try store.update { disk in          // read again: photon-cli may have changed it meanwhile
                let r = try body(&disk)
                l = disk
                return r
            }
            lib = l
            scheduleCount(model)
            return r
        } catch {
            if let model { model.alert = error.localizedDescription } else { NSSound.beep() }
            return nil
        }
    }

    /// Reads the library file again (photon-cli may have changed it).
    func reload() {
        let l = store.load()
        if l != lib { lib = l }
        if let a = active, lib[a] == nil, a != keyword?.id, a != published { active = nil }
    }

    // MARK: The source

    /// Called whenever photos are opened: no collection is the source any more (unless one is being
    /// opened), and the folders become ones the library knows.
    func opened(folders: [URL], collection: UUID? = nil) {
        if collection == nil { active = nil; base = nil; baseCount = nil }
        let known = Set(lib.catalogFolders)
        let fresh = folders.filter { !known.contains(CollectionLibrary.folderKey($0)) }
        if !fresh.isEmpty { change(nil) { $0.noteFolders(fresh) } }
    }

    /// Shows a collection or smart collection in the Grid (Lightroom: click it in the panel).
    func show(_ id: UUID, model: LibraryModel) {
        guard let c = lib[id] else { return }
        if c.kind == .set {
            if collapsedSets.contains(id) { collapsedSets.remove(id) } else { collapsedSets.insert(id) }
            return
        }
        if active == nil { base = (model.folder, model.openedPhotos, model.sessionName); baseCount = model.items.count }
        let rules = c.rules, needs = rules?.needs ?? []
        let folders = lib.catalogFolders, membership = lib.membership, cache = cache
        let overlay = liveMetadata(model)
        let ctx = SmartContext(keywords: model.catalog.keywordChains)
        Task.detached(priority: .userInitiated) {
            let found: [PhotoItem]
            var facts: [URL: SmartPhotoFacts] = [:]
            if c.kind == .collection {
                found = SmartCatalog.items(of: c)
            } else {
                let items = SmartCatalog.items(inFolders: folders)
                var all = SmartCatalog.facts(items, needs: needs, membership: membership, cache: cache)
                for i in all.indices { if let m = overlay[CollectionLibrary.key(all[i].id)] { all[i].metadata = m } }
                let match = all.filter { rules?.matches($0, ctx) ?? true }
                for f in match { facts[f.id] = f }
                let ids = Set(match.map(\.id))
                found = items.filter { ids.contains($0.id) }
            }
            let list = found, kept = facts
            await MainActor.run {
                let t0 = CACurrentMediaTime()
                self.active = id
                model.openCollection(list, name: c.name, id: id)
                if c.kind == .collection { self.lookForMissing(model) { n in
                    if let n = n[id]?.count { model.catalog.showToast("\(n) photo\(n == 1 ? "" : "s") of “\(c.name)” can't be found. Right-click it to locate \(n == 1 ? "it" : "them").", seconds: 4) }
                } }
                let t1 = CACurrentMediaTime()
                self.applyLiveFilter(model, facts: kept)
                _ = model.visibleItems
                if ProcessInfo.processInfo.environment["PHOTON_COLLECTION_TIMING"] != nil {
                    print(String(format: "collections timing: open %.1f ms, live filter + shown %.1f ms", (t1 - t0) * 1000, (CACurrentMediaTime() - t1) * 1000))
                }
                self.evaluations += 1
            }
        }
    }

    /// Shows a published folder's photos.
    func show(published id: UUID, name: String, photos: [PhotoItem], model: LibraryModel, keepCurrent: Bool = false) {
        if active == nil { base = (model.folder, model.openedPhotos, model.sessionName); baseCount = model.items.count }
        published = id
        active = id
        model.openCollection(photos, name: name, id: id, keepCurrent: keepCurrent)
        evaluations += 1
    }

    /// Shows every photo in the library with a keyword, or one inside it (Lightroom: the arrow
    /// beside its count). One that loses the keyword leaves at once.
    func show(keyword name: String, inside: [String], model: LibraryModel) {
        if active == nil { base = (model.folder, model.openedPhotos, model.sessionName); baseCount = model.items.count }
        let names = Set(([name] + inside).map { $0.lowercased() }), folders = lib.catalogFolders, cache = cache
        let overlay = liveMetadata(model)
        Task.detached(priority: .userInitiated) {
            let found = SmartCatalog.items(inFolders: folders).filter { it in
                let m = overlay[CollectionLibrary.key(it.id)] ?? SmartCatalog.fact(it, needs: [], membership: [:], cache: cache).metadata
                return m.keywords.contains { names.contains($0.lowercased()) }
            }
            await MainActor.run {
                let id = UUID()
                self.keyword = (id, name, names)
                self.active = id
                model.openCollection(found, name: "Keyword: \(name)", id: id)
                self.applyKeywordFilter(model)
                _ = model.visibleItems
                self.evaluations += 1
            }
        }
    }

    private func applyKeywordFilter(_ model: LibraryModel) {
        let names = keyword?.names ?? []
        model.catalog.collectionFilter = { _, m in m.keywords.contains { names.contains($0.lowercased()) } }
    }

    /// A keyword got a new name: photos shown for it, or for one it's inside, stay.
    func renamed(keyword old: String, to new: String, model: LibraryModel) {
        guard shownKeyword != nil, var k = keyword, k.names.remove(old.lowercased()) != nil else { return }
        k.names.insert(new.lowercased())
        if k.name.lowercased() == old.lowercased() { k.name = new; model.sessionName = "Keyword: \(new)" }
        keyword = k
        applyKeywordFilter(model)
    }

    /// The photos in a smart collection stay as they are while it's shown, but one that stops
    /// matching (its rating changed) leaves at once, as in Lightroom.
    private func applyLiveFilter(_ model: LibraryModel, facts: [URL: SmartPhotoFacts]) {
        liveFacts = facts
        guard let c = activeCollection, c.kind == .smart, let rules = c.rules else { model.catalog.collectionFilter = nil; return }
        var ctx = SmartContext()
        let catalog = model.catalog
        model.catalog.collectionFilter = { [weak catalog] item, m in
            var f = facts[item.id] ?? SmartPhotoFacts(item)
            f.metadata = m
            if let catalog { ctx.keywords = catalog.keywordChains }          // a keyword may have been moved since
            return rules.matches(f, ctx)
        }
    }

    /// Photos made from ones in the smart collection shown (a merge, an enhanced photo): shown with
    /// them when they match its rules too.
    func include(_ photos: [PhotoItem], model: LibraryModel) {
        guard let c = activeCollection, c.kind == .smart, let rules = c.rules else { return }
        var facts = liveFacts
        for p in photos { facts[p.id] = SmartCatalog.fact(p, needs: rules.needs, membership: lib.membership, cache: cache) }
        applyLiveFilter(model, facts: facts)
    }

    /// Photos imported from elsewhere were added to the ones a collection shows: it isn't just the
    /// collection any more.
    func leftForMore() { active = nil; base = nil; baseCount = nil }

    /// All Photographs: back to what was open before a collection was shown.
    func leave(model: LibraryModel) {
        guard active != nil else { return }
        let b = base
        active = nil; base = nil; baseCount = nil
        model.catalog.collectionFilter = nil
        if let p = b?.photos { model.open(urls: p, name: b?.name) } else if let f = b?.folder { model.open(f) }
    }

    // MARK: Smart collection counts

    /// Each open photo's metadata as the app shows it, by key (what the rules see for them).
    func liveMetadata(_ model: LibraryModel) -> [String: LibraryMetadata] {
        var out: [String: LibraryMetadata] = [:]
        // only what the app has read (its XMP may still be on the way): the rest as read from disk
        for it in model.items { if let m = model.catalog.knownMetadata(it.id) { out[CollectionLibrary.key(it.id)] = m } }
        return out
    }

    /// Reads the library's photos again in the background, then counts.
    func refresh(_ model: LibraryModel, needs extra: SmartNeeds = []) {
        if refreshing != nil { refreshAgain = true; return }
        reload()
        model.keywords.reload()
        refreshed = Date()
        let needs = lib.collections.compactMap(\.rules).reduce(extra) { $0.union($1.needs) }.union(universeNeeds.intersection(extra))
        let folders = lib.catalogFolders, membership = lib.membership, cache = cache
        let lib = lib
        refreshing = Task { [weak self] in
            let (facts, gone) = await Task.detached(priority: .utility) {
                (SmartCatalog.facts(SmartCatalog.items(inFolders: folders), needs: needs, membership: membership, cache: cache), lib.missing())
            }.value
            guard let self else { return }
            if self.missing != gone { self.missing = gone }
            self.universe = facts
            self.universeNeeds = needs
            self.refreshing = nil
            self.count(model)
            if self.refreshAgain { self.refreshAgain = false; self.refresh(model) }
        }
    }

    /// Counts again soon (after metadata changes), and reads the photos again a little later.
    func scheduleCount(_ model: LibraryModel?) {
        guard let model else { return }
        count(model)
        refreshSoon?.cancel()
        refreshSoon = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.refresh(model)
        }
    }

    /// Counts every smart collection's photos in the background (the open photos as shown).
    func count(_ model: LibraryModel) {
        countToken += 1
        let token = countToken
        let smart = lib.collections.filter { $0.kind == .smart }.map { ($0.id, $0.rules ?? SmartRuleGroup()) }
        let facts = universe, overlay = liveMetadata(model), list = keywords?.list ?? KeywordList(), chains = model.catalog.keywordChains
        Task.detached(priority: .utility) {
            var all = facts
            for i in all.indices { if let m = overlay[CollectionLibrary.key(all[i].id)] { all[i].metadata = m } }
            let ctx = SmartContext(keywords: chains)
            var counts: [UUID: Int] = [:]
            for (id, rules) in smart { counts[id] = all.reduce(0) { $0 + (rules.matches($1, ctx) ? 1 : 0) } }
            let result = counts, tally = KeywordTally(all.map(\.metadata.keywords), in: list)
            await MainActor.run {
                guard token == self.countToken else { return }
                self.keywords?.counted(tally)
                if result != self.smartCounts { self.smartCounts = result }
            }
        }
    }

    /// The photos the dialog's rules match now, for its live count (nil while the photos are read).
    func matching(_ rules: SmartRuleGroup, model: LibraryModel) async -> Int? {
        if !universeNeeds.isSuperset(of: rules.needs) || (universe.isEmpty && refreshing == nil) {
            refresh(model, needs: rules.needs)
        }
        if refreshing != nil { return nil }
        let facts = universe, overlay = liveMetadata(model), ctx = SmartContext(keywords: model.catalog.keywordChains)
        return await Task.detached(priority: .userInitiated) {
            return facts.reduce(0) { n, f in
                var f = f
                if let m = overlay[CollectionLibrary.key(f.id)] { f.metadata = m }
                return n + (rules.matches(f, ctx) ? 1 : 0)
            }
        }.value
    }

    var isReading: Bool { refreshing != nil }

    // MARK: Commands

    /// Create Collection…: with the selected photos (as new virtual copies if asked), as the target.
    @discardableResult
    func createCollection(_ name: String, in parent: UUID?, includeSelected: Bool, virtualCopies: Bool, makeTarget: Bool, model: LibraryModel) -> UUID? {
        var photos: [URL] = []
        if includeSelected {
            let targets = model.libraryTargets
            photos = virtualCopies ? model.makeVirtualCopies(of: targets).map(\.id) : targets.map(\.id)
        }
        let id = change(model) { lib -> UUID in
            let id = try lib.create(name, kind: .collection, in: parent, photos: photos)
            if makeTarget { try lib.setTarget(id) }
            return id
        }
        if id != nil { model.catalog.showToast("Created collection “\(name.trimmingCharacters(in: .whitespaces))”" + (photos.isEmpty ? "" : " (\(photos.count) photo\(photos.count == 1 ? "" : "s"))")) }
        return id
    }

    @discardableResult
    func createSmart(_ name: String, in parent: UUID?, rules: SmartRuleGroup, model: LibraryModel) -> UUID? {
        change(model) { try $0.create(name, kind: .smart, in: parent, rules: rules) }
    }

    @discardableResult
    func createSet(_ name: String, in parent: UUID?, model: LibraryModel) -> UUID? {
        change(model) { try $0.create(name, kind: .set, in: parent) }
    }

    func editSmart(_ id: UUID, name: String, rules: SmartRuleGroup, model: LibraryModel) {
        change(model) { lib in
            try lib.setRules(rules, of: id)
            if lib[id]?.name != name { try lib.rename(id, to: name) }
        }
        if active == id { show(id, model: model) }       // shown: its photos again
    }

    func rename(_ id: UUID, to name: String, model: LibraryModel) {
        change(model) { try $0.rename(id, to: name) }
        if active == id, let c = lib[id] { model.sessionName = c.name }
    }

    func duplicate(_ id: UUID, model: LibraryModel) { change(model) { try $0.duplicate(id) } }

    /// Delete (asks first, as Lightroom does). The photos aren't touched.
    func confirmDelete(_ id: UUID, model: LibraryModel) {
        guard let c = lib[id] else { return }
        let a = NSAlert()
        a.messageText = c.kind == .set ? "Delete the collection set “\(c.name)” and everything in it?" : "Delete the \(c.kind.label.lowercased()) “\(c.name)”?"
        a.informativeText = "The photos aren't deleted."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { delete(id, model: model) }
    }

    func delete(_ id: UUID, model: LibraryModel) {
        let wasShown = active.map { a in a == id || lib.descendants(of: id).contains { $0.id == a } } ?? false
        change(model) { $0.delete(id) }
        if wasShown { leave(model: model) }
    }

    /// Set as Target Collection (again on the target: back to the Quick Collection).
    func toggleTarget(_ id: UUID?, model: LibraryModel) {
        let new = id == lib.target ? nil : id
        change(model) { try $0.setTarget(new) }
        model.catalog.showToast(new.flatMap { lib[$0] }.map { "“\($0.name)” is the target collection" } ?? "The Quick Collection is the target collection")
    }

    /// Adds photos to a collection (a drop on it, or Add to Target Collection).
    func add(_ photos: [URL], to id: UUID, model: LibraryModel) {
        guard let c = lib[id] else { return }
        let n = change(model) { try $0.add(photos, to: id) } ?? 0
        model.catalog.showToast(n == 0 ? "Already in “\(c.name)”" : "Added \(n) photo\(n == 1 ? "" : "s") to “\(c.name)”")
        if active == id { show(id, model: model) }
    }

    /// B with a collection as the target: adds the photos, or takes them out when all are in it
    /// (as B does with the Quick Collection). False when the Quick Collection is the target.
    func toggleInTarget(model: LibraryModel) -> Bool {
        guard let t = target else { return false }
        let photos = model.libraryTargets
        guard !photos.isEmpty else { NSSound.beep(); return true }
        let have = Set(t.photos)
        let allIn = photos.allSatisfy { have.contains(CollectionLibrary.key($0.id)) }
        putInTarget(photos, on: !allIn, model: model)
        model.catalog.showToast(allIn ? "Removed from target collection “\(t.name)”" : "Added to target collection “\(t.name)”")
        return true
    }

    /// Adds photos to the target collection, or takes them out of it.
    func putInTarget(_ photos: [PhotoItem], on: Bool, model: LibraryModel) {
        guard let t = target else { return }
        if on { change(model) { try $0.add(photos.map(\.id), to: t.id) }; return }
        change(model) { try $0.remove(photos.map(\.id), from: t.id) }
        if active == t.id { removeShown(photos, model: model) }
    }

    /// Delete in a collection: takes the selected photos out of it (the photos stay on disk).
    /// False when no collection is shown (Delete removes photos as before).
    func removeSelectedFromActive(model: LibraryModel) -> Bool {
        if shownPublished != nil { model.publish.removeSelected(model); return true }
        guard let c = activeCollection else { return false }
        guard c.kind == .collection else { NSSound.beep(); return true }        // a smart collection's photos follow its rules
        let photos = model.libraryTargets
        guard !photos.isEmpty else { return true }
        change(model) { try $0.remove(photos.map(\.id), from: c.id) }
        model.catalog.showToast("Removed \(photos.count) photo\(photos.count == 1 ? "" : "s") from “\(c.name)”")
        removeShown(photos, model: model)
        return true
    }

    private func removeShown(_ photos: [PhotoItem], model: LibraryModel) {
        let gone = Set(photos.map(\.id))
        let rest = model.items.filter { !gone.contains($0.id) }
        if let c = activeCollection { model.openCollection(rest, name: c.name, id: c.id, keepCurrent: true) }
    }

    /// The regular collections a photo is in (the photo's right-click Go to Collection).
    func collections(containing item: PhotoItem) -> [PhotoCollection] { lib.collections(containing: item.id) }

    /// Save Quick Collection… (⌥⌘B): the Quick Collection's photos as a new collection.
    func saveQuickCollection(name: String, clear: Bool, model: LibraryModel) {
        let quick = model.items.filter { model.metadata($0.id).quick }
        guard change(model, { try $0.create(name, kind: .collection, photos: quick.map(\.id)) }) != nil else { return }
        if clear { clearQuickCollection(model: model, toast: false) }
        model.catalog.showToast("Saved the Quick Collection as “\(name)”")
    }

    /// Clear Quick Collection (⇧⌘B).
    func clearQuickCollection(model: LibraryModel, toast: Bool = true) {
        let quick = model.items.filter { model.metadata($0.id).quick }
        guard !quick.isEmpty else { return }
        if let f = model.changeMarks(quick.map { var m = model.metadata($0.id); m.quick = false; return ($0, m) }, name: "Clear Quick Collection") { model.alert = f }
        if toast { model.catalog.showToast("Cleared the Quick Collection") }
        model.keepCurrentVisible()
    }

    // MARK: Missing photos

    /// Looks again which photos are missing, in the background.
    func lookForMissing(_ model: LibraryModel, done: (@MainActor ([UUID: [String]]) -> Void)? = nil) {
        let lib = lib
        Task.detached(priority: .utility) {
            let gone = lib.missing()
            await MainActor.run {
                if self.missing != gone { self.missing = gone }
                done?(gone)
            }
        }
    }

    /// Locate Missing Photos…: asks where the first one is, finds the others that moved with it, and asks
    /// again for what's left.
    func locateMissing(in id: UUID, model: LibraryModel) {
        var asked = Set<String>()
        while let key = (lib[id]?.photos ?? []).first(where: { !asked.contains($0) && CollectionLibrary.isMissing($0) }) {
            asked.insert(key)
            let old = VirtualCopy.master(of: URL(fileURLWithPath: key))
            let p = NSOpenPanel()
            p.canChooseDirectories = true
            p.canChooseFiles = true
            p.prompt = "Locate"
            p.message = "Where is “\(old.lastPathComponent)” now? It was in \((old.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath). Choose the photo, or a folder to look in."
            guard p.runModal() == .OK, let place = p.url else { return }
            locate(key, at: place, in: id, model: model)
        }
    }

    /// The photo is at `place`; returns how many were found with it.
    @discardableResult
    func locate(_ key: String, at place: URL, in id: UUID, model: LibraryModel) -> Int {
        let n = change(model) { $0.locate(key, at: place) } ?? 0
        let name = VirtualCopy.master(of: URL(fileURLWithPath: key)).lastPathComponent
        model.catalog.showToast(n == 0 ? "“\(name)” isn't there" : "Found \(n) photo\(n == 1 ? "" : "s")", seconds: 2.5)
        guard n > 0 else { return 0 }
        model.publish.located(key, at: place, model: model)
        lookForMissing(model)
        if active == id { show(id, model: model) }
        return n
    }

    func removeMissing(from id: UUID, model: LibraryModel) {
        let n = change(model) { $0.removeMissing(from: id) } ?? 0
        if n > 0 { model.catalog.showToast("Took \(n) missing photo\(n == 1 ? "" : "s") out of “\(lib[id]?.name ?? "")”") }
        lookForMissing(model)
    }

    func setSortByKind(_ on: Bool, model: LibraryModel) { change(model) { $0.sortByKind = on } }

    // MARK: Import / export smart collection settings

    func exportSettings(_ id: UUID) {
        guard let c = lib[id], let rules = c.rules else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = c.name + ".lrsmcol"
        p.allowedContentTypes = [.init(filenameExtension: "lrsmcol") ?? .data]
        guard p.runModal() == .OK, let url = p.url else { return }
        try? LightroomSmartCollection.write(name: c.name, rules: rules, id: c.id).write(to: url, atomically: true, encoding: .utf8)
    }

    func importSettings(into parent: UUID?, model: LibraryModel) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.init(filenameExtension: "lrsmcol") ?? .data, .json]
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        for url in p.urls { importSettings(url, into: parent, model: model) }
    }

    @discardableResult
    func importSettings(_ url: URL, into parent: UUID?, model: LibraryModel) -> UUID? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { model.alert = "Can't read \(url.lastPathComponent)."; return nil }
        let imported: LightroomSmartCollection.Imported
        do {
            if let g = try? JSONDecoder().decode(SmartRuleGroup.self, from: Data(text.utf8)), !g.items.isEmpty {
                imported = .init(name: url.deletingPathExtension().lastPathComponent, rules: g, skipped: [])
            } else {
                imported = try LightroomSmartCollection.read(text)
            }
        } catch { model.alert = error.localizedDescription; return nil }
        let id = change(model) { lib -> UUID in
            var n = imported.name, i = 2
            while lib.collections.contains(where: { $0.parent == parent && $0.name.caseInsensitiveCompare(n) == .orderedSame }) { n = "\(imported.name) \(i)"; i += 1 }
            return try lib.create(n, kind: .smart, in: parent, rules: imported.rules)
        }
        if !imported.skipped.isEmpty {
            model.alert = "“\(imported.name)” was imported without \(imported.skipped.count) rule\(imported.skipped.count == 1 ? "" : "s") Photon has no data for: \(imported.skipped.joined(separator: "; "))."
        }
        return id
    }
}

/// The Collections panel's dialogs.
enum CollectionDialog: Identifiable, Equatable {
    case collection(parent: UUID?)
    case smart(parent: UUID?)
    case set(parent: UUID?)
    case editSmart(UUID)
    case rename(UUID)
    case saveQuick

    var id: String {
        switch self {
        case .collection(let p): "c" + (p?.uuidString ?? "")
        case .smart(let p): "s" + (p?.uuidString ?? "")
        case .set(let p): "t" + (p?.uuidString ?? "")
        case .editSmart(let i): "e" + i.uuidString
        case .rename(let i): "r" + i.uuidString
        case .saveQuick: "q"
        }
    }
}
