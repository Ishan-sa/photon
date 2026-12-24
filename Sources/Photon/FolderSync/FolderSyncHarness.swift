import AppKit
import PhotonCore
import SwiftUI

/// Sync Through a Folder with a second, made-up Mac, driven as a person would:
///   --lr-sync-suite <dir>   prints PASS/FAIL lines and leaves pictures in <dir>/snapshots.
enum FolderSyncHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-sync-suite"), i + 1 < a.count else { return }
        await FolderSyncSuite(dir: URL(fileURLWithPath: a[i + 1], isDirectory: true), m: model).run()
    }
}

@MainActor private final class FolderSyncSuite {
    let dir: URL, m: LibraryModel, c = FolderSyncController.shared
    var passed = 0, failed = 0
    let here: URL, there: URL, shared: URL, other: FolderSync
    init(dir: URL, m: LibraryModel) {
        self.dir = dir; self.m = m
        here = dir.appendingPathComponent("Pictures", isDirectory: true); there = dir.appendingPathComponent("Laptop/Shoot", isDirectory: true)
        shared = dir.appendingPathComponent("Shared Folder", isDirectory: true)
        other = FolderSync(FolderSyncEnvironment(library: dir.appendingPathComponent("Laptop/Library", isDirectory: true), folders: [there], macName: "Laptop", hardware: "made-up"))
    }

