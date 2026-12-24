import AppKit
import PhotonCore

/// `--lr-print-suite <scratch folder>`: the Print module, its keys, its cells and its files. Never
/// opens a print dialog and never sends anything to a printer.
/// `--lr-print <template> [--lr-print-use all] [--lr-print-extras]`: only the module, for a picture.
enum PrintHarness {
    /// The most two pages differ anywhere, 0…255.
    private static func difference(_ a: CGPDFPage, _ b: CGPDFPage) -> Int {
        func pixels(_ p: CGPDFPage) -> [UInt8] {
            let z = p.getBoxRect(.mediaBox).size, w = Int(z.width), h = Int(z.height)
            var d = [UInt8](repeating: 255, count: w * h * 4)
            d.withUnsafeMutableBytes { m in
                let c = CGContext(data: m.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                c.drawPDFPage(p)
            }
            return d
        }
        let x = pixels(a), y = pixels(b)
        return x.count == y.count ? zip(x, y).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) } : 255
    }

    /// The page's mouse: real presses and drags, sent to the window.
    @MainActor private static func mouse(_ m: LibraryModel, _ out: URL, _ check: (String, Bool) -> Void) async {
        let s = PrintSession.shared
        func settle() async {
            var n = -1
            while n != (s.drawn?.times ?? 0) { n = s.drawn?.times ?? 0; try? await Task.sleep(for: .milliseconds(400)) }
        }
        func template(_ n: String) async { s.apply(PrintLayout.builtIns.first { $0.name == n }!); await settle() }
        /// The page in the window: the tracker's, or where it would be in a package.
        func tracker() -> MouseTracker.TrackerView? {
            func all(_ v: NSView) -> [MouseTracker.TrackerView] { (v as? MouseTracker.TrackerView).map { [$0] } ?? v.subviews.flatMap(all) }
            let shape = s.layout.paperWidth / s.layout.paperHeight
            let found: [MouseTracker.TrackerView] = NSApp.windows.compactMap(\.contentView).flatMap(all)
            return found.filter { v in
                let w = v.bounds.width - 12, h = v.bounds.height - 12
                return h > 100 && abs(w / h - shape) < 0.01
            }.first
        }
        var window: NSWindow?, corner = CGPoint.zero, k = 1.0                       // the page's top left, window points a page inch
        func find() -> Bool {
            guard let t = tracker(), let w = t.window else { return false }
            let r = t.convert(t.bounds, to: nil)
            window = w; corner = CGPoint(x: r.minX + 6, y: r.maxY - 6); k = (r.width - 12) / s.layout.paperWidth
            return true
        }
        func send(_ type: NSEvent.EventType, _ p: CGPoint, _ mods: NSEvent.ModifierFlags = [], count: Int = 1) {
            guard let w = window, let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: corner.x + p.x * k, y: corner.y - p.y * k), modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1) else { return }
            NSApp.postEvent(e, atStart: false)
        }
        /// Inches from the page's top left. `during` runs with the button still down.
        func drag(_ a: CGPoint, _ b: CGPoint, _ mods: NSEvent.ModifierFlags = [], during: () async -> Void = {}) async {
            window?.makeKey()
            send(.leftMouseDown, a, mods)
            for i in 1...20 {
                try? await Task.sleep(for: .milliseconds(16))
                let t = Double(i) / 20
                send(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), mods)
            }
            try? await Task.sleep(for: .milliseconds(120))
            await during()
            send(.leftMouseUp, b, mods)
            try? await Task.sleep(for: .milliseconds(150))
            await settle()
        }
        func over(_ p: CGPoint) async -> NSCursor? {
            guard let t = tracker(), let w = window, let e = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: corner.x + p.x * k, y: corner.y - p.y * k), modifierFlags: [], timestamp: 0,
                                                                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return nil }
            t.mouseMoved(with: e)
            try? await Task.sleep(for: .milliseconds(60))
            return t.tracker?.cursor
        }
        func close(_ a: Double, _ b: Double, _ by: Double = 0.03) -> Bool { abs(a - b) < by }
        /// Mean difference of two pages, 0…255, at 100 px an inch.
        func apart(_ a: CGImage?, _ b: CGImage?) -> Double {
            guard let a, let b else { return 255 }
            func pixels(_ i: CGImage) -> [UInt8] {
                let w = Int(s.layout.paperWidth * 40), h = Int(s.layout.paperHeight * 40)
                var d = [UInt8](repeating: 0, count: w * h * 4)
                d.withUnsafeMutableBytes { p in
                    let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                    c.interpolationQuality = .high
                    c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                return d
            }
            let x = pixels(a), y = pixels(b)
            return zip(x, y).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(x.count) * 4 / 3
        }
        func file(_ name: String) -> CGImage? { CGImageSourceCreateWithURL(out.appendingPathComponent(name) as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }

        let unit = s.unit
        s.unit = .inches
        // guides
        await template("4x5 Contact Sheet")
        guard find() else { check("the page is in the window", false); return }
        var l = s.layout
        let sheet = l
        let upright = await over(CGPoint(x: 0.5, y: 5)), level = await over(CGPoint(x: 3, y: 0.5))
        check("the resize cursor over guides", upright == .resizeLeftRight && level == .resizeUpDown)
        check("and none over a photo that's all there", await over(CGPoint(x: 1.4, y: 1.5)) == nil)
        await drag(CGPoint(x: 0.5, y: 5), CGPoint(x: 1, y: 5))
        check("the left margin dragged half an inch", close(s.layout.marginLeft, 1) && s.layout.marginRight == 0.5 && s.layout.spacingHorizontal == 0.15)
        await drag(CGPoint(x: 1, y: 5), CGPoint(x: 8.4, y: 5))
        check("no further than its slider goes", s.layout.marginLeft == 4.25 && s.layout.problem == nil)
        s.layout = sheet; await settle()
        await drag(CGPoint(x: 3, y: 10.5), CGPoint(x: 3, y: 9.75))
        check("the bottom margin", close(s.layout.marginBottom, 1.25) && s.layout.marginTop == 0.5)
        s.layout = sheet; await settle()
        var x = l.position(of: .columnSpace(1, far: false))
        await drag(CGPoint(x: x, y: 5), CGPoint(x: x - 0.2, y: 5))
        check("spacing between cells, under the pointer", s.layout.cellWidth == nil && close(s.layout.position(of: .columnSpace(1, far: false)), x - 0.2) && s.layout.spacingHorizontal > 0.3)
        s.layout = sheet; await settle()
        x = l.position(of: .cellWidth(0, far: true))
        await drag(CGPoint(x: x - 4.0 / k, y: 5), CGPoint(x: x - 4.0 / k - 0.3, y: 5)) {
            Debug.snapshot(m, to: out.appendingPathComponent("guide drag.png"))
        }
        check("the cells' width, from just inside one", close(s.layout.cellWidth ?? 0, l.cellSize.width - 0.3))
        s.margins = false; s.imageCells = false
        l = s.layout
        await drag(CGPoint(x: 0.5, y: 5), CGPoint(x: 1, y: 5))
        check("guides that don't show aren't dragged", s.layout == l)
        s.margins = true; s.imageCells = true

        // photos in their cells
        await template("2x2 Cells")
        s.layout.rows = 3; s.layout.columns = 1                     // wide cells: tall photos hide a lot
        await settle()
        guard find() else { check("the page is in the window", false); return }
        let first = s.items(m)[0].id.path, middle = s.drawn?.page
        check("a hand over a photo that Zoom to Fill cuts", await over(CGPoint(x: 2.3, y: 3)) == .openHand)
        guard let p = s.placed[0] else { check("the photos' places", false); return }
        let wide = p.hidden.width > p.hidden.height, quarter = (wide ? p.hidden.width : p.hidden.height) / 72 / 4
        let from = CGPoint(x: 2.3, y: 3), to = wide ? CGPoint(x: 2.3 + quarter, y: 3) : CGPoint(x: 2.3, y: 3 + quarter)
        let times = s.drawn?.times ?? 0
        var held = 255.0, steps = 0
        await drag(from, to) {
            steps = (s.drawn?.times ?? 0) - times
            held = apart(s.drawn?.page, middle)
            Debug.snapshot(m, to: out.appendingPathComponent("photo drag.png"))
        }
        let o = s.layout.offset(of: first, cell: 0)
        check("a photo dragged in its cell (\(steps) drawings of 20 steps)", close(wide ? o.x : o.y, -0.5) && (wide ? o.y : o.x) == 0 && s.layout.offsets.count == 1 && steps >= 5)
        check("the page follows while it's dragged", held > 0.5 && held < 255 && apart(s.drawn?.page, middle) == held)
        s.layout.resolution = 100; s.layout.sharpening = .off
        await settle()
        let seen = s.drawn?.page
        await drag(from, CGPoint(x: from.x + (wide ? 30 : 0), y: from.y + (wide ? 0 : 30)))
        let end = s.layout.offset(of: first, cell: 0)
        check("and stops where the cell would show paper", (wide ? end.x : end.y) == -1)
        s.layout.setOffset(o, of: first, cell: 0)
        await settle()
        s.saveTemplate("Moved", m)
        check("a template leaves this job's photos out, and is still the one in use", s.templates.first { $0.name == "Moved" }?.settings.offsets == [] && s.layout.offsets.count == 1)
        check("nothing else was asked", m.alert == nil && NSApp.modalWindow == nil)
        // the same page as a JPEG, a PDF and on paper
        s.use = .selected; m.select(m.visibleItems[0].id); await settle()
        s.exportJPEG(to: out.appendingPathComponent("moved.jpg"), m)
        for _ in 0..<500 where s.exported == nil { try? await Task.sleep(for: .milliseconds(20)) }
        let jpeg = apart(file("moved.jpg"), s.drawn?.page)
        s.harnessPrintsTo = out.appendingPathComponent("moved.pdf"); s.job = .printer
        s.print(m, dialog: false)
        for _ in 0..<500 where s.prepared == nil { try? await Task.sleep(for: .milliseconds(20)) }
        s.harnessPrintsTo = nil
        let pdf = CGPDFDocument(out.appendingPathComponent("moved.pdf") as CFURL)?.page(at: 1).flatMap { page -> CGImage? in
            let c = CGContext(data: nil, width: 850, height: 1100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            c?.setFillColor(.white); c?.fill(CGRect(x: 0, y: 0, width: 850, height: 1100))
            c?.scaleBy(x: 100 / 72, y: 100 / 72); c?.drawPDFPage(page)
            return c?.makeImage()
        }
        let paper = apart(pdf, s.drawn?.page)
        check(String(format: "the JPEG and the printer get what the page shows (%.2f and %.2f of 255 apart)", jpeg, paper), jpeg < 2 && paper < 2 && seen != nil)
        s.forget()
        s.use = .all; await settle()
        send(.leftMouseDown, from); send(.leftMouseUp, from)
        send(.leftMouseDown, from, count: 2); send(.leftMouseUp, from, count: 2)
        try? await Task.sleep(for: .milliseconds(200))
        check("a double-click centres it", s.layout.offset(of: first, cell: 0) == .zero)

        // in a package: ⌘ moves the photo, without it the cell moves
        await template("Custom (3) Landscape")
        s.layout.cells[0] = .init(1.25, 0.5, 3, 3.2)
        await settle()
        let cell = s.layout.cells[0]
        guard let q = s.placed[0] else { check("the photos' places", false); return }
        let across = q.hidden.width > q.hidden.height, half = (across ? q.hidden.width : q.hidden.height) / 72 / 2
        let mid = CGPoint(x: 2.5, y: 1.5)
        func command(_ on: Bool) async {
            if let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: on ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55) { NSApp.postEvent(e, atStart: false) }
            try? await Task.sleep(for: .milliseconds(200))
        }
        func layers() -> Int { func n(_ v: NSView) -> Int { (v is MouseTracker.TrackerView ? 1 : 0) + v.subviews.reduce(0) { $0 + n($1) } }; return window?.contentView.map(n) ?? 0 }
        let without = layers()
        await command(true)
        let with = layers()
        await drag(mid, CGPoint(x: mid.x - (across ? half : 0), y: mid.y - (across ? 0 : half)), .command) { await command(false) }     // ⌘ let go first
        let slid = s.layout.offset(of: first, cell: 0)
        check("⌘-drag moves the photo in a package's cell", close(across ? slid.x : slid.y, 1, 0.05) && s.layout.cells[0].rect == cell.rect && s.cell == 0 && s.layout.offsets.isEmpty && !s.sliding)
        check("and without ⌘ the cell has its own mouse back", with > without && layers() == without)
        s.move(0, from: cell.rect, by: CGSize(width: 0.5, height: 0))
        check("a cell that moves takes its photo along", close(s.layout.cells[0].x, cell.x + 0.5) && s.layout.offset(of: first, cell: 0) == slid)
        s.unit = unit; s.cell = nil
    }

    @MainActor static func run(_ a: [String], model m: LibraryModel) async {
        func value(_ f: String) -> String? { a.firstIndex(of: f).flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil } }
        let s = PrintSession.shared
        if let n = value("--lr-print") {
            m.goToPrint()
            if let t = PrintLayout.builtIns.first(where: { $0.name == n }) { s.apply(t) }
            s.use = value("--lr-print-use").flatMap(ModuleUse.init) ?? .all
            if a.contains("--lr-print-extras") { s.rulers = true; s.dimensions = true; s.pageGrid = true; if s.layout.style != .grid { s.cell = 0 } }
            try? await Task.sleep(for: .milliseconds(2500))
            return
        }
        guard let i = a.firstIndex(of: "--lr-print-suite"), a.indices.contains(i + 1) else { return }
        let out = URL(fileURLWithPath: a[i + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func until(_ seconds: Double = 60, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
            return done()
        }
        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
            _ = LRKeys.handle(e, down: true, model: m)
        }
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
        func template(_ n: String) { s.apply(PrintLayout.builtIns.first { $0.name == n }!) }
        let n = m.visibleItems.count
        guard n >= 3 else { print("print suite: 0 passed, 1 failed (needs three photos)"); return }
        let windows = NSApp.windows.count

        key(LRKeyCode.p, .command)
        check("⌘P opens the module", m.module == .print && s.prepared == nil)
        key(LRKeyCode.g); key(LRKeyCode.digits[6], [.command, .option])
        check("so does ⌥⌘6", m.module == .print)
        template("Maximize Size"); s.use = .all
        check("a page a photo", s.pages(m) == n)
        key(LRKeyCode.right, .command)
        let second = s.page
        key(LRKeyCode.right, [.command, .shift])
        let last = s.page
        key(LRKeyCode.right, .command)
        let stays = s.page == last
        key(LRKeyCode.left, .command)
        let back = s.page
        key(LRKeyCode.left, [.command, .shift])
        check("⌘← ⌘→ and ⇧ turn the pages", second == 1 && last == n - 1 && stays && back == n - 2 && s.page == 0)
        s.use = .selected; m.select(m.visibleItems[1].id)
        check("Selected Photos", s.pages(m) == 1 && s.items(m).map(\.id) == [m.visibleItems[1].id])
        s.use = .all
        for (n, code, f) in [("guides", LRKeyCode.h, \PrintSession.guides), ("bleed", LRKeyCode.j, \.bleed), ("margins", LRKeyCode.m, \.margins), ("cells", LRKeyCode.k, \.imageCells), ("dimensions", LRKeyCode.u, \.dimensions)] {
            let was = s[keyPath: f]
            key(code, [.command, .shift])
            let on = s[keyPath: f]
            key(code, [.command, .shift])
            check("⇧⌘ key for \(n)", on != was && s[keyPath: f] == was)
        }
        key(LRKeyCode.r, .command)
        check("⌘R shows the rulers", s.rulers)
        key(LRKeyCode.r, .command)

        // settings
        let good = s.layout
        s.layout.marginLeft = 20
        check("margins wider than the page aren't taken", s.layout == good)
        s.layout.rows = 3; s.layout.columns = 2
        check("rows and columns", s.pages(m) == (n + 5) / 6)
        s.setPaper(4, 6)
        check("a smaller paper", s.layout.paperWidth == 4 && s.layout.problem == nil)

        await mouse(m, out, check)

        // a package
        template("(2) 7x5")
        s.add(2, 2.5, m)
        check("a cell with no room starts a page, and it's shown", s.layout.cells.count == 3 && s.layout.packagePages == 2 && s.page == 1 && s.cell == 2 && s.pages(m) == 2 * n)
        let c0 = s.layout.cells[2].rect
        s.snap = .off
        s.move(2, from: c0, by: CGSize(width: 1.03, height: 2))
        check("a cell moves", close(s.layout.cells[2].x, c0.minX + 1.03) && close(s.layout.cells[2].y, c0.minY + 2))
        s.move(2, from: c0, by: CGSize(width: 99, height: -99))
        check("and stops at the page's edges", close(s.layout.cells[2].rect.maxX, s.layout.paperWidth) && s.layout.cells[2].y == 0)
        s.snap = .grid
        s.move(2, from: c0, by: CGSize(width: 1.03, height: 2.04))
        let on = s.layout.cells[2]
        check("Grid Snap: eighths of an inch", close(on.x * 8, (on.x * 8).rounded()) && close(on.y * 8, (on.y * 8).rounded()) && close(on.width, c0.width))
        s.snap = .off
        s.size(2, from: on.rect, x: 1, y: 1, by: CGSize(width: 1, height: 0.5))
        check("a corner sizes it", close(s.layout.cells[2].width, on.width + 1) && close(s.layout.cells[2].height, on.height + 0.5) && s.layout.cells[2].x == on.x)
        s.size(2, from: on.rect, x: -1, y: 0, by: CGSize(width: 50, height: 0))
        check("never smaller than a quarter inch", close(s.layout.cells[2].width, 0.25) && close(s.layout.cells[2].rect.maxX, on.rect.maxX))
        s.lockAspect = true
        s.size(2, from: on.rect, x: 1, y: 1, by: CGSize(width: 50, height: 1))
        let k = s.layout.cells[2]
        check("Lock keeps its shape", close(k.width / k.height, on.width / on.height) && close(k.height, on.height + 1))
        s.lockAspect = false
        s.rotateCell()
        check("Rotate Cell", close(s.layout.cells[2].width, k.height) && close(s.layout.cells[2].height, k.width))
        s.duplicateCell()
        check("Duplicate Cell warns that they overlap", s.layout.cells.count == 4 && s.layout.overlaps)
        s.layout.autoLayout()
        check("Auto Layout", !s.layout.overlaps && s.layout.cells.count == 4)
        s.cell = 3
        let photos = m.items.count
        key(LRKeyCode.delete)
        check("Delete takes the cell, not a photo", s.layout.cells.count == 3 && s.cell == nil && m.items.count == photos)
        key(LRKeyCode.delete)
        check("nor with no cell selected", s.layout.cells.count == 3 && m.items.count == photos && m.alert == nil)
        s.cell = 0
        key(LRKeyCode.escape)
        check("Esc lets the cell go", s.cell == nil && m.module == .print)

        // a Custom Package
        template("Custom (3) Landscape")
        let two = m.visibleItems[2].id
        s.drop(two, at: CGPoint(x: 3, y: 1), aspect: 1.5, m)
        check("a photo dropped on a cell", s.layout.cells[0].photo == two.path && s.layout.cells.count == 3)
        check("the others take the photos in turn", s.layout.places(page: 0, count: n).map(\.source) == [.pinned(two.path), .photo(0), .photo(1)])
        s.drop(two, at: CGPoint(x: 0.3, y: 10.8), aspect: 1.5, m)
        check("one dropped on the paper gets a cell of its shape", s.layout.cells.count == 4 && close(s.layout.cells[3].width / s.layout.cells[3].height, 1.5) && s.layout.problem == nil)

        // files and the printer
        template("4x5 Contact Sheet")
        s.layout.resolution = 72
        s.job = .printer; s.use = .all
        key(LRKeyCode.p, .command)
        let ready = await until { s.prepared != nil }
        check("⌘P makes the pages ready, with a dialog", ready && s.prepared?.pages == (n + 19) / 20 && s.prepared?.dialog == true && s.prepared?.paper == CGSize(width: 612, height: 792))
        s.setPaper(11, 8.5)
        s.layout.cropMarks = true; s.layout.pageNumbers = true
        s.harnessPrintsTo = out.appendingPathComponent("printed.pdf")
        key(LRKeyCode.p, [.command, .option])
        let one = await until { s.prepared?.dialog == false }
        check("⌥⌘P without one, on the page as it's turned", one && s.prepared?.paper == CGSize(width: 792, height: 612))
        s.harnessPrintsTo = nil
        let sent = CGPDFDocument(out.appendingPathComponent("printed.pdf") as CFURL)
        let wanted = try? PrintExport.scratchPDF(PrintRenderer(s.layout, s.photos(s.items(m), m)))
        let apart = sent?.page(at: 1).flatMap { a in wanted.flatMap { CGPDFDocument($0 as CFURL) }?.page(at: 1).map { difference(a, $0) } }
        if let wanted { try? FileManager.default.removeItem(at: wanted) }
        check("the printer gets each page where it was laid out (\(apart ?? 255) of 255 apart)", sent?.numberOfPages == (n + 19) / 20 && (apart ?? 255) <= 2)
        check("no dialog or window was opened", NSApp.windows.count == windows && NSApp.modalWindow == nil)
        s.layout.resolutionOn = false                               // a JPEG has its resolution all the same
        s.exportJPEG(to: out.appendingPathComponent("sheet.jpg"), m)
        let filed = await until { s.exported != nil }
        let cg = CGImageSourceCreateWithURL(out.appendingPathComponent("sheet.jpg") as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        check("Print to File", filed && s.exported?.failed.isEmpty == true && cg?.width == 792 && cg?.height == 612)
        s.saveTemplate("Suite", m)
        template("Triptych")
        if let t = s.templates.first(where: { $0.name == "Suite" }) { s.apply(t) }
        undo(m, check)
        check("a template saved comes back", s.layout.paperWidth == 11 && s.layout.rows == 5 && m.alert == nil)
        template("Custom Overlap x 3"); s.cell = 1
        try? await Task.sleep(for: .milliseconds(1500))
        print("print suite: \(passed) passed, \(failed) failed")
    }

    /// ⌘Z takes back whichever change came last: the layout's, or a photo's.
    @MainActor private static func undo(_ m: LibraryModel, _ check: (String, Bool) -> Void) {
        let s = PrintSession.shared, first = s.layout, name = s.template
        guard let t = s.templates.first(where: { $0.name != name && $0.settings.forTemplate != first.forTemplate }), let id = m.currentID else { check("something to undo", false); return }
        s.apply(t)
        let was = s.layout
        for i in 1...5 { s.layout.resolution = 150 + Double(i) }
        let rating = m.metadata(id).rating
        m.applyLibrary(.rating(rating == 4 ? 3 : 4))
        m.undoLast()
        check("⌘Z takes a rating back before the layout", m.metadata(id).rating == rating && s.layout.resolution == 155)
        m.undoLast()
        check("then a slider's drag, as one step", s.layout == was)
        m.undoLast()
        check("then the template", s.layout == first && s.template == name)
        m.redoLast(); m.redoLast()
        check("⇧⌘Z makes them again", s.layout.resolution == 155 && s.template == t.name)
        m.undoLast(); m.undoLast()
        check("and back", s.layout == first && s.template == name)
    }
}
