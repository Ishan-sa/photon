import AppKit
import PhotonCore

/// `--lr-book-suite <scratch folder>`: the Book module in the hidden window: its layouts, its cells, its
/// keys, saved books and exports. Leaves Multi-Page up for the picture; `--lr-book-view spread` another.
enum BookHarness {
    @MainActor static func run(_ a: [String], model m: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-book-suite"), a.indices.contains(i + 1) else { return }
        let out = URL(fileURLWithPath: a[i + 1], isDirectory: true), s = BookSession.shared
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool, _ why: Any = "") { print(ok ? "PASS" : "FAIL", n, ok ? "" : why); if ok { passed += 1 } else { failed += 1 } }
        func until(_ seconds: Double = 12, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
            return done()
        }
        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
            _ = LRKeys.handle(e, down: true, model: m)
        }
        let n = m.visibleItems.count, paths = m.visibleItems.map(\.id.path), windows = NSApp.windows.filter(\.isVisible).count
        guard n >= 4 else { print("book suite: 0 passed, 1 failed (needs four photos)"); return }

        key(LRKeyCode.digits[4], [.command, .option])
        check("⌥⌘4 opens the module", m.module == .book)
        s.use = .all; s.auto = .onePerPage; s.looks = .multi
        await s.autoLayout(m)
        check("Auto Layout: a page a photo between the covers", s.book.pages.count == n + 2 && s.book.photos == paths)
        key(LRKeyCode.z, .command)
        check("⌘Z takes it back", s.book.pages.isEmpty)
        key(LRKeyCode.z, [.command, .shift])
        check("⇧⌘Z brings it again", s.book.pages.count == n + 2)

        key(LRKeyCode.right, .command)
        check("⌘→ is the next page", s.page == 1)
        key(LRKeyCode.right, [.command, .shift])
        key(LRKeyCode.n, [.command, .shift])
        check("a page goes in before the back cover", s.page == n + 1 && s.book.pages.count == n + 3 && s.book.pages.last?.layout == .full)
        s.setLayout(.oneLeftTwo)
        check("a photo dropped beside the cells takes the first empty one", s.drop(m.visibleItems[0].id, page: s.page, cell: nil) && s.cell == 0)
        _ = s.drop(m.visibleItems[1].id, page: s.page, cell: 2)
        let p = s.page
        s.change("Swap") { $0.swap(.init(p, 0), .init(p, 2)) }
        check("two photos change places", s.book[.init(p, 0)]?.photo == paths[1] && s.book[.init(p, 2)]?.photo == paths[0])
        s.cell = 0
        s.bind(cell: \.zoom, 1).wrappedValue = 2
        let was = s.book[.init(p, 0)]!
        s.pan(.init(p, 0), from: was, by: CGSize(width: 40, height: 5000), m)
        check("a photo is dragged in its cell and stops at its edge", s.book[.init(p, 0)]!.x < 0 && s.book[.init(p, 0)]!.y == -1, s.book[.init(p, 0)]!)
        key(LRKeyCode.delete)
        check("Delete takes it off the page, not out of the library", s.book[.init(p, 0)]?.photo == nil && m.visibleItems.count == n)
        key(LRKeyCode.escape)
        check("Esc lets the cell go", s.cell == nil)
        key(LRKeyCode.delete, [.command, .shift])
        check("⇧⌘Delete removes the page", s.book.pages.count == n + 2)
        key(LRKeyCode.r, .command)
        check("⌘R is Spread", s.looks == .spread)
        s.turn(to: 2); key(LRKeyCode.right, .command)
        check("and goes by spreads", s.page == 4, s.page)
        key(LRKeyCode.t, .command)
        check("⌘T is Single Page", s.looks == .single)

        s.turn(to: 0)
        s.bind(page: \.text, "").wrappedValue = "Forest & Cars"
        s.bind(\.photoText).wrappedValue = .filename; s.bind(\.pageNumbers).wrappedValue = .corner; s.bind(\.resolution).wrappedValue = 72
        s.flush()
        s.save(as: "Suite", m)
        check("a saved book is open from then on", s.name == "Suite" && s.saved.map(\.name) == ["Suite"])
        s.bind(\.background).wrappedValue = .init(0.1, 0.1, 0.1)
        s.openUnsaved()
        check("its changes are its own", s.name == nil && s.book.background == .white && s.book.pages.count == n + 2)
        if let t = s.saved.first { s.open(t) }
        check("and are there when it's opened", s.book.background.r == 0.1 && s.book.pages[0].text == "Forest & Cars" && m.alert == nil)
        s.save(as: "suite", m)
        check("a name is used once", m.alert != nil)
        m.alert = nil

        for pdf in [true, false] {
            let url = out.appendingPathComponent(pdf ? "book.pdf" : "book"), before = s.exported?.url
            s.export(pdf: pdf, to: url, m)
            let ok = await until(60) { s.exported?.url != before }
            let count = pdf ? CGPDFDocument(url as CFURL)?.numberOfPages : (try? FileManager.default.contentsOfDirectory(atPath: s.exported?.url.path ?? ""))?.count
            check(pdf ? "Export PDF: a page a page" : "Export JPEG: a file a page", ok && count == n + 2 && s.exported?.failed.isEmpty == true)
        }
        s.auto = .mixed
        await s.autoLayout(m)
        check("Mixed uses every photo", s.book.photos == paths && s.book.pages[0].text == "Forest & Cars")
        await mouse(s, check)
        check("no window was opened", NSApp.windows.filter(\.isVisible).count == windows && m.alert == nil)
        // for the picture
        s.bind(\.background).wrappedValue = .white
        s.looks = a.firstIndex(of: "--lr-book-view").flatMap { a.indices.contains($0 + 1) ? BookSession.Looks(rawValue: a[$0 + 1]) : nil } ?? .multi
        s.turn(to: 2); s.cell = 0
        try? await Task.sleep(for: .milliseconds(2500))
        print("book suite: \(passed) passed, \(failed) failed")
    }

    /// Real presses and drags, sent to the window.
    @MainActor private static func mouse(_ s: BookSession, _ check: (String, Bool, Any) -> Void) async {
        s.looks = .multi; s.turn(to: 0)
        try? await Task.sleep(for: .milliseconds(900))
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) else { check("the window is there", false, ""); return }
        /// The middle of a cell in the window, from its top left.
        func middle(_ p: Book.Place, _ dx: Double = 0) -> CGPoint {
            guard let f = s.frames[p.page]?.at else { return .zero }
            let k = f.width / s.book.pageSize.width, r = s.book.pages[p.page].layout.boxes(s.book.pageSize).photos[p.cell]
            return CGPoint(x: f.minX + (r.midX + dx) * k, y: f.minY + r.midY * k)
        }
        func send(_ t: NSEvent.EventType, _ p: CGPoint, _ count: Int = 1) {
            if let e = NSEvent.mouseEvent(with: t, location: CGPoint(x: p.x, y: w.frame.height - p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: count, pressure: 1) { NSApp.postEvent(e, atStart: false) }
        }
        func click(_ p: CGPoint, _ count: Int = 1) async {
            w.makeKey()
            for n in 1...count { send(.leftMouseDown, p, n); try? await Task.sleep(for: .milliseconds(30)); send(.leftMouseUp, p, n); try? await Task.sleep(for: .milliseconds(30)) }
            try? await Task.sleep(for: .milliseconds(500))
        }
        func drag(_ a: CGPoint, _ b: CGPoint) async {
            w.makeKey()
            send(.leftMouseDown, a)
            for i in 1...15 {
                try? await Task.sleep(for: .milliseconds(16))
                let t = Double(i) / 15
                send(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
            try? await Task.sleep(for: .milliseconds(80))
            send(.leftMouseUp, b)
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard let two = s.book.pages.firstIndex(where: { $0.cells.count == 2 && $0.cells.allSatisfy { $0.photo != nil } }), let one = s.book.pages.indices.first(where: { $0 > 0 && $0 != two && !s.book.isCover($0) && s.book.pages[$0].cells.count == 1 }) else {
            check("pages to try the mouse on", false, ""); return
        }
        let a = Book.Place(two, 1), b = Book.Place(one, 0), pa = s.book[a]?.photo, pb = s.book[b]?.photo
        await click(middle(a, 40))
        check("a click selects the page and its cell", s.page == two && s.cell == 1, "\(s.page) \(String(describing: s.cell))")
        s.bind(cell: \.zoom, 1).wrappedValue = 2
        await drag(middle(a, 60), CGPoint(x: middle(a, 60).x + 20, y: middle(a).y))
        let x = s.book[a]?.x ?? 0
        check("a drag moves the photo in its cell", x < 0 && s.book[a]?.photo == pa, x)
        if x < 0 { s.undo() }
        check("and undoes as one step", x < 0 && s.book[a]?.x == 0 && s.book[a]?.zoom == 2, s.book[a] as Any)
        await drag(middle(a), middle(b))
        check("the yellow square carries it to another page", s.book[a]?.photo == pb && s.book[b]?.photo == pa && s.page == one, "\(s.page)")
        await click(middle(a, 40), 2)
        check("a double-click goes to Spread", s.looks == .spread && s.page == two, "\(s.looks) \(s.page)")
    }
}
