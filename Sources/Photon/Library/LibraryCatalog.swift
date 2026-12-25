import Foundation
import Observation
import PhotonCore

/// Lightroom mode's library side: each photo's rating, flag and colour label, and the Library
/// Filter over the filmstrip. Photon's own metadata lives in the sidecars' `metadata` object;
/// photos without any show what their XMP says (a `.xmp` next to a RAW, or XMP in the file).
@MainActor @Observable
final class LibraryCatalog {
    /// What Photon saved, by item id (photo or virtual copy).
    private(set) var own: [URL: LibraryMetadata] = [:] { didSet { revision &+= 1; marksChanged &+= 1 } }
    /// Rating and label from XMP, for photos Photon has saved nothing for.
    private(set) var xmp: [URL: LibraryMetadata] = [:] { didSet { revision &+= 1; marksChanged &+= 1 } }
    /// Bumped when any photo's marks change (the Collections panel counts smart collections again).
    private(set) var marksChanged = 0
    private(set) var filter = LibraryFilter() { didSet { revision &+= 1 } }
    private(set) var filtersEnabled = true { didSet { revision &+= 1 } }
    /// The message on the canvas after a rating, flag or label change ("Rating set to 3 stars").
    private(set) var toast: Toast?
    /// Bumped when anything `visible(_:)` reads changes (the model's memo of the shown photos).
    @ObservationIgnored private(set) var revision = 0

    /// Reads what `visible(_:)` depends on, so a view that got the shown photos from the memo is
    /// still told when they change.
    func touchVisibleInputs() {
        _ = own.count; _ = xmp.count; _ = filter; _ = filtersEnabled; _ = showingQuickCollection; _ = filterToken
    }

    /// Bumped by ⌘F to put the cursor in the filter's file name field.
    var focusSearch = 0
    /// ⌘B: the filmstrip and grid show only the Quick Collection.
    var showingQuickCollection = false { didSet { revision &+= 1 } }
    /// A smart collection being shown: a photo that stops matching its rules leaves the Grid
    /// (LibraryCollections sets it).
    @ObservationIgnored var collectionFilter: ((PhotoItem, LibraryMetadata) -> Bool)? { didSet { revision &+= 1; filterToken &+= 1 } }
    /// How keywords nest: the filter's text and the smart collection being shown find a photo by the
    /// keywords its own are inside (LibraryKeywords sets it).
    @ObservationIgnored var keywordChains = KeywordChains() { didSet { if keywordChains != oldValue { revision &+= 1; filterToken &+= 1 } } }
    /// The stacks of the collection being shown, by the photos' keys: it has its own, and a smart collection or a
    /// published folder has none, as in Lightroom. Nil: the folder's, kept with each photo (LibraryCollections sets it).
    @ObservationIgnored var collectionStacks: [String: PhotoStack]? { didSet { if collectionStacks != oldValue { revision &+= 1; filterToken &+= 1 } } }
    /// Bumped with `collectionFilter`, `keywordChains` and `collectionStacks`, for views to be told.
    private(set) var filterToken = 0
    /// Set by Export Picks so the Export sheet starts on the selected photos even when there's one.
    @ObservationIgnored var exportSelected = false

    func takeExportSelected() -> Bool { defer { exportSelected = false }; return exportSelected }

    struct Toast: Equatable { let id = UUID(); let text: String }

    /// Each sidecar's modification time when its metadata was last read or written.
    @ObservationIgnored private var stamps: [URL: Date] = [:]
    @ObservationIgnored private var folderKey: String?
    @ObservationIgnored private var xmpToken = 0

    func metadata(_ id: URL) -> LibraryMetadata { own[id] ?? xmp[id] ?? LibraryMetadata() }
    /// The stack the photo is in where it's being shown.
    func stack(_ id: URL) -> PhotoStack? {
        guard let s = collectionStacks else { return metadata(id).stack }
        return s.isEmpty ? nil : s[CollectionLibrary.key(id)]
    }
    /// What's been read or saved for the photo (nil: nothing yet, or its XMP is still being read).
    func knownMetadata(_ id: URL) -> LibraryMetadata? { own[id] ?? xmp[id] }

    /// True when the filter is on and has something to filter by.
    var isFiltering: Bool { filtersEnabled && filter.hasCriteria }

