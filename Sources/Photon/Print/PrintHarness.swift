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
        check("a template saved comes back", s.layout.paperWidth == 11 && s.layout.rows == 5 && m.alert == nil)
        template("Custom Overlap x 3"); s.cell = 1
        try? await Task.sleep(for: .milliseconds(1500))
        print("print suite: \(passed) passed, \(failed) failed")
    }
}
