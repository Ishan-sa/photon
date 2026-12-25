import Foundation
import PhotonCore

/// Lightroom's View ▸ Sort and its Custom Order ("User Order"): drag photos in the Grid or the
/// filmstrip to put them in your own order. Sort and order are kept per folder (or per set of
/// photos opened together) in Photon's library file, shared with photon-cli.
extension LibraryModel {
    /// The open source's key in the order store.
    var sortKey: String? {
        if let id = collections.active { return CollectionStore.orderKey(id) }
        if let p = openedPhotos { return LibraryOrderStore.key(photos: p) }
        return folder.map { LibraryOrderStore.key(folder: $0) }
    }

    /// Reads the source's sort and User Order (after opening or adding photos).
    func loadSort() {
        guard let key = sortKey else { return }
        librarySort = orderStore.sort(key) ?? LibrarySort()
        userOrder = orderStore.order(key)
    }

    /// View ▸ Sort: a criterion, or the direction.
    func setSort(_ criterion: LibrarySortCriterion? = nil, ascending: Bool? = nil) {
        var s = librarySort
        if let criterion { s.criterion = criterion }
        if let ascending { s.ascending = ascending }
        guard s != librarySort else { return }
        librarySort = s
        if let key = sortKey { try? orderStore.setSort(s, for: key) }
    }

    /// Photos in the sort's order (the filter's result, or any list of open photos).
    func sorted(_ list: [PhotoItem]) -> [PhotoItem] {
        if librarySort == LibrarySort() { return list }           // File Name, A–Z: as listed
        let byTime = librarySort.criterion == .captureTime
        // the marks only when the sort is by one (each is a look-up by the photo's URL)
        let byMarks = [.rating, .pick, .labelText, .labelColor].contains(librarySort.criterion)
        let entries = list.map { it -> LibrarySort.Entry in
            var date: Date?
            if byTime {
                if let d = captureDates[it.master] { date = d } else {
                    date = PhotoImporter.captureDate(it.companion ?? it.master)
                    captureDates[it.master] = .some(date)
                }
            }
            return LibrarySort.Entry(id: it.id, master: it.master, copyIndex: it.copyIndex, captureDate: date,
                                     metadata: byMarks ? metadata(it.id) : LibraryMetadata())
        }
        return librarySort.order(entries, userOrder: userOrder).map { list[$0] }
    }

    /// A drag in the Grid or filmstrip: the dragged photos (the selection, when the dragged one is
    /// in it) go just before `target` (nil: the end), and the sort becomes User Order (Lightroom).
    func moveInUserOrder(_ dragged: URL, before target: URL?) {
        let shown = visibleItems.map(\.id)
        // ids by path: the drop's URL, and the order read back from the library file, may be
        // spelled differently from the scanned ones (/tmp vs /private/tmp)
        guard let dragged = shown.first(where: { LibrarySort.same($0, dragged) }) else { return }
        let target = target.flatMap { t in shown.first { LibrarySort.same($0, t) } }
        if target == dragged { return }
        let moving = selection.contains(dragged) ? shown.filter { selection.contains($0) } : [dragged]
        if let t = target, moving.contains(t) { return }
        userOrder = order(moving: moving, before: target, shown: shown)
        if let key = sortKey { try? orderStore.setOrder(userOrder, for: key) }
        setSort(.userOrder, ascending: true)
    }

    /// A drop into a gap of the Grid or filmstrip (0: before the first photo shown, the count:
    /// after the last), where the insertion bar was: the dragged photos (the selection, when the
    /// dragged one is in it) go there in their order, and the sort becomes User Order — also when
    /// the photo lands where it was, and from any other sort, as Lightroom does.
    func dropInUserOrder(_ dragged: URL, gap: Int) {
        let shown = visibleItems.map(\.id)
        guard let dragged = shown.first(where: { LibrarySort.same($0, dragged) }) else { return }
        let moving = selection.contains(dragged) ? shown.filter { selection.contains($0) } : [dragged]
        // between photos of its own open stack: a new place in the stack, whatever the sort
        if moving.count == 1, dropInStack(dragged, gap: gap, shown: shown) { return }
        let target = LibraryDropSpot.target(gap: gap, shown: shown, moving: moving)
        userOrder = order(moving: moving, before: target, shown: shown)
        if let key = sortKey { try? orderStore.setOrder(userOrder, for: key) }
        setSort(.userOrder, ascending: true)
    }

    /// Photos as the Grid and filmstrip have them: in the sort's order, each stack's together under its top photo.
    func arranged(_ list: [PhotoItem]) -> [PhotoItem] {
        let sorted = sorted(list), stacks = sorted.map { (id: $0.id, stack: catalog.stack($0.id)) }
        guard stacks.contains(where: { $0.stack != nil }) else { return sorted }
        let by = Dictionary(sorted.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return StackLayout.together(stacks).compactMap { by[$0] }
    }

    /// Every photo's order after the drag. What the filter hides stays where it is among the others; a
    /// collapsed stack moves whole, with the photos folded under its top.
    private func order(moving: [URL], before target: URL?, shown: [URL]) -> [URL] {
        let top = Set(moving), visible = Set(shown)
        let folded = Set(items.compactMap { top.contains($0.id) ? stack($0.id).flatMap { $0.collapsed ? $0.id : nil } : nil })
        let now = arranged(items).map(\.id)
        let all = folded.isEmpty ? moving : now.filter { id in
            top.contains(id) || (!visible.contains(id) && stack(id).map { folded.contains($0.id) } ?? false)
        }
        return LibrarySort.userOrder(moving: all, before: target, shown: shown, order: now, all: userOrder)
    }
}
