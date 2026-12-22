import Foundation
import Testing
@testable import PhotonCore

/// The User Order a Grid / filmstrip drag saves (LibraryModel.moveInUserOrder).
struct LibraryUserOrderTests {
    let ids = ["a", "b", "c", "d", "e"].map { URL(fileURLWithPath: "/private/tmp/shoot/\($0).jpg") }
    func names(_ u: [URL]) -> [String] { u.map(\.lastPathComponent) }

    @Test func photosTheFilterHidesStayWhereTheyAre() {
        let shown = [ids[0], ids[1], ids[3]]                       // c and e hidden by the filter
        let order = [ids[4], ids[0], ids[2], ids[1], ids[3]]
        var out = LibrarySort.userOrder(moving: [ids[3]], before: ids[0], shown: shown, order: order, all: ids)
        #expect(names(out) == ["e.jpg", "d.jpg", "a.jpg", "c.jpg", "b.jpg"])
        // to the end: after the last one shown
        out = LibrarySort.userOrder(moving: [ids[0]], before: nil, shown: [ids[0], ids[2]], order: order, all: ids)
        #expect(names(out) == ["e.jpg", "c.jpg", "a.jpg", "b.jpg", "d.jpg"])
        // several, in their order; photos the order doesn't know yet come after it
        out = LibrarySort.userOrder(moving: [ids[1], ids[0]], before: ids[3], shown: [ids[0], ids[1], ids[3]], order: [ids[0], ids[1], ids[3]], all: ids)
        #expect(names(out) == ["a.jpg", "b.jpg", "d.jpg", "c.jpg", "e.jpg"])
        // shown by another sort (name, descending): that order, the hidden ones where they were in it
        out = LibrarySort.userOrder(moving: [ids[0]], before: ids[4], shown: [ids[4], ids[2], ids[0]], order: ids.reversed(), all: ids)
        #expect(names(out) == ["a.jpg", "e.jpg", "d.jpg", "c.jpg", "b.jpg"])
    }

    /// The order read back from user-order.json has standardized paths (/tmp/…, not /private/tmp/…);
    /// a second drag mustn't list every photo twice.
    @Test func aSecondDragAfterReloadListsEachPhotoOnce() throws {
        // a real folder under /private (the temporary folder, symlinks resolved), as the scanner sees it
        let tmp = FileManager.default.temporaryDirectory.standardizedFileURL.path      // /var/folders/…
        let dir = URL(fileURLWithPath: (tmp.hasPrefix("/private/") ? "" : "/private") + tmp, isDirectory: true)
            .appendingPathComponent("order-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let shoot = dir.appendingPathComponent("shoot", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        let ids = ["a", "b", "c", "d", "e"].map { shoot.appendingPathComponent("\($0).jpg") }
        for u in ids { try Data([0]).write(to: u) }
        #expect(ids[0].path.hasPrefix("/private/"))
        let store = LibraryOrderStore(folder: dir.appendingPathComponent("lib", isDirectory: true))
        let key = LibraryOrderStore.key(folder: shoot)
        let first = LibrarySort.userOrder(moving: [ids[4]], before: ids[1], shown: ids, order: ids, all: ids)
        try store.setOrder(first, for: key)
        let reread = store.order(key)
        #expect(reread != first)                                   // spelled differently…
        #expect(zip(reread, first).allSatisfy { LibrarySort.same($0, $1) })   // …the same photos
        let shown = LibrarySort(.userOrder, ascending: true)
            .sorted(ids.map { LibrarySort.Entry(id: $0, master: $0) }, userOrder: reread).map(\.id)
        #expect(names(shown) == ["a.jpg", "e.jpg", "b.jpg", "c.jpg", "d.jpg"])
        let second = LibrarySort.userOrder(moving: [ids[0]], before: nil, shown: shown, order: reread, all: ids)
        #expect(second.count == 5)
        #expect(names(second) == ["e.jpg", "b.jpg", "c.jpg", "d.jpg", "a.jpg"])
    }
}