    /// What the filmstrip and grid show: the Quick Collection (⌘B) or every photo, through the
    /// filter, with collapsed stacks down to their top photo.
    func visible(_ items: [PhotoItem]) -> [PhotoItem] {
        var shown = items
        if showingQuickCollection { shown = shown.filter { metadata($0.id).quick } }
        if let f = collectionFilter { shown = shown.filter { f($0, metadata($0.id)) } }
        if isFiltering { shown = shown.filter { filter.matches($0, metadata($0.id), keywords: keywordChains) } }
        let stacked = items.map { (id: $0.id, stack: stack($0.id)) }
        if stacked.contains(where: { $0.stack != nil }) {
            let hidden = StackLayout.hidden(stacked)
            if !hidden.isEmpty { shown = shown.filter { !hidden.contains($0.id) } }
        }
        return shown
    }

    /// "2 of 3" for a photo in a stack.
    func stackPositions(_ items: [PhotoItem]) -> [URL: (index: Int, count: Int)] {
        StackLayout.positions(items.map { (id: $0.id, stack: stack($0.id)) })
    }

    /// Photos in the Quick Collection.
    func quickCount(_ items: [PhotoItem]) -> Int { items.filter { metadata($0.id).quick }.count }

    /// A Photoshop-mode document in the filmstrip: no rating, flag or label of its own.
    func showsDocument(named name: String) -> Bool {
        !isFiltering || filter.matches(LibraryMetadata(), kinds: [.document], names: [name])
    }

    // MARK: Loading

    /// Reads every photo's metadata from its sidecar now, and the XMP of the rest in the background.
    /// `source`: whose filter it is (nil: photos opened one by one or imported, which start with none).
    func load(_ items: [PhotoItem], source: String?) {
        Self.finishWrites()
        loadToken += 1; pendingSave = [:]
        own = [:]; xmp = [:]; stamps = [:]
        restoreFilter(for: source)
        readSidecars(items)
        readXMP(items.filter { !$0.isVirtualCopy && own[$0.id] == nil })
    }

    /// Adds photos to the ones loaded (Import's "Add to the photos already open"); the filter stays.
    func add(_ items: [PhotoItem]) {
        readSidecars(items)
        readXMP(items.filter { !$0.isVirtualCopy && own[$0.id] == nil }, fresh: false)
    }

