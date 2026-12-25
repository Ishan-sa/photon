import AppKit
import PhotonCore

/// `--ps-imagemenu-suite <folder>`: Image ▸ Variables, Apply Data Set, Trap and Analysis, and the
/// Measurement Log, on documents and pictures drawn here. Prints PASS or FAIL per check and leaves pictures
/// of the dialogs and the canvas in the folder.
@MainActor enum ImageMenuHarness {
    static var passed = 0, failed = 0
    static var out = URL(fileURLWithPath: "/dev/null")
    static func check(_ n: String, _ ok: Bool, _ more: String = "") { print(ok ? "PASS" : "FAIL", n, ok ? "" : more); if ok { passed += 1 } else { failed += 1 } }
    static func wait(_ ms: Int = 250) async { try? await Task.sleep(for: .milliseconds(ms)) }
    static func settle(_ busy: () -> Bool) async { for _ in 0..<600 where busy() { await wait(50) } }
    static func on(_ id: String) -> Bool { PSShortcutActions.isEnabled(id) }
    static func run(_ id: String) { PSShortcutActions.perform(id) }

    /// A menu's own items, so the submenus and their order are looked at too. "-" is a line.
    static func titles(_ path: String..., lines: Bool = false) -> [String] {
        var menu = NSApp.mainMenu
        for t in path {
            menu?.delegate?.menuNeedsUpdate?(menu!); menu?.update()
            menu = menu?.items.first { $0.title == t }?.submenu
        }
        menu?.delegate?.menuNeedsUpdate?(menu!); menu?.update()
        return menu?.items.filter { lines || !$0.isSeparatorItem }.map { $0.isSeparatorItem ? "-" : $0.title } ?? []
    }

    static func save(_ v: NSView?, _ name: String) {
        guard let v, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
    }
    static func sheet(_ name: String) { save(NSApp.windows.first { $0.isSheet }?.contentView, name) }
    static func panel(_ name: String) { AdjustPanel.snapshot(to: out.appendingPathComponent(name + ".png")) }
    static func canvas(_ d: DocumentModel, _ name: String) {
        guard let cg = d.renderer.cgImage(d.renderer.render(d.shownDocument, scale: 1), colorSpace: .sRGB) else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
    }

