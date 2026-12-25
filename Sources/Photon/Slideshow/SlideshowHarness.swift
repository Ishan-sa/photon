import AppKit
import PhotonCore

/// `--lr-slideshow-suite <scratch folder>`: the Slideshow module, playing in the hidden window (never
/// on the screen), its keys and its exports. Leaves the module up for the picture.
/// `--lr-slideshow <template> [--lr-slideshow-photo name.jpg]`: only the module, for a picture.
enum SlideshowHarness {
    @MainActor static func run(_ a: [String], model m: LibraryModel) async {
        func value(_ f: String) -> String? { a.firstIndex(of: f).flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil } }
        if let n = value("--lr-slideshow") {
            m.goToSlideshow()
            if let t = Slideshow.builtIns.first(where: { $0.name == n }) { SlideshowSession.shared.apply(t) }
            SlideshowSession.shared.showGuides = false
            if let p = value("--lr-slideshow-photo"), let it = m.visibleItems.first(where: { $0.id.lastPathComponent == p }) { m.select(it.id) }
            try? await Task.sleep(for: .milliseconds(1500))
            return
        }
        guard let i = a.firstIndex(of: "--lr-slideshow-suite"), a.indices.contains(i + 1) else { return }
        let out = URL(fileURLWithPath: a[i + 1], isDirectory: true), s = SlideshowSession.shared
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func until(_ seconds: Double = 12, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
            return done()
        }
        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
            _ = LRKeys.handle(e, down: true, model: m)
        }
        let n = m.visibleItems.count
        guard n >= 3 else { print("slideshow suite: 0 passed, 1 failed (needs three photos)"); return }
        let windows = NSApp.windows.count

        key(LRKeyCode.digits[5], [.command, .option])
        check("⌥⌘5 opens the module", m.module == .slideshow)
        s.apply(Slideshow.builtIns[2])
        s.use = .all
        var q = s.show; q.slideLength = 0.5; q.crossfade = 0.2; q.panZoom = 50; q.repeats = true; q.random = false; s.show = q
        m.select(m.visibleItems[1].id)
        key(LRKeyCode.returnKey)
        check("Return plays", s.isPlaying)
        _ = await until { s.player?.stack.isEmpty == false }
        check("from the photo selected", s.player?.photoShown == m.visibleItems[1].id)
        let moved = await until { (s.player?.stack.last?.id ?? 0) >= n + 2 }
        check("it goes round and repeats", moved && s.player?.stack.count == 2)
        key(LRKeyCode.space)
        let at = s.player?.stack.last?.id
        try? await Task.sleep(for: .milliseconds(1100))
        check("Space pauses", s.player?.paused == true && s.player?.stack.last?.id == at)
        let was = s.player?.position ?? 0
        key(LRKeyCode.right)
        let next = await until { s.player?.position == (was + 1) % n }
        key(LRKeyCode.left)
        let back = await until { s.player?.position == was }
        check("→ and ← step", next && back)
        for _ in 0..<2 { key(LRKeyCode.right) }
        let twice = await until { s.player?.position == (was + 2) % n }
        check("two quick steps are two", twice)
        let shown = s.player?.photoShown
        key(LRKeyCode.escape)
        check("Esc ends it, on the photo it showed", !s.isPlaying && m.currentID == shown && m.module == .slideshow)
        key(LRKeyCode.g); key(LRKeyCode.returnKey, .command)
        check("⌘Return plays from Library", s.isPlaying)
        key(LRKeyCode.escape)
        s.play(m); key(LRKeyCode.h, .command)
        check("⌘H ends it first", !s.isPlaying)
        check("no window was opened", NSApp.windows.count == windows)

        s.show.repeats = false; s.show.intro.on = true; s.show.intro.text = "12 Maple Street"; s.show.ending.on = true
        s.preview(m)
        check("title screens are slides too", s.player?.count == n + 2)
        let done = await until(Double(n + 2) * 3) { !s.isPlaying }
        check("without Repeat it ends by itself", done)
        m.selection = [m.visibleItems[0].id, m.visibleItems[2].id]
        s.use = .selected
        check("Selected Photos", s.items(m).count >= 2 && s.items(m).count < n || n == 3)
        s.use = .all

        s.show.caption = .filename; s.show.panZoom = 0
        for pdf in [true, false] {
            let url = out.appendingPathComponent(pdf ? "show.pdf" : "show"), before = s.exported?.url
            s.export(s.photos(m), pdf ? .pdf : .jpegs, size: CGSize(width: 960, height: 540), quality: 80, to: url, m)
            let ok = await until(60) { s.exported?.url != before }
            let count = pdf ? CGPDFDocument(url as CFURL)?.numberOfPages : try? FileManager.default.contentsOfDirectory(atPath: s.exported?.url.path ?? "").count
            check(pdf ? "Export PDF: a page a slide" : "Export JPEG: a file a slide", ok && count == n + 2)
        }
        do {
            let url = out.appendingPathComponent("show.mp4"), keep = s.show
            s.show.slideLength = 0.5; s.show.crossfade = 0.3; s.show.panZoom = 60
            s.export(s.photos(m), .video, size: CGSize(width: 960, height: 540), quality: 0, to: url, m)
            let ok = await until(90) { s.exported?.url == url }, i = VideoInfo.read(url)
            check("Export Video: the show as a movie (\(i.duration) s)", ok && i.size == CGSize(width: 960, height: 540) && abs(i.duration - 0.8 * Double(n + 2)) < 0.1)
            s.show = keep
        }
        s.saveTemplate("Suite", m)
        s.apply(Slideshow.builtIns[1])
        if let t = s.templates.first(where: { $0.name == "Suite" }) { s.apply(t) }
        check("a template saved comes back", s.show.caption == .filename && s.show.intro.text == "12 Maple Street" && m.alert == nil)
        let had = s.show, called = s.template
        s.apply(Slideshow.builtIns.first { $0.settings.background != had.background }!)
        let applied = s.show
        for _ in 1...3 { s.show.captionSize += 1 }
        m.undoLast()
        check("⌘Z takes back a slider's drag", s.show == applied && applied != had)
        m.undoLast()
        check("then the template", s.show == had && s.template == called)
        m.redoLast()
        check("⇧⌘Z applies it again", s.show == applied)
        m.undoLast()
        // for the picture
        s.apply(Slideshow.builtIns[a.contains("--lr-slideshow-fill") ? 1 : 0])
        try? await Task.sleep(for: .milliseconds(1500))
        print("slideshow suite: \(passed) passed, \(failed) failed")
    }
}
