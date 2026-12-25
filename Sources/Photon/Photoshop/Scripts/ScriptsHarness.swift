import AppKit
import PhotonCore

/// `--ps-scripts-suite`: File ▸ Scripts, Layer ▸ Smart Objects ▸ Stack Mode and the rest of File ▸
/// Automate, on documents drawn here. Prints PASS or FAIL per check; with --snapshot out.png, the
/// dialogs' pictures beside it.
@MainActor enum ScriptsHarness {
    private static var passed = 0, failed = 0
    private static func check(_ n: String, _ ok: Bool, _ more: String = "") { print(ok ? "PASS" : "FAIL", n, ok ? "" : more); if ok { passed += 1 } else { failed += 1 } }
    private static func wait(_ ms: Int = 250) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private static func on(_ id: String) -> Bool { PSShortcutActions.isEnabled(id) }

    /// The File menu's own items, so the submenus and their order are looked at too.
    private static func titles(_ path: String...) -> [String] {
        var menu = NSApp.mainMenu
        for t in path {
            menu?.delegate?.menuNeedsUpdate?(menu!); menu?.update()
            menu = menu?.items.first { $0.title == t }?.submenu
        }
        menu?.delegate?.menuNeedsUpdate?(menu!); menu?.update()
        return menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
    }

    /// Makes a droplet, runs the program inside it (which only prints here), and gives Photon what the system would.
    private static func droplet(_ dir: URL) async {
        let fm = FileManager.default, src = dir.appendingPathComponent("dropped"), out = dir.appendingPathComponent("dropped-out")
        try? fm.createDirectory(at: src, withIntermediateDirectories: true)
        let c = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        for n in ["one.png", "two.png"] { try? NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])?.write(to: src.appendingPathComponent(n)) }
        var o = DocActionBatch.Options(folder: out, format: .png)
        o.naming = ["Document Name", "-", "1 Digit Serial Number"]
        let app = dir.appendingPathComponent("Small ones.app")
        Droplets.create(DocAction(name: "Small", steps: [DocActionStep(.imageSize(width: 30, height: nil, ppi: nil))]), options: o, at: app)
        guard let inside = Droplet.settings(at: app) else { return check("a droplet is made", false, DocumentSession.shared.alert ?? "") }
        check("a droplet is made", DocumentSession.shared.alert == nil)

        let files = [src.appendingPathComponent("one.png"), src]
        let said = await Task.detached { () -> String in
            let p = Process(), pipe = Pipe()
            p.executableURL = app.appendingPathComponent("Contents/MacOS/photon-droplet")
            p.arguments = files.map(\.path)                           // which it takes as a drop
            p.environment = ProcessInfo.processInfo.environment.merging(["PHOTON_DROPLET_PRINT": "1"]) { $1 }
            p.standardOutput = pipe
            do { try p.run() } catch { return "\(error)" }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if p.isRunning { p.terminate() } }
            return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }.value
        let opens = said.split(separator: "\n").filter { $0.hasPrefix("open: ") }.map { ($0.dropFirst(6) as NSString).lastPathComponent }
        check("it hands on its settings and what is dropped on it", opens == ["Droplet.photondroplet", "one.png", "dropped"], said)

        var done: [[DocActionBatch.Result]] = []
        Droplets.onDone = { done.append($0) }
        defer { Droplets.onDone = nil }
        let plain = src.appendingPathComponent("two.png")
        let rest = DocumentSession.shared.takeOpened([inside, src])
        _ = DocumentSession.shared.takeOpened([inside, plain])                                 // while the first is running
        for _ in 0..<600 where done.count < 2 { await wait(50) }
        check("Photon plays the action on them, one drop after the other", rest.isEmpty && done.map(\.count) == [2, 1] && done.joined().allSatisfy { $0.error == nil }, "\(done)")
        let made = ((try? fm.contentsOfDirectory(atPath: out.path)) ?? []).sorted()
        check("with its names, over nothing", made == ["one-1.png", "two-1.png", "two-2.png"], "\(made)")
        let size = NSImage(contentsOf: out.appendingPathComponent("one-1.png"))?.representations.first.map { [$0.pixelsWide, $0.pixelsHigh] }
        check("the action ran", size == [30, 20], "\(String(describing: size))")
        check("other files are opened as ever", Droplets.take([plain]) == [plain])
    }

    static func run(_ a: [String]) async {
        guard a.contains("--ps-scripts-suite") else { return }
        passed = 0; failed = 0
        setlinebuf(stdout)                          // a run that's stopped still says how far it got
        let session = DocumentSession.shared, dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-scripts-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func picture(_ name: String) {
            guard let n = a.firstIndex(of: "--snapshot"), n + 1 < a.count, let v = NSApp.windows.first(where: { $0.isSheet })?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[n + 1]).deletingPathExtension().appendingPathExtension("\(name).png"))
        }
        func colour(_ d: DocumentModel, _ x: Int, _ y: Int) -> [Int] {
            let r = DocumentRenderer(package: d.package)
            guard let cg = r.cgImage(r.render(d.document, scale: 1), colorSpace: .sRGB)?.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return [] }
            let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let p = c.data!.assumingMemoryBound(to: UInt8.self)
            return (0..<3).map { Int(p[$0]) }
        }
        func near(_ a: [Int], _ b: [Int], _ by: Int = 2) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= by } }
        /// One step in History, which Undo takes back and Redo does again.
        func oneStep(_ n: String, _ d: DocumentModel, _ body: () -> Void) async {
            let was = d.document, steps = d.undoStack.count
            body(); await wait()
            let now = d.document
            check("\(n): one step", now != was && d.undoStack.count == steps + 1, "\(d.undoStack.count - steps) steps")
            d.undo(); check("\(n): Undo restores", d.document == was)
            d.redo(); check("\(n): Redo", d.document == now)
        }
        func shape(_ n: String, _ r: CGRect, _ g: Double) -> DocLayer {
            DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(origin: .zero, size: r.size)), fill: FillContent(.solid(RGB(g, g, g))), transform: LayerTransform(x: r.midX, y: r.midY))), name: n)
        }
        func settle(_ busy: () -> Bool) async { for _ in 0..<600 where busy() { await wait(50) } }

        // the menus
        let scripts = titles("File", "Scripts"), automate = titles("File", "Automate")
        check("File ▸ Scripts", scripts == ["Image Processor…", "Delete All Empty Layers", "Flatten All Layer Effects", "Flatten All Masks", "Load Files into Stack…", "Statistics…"], "\(scripts)")
        check("File ▸ Automate", ["Batch…", "PDF Presentation…", "Create Droplet…", "Conditional Mode Change…", "Fit Image…", "Lens Correction…"].allSatisfy(automate.contains), "\(automate)")
        let modes = titles("Layer", "Smart Objects", "Stack Mode")
        check("Stack Mode's twelve", modes == ["None"] + StackMode.allCases.map(\.label), "\(modes)")

        // the three layer scripts
        session.newDocument(width: 300, height: 200, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, name: "layers")
        guard let d = session.active else { check("a document is open", false); return }
        check("nothing to do: the layer scripts are dimmed", !on("file.deleteEmptyLayers") && !on("file.flattenEffects") && !on("file.flattenMasks"))
        check("the dialogs' commands aren't", ["file.imageProcessor", "file.statistics", "file.pdfPresentation", "file.conditionalMode", "file.fitImage", "file.lensCorrectionBatch"].allSatisfy(on))
        d.change(label: "Layers") { doc in
            var styled = shape("styled", CGRect(x: 20, y: 20, width: 60, height: 60), 0.2)
            styled.styles = [.colorOverlay(StyleColorOverlay(color: RGB(0, 0, 1)))]
            var masked = shape("masked", CGRect(x: 120, y: 20, width: 80, height: 80), 0.4)
            masked.vectorMask = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 40, height: 80)))
            doc.layers += [styled, DocLayer(.paint(PaintContent(width: 300, height: 200, transform: .centred(in: doc.canvas))), name: "empty"), masked]
        }
        await wait()
        check("with something to do they aren't", on("file.deleteEmptyLayers") && on("file.flattenEffects") && on("file.flattenMasks"))
        let look = [colour(d, 40, 40), colour(d, 130, 50), colour(d, 180, 50)]
        d.selectedLayerIDs = d.document.layers.filter { $0.name == "empty" }.map(\.id)
        await oneStep("Delete All Empty Layers", d) { PSShortcutActions.perform("file.deleteEmptyLayers") }
        check("the empty one is gone, and another is selected", d.document.layers.map(\.name) == ["Background", "styled", "masked"])
        await oneStep("Flatten All Layer Effects", d) { PSShortcutActions.perform("file.flattenEffects") }
        await oneStep("Flatten All Masks", d) { PSShortcutActions.perform("file.flattenMasks") }
        check("no styles and no masks", d.document.allLayers.allSatisfy { $0.styles.isEmpty && $0.mask == nil && $0.vectorMask == nil })
        let after = [colour(d, 40, 40), colour(d, 130, 50), colour(d, 180, 50)]
        check("it looks the same", zip(look, after).allSatisfy { near($0, $1) }, "\(look) → \(after)")

        // Stack Mode
        session.newDocument(width: 200, height: 100, ppi: 72, background: .transparent, color: .white, colorSpace: .sRGB, name: "stack")
        guard let s = session.active else { check("a second document", false); return }
        s.change(label: "Shots") { doc in doc.layers = [0.2, 0.4, 0.9].enumerated().map { shape("shot \($0 + 1)", CGRect(x: 0, y: 0, width: 200, height: 100), $1) } }
        s.selectedLayerIDs = [s.document.layers[0].id]
        check("Stack Mode is dimmed on a layer", !on("smartObject.stack.median"))
        s.selectedLayerIDs = s.document.layers.map(\.id)
        PSShortcutActions.perform("smartObject.convert"); await wait(500)
        check("and not on a smart object of layers", s.document.layers.count == 1 && on("smartObject.stack.median") && on("smartObject.stack.none"), "\(s.document.layers.count) layers")
        await oneStep("Median", s) { PSShortcutActions.perform("smartObject.stack.median") }
        check("the middle one shows", near(colour(s, 100, 50), [102, 102, 102]), "\(colour(s, 100, 50))")
        PSShortcutActions.perform("smartObject.stack.minimum"); await wait()
        check("Minimum", near(colour(s, 100, 50), [51, 51, 51]) && s.stackMode == .minimum, "\(colour(s, 100, 50))")
        PSShortcutActions.perform("smartObject.stack.none"); await wait()
        check("None: the top one", near(colour(s, 100, 50), [230, 230, 230]) && s.stackMode == nil, "\(colour(s, 100, 50))")

        // Batch and Create Droplet
        PSShortcutActions.perform("file.batch"); await wait(500)
        check("Batch opens", PSDialog.isOpen); picture("batch"); PSDialog.closeCurrent(); await wait()
        PSShortcutActions.perform("file.createDroplet"); await wait(500)
        check("Create Droplet opens", PSDialog.isOpen); picture("droplet"); PSDialog.closeCurrent(); await wait()
        await droplet(dir)

        // Fit Image and Conditional Mode Change
        PSShortcutActions.perform("file.fitImage"); await wait(500)
        check("Fit Image opens", PSDialog.isOpen); picture("fit"); PSDialog.closeCurrent(); await wait()
        await oneStep("Fit Image", s) { s.fit(FitImage(width: 100, height: 100)) }
        check("100 × 50", s.document.canvas.width == 100 && s.document.canvas.height == 50)
        let steps = s.undoStack.count
        s.fit(FitImage(width: 400, height: 400, dontEnlarge: true))
        check("Don't Enlarge: no step", s.undoStack.count == steps)
        PSShortcutActions.perform("file.conditionalMode"); await wait(500)
        check("Conditional Mode Change opens", PSDialog.isOpen); picture("mode"); PSDialog.closeCurrent(); await wait()
        s.change(ConditionalMode(sources: [.cmyk], target: .grayscale))
        check("another mode: no step", s.undoStack.count == steps && s.document.canvas.isRGB)
        await oneStep("Conditional Mode Change", s) { s.change(ConditionalMode(sources: [.rgb], target: .grayscale)) }
        check("it's Grayscale", s.document.canvas.isGray)
        s.change(ConditionalMode(sources: [.grayscale], target: .bitmap)); await wait()
        check("a Bitmap has no layers to work on", s.document.canvas.isBitmap && !on("file.deleteEmptyLayers") && !on("smartObject.stack.median") && on("file.fitImage"))

        // the batch dialogs, on pictures of our own
        for (i, x) in [20.0, 90, 160].enumerated() {
            let c = CGContext(data: nil, width: 240, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.setFillColor(CGColor(gray: 0.7, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
            c.setFillColor(CGColor(gray: 0.1, alpha: 1)); c.fill(CGRect(x: x, y: 0, width: 30, height: 80))
            if let cg = c.makeImage() { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("shot \(i + 1).png")) }
        }
        PSShortcutActions.perform("file.imageProcessor"); await wait(500)
        if let m = ImageProcessorModel.current {
            check("Image Processor opens, with nothing to run on", PSDialog.isOpen && m.s.options == ImageProcessor())
            m.use(folder: dir); m.to = dir.appendingPathComponent("out"); m.s.sameLocation = false; m.s.options.psd = true
            await settle { m.files.looking }
            check("three files", m.canRun && m.sources.count == 3, m.note); picture("processor")
            m.run { ImageProcessorModel.current = nil; PSDialog.closeCurrent() }
            await settle { PSDialog.isOpen }
            let made = ["JPEG", "PSD"].map { ((try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("out/\($0)").path)) ?? []).sorted() }
            check("a JPEG and a PSD of each", made == [["shot 1.jpg", "shot 2.jpg", "shot 3.jpg"], ["shot 1.psd", "shot 2.psd", "shot 3.psd"]] && session.alert == nil, "\(made) \(session.alert ?? "")")
        } else { check("Image Processor opens", false) }
        await wait()
        let count = session.documents.count
        PSShortcutActions.perform("file.statistics"); await wait(500)
        if let m = StatisticsModel.current {
            check("Statistics opens on Mean, not aligned", PSDialog.isOpen && m.s.mode == .mean && !m.s.align && !m.canRun)
            m.files.add([dir]); m.s.mode = .median
            await settle { m.files.looking }
            check("three shots", m.canRun && m.files.items.count == 3); picture("statistics")
            m.run { StatisticsModel.current = nil; PSDialog.closeCurrent() }
            await settle { PSDialog.isOpen }; await wait()
            let made = session.active
            check("a new document of one smart object", session.documents.count == count + 1 && made?.document.layers.count == 1 && made?.stackMode == .median && made?.isDirty == true, session.alert ?? "")
            if let made { check("without the passers-by", [35, 105, 175].allSatisfy { let c = colour(made, $0, 100); return near(c, colour(made, 5, 5)) && c[0] > 150 }) }
        } else { check("Statistics opens", false) }
        await wait()
        PSShortcutActions.perform("file.pdfPresentation"); await wait(500)
        if let m = PDFPresentationModel.current {
            check("PDF Presentation opens as Multi-Page Document", PSDialog.isOpen && !m.p.presentation && !m.canRun)
            m.files.add([dir]); m.files.addOpen(); m.p.include = [.filename]; m.p.presentation = true; m.p.transition = .dissolve
            await settle { m.files.looking }
            let n = m.files.items.count; picture("pdf")
            check("the files and the open documents", n == 3 + session.documents.count, "\(n)")
            m.run(to: dir.appendingPathComponent("show.pdf")) { PDFPresentationModel.current = nil; PSDialog.closeCurrent() }
            await settle { PSDialog.isOpen }
            check("a page each", CGPDFDocument(dir.appendingPathComponent("show.pdf") as CFURL)?.numberOfPages == n && session.alert == nil, session.alert ?? "")
        } else { check("PDF Presentation opens", false) }
        await wait()
        PSShortcutActions.perform("file.lensCorrectionBatch"); await wait(500)
        if let m = LensCorrectionBatchModel.current {
            check("Lens Correction opens, everything on", PSDialog.isOpen && m.b == LensCorrectionBatch() && !m.canRun)
            m.files.add([dir.appendingPathComponent("shot 1.png")]); m.folder = dir.appendingPathComponent("lens")
            await settle { m.files.looking }; picture("lens")
            m.run { LensCorrectionBatchModel.current = nil; PSDialog.closeCurrent() }
            await settle { PSDialog.isOpen }
            check("a photo without lens data says so", session.alert?.contains("shot 1.png") == true, session.alert ?? "no alert"); session.alert = nil
        } else { check("Lens Correction opens", false) }
        await wait(400)
        print("scripts suite: \(passed) passed, \(failed) failed")
    }
}
