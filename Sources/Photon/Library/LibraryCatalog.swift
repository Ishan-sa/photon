import Foundation
import Observation
import PhotonCore

/// Lightroom mode's library side: each photo's rating, flag and colour label, and the Library
/// Filter over the filmstrip. Photon's own metadata lives in the sidecars' `metadata` object;
/// photos without any show what their XMP says (a `.xmp` next to a RAW, or XMP in the file).
@MainActor @Observable
final class LibraryCatalog {
    /// What Photon saved, by item id (photo or virtual copy).
    private(set) var own: [URL: LibraryMetadata] = [:] { didSet { revision &+= 1 } }
    /// Rating and label from XMP, for photos Photon has saved nothing for.
    private(set) var xmp: [URL: LibraryMetadata] = [:] { didSet { revision &+= 1 } }
    private(set) var filter = LibraryFilter() { didSet { revision &+= 1 } }
    private(set) var filtersEnabled = true { didSet { revision &+= 1 } }
    /// The message on the canvas after a rating, flag or label change ("Rating set to 3 stars").
    private(set) var toast: Toast?
    /// Bumped when anything `visible(_:)` reads changes (the model's memo of the shown photos).
    @ObservationIgnored private(set) var revision = 0

    /// Reads what `visible(_:)` depends on, so a view that got the shown photos from the memo is
    /// still told when they change.
    func touchVisibleInputs() {
        _ = own.count; _ = xmp.count; _ = filter; _ = filtersEnabled; _ = showingQuickCollection
    }

    /// Bumped by ⌘F to put the cursor in the filter's file name field.
    var focusSearch = 0
    /// ⌘B: the filmstrip and grid show only the Quick Collection.
    var showingQuickCollection = false { didSet { revision &+= 1 } }
    /// Set by Export Picks so the Export sheet starts on the selected photos even when there's one.
    @ObservationIgnored var exportSelected = false

    func takeExportSelected() -> Bool { defer { exportSelected = false }; return exportSelected }

    struct Toast: Equatable { let id = UUID(); let text: String }

    /// Each sidecar's modification time when its metadata was last read or written.
    @ObservationIgnored private var stamps: [URL: Date] = [:]
    @ObservationIgnored private var folderKey: String?
    @ObservationIgnored private var xmpToken = 0

    func metadata(_ id: URL) -> LibraryMetadata { own[id] ?? xmp[id] ?? LibraryMetadata() }

    /// True when the filter is on and has something to filter by.
    var isFiltering: Bool { filtersEnabled && filter.hasCriteria }

    /// What the filmstrip and grid show: the Quick Collection (⌘B) or every photo, through the
    /// filter, with collapsed stacks down to their top photo.
    func visible(_ items: [PhotoItem]) -> [PhotoItem] {
        var shown = items
        if showingQuickCollection { shown = shown.filter { metadata($0.id).quick } }
        if isFiltering { shown = shown.filter { filter.matches($0, metadata($0.id)) } }
        let stacked = items.map { (id: $0.id, stack: metadata($0.id).stack) }
        if stacked.contains(where: { $0.stack != nil }) {
            let hidden = StackLayout.hidden(stacked)
            if !hidden.isEmpty { shown = shown.filter { !hidden.contains($0.id) } }
        }
        return shown
    }

    /// "2 of 3" for a photo in a stack.
    func stackPositions(_ items: [PhotoItem]) -> [URL: (index: Int, count: Int)] {
        StackLayout.positions(items.map { (id: $0.id, stack: metadata($0.id).stack) })
    }

    /// Photos in the Quick Collection.
    func quickCount(_ items: [PhotoItem]) -> Int { items.filter { metadata($0.id).quick }.count }

    /// A Photoshop-mode document in the filmstrip: no rating, flag or label of its own.
    func showsDocument(named name: String) -> Bool {
        !isFiltering || filter.matches(LibraryMetadata(), kinds: [.document], names: [name])
    }

    // MARK: Loading

    /// Reads every photo's metadata from its sidecar now, and the XMP of the rest in the background.
    func load(_ items: [PhotoItem], folder: URL) {
        own = [:]; xmp = [:]; stamps = [:]
        restoreFilter(for: folder)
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
            let file = Sidecar.url(for: item.id)
            guard names[dir]?.contains(file.lastPathComponent) == true else { continue }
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
    /// Returns true when anything changed.
    @discardableResult
    func refresh(_ items: [PhotoItem]) -> Bool {
        var changed = false
        for item in items {
            let file = Sidecar.url(for: item.id)
            let now = Self.modified(file)
            guard now != stamps[item.id] else { continue }
            stamps[item.id] = now
            let m = now == nil ? nil : Sidecar.metadata(for: item.id)
            if own[item.id] != m { own[item.id] = m; changed = true }
        }
        return changed
    }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    // MARK: Changes

    /// Applies one change to `items` (the selection) and saves it; returns the first one's new metadata.
    @discardableResult
    func apply(_ edit: LibraryEdit, to items: [PhotoItem]) -> (metadata: LibraryMetadata, failure: String?) {
        let after = edit.apply(toAll: items.map { metadata($0.id) })
        var failure: String?
        for (item, m) in zip(items, after) {
            if let f = store(m, for: item) { failure = failure ?? f }
        }
        return (after.first ?? LibraryMetadata(), failure)
    }

    /// Sets each photo's metadata as given (stacks give each member its own); returns a failure message.
    @discardableResult
    func set(_ list: [(PhotoItem, LibraryMetadata)]) -> String? {
        var failure: String?
        for (item, m) in list { if let f = store(m, for: item) { failure = failure ?? f } }
        return failure
    }

    /// Saves one photo's metadata. A RAW whose `.xmp` sidecar exists gets the rating and label
    /// there too. Back to nothing with nothing in the XMP, the `metadata` object goes; otherwise
    /// it's kept, so a rating cleared in Photon stays cleared over the XMP's.
    private func store(_ m: LibraryMetadata, for item: PhotoItem) -> String? {
        let id = item.id
        guard m != metadata(id) else { return nil }
        var failure: String?
        if !item.isVirtualCopy {
            do {
                if try LibraryMetadataXMP.write(m, toSidecarOf: item.master) { xmp[id] = m }
            } catch {
                failure = "\(item.master.deletingPathExtension().lastPathComponent).xmp couldn't be updated with the rating and label."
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

    /// The filter is remembered per folder, like Lightroom's per-source filter.
    private struct Saved: Codable { var filter: LibraryFilter; var enabled: Bool }

    private func restoreFilter(for folder: URL) {
        folderKey = "libraryFilter." + folder.standardizedFileURL.path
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
