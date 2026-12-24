import AppKit
import PhotonCore

/// Remove ▸ Distraction Removal and Visualize Spots, driven as a person would:
///   --lr-cleanup-suite <dir>   draws its own photos in <dir>, prints PASS/FAIL lines and leaves snapshots in <dir>/snapshots.
/// People need a photo of some: PHOTON_SUITE_PEOPLE=<jpg> is copied in and used; without it that part is skipped.
enum CleanupHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-cleanup-suite"), i + 1 < a.count else { return }
        await CleanupSuite(dir: URL(fileURLWithPath: a[i + 1], isDirectory: true), m: model).run()
    }
}

@MainActor private final class CleanupSuite {
    let dir: URL, m: LibraryModel
    var passed = 0, failed = 0
    init(dir: URL, m: LibraryModel) { self.dir = dir; self.m = m }

    func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if ok { passed += 1 } else { failed += 1 } }
    func settle(_ ms: Int = 600) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ what: String, seconds: Int = 120, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 20) where !done() { try? await Task.sleep(for: .milliseconds(50)) }
        if !done() { print("  (timed out waiting for \(what))") }
    }
    func snap(_ name: String) { Debug.snapshot(m, to: dir.appendingPathComponent("snapshots/\(name).png")) }
    func id(_ name: String) -> URL { m.items.first { $0.id.lastPathComponent == name }!.id }
    func strokes(_ e: EditSettings) -> [RetouchStroke] { e.layers.flatMap { l -> [RetouchStroke] in if case .retouch(let r) = l.adjustment { r.strokes } else { [] } } }

    /// Clicks a place on the photo (normalised, uncropped).
    func click(_ x: Double, _ y: Double) async -> Bool {
        let g = m.canvas
        guard let v = MetalPreview.current?.view, let h = v.window?.contentView?.bounds.height else { return false }
        let p = m.currentViewTransform.toView(CGPoint(x: x * g.full.width, y: y * g.full.height)), f = v.convert(v.bounds, to: nil)
        await LRMouseHarness.click(at: CGPoint(x: f.minX + p.x, y: h - f.maxY + p.y), count: 1)
        await settle(500)
        return true
    }

    static let specks: [CleanupScenes.Speck] = [
        .init(x: 0.30, y: 0.12, radius: 0.0034, blur: 0.004, depth: 0.22), .init(x: 0.62, y: 0.10, radius: 0.004, blur: 0.004, depth: 0.2),
        .init(x: 0.70, y: 0.33, radius: 0.003, blur: 0.004, depth: 0.24), .init(x: 0.46, y: 0.07, radius: 0.005, blur: 0.005, depth: 0.16),
    ]

    func run() async {
        let photos = dir.appendingPathComponent("photos", isDirectory: true), fm = FileManager.default
        try? fm.removeItem(at: photos)
        try? fm.createDirectory(at: photos, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dir.appendingPathComponent("snapshots"), withIntermediateDirectories: true)
        for (n, k) in [("a", CleanupScenes.Kind.livingRoom), ("b", .kitchen), ("c", .bedroom)] {
            var s = CleanupScenes.make(k, seed: 3, width: 2400)
            s.add(Self.specks)
            try? s.write(to: photos.appendingPathComponent(n + ".jpg"), fNumber: 11)
        }
        let people = ProcessInfo.processInfo.environment["PHOTON_SUITE_PEOPLE"].map { URL(fileURLWithPath: $0) }
        if let people { try? fm.copyItem(at: people, to: photos.appendingPathComponent("people.jpg")) }
        m.open(photos)
        await wait("the folder") { self.m.items.count == (people == nil ? 3 : 4) }
        m.goToDevelop()
        m.select(id("a.jpg"))
        await wait("the photo") { self.m.source != nil && self.m.currentID?.lastPathComponent == "a.jpg" }
        await settle(1200)
        await visualize()
        await dust()
        await several()
        await copied()
        if people != nil { await peopleGo() } else { print("SKIP people: no PHOTON_SUITE_PEOPLE") }
        m.flushSaves()
        print("cleanup suite: \(passed) passed, \(failed) failed")
    }

    func visualize() async {
        let c = m.cleanup
        LibraryHarness.press("a"); await settle(300)
        check(!c.visualize && m.tool == .hand, "A does nothing without the Remove tool")
        LibraryHarness.press("q"); await settle(400)
        check(m.tool == .remove, "Q picks Remove")
        snap("panel")
        LibraryHarness.press("a"); await settle(900)
        check(c.visualize, "A turns Visualize Spots on")
        snap("visualize-50")
        c.threshold = 80; await settle(900)
        snap("visualize-80")
        c.threshold = VisualizeSpots.defaultThreshold
        LibraryHarness.press("a"); await settle(400)
        check(!c.visualize && m.tool == .remove, "and off, with Remove still the tool")
    }

    func dust() async {
        let a = id("a.jpg"), c = m.cleanup, steps = m.history[a]?.undo.count ?? 0
        m.findDust()
        check(c.dustWork != nil, "Find Dust works in the background")
        await wait("dust") { c.dustWork == nil }
        await settle()
        guard let d = m.foundDust else { check(false, "it found something"); return }
        let hits = Self.specks.filter { s in d.spots.contains { hypot($0.x - s.x, $0.y - s.y) < 0.005 } }.count
        check(hits == 4 && d.spots.count == 4, "it finds the 4 specks and nothing else: \(hits) of \(d.spots.count)")
        check(m.edit.layers.isEmpty && (m.history[a]?.undo.count ?? 0) == steps, "finding changes nothing")
        snap("dust-found")
        if let s = d.spots.first {
            let ok = await click(s.x, s.y)
            check(ok && m.foundDust?.off == [0], "a click on a circle switches that spot off: \(m.foundDust?.off ?? [])")
            check(m.removeStrokes.isEmpty && !m.removing && m.edit.layers.isEmpty, "and paints nothing")
            snap("dust-one-off")
        }
        m.removeDust()
        await wait("healing") { c.dustWork == nil }
        await settle()
        check(strokes(m.edit).count == 3 && m.edit.layers.map(\.name) == ["Dust"], "Remove heals the three that are on, on a Dust layer: \(strokes(m.edit).count), \(m.edit.layers.map(\.name))")
        check((m.history[a]?.undo.count ?? 0) == steps + 1, "one step in History: \(m.history[a]?.undo.last?.label ?? "-")")
        check(m.foundDust == nil, "the circles go")
        snap("dust-removed")
        m.undoLast(); await settle(300)
        check(m.edit.layers.isEmpty, "⌘Z takes them back")
        m.redoLast(); await settle(300)
        check(strokes(m.edit).count == 3, "and ⇧⌘Z does it again")
        m.findDust()
        await wait("dust") { c.dustWork == nil }
        check(m.foundDust?.spots.count == 1, "looking again finds only the one left in: \(m.foundDust?.spots.count ?? -1)")
        m.flushSaves()
        check((try? Sidecar.load(for: a)).map { strokes($0).count } == 3, "the spots are in the sidecar")
    }

    func several() async {
        let c = m.cleanup, b = id("b.jpg"), d = id("c.jpg")
        m.select(b); m.selection = [b, d]
        await wait("the photo") { self.m.currentID == b && self.m.source != nil }
        await settle()
        check(m.dustTargets.count == 2, "with two photos selected both are looked at")
        m.findDust()
        await wait("dust") { c.dustWork == nil }
        await settle()
        check([b, d].allSatisfy { (c.dust[$0]?.spots.count ?? 0) >= 3 }, "found on both: \([b, d].map { c.dust[$0]?.spots.count ?? -1 })")
        snap("dust-several")
        m.removeDust()
        await wait("healing") { c.dustWork == nil }
        await settle()
        check([b, d].allSatisfy { strokes(m.settings(for: $0)).count >= 3 }, "healed on both: \([b, d].map { strokes(m.settings(for: $0)).count })")
        m.undoLast(); await settle(300)
        check([b, d].allSatisfy { m.settings(for: $0).layers.isEmpty }, "one ⌘Z takes both back")
        m.findDust(); c.cancel()
        await wait("cancel") { c.dustWork == nil }
        check(c.dust[b] == nil, "Cancel leaves nothing found")
    }

    func copied() async {
        let a = id("a.jpg"), b = id("b.jpg")
        m.select(a); m.selection = [a]; await settle()
        m.copySettings()
        m.select(b); m.selection = [b]; await settle()
        m.pasteSettings()
        await wait("the pasted spots") { !self.m.settings(for: b).hasPendingSpots && !self.strokes(self.m.settings(for: b)).isEmpty }
        let one = strokes(m.settings(for: a)), two = strokes(m.settings(for: b))
        check(two.count == one.count && two.allSatisfy { $0.finds && !$0.pending }, "Paste Settings brings the dust spots along: \(two.count)")
        check(zip(one, two).contains { abs($0.dx - $1.dx) > 1e-6 || abs($0.dy - $1.dy) > 1e-6 }, "and they find their own places to heal from")
        m.undoLast()
    }

    func peopleGo() async {
        let p = id("people.jpg"), c = m.cleanup
        m.select(p); m.selection = [p]
        await wait("the photo") { self.m.currentID == p && self.m.source != nil }
        await settle(900)
        m.removeEngineID = "content-aware"
        m.findPeople()
        await wait("people") { c.peopleWork == nil }
        await settle()
        guard let f = m.foundPeople, !f.all.isEmpty else { check(false, "people are found"); return }
        check(f.chosen == Set(f.all.filter { !$0.isSubject }.map(\.id)), "\(f.all.count) people found; those in the background are on: \(f.chosen.count)")
        snap("people-found")
        if let one = f.all.first(where: { !$0.isSubject }), let at = (0..<400).lazy.map({ i in CGPoint(x: one.box.minX + one.box.width * (0.3 + 0.4 * CGFloat(i % 20) / 20), y: one.box.minY + one.box.height * (0.2 + 0.5 * CGFloat(i / 20) / 20)) }).first(where: { one.contains($0) }) {
            _ = await click(at.x, at.y)
            check(m.foundPeople?.chosen.contains(one.id) == false && m.removeStrokes.isEmpty, "a click on someone switches them off")
            _ = await click(at.x, at.y)
            check(m.foundPeople?.chosen.contains(one.id) == true, "and on again")
        }
        let steps = m.history[p]?.undo.count ?? 0
        m.removePeople()
        await wait("the fill", seconds: 240) { c.peopleWork == nil }
        await settle(900)
        let layer = m.edit.layers.first
        check(layer?.name == "People" && (m.history[p]?.undo.count ?? 0) == steps + 1, "Remove fills them in on a People layer, in one step: \(m.edit.layers.map(\.name)) \(m.alert ?? "")")
        snap("people-removed")
        m.undoLast(); await settle(300)
        check(m.edit.layers.isEmpty, "⌘Z brings them back")
        check(ReflectionEngines.available().isEmpty == c.reflectionEngines.isEmpty, "Reflections shows only with an engine")
    }
}