    func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if ok { passed += 1 } else { failed += 1 } }
    func settle(_ ms: Int = 400) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ what: String, seconds: Int = 30, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 20) where !done() { try? await Task.sleep(for: .milliseconds(50)) }
        if !done() { print("  (timed out waiting for \(what))") }
    }
    func snap(_ name: String) { Debug.snapshot(m, to: dir.appendingPathComponent("snapshots/\(name).png")) }
    /// The whole form at once, taller than a window shows it.
    func sheet(_ name: String, height: CGFloat = 1100) async {
        let v = NSHostingView(rootView: FolderSyncSheet(height: height, showsEarlier: true).environment(\.colorScheme, .dark))
        let w = QuietPanel(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = v
        await settle(500)
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("snapshots/\(name).png"))
    }
    /// The other Mac syncs, off the main thread as the app does.
    @discardableResult func laptop() async -> FolderSyncStatus? {
        let o = other
        return await Task.detached { try? o.sync() }.value
    }
    func now(_ r: FolderSyncRequest = .init()) async {
        await wait("the sync before") { !self.c.syncing }
        let n = c.runs
        c.syncNow(r)
        await wait("a sync") { self.c.runs > n && !self.c.syncing }
        await settle(150)
    }
    func a(_ n: Int) -> URL { here.appendingPathComponent("Photo\(n).jpg") }
    func b(_ n: Int) -> URL { there.appendingPathComponent("IMG_\(n).jpg") }
    func laptopEdit(_ n: Int, _ change: (inout EditSettings) -> Void) { var s = Sidecar.peek(for: b(n)) ?? EditSettings(); change(&s); try? Sidecar.save(s, for: b(n)) }

    func run() async {
        let fm = FileManager.default
        for f in [here, there, shared, other.environment.library, dir.appendingPathComponent("snapshots")] { try? fm.createDirectory(at: f, withIntermediateDirectories: true) }
        // the same photos on both, under other names in another folder
        for n in 1...6 {
            let d = FakeCamera.picture("a.jpg", shade: UInt8(n * 35), width: 900, height: 600)
            try? d.write(to: a(n)); try? d.write(to: b(n))
        }
        m.open(here)
        await wait("the folder") { self.m.items.count == 6 && self.m.source != nil }
        m.goToGrid(); await settle()

        // off
        check(!c.settings.on && !fm.fileExists(atPath: LibraryOrderStore.defaultFolder.appendingPathComponent("sync").path), "sync is off, and has left nothing in the library folder")
        c.show(m); await settle(900)
        check(c.showing, "File ▸ Sync Through a Folder… opens the dialog")
        snap("off")
        c.showing = false; await settle(600)

        // on
        let id = m.items[0].id
        m.goToDevelop(); await settle(300)
        m.changeTargets(label: "Exposure") { var e = $0; e.light.exposure = 1; return e }
        m.flushSaves()
        c.turnOn(here.appendingPathComponent("nothing")); await settle(500)
        check(c.trouble != nil && !c.settings.on, "a folder that isn't there: said, and sync stays off")
        c.settle = 0.5
        c.turnOn(shared)
        await wait("the first sync") { self.c.runs > 0 && !self.c.syncing }; await settle(200)
        check(c.settings.on && c.status.state == .upToDate && c.status.sent > 0, "turned on: this Mac's edit is in the folder (\(c.status.message))")
        check(FolderSync().appIsOpen, "photon-cli can tell that the app looks after it")

        try? other.setUp(folder: shared)
        let st = await laptop()
        check((st?.received ?? 0) > 0 && Sidecar.peek(for: b(1))?.light.exposure == 1, "the other Mac gets it, on the same photo under another name")

        // the app notices by itself
        laptopEdit(1) { $0.light.contrast = 25 }
        laptopEdit(2) { $0.light.exposure = -1; $0.light.contrast = 30 }
        try? Sidecar.saveMetadata(LibraryMetadata(rating: 4, flag: .pick, keywords: ["autumn"]), for: b(2))
        await laptop()
        await wait("the change to arrive") { self.m.edit.light.contrast == 25 && self.m.metadata(self.a(2)).rating == 4 }
        check(m.edit.light.contrast == 25 && m.edit.light.exposure == 1, "an edit from the other Mac shows in the open photo by itself, beside this one's")
        check(m.settings(for: m.items[1].id).light.exposure == -1 && m.metadata(m.items[1].id).keywords == ["autumn"], "another photo's edit, stars and keywords too")
        check(m.history[id]?.isEmpty == false, "it's a step in History, so Undo works")
        await settle(600); snap("arrived")

        // while a slider is held
        m.beginChange(); m.edit.light.shadows = 40
        laptopEdit(1) { $0.light.highlights = -30 }
        await laptop(); await now()
        check(m.edit.light.shadows == 40 && m.edit.light.highlights == 0 && Sidecar.peek(for: id)?.light.highlights == 0, "a photo whose slider is being dragged is left alone")
        m.endChange()
        await wait("both") { self.m.edit.light.highlights == -30 }
        m.flushSaves(); await now(); await laptop()
        check(m.edit.light.shadows == 40 && m.edit.light.highlights == -30 && Sidecar.peek(for: b(1))?.light.shadows == 40, "let go, both changes are on both Macs")

        // a clash
        m.changeTargets(label: "Exposure") { var e = $0; e.light.exposure = 2; return e }; m.flushSaves()
        laptopEdit(1) { $0.light.exposure = -2 }
        c.setPaused(true); await settle(300)
        await laptop()
        c.setPaused(false); await wait("the clash") { !self.c.conflicts.isEmpty && !self.c.syncing }; await settle(300)
        check(c.conflicts.count == 1 && c.conflicts.first?.choices.count == 2, "both changed the exposure: one conflict, both values listed")
        check(m.snapshots(for: id).count == 1, "the other look is a snapshot (\(m.snapshots(for: id).map(\.name)))")
        check(m.catalog.toast?.text.contains("two Macs") == true, "and a line says so")
        snap("clash")
        await laptop()
        c.show(m); await settle(900); snap("clash-dialog")
        await sheet("clash-form")
        c.showing = false; await settle(500)
        if let x = c.conflicts.first, let v = x.choices.first(where: { !$0.shown }) {
            let shown = m.edit.light.exposure
            c.settle(x, v)
            await wait("settled") { self.c.conflicts.isEmpty && !self.c.syncing && self.m.edit.light.exposure != shown }
            check(m.edit.light.exposure == -shown && c.conflicts.isEmpty, "Keep This on the other one: the photo has it")
        }
        await laptop(); await now(); await laptop()
        check(other.conflicts().isEmpty && Sidecar.peek(for: b(1))?.light == m.edit.light, "and the other Mac agrees")

        // copies and collections
        try? Sidecar.save({ var e = EditSettings(); e.light.exposure = 3; return e }(), for: VirtualCopy.id(for: b(3), index: 1))
        _ = try? CollectionStore(folder: other.environment.library).update { try $0.create("Selects", kind: .collection, photos: [self.b(1), self.b(3)]) }
        await laptop(); await now()
        await wait("the copy") { self.m.items.count == 7 }
        check(m.items.count == 7, "a virtual copy made on the other Mac is in the filmstrip")
        check(m.collections.lib.find("Selects")?.photos.count == 2, "its collection too, with this Mac's photos")
        m.goToGrid(); await settle(700); snap("grid")

        // the folder goes away
        let aside = dir.appendingPathComponent("aside")
        try? fm.moveItem(at: shared, to: aside); await now()
        check(c.status.state == .waiting && m.settings(for: a(2)).light.exposure == -1, "the folder isn't there: it waits (\(c.status.message))")
        await sheet("waiting", height: 760)
        try? fm.createDirectory(at: shared, withIntermediateDirectories: true); await now()
        check(c.status.question == .emptied && m.collections.lib.find("Selects")?.photos.count == 2, "an empty one in its place: asked, and nothing is deleted")
        await sheet("emptied", height: 760)
        try? fm.removeItem(at: shared); try? fm.moveItem(at: aside, to: shared); await now()
        check(c.status.state == .upToDate, "back again: up to date")

        // damaged, and not on this Mac
        try? FakeCamera.picture("a.jpg", shade: 250, width: 900, height: 600).write(to: there.appendingPathComponent("Only here.jpg"))
        try? Sidecar.save({ var e = EditSettings(); e.light.exposure = 1; return e }(), for: there.appendingPathComponent("Only here.jpg"))
        await laptop()
        let part = (try? fm.contentsOfDirectory(at: shared.appendingPathComponent("Photon Sync/macs/\(otherID)"), includingPropertiesForKeys: nil))?.first { $0.lastPathComponent.hasPrefix("photos-") }
        let whole = part.flatMap { try? Data(contentsOf: $0) }
        if let part, let whole { try? whole.prefix(whole.count / 2).write(to: part) }
        await now()
        check(c.status.state == .problem && !c.status.problems.isEmpty, "a file cut short is named and skipped (\(c.status.problems.first ?? "-"))")
        await sheet("problem")
        if let part, let whole { try? whole.write(to: part) }
        await now()
        check(c.status.photosWaiting == 1 && c.status.waitingNames == ["Only here.jpg"], "an edited photo that isn't here waits, by name")
        let asked = await Task.detached { try? FolderSync().askApp(wait: 20) }.value
        check(asked?.photosWaiting == 1, "photon-cli folder-sync now asks the open app, which syncs")
        c.show(m); await settle(600); await sheet("waits-and-earlier", height: 1500); c.showing = false; await settle(500)
        check(!c.earlier.isEmpty, "what was replaced here is kept (\(c.earlier.count))")

        // the main thread
        for n in 2...6 { for k in 0..<4 { laptopEdit(n) { $0.light.whites = Double(n + k) } } }
        await laptop()
        var gap = 0.0, last = Date(); let n = c.runs
        c.syncNow()
        while c.runs == n || c.syncing { try? await Task.sleep(for: .milliseconds(4)); gap = max(gap, Date().timeIntervalSince(last)); last = Date() }
        check(c.host.longest < 0.1, String(format: "the main thread was never held longer than %.0f ms for a photo (the longest gap in this sync: %.0f ms)", c.host.longest * 1000, gap * 1000))

        // stop
        c.stopSyncing(); await settle(500)
        check(!c.settings.on && !FolderSync().appIsOpen && m.settings(for: a(2)).light.exposure == -1 && fm.fileExists(atPath: shared.appendingPathComponent("Photon Sync").path), "stopped: every file stays")
        let r = c.runs
        laptopEdit(2) { $0.light.exposure = 5 }; await laptop(); await settle(2500)
        check(c.runs == r && m.settings(for: a(2)).light.exposure == -1, "and nothing comes in any more")
        print("sync suite: \(passed) passed, \(failed) failed")
    }
    private var otherID: String {
        let d = (try? Data(contentsOf: other.environment.library.appendingPathComponent("sync/device.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return d?["id"] as? String ?? "-"
    }
}
