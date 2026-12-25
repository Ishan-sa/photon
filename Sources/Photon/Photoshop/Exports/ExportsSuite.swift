import AppKit
import ImageIO
import PhotonCore
import SwiftUI
import WebKit

/// `--ps-exports-suite <folder>`: File ▸ Export ▸ Layers to Files, Artboards to PDF, Paths to Illustrator,
/// Color Lookup Tables and Zoomify, Generate ▸ Image Assets, Package and Import ▸ Video Frames to Layers,
/// from the menu bar, on documents it makes. Prints PASS or FAIL per check, and saves pictures.
@MainActor final class ExportsSuite {
    private let session = DocumentSession.shared
    /// Where the pictures go, and the folder the dialogs write to.
    private let folder: URL, files: URL
    private var passed = 0, failed = 0
    private let fm = FileManager.default

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-exports-suite"), i + 1 < a.count else { return }
        setlinebuf(stdout)
        let s = ExportsSuite(URL(fileURLWithPath: a[i + 1], isDirectory: true))
        await s.run()
        print("ps-exports-suite: \(s.passed) passed, \(s.failed) failed")
        try? FileManager.default.removeItem(at: s.files)
    }

    private init(_ folder: URL) {
        self.folder = folder
        files = FileManager.default.temporaryDirectory.appendingPathComponent("photon-exports-\(UUID().uuidString)", isDirectory: true)
        for f in [folder, files] { try? fm.createDirectory(at: f, withIntermediateDirectories: true) }
    }

    // MARK: Helpers

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }
    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private func wait(_ seconds: Double = 60, _ done: () -> Bool) async -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end { if done() { return true }; await pause(50) }
        return done()
    }
    private var window: NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.sheetParent == nil } }
    private var sheet: NSWindow? { window?.attachedSheet }

    private func picture(_ name: String, _ w: NSWindow?) async {
        await pause(400)
        guard let v = w?.contentView?.superview ?? w?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }
    private func item(_ path: [String]) -> (NSMenu, NSMenuItem)? {
        var m = NSApp.mainMenu
        for (i, title) in path.enumerated() {
            guard let menu = m else { return nil }
            menu.delegate?.menuNeedsUpdate?(menu); menu.update()
            guard let it = menu.items.first(where: { $0.title == title }) else { return nil }
            if i == path.count - 1 { return (menu, it) }
            m = it.submenu
        }
        return nil
    }
    private func opened(_ path: [String]) async -> (NSMenu, NSMenuItem)? { _ = item(path); await pause(150); return item(path) }
    private func pick(_ path: String...) async {
        let name = path.joined(separator: " ▸ ")
        guard let (m, it) = await opened(path) else { check("\(name) is in the menu", false); return }
        guard it.isEnabled else { check("\(name) is enabled", false); return }
        m.performActionForItem(at: m.index(of: it))
        await pause(400)
    }
    private func enabled(_ path: String...) async -> Bool? { await opened(path)?.1.isEnabled }

    private func inside(_ u: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
    private func place(_ name: String) -> URL { let u = files.appendingPathComponent(name, isDirectory: true); try? fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
    private func size(_ u: URL) -> String {
        guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let c = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return "unreadable" }
        return "\(c.width)x\(c.height)"
    }
    /// The dialog's work is over and it has gone, or says why not.
    private func over(_ r: DialogExport?) async -> Bool {
        _ = await wait(120) { r?.work.isRunning != true }
        await pause(200)
        if let p = r?.problem { print("  says:", p) }
        return !PSDialog.isOpen
    }

    // MARK: Documents

    private func shape(_ name: String, _ r: CGRect, _ c: RGB, round: Bool = false) -> DocLayer {
        let b = CGRect(origin: .zero, size: r.size)
        return DocLayer(.shape(ShapeContent(path: round ? .ellipse(in: b) : .rectangle(b), fill: FillContent(.solid(c)), transform: LayerTransform(x: Double(r.midX), y: Double(r.midY)))), name: name)
    }

    /// A house on a hill, w × h, all shapes.
    private func scene(_ w: Double, _ h: Double) -> [DocLayer] {
        func r(_ x: Double, _ y: Double, _ a: Double, _ b: Double) -> CGRect { CGRect(x: x * w, y: y * h, width: a * w, height: b * h) }
        return [shape("Sky", r(0, 0, 1, 0.7), RGB(0.62, 0.8, 0.95)), shape("Sun", r(0.72, 0.08, 0.14, 0.14 * w / h), RGB(1, 0.85, 0.35), round: true),
                shape("Hill", r(-0.1, 0.55, 1.2, 0.9), RGB(0.4, 0.62, 0.34), round: true),
                shape("Wall", r(0.3, 0.38, 0.32, 0.32), RGB(0.93, 0.86, 0.74)), shape("Roof", r(0.27, 0.3, 0.38, 0.09), RGB(0.55, 0.24, 0.2)), shape("Door", r(0.43, 0.52, 0.06, 0.18), RGB(0.3, 0.22, 0.2))]
    }
    private func new(_ name: String, _ w: Int, _ h: Int, _ make: (inout PhotonDocument) -> Void) -> DocumentModel? {
        session.newDocument(width: w, height: h, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, name: name)
        guard let d = session.active else { return nil }
        d.change(label: "Draw", make)
        return d
    }

    // MARK: Checks

    private func run() async {
        await pause(500)
        let menu = await opened(["File", "Export"])?.1.submenu?.items.map(\.title) ?? []
        for t in ["Layers to Files…", "Artboards to PDF…", "Paths to Illustrator…", "Color Lookup Tables…", "Zoomify…"] { check("File ▸ Export has \(t)", menu.contains(t), "\(menu)") }
        guard let d = new("House", 900, 600, { $0.layers += self.scene(900, 600) }) else { check("a document is open", false); return }
        await pause(500)
        await layers(d)
        await artboards()
        session.activate(d)
        await paths(d)
        await lookup(d)
        await zoomify()
        session.activate(d)
        await package(d)
        await assets(d)
        await video()
    }

    private func layers(_ d: DocumentModel) async {
        let to = place("layers")
        await pick("File", "Export", "Layers to Files…")
        guard let m = LayersToFilesDialog.current else { check("Layers to Files opened", false); return }
        check("it counts the layers", m.count == 7, "\(m.count)")
        m.run.folder = to; m.run.name = "house"; m.o.trim = true; m.o.file = LayerFileOptions(.png24)
        await picture("layers.png", sheet)
        let steps = d.undoStack.count
        m.start { PSDialog.closeCurrent() }
        check("Layers to Files closes when it's done", await over(m.run))
        check("a file for each layer, numbered from the top", inside(to) == ["house_0000_Door.png", "house_0001_Roof.png", "house_0002_Wall.png", "house_0003_Hill.png", "house_0004_Sun.png", "house_0005_Sky.png", "house_0006_Background.png"], "\(inside(to))")
        check("trimmed to what each shows", size(to.appendingPathComponent("house_0000_Door.png")) == "54x108", size(to.appendingPathComponent("house_0000_Door.png")))
        check("the document is as it was", d.undoStack.count == steps)
        await pick("File", "Export", "Layers to Files…")
        if let m = LayersToFilesDialog.current { m.o.file = LayerFileOptions(.pdf); await picture("layers-pdf.png", sheet); PSDialog.closeCurrent() }
    }

    private func artboards() async {
        check("Artboards to PDF needs artboards", await enabled("File", "Export", "Artboards to PDF…") == false)
        guard new("Cards", 900, 500, { doc in
            for (i, c) in [RGB(0.9, 0.95, 1), RGB(1, 0.94, 0.86)].enumerated() {
                let id = ArtboardOps.add(CGRect(x: 30 + i * 440, y: 40, width: 400, height: 420), name: ["Front", "Back"][i], background: .other, color: c, to: &doc)
                let at = 30.0 + Double(i) * 440
                doc.insert(self.shape("Mark", CGRect(x: at + 100, y: 140, width: 200, height: 200), i == 0 ? RGB(0.2, 0.4, 0.8) : RGB(0.85, 0.4, 0.2), round: i == 0), inGroup: id)
            }
        }) != nil else { return }
        await pause(400)
        let to = place("pdf")
        await pick("File", "Export", "Artboards to PDF…")
        guard let m = ArtboardsToPDFDialog.current else { check("Artboards to PDF opened", false); return }
        m.run.folder = to; m.run.name = "Cards"; m.o.includeNames = true; m.o.nameSize = 14
        await picture("artboards-pdf.png", sheet)
        m.start { PSDialog.closeCurrent() }
        check("Artboards to PDF closes when it's done", await over(m.run))
        let pdf = CGPDFDocument(to.appendingPathComponent("Cards.pdf") as CFURL)
        check("a page for each artboard", pdf?.numberOfPages == 2, "\(inside(to)) \(pdf?.numberOfPages ?? -1)")
        for n in 1...2 { if let p = pdf?.page(at: n) { save(page: p, "page-\(n).png") } }
    }

    private func save(page p: CGPDFPage, _ name: String) {
        let r = p.getBoxRect(.mediaBox)
        guard let c = CGContext(data: nil, width: Int(r.width), height: Int(r.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        c.setFillColor(.white); c.fill(r); c.drawPDFPage(p)
        if let g = c.makeImage() { try? NSBitmapImageRep(cgImage: g).representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name)) }
    }

    private func paths(_ d: DocumentModel) async {
        d.change(label: "Paths") { doc in
            doc.paths.append(NamedPath(name: "House", path: .polygon([CGPoint(x: 270, y: 420), CGPoint(x: 270, y: 180), CGPoint(x: 415, y: 60), CGPoint(x: 560, y: 180), CGPoint(x: 560, y: 420)])))
            doc.paths.append(NamedPath(name: "Sun", path: .ellipse(in: CGRect(x: 648, y: 48, width: 126, height: 126))))
        }
        let to = place("paths")
        await pick("File", "Export", "Paths to Illustrator…")
        guard let m = PathsToIllustratorDialog.current else { check("Paths to Illustrator opened", false); return }
        m.run.folder = to; m.run.name = "House"; m.choice = .all
        await picture("paths.png", sheet)
        m.start { PSDialog.closeCurrent() }
        check("Paths to Illustrator closes when it's done", await over(m.run))
        let u = to.appendingPathComponent("House.ai"), pdf = CGPDFDocument(u as CFURL)
        check("an .ai file as big as the document", pdf?.page(at: 1)?.getBoxRect(.mediaBox).size == CGSize(width: 900, height: 600), "\(inside(to))")
        if let p = pdf?.page(at: 1) { save(page: p, "paths-ai.png") }
    }

    private func lookup(_ d: DocumentModel) async {
        let to = place("lookup")
        await pick("File", "Export", "Color Lookup Tables…")
        guard let m = LookupTablesDialog.current else { check("Color Lookup Tables opened", false); return }
        check("nothing to export without an adjustment layer, and it says so", m.problem != nil)
        await picture("lookup-none.png", sheet)
        PSDialog.closeCurrent()
        var warm = ColorBalance(), vivid = VibranceAdjust()
        warm.midtones = [30, 0, -35]; vivid.vibrance = 30; vivid.saturation = 15
        d.change(label: "Look") { $0.layers += [DocLayer(.adjustment(.colorBalance(warm)), name: "Warm"), DocLayer(.adjustment(.vibrance(vivid)), name: "Vibrance")] }
        await pause(300)
        await pick("File", "Export", "Color Lookup Tables…")
        guard let m = LookupTablesDialog.current else { check("Color Lookup Tables opened again", false); return }
        m.run.folder = to; m.run.name = "Warm"; m.o.copyright = "Suite"
        check("an adjustment layer is enough", m.problem == nil, m.problem ?? "")
        await picture("lookup.png", sheet)
        m.start { PSDialog.closeCurrent() }
        check("Color Lookup Tables closes when it's done", await over(m.run), "\(m.run.notes)")
        check("a file for each format", inside(to) == ["Warm.3dl", "Warm.csp", "Warm.cube", "Warm.icc"], "\(inside(to))")
        d.change(label: "Mask") { if let i = $0.layers.indices.last { $0.layers[i].mask = LayerMask(Mask(base: 0.5)) } }
        await pick("File", "Export", "Color Lookup Tables…")
        if let m = LookupTablesDialog.current {
            m.run.folder = to; m.run.name = "Warm"; m.o.formats = [.cube]
            m.start { PSDialog.closeCurrent() }
            check("a mask that's left out is said, and the dialog waits", await !over(m.run) && m.run.notes.count == 1 && m.run.isOver, "\(m.run.notes)")
            check("a name that's taken gets a number", inside(to).contains("Warm-2.cube"), "\(inside(to))")
            await picture("lookup-done.png", sheet)
            PSDialog.closeCurrent()
        }
        d.undo(); d.undo()
    }

    private func zoomify() async {
        guard let d = new("Big house", 2200, 1500, { $0.layers += self.scene(2200, 1500) }) else { return }
        _ = d
        await pause(400)
        let to = place("zoomify")
        await pick("File", "Export", "Zoomify…")
        guard let m = ZoomifyDialog.current else { check("Zoomify opened", false); return }
        m.run.folder = to; m.run.name = "house"; m.o.export.width = 640; m.o.export.height = 420
        await picture("zoomify.png", sheet)
        m.start { PSDialog.closeCurrent() }
        check("Zoomify closes when it's done", await over(m.run))
        check("a page and a folder of tiles", inside(to) == ["house.html", "house_img"], "\(inside(to))")
        await page(to.appendingPathComponent("house.html"))
    }

    /// The page as WebKit shows it, in a window behind the others: whole, then zoomed in with its own button.
    private func page(_ u: URL) async {
        let o = WKWebViewConfiguration()
        // WebKit draws no frames for a window that is behind others
        o.userContentController.addUserScript(WKUserScript(source: "window.requestAnimationFrame = f => setTimeout(f, 16)", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let v = WKWebView(frame: NSRect(x: 0, y: 0, width: 760, height: 560), configuration: o)
        let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = v
        if let at = window?.frame.origin { w.setFrameOrigin(at) }
        w.orderBack(nil)
        defer { w.orderOut(nil) }
        v.loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent())
        _ = await wait(20) { !v.isLoading }
        await pause(1200)
        func shot(_ name: String) async -> NSBitmapImageRep? {
            guard let img = try? await v.takeSnapshot(configuration: nil), let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t) else { return nil }
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
            return rep
        }
        func colours(_ r: NSBitmapImageRep?) -> Int {
            guard let r else { return 0 }
            var s = Set<Int>()
            for y in stride(from: 4, to: r.pixelsHigh, by: 12) { for x in stride(from: 4, to: r.pixelsWide, by: 12) { if let c = r.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) { s.insert(Int(c.redComponent * 7) << 6 | Int(c.greenComponent * 7) << 3 | Int(c.blueComponent * 7)) } } }
            return s.count
        }
        let whole = await shot("zoomify-page.png")
        check("the page shows the picture", colours(whole) >= 6, "\(colours(whole)) colours")
        let labels = (try? await v.evaluateJavaScript("[...document.querySelectorAll('button')].map(b => b.title || b.getAttribute('aria-label') || b.textContent).join('|')")) as? String ?? ""
        print("  buttons:", labels)
        _ = try? await v.evaluateJavaScript("{ const b = [...document.querySelectorAll('button')].find(b => /in/i.test(b.title || b.getAttribute('aria-label') || '')); for (let i = 0; i < 3; i++) b.click(); }")
        await pause(1500)
        let near = await shot("zoomify-near.png")
        check("Zoom In shows it closer", near != nil && near?.representation(using: .png, properties: [:]) != whole?.representation(using: .png, properties: [:]))
    }

    private func package(_ d: DocumentModel) async {
        let art = files.appendingPathComponent("Leaf.png")
        if let c = CGContext(data: nil, width: 200, height: 160, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            c.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.25, alpha: 1)); c.fillEllipse(in: CGRect(x: 10, y: 40, width: 180, height: 80))
            if let g = c.makeImage() { try? NSBitmapImageRep(cgImage: g).representation(using: .png, properties: [:])?.write(to: art) }
        }
        let was = try? Data(contentsOf: art)
        session.placeLinked([art], into: d, transform: false)
        await pause(300)
        let to = place("package")
        await pick("File", "Package…")
        guard let m = PackageDialog.current else { check("Package opened", false); return }
        check("it counts the linked files", m.links == 1 && m.missing == 0, "\(m.links) \(m.missing)")
        m.run.folder = to; m.run.name = "House"
        await picture("package.png", sheet)
        m.start { PSDialog.closeCurrent() }
        check("Package closes when it's done", await over(m.run), "\(m.run.notes)")
        let made = to.appendingPathComponent("House Folder")
        check("the document, its links and a report", inside(made) == ["House Report.txt", "House.photon", "Links"] && inside(made.appendingPathComponent("Links")) == ["Leaf.png"], "\(inside(made)) \(inside(made.appendingPathComponent("Links")))")
        check("the linked file is as it was", was != nil && (try? Data(contentsOf: art)) == was)
        check("and the document still links to it", d.document.allLayers.contains { if case .image(let i) = $0.content { i.linkedPath == art.path } else { false } })
    }

    // MARK: Image Assets

    private func assets(_ d: DocumentModel) async {
        let w = ImageAssetsWatcher.shared
        check("Image Assets is off to begin with", await opened(["File", "Generate", "Image Assets"])?.1.title == "Image Assets")
        guard session.saveAs(d, to: files.appendingPathComponent("Site.photon")) else { check("the document is saved", false, session.alert ?? ""); return }
        await pick("File", "Generate", "Image Assets")
        check("the menu shows that it's on", await opened(["File", "Generate", "✓ Image Assets"]) != nil)
        guard let door = d.document.allLayers.first(where: { $0.name == "Door" }), let sun = d.document.allLayers.first(where: { $0.name == "Sun" }) else { return }
        d.change(label: "Name") { doc in
            doc.update(door.id) { $0.name = "door.png, 200% door@2x.png" }
            doc.update(sun.id) { $0.name = "icons/sun.jpg8" }
        }
        let to = files.appendingPathComponent("Site-assets")
        func settled() async -> Bool { await pause(300); return await wait(30) { !w.isBusy(d) } }
        check("the files are made", await settled() && inside(to) == ["door.png", "door@2x.png", "icons"] && inside(to.appendingPathComponent("icons")) == ["sun.jpg"], "\(inside(to))")
        check("each at its size", size(to.appendingPathComponent("door.png")) == "54x108" && size(to.appendingPathComponent("door@2x.png")) == "108x216", "\(size(to.appendingPathComponent("door.png"))) \(size(to.appendingPathComponent("door@2x.png")))")

        // a long drag: nothing is made during it, one update after it, and the main thread stays free
        func date(_ n: String) -> Date? { (try? fm.attributesOfItem(atPath: to.appendingPathComponent(n).path))?[.modificationDate] as? Date }
        let runs = w.runs, doorDate = date("door.png")
        d.beginGesture(label: "Drag")
        for i in 0..<60 { d.live { $0.update(sun.id) { if case .shape(var s) = $0.content { s.fill = FillContent(.solid(RGB(1, 0.5 + Double(i) / 200, 0.2))); $0.content = .shape(s) } } }; await pause(50) }
        let during = w.runs - runs
        d.endGesture()
        var worst = 0.0, last = Date.now
        while w.runs == runs, last.timeIntervalSinceNow > -30 {
            let t = Date.now
            await pause(8)
            worst = max(worst, Date.now.timeIntervalSince(t))
            if worst > 20 { break }
            if w.isBusy(d) { last = .now }
        }
        _ = await settled()
        check("nothing is made while it's dragged", during == 0, "\(during)")
        check("one update after it", w.runs - runs == 1, "\(w.runs - runs)")
        check("only the changed layer's file is written", w.last?.written.map(\.lastPathComponent) == ["sun.jpg"] && date("door.png") == doorDate, "\(w.last?.written.map(\.lastPathComponent) ?? [])")
        check("the main thread stays free meanwhile", worst < 0.15, String(format: "%.0f ms", worst * 1000))
        print(String(format: "  longest wait on the main thread: %.0f ms", worst * 1000))

        d.change(label: "Rename") { $0.update(door.id) { $0.name = "Door" } }
        check("a name taken away takes its files away", await settled() && inside(to) == ["icons"], "\(inside(to))")
        d.undo()
        check("Undo brings them back", await settled() && inside(to) == ["door.png", "door@2x.png", "icons"], "\(inside(to))")
        let place = to.deletingLastPathComponent().appendingPathComponent("Moved-assets")
        check("Save As makes them beside the new document", session.saveAs(d, to: files.appendingPathComponent("Moved.photon")) && !session.documents.isEmpty)
        check("with the same files", await settled() && inside(place) == ["door.png", "door@2x.png", "icons"], "\(inside(place))")
        _ = session.saveAs(d, to: files.appendingPathComponent("Site.photon")); _ = await settled()
        let steps = d.undoStack.count
        for _ in 0..<(steps - 2) { d.undo() }
        await pause(200)
        check("Undo past the choice doesn't turn it off", d.document.imageAssets == true && !d.document.allLayers.contains { $0.name == "icons/sun.jpg8" })
        for _ in 0..<(steps - 2) { d.redo() }
        _ = await settled()
        d.change(label: "Wrong") { $0.update(door.id) { $0.name = "0% door.png" } }
        check("a name that's wrong is told in errors.txt", await settled() && inside(to).contains("errors.txt"), "\(inside(to))")
        await picture("assets.png", window)
        await pick("File", "Generate", "✓ Image Assets")
        let off = w.runs
        d.change(label: "Name") { $0.update(door.id) { $0.name = "late.png" } }
        await pause(2600)
        check("turned off, nothing more is made", w.runs == off && !inside(to).contains("late.png") && d.document.imageAssets == nil)
    }

    // MARK: Video

    private func video() async {
        let clip = files.appendingPathComponent("clip.mov")
        var o = VideoSynth.Options()
        o.seconds = 1; o.busy = true
        let made = o
        do { try await Task.detached { try VideoSynth.write(to: clip, made) }.value } catch { check("a clip is made", false, error.localizedDescription); return }
        check("File ▸ Import has Video Frames to Layers…", await enabled("File", "Import", "Video Frames to Layers…") == true)
        VideoFramesDialog.present(clip)                                       // the menu command asks for the clip first
        await pause(700)
        guard let m = VideoFramesDialog.current else { check("Video Frames to Layers opened", false); return }
        check("the whole clip is 30 layers", m.options.count(m.info) == 30, "\(m.options.count(m.info))")
        m.rangeOnly = true; m.start = 0.2; m.end = 0.8; m.limited = true; m.every = 3
        _ = await wait(10) { m.picture != nil }
        await picture("video.png", sheet)
        let n = m.options.count(m.info), docs = session.documents.count
        m.start { PSDialog.closeCurrent() }
        check("Video Frames to Layers makes a document", await wait(60) { self.session.documents.count == docs + 1 })
        await pause(800)
        guard let d = session.active else { return }
        check("a layer for each frame", d.document.layers.count == n && n >= 6, "\(d.document.layers.count) of \(n)")
        check("and an animation of them", d.document.animation?.frames.count == n, "\(d.document.animation?.frames.count ?? 0)")
        check("as big as the clip", d.canvas.width == 320 && d.canvas.height == 180, "\(d.canvas.width)x\(d.canvas.height)")
        await picture("video-layers.png", window)
    }
}
