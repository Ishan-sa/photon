import Foundation
import PhotonCore

/// Lightroom's View ▸ Sort and its Custom Order ("User Order"): drag photos in the Grid or the
/// filmstrip to put them in your own order. Sort and order are kept per folder (or per set of
/// photos opened together) in Photon's library file, shared with photon-cli.
extension LibraryModel {
    /// The open source's key in the order store.
    var sortKey: String? {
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
        if librarySort.criterion == .captureTime {
            for it in list where captureDates[it.master] == nil {
                captureDates[it.master] = .some(PhotoImporter.captureDate(it.companion ?? it.master))
            }
        }
        let byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let entries = list.map { LibrarySort.Entry(id: $0.id, master: $0.master, copyIndex: $0.copyIndex,
                                                   captureDate: captureDates[$0.master] ?? nil, metadata: metadata($0.id)) }
        return librarySort.sorted(entries, userOrder: userOrder).compactMap { byID[$0.id] }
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
        // the photos the filter hides keep their places after the shown ones
        userOrder = LibrarySort.userOrder(moving: moving, before: target, shown: shown, saved: userOrder, all: items.map(\.id))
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
        let target = LibraryDropSpot.target(gap: gap, shown: shown, moving: moving)
        userOrder = LibrarySort.userOrder(moving: moving, before: target, shown: shown, saved: userOrder, all: items.map(\.id))
        if let key = sortKey { try? orderStore.setOrder(userOrder, for: key) }
        setSort(.userOrder, ascending: true)
    }
}
