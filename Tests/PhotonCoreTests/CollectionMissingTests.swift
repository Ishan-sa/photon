import Foundation
import Testing
@testable import PhotonCore

/// Photos moved in the Finder: found missing, located, with the ones that moved along.
@Suite struct CollectionMissingTests {
    private func setUp() throws -> (URL, [URL], CollectionLibrary, UUID) {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)")
        let shoot = d.appendingPathComponent("2026/Shoot"), other = d.appendingPathComponent("2026/Other")
        for f in [shoot, other] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
        let photos = [shoot.appendingPathComponent("a.jpg"), shoot.appendingPathComponent("b.jpg"), other.appendingPathComponent("a.jpg")]
        for p in photos { try Data([1]).write(to: p) }
        let copy = VirtualCopy.id(for: photos[0], index: 1)
        try Sidecar.save(EditSettings(), for: copy)
        var lib = CollectionLibrary()
        let id = try lib.create("C", kind: .collection, photos: photos + [copy])
        return (d, photos, lib, id)
    }

    @Test func movedPhotosAreMissingUntilLocated() throws {
        let (d, photos, start, id) = try setUp()
        defer { try? FileManager.default.removeItem(at: d) }
        var lib = start
        #expect(lib.missing().isEmpty)
        try FileManager.default.moveItem(at: d.appendingPathComponent("2026"), to: d.appendingPathComponent("Archive"))
        #expect(lib.missing()[id]?.count == 4)
        // one photo shown: all that moved with it are found, the virtual copy too
        #expect(lib.locate(CollectionLibrary.key(photos[1]), at: d.appendingPathComponent("Archive/Shoot/b.jpg")) == 4)
        #expect(lib.missing().isEmpty)
        #expect(lib[id]?.photos.map { ($0 as NSString).lastPathComponent } == ["a.jpg", "b.jpg", "a.jpg", "a.jpg.copy-1"], "in the same order")
        #expect(SmartCatalog.items(of: lib[id]!).count == 4)
        #expect(lib.catalogFolders.contains { $0.hasSuffix("Archive/Shoot") })
    }

    @Test func aFolderIsLookedThrough() throws {
        let (d, photos, start, id) = try setUp()
        defer { try? FileManager.default.removeItem(at: d) }
        var lib = start
        let new = d.appendingPathComponent("New/Deep"), decoy = d.appendingPathComponent("New/Other")
        for f in [new, decoy] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
        // only Shoot's photos moved; Other's is still there, and another a.jpg is in the way
        for p in photos.prefix(2) { try FileManager.default.moveItem(at: p, to: new.appendingPathComponent(p.lastPathComponent)) }
        try FileManager.default.moveItem(at: Sidecar.url(for: VirtualCopy.id(for: photos[0], index: 1)), to: new.appendingPathComponent("a.jpg.copy-1.photon.json"))
        #expect(lib.missing()[id]?.count == 3)
        #expect(lib.locate(CollectionLibrary.key(photos[1]), at: d.appendingPathComponent("New")) == 3)
        #expect(lib[id]?.photos[2] == CollectionLibrary.key(photos[2]), "a photo that isn't missing stays")
        #expect(lib.missing().isEmpty)
        #expect(lib.locate(CollectionLibrary.key(photos[1]), at: d.appendingPathComponent("nowhere")) == 0)
    }

    @Test func sameNamesElsewhereArentTaken() throws {
        let (d, photos, start, _) = try setUp()
        defer { try? FileManager.default.removeItem(at: d) }
        var lib = start
        // both folders' a.jpg go; one is found: the other isn't guessed from its name
        let here = d.appendingPathComponent("Here")
        try FileManager.default.createDirectory(at: here, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: photos[1], to: here.appendingPathComponent("b.jpg"))
        try FileManager.default.removeItem(at: photos[2])
        try Data([9]).write(to: here.appendingPathComponent("a.jpg"))
        #expect(lib.locate(CollectionLibrary.key(photos[1]), at: here) == 1)
        #expect(lib.missing().values.first?.count == 1)
    }

    @Test func theMissingCanGo() throws {
        let (d, photos, start, id) = try setUp()
        defer { try? FileManager.default.removeItem(at: d) }
        var lib = start
        try FileManager.default.removeItem(at: photos[0])
        #expect(lib.missing()[id]?.count == 2, "the photo, and its virtual copy")
        #expect(lib.removeMissing(from: id) == 2 && lib[id]?.photos.count == 2)
    }
}
