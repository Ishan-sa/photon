import AppKit
import PhotonCore
import WebKit

/// `--lr-web-suite <scratch folder>`: the Web module in the hidden window: its page, its keys and its
/// export. Leaves the module up for the picture, and pictures of the page in the folder.
enum WebHarness {
    @MainActor static func run(_ a: [String], model m: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-web-suite"), a.indices.contains(i + 1) else { return }
        let out = URL(fileURLWithPath: a[i + 1], isDirectory: true), s = WebSession.shared, p = s.preview
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool, _ why: Any = "") { print(ok ? "PASS" : "FAIL", n, ok ? "" : why); if ok { passed += 1 } else { failed += 1 } }
        func until(_ seconds: Double = 15, _ done: () async -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if await done() { return true }; try? await Task.sleep(for: .milliseconds(30)) }
            return await done()
        }
        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
            _ = LRKeys.handle(e, down: true, model: m)
        }
        func js(_ code: String) async -> Any? { try? await p.view.evaluateJavaScript(code) }
        /// A change has made its page, and the page is up.
        func page(_ from: Int) async -> Bool { await until { p.pages > from && p.loaded == p.pages } }
        let broken = "[].filter.call(document.images, function (i) { return i.closest('figure') && !(i.complete && i.naturalWidth > 0); }).length"
        func shot(_ n: String) async {
            _ = await until(20) { await js(broken) as? Int == 0 }
            if let img = try? await p.view.takeSnapshot(configuration: nil), let t = img.tiffRepresentation, let d = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
                try? d.write(to: out.appendingPathComponent(n + ".png"))
            }
        }
        let n = m.visibleItems.count, windows = NSApp.windows.filter(\.isVisible).count
        guard n >= 3 else { print("web suite: 0 passed, 1 failed (needs three photos)"); return }

        s.use = .all
        s.gallery = WebGallery.builtIns[1].settings
        key(LRKeyCode.digits[7], [.command, .option])
        check("⌥⌘7 opens the module", m.module == .web)
        check("the page is up", await page(0))
        check("a cell a photo", await js("document.querySelectorAll('figure').length") as? Int == n)
        _ = await js("[].forEach.call(document.images, function (i) { i.loading = 'eager'; })")
        check("every thumbnail is a picture", await until(30) { await js(broken) as? Int == 0 }, await js(broken) ?? "?")
        _ = await js("document.querySelectorAll('figure a')[1].click()")
        check("a click shows the photo large", await until { await js("!document.getElementById('view').hidden && document.querySelector('#view img').naturalWidth > 400") as? Bool == true })
        await shot("large")
        _ = await js("document.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight' }))")
        check("→ is the next", await until { await js("document.querySelector('#view img').src === document.querySelectorAll('figure a')[2].href") as? Bool == true })
        _ = await js("document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))")
        check("Esc goes back", await js("document.getElementById('view').hidden") as? Bool == true)

        for (k, t) in WebGallery.builtIns.enumerated() {
            let was = p.pages
            var g = t.settings
            g.siteTitle = "Forest & Cars"; g.collectionTitle = "A <b>test</b>"; g.contactInfo = "Studio"; g.link = "studio@example.com"; g.title = k == 0 ? .none : .filename; g.caption = .exposure
            s.gallery = g
            let up = await page(was)
            let layout = await js("document.body.className") as? String, heading = await js("document.querySelector('h2').textContent") as? String
            check(t.name + ": its layout, and words are words", up && layout == t.settings.style.rawValue && heading == "A <b>test</b>")
            check(t.name + ": nothing sticks out", await js("document.documentElement.scrollWidth <= window.innerWidth") as? Bool == true)
            _ = await js("[].forEach.call(document.images, function (i) { i.loading = 'eager'; })")
            await shot(t.settings.style.rawValue)
        }
        var was = p.pages
        s.apply(WebGallery.builtIns[1])
        check("a template keeps what the site says", s.gallery.siteTitle == "Forest & Cars" && s.gallery.style == .grid)
        _ = await page(was)
        was = p.pages
        key(LRKeyCode.r, .command)
        check("⌘R reloads", await page(was))
        was = p.pages
        m.selection = [m.visibleItems[0].id, m.visibleItems[2].id]
        s.use = .selected
        _ = await page(was)
        check("Selected Photos", await js("document.querySelectorAll('figure').length") as? Int == m.items(.selected).count)
        s.use = .all
        s.gallery.link = "not a link"
        check("a link that isn't one is told", await until { s.problem != nil })
        s.gallery.link = "example.com"
        check("and put right", await until { s.problem == nil })

        s.gallery.largeSize = 800
        s.export(s.photos(m), to: out.appendingPathComponent("gallery", isDirectory: true), m)
        _ = await until(60) { s.exported != nil }
        let files = s.exported.flatMap { try? FileManager.default.subpathsOfDirectory(atPath: $0.url.path) } ?? []
        check("Export: the page and two pictures a photo", files.filter { $0.hasSuffix(".jpg") }.count == 2 * n && files.contains("index.html") && s.exported?.failed.isEmpty == true, files.count)
        // the folder by itself, as a phone shows it
        if let site = s.exported?.url {
            let phone = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
            phone.loadFileURL(site.appendingPathComponent("index.html"), allowingReadAccessTo: site)
            _ = await until { (try? await phone.evaluateJavaScript("document.readyState === 'complete' && document.querySelector('figure') !== null")) as? Bool == true }
            _ = try? await phone.evaluateJavaScript("[].forEach.call(document.images, function (i) { i.loading = 'eager'; }); 0")
            let all = await until(20) { (try? await phone.evaluateJavaScript("document.querySelectorAll('figure').length === \(n) && \(broken) === 0")) as? Bool == true }
            let fits = (try? await phone.evaluateJavaScript("document.documentElement.scrollWidth <= 390 && document.querySelector('figure').offsetTop === document.querySelectorAll('figure')[1].offsetTop")) as? Bool
            check("the folder works by itself, two across on a phone", all && fits == true, (all, fits as Any))
            if let img = try? await phone.takeSnapshot(configuration: nil), let t = img.tiffRepresentation, let d = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
                try? d.write(to: out.appendingPathComponent("phone.png"))
            }
        }
        s.saveTemplate("Suite", m)
        s.apply(WebGallery.builtIns[3])
        if let t = s.templates.first(where: { $0.name == "Suite" }) { s.apply(t) }
        check("a template saved comes back", s.gallery.largeSize == 800 && s.gallery.style == .grid && m.alert == nil)
        let had = s.gallery, called = s.template
        s.apply(WebGallery.builtIns.first { $0.settings.style != had.style }!)
        let applied = s.gallery
        for _ in 1...3 { s.gallery.largeSize += 1 }
        m.undoLast()
        check("⌘Z takes back a slider's drag", s.gallery == applied && applied != had)
        m.undoLast()
        check("then the template", s.gallery == had && s.template == called)
        m.redoLast()
        check("⇧⌘Z applies it again", s.gallery == applied)
        m.undoLast()
        check("no window was opened", NSApp.windows.filter(\.isVisible).count == windows)
        key(LRKeyCode.g)
        check("G is the Library", m.module == .library)
        m.goToWeb()
        try? await Task.sleep(for: .milliseconds(1500))
        print("web suite: \(passed) passed, \(failed) failed")
    }
}
