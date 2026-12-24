import AppKit
import PhotonCore

/// Harness suite for Photos-mode features meeting each other (stacks, merges, collections, filters,
/// virtual copies, marks and undo, saving), run after the folder opens:
///   --lr-audit-suite <dir>   makes its own photos in <dir> (a scratch folder) and prints PASS/FAIL
///                            lines, ending with "audit suite: all passed" or how many failed
///   --lr-painter-suite <dir> only the Painter's part of it
/// Nothing is moved to the Trash. Run it with PHOTON_LIBRARY_DIR set to a scratch folder.
enum PhotosAuditHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        if let i = a.firstIndex(of: "--lr-painter-suite"), i + 1 < a.count {
            let suite = PhotosAuditSuite(dir: URL(fileURLWithPath: a[i + 1], isDirectory: true), m: model)
            await suite.painter()
            print(suite.failures == 0 ? "painter suite: all passed" : "painter suite: \(suite.failures) failed")
        }
        guard let i = a.firstIndex(of: "--lr-audit-suite"), i + 1 < a.count else { return }
        let suite = PhotosAuditSuite(dir: URL(fileURLWithPath: a[i + 1], isDirectory: true), m: model)
        await suite.run()
    }
}

@MainActor final class PhotosAuditSuite {
    let dir: URL, m: LibraryModel
    var failures = 0
    init(dir: URL, m: LibraryModel) { self.dir = dir; self.m = m }

