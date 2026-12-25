import AppKit
import PhotonCore

/// Harness suite for File ▸ Import from Lightroom Catalog…, with PHOTON_LIBRARY_DIR set to a scratch folder:
///   --lr-catalog-suite <dir>   makes a catalog and its photos in <dir>, prints PASS/FAIL lines and leaves snapshots
///                              in <dir>/snapshots
///   --lr-catalog-open <file> [--lr-catalog-snapshot out.png]   opens the window on a catalog and says what it shows
enum LightroomCatalogHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        func value(_ f: String) -> String? { a.firstIndex(of: f).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        if let f = value("--lr-catalog-open") {
            let s = LightroomCatalogSession(find: false)
            model.lightroomCatalog = s
            s.read(URL(fileURLWithPath: f))
            for _ in 0..<2400 where s.problem == nil && s.plan == nil { try? await Task.sleep(for: .milliseconds(50)) }
            print("lightroom catalog: photos \(s.plan?.photos ?? -1) sidecars \(s.plan?.sidecars ?? -1) missing \(s.plan?.missingPhotos ?? -1) problem \(s.problem ?? "-")")
            try? await Task.sleep(for: .milliseconds(500))
            if let out = value("--lr-catalog-snapshot") { Debug.snapshot(model, to: URL(fileURLWithPath: out)) }
        }
        if let d = value("--lr-catalog-suite") { await LightroomCatalogSuite(dir: URL(fileURLWithPath: d, isDirectory: true).standardizedFileURL, m: model).run() }
    }
}

@MainActor private final class LightroomCatalogSuite {
    let dir: URL, m: LibraryModel
    var failures = 0, passes = 0
    init(dir: URL, m: LibraryModel) { self.dir = dir; self.m = m }

