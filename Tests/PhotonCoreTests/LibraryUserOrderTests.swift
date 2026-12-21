import Foundation
import Testing
@testable import PhotonCore

/// The User Order a Grid / filmstrip drag saves (LibraryModel.moveInUserOrder).
struct LibraryUserOrderTests {
    let ids = ["a", "b", "c", "d", "e"].map { URL(fileURLWithPath: "/private/tmp/shoot/\($0).jpg") }
    func names(_ u: [URL]) -> [String] { u.map(\.lastPathComponent) }

    @Test func hiddenPhotosKeepTheirSavedPlacesAfterTheShownOnes() {
        let shown = [ids[0], ids[1], ids[3]]                       // c and e hidden by the filter
        let saved = [ids[4], ids[0], ids[2], ids[1], ids[3]]
        let out = LibrarySort.userOrder(moving: [ids[3]], before: ids[0], shown: shown, saved: saved, all: ids)
        #expect(names(out) == ["d.jpg", "a.jpg", "b.jpg", "e.jpg", "c.jpg"])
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
        let first = LibrarySort.userOrder(moving: [ids[4]], before: ids[1], shown: ids, saved: [], all: ids)
        try store.setOrder(first, for: key)
        let reread = store.order(key)
        #expect(reread != first)                                   // spelled differently…
        #expect(zip(reread, first).allSatisfy { LibrarySort.same($0, $1) })   // …the same photos
        let shown = LibrarySort(.userOrder, ascending: true)
            .sorted(ids.map { LibrarySort.Entry(id: $0, master: $0) }, userOrder: reread).map(\.id)
        #expect(names(shown) == ["a.jpg", "e.jpg", "b.jpg", "c.jpg", "d.jpg"])
        let second = LibrarySort.userOrder(moving: [ids[0]], before: nil, shown: shown, saved: reread, all: ids)
        #expect(second.count == 5)
        #expect(names(second) == ["e.jpg", "b.jpg", "c.jpg", "d.jpg", "a.jpg"])
    }
}
