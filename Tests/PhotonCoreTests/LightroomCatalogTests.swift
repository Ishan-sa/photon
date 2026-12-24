import Foundation
import SQLite3
import Testing
@testable import PhotonCore

/// Reading a Lightroom Classic catalog: from a copy, whatever tables it has, with everything it says.
@Suite struct LightroomCatalogTests {
    private func dir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("lrcat-test-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u.standardizedFileURL
    }

    @Test func readsPhotosFoldersAndMarks() throws {
        let d = dir()
        let c = try LightroomSampleCatalog(d.appendingPathComponent("Test.lrcat"))
        let root = try c.root(d), sub = try c.folder(root, "2026/May/")
        let a = try c.photo(sub, "a.ARW", rating: 4, pick: 1, label: "Red")
        let copy = try c.photo(sub, "a.ARW", rating: 2, pick: -1, copyOf: a, copyName: "Warm")
        try c.gps(a, 49.25, -123.1)
        try c.iptc(a, caption: "A caption", copyright: "© Someone")
        try c.snapshot(a, "Before", develop: "Exposure2012 = 1")
        try c.snapshot(a, "Plain", develop: "Exposure2012 = 2", compressed: false)
        try c.stack([copy, a], collapsed: true)
        c.close()
        let r = try LightroomCatalog(c.url)
        #expect(r.version == "14")
        #expect(r.photos.count == 2)
        let p = r.photos[0], v = r.photos[1]
        #expect(p.name == "a.ARW" && p.folder == "2026/May/" && p.rating == 4 && p.pick == 1 && p.label == "Red" && p.format == "RAW" && p.master == nil)
        #expect(v.master == p.id && v.copyName == "Warm" && v.pick == -1 && v.rating == 2)
        #expect(r.folder(of: r.roots[0])?.path == d.path)
        #expect(r.locations[p.id]?.latitude == 49.25)
        #expect(r.captions[p.id]?.caption == "A caption" && r.captions[p.id]?.copyright == "© Someone")
        #expect(r.snapshots(p).map(\.name) == ["Before", "Plain"])
        #expect(r.snapshots(p).map(\.text) == ["s = { Exposure2012 = 1 }", "s = { Exposure2012 = 2 }"])
        #expect(r.stacks.count == 1 && r.stacks[0].photos == [v.id, p.id] && r.stacks[0].collapsed)
        #expect(r.develop(p)?.text.contains("Sharpness = 40") == true && r.develop(p)?.adjusted == nil)
    }

    @Test func readsCollectionsAndKeywords() throws {
        let d = dir()
        let c = try LightroomSampleCatalog(d.appendingPathComponent("Test.lrcat"))
        let f = try c.folder(try c.root(d))
        let a = try c.photo(f, "a.jpg"), b = try c.photo(f, "b.jpg")
        let set = try c.collection("Trips", kind: "com.adobe.ag.library.group")
        try c.collection("Best", in: set, images: [b, a])
        try c.collection("quick collection", system: true, images: [a])
        try c.collection("untitled slideshow", kind: "com.adobe.ag.slideshow.unsaved", system: true)
        try c.collection("Show", kind: "com.adobe.ag.slideshow.creation", images: [a])
        try c.smart("New", "{ criteria = \"rating\", operation = \">=\", value = 4, }, combine = \"intersect\",")
        let places = try c.keyword("Places")
        try c.keyword("Dubai", in: places, synonyms: ["DXB"], export: false, on: [a])
        try c.keyword("Sam", type: "person", on: [b])
        c.close()
        let r = try LightroomCatalog(c.url)
        #expect(r.collections.map(\.name) == ["Trips", "Best", "quick collection", "Show", "New"])
        #expect(r.collections.map(\.kind) == [.set, .collection, .quick, .creation("creation"), .smart])
        #expect(r.collections[1].photos == [Int64(b), Int64(a)] && r.collections[1].parent == Int64(set))
        #expect(r.collections[4].rules?.contains("rating") == true)
        #expect(r.keywords.map(\.name) == ["Places", "Dubai", "Sam"])
        #expect(r.keywords[0].parent == nil && r.keywords[1].parent == Int64(places))
        #expect(r.keywords[1].synonyms == ["DXB"] && !r.keywords[1].export && r.keywords[1].exportContaining && r.keywords[2].isPerson)
        #expect(r.photoKeywords[Int64(a)] == [r.keywords[1].id])
    }

