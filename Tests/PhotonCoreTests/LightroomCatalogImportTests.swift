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

    /// Publish services: a Hard Drive one goes on in Photon, with what Lightroom has published; others come as collections.
    @Test func publishServices() async throws {
        let p = try Place(), c = p.catalog, site = p.base.appendingPathComponent("Website", isDirectory: true), out = site.appendingPathComponent("Clients/Maple", isDirectory: true)
        let f = try c.folder(try c.root(p.photos))
        var id: [String: Int] = [:], url: [String: URL] = [:]
        for n in ["a", "b", "c", "d", "e"] { url[n] = try p.jpeg("\(n).jpg"); id[n] = try c.photo(f, "\(n).jpg", rating: n == "a" ? 5 : 0, size: (60, 40)) }
        for n in ["a", "b", "e"] { _ = try p.jpeg("\(n).jpg", in: out) }
        let theirs = try Data(contentsOf: out.appendingPathComponent("a.jpg"))
        let drive = try c.publishService("Website", """
            LR_exportServiceProvider = "com.adobe.ag.export.file", LR_export_destinationType = "specificFolder", LR_export_destinationPathPrefix = "\(site.path)", LR_format = "JPEG", LR_jpeg_quality = 0.8, \
            LR_size_doConstrain = true, LR_size_resizeType = "longEdge", LR_size_maxWidth = 2000, LR_size_maxHeight = 2000, LR_size_units = "pixels", LR_size_doNotEnlarge = true, LR_export_colorSpace = "AdobeRGB", \
            LR_outputSharpeningOn = true, LR_outputSharpeningMedia = "screen", LR_outputSharpeningLevel = 3, LR_useWatermark = true, password = "hunter2",
            """)
        let clients = try c.published("Clients", in: drive, kind: "com.adobe.ag.library.group")
        // d's file isn't there, e's is said to be somewhere else, c was never published
        try c.published("Maple", in: clients, images: [id["c"]!, id["a"]!, id["b"]!, id["d"]!, id["e"]!],
                        files: [id["a"]!: out.appendingPathComponent("a.jpg").path, id["b"]!: String?.none, id["d"]!: out.appendingPathComponent("d.jpg").path, id["e"]!: "/Elsewhere/e.jpg"], modified: [id["b"]!])
        try c.published("Stars", in: drive, rules: "{ criteria = \"rating\", operation = \">=\", value = 4, }, combine = \"intersect\",")
        let web = try c.publishService("My Gallery", "exportServiceProvider = \"com.example.gallery\", token = \"hunter2\", LR_format = \"JPEG\",")
        let album = try c.published("Album", in: web, images: [id["b"]!, id["a"]!], files: [id["a"]!: "https://example.com/1"])
        let raw = try c.publishService("Originals", "exportServiceProvider = \"com.adobe.ag.export.file\", export_destinationPathPrefix = \"\(site.path)\", format = \"ORIGINAL\",")
        try c.published("Photos", in: raw, images: [id["a"]!])
        c.close()

        let tried = try p.run(dry: true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: p.library.path).isEmpty)
        var r = try p.run()
        r.tried = true
        #expect(r == tried)
        #expect(r.publishServices == 1 && r.publishFolders == 2 && r.publishedPhotos == 2 && r.sets == 2 && r.collections == 2 && r.collectionPhotos == 3)
        let said = Dictionary(uniqueKeysWithValues: (r.approximate + r.dropped).map { ($0.name, $0.count) })
        #expect(said["Published photos whose files aren't there (Publish makes them again)"] == 2 && said["Publish services' watermarks"] == 1 && said["Publish services (check their export settings)"] == 1)
        #expect(said["Publish services to websites and plug-ins (as plain collections)"] == 1 && said["Publish services for originals, DNG or PSD files (as plain collections)"] == 1 && said["Published collections"] == nil)

        let lib = CollectionStore(folder: p.library).load()
        #expect(lib.find("My Gallery/Album")?.photos == ["b", "a"].map { CollectionLibrary.key(url[$0]!) } && lib.find("Originals/Photos")?.photos.count == 1 && lib.find("Website") == nil)
        let store = PublishStore(folder: p.library)
        #expect(store.load().services.map(\.name) == ["Website"])
        let s = try #require(store.load().services.first), maple = try #require(s.folders.find("Clients/Maple"))
        #expect(s.root.path == site.path && s.options.quality == 80 && s.options.resize == .longEdge && s.options.resizeValue == 2000 && s.options.colorProfile == .adobeRGB && !s.options.enlarge)
        #expect(s.options.sharpening == OutputSharpening(.screen, .high) && s.options.watermark == nil)
        #expect(maple.photos == ["c", "a", "b", "d", "e"].map { CollectionLibrary.key(url[$0]!) } && s.folders.find("Stars")?.kind == .smart)
        for n in try FileManager.default.contentsOfDirectory(atPath: p.library.path) {
            let text = String(decoding: try Data(contentsOf: p.library.appendingPathComponent(n)), as: UTF8.self)
            #expect(!text.contains("hunter2"), "\(n) keeps a sign-in")
        }

        func names(_ l: [PhotoItem]) -> [String] { l.map(\.master.lastPathComponent).sorted() }
        var st = Publisher.status(maple.id, in: s)
        #expect(names(st.published) == ["a.jpg"] && names(st.modified) == ["b.jpg"] && names(st.new) == ["c.jpg", "d.jpg", "e.jpg"] && st.removed.isEmpty)
        // publishing leaves what's up to date alone, and never writes over a file that isn't known to be the photo's
        let e = try Data(contentsOf: out.appendingPathComponent("e.jpg"))
        let done = try await Publisher.publish(maple.id, store: store)
        #expect(done.added == 3 && done.updated == 1 && done.failed.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted() == ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "e 2.jpg", "e.jpg"])
        #expect(try Data(contentsOf: out.appendingPathComponent("a.jpg")) == theirs && Data(contentsOf: out.appendingPathComponent("e.jpg")) == e)

        // again: nothing twice, what was deleted in Photon stays deleted, and new photos come
        let again = try p.run()
        #expect(again.publishServices + again.publishFolders + again.publishedPhotos + again.collections + again.sets + again.collectionPhotos == 0 && again.approximate.isEmpty)
        let sample = try LightroomSampleCatalog(adding: c.url)
        try sample.insert("AgLibraryPublishedCollectionImage", ["collection": .int(album), "image": .int(id["c"]!)])
        sample.close()
        try store.update { $0[s.id]!.folders.delete(maple.id) }
        let third = try p.run()
        #expect(third.collectionPhotos == 1 && third.publishFolders == 0 && store.load()[s.id]?.folders.find("Clients/Maple") == nil)
        try store.update { $0[s.id] = nil }
        #expect(try p.run().publishServices == 0 && store.load().services.isEmpty)
    }

    /// A published file that is one of the photos themselves is never taken for a copy: it would go to the Trash.
    @Test func aPhotoIsNeverAPublishedFile() throws {
        let p = try Place(), c = p.catalog, dir = p.photos.appendingPathComponent("May", isDirectory: true)
        let a = try p.jpeg("a.jpg", in: dir), ia = try c.photo(try c.folder(try c.root(p.photos), "May/"), "a.jpg", size: (60, 40))
        let s = try c.publishService("Back", "exportServiceProvider = \"com.adobe.ag.export.file\", export_destinationType = \"specificFolder\", export_destinationPathPrefix = \"\(p.photos.path)\", format = \"JPEG\",")
        try c.published("May", in: s, images: [ia], files: [ia: a.path])
        c.close()
        let r = try p.run()
        #expect(r.publishServices == 1 && r.publishedPhotos == 0)
        let made = try #require(PublishStore(folder: p.library).load().services.first)
        #expect(made.published.isEmpty)
        // left out, everything stays in Lightroom and is counted
        let q = try Place(), k = q.catalog
        let t = try k.publishService("Back", "exportServiceProvider = \"com.adobe.ag.export.file\",")
        try k.published("May", in: t)
        k.close()
        let none = try q.run { $0.publishServices = false }
        #expect(none.dropped.map(\.name) == ["Published collections"] && none.dropped.first?.count == 1 && !FileManager.default.fileExists(atPath: PublishStore(folder: q.library).file.path))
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

    /// Stacks made in a collection come with it, once; without the files beside the photos too.
    @Test func stacksInsideCollections() throws {
        let p = try Place(), c = p.catalog
        let urls = try ["a.jpg", "b.jpg", "d.jpg", "e.jpg"].map { try p.jpeg($0) }
        let f = try c.folder(try c.root(p.photos), "")
        let i = try ["a.jpg", "b.jpg", "d.jpg", "e.jpg"].map { try c.photo(f, $0) }, gone = try c.photo(f, "gone.jpg")
        let best = try c.collection("Best", images: i + [gone]), quick = try c.collection("quick collection", system: true, images: [i[0], i[1]])
        try c.stack([i[2], i[0], gone], in: best, collapsed: true)
        try c.stack([i[1], gone], in: best)
        try c.stack([i[0], i[1]], in: quick)
        c.close()
        let r = try p.run()
        #expect(r.stacks == 1 && r.dropped.first { $0.name.hasPrefix("Stacks inside the Quick") }?.count == 1)
        let store = CollectionStore(folder: p.library), made = try #require(store.load().find("Best"))
        func at(_ n: Int) -> PhotoStack? { made.stacks[CollectionLibrary.key(urls[n])] }
        #expect(made.stacks.count == 2 && at(2)?.top == true && at(0)?.place == 1 && at(0)?.collapsed == true && at(2)?.id == at(0)?.id)
        #expect(Sidecar.metadata(for: urls[0])?.stack == nil)                  // the folder doesn't show it
        // taken apart in Photon: it stays so
        try store.update { try $0.setStacks([(urls[0], nil), (urls[2], nil)], in: made.id) }
        #expect(try p.run().stacks == 0 && store.load().find("Best")?.stacks.isEmpty == true)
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
