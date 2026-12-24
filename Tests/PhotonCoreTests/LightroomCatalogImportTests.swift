import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// A whole catalog into Photon: the library's files, the sidecars, and what a second import leaves alone.
@Suite struct LightroomCatalogImportTests {
    private struct Place {
        let base: URL, photos: URL, library: URL, catalog: LightroomSampleCatalog
        init() throws {
            base = FileManager.default.temporaryDirectory.appendingPathComponent("lrimport-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
            photos = base.appendingPathComponent("photos", isDirectory: true); library = base.appendingPathComponent("library", isDirectory: true)
            for d in [photos, library] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
            catalog = try LightroomSampleCatalog(base.appendingPathComponent("Sample.lrcat"))
        }
        func jpeg(_ name: String, orientation: Int = 1, in dir: URL? = nil) throws -> URL {
            let u = (dir ?? photos).appendingPathComponent(name)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            let ctx = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(d, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            CGImageDestinationFinalize(d)
            return u
        }
        func run(dry: Bool = false, _ change: (inout LightroomImportOptions) -> Void = { _ in }) throws -> LightroomImportReport {
            var o = LightroomImportOptions(); o.writeSidecars = true
            change(&o)
            return try LightroomImporter(LightroomCatalog(catalog.url), options: o, library: library).run(dryRun: dry)
        }
        func set(_ table: String, _ what: String, _ id: Int) throws { try catalog.run("UPDATE \(table) SET \(what) WHERE id_local = \(id)") }
        func develop(_ image: Int, _ text: String) throws { try catalog.run("UPDATE Adobe_imageDevelopSettings SET text = 's = { \(text) }', hasDevelopAdjustments = 1 WHERE image = \(image)") }
        var files: [String] { (FileManager.default.enumerator(atPath: photos.path)?.allObjects as? [String] ?? []).sorted() }
    }

    @Test func bringsEverythingOver() throws {
        let p = try Place(), c = p.catalog
        let a = try p.jpeg("May/a.jpg"), b = try p.jpeg("May/b.jpg"), t = try p.jpeg("May/turned.jpg", orientation: 1)
        let f = try c.folder(try c.root(p.photos), "May/")
        let ia = try c.photo(f, "a.jpg", rating: 4, pick: 1, label: "Red", develop: "Exposure2012 = 0.5, PointColors = { \"x\" }", size: (60, 40), xmp: LightroomSampleCatalog.xmp(title: "Harbour", creator: "Sam"))
        let ib = try c.photo(f, "b.jpg", pick: -1, label: "My label", size: (60, 40))
        let copy = try c.photo(f, "a.jpg", rating: 1, develop: "Exposure2012 = -1", copyOf: ia, copyName: "Copy 2", size: (60, 40))
        _ = try c.photo(f, "turned.jpg", orientation: "BC", size: (60, 40))
        _ = try c.photo(f, "clip.mov", format: "VIDEO")
        _ = try c.photo(f, "gone.jpg")
        try c.snapshot(ia, "Early", develop: "Exposure2012 = 0.1")
        try c.gps(ia, 49.25, -123.1); try c.iptc(ia, caption: "Boats", copyright: "© Sam")
        try c.stack([ib, ia])
        let places = try c.keyword("Places")
        try c.keyword("Dubai, UAE", in: places, synonyms: ["DXB"], export: false, on: [ia])
        let trips = try c.collection("Trips", kind: "com.adobe.ag.library.group")
        try c.collection("Best", in: trips, images: [ib, copy, ia])
        try c.collection("quick collection", system: true, images: [ib])
        try c.smart("Four and up", "{ criteria = \"rating\", operation = \">=\", value = 4, }, combine = \"intersect\",")
        try c.smart("Videos", "{ criteria = \"fileFormat2\", operation = \"==\", value = \"VIDEO\", }, combine = \"intersect\",")
        c.close()

        // tried out first: the same numbers, and nothing written
        let before = p.files
        let tried = try p.run(dry: true)
        #expect(try p.files == before && FileManager.default.contentsOfDirectory(atPath: p.library.path).isEmpty)
        var r = try p.run()
        #expect(tried.tried && !r.tried)
        r.tried = true
        #expect(r == tried)

        #expect(r.photos == 5 && r.virtualCopies == 1 && r.sidecars == 4 && r.folderCount == 1 && r.edited == 2 && r.copies == 1 && r.snapshots == 1 && r.stacks == 1)
        #expect(r.collections == 1 && r.sets == 1 && r.smartCollections == 1 && r.collectionPhotos == 3 && r.keywords == 2)
        #expect(r.folders.count == 1 && r.folders[0].missing == 2 && r.missingPhotos == 2 && r.failures.isEmpty)
        let names = Dictionary(uniqueKeysWithValues: r.dropped.map { ($0.name, $0.count) })
        #expect(names["Point Color"] == 1 && names["Videos"] == nil && names["Custom colour labels"] == 1 && names["Smart collections with no rule Photon has"] == 1)

        let m = try #require(Sidecar.metadata(for: a))
        #expect(m.rating == 4 && m.flag == .pick && m.label == .red && m.keywords == ["Dubai UAE"] && m.stack?.top == false)
        #expect(m.texts == PhotoTexts(title: "Harbour", caption: "Boats", creator: "Sam", copyright: "© Sam"))
        #expect(m.location?.location?.latitude == 49.25)
        #expect(try Sidecar.load(for: a)?.light.exposure == 0.5)
        #expect(Sidecar.snapshots(for: a).map(\.name) == ["Early"] && Sidecar.snapshots(for: a)[0].settings.light.exposure == 0.1)
        let mb = try #require(Sidecar.metadata(for: b))
        #expect(mb.flag == .reject && mb.quick && mb.stack?.top == true && mb.stack?.id == m.stack?.id)
        #expect(VirtualCopy.indices(of: a) == [2] && Sidecar.metadata(for: VirtualCopy.id(for: a, index: 2))?.rating == 1)
        #expect(try Sidecar.load(for: t)?.quarterTurns == 1)

        let lib = CollectionStore(folder: p.library).load()
        let best = try #require(lib.find("Trips/Best"))
        #expect(best.photos == [b, VirtualCopy.id(for: a, index: 2), a].map(CollectionLibrary.key))
        #expect(lib.find("Four and up")?.rules?.items == [.rule(SmartRule(.rating, .atLeast, "4"))] && lib.find("Videos") == nil)
        #expect(lib.catalogFolders == [CollectionLibrary.folderKey(p.photos.appendingPathComponent("May"))])
        let k = KeywordStore(folder: p.library).load()
        #expect(k.path(of: "Dubai UAE") == "Places|Dubai UAE" && k["Dubai UAE"]?.synonyms == ["DXB"] && k["Dubai UAE"]?.export == false)

        // again: nothing to do, nothing written
        let stamps = p.files.map { SafeFiles.stamp(p.photos.appendingPathComponent($0)) }
        let again = try p.run()
        #expect(again.sidecars == 0 && again.collections + again.sets + again.smartCollections + again.keywords + again.collectionPhotos == 0 && again.kept == 0)
        #expect(p.files.map { SafeFiles.stamp(p.photos.appendingPathComponent($0)) } == stamps)
    }

    /// Named faces come with their regions, from the catalog's own XMP when it says where; suggested ones don't.
    @Test func namedFacesComeOver() throws {
        let p = try Place(), c = p.catalog
        let a = try p.jpeg("a.jpg"), t = try p.jpeg("t.jpg", orientation: 6), x = try p.jpeg("x.jpg")
        let f = try c.folder(try c.root(p.photos), "")
        let ia = try c.photo(f, "a.jpg", size: (60, 40)), it = try c.photo(f, "t.jpg", orientation: "BC", size: (60, 40))
        let ix = try c.photo(f, "x.jpg", size: (60, 40), xmp: FacesTests.lightroom(w: 60, h: 40))
        let ana = try c.keyword("Ana Reyes", type: "person", on: [ia, it]), ben = try c.keyword("Ben", type: "person", on: [ix])
        try c.face(ia, 0.1, 0.2, 0.2, 0.1, who: ana)
        try c.face(ia, 0.6, 0.2, 0.2, 0.1, who: ana, sure: false)
        try c.face(ia, 0.6, 0.6, 0.2, 0.1)
        try c.face(it, 0.1, 0.2, 0.2, 0.1, who: ana)
        try c.face(ix, 0.5, 0.5, 0.2, 0.1, who: ben)
        c.close()
        let r = try p.run()
        #expect(r.dropped.first { $0.name.hasPrefix("Faces without a name") }?.count == 2)
        #expect(!r.dropped.contains { $0.name.hasPrefix("Face regions") })
        let m = try #require(Sidecar.metadata(for: a))
        #expect(m.people == ["Ana Reyes"] && m.faces.count == 1 && FacesTests.close(m.faces[0].rect, CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.1)))
        // turned a quarter: the region turns with the photo
        #expect(FacesTests.close(try #require(Sidecar.metadata(for: t)?.faces.first).rect, CGRect(x: 0.7, y: 0.1, width: 0.1, height: 0.2)))
        #expect(FacesTests.close(try #require(Sidecar.metadata(for: x)?.faces.first).rect, FacesTests.ben))
        #expect(KeywordStore(folder: p.library).load()["Ana Reyes"]?.person == true)
        // a name taken away in Photon stays away
        var mine = m; mine.removeFace(m.faces[0].id, at: m.faces[0].rect)
        try Sidecar.saveMetadata(mine, for: a)
        _ = try p.run()
        #expect(Sidecar.metadata(for: a)?.people == [])
    }

    @Test func nothingGoesBesideThePhotosUnasked() throws {
        let p = try Place(), c = p.catalog
        _ = try p.jpeg("a.jpg")
        let f = try c.folder(try c.root(p.photos)), a = try c.photo(f, "a.jpg", rating: 5, develop: "Exposure2012 = 1"), v = try c.photo(f, "a.jpg", copyOf: a)
        try c.collection("Best", images: [a, v])
        try c.collection("quick collection", system: true, images: [a])
        c.close()
        let r = try p.run { $0.writeSidecars = false }
        #expect(p.files == ["a.jpg"] && r.sidecars == 0 && r.collections == 1 && r.collectionPhotos == 1)
        #expect(Set(r.dropped.map(\.name)) == ["Quick Collection photos (kept beside the photos)", "Virtual copies in collections (they need the files beside the photos)"])
        // saying yes later brings the rest, the copy into its collection too
        let s = try p.run()
        #expect(s.sidecars == 2 && s.collectionPhotos == 1 && CollectionStore(folder: p.library).load().find("Best")?.photos.count == 2)
    }

    @Test func aSecondImportAddsWhatIsNewAndKeepsWhatPhotonChanged() throws {
        let p = try Place(), c = p.catalog
        let urls = try ["a.jpg", "b.jpg", "c.jpg", "d.jpg"].map { try p.jpeg($0) }
        let f = try c.folder(try c.root(p.photos))
        let ids = try ["a.jpg", "b.jpg", "c.jpg"].map { try c.photo(f, $0, rating: 2, develop: "Exposure2012 = 0.5") }
        let copy = try c.photo(f, "a.jpg", copyOf: ids[0], copyName: "Copy 1")
        let k = try c.keyword("Sea", on: [ids[0], ids[1]])
        let best = try c.collection("Best", images: ids)
        try c.collection("Gone", images: ids)
        #expect(try p.run().sidecars == 4)

        // in Photon: a is edited, b's stars change and a keyword goes, a collection and the copy are deleted, a photo leaves another
        var e = try #require(try Sidecar.load(for: urls[0])); e.light.contrast = 30
        try Sidecar.save(e, for: urls[0])
        var m = try #require(Sidecar.metadata(for: urls[1])); m.rating = 5; m.keywords = ["Mine"]
        try Sidecar.saveMetadata(m, for: urls[1])
        let store = CollectionStore(folder: p.library)
        try store.update { l in l.delete(l.find("Gone")!.id); try l.remove([urls[2]], from: l.find("Best")!.id) }
        try FileManager.default.removeItem(at: VirtualCopy.sidecarURL(for: urls[0], index: 1))
        try KeywordStore(folder: p.library).update { _ = $0.delete(["Sea"]) }

        // in Lightroom: all three are edited and get other stars, a new photo, a new keyword on b
        for i in ids { try p.develop(i, "Exposure2012 = 0.9"); try p.set("Adobe_images", "rating = 3", i) }
        let d = try c.photo(f, "d.jpg", rating: 1)
        try c.keyword("Boats", on: [ids[1]])
        try c.insert("AgLibraryCollectionImage", ["collection": .int(best), "image": .int(d), "positionInCollection": .text("0009")])
        _ = (k, copy)
        c.close()
        let r = try p.run()
        #expect(r.kept == 1)
        let a = try #require(try Sidecar.load(for: urls[0]))
        #expect(a.light.exposure == 0.5 && a.light.contrast == 30 && Sidecar.metadata(for: urls[0])?.rating == 3)      // edited there: the edit stayed, the stars came
        #expect(try Sidecar.load(for: urls[1])?.light.exposure == 0.9)
        #expect(Sidecar.metadata(for: urls[1])?.rating == 5 && Sidecar.metadata(for: urls[1])?.keywords == ["Mine", "Boats"])
        #expect(try Sidecar.load(for: urls[2])?.light.exposure == 0.9 && Sidecar.metadata(for: urls[2])?.rating == 3)
        #expect(Sidecar.metadata(for: urls[3])?.rating == 1)
        let lib = store.load()
        #expect(lib.find("Gone") == nil && lib.find("Best")?.photos == [urls[0], urls[1], urls[3]].map(CollectionLibrary.key))
        #expect(VirtualCopy.indices(of: urls[0]).isEmpty)
        #expect(KeywordStore(folder: p.library).load()["Sea"] == nil && KeywordStore(folder: p.library).load()["Boats"] != nil)
        // and the edit in Photon stays through any number of runs
        #expect(try p.run().sidecars == 0)
    }

    @Test func whatPhotonHadBeforeTheFirstImportStays() throws {
        let p = try Place(), c = p.catalog
        let a = try p.jpeg("a.jpg")
        var e = EditSettings(); e.light.exposure = -2
        try Sidecar.save(e, for: a)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 5, keywords: ["Mine"]), for: a)
        try CollectionStore(folder: p.library).update { try $0.create("Best", kind: .smart, rules: SmartRuleGroup(match: .all, rules: [SmartRule(.rating, .is, "5")])) }
        let i = try c.photo(try c.folder(try c.root(p.photos)), "a.jpg", rating: 1, label: "Green", develop: "Exposure2012 = 1")
        try c.keyword("Sea", on: [i])
        try c.collection("Best", images: [i])
        c.close()
        let r = try p.run()
        #expect(r.kept == 1)
        #expect(try Sidecar.load(for: a)?.light.exposure == -2)
        let m = Sidecar.metadata(for: a)
        #expect(m?.rating == 5 && m?.label == .green && m?.keywords == ["Mine", "Sea"])
        let lib = CollectionStore(folder: p.library).load()
        #expect(lib.find("Best")?.kind == .smart && lib.find("Best (Lightroom)")?.photos == [CollectionLibrary.key(a)])
    }