    func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if ok { passes += 1 } else { failures += 1 } }
    func settle(_ ms: Int = 700) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ what: String, seconds: Int = 60, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 20) where !done() { try? await Task.sleep(for: .milliseconds(50)) }
        if !done() { print("  (timed out waiting for \(what))") }
    }
    func snap(_ name: String) { Debug.snapshot(m, to: dir.appendingPathComponent("snapshots/\(name).png")) }
    func item(_ name: String) -> PhotoItem? { m.items.first { $0.id.lastPathComponent == name } }
    func listing(_ d: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []).sorted() }

    /// The right side's panels scrolled to the end, where Metadata is.
    private func scrollPanels() {
        func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        guard let root = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) })?.contentView else { return }
        for s in all(root) where s.convert(s.bounds, to: root).minX > root.bounds.width * 0.7 {
            guard let d = s.documentView, d.frame.height > s.contentView.bounds.height else { continue }
            s.contentView.scroll(to: NSPoint(x: 0, y: d.frame.height - s.contentView.bounds.height))
            s.reflectScrolledClipView(s.contentView)
        }
    }

    private var photos: URL { dir.appendingPathComponent("Harbour", isDirectory: true) }
    private var moved: URL { dir.appendingPathComponent("NewDrive/Garden", isDirectory: true) }

    /// Eight photos, two of them in a folder that moved, and a catalog of them.
    private func make() throws -> URL {
        let fm = FileManager.default
        for u in [photos, moved, dir.appendingPathComponent("snapshots")] { try? fm.removeItem(at: u); try fm.createDirectory(at: u, withIntermediateDirectories: true) }
        for i in 1...6 { try PhotoMergeSynth.writeScene(to: photos.appendingPathComponent("boat\(i).jpg"), width: 900, height: 600, seed: UInt64(i * 7)) }
        for i in 1...2 { try PhotoMergeSynth.writeScene(to: moved.appendingPathComponent("tree\(i).jpg"), width: 900, height: 600, seed: UInt64(90 + i)) }
        let file = dir.appendingPathComponent("Boats and Trees.lrcat")
        for e in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: file.path + e) }
        let c = try LightroomSampleCatalog(file)
        let f = try c.folder(try c.root(photos)), g = try c.folder(try c.root(path: "/Volumes/Old Drive/Garden/"))
        let size = (900, 600)
        let one = try c.photo(f, "boat1.jpg", rating: 5, pick: 1, label: "Red", develop: "Exposure2012 = 1.2, Contrast2012 = 40, Saturation = -100", size: size, xmp: LightroomSampleCatalog.xmp(title: "Harbour at dusk", creator: "Sam"))
        let two = try c.photo(f, "boat2.jpg", rating: 3, develop: "Vibrance = 60, PointColors = { \"x\" }, LensBlur = { Active = true }", size: size)
        let three = try c.photo(f, "boat3.jpg", pick: -1, label: "For the client", size: size)
        _ = try c.photo(f, "boat4.jpg", size: size); let five = try c.photo(f, "boat5.jpg", rating: 1, size: size), six = try c.photo(f, "boat6.jpg", size: size)
        let copy = try c.photo(f, "boat1.jpg", rating: 2, develop: "Exposure2012 = -0.8", copyOf: one, copyName: "Copy 1", size: size)
        let tree = try c.photo(g, "tree1.jpg", rating: 4, size: size); _ = try c.photo(g, "tree2.jpg", size: size)
        try c.snapshot(two, "Before the sky", develop: "Vibrance = 10")
        try c.iptc(one, caption: "Boats coming in", copyright: "© Sam")
        try c.stack([three, two])
        let places = try c.keyword("Places")
        try c.keyword("Harbour", in: places, synonyms: ["Port"], on: [one, two])
        let set = try c.collection("Portfolio", kind: "com.adobe.ag.library.group")
        try c.collection("Best", in: set, images: [two, one, copy, tree])
        try c.smart("Four stars and up", "{ criteria = \"rating\", operation = \">=\", value = 4, }, combine = \"intersect\",")
        let site = photos.deletingLastPathComponent().appendingPathComponent("Website", isDirectory: true), put = site.appendingPathComponent("Boats", isDirectory: true)
        try fm.createDirectory(at: put, withIntermediateDirectories: true)
        try? fm.removeItem(at: put.appendingPathComponent("boat5.jpg"))
        try fm.copyItem(at: photos.appendingPathComponent("boat5.jpg"), to: put.appendingPathComponent("boat5.jpg"))
        let service = try c.publishService("Website", "exportServiceProvider = \"com.adobe.ag.export.file\", export_destinationPathPrefix = \"\(site.path)\", format = \"JPEG\",")
        try c.published("Boats", in: service, images: [five, six], files: [five: put.appendingPathComponent("boat5.jpg").path])
        c.close()
        return file
    }

    func run() async {
        guard ProcessInfo.processInfo.environment["PHOTON_LIBRARY_DIR"] != nil else { print("FAIL set PHOTON_LIBRARY_DIR to a scratch folder"); return }
        let file: URL
        do { file = try make() } catch { check(false, "the catalog is made: \(error)"); return }
        let before = listing(photos), bytes = try? Data(contentsOf: file)
        m.open(photos)
        await settle(1200)
        m.viewLayout = .grid

        let s = LightroomCatalogSession(find: false)
        m.lightroomCatalog = s
        s.read(file)
        await wait("the plan") { s.plan != nil || s.problem != nil }
        await settle()
        check(s.plan?.photos == 8 && s.plan?.virtualCopies == 1, "it counts 8 photos and a virtual copy")
        check(!s.options.writeSidecars, "writing beside the photos is off until ticked")
        check(s.plan?.missingFolders.map(\.photos) == [2] && s.plan?.missingFolders.first?.offline == "Old Drive", "the folder on the drive that isn't connected is listed")
        check(s.plan?.dropped.contains { $0.name == "Point Color" } == true, "Point Color is named as one that won't come: \(s.plan?.dropped.map(\.name) ?? [])")
        check(listing(photos) == before, "looking wrote nothing")
        snap("1-window")

        // without the tick: only the library
        s.run(into: m)
        await wait("the import") { s.stage == .done || s.problem != nil }
        await settle()
        check(s.report?.collections == 1 && s.report?.smartCollections == 1 && listing(photos) == before, "unticked, collections come and the photo folder is left alone")
        check(m.collections.lib.find("Portfolio/Best")?.photos.count == 2, "the collection has the two photos that are there")
        await wait("a look at the published folders", seconds: 10) { !m.publish.isLooking && !m.publish.status.isEmpty }
        let boats = m.publish.lib.services.first?.folders.collections.first
        check(s.report?.publishServices == 1 && boats?.name == "Boats" && boats.flatMap { m.publish.status[$0.id] }.map { [$0.new.count, $0.published.count] } == [1, 1],
              "the publish service is in the panel, with one photo published and one new")
        m.lightroomCatalog = nil
        await settle(400)

        // the folder that moved, the tick, and everything
        let t = LightroomCatalogSession(find: false)
        m.lightroomCatalog = t
        t.read(file)
        await wait("the plan") { t.plan != nil }
        if let f = t.plan?.missingFolders.first { t.locate(f, at: moved) }
        await wait("the new plan") { t.plan != nil }
        check(t.plan?.missingPhotos == 0, "located, nothing is missing")
        t.options.writeSidecars = true
        await settle()
        snap("2-ticked")
        let expected = t.plan?.sidecars
        t.run(into: m)
        await wait("the import") { t.stage == .done || t.problem != nil }
        await settle(1500)
        check(t.report?.sidecars == expected && (expected ?? 0) > 0 && listing(photos).count + listing(moved).count == 8 + (expected ?? 0), "it wrote as many files as it said: \(t.report?.sidecars ?? -1)")
        snap("3-report")
        m.lightroomCatalog = nil
        await settle(1500)
        check(item("boat1.jpg").map { m.metadata($0.id) }?.rating == 5, "the open folder shows the stars without being opened again")
        check(m.items.contains { $0.isVirtualCopy && $0.master.lastPathComponent == "boat1.jpg" }, "and the virtual copy")
        if let c = m.items.first(where: \.isVirtualCopy) {
            await wait("the copy's marks", seconds: 5) { m.metadata(c.id).rating == 2 && m.isEdited(c.id) }
            check(m.metadata(c.id).rating == 2 && m.isEdited(c.id), "with its own stars and edits")
        }
        check(m.collections.lib.find("Portfolio/Best")?.photos.count == 4, "the collection now has all four, the copy and the moved photo too")
        if let i = item("boat1.jpg") {
            m.select(i.id)
            await wait("the photo") { m.source != nil }
            await settle(1000)
            check(m.edit.light.exposure == 1.2 && m.edit.light.saturation == -100, "its develop settings are in the sliders")
            check(m.texts(i).title == "Harbour at dusk" && m.texts(i).caption == "Boats coming in", "its title and caption are in Metadata")
        }
        snap("4-grid")
        m.module = .library
        await settle(1000)
        scrollPanels()
        await settle()
        snap("6-metadata")

        // an edit made in Photon stays through another import
        if let i = item("boat1.jpg") {
            m.setTexts(i, \.title, "Mine")
            m.edit.light.exposure = 0.3
            m.flushSaves()
            await settle(500)
            let u = LightroomCatalogSession(find: false)
            m.lightroomCatalog = u
            u.read(file)
            await wait("the plan") { u.plan != nil }
            if let f = u.plan?.missingFolders.first { u.locate(f, at: moved) }
            await wait("the new plan") { u.plan != nil }
            check(u.plan?.sidecars == 0, "imported again there's nothing to write: \(u.plan?.sidecars ?? -1)")
            u.options.writeSidecars = true
            u.run(into: m)
            await wait("the import") { u.stage == .done }
            await settle(1000)
            m.lightroomCatalog = nil
            let kept = try? Sidecar.load(for: i.id)
            check(kept?.light.exposure == 0.3 && Sidecar.metadata(for: i.id)?.texts.title == "Mine", "what was changed in Photon stayed")
        }

        // a file that isn't a catalog says so
        let bad = dir.appendingPathComponent("not a catalog.lrcat")
        try? Data("hello".utf8).write(to: bad)
        let w = LightroomCatalogSession(find: false)
        m.lightroomCatalog = w
        w.read(bad)
        await wait("the problem") { w.problem != nil }
        check(w.stage == .empty && w.problem != nil, "a file that isn't a catalog: \(w.problem ?? "-")")
        await settle(500)
        snap("5-not-a-catalog")
        w.cancel(m)
        check(m.lightroomCatalog == nil, "Cancel closes the window")
        check((try? Data(contentsOf: file)) == bytes, "the catalog is byte for byte as it was")
        print("catalog suite: \(passes) passed, \(failures) failed")
    }
}
