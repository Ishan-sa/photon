import AppKit
import PhotonCore

/// Harness suite for a property listing from card to delivery: Auto-Stack, HDR on many stacks, and
/// Export with presets. Run after the folder opens, with PHOTON_LIBRARY_DIR set to a scratch folder:
///   --lr-listing-suite <dir>   makes its own brackets in <dir>, prints PASS/FAIL lines and leaves
///                              snapshots in <dir>/snapshots
enum ListingHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-listing-suite"), i + 1 < a.count else { return }
        await ListingSuite(dir: URL(fileURLWithPath: a[i + 1], isDirectory: true), m: model).run()
    }
}

enum ExportHarness {
    /// The session of the Export dialog that's up.
    @MainActor static weak var session: ExportSession?
}

@MainActor private final class ListingSuite {
    let dir: URL, m: LibraryModel
    var failures = 0, passed = 0
    init(dir: URL, m: LibraryModel) { self.dir = dir; self.m = m }

    func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if ok { passed += 1 } else { failures += 1 } }
    func settle(_ ms: Int = 700) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ what: String, seconds: Int = 60, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 20) where !done() { try? await Task.sleep(for: .milliseconds(50)) }
        if !done() { print("  (timed out waiting for \(what))") }
    }
    func snap(_ name: String) { Debug.snapshot(m, to: dir.appendingPathComponent("snapshots/\(name).png")) }
    func item(_ name: String) -> PhotoItem? { m.items.first { $0.id.lastPathComponent == name } }

    /// The Export dialog's settings scrolled to a part of their length (its longest scroll view).
    func scrollSheet(to at: Double) {
        func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        guard let root = NSApp.windows.compactMap(\.attachedSheet).first?.contentView,
              let s = all(root).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }), let d = s.documentView else { return }
        s.contentView.scroll(to: NSPoint(x: 0, y: (d.frame.height - s.contentView.bounds.height) * at))
        s.reflectScrolledClipView(s.contentView)
    }

    static let rooms = 5
    func listing() -> URL {
        let d = dir.appendingPathComponent("listing", isDirectory: true), fm = FileManager.default
        try? fm.removeItem(at: d)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dir.appendingPathComponent("snapshots"), withIntermediateDirectories: true)
        for k in 0..<Self.rooms {
            let scene = dir.appendingPathComponent("scene\(k).jpg")
            try? PhotoMergeSynth.writeScene(to: scene, width: 900, height: 600, seed: UInt64(11 + k * 12))
            // back to back, a second between frames, 2 s between rooms: 1 minute makes one stack of them all
            _ = try? PhotoMergeSynth.bracket(from: scene, to: d, name: "DSC0\(k + 1)", evs: [-2, 0, 2], maxEdge: nil, movingObject: false, seed: UInt64(k + 1), startSecond: k * 5)
        }
        return d
    }

    func run() async {
        let d = listing()
        m.open(d)
        await settle(1200)
        m.viewLayout = .grid
        await autoStack()
        await mergeAll(d)
        await whileAutoSyncIsOn()
        await cancelAndFailures(d)
        await export(d)
        await metadataFiles()
        print("listing suite: \(passed) passed, \(failures) failed")
    }

    /// Metadata ▸ Save Metadata to File, a change to everything, Read Metadata from File, and one ⌘Z.
    func metadataFiles() async {
        let two = Array(m.items.filter { !$0.isVirtualCopy && !$0.isVideo }.prefix(2)), ids = Set(two.map(\.id))
        guard two.count == 2 else { check(false, "two photos to save"); return }
        let was = Dictionary(uniqueKeysWithValues: two.map { ($0.id, try? Data(contentsOf: $0.master)) })
        m.select(two[0].id); m.selection = ids
        func marks(_ rating: Int, _ keyword: String, _ title: String) -> [(PhotoItem, LibraryMetadata)] {
            two.map { var x = m.metadata($0.id); x.rating = rating; x.keywords = [keyword]; x.texts.title = title; return ($0, x) }
        }
        m.changeMarks(marks(4, "Listing", "Kitchen"), name: "Marks")
        m.changeEach(ids, label: "Exposure") { _, e in var e = e; e.light.exposure = 0.4; e.light.shadows = 30; return e }
        m.saveMetadataToFile()
        await wait("the .xmp files") { two.allSatisfy { FileManager.default.fileExists(atPath: MetadataFiles.file(for: $0.master).path) } }
        await settle(300)
        check(m.catalog.toast?.text.hasPrefix("Saved metadata to 2 files") == true && m.alert == nil, "both saved: \(m.catalog.toast?.text ?? "-")")
        check(two.allSatisfy { (try? Data(contentsOf: $0.master)) == was[$0.id] }, "the photos themselves are as they were")
        let files = two.map { MetadataFiles.file(for: $0.master) }, saved = files.map { try? Data(contentsOf: $0) }
        m.changeMarks(marks(1, "Other", "Hall"), name: "Marks")
        m.changeEach(ids, label: "Exposure") { _, e in var e = e; e.light.exposure = -1; return e }
        // (a rating changed here goes into a RAW's .xmp at once: another program has written these since)
        LibraryCatalog.finishWrites()
        for (f, d) in zip(files, saved) { try? d?.write(to: f) }
        m.readMetadataFromFile()
        func isRead(_ i: PhotoItem) -> Bool { let x = m.metadata(i.id); return x.rating == 4 && x.keywords == ["Listing"] && m.settings(for: i.id).light.exposure == 0.4 }
        func isChanged(_ i: PhotoItem) -> Bool { let x = m.metadata(i.id); return x.rating == 1 && x.keywords == ["Other"] && x.texts.title == "Hall" && m.settings(for: i.id).light.exposure == -1 }
        await wait("the reading") { two.allSatisfy(isRead) }
        check(two.allSatisfy(isRead) && two.allSatisfy { m.settings(for: $0.id).light.shadows == 30 }, "rating, keywords and sliders come back")
        check(two.allSatisfy { m.metadata($0.id).texts.title == nil && m.photoInfo($0).texts.title == "Kitchen" }, "and the title: \(m.photoInfo(two[0]).texts.title ?? "-")")
        await settle(500)
        snap("metadata-read")
        m.undoLast()
        check(two.allSatisfy(isChanged), "one ⌘Z takes all of it back")
        m.redoLast()
        check(two.allSatisfy(isRead), "and ⇧⌘Z puts it back")
        // one with nothing beside it stays as it is
        if let third = m.items.first(where: { !ids.contains($0.id) && !$0.isVirtualCopy && LibraryMetadataXMP.sidecar(for: $0.master) == nil }) {
            m.select(third.id); m.selection = [third.id]
            let before = m.metadata(third.id)
            m.readMetadataFromFile()
            await settle(400)
            check(m.metadata(third.id) == before && m.catalog.toast?.text.contains("has no metadata") == true, "a photo with none says so: \(m.catalog.toast?.text ?? "-")")
        }
    }

    func autoStack() async {
        m.openAutoStack()
        guard let s = m.autoStack else { check(false, "Auto-Stack by Capture Time… opens"); return }
        await wait("the plan") { s.plan != nil && !s.working }
        check(s.method == .time && s.seconds == 60, "it starts at capture time, 0:01:00")
        check(s.plan?.summary == "1 stack, 0 unstacked", "a minute between stacks makes one of the whole listing: \(s.plan?.summary ?? "-")")
        s.seconds = 0
        await wait("the plan") { !s.working }
        check(s.plan?.summary == "0 stacks, \(Self.rooms * 3) unstacked", "the count follows the slider: \(s.plan?.summary ?? "-")")
        s.seconds = 60
        await settle(400)
        snap("auto-stack-time")
        s.method = .bracket
        await wait("the plan") { !s.working }
        check(s.plan?.summary == "\(Self.rooms) stacks, 0 unstacked", "by exposure bracket it's one per room: \(s.plan?.summary ?? "-")")
        await settle(400)
        snap("auto-stack-bracket")
        s.apply(to: m); m.autoStack = nil
        await settle()
        check(m.visibleItems.map(\.id.lastPathComponent) == (1...Self.rooms).map { "DSC0\($0)-2.jpg" }, "the middle exposures stand for them: \(m.visibleItems.map(\.id.lastPathComponent))")
        m.undoLast()
        check(m.visibleItems.count == Self.rooms * 3, "one Undo takes all of it back")
        m.redoLast()
        check(m.visibleItems.count == Self.rooms, "and Redo makes it again")
        m.foldAllStacks(false)
        check(m.visibleItems.count == Self.rooms * 3, "Expand All Stacks")
        m.foldAllStacks(true)
        check(m.visibleItems.count == Self.rooms, "Collapse All Stacks")
        snap("stacked-grid")
    }

    func mergeAll(_ d: URL) async {
        let merge = PhotoMergeController.shared, batch = StackMergeBatch.shared
        m.selection = Set(m.visibleItems.prefix(3).map(\.id))
        merge.open(.hdr, model: m)
        check(merge.kind == nil && merge.running == 1, "HDR… with several stacks selected merges them without the dialog")
        merge.open(.hdr, model: m)                                  // a second press while it runs
        check(merge.running == 1, "pressed again, it doesn't start twice")
        await wait("the second stack") { (ActivityCenter.shared.running.first?.fraction ?? 1) > 0 }
        snap("merging")
        await wait("the merges") { merge.running == 0 }
        await settle()
        check(batch.last.compactMap(\.output).count == 3 && batch.report == nil, "3 stacks merged")
        check(m.visibleItems.map(\.id.lastPathComponent).filter { $0.contains("HDR") } == (1...3).map { "DSC0\($0)-1-HDR.dng" }, "each on top of its stack: \(m.visibleItems.map(\.id.lastPathComponent))")
        check(m.visibleItems.count == Self.rooms, "and no stack grew a second top")
        check(m.selection == Set(m.visibleItems.prefix(3).map(\.id)), "the new photos are selected")
        check(m.stackPositions[item("DSC01-1-HDR.dng")!.id].map { $0 == (1, 4) } == true, "1 of 4")
        // all of them: the three merged already are left alone
        m.selection = Set(m.visibleItems.map(\.id))
        merge.headless(.hdr, model: m)
        await wait("the merges") { merge.running == 0 }
        await settle()
        let made = (try? FileManager.default.contentsOfDirectory(atPath: d.path))?.filter { $0.hasSuffix(".dng") } ?? []
        check(made.count == Self.rooms, "all selected: only the rest are merged (\(made.count) merges)")
        check(batch.report?.summary == "2 stacks merged, 3 already merged", "and it says so: \(batch.report?.summary ?? "-")")
        await settle(500)
        snap("already-merged")
        batch.report = nil
        await settle(400)
        snap("merged-grid")
    }

    /// The average red of a picture (0…255).
    func red(_ cg: CGImage?) -> Double {
        guard let cg else { return -1 }
        var px = [UInt8](repeating: 0, count: 4)
        CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
            .draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(px[0])
    }

    /// The merges' thumbnails show them as Develop does; Auto Sync never reaches a merge, or from one.
    func whileAutoSyncIsOn() async {
        let merges = m.items.filter { $0.master.pathExtension == "dng" }
        check(merges.allSatisfy { !m.settings(for: $0.id).isDefault }, "the merges have their Auto Settings")
        await wait("the merges' thumbnails") { merges.allSatisfy { self.m.developed[$0.id] != nil } }
        for i in merges.prefix(2) {
            let got = red(m.developed[i.id].flatMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }), want = red(DevelopedThumbnail.render(i.master, isRAW: true, m.settings(for: i.id)))
            check(want > 0 && abs(got - want) < 4, "\(i.master.lastPathComponent)'s thumbnail is the merge developed (\(Int(got)), \(Int(want)))")
        }
        // two stacks merged again with Auto Sync on, one of them under a slider's drag
        let tops = m.visibleItems.prefix(3).map(\.id)
        let before = Dictionary(uniqueKeysWithValues: m.items.map { ($0.id, m.settings(for: $0.id)) })
        m.select(tops[0]); m.selection = Set(tops)
        await wait("the photo") { self.m.source?.url == self.m.current?.master }
        m.autoSync = true
        let jobs = StackMergeBatch.stacks(selectedIn: m), merge = PhotoMergeController.shared
        m.beginChange()
        var e = m.edit; e.light.shadows = 11; m.edit = e
        StackMergeBatch.shared.start(Array(jobs.prefix(2)), model: m, options: HDRMergeOptions(), again: true)
        await wait("the merges") { merge.running == 0 }
        await settle()
        check(m.currentID == tops[0] && m.isChanging, "the photo under a slider's drag stays while its stack is merged")
        e = m.edit; e.light.shadows = 12; m.edit = e
        m.endChange()
        await settle()
        let new = m.items.filter { before[$0.id] == nil }
        check(new.count == 2 && new.allSatisfy { m.metadata($0.id).stack?.top == true }, "the new merges are in when it's let go (\(new.count))")
        check(tops.allSatisfy { m.settings(for: $0).light.shadows == 12 }, "the drag went to the three photos selected")
        let made = new.map { ($0, Sidecar.peek(for: $0.id) ?? EditSettings()) }
        check(made.allSatisfy { m.settings(for: $0.0.id) == $0.1 && $0.1.light.shadows != 12 }, "and not to the merges")
        check(before.allSatisfy { id, s in tops.contains(id) || m.settings(for: id) == s }, "no other photo got settings, a merge's or the drag's")
        check(!m.autoSyncActive, "the merges aren't selected for Auto Sync with the rest")
        await wait("the photo") { self.m.source?.url == self.m.current?.master }
        let now = Dictionary(uniqueKeysWithValues: m.items.map { ($0.id, m.settings(for: $0.id)) })
        m.change { $0.light.blacks = -7 }
        check(now.allSatisfy { id, s in id == m.currentID || m.settings(for: id) == s }, "a change to the merge that's shown stays on it")
        m.autoSync = false
    }

    func cancelAndFailures(_ d: URL) async {
        let merge = PhotoMergeController.shared, batch = StackMergeBatch.shared
        // start over: no merges, stacks by hand, one of them a photo of another size
        for f in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "dng" || f.lastPathComponent.hasSuffix(".photon.json") { try? FileManager.default.removeItem(at: f) }
        try? FileManager.default.removeItem(at: d.appendingPathComponent("DSC02-3.jpg"))
        try? PhotoMergeSynth.writeScene(to: d.appendingPathComponent("DSC02-3.jpg"), width: 300, height: 200)
        let other = dir.appendingPathComponent("elsewhere", isDirectory: true)
        try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try? PhotoMergeSynth.writeScene(to: other.appendingPathComponent("e.jpg"), width: 200, height: 120)
        m.open(other); await settle(400)
        m.open(d); await settle(1000)
        for k in 1...Self.rooms {
            let ids = (1...3).compactMap { item("DSC0\(k)-\($0).jpg")?.id }
            m.select(ids[0]); m.selection = Set(ids)
            m.groupIntoStack()
        }
        m.selection = Set(m.visibleItems.prefix(2).map(\.id))
        merge.open(.hdr, model: m)
        await wait("the merges") { merge.running == 0 }
        await settle()
        check(batch.report?.missing.first?.reason?.contains("same size") == true && batch.last.compactMap(\.output).count == 1, "one that can't be merged is named with the reason, and the other is done: \(batch.report?.missing.first?.reason ?? "-")")
        snap("failed")
        batch.report = nil
        m.selection = Set(m.visibleItems.suffix(3).map(\.id))
        merge.open(.hdr, model: m)
        await wait("the second") { (ActivityCenter.shared.running.first?.fraction ?? 1) > 0 }
        ActivityCenter.shared.running.first?.cancel()
        await wait("the cancel") { merge.running == 0 }
        await settle()
        let n = batch.last.compactMap(\.output).count
        check((1...2).contains(n) && ActivityCenter.shared.running.isEmpty, "Cancel stops it and keeps the \(n) finished")
        check(m.visibleItems.count == Self.rooms, "the stacks are whole")
        batch.report = nil
        await settle(300)
    }

    func export(_ d: URL) async {
        m.selection = Set(m.visibleItems.map(\.id))
        m.exportSheet = true
        await wait("the dialog", seconds: 5) { ExportHarness.session != nil }
        guard let s = ExportHarness.session else { check(false, "Export… opens"); return }
        s.options.naming = FileNameTemplate("{date:yyyy-MM-dd}-{text}-{seq:3}", text: "12-Maple-Street")
        await settle(1200)
        snap("export-dialog")
        s.options.resize = .widthHeight
        s.options.sharpening = OutputSharpening(.matte, .high)
        await settle(500)
        for (n, at) in [(1, 0.55), (2, 1.0)] { scrollSheet(to: at); await settle(500); snap("export-dialog-\(n)") }
        s.editingTemplate = true
        await settle(900)
        if let v = NSApp.windows.compactMap(\.attachedSheet?.attachedSheet).first?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("snapshots/template-editor.png"))
        } else { check(false, "the Filename Template Editor opens") }
        s.editingTemplate = false
        await settle(700)
        let mls = ExportPreset.builtIns[0], insta = ExportPreset.builtIns[4]
        s.show(mls)
        check(s.options.resizeValue == 2048 && s.destination.subfolder == "Exports/MLS", "a click on a preset shows its settings")
        s.options.naming = FileNameTemplate("{text}-{seq:2}", text: "Maple")
        check(s.edited, "changed settings are marked")
        s.add("Maple MLS")
        check(s.presets.map(\.name) == ["Maple MLS"] && s.problem == nil, "Add… keeps them as a preset")
        s.add("maple mls")
        check(s.problem != nil && s.presets.count == 1, "a second of the same name is refused: \(s.problem ?? "-")")
        s.problem = nil
        s.ticked = [s.presets[0].id, insta.id]
        check(s.options.stripLocation && s.options.removePeople && s.options.metadata == .allExceptCamera, "Photon's property presets leave out camera data, location and people")
        await settle(1500)                                          // the switches slide
        snap("export-presets")
        s.begin(m.items.filter { m.selection.contains($0.id) }, model: m)
        await wait("the export") { s.outcomes != nil }
        await settle(500)
        snap("export-done")
        func files(_ f: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: d.appendingPathComponent("Exports/\(f)").path)) ?? []).sorted() }
        check(files("MLS") == (1...Self.rooms).map { String(format: "Maple-%02d.jpg", $0) }, "the first into its own folder, named by its template: \(files("MLS"))")
        check(files("Instagram").count == Self.rooms, "the second into its: \(files("Instagram"))")
        // the same again asks first
        s.outcomes = nil
        s.begin(m.items.filter { m.selection.contains($0.id) }, model: m)
        check(s.asking != nil && !s.running, "files that are there already are asked about")
        if let list = s.asking { s.run(list, m.items.filter { m.selection.contains($0.id) }, model: m) }
        await wait("the export") { s.outcomes != nil }
        check(files("MLS").count == Self.rooms * 2 && files("MLS").contains("Maple-01 2.jpg"), "Use Unique Names numbers them")
        m.exportSheet = false
        await settle(400)
    }
}