    @Test func missingFoldersAreListedAndComeInLater() throws {
        let p = try Place(), c = p.catalog
        let other = p.base.appendingPathComponent("moved/Shoot", isDirectory: true)
        let a = try p.jpeg("Sub/A.JPG", in: other)
        let f = try c.folder(try c.root(path: "/Volumes/No Such Disk/Shoot/"), "sub/")       // (a disk that ignored case)
        let i = try c.photo(f, "a.jpg", rating: 3)
        try c.collection("Best", images: [i])
        c.close()
        let r = try p.run()
        #expect(r.missingFolders.map(\.path) == ["/Volumes/No Such Disk/Shoot/"] && r.missingFolders[0].offline == "No Such Disk" && r.missingPhotos == 1 && r.sidecars == 0)
        #expect(r.collections == 1 && r.collectionPhotos == 0)
        let s = try p.run { $0.moved = ["/Volumes/No Such Disk/Shoot/": other] }
        #expect(s.missingPhotos == 0 && s.sidecars == 1 && s.collectionPhotos == 1)
        #expect(FileManager.default.fileExists(atPath: Sidecar.url(for: a).path))
    }

    @Test func aFolderThatCannotBeWrittenToIsReported() throws {
        let p = try Place(), c = p.catalog
        _ = try p.jpeg("a.jpg")
        try c.photo(try c.folder(try c.root(p.photos)), "a.jpg", rating: 3)
        c.close()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: p.photos.path)
        let r = try p.run()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: p.photos.path)
        #expect(r.failureCount == 1 && r.failures.count == 1 && r.sidecars == 0)
        #expect(try p.run().sidecars == 1)
    }

    @Test func cancelledItGoesOnFromThere() throws {
        let p = try Place(), c = p.catalog
        let f = try c.folder(try c.root(p.photos))
        for i in 0..<30 { _ = try p.jpeg("\(i).jpg"); try c.photo(f, "\(i).jpg", rating: 3) }
        try c.collection("Best")
        c.close()
        var o = LightroomImportOptions(); o.writeSidecars = true
        var calls = 0
        let r = try LightroomImporter(LightroomCatalog(c.url), options: o, library: p.library).run(isCancelled: { calls += 1; return calls > 10 })
        #expect(r.cancelled && r.sidecars == 10 && r.collections == 0)
        let s = try p.run()
        #expect(!s.cancelled && s.sidecars == 20 && s.unchanged == 10 && s.collections == 1)
    }

    @Test func unreadableLedgersAreKept() throws {
        let p = try Place(), c = p.catalog
        let a = try p.jpeg("a.jpg")
        try c.photo(try c.folder(try c.root(p.photos)), "a.jpg", rating: 3)
        c.close()
        _ = try p.run()
        try Data("{ broken".utf8).write(to: p.library.appendingPathComponent("lightroom-import.json"))
        try Sidecar.saveMetadata(LibraryMetadata(rating: 5), for: a)
        #expect(try p.run().sidecars == 0 && Sidecar.metadata(for: a)?.rating == 5)
        #expect(FileManager.default.fileExists(atPath: p.library.appendingPathComponent("lightroom-import.json.bak").path))
    }

    @Test func startingSettingsOnlyWhenAsked() throws {
        let p = try Place(), c = p.catalog
        let raw = p.photos.appendingPathComponent("a.ARW")
        try Data("not really".utf8).write(to: raw)
        try c.photo(try c.folder(try c.root(p.photos)), "a.ARW")
        c.close()
        #expect(try p.run().sidecars == 0)
        #expect(try p.run { $0.startingSettings = true }.sidecars == 1)
        #expect(try Sidecar.load(for: raw)?.detail.sharpenAmount == 40)
    }
}