    static func colour(_ d: DocumentModel, _ x: Int, _ y: Int) -> [Int] {
        guard let cg = d.renderer.cgImage(d.renderer.render(d.shownDocument, scale: 1), colorSpace: .sRGB)?.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return [] }
        let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = c.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Int(p[$0]) }
    }
    static func near(_ a: [Int], _ b: [Int], _ by: Int = 3) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= by } }

    /// One step in History, which Undo takes back and Redo does again.
    static func oneStep(_ n: String, _ d: DocumentModel, _ body: () async -> Void) async {
        let was = d.document, steps = d.undoStack.count
        await body(); await wait()
        let now = d.document
        check("\(n): one step", now != was && d.undoStack.count == steps + 1, "\(d.undoStack.count - steps) steps")
        d.undo(); check("\(n): Undo restores", d.document == was)
        d.redo(); check("\(n): Redo", d.document == now)
    }

    static func block(_ n: String, _ r: CGRect, _ c: RGB) -> DocLayer {
        DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(origin: .zero, size: r.size)), fill: FillContent(.solid(c)), transform: LayerTransform(x: r.midX, y: r.midY))), name: n)
    }

    /// A made-up house: sky, wall, roof and door.
    static func house(_ u: URL, _ w: Int, _ h: Int, _ wall: CGColor) {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let W = CGFloat(w), H = CGFloat(h)
        c.setFillColor(CGColor(srgbRed: 0.6, green: 0.8, blue: 0.95, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.setFillColor(CGColor(srgbRed: 0.35, green: 0.6, blue: 0.3, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H * 0.25))
        c.setFillColor(wall); c.fill(CGRect(x: W * 0.25, y: H * 0.18, width: W * 0.5, height: H * 0.4))
        c.setFillColor(CGColor(gray: 0.25, alpha: 1))
        c.move(to: CGPoint(x: W * 0.2, y: H * 0.58)); c.addLine(to: CGPoint(x: W * 0.5, y: H * 0.85)); c.addLine(to: CGPoint(x: W * 0.8, y: H * 0.58)); c.fillPath()
        c.fill(CGRect(x: W * 0.46, y: H * 0.18, width: W * 0.08, height: H * 0.2))
        if let cg = c.makeImage() { try? NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.95])?.write(to: u) }
    }

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-imagemenu-suite"), i + 1 < a.count else { return }
        passed = 0; failed = 0
        setlinebuf(stdout)                          // a run that's stopped still says how far it got
        out = URL(fileURLWithPath: a[i + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-imagemenu-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        await variables(dir)
        await trap()
        await analysis(dir)
        print("imagemenu-suite: \(passed) passed, \(failed) failed")
    }

    // MARK: Variables

    static func variables(_ dir: URL) async {
        let session = DocumentSession.shared
        check("File ▸ Import", titles("File", "Import").contains("Variable Data Sets…"), "\(titles("File", "Import"))")
        check("File ▸ Export has Data Sets as Files", titles("File", "Export").contains("Data Sets as Files…"))
        check("Image ▸ Variables", titles("Image", "Variables") == ["Define…", "Data Sets…"], "\(titles("Image", "Variables"))")

        session.newDocument(width: 600, height: 400, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, name: "Card")
        guard let d = session.active else { check("a document is open", false); return }
        check("only a Background: nothing to define", !on("image.variables") && !on("image.dataSets") && !on("image.applyDataSet") && !on("file.importDataSets") && !on("file.dataSetsToFiles"))
        d.change(label: "Card") { doc in
            var address = TextRun("Address"); address.size = 26; address.color = RGB(0.1, 0.1, 0.1)
            var price = TextRun("Price"); price.size = 34; price.color = RGB(0.7, 0.2, 0.1)
            func words(_ r: TextRun, _ y: Double) -> DocLayer {
                var t = TextContent(runs: [r], transform: LayerTransform(x: 0, y: y))
                let l = TypeLayout.cached(t, ppi: doc.canvas.ppi)
                t.transform.x = 30 + Double(l.size.width) / 2
                return DocLayer(.text(t))
            }
            doc.layers += [block("Photo", CGRect(x: 30, y: 30, width: 540, height: 250), RGB(0.8, 0.8, 0.8)), words(address, 315), words(price, 360),
                           DocLayer(.group(GroupContent(children: [block("Band", CGRect(x: 440, y: 40, width: 120, height: 44), RGB(0.8, 0.1, 0.1))])), name: "Sold")]
        }
        // the shape holds no picture: a pixel layer does
        if let p = d.document.layers.first(where: { $0.name == "Photo" })?.id {
            d.selectedLayerIDs = [p]
            run("smartObject.convert"); await wait(500)
        }
        await wait()
        check("a layer to define", on("image.variables") && !on("image.dataSets"))
        run("image.variables"); await wait(500)
        guard let m = VariablesModel.current else { check("Variables opens", false); return }
        check("Variables opens on the selected layer", m.page == .define && m.layer == d.activeLayerID)
        check("the Background isn't in the list", m.layers.count == 5 && !m.layers.contains { $0.isBackground })
        m.turn(.pixels, true)
        check("a new variable has a name", m.draft.pixels == "PixelReplacement1", "\(m.draft.pixels ?? "")")
        m.draft.pixels = "two words"
        check("a bad name is told of and stays", m.problem != nil)
        m.step(1)
        check("and the dialog stays on the layer", m.layer == d.activeLayerID)
        m.draft.pixels = "photo"; m.draft.method = .fill; m.draft.clip = true; await wait(300)
        panel("variables-define")
        for (n, k, v) in [("Address", LayerVariables.Kind.text, "address"), ("Price", .text, "price"), ("Sold", .visibility, "sold")] {
            m.pick(d.document.allLayers.first { $0.name == n }?.id)
            m.turn(k, true); m.draft[k] = v
        }
        await wait(300); panel("variables-define-visibility")
        await oneStep("Define", d) { VariablesDialog.finish(true) }
        check("four variables", d.document.variables.map(\.name).sorted() == ["address", "photo", "price", "sold"])
        check("the dialog is closed", VariablesModel.current == nil && !AdjustPanel.isOpen && on("image.dataSets") && on("file.importDataSets") && !on("image.applyDataSet"))

        // a spreadsheet of made-up listings
        house(dir.appendingPathComponent("maple.jpg"), 900, 600, CGColor(srgbRed: 0.9, green: 0.85, blue: 0.7, alpha: 1))
        house(dir.appendingPathComponent("oak.jpg"), 600, 800, CGColor(srgbRed: 0.6, green: 0.3, blue: 0.25, alpha: 1))
        let csv = dir.appendingPathComponent("listings.csv")
        try? "listing,address,price,photo,sold\nMaple,\"12 Maple Way, Faketown\",\"$899,000\",maple.jpg,false\nOak,9 Oak Row,\"$1,250,000\",oak.jpg,true\nElm,1 Elm Court,\"$640,000\",,false\n".write(to: csv, atomically: true, encoding: .utf8)
        ImportDataSetsDialog.offered = csv
        run("file.importDataSets"); await wait(500)
        check("Import Data Set opens", PSDialog.isOpen); sheet("import-data-set"); PSDialog.closeCurrent(); await wait()
        check("a column that is no variable is refused", d.importDataSets(csv, .init())?.contains("listing") == true && d.document.dataSets.isEmpty)
        await oneStep("Import", d) { _ = d.importDataSets(csv, .init(firstColumn: true)) }
        check("three data sets", d.document.dataSets.map(\.name) == ["Maple", "Oak", "Elm"])

        // the Data Sets page: next, previous, preview, by hand
        run("image.dataSets"); await wait(300)
        guard let s = VariablesModel.current else { check("Data Sets opens", false); return }
        await settle { s.working }
        let was = d.document
        check("the first one shows on the canvas, the document is as it was", d.shownDocument != d.document && near(colour(d, 200, 200), [229, 217, 178], 8), "\(colour(d, 200, 200))")
        panel("variables-data-sets"); canvas(d, "preview-maple")
        s.move(1); await wait(100); await settle { s.working }
        check("next: Oak, sold", s.current?.name == "Oak" && near(colour(d, 500, 60), [204, 26, 26]), "\(colour(d, 500, 60))")
        canvas(d, "preview-oak")
        s.move(-1); s.move(-1); await wait(100); await settle { s.working }
        check("previous goes round to the last", s.current?.name == "Elm")
        s.preview = false; await wait()
        check("Preview off: the document", d.shownDocument == d.document && d.document == was)
        s.newSet(); s.edit { $0.name = "Ash"; $0.values["address"] = "77 Ash Hill" }; s.variable = "address"; await wait(200)
        panel("variables-data-set-text")
        s.deleteSet()
        check("a new one starts from the one showing, and can go again", s.sets.count == 3)
        VariablesDialog.finish(false); await wait()
        check("Cancel leaves no trace", d.document == was && d.shownDocument == was && VariablesModel.current == nil)

        // Apply Data Set
        run("image.applyDataSet"); await wait(600)
        check("Apply Data Set opens with a preview", ApplyDataSetModel.current != nil && d.shownDocument != d.document)
        panel("apply-data-set")
        ApplyDataSetModel.current?.set = d.document.dataSets[1].id; await wait(500)
        await oneStep("Apply Data Set", d) { ApplyDataSetDialog.finish(true) }
        check("it is Oak's", d.document.allLayers.contains { $0.name == "9 Oak Row" } && d.historyLabels.last == "Apply Data Set", "\(d.document.allLayers.map(\.name))")
        canvas(d, "applied-oak")
        await oneStep("Applying another", d) { d.applyDataSet(d.document.dataSets[0]) }
        check("the picture is in the same box", near(colour(d, 26, 150), [255, 255, 255]) && near(colour(d, 574, 150), [255, 255, 255]) && !near(colour(d, 34, 270), [255, 255, 255]))

        // a file for each
        run("file.dataSetsToFiles"); await wait(500)
        check("Data Sets as Files opens", PSDialog.isOpen); sheet("data-sets-as-files"); PSDialog.closeCurrent(); await wait()
        let to = dir.appendingPathComponent("cards"), w = BatchWork(), before = d.document
        var made: DataSetExport.Made?
        DataSetsAsFilesDialog.export(d, DataSetExport(), set: nil, to: to, work: w) { made = try? $0.get() }
        await settle { made == nil }
        check("three PSDs", made?.files.map(\.lastPathComponent) == ["Card_Maple.psd", "Card_Oak.psd", "Card_Elm.psd"] && made?.failed.isEmpty == true, "\(made?.files.map(\.lastPathComponent) ?? []) \(made?.failed.map(\.why) ?? [])")
        check("the document is as it was", d.document == before)
    }

    // MARK: Trap

    static func trap() async {
        let session = DocumentSession.shared
        session.newDocument(width: 300, height: 200, ppi: 300, background: .white, color: .white, colorSpace: .sRGB, name: "Trap")
        guard let d = session.active else { check("a document is open", false); return }
        check("Trap is off in RGB", !on("image.trap"))
        run("image.cmykColor"); await wait(500); ColorModeCommand.answer?(true); await wait(800)
        check("and on in CMYK", d.canvas.isCMYK && on("image.trap"), d.canvas.modeLabel)
        d.change(label: "Shapes") { doc in
            // process colours, by their inks
            guard let p = doc.canvas.colorSpace.ink else { return }
            func ink(_ c: Double, _ m: Double, _ y: Double, _ k: Double) -> RGB { p.color(Ink(c, m, y, k)) }
            doc.layers += [block("Cyan", CGRect(x: 0, y: 0, width: 150, height: 200), ink(1, 0, 0, 0)), block("Magenta", CGRect(x: 150, y: 0, width: 150, height: 200), ink(0, 1, 0, 0)),
                           block("Yellow", CGRect(x: 40, y: 60, width: 220, height: 30), ink(0, 0, 1, 0)), block("Black", CGRect(x: 60, y: 120, width: 180, height: 40), ink(0, 0, 0, 1))]
        }
        canvas(d, "trap-before")
        run("image.trap"); await wait(500)
        check("Trap opens", PSDialog.isOpen); sheet("trap"); PSDialog.closeCurrent(); await wait()
        await oneStep("Trap", d) { d.trap(Trap(width: 6)) }
        check("flattened", d.document.layers.count == 1 && d.document.layers[0].isBackground)
        canvas(d, "trap-after")
        check("cyan and magenta are on each other at the seam, both ways", near(colour(d, 146, 20), colour(d, 153, 20), 12) && !near(colour(d, 146, 20), colour(d, 100, 20), 40), "\(colour(d, 146, 20)) \(colour(d, 153, 20)) \(colour(d, 100, 20))")
        check("yellow under cyan; itself as it was", near(colour(d, 100, 75), colour(d, 60, 75)) && !near(colour(d, 100, 57), colour(d, 100, 40), 40), "\(colour(d, 100, 57))")
    }

    // MARK: Analysis

    static func analysis(_ dir: URL) async {
        let session = DocumentSession.shared, log = MeasurementLogModel.shared
        let menu = titles("Image", "Analysis", lines: true)
        check("Image ▸ Analysis", menu == ["Set Measurement Scale", "Select Data Points", "-", "Record Measurements", "-", "Ruler Tool", "Count Tool", "-", "Place Scale Marker…"], "\(menu)")
        check("its submenus", titles("Image", "Analysis", "Set Measurement Scale") == ["Default", "Custom…"] && titles("Image", "Analysis", "Select Data Points") == ["Custom…"])
        session.newDocument(width: 900, height: 600, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, name: "Site plan")
        guard let d = session.active else { check("a document is open", false); return }
        d.change(label: "Plan") { doc in
            doc.layers += [block("House", CGRect(x: 120, y: 120, width: 240, height: 160), RGB(0.75, 0.55, 0.4)), block("Garage", CGRect(x: 480, y: 160, width: 120, height: 100), RGB(0.5, 0.5, 0.55))]
        }
        check("nothing to measure yet", !on("image.recordMeasurements"))

        // the scale, with the Ruler
        run("image.rulerTool"); check("Ruler Tool", session.tool == .ruler)
        run("image.measurementScaleCustom"); await wait(400)
        guard let m = MeasurementScaleModel.current else { check("Measurement Scale opens", false); return }
        d.ruler = RulerMeasure(CGPoint(x: 120, y: 300), CGPoint(x: 360, y: 300)); await wait(300)
        check("the Ruler's line is the pixel length", m.scale.pixelLength == 240, "\(m.scale.pixelLength)")
        m.scale.logicalLength = 12; m.scale.units = "m"; await wait(200)
        panel("measurement-scale")
        m.save("Site plan"); check("a preset", m.preset == "Site plan" && m.presets.count == 1)
        await oneStep("Measurement Scale", d) { MeasurementScaleDialog.finish(true) }
        check("the scale is the document's", d.document.scale.factor == 20 && !AdjustPanel.isOpen)

        // Ruler, selection, counts
        let steps = d.undoStack.count
        run("image.recordMeasurements"); await wait(300)
        check("the Ruler: 12 m, and the log opens", log.sheet.rows.count == 1 && log.sheet.rows[0].numbers["length"] == 12 && MeasurementLogUI.isShowing, "\(log.sheet.rows)")
        session.tool = .rectMarquee; d.ruler = nil
        let c = d.document.size
        let house = DocumentSelection.rect(CGRect(x: 120, y: 120, width: 240, height: 160), canvas: c), garage = DocumentSelection.rect(CGRect(x: 480, y: 160, width: 120, height: 100), canvas: c)
        if case .mask(let m) = DocumentSelection.combine(house, garage, op: .add) { d.selection = m }
        run("image.recordMeasurements"); await wait(400)
        let r = log.sheet.rows
        check("two buildings: a total and a row each", r.map(\.label).suffix(3) == ["Measurement 2", "Measurement 2 - Feature 1", "Measurement 2 - Feature 2"] && r.count == 4 && r[1].numbers["area"] == 126 && r[2].numbers["area"] == 96 && r[3].numbers["perimeter"] == 22, "\(r.map(\.numbers))")
        run("image.countTool"); check("Count Tool", session.tool == .count)
        d.selection = nil
        d.change(label: "Count") { doc in var g = CountGroup(name: "Trees"); g.markers = [CGPoint(x: 700, y: 100), CGPoint(x: 740, y: 180), CGPoint(x: 660, y: 300)].map { .init($0) }; doc.counts = [g] }
        run("image.recordMeasurements"); await wait(300)
        check("three trees", log.sheet.rows.last?.numbers["count"] == 3 && log.sheet.rows.last?.texts["source"] == "Count Tool")
        check("measuring isn't an edit", d.undoStack.count == steps + 1)

        // the panel
        log.sort(by: .area); check("sorted by area, what has none last", log.rows.first?.numbers["area"] == 30 && log.rows.last?.has(.area) == false)
        log.sort(by: .area); check("and the other way", log.rows.first?.numbers["area"] == 126)
        log.click(log.rows[1].id); log.click(log.rows[2].id, .shift)
        await wait(400)
        save(NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }?.contentView, "measurement-log")
        // its other columns
        func scrollers(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollers) }
        let window = NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
        if let s = window?.contentView.map(scrollers)?.first(where: { ($0.documentView?.frame.width ?? 0) > 1600 }), let v = s.documentView {
            s.contentView.scroll(to: CGPoint(x: v.frame.width - s.contentSize.width, y: 0)); s.reflectScrolledClipView(s.contentView); await wait(300)
            save(window?.contentView, "measurement-log-right")
        }
        let out = dir.appendingPathComponent("measurements.txt")
        try? MeasurementSheet.export(log.exported, columns: log.columns, to: out)
        let t = (try? String(contentsOf: out, encoding: .utf16)) ?? ""
        check("the two rows picked go out as text", t.components(separatedBy: "\n").count == 4 && t.hasPrefix("Label\tDate and Time\tDocument\tSource\tScale\t"), t)
        log.deletePicked(); check("Delete", log.sheet.rows.count == 3 && log.picked.isEmpty)

        // data points and the marker
        run("image.measurementDataPoints"); await wait(400); check("Select Data Points opens", PSDialog.isOpen); sheet("data-points"); PSDialog.closeCurrent(); await wait()
        run("image.placeScaleMarker"); await wait(400); check("Scale Marker opens", PSDialog.isOpen); sheet("scale-marker"); PSDialog.closeCurrent(); await wait()
        var k = ScaleMarker(); k.length = 5; k.fontSize = 18
        await oneStep("Scale Marker", d) { d.placeScaleMarker(k, replacing: true) }
        check("one group of two layers", ScaleMarker.markers(in: d.document).count == 1 && d.document.layers.last?.name == "Measurement Scale Marker" && d.document.layers.last?.children.count == 2)
        canvas(d, "scale-marker-canvas")
        await oneStep("Default scale", d) { run("image.measurementScaleDefault") }
        check("1 pixel is 1 pixel", d.document.scale == .standard)
        run("window.measurementLog"); await wait(); check("Window ▸ Measurement Log closes it", !MeasurementLogUI.isShowing)
        run("window.measurementLog"); check("and opens it", MeasurementLogUI.isShowing); MeasurementLogUI.toggle()
    }
}
