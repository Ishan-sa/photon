import AppKit
import PhotonCore

/// Lightroom's Library behaviour on the library model: ratings, flags and labels on the selected
/// photos, and the filtered filmstrip that navigation moves through.
extension LibraryModel {
    /// The photos the filmstrip shows: all of them, or those the Library Filter lets through.
    var visibleItems: [PhotoItem] {
        // read what the list depends on first, so views keep being told when it changes
        _ = items.count; _ = librarySort; _ = userOrder.count
        catalog.touchVisibleInputs()
        if let m = visibleMemo, m.model == listRevision, m.catalog == catalog.revision { return m.items }
        let shown = arranged(catalog.visible(items))
        visibleMemo = (listRevision, catalog.revision, shown)
        return shown
    }

    func metadata(_ id: URL) -> LibraryMetadata { catalog.metadata(id) }

    /// Photos in the Quick Collection, worked out once per change of the photos or their metadata
    /// (the Catalog panel asks on each update).
    var quickCount: Int {
        _ = items.count
        catalog.touchVisibleInputs()
        if let m = quickMemo, m.items == itemsRevision, m.catalog == catalog.revision { return m.count }
        let n = catalog.quickCount(items)
        quickMemo = (itemsRevision, catalog.revision, n)
        return n
    }

    /// "2 of 3" for each photo in a stack, worked out once per change of the photos or their metadata.
    var stackPositions: [URL: (index: Int, count: Int)] {
        _ = items.count
        catalog.touchVisibleInputs()
        if let m = stackMemo, m.model == itemsRevision, m.catalog == catalog.revision { return m.positions }
        let p = catalog.stackPositions(items)
        stackMemo = (itemsRevision, catalog.revision, p)
        return p
    }

    /// What a rating, flag or label key acts on: the selected photos the filter shows, else the current one.
    var libraryTargets: [PhotoItem] {
        let shown = visibleItems
        let selected = shown.filter { selection.contains($0.id) }
        if !selected.isEmpty { return selected }
        return shown.filter { $0.id == currentID }
    }

    /// A rating, flag or label change on the selected photos, with Lightroom's message on the
    /// canvas. `advance` (⇧ or Caps Lock) moves on to the next photo the filter shows.
    func applyLibrary(_ edit: LibraryEdit, advance: Bool = false) {
        guard isolatedPhoto == nil else { return }
        let targets = libraryTargets
        guard !targets.isEmpty else { NSSound.beep(); return }
        let order = visibleItems.map(\.id)
        let after = edit.apply(toAll: targets.map { metadata($0.id) })
        if let failure = changeMarks(Array(zip(targets, after)), name: edit.name) { alert = failure }
        catalog.showToast(edit.message(result: after[0], count: targets.count))
        if advance, let cur = currentID, let i = order.firstIndex(of: cur) {
            let now = Set(visibleItems.map(\.id))
            if let next = order[(i + 1)...].first(where: now.contains) { select(next); return }
        }
        keepCurrentVisible(order: order)
    }

    /// After the filter or a photo's metadata changed: hidden photos leave the selection, and if
    /// the current one is hidden the next shown photo (or the one before) takes its place. With no
    /// current photo (the filter showed none), the first shown one becomes current.
    func keepCurrentVisible(order: [URL]? = nil) {
        let shown = visibleItems.map(\.id)
        let set = Set(shown)
        let kept = selection.filter(set.contains)
        if kept != selection { selection = kept }
        guard let cur = currentID else {
            if let first = shown.first { select(first) }          // the filter showed nothing before
            return
        }
        guard !set.contains(cur) else { return }
        let all = order ?? items.map(\.id)
        let next: URL? = all.firstIndex(of: cur).flatMap { i in
            all[(i + 1)...].first(where: set.contains) ?? all[..<i].reversed().first(where: set.contains)
        } ?? shown.first
        if let next { select(next) } else { selection = []; select(nil) }
    }

    // MARK: Filter

    func updateFilter(_ body: (inout LibraryFilter) -> Void) {
        catalog.updateFilter(body)
        keepCurrentVisible()
    }

    /// ⌘L: Library ▸ Enable Filters.
    func toggleFilters() {
        catalog.setFiltersEnabled(!catalog.filtersEnabled)
        keepCurrentVisible()
    }

    func clearFilter() {
        catalog.clearFilter()
        keepCurrentVisible()
    }

    /// Edit ▸ Select by Flag / Rating / Label: the shown photos that match.
    func selectWhere(_ match: (LibraryMetadata) -> Bool) {
        let ids = visibleItems.filter { match(metadata($0.id)) }.map(\.id)
        guard let first = ids.first else { NSSound.beep(); return }
        if let cur = currentID, ids.contains(cur) { selection = Set(ids); return }
        select(first)
        selection = Set(ids)
    }

    /// File ▸ Export Picks: selects the picks the filter shows and opens Export for them.
    func exportPicks() {
        let picks = visibleItems.filter { metadata($0.id).flag == .pick }.map(\.id)
        guard !picks.isEmpty else { alert = "No photos are flagged as picks."; return }
        selectWhere { $0.flag == .pick }
        catalog.exportSelected = true
        exportSheet = true
    }

    /// Export's "All": the photos the filter shows (Lightroom never exports ones it hides).
    var exportAll: [PhotoItem] { catalog.isFiltering || catalog.showingQuickCollection || catalog.collectionFilter != nil ? visibleItems : items }

    // MARK: Disk

    /// Folder opened: read the metadata and the folder's saved filter.
    func loadLibraryMetadata() {
        guard isolatedPhoto == nil, let folder else { return }
        catalog.reportFailure = { [weak self] in self?.alert = $0 }
        // a collection's own, the folder's, or none: a photo opened by itself always shows
        let source = collections.active.map { "collection." + $0.uuidString } ?? (openedPhotos == nil ? folder.standardizedFileURL.path : nil)
        catalog.load(items, source: source)
    }

    /// Something changed on disk (photon-cli, an agent, another app).
    func reloadLibraryMetadata() {
        guard isolatedPhoto == nil else { return }
        catalog.refresh(items) { [weak self] changed in
            guard changed, let self else { return }
            // the photo under a slider being dragged stays until it's let go
            if self.isChanging { self.afterGesture.append { [weak self] in self?.keepCurrentVisible() } } else { self.keepCurrentVisible() }
        }
    }
}