    @Test func theCatalogIsOnlyCopied() throws {
        let d = dir()
        let c = try LightroomSampleCatalog(d.appendingPathComponent("Test.lrcat"))
        try c.photo(try c.folder(try c.root(d)), "a.jpg")
        c.close()
        let before = try Data(contentsOf: c.url), names = try FileManager.default.contentsOfDirectory(atPath: d.path)
        // even a locked one, in a folder that can't be written to
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: c.url.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: d.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d.path) }
        #expect(try LightroomCatalog(c.url).photos.count == 1)
        #expect(try Data(contentsOf: c.url) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.path) == names)
    }

    /// Lightroom has it open: what it did last is only in the `-wal` file.
    @Test func readsChangesNotYetInTheCatalog() throws {
        let d = dir()
        let c = try LightroomSampleCatalog(d.appendingPathComponent("Test.lrcat"))
        let f = try c.folder(try c.root(d))
        try c.photo(f, "a.jpg")
        try c.run("PRAGMA journal_mode = WAL")
        try c.run("PRAGMA wal_autocheckpoint = 0")
        try c.photo(f, "b.jpg")
        FileManager.default.createFile(atPath: c.url.path + ".lock", contents: Data())
        #expect(FileManager.default.fileExists(atPath: c.url.path + "-wal"))
        let r = try LightroomCatalog(c.url)
        #expect(r.photos.map(\.name) == ["a.jpg", "b.jpg"])
        #expect(r.isOpenInLightroom)
        c.close()
        // a write-ahead catalog that was closed properly has no such file
        #expect(try LightroomCatalog(c.url).photos.count == 2)
    }

    @Test func toleratesMissingTablesAndColumns() throws {
        let d = dir()
        let keep: Set<String> = ["Adobe_images", "AgLibraryFile", "AgLibraryFolder", "AgLibraryRootFolder", "Adobe_variablesTable", "Adobe_imageDevelopSettings"]
        let c = try LightroomSampleCatalog(d.appendingPathComponent("Old.lrcat"), omitting: Set(LightroomSampleCatalog.schema.map(\.0)).subtracting(keep), version: "300025")
        try c.photo(try c.folder(try c.root(d)), "a.jpg", rating: 3)
        try c.run("ALTER TABLE Adobe_images DROP COLUMN copyName")
        try c.run("ALTER TABLE Adobe_images DROP COLUMN orientation")
        try c.run("ALTER TABLE AgLibraryRootFolder DROP COLUMN relativePathFromCatalog")
        c.close()
        let r = try LightroomCatalog(c.url)
        #expect(r.version == "3" && r.photos.count == 1 && r.photos[0].rating == 3 && r.photos[0].orientation == nil)
        #expect(r.collections.isEmpty && r.keywords.isEmpty && r.stacks.isEmpty && r.extras == .init())
        #expect(r.snapshots(r.photos[0]).isEmpty && r.xmp(r.photos[0]) == nil)
    }

    @Test func refusesWhatIsNotACatalog() throws {
        let d = dir(), txt = d.appendingPathComponent("a.lrcat"), gone = d.appendingPathComponent("b.lrcat"), other = d.appendingPathComponent("c.lrcat")
        try Data("not a database, only text".utf8).write(to: txt)
        #expect(throws: LightroomCatalogError.notACatalog(txt)) { try LightroomCatalog(txt) }
        #expect(throws: LightroomCatalogError.notFound(gone)) { try LightroomCatalog(gone) }
        #expect(throws: LightroomCatalogError.notACatalog(d)) { try LightroomCatalog(d) }
        var db: OpaquePointer?
        sqlite3_open(other.path, &db); sqlite3_exec(db, "CREATE TABLE a (b)", nil, nil, nil); sqlite3_close(db)
        #expect(throws: LightroomCatalogError.notACatalog(other)) { try LightroomCatalog(other) }
        // a catalog cut short is reported, never a crash
        let c = try LightroomSampleCatalog(d.appendingPathComponent("cut.lrcat"))
        for i in 0..<200 { try c.photo(1, "x\(i).jpg") }
        c.close()
        let whole = try Data(contentsOf: c.url)
        try whole.prefix(whole.count / 2).write(to: c.url)
        #expect(throws: LightroomCatalogError.self) { try LightroomCatalog(c.url) }
    }

    @Test func unpacksText() {
        let long = String(repeating: "Exposure2012 = 0.35,\n", count: 4000) + "é"
        #expect(LightroomCatalogDatabase.unpack(LightroomSampleCatalog.packed(long)) == long)
        #expect(LightroomCatalogDatabase.unpack(Data("s = { a = 1 }".utf8)) == "s = { a = 1 }")
        #expect(LightroomCatalogDatabase.unpack(Data()) == "")
        // a length that isn't true
        var bad = LightroomSampleCatalog.packed(long)
        bad[0] = 0x7F
        #expect(LightroomCatalogDatabase.unpack(bad) == nil)
        bad = LightroomSampleCatalog.packed(long); bad[3] ^= 1
        #expect(LightroomCatalogDatabase.unpack(bad) == nil)
    }

    @Test func findsRootsMovedWithTheCatalogOrByHand() throws {
        let d = dir(), fm = FileManager.default
        for p in ["lib", "Photos/One", "New/Shoots/A", "New/Shoots/B"] { try fm.createDirectory(at: d.appendingPathComponent(p), withIntermediateDirectories: true) }
        let c = try LightroomSampleCatalog(d.appendingPathComponent("lib/Test.lrcat"))
        try c.root(path: "/nowhere/Photos/One/", relative: "../Photos/One/")
        try c.root(path: "/Volumes/No Such Disk/Shoots/A/")
        try c.root(path: "/Volumes/No Such Disk/Shoots/B/")
        try c.root(path: "C:/Users/sam/Pictures/")
        c.close()
        let r = try LightroomCatalog(c.url)
        #expect(r.folder(of: r.roots[0])?.path == d.appendingPathComponent("Photos/One").path)
        #expect(r.folder(of: r.roots[1]) == nil && r.roots[1].volume == "No Such Disk" && r.folder(of: r.roots[3]) == nil)
        // locating one finds the one that moved with it
        let moved = r.relocating(r.roots[1], to: d.appendingPathComponent("New/Shoots/A"))
        #expect(r.folder(of: r.roots[1], moved: moved)?.lastPathComponent == "A" && r.folder(of: r.roots[2], moved: moved)?.lastPathComponent == "B")
        #expect(moved.count == 2)
    }

    @Test func findsCatalogsWithoutLookingWhereMacOSAsks() throws {
        let home = dir(), fm = FileManager.default
        for p in ["Pictures/Lightroom/Old", "Library/Preferences", "Documents"] { try fm.createDirectory(at: home.appendingPathComponent(p), withIntermediateDirectories: true) }
        for p in ["Pictures/Lightroom/Main.lrcat", "Pictures/Lightroom/Old/Older.lrcat", "Pictures/Loose.lrcat", "Documents/Work.lrcat"] { try Data("x".utf8).write(to: home.appendingPathComponent(p)) }
        let prefs: [String: Any] = ["libraryToLoad20": home.path + "/Pictures/Loose.lrcat",
                                    "recentLibraries20": "recentLibraries = {\n\t\"\(home.path)/Documents/Work.lrcat\",\n\t\"\(home.path)/Pictures/Gone.lrcat\",\n}\n"]
        try PropertyListSerialization.data(fromPropertyList: prefs, format: .binary, options: 0).write(to: home.appendingPathComponent("Library/Preferences/com.adobe.LightroomClassicCC7.plist"))
        let found = LightroomCatalogFinder.find(home: home)
        #expect(found.first?.url.lastPathComponent == "Loose.lrcat" && found.first?.isLast == true)
        #expect(Set(found.map(\.url.lastPathComponent)) == ["Loose.lrcat", "Main.lrcat", "Older.lrcat", "Work.lrcat"])
        #expect(found.first { $0.url.lastPathComponent == "Work.lrcat" }?.isChecked == false)
        #expect(LightroomCatalogFinder.find(home: dir()).isEmpty)
    }

    @Test func readsSmartRulesAsACatalogHasThem() throws {
        let r = try LightroomSmartCollection.read("s = { { criteria = \"captureTime\", operation = \"inLast\", value = 1, value_units = \"months\", }, { criteria = \"labelColor\", operation = \"==\", value = 1, }, combine = \"union\", }")
        #expect(r.skipped.isEmpty && r.rules.match == .any)
        #expect(r.rules.items == [.rule(SmartRule(.captureDate, .inLast, "1", unit: .months)), .rule(SmartRule(.labelColor, .is, "red"))])
    }
}
