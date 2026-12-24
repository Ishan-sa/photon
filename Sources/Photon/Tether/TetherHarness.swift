import AppKit
import PhotonCore
import SwiftUI

/// Tethered Capture and Auto Import on a made-up camera, driven as a person would:
///   --lr-tether-suite <dir>   prints PASS/FAIL lines and leaves snapshots in <dir>/snapshots.
/// The real camera browser is never started: `TetherHardware` refuses in a check run, which is checked too.
enum TetherHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-tether-suite"), i + 1 < a.count else { return }
        await TetherSuite(dir: URL(fileURLWithPath: a[i + 1], isDirectory: true), m: model).run()
    }
}

@MainActor private final class TetherSuite {
    let dir: URL, m: LibraryModel
    let t = TetherController.shared, auto = AutoImportController.shared
    var passed = 0, failed = 0
    init(dir: URL, m: LibraryModel) { self.dir = dir; self.m = m }

    func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if ok { passed += 1 } else { failed += 1 } }
    func settle(_ ms: Int = 400) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ what: String, seconds: Int = 20, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 20) where !done() { try? await Task.sleep(for: .milliseconds(50)) }
        if !done() { print("  (timed out waiting for \(what))") }
    }
    func snap(_ name: String) {
        Debug.snapshot(m, to: dir.appendingPathComponent("snapshots/\(name).png"))
        bar(name)
    }
    func bar(_ name: String) { if let v = t.panel?.contentView, t.panel?.isVisible == true { draw(v, name + ".bar") } }
    func draw(_ v: NSView, _ name: String) {
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("snapshots/\(name).png"))
    }
    /// A view of its own, never on screen.
    func draw(_ view: some View, _ name: String) async {
        let v = NSHostingView(rootView: view.background(Color(white: 0.16)).environment(\.colorScheme, .dark))
        let w = QuietPanel(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: v.fittingSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = v
        await settle(200)
        draw(v, name)
    }
    func names(_ f: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: f.path)) ?? []).filter { !$0.hasPrefix(".") && !$0.hasSuffix(".photon.json") }.sorted() }
    /// Waits for everything on its way to be in the window.
    func landed() async { await t.session?.settle(); await settle(250) }
    var current: String { m.currentID?.lastPathComponent ?? "-" }

    func run() async {
        let fm = FileManager.default
        let other = dir.appendingPathComponent("other", isDirectory: true), out = dir.appendingPathComponent("out", isDirectory: true)
        for f in [other, out, dir.appendingPathComponent("snapshots")] { try? fm.createDirectory(at: f, withIntermediateDirectories: true) }
        for n in 1...3 { try? FakeCamera.picture("a.jpg", shade: UInt8(n * 50), width: 600, height: 400).write(to: other.appendingPathComponent("Old\(n).jpg")) }
        m.open(other)
        await wait("the folder") { self.m.items.count == 3 && self.m.source != nil }
        m.goToGrid(); await settle()

        // the real browser
        check(TetherHardware.refusal != nil, "a check run may not look for real cameras")
        t.model = m
        var o = ArrivalOptions(destination: out, session: "Studio")
        t.use(o)
        check(!t.isOn && m.alert?.contains("check run") == true, "and starting one says so, in words")
        m.alert = nil

        // the dialog
        let source = FakeCameraSource()
        t.makeSource = { source }
        try? MetadataPresetStore().save(MetadataPreset(name: "Studio Work", texts: PhotoTexts(creator: "Sample Name", copyright: "© Sample"), keywords: ["studio"]))
        o.naming = FileNameTemplate(TetherController.sessionSequence)
        o.segmentByShots = true; o.shot = "Shot 1"
        o.keywords = ["autumn"]; o.metadataPreset = "Studio Work"
        o.developPreset = Preset.builtIns.first { $0.name == "Punchy" }?.id
        t.showSettings(m)
        check(t.draft != nil && t.draft?.options.session == "Studio", "Start Tethered Capture… opens with the last session's settings")
        t.draft = nil; await settle(700)
        t.draft = ArrivalDraft(o, kind: .tether); await settle(900)
        snap("settings")
        t.draft = nil; await settle(700)
        await draw(MetadataPresetsSheet(chosen: .constant("Studio Work")), "metadata-presets")
        t.use(o)
        await settle(500)
        check(t.isOn && t.panel?.isVisible == true && t.session == nil, "the bar shows, with no camera yet")
        check(m.folder == other && current == "Old1.jpg", "and what's open stays until a photo comes")
        bar("no-camera")

        let cam = FakeCamera(name: "Test Camera A", settings: TetherSettings(shutter: "1/125", aperture: "f/8", iso: "200", whiteBalance: "Daylight"))
        cam.put("DSC00001.JPG", FakeCamera.picture("a.jpg"))
        source.plug(cam); await landed()
        check(t.session?.state == .ready && t.canShoot && t.session?.leftOnCard == 1, "a camera plugged in is picked up; the photo on its card stays there")
        bar("ready")

        LibraryHarness.press("f12"); await settle(200); await landed()
        await wait("the photo") { self.current == "Studio-001.JPG" && self.m.source != nil }
        let shot1 = out.appendingPathComponent("Studio/Shot 1")
        check(names(shot1) == ["Studio-001.JPG"], "F12 takes a picture: Studio-001.JPG in Studio/Shot 1")
        check(m.module == .library && m.viewLayout == .single && current == "Studio-001.JPG", "the Loupe shows it")
        if let id = m.currentID {
            let d = m.metadata(id)
            check(Set(d.keywords) == ["studio", "autumn"] && d.texts.creator == "Sample Name" && d.texts.copyright == "© Sample", "with the keywords and metadata preset")
            let want = Preset.builtIns.first { $0.name == "Punchy" }!.apply(to: EditSettings()).fitting(id)
            check(m.edit == want, "and the develop preset")
        }
        await settle(700)
        snap("first")

        m.goToGrid(); await settle(300)
        t.trigger(); await settle(200); await landed()
        check(current == "Studio-002.JPG" && m.viewLayout == .single && m.items.count == 2, "from the Grid, auto advance shows the next one large")
        m.goToDevelop(); await settle(300)
        t.trigger(); await settle(200); await landed()
        check(current == "Studio-003.JPG" && m.module == .develop, "in Develop it stays in Develop, on the new photo")

        LibraryHarness.press("cmd+t"); await settle(200)
        check(t.barHidden && t.panel?.isVisible == false && t.isOn, "⌘T hides the bar, the session goes on")
        LibraryHarness.press("cmd+t"); await settle(200)
        check(!t.barHidden && t.panel?.isVisible == true, "⌘T shows it again")
        t.barSmall = true; await settle(200); bar("small"); t.barSmall = false; await settle(200)

        LibraryHarness.press("cmd+shift+t"); await settle(800)
        check(t.askingShot, "⇧⌘T asks for the next shot's name")
        snap("new-shot")
        t.startShot(NewShotSheet.next("Shot 1")); await settle(700)
        t.setDevelop(nil)
        t.trigger(); await settle(200); await landed()
        let shot2 = out.appendingPathComponent("Studio/Shot 2")
        check(names(shot2) == ["Studio-004.JPG"] && m.items.count == 4 && current == "Studio-004.JPG", "its photos go in Shot 2's folder and join the session's")
        check(m.title.hasPrefix("Studio"), "the title is the session's (\(m.title))")
        check(m.edit == EditSettings().fitting(m.currentID!), "Develop Settings None: no edits on it")
        check(t.session?.frames == 4, "the bar counts the whole session's photos")

        // the cable
        cam.delay = 0.15
        cam.pullCable(afterBytes: 900)
        cam.press([("DSC00201.JPG", FakeCamera.picture("a.jpg", shade: 90, width: 900, height: 600)), ("DSC00202.JPG", FakeCamera.picture("a.jpg", shade: 140))])
        await settle(100); bar("receiving")
        await wait("the pull") { self.t.session?.state == .lost }; await landed()
        source.unplug(cam); await settle(200)
        check(t.session?.missing.count == 2 && m.items.count == 4, "a cable pulled midway: nothing half-arrived is shown, two are missing")
        bar("lost")
        let back = cam.replugged(); back.delay = 0
        back.put("DSC00203.JPG", FakeCamera.picture("a.jpg", shade: 200))
        source.plug(back); await landed()
        check(t.session?.missing.isEmpty == true && m.items.count == 7 && names(shot2).count == 4, "plugged in again, they come, with the one taken meanwhile")
        check(back.card.count == cam.card.count + 1, "nothing was taken off the card")

        // names and damage
        let a = FakeCamera.picture("a.jpg", shade: 30), b = FakeCamera.picture("a.jpg", shade: 230)
        back.press([("DSC00300.JPG", a)]); await landed()
        back.press([("DSC00300.JPG", b)]); await landed()
        let two = ["Studio-008.JPG", "Studio-009.JPG"].compactMap { try? Data(contentsOf: shot2.appendingPathComponent($0)) }
        check(two == [a, b], "the same name twice: two photos, neither replaced")
        back.press([("DSC00301.JPG", Data(repeating: 3, count: 3000))]); await landed(); await settle(700); await landed()
        check(t.trouble?.contains("DSC00301.JPG") == true && names(out.appendingPathComponent("Studio/Incomplete or Damaged")) == ["DSC00301.JPG"], "a damaged file is kept aside, and said")
        bar("damaged")
        t.dismissTrouble()

        // auto advance off; something else open
        var off = t.options; off.autoAdvance = false; t.use(off)
        let was = current, n = m.items.count
        t.trigger(); await settle(200); await landed()
        check(current == was && m.items.count == n + 1, "Disable Auto Advance: it joins the photos, the selection stays")
        off.autoAdvance = true; t.use(off)
        m.open(other); await wait("the folder") { self.m.items.count == 3 }
        t.trigger(); await settle(200); await landed()
        check(m.items.count == 3 && m.catalog.toast?.text.contains("arrived") == true && t.isElsewhere, "with another folder open, it stays open and a line says what came")
        bar("elsewhere")
        t.showPhotos(); await settle(400)
        check(m.items.count == n + 2 && !t.isElsewhere, "Show Session Photos brings the session back")

        // a pair, the JPEG first
        let count = m.items.count
        back.press([("DSC00400.JPG", FakeCamera.picture("a.jpg", shade: 100, width: 120, height: 80))]); await landed()
        back.press([("DSC00400.ARW", FakeCamera.picture("a.arw", shade: 100, width: 120, height: 80))]); await landed()
        let pair = m.items.first { $0.companion != nil }
        check(m.items.count == count + 1 && pair?.master.pathExtension == "ARW" && m.currentID == pair?.id, "a RAW after its JPEG: one photo, the RAW's, still the one shown")
        await settle(300); m.alert = nil             // (the made-up RAW is too small to develop)

        // a camera macOS can't trigger
        let shy = FakeCamera(id: "fake-2", name: "Test Camera B", canTrigger: false)
        source.plug(shy); await settle(200)
        check(t.cameras.count == 2 && t.session?.cameraID == back.id, "a second camera is in the menu, the first stays in use")
        t.pick(shy); await landed()
        check(t.session?.cameraName == "Test Camera B" && !t.canShoot, "picked: no shutter button for it")
        bar("cannot-trigger")
        await draw(TetherHelp().padding(16).frame(width: 380), "help")
        shy.press([("IMG_0001.JPG", FakeCamera.picture("a.jpg", shade: 180))]); await landed()
        check(m.items.count == count + 2, "its own button still brings the photo")

        // the end, with one missing
        shy.pullCable(afterBytes: 100)
        shy.press([("IMG_0002.JPG", FakeCamera.picture("a.jpg", width: 400, height: 300))]); await landed()
        t.stop(); await wait("the end") { !self.t.isOn }; await settle(300)
        check(m.alert?.contains("IMG_0002.JPG") == true && t.panel == nil && !source.isLooking, "Stop names the photo that never came, and lets the cameras go")
        m.alert = nil
        let left = (try? fm.contentsOfDirectory(atPath: out.appendingPathComponent("Studio").path))?.filter { $0.hasPrefix(".photon") } ?? []
        check(left.isEmpty, "nothing temporary is left in the session's folder")

        await autoImport(other, out)
        m.flushSaves()
        print("tether suite: \(passed) passed, \(failed) failed")
    }

    func autoImport(_ other: URL, _ out: URL) async {
        let hot = dir.appendingPathComponent("hot", isDirectory: true)
        try? FileManager.default.createDirectory(at: hot, withIntermediateDirectories: true)
        auto.model = m; auto.every = 0.3
        auto.toggle(m); await settle(800)
        check(!auto.isOn && auto.draft != nil, "Enable Auto Import asks for its folder first")
        auto.draft = nil; await settle(600)
        var o = ArrivalOptions(destination: out, session: "Auto")
        o.keywords = ["import"]
        let full = ArrivalDraft(o, kind: .autoImport, watched: other), good = ArrivalDraft(o, kind: .autoImport, watched: hot)
        check(AutoImportController.problem(full, was: nil)?.contains("empty") == true, "a folder with photos in it isn't taken")
        check(AutoImportController.problem(good, was: nil) == nil, "an empty one is")
        auto.draft = good; await settle(900)
        snap("auto-import-settings")
        auto.draft = nil; await settle(600)
        auto.use(good); auto.toggle(m)
        check(auto.isOn && TetherPreferences.load().autoImport.enabled, "Enable Auto Import turns it on")
        let d = FakeCamera.picture("a.jpg", shade: 70, width: 500, height: 400), to = hot.appendingPathComponent("IE_0001.jpg")
        try? d.prefix(2000).write(to: to); await settle(700)
        check(names(out.appendingPathComponent("Auto")).isEmpty, "a file still being written isn't touched")
        try? d.write(to: to)
        await wait("the import", seconds: 15) { self.auto.count == 1 }; await settle(500)
        check(names(hot).isEmpty && names(out.appendingPathComponent("Auto")) == ["IE_0001.jpg"], "finished, it's moved to its destination")
        check(current == "IE_0001.jpg" && m.currentID.map { m.metadata($0).keywords } == ["import"], "and shown, with its keywords")
        await settle(500); snap("auto-imported")
        auto.toggle(m)
        check(!auto.isOn && !TetherPreferences.load().autoImport.enabled, "and off again")
    }
}