    func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { failures += 1 } }
    func settle(_ ms: Int = 900) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ what: String, seconds: Int = 15, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 10) where !done() { try? await Task.sleep(for: .milliseconds(100)) }
        if !done() { print("  (timed out waiting for \(what))") }
    }
    func item(_ name: String) -> PhotoItem? { m.items.first { $0.id.lastPathComponent == name } }
    func names(_ list: [PhotoItem]) -> [String] { list.map(\.id.lastPathComponent) }
    func pick(_ list: String...) {
        let ids = list.compactMap { item($0)?.id }
        if let f = ids.first { m.select(f) }
        m.selection = Set(ids)
    }

    /// A folder of small photos.
    func folder(_ name: String, _ photos: [String]) -> URL {
        let d = dir.appendingPathComponent(name, isDirectory: true)
        let fm = FileManager.default
        try? fm.removeItem(at: d)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        for (i, p) in photos.enumerated() {
            let u = d.appendingPathComponent(p)
            let img = CIImage(color: CIColor(red: 0.2 + 0.05 * CGFloat(i % 12), green: 0.4, blue: 0.6)).cropped(to: CGRect(x: 0, y: 0, width: 240, height: 160))
            try? CIContext().writeJPEGRepresentation(of: img, to: u, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        return d
    }

    func run() async {
        await mergeInAFolder()
        await mergeAfterLeaving()
        await mergeInACollection()
        await mergeInASmartCollection()
        await enhanceKeepsEverything()
        await copiesInCollections()
        await filtersPerSource()
        await undoMarksAndBatches()
        await historyAcrossSources()
        await marksThenEverything()
        await readOnlyFolder()
        await randomEdits()
        await removeThenSwitch()
        await exportScope()
        await paintAnInvertedMask()
        await syncThumbnailsAndPlaces()       // PhotosAuditHarness+Sync.swift
        await smoothDrags()                   // PhotosAuditHarness+Drags.swift
        await painter()                       // PhotosAuditHarness+Painter.swift
        print(failures == 0 ? "audit suite: all passed" : "audit suite: \(failures) failed")
    }

    func bracket(in d: URL, _ name: String = "br") {
        let scene = dir.appendingPathComponent("scene.jpg")
        if !FileManager.default.fileExists(atPath: scene.path) { try? PhotoMergeSynth.writeScene(to: scene, width: 480, height: 320, seed: 5) }
        _ = try? PhotoMergeSynth.bracket(from: scene, to: d, name: name, evs: [-2, 0, 2], maxEdge: 480, shift: false, movingObject: false)
    }

    func brackets() -> [PhotoItem] { m.items.filter { $0.master.lastPathComponent.hasPrefix("br") && $0.master.pathExtension == "jpg" } }

    func merged() async {
        let c = PhotoMergeController.shared
        for _ in 0..<600 where c.running > 0 { try? await Task.sleep(for: .milliseconds(100)) }
        await settle(400)
    }

    // MARK: Merges

    func mergeInAFolder() async {
        let d = folder("shoot", ["a1.jpg", "z1.jpg", "z2.jpg"])
        bracket(in: d)
        m.open(d)
        await settle()
        // the folder's own order
        m.moveInUserOrder(item("z2.jpg")!.id, before: item("a1.jpg")!.id)
        m.setSort(.fileName, ascending: true)
        let title = m.title, count = m.items.count, key = m.sortKey
        let b = brackets()
        m.select(b[0].id); m.selection = Set(b.map(\.id))
        PhotoMergeController.shared.headless(.hdr, model: m)
        await merged()
        let out = PhotoMergeController.shared.lastOutput?.lastPathComponent ?? "-"
        check(m.items.count == count + 1, "a merge joins the open folder (\(out))")
        check(m.title == title, "the folder is still what's open after a merge (title “\(m.title)”, was “\(title)”)")
        check(m.sortKey == key, "its sort and User Order are still the folder's")
        let shown = names(m.visibleItems)
        check(shown == shown.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, "sorted by name, the merge is in its place: \(shown)")
        check(m.current?.id.lastPathComponent == out, "the merge is current")
    }

    func mergeAfterLeaving() async {
        let d = folder("shoot2", ["a1.jpg"])
        bracket(in: d)
        let other = folder("other", ["o1.jpg", "o2.jpg"])
        m.open(d)
        await settle(500)
        let b = brackets()
        m.selection = Set(b.map(\.id))
        PhotoMergeController.shared.headless(.hdr, model: m)
        m.open(other)
        let cur = m.currentID
        await merged()
        check(names(m.items) == ["o1.jpg", "o2.jpg"], "a merge finishing after another folder was opened stays out of it: \(names(m.items))")
        check(m.currentID == cur, "and the photo being edited stays current")
        m.open(d)
        check(m.items.contains { $0.master.lastPathComponent.hasSuffix("-HDR.dng") }, "it's there when its folder opens again")
    }

    func mergeInACollection() async {
        let d = folder("shoot3", ["a1.jpg", "a2.jpg"])
        bracket(in: d)
        m.open(d)
        await settle(500)
        let b = brackets()
        m.selection = Set(b.map(\.id))
        m.collections.createCollection("Brackets", in: nil, includeSelected: true, virtualCopies: false, makeTarget: false, model: m)
        guard let c = m.collections.lib.find("Brackets") else { check(false, "made a collection"); return }
        m.collections.show(c.id, model: m)
        await wait("the collection") { self.m.collections.active == c.id && self.m.items.count == 3 }
        m.selection = Set(m.items.map(\.id))
        PhotoMergeController.shared.headless(.hdr, model: m)
        await merged()
        check(m.title.hasPrefix("Brackets"), "the collection is still what's shown after a merge (title “\(m.title)”)")
        check(m.collections.active == c.id && m.items.count == 4, "the merge is shown with it")
        check(m.collections.lib[c.id]?.photos.count == 4, "and is in the collection, as in Lightroom (\(m.collections.lib[c.id]?.photos.count ?? 0) photos)")
        m.collections.delete(c.id, model: m)
    }

    func mergeInASmartCollection() async {
        let d = folder("shoot4", ["a1.jpg"])
        bracket(in: d)
        m.open(d)
        await settle(500)
        var rule = SmartRuleGroup()
        rule.items = [.rule(SmartRule(.rating, .is, "4"))]
        m.selection = Set(brackets().map(\.id))
        m.applyLibrary(.rating(4))
        guard let id = m.collections.createSmart("Fours", in: nil, rules: rule, model: m) else { check(false, "made a smart collection"); return }
        m.collections.show(id, model: m)
        await wait("the smart collection") { self.m.collections.active == id && self.m.visibleItems.count == 3 }
        let cur = m.currentID
        m.selection = Set(m.visibleItems.map(\.id))
        PhotoMergeController.shared.headless(.hdr, model: m)
        await merged()
        check(m.title.hasPrefix("Fours") && m.visibleItems.count == 3 && m.currentID == cur,
              "a merge that doesn't match a smart collection's rules doesn't show in it, and nothing hidden becomes current (\(m.visibleItems.count) shown)")
        m.collections.delete(id, model: m)
    }

    /// Enhance on a RAW (Raw Details needs no model) with edits, marks from XMP, a stack and a virtual copy.
    func enhanceKeepsEverything() async {
        let d = folder("enhance", ["n1.jpg"])
        let raw = d.appendingPathComponent("r1.dng")
        var img = PlanarImage(width: 320, height: 240)
        for i in img.data.indices { img.data[i] = 0.1 + 0.3 * Float(i % 320) / 320 }
        try? EnhanceDNGWriter.write(img, metadata: .init(make: "Test", model: "Camera", software: "Photon tests"), to: raw)
        try? """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4"/></rdf:RDF></x:xmpmeta>
        """.write(to: d.appendingPathComponent("r1.xmp"), atomically: true, encoding: .utf8)
        m.open(d)
        await settle(700)
        pick("r1.dng")
        await wait("the RAW") { self.m.source != nil }
        check(m.metadata(m.currentID!).rating == 4, "a RAW's XMP rating shows")
        m.change { $0.light.exposure = 0.5; $0.crop = CropRect(x: 0.1, y: 0.1, w: 0.5, h: 0.5) }
        m.createVirtualCopy()
        m.change { $0.light.contrast = 25 }
        let title = m.title
        let s = EnhanceSession(targets: [m.current!], previewSettings: m.edit)
        s.options = EnhanceOptions(denoise: false, rawDetails: true, createStack: true)
        var done = false
        s.run(model: m) { done = true }
        await wait("Enhance") { done }
        let out = item("r1-Enhanced-RD.dng")
        check(out != nil && m.title == title, "Enhance's photo joins the folder (title “\(m.title)”): \(names(m.items))")
        if let out {
            let e = m.settings(for: out.id)
            check(e.light.exposure == 0.5 && e.light.contrast == 25 && e.crop.w == 0.5, "with the virtual copy's edits and crop")
            m.select(out.id)
            await wait("the enhanced photo") { self.m.source?.url == out.master }
            check(m.source?.isHDR == false, "it opens as a RAW")
            check(m.metadata(out.id).stack?.top == true && m.metadata(item("r1.dng.copy-1")!.id).stack?.id == m.metadata(out.id).stack?.id, "stacked on the copy it was made from")
            check(m.metadata(item("r1.dng")!.id).rating == 4, "the original's XMP rating still shows")
        }
    }

    // MARK: Virtual copies in collections

    func copiesInCollections() async {
        let d = folder("copies", ["a.jpg", "b.jpg"])
        m.open(d)
        await settle(500)
        pick("a.jpg", "b.jpg")
        m.collections.createCollection("Copies", in: nil, includeSelected: true, virtualCopies: true, makeTarget: false, model: m)
        m.collections.createCollection("Masters", in: nil, includeSelected: false, virtualCopies: false, makeTarget: false, model: m)
        guard let c = m.collections.lib.find("Copies"), let o = m.collections.lib.find("Masters") else { check(false, "made collections"); return }
        m.collections.add([item("a.jpg")!.id, item("b.jpg")!.id], to: o.id, model: m)
        m.collections.show(c.id, model: m)
        await wait("the copies") { self.m.collections.active == c.id }
        check(names(m.items).sorted() == ["a.jpg.copy-1", "b.jpg.copy-1"], "a collection of new virtual copies shows them: \(names(m.items))")
        // editing one saves its sidecar in the folder, and the folder is looked at again
        m.change { $0.light.exposure = 0.5 }
        m.flushSaves()
        await settle(1500)
        check(names(m.items).sorted() == ["a.jpg.copy-1", "b.jpg.copy-1"], "and still after one is edited: \(names(m.items))")
        m.collections.show(o.id, model: m)
        await wait("the masters") { self.m.collections.active == o.id }
        m.change { $0.light.contrast = 10 }
        m.flushSaves()
        await settle(1500)
        check(names(m.items).sorted() == ["a.jpg", "b.jpg"], "a collection of two photos doesn't gain their virtual copies: \(names(m.items))")
        // removing one photo keeps what can be undone on the others
        m.select(item("a.jpg")!.id)
        m.change { $0.light.shadows = 20 }
        pick("b.jpg")
        _ = m.collections.removeSelectedFromActive(model: m)
        m.select(item("a.jpg")!.id)
        m.undoLast()
        check(m.edit.light.shadows == 0, "taking a photo out of a collection keeps the others' Undo (shadows \(m.edit.light.shadows))")
        m.collections.delete(c.id, model: m)
        m.collections.delete(o.id, model: m)
    }

    // MARK: Filters

    func filtersPerSource() async {
        let d = folder("filters", ["a.jpg", "b.jpg", "c.jpg"])
        m.open(d)
        await settle(500)
        pick("a.jpg")
        m.applyLibrary(.rating(5))
        pick("a.jpg", "b.jpg")
        m.collections.createCollection("Two", in: nil, includeSelected: true, virtualCopies: false, makeTarget: false, model: m)
        guard let c = m.collections.lib.find("Two") else { check(false, "made a collection"); return }
        m.collections.show(c.id, model: m)
        await wait("the collection") { self.m.collections.active == c.id }
        m.updateFilter { $0.rating = 5 }
        check(m.visibleItems.count == 1, "a filter in a collection")
        m.collections.leave(model: m)
        await settle(300)
        check(m.visibleItems.count == 3, "stays with the collection: the folder shows \(m.visibleItems.count) of 3")
        m.updateFilter { $0.rating = 5 }
        m.open(urls: [d.appendingPathComponent("c.jpg")])
        await settle(300)
        check(m.visibleItems.count == 1 && m.currentID != nil, "a photo opened by itself shows, whatever its folder's filter is (\(m.visibleItems.count) shown)")
        m.open(d)
        check(m.visibleItems.count == 1, "the folder keeps its own filter")
        m.clearFilter()
        m.collections.delete(c.id, model: m)
    }

    // MARK: Undo

    func undoMarksAndBatches() async {
        let d = folder("undo", ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])
        m.open(d)
        await settle(500)
        pick("a.jpg")
        m.change { $0.light.exposure = 1 }
        m.applyLibrary(.flag(.reject))
        m.undoLast()
        check(m.metadata(item("a.jpg")!.id).flag == .none && m.edit.light.exposure == 1, "⌘Z after a reject takes the flag back, not the exposure (flag \(m.metadata(item("a.jpg")!.id).flag), exposure \(m.edit.light.exposure))")
        m.redoLast()
        check(m.metadata(item("a.jpg")!.id).flag == .reject, "and ⇧⌘Z puts it back")
        m.undoLast(); m.undoLast()
        check(m.edit.light.exposure == 0, "then ⌘Z again undoes the exposure")
        m.redoLast()
        check(m.edit.light.exposure == 1, "⇧⌘Z redoes it")
        // Sync onto the others, and take it back
        pick("b.jpg"); m.change { $0.light.contrast = 30 }
        pick("a.jpg", "b.jpg", "c.jpg", "d.jpg")
        m.syncToSelected()
        check(m.settings(for: item("d.jpg")!.id).light.exposure == 1, "Sync Settings reached the others")
        m.undoLast()
        let back = ["b.jpg", "c.jpg", "d.jpg"].map { m.settings(for: item($0)!.id).light }
        check(back.allSatisfy { $0.exposure == 0 } && back[0].contrast == 30 && m.edit.light.exposure == 1,
              "one ⌘Z takes a Sync back from every photo (exposures \(back.map(\.exposure)), contrast \(back[0].contrast), current \(m.edit.light.exposure))")
        m.redoLast()
        check(["b.jpg", "c.jpg", "d.jpg"].allSatisfy { m.settings(for: item($0)!.id).light.exposure == 1 }, "⇧⌘Z syncs again")
        // paste, then one of them is edited on: that one keeps its later edit
        pick("c.jpg"); m.change { $0.light.blacks = -5 }
        pick("a.jpg", "b.jpg", "c.jpg", "d.jpg")
        m.undoLast()                        // a is current: the sync is the last thing that isn't c's own
        check(m.settings(for: item("c.jpg")!.id).light.blacks == -5, "undoing a Sync leaves a photo edited since as it is")
    }

    func historyAcrossSources() async {
        let d = folder("hist", ["a.jpg", "b.jpg"]), other = folder("hist2", ["x.jpg"])
        m.open(d)
        await settle(500)
        m.change { $0.light.exposure = 1 }
        m.change { $0.light.contrast = 20 }
        m.open(other)
        await settle(300)
        m.open(d)
        check(m.edit.light.contrast == 20 && m.canUndo, "coming back to a folder, its photos can still be undone")
        m.undoLast(); m.undoLast()
        check(m.edit.isDefault, "back to the start")
        // changed outside meanwhile: the old steps don't apply any more
        m.change { $0.light.exposure = 1 }
        m.open(other)
        var e = EditSettings(); e.light.exposure = -2
        try? Sidecar.save(e, for: d.appendingPathComponent("a.jpg"))
        m.open(d)
        check(m.edit.light.exposure == -2 && !m.canUndo, "a photo changed by another program meanwhile starts afresh")
    }

    // MARK: Marks on many photos

    func marksThenEverything() async {
        let many = (0..<160).map { String(format: "p%03d.jpg", $0) }
        let d = folder("many", many), other = folder("many2", ["x.jpg"])
        m.open(d)
        await settle(500)
        func disk(_ n: String) -> LibraryMetadata? { Sidecar.metadata(for: d.appendingPathComponent(n)) }
        m.selection = Set(m.items.map(\.id))
        m.applyLibrary(.rating(3))
        m.open(other)                                   // straight away
        check(many.allSatisfy { disk($0)?.rating == 3 }, "marks on 160 photos are all saved when another folder opens at once")
        m.open(d)
        m.selection = Set(m.items.map(\.id))
        m.applyLibrary(.rating(4))
        m.updateFilter { $0.rating = 5; $0.ratingOperator = .exactly }
        check(m.visibleItems.isEmpty, "a filter right after sees the new marks")
        m.clearFilter()
        m.selection = Set(m.items.map(\.id))
        m.applyLibrary(.flag(.pick))
        m.undoLast()
        LibraryCatalog.finishWrites()
        await settle(300)
        check(m.items.allSatisfy { m.metadata($0.id).flag == .none && m.metadata($0.id).rating == 4 }, "⌘Z right after marking 160 photos")
        check(many.allSatisfy { disk($0)?.flag == LibraryMetadata().flag && disk($0)?.rating == 4 }, "and on disk")
        // marks and edits to the same photos, saved as at quit
        m.selection = Set(m.items.map(\.id))
        m.applyLibrary(.label(.red))
        m.change { $0.light.exposure = 0.7 }
        m.applyLibrary(.rating(1))
        m.flushSaves()
        let cur = m.current!.master
        check(many.allSatisfy { disk($0)?.label == .red && disk($0)?.rating == 1 }, "marks, an edit and marks again, then quit: all saved")
        check((try? Sidecar.load(for: cur))??.light.exposure == 0.7, "with the edit")
    }

    func readOnlyFolder() async {
        let d = folder("readonly", ["a.jpg"]), other = folder("readonly2", ["x.jpg"])
        m.open(d)
        await settle(500)
        let fm = FileManager.default
        try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: d.path)
        m.change { $0.light.exposure = 1.25 }
        m.flushSaves()
        check(m.alert != nil && m.hasUnsavedEdits, "a read-only folder: told that the edit isn't saved")
        m.alert = nil
        m.open(other)
        m.open(d)
        check(m.edit.light.exposure == 1.25, "the edit is still there after looking at another folder (exposure \(m.edit.light.exposure))")
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d.path)
        m.flushSaves()
        check((try? Sidecar.load(for: d.appendingPathComponent("a.jpg")))??.light.exposure == 1.25 && !m.hasUnsavedEdits, "and saved once the folder can be written to")
        m.alert = nil
    }

    // MARK: Random edits

    struct RNG: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) } }

    /// Random edits, marks, copies, syncs and photo switches; then everything undone: each photo as it started.
    func randomEdits() async {
        for seed in 1...6 as ClosedRange<UInt64> {
            var r = RNG(s: seed &* 7919)
            let d = folder("random\(seed)", ["a.jpg", "b.jpg", "c.jpg"])
            m.open(d)
            await settle(250)
            pick("a.jpg"); m.change { $0.light.vibrance = 10 }; pick("b.jpg"); m.change { $0.detail.sharpenAmount = 40 }
            m.flushSaves(); m.open(folder("random-other", ["x.jpg"])); m.open(d)
            for it in m.items { m.select(it.id); m.clearHistory() }
            let ids = m.items.map(\.id)
            let start = ids.map { m.settings(for: $0) }, startMarks = ids.map { m.metadata($0) }
            var log: [String] = []
            for _ in 0..<60 {
                await wait("the photo") { self.m.source != nil }
                switch Int.random(in: 0..<16, using: &r) {
                case 0: let v = Double.random(in: -3...3, using: &r); m.change { $0.light.exposure = v }; log.append("exposure")
                case 1: m.nudgeSlider(up: Bool.random(using: &r), large: false); log.append("nudge")
                case 2: m.rotate(clockwise: Bool.random(using: &r)); log.append("rotate")
                case 3: m.toggleBlackAndWhite(); log.append("bw")
                case 4: m.addLayer(.exposure); log.append("layer")
                case 5: m.deleteSelectedLayer(); log.append("delete layer")
                case 6: m.select(ids.randomElement(using: &r)!); log.append("switch")
                case 7: m.copySettings(); log.append("copy")
                case 8: if m.canPaste { m.selection = Set(ids); m.pasteSettings(); log.append("paste all") }
                case 9: m.selection = Set(ids); m.syncToSelected(); log.append("sync")
                case 10: m.selection = Set(ids.shuffled(using: &r).prefix(2)).union([m.currentID!]); m.applyLibrary(.rating(Int.random(in: 0...5, using: &r))); log.append("rate")
                case 11: m.undoLast(); log.append("undo")
                case 12: m.redoLast(); log.append("redo")
                case 13: m.toggleCropLock(); log.append("crop lock")
                case 14: m.resetAll(); log.append("reset")
                default:
                    m.beginChange()                                // a mask painted, as a drag does it
                    m.beginMaskItem(.radial(cx: 0.5, cy: 0.5, rx: 0.2, ry: 0.2, feather: 0.5))
                    m.updateLastMaskItem(.radial(cx: 0.4, cy: 0.5, rx: 0.3, ry: 0.2, feather: 0.5))
                    m.endChange(); log.append("mask")
                }
            }
            // back through everything, on every photo, until nothing is left
            for _ in 0..<400 where ids.contains(where: { m.select($0); return m.canUndo }) { m.undoLast() }
            let end = ids.map { m.settings(for: $0) }, endMarks = ids.map { m.metadata($0) }
            check(end == start, "random \(seed): 60 random steps undone give every photo's settings back\(end == start ? "" : " (\(log.suffix(60).joined(separator: ", ")))")")
            check(endMarks == startMarks, "random \(seed): and its marks")
            m.flushSaves()
            check(ids.enumerated().allSatisfy { i, id in ((try? Sidecar.load(for: id)) ?? nil) ?? EditSettings() == start[i] }, "random \(seed): and on disk")
        }
    }

    /// Remove takes seconds (or a paid cloud call): moving on to the next photo meanwhile mustn't lose it.
    func removeThenSwitch() async {
        let d = folder("remove", ["a.jpg", "b.jpg"])
        m.open(d)
        await wait("the photo") { self.m.source != nil }
        m.removeEngineID = "content-aware"
        m.removeStrokes = [BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.1, hardness: 1)]
        m.applyRemove()
        let a = m.currentID!
        m.step(1)
        await wait("Remove", seconds: 240) { !self.m.removing }
        let fills = DocumentFactory.fills(of: m.settings(for: a))
        check(fills.count == 1 && m.edit.isDefault, "a Remove that finishes after stepping to the next photo is on the photo it was painted on (\(fills.count) fill, engine \(m.currentEngine?.id ?? "none"), alert \(m.alert ?? "-"))")
        check(m.selectedLayerID == nil, "and leaves the next photo alone")
        m.select(a)
        m.undoLast()
        check(m.edit.isDefault, "⌘Z there takes it back")
        // work finishing for a virtual copy that was deleted meanwhile doesn't bring it back
        let gone = VirtualCopy.id(for: d.appendingPathComponent("b.jpg"), index: 1)
        m.change(on: gone) { $0.light.exposure = 1 }
        m.flushSaves()
        check(VirtualCopy.indices(of: d.appendingPathComponent("b.jpg")).isEmpty, "a removed virtual copy stays removed")
    }

    // MARK: Export

    func exportScope() async {
        let d = folder("export", ["a.jpg", "b.jpg", "c.jpg"])
        m.open(d)
        await settle(500)
        pick("a.jpg"); m.applyLibrary(.flag(.reject))
        m.updateFilter { $0.flags = [.pick, .none] }
        check(names(m.exportAll) == ["b.jpg", "c.jpg"], "Export's “All” is what the filter shows, not the rejects it hides: \(names(m.exportAll))")
        m.clearFilter()
    }

    // MARK: Masks

    /// The brush, a gradient and a range on a mask after Invert: white shows, black hides.
    func paintAnInvertedMask() async {
        m.open(folder("masks", ["a.jpg"]))
        await wait("the photo") { self.m.source != nil }
        guard let src = m.source else { return check(false, "masks: no photo") }
        func dab(_ x: Double) -> MaskShape { .stroke(BrushStroke(points: [CurvePoint(x, 0.5)], size: 0.1, hardness: 1)) }
        func shown(_ x: Double) -> Int {
            guard let id = m.selectedLayerID, let g = Pipeline.layerMask(src, m.edit, layerID: id, maxDimension: nil) else { return -1 }
            var px: [Float] = [0, 0, 0, 0]
            HistogramWorker.context.render(g, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: (x * g.extent.width).rounded(), y: (g.extent.height / 2).rounded(), width: 1, height: 1), format: .RGBAf, colorSpace: nil)
            return Int((px[0] * 100).rounded())
        }
        m.selectedLayerID = nil
        m.beginMaskItem(dab(0.2)); m.endChange()                      // a new local adjustment, painted on the left
        guard let id = m.selectedLayerID else { return check(false, "masks: painting made no layer") }
        check(shown(0.2) == 100 && shown(0.8) == 0, "a brushed mask shows where it was painted: \(shown(0.2)), \(shown(0.8))")
        m.setMask(id) { $0.invert.toggle() }
        check(shown(0.2) == 0 && shown(0.8) == 100, "Invert turns it over: \(shown(0.2)), \(shown(0.8))")
        m.beginMaskItem(dab(0.8), erase: true); m.endChange()
        check(shown(0.8) == 0 && shown(0.5) == 100, "then erasing hides: \(shown(0.8)), \(shown(0.5))")
        m.beginMaskItem(dab(0.2)); m.endChange()
        check(shown(0.2) == 100 && shown(0.8) == 0, "and painting shows: \(shown(0.2)), \(shown(0.8))")
        m.undoLast()
        check(shown(0.2) == 0 && shown(0.8) == 0, "⌘Z takes the last stroke back: \(shown(0.2)), \(shown(0.8))")

        // Intersect Mask With
        func has(_ menu: [LRMenuItem]) -> Bool { menu.contains { $0.title == "Intersect Mask With" } }
        if let l = m.selectedLayer {
            check(has(LRContextMenu.maskPin(m, l)) && has(LRContextMenu.layer(m, l, rename: {})), "a mask's right-click menus have Intersect Mask With")
        }
        m.setMask(id) { $0 = Mask(base: 1) }
        func pick(_ title: String) { MaskIntersections.groups(m, id).joined().first { $0.title == title }?.run() }
        pick("Brush")
        check(m.tool == .brush && m.isIntersecting, "Intersect Mask With ▸ Brush takes the brush")
        m.beginMaskItem(dab(0.2)); m.endChange()
        m.beginMaskItem(dab(0.8)); m.endChange()
        check(shown(0.2) == 100 && shown(0.8) == 100 && shown(0.5) == 0, "its strokes together are what stays: \(shown(0.2)), \(shown(0.8)), \(shown(0.5))")
        m.tool = .eraser
        check(m.isIntersecting, "its eraser is still the intersection's")
        m.beginMaskItem(dab(0.8)); m.endChange()
        check(shown(0.2) == 100 && shown(0.8) == 0, "and takes away from it: \(shown(0.2)), \(shown(0.8))")
        m.tool = .brush; m.tool = .hand; m.tool = .brush
        check(!m.isIntersecting, "picking the brush again paints as usual")
        m.paintReveals = true
        m.beginMaskItem(dab(0.8)); m.endChange()
        check(shown(0.8) == 100, "so it shows more: \(shown(0.8))")
        pick("Linear Gradient")
        m.beginMaskItem(.linear(x1: 0.4, y1: 0.5, x2: 0.41, y2: 0.5)); m.updateLastMaskItem(.linear(x1: 0.5, y1: 0.5, x2: 0.6, y2: 0.5)); m.endChange()
        check(shown(0.2) == 100 && shown(0.8) == 0 && !m.isIntersecting, "a gradient keeps its side, once: \(shown(0.2)), \(shown(0.8))")
        m.setMask(id) { $0.invert.toggle() }
        check(shown(0.2) == 0 && shown(0.8) == 100, "Invert turns an intersection over: \(shown(0.2)), \(shown(0.8))")
        m.undoLast(); m.undoLast()
        check(shown(0.8) == 100, "⌘Z takes the intersection back: \(shown(0.8))")
        m.tool = .hand
    }
}