    private func readSidecars(_ items: [PhotoItem]) {
        var names: [URL: Set<String>] = [:]
        for item in items {
            let dir = item.id.deletingLastPathComponent()
            if names[dir] == nil { names[dir] = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []) }
            // the sidecar's name looked up first; its URL only for the photos that have one
            guard names[dir]?.contains(item.id.lastPathComponent + Sidecar.suffix) == true else { continue }
            let file = Sidecar.url(for: item.id)
            stamps[item.id] = Self.modified(file)
            if let m = Sidecar.metadata(for: item.id) { own[item.id] = m }
        }
    }

    /// `fresh`: a new set of photos, so XMP still being read for the old set is dropped.
    private func readXMP(_ items: [PhotoItem], fresh: Bool = true) {
        guard !items.isEmpty else { return }
        if fresh { xmpToken += 1 }
        let token = xmpToken
        let list = items.map { ($0.id, $0.master, $0.companion) }
        Task.detached(priority: .utility) {
            var found: [URL: LibraryMetadata] = [:]
            for (id, master, companion) in list {
                if let m = LibraryMetadataXMP.read(master, companion: companion) { found[id] = m }
            }
            let result = found
            await MainActor.run {
                guard token == self.xmpToken, !result.isEmpty else { return }
                self.xmp.merge(result) { _, new in new }
            }
        }
    }

    /// Picks up metadata another program saved (photon-cli, an agent) and new virtual copies.
    /// The sidecars are looked at off the main thread (after the saves still going on), then
    /// `done` is called on it with whether anything changed.
    func refresh(_ items: [PhotoItem], done: @escaping @MainActor (Bool) -> Void) {
        let load = loadToken
        let known = items.map { ($0.id, stamps[$0.id]) }
        Self.writes.async {
            var found: [(URL, Date?, Date?, LibraryMetadata?)] = []
            for (id, stamp) in known {
                let now = Self.modified(Sidecar.url(for: id))
                guard now != stamp else { continue }
                found.append((id, stamp, now, now == nil ? nil : Sidecar.metadata(for: id)))
            }
            let result = found
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard load == self.loadToken, !result.isEmpty else { done(false); return }
                    var o = self.own
                    for (id, was, now, m) in result where self.stamps[id] == was && self.pendingSave[id] == nil {
                        self.stamps[id] = now
                        o[id] = m
                    }
                    let changed = o != self.own
                    if changed { self.own = o }
                    done(changed)
                }
            }
        }
    }

    /// Whether no change of this photo's is still being saved in the background.
    func isSaved(_ id: URL) -> Bool { pendingSave[id] == nil }

    /// Reads one photo's marks again, right after sync has written them.
    func reread(_ id: URL) {
        stamps[id] = Self.modified(Sidecar.url(for: id))
        let m = Sidecar.metadata(for: id)
        if own[id] != m { own[id] = m }
    }

    nonisolated private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    // MARK: Changes

    /// Applies one change to `items` (the selection) and saves it; returns the first one's new metadata.
    @discardableResult
    func apply(_ edit: LibraryEdit, to items: [PhotoItem]) -> (metadata: LibraryMetadata, failure: String?) {
        let after = edit.apply(toAll: items.map { metadata($0.id) })
        let failure = set(Array(zip(items, after)))
        return (after.first ?? LibraryMetadata(), failure)
    }

    /// Sets each photo's metadata as given (stacks give each member its own); returns a failure message.
    /// A change to many photos (a key on a big selection) is shown at once and saved in the
    /// background (`saveInBackground`); a failure there is reported through `reportFailure`.
    @discardableResult
    func set(_ list: [(PhotoItem, LibraryMetadata)]) -> String? {
        let changes = list.filter { $0.1 != metadata($0.0.id) }
        if changes.count >= Self.backgroundSaveCount {
            saveInBackground(changes)
            return nil
        }
        Self.finishWrites()                  // after any still being saved, in order
        var failure: String?
        for (item, m) in changes { if let f = store(m, for: item) { failure = failure ?? f } }
        return failure
    }

    // MARK: Saving many in the background

    /// From this many photos on, a change is saved off the main thread (each sidecar is a file
    /// read and written: about half a millisecond, so 500 photos held the main thread for 0.3 s).
    nonisolated static let backgroundSaveCount = 50
    /// Where they're saved, one change after another.
    nonisolated private static let writes = DispatchQueue(label: "com.ishansachdeva.photon.metadata-writes", qos: .userInitiated)

    /// Waits for the changes still being saved: before anything else writes a sidecar (so the
    /// last change wins, and no write reads a file another is about to replace), and at quit.
    nonisolated static func finishWrites() { writes.sync {} }

    /// Other writes to sidecars (many photos' settings), in turn with the marks'.
    nonisolated static func inOrder(_ body: @escaping @Sendable () -> Void) { writes.async(execute: body) }

    /// Told about a save that failed in the background (the window shows it as an alert).
    @ObservationIgnored var reportFailure: ((String) -> Void)?
    /// The latest background save of each photo: an older one finishing doesn't undo a newer change.
    @ObservationIgnored private var pendingSave: [URL: Int] = [:]
    @ObservationIgnored private var saveToken = 0
    /// Bumped when another set of photos loads: saves for the last set don't touch it.
    @ObservationIgnored private var loadToken = 0

    /// Shows the change now (one change of `own`, not one per photo: each change of it is compared
    /// whole by Observation, and redraws what shows it), and saves it in the background exactly as
    /// `store` would, then keeps what was saved.
    private func saveInBackground(_ changes: [(PhotoItem, LibraryMetadata)]) {
        saveToken += 1
        let token = saveToken, load = loadToken
        let before = changes.map { own[$0.0.id] }
        let facesWere = Dictionary(changes.map { ($0.0.id, metadata($0.0.id).faces) }, uniquingKeysWith: { a, _ in a })
        var o = own
        for (item, m) in changes { o[item.id] = m; pendingSave[item.id] = token }
        own = o
        struct Job: Sendable { let id: URL; let master: URL; let isCopy: Bool; let m: LibraryMetadata; let xmp: LibraryMetadata?; let faces: Bool }
        let jobs = changes.map { Job(id: $0.0.id, master: $0.0.master, isCopy: $0.0.isVirtualCopy, m: $0.1, xmp: xmp[$0.0.id], faces: facesWere[$0.0.id] != $0.1.faces) }
        Self.writes.async {
            struct Done: Sendable { let job: Job; let keep: LibraryMetadata?; let xmpWritten: Bool; let saved: Bool; let stamp: Date? }
            var done: [Done] = []
            var failure: String?
            for job in jobs {
                var xmpWritten = false
                if !job.isCopy {
                    do { xmpWritten = try LibraryMetadataXMP.write(job.m, toSidecarOf: job.master, facesChanged: job.faces) } catch {
                        failure = failure ?? "\(job.master.deletingPathExtension().lastPathComponent).xmp couldn't be updated with the rating, label and location."
                    }
                }
                let xmpNow = xmpWritten ? job.m : job.xmp
                let keep: LibraryMetadata? = job.m.isEmpty && (xmpNow?.isEmpty ?? true) ? nil : job.m
                var saved = true
                do { try Sidecar.saveMetadata(keep, for: job.id) } catch { saved = false; failure = failure ?? error.localizedDescription }
                done.append(Done(job: job, keep: keep, xmpWritten: xmpWritten, saved: saved, stamp: saved ? Self.modified(Sidecar.url(for: job.id)) : nil))
            }
            let result = done, failed = failure
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let failed { self.reportFailure?(failed) }           // also when other photos are open by now
                    guard load == self.loadToken else { return }
                    var o = self.own, x = self.xmp
                    for (i, d) in result.enumerated() where self.pendingSave[d.job.id] == token {
                        self.pendingSave[d.job.id] = nil
                        if d.xmpWritten { x[d.job.id] = d.job.m }
                        // as `store`: what was saved, or (it couldn't be) what was there before
                        o[d.job.id] = d.saved ? d.keep : before[i]
                        if d.saved { self.stamps[d.job.id] = d.stamp }
                    }
                    if x != self.xmp { self.xmp = x }
                    if o != self.own { self.own = o }
                }
            }
        }
    }

    /// Saves one photo's metadata. A RAW whose `.xmp` sidecar exists gets the rating, label
    /// and location there too. Back to nothing with nothing in the XMP, the `metadata` object goes; otherwise
    /// it's kept, so a rating cleared in Photon stays cleared over the XMP's.
    private func store(_ m: LibraryMetadata, for item: PhotoItem) -> String? {
        let id = item.id
        guard m != metadata(id) else { return nil }
        var failure: String?
        if !item.isVirtualCopy {
            do {
                if try LibraryMetadataXMP.write(m, toSidecarOf: item.master, facesChanged: metadata(id).faces != m.faces) { xmp[id] = m }
            } catch {
                failure = "\(item.master.deletingPathExtension().lastPathComponent).xmp couldn't be updated with the rating, label and location."
            }
        }
        let keep: LibraryMetadata? = m.isEmpty && (xmp[id]?.isEmpty ?? true) ? nil : m
        do {
            try Sidecar.saveMetadata(keep, for: id)
        } catch {
            return error.localizedDescription
        }
        own[id] = keep
        stamps[id] = Self.modified(Sidecar.url(for: id))
        return failure
    }

    /// `seconds`: how long it stays (longer for warnings people need to read).
    func showToast(_ text: String, seconds: Double = 1.3) {
        let t = Toast(text: text)
        toast = t
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            if self?.toast == t { self?.toast = nil }
        }
    }

    // MARK: Filter

    func updateFilter(_ body: (inout LibraryFilter) -> Void) {
        var f = filter
        body(&f)
        guard f != filter else { return }
        filter = f
        if f.hasCriteria { filtersEnabled = true }
        saveFilter()
    }

    func setFiltersEnabled(_ on: Bool) {
        guard on != filtersEnabled else { return }
        filtersEnabled = on
        saveFilter()
    }

    func clearFilter() {
        filter = LibraryFilter()
        saveFilter()
    }

    /// The filter is remembered per folder and per collection, like Lightroom's per-source filter.
    private struct Saved: Codable { var filter: LibraryFilter; var enabled: Bool }

    private func restoreFilter(for source: String?) {
        folderKey = source.map { "libraryFilter." + $0 }
        let saved = folderKey.flatMap { UserDefaults.standard.data(forKey: $0) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        filter = saved?.filter ?? LibraryFilter()
        filtersEnabled = saved?.enabled ?? true
    }

    private func saveFilter() {
        guard let key = folderKey else { return }
        if !filter.hasCriteria && filtersEnabled {
            UserDefaults.standard.removeObject(forKey: key)
        } else if let d = try? JSONEncoder().encode(Saved(filter: filter, enabled: filtersEnabled)) {
            UserDefaults.standard.set(d, forKey: key)
        }
    }
}
