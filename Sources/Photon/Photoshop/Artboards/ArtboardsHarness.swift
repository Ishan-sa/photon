import AppKit
import PhotonCore

// Owner: artboards & slice agent. Harness checks on documents made here (no files needed).
//
//   --ps-artboards-suite        artboards: menus, the Artboard tool, Move tool, export, save/load, PSD
//   --ps-slices-suite           slices: the Slice / Slice Select tools, dialogs' operations, Save for Web
//   --ps-artboards-demo         leaves a 3-artboard document up with the Artboard tool (for --snapshot)
//   --ps-slices-demo            leaves a sliced document up with Slice Select (for --snapshot)
//   --ps-artboards-out <dir>    where the suites write their files (default: a temporary folder)

extension PSHarness {
    static func artboardsAndSlices(_ a: [String], session: DocumentSession) async {
        let out = value(a, "--ps-artboards-out").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("photon-artboards-\(UUID().uuidString)")
        let suite = ArtboardsSuite(session: session, out: out)
        if a.contains("--ps-artboards-suite") { await suite.artboards(); suite.newDocumentArtboards() }
        if a.contains("--ps-slices-suite") { await suite.slices(); await suite.saveForWebDialog() }   // SaveForWebHarness.swift
        if a.contains("--ps-artboards-suite") || a.contains("--ps-slices-suite") {
            print("ps-artboards-suite: \(suite.passed) passed, \(suite.failed) failed")
        }
        if a.contains("--ps-artboards-demo") { await suite.artboardsDemo() }
        if a.contains("--ps-slices-demo") { await suite.slicesDemo() }
        if a.contains("--ps-save-for-web-demo") {
            let t = value(a, "--ps-save-for-web-demo").flatMap { $0.hasPrefix("--") ? nil : $0 } ?? "2up"
            await suite.saveForWebDemo(t)
        }
    }
}

@MainActor final class ArtboardsSuite {
    let session: DocumentSession
    let out: URL
    private(set) var passed = 0, failed = 0

    init(session: DocumentSession, out: URL) { self.session = session; self.out = out }

    func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", name) } else { failed += 1; print("FAIL", name, detail()) }
    }

    // MARK: Documents

    /// A `w`×`h` document: a white Background and a pixel layer "Red" holding a 40×40 red square
    /// centred at (cx, cy).
    func makeDocument(_ w: Int = 400, _ h: Int = 300, red at: CGPoint = CGPoint(x: 60, y: 60), background: Bool = true) -> DocumentModel? {
        guard let pkg = try? DocumentPackage.newUntitled() else { return nil }
        let canvas = DocCanvas(width: w, height: h, ppi: 72)
        var bg = DocLayer(.fill(FillContent(.solid(RGB(1, 1, 1)))), name: "Background")
        bg.isBackground = true; bg.locks.all = true
        guard let red = square(pkg, (255, 0, 0)) else { return nil }
        var px = DocumentLayerOps.bitmapLayer(asset: red, name: "Red", canvas: DocCanvas(width: 40, height: 40))
        px.content.transform = LayerTransform(x: Double(at.x), y: Double(at.y))
        let model = DocumentModel(document: PhotonDocument(canvas: canvas, layers: background ? [bg, px] : [px]), package: pkg, fileURL: nil)
        model.activeLayerID = px.id
        model.viewScale = 1
        session.add(model)
        return model
    }

    func square(_ pkg: DocumentPackage, _ c: (CGFloat, CGFloat, CGFloat), size: Int = 40) -> String? {
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        return ctx.makeImage().flatMap { try? pkg.addAsset(image: $0, format: .legacy) }
    }

    func pixel(_ d: DocumentModel, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let img = d.renderer.render(d.document, scale: 1)
        guard let cg = d.renderer.cgImage(img.cropped(to: CGRect(x: 0, y: 0, width: d.document.canvas.width, height: d.document.canvas.height)),
                                          colorSpace: .sRGB),
              let data = cg.dataProvider?.data as Data?, x >= 0, y >= 0, x < cg.width, y < cg.height else { return (-1, -1, -1, -1) }
        let i = y * cg.bytesPerRow + x * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]), Int(data[i + 3]))
    }

    func ev(_ p: CGPoint, _ mods: NSEvent.ModifierFlags = [], clicks: Int = 1, view: CGPoint = .zero) -> CanvasEvent {
        CanvasEvent(point: p, viewPoint: view, modifiers: mods, clickCount: clicks)
    }

    func drag(_ d: DocumentModel, from a: CGPoint, to b: CGPoint, mods: NSEvent.ModifierFlags = []) {
        guard let h = CanvasTools.handler(for: session.tool, doc: d) else { return }
        h.down(ev(a, mods), doc: d, session: session)
        for i in 1...6 {
            let t = CGFloat(i) / 6
            h.drag(ev(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), mods), doc: d, session: session)
        }
        h.up(ev(b, mods), doc: d, session: session)
    }

    func click(_ d: DocumentModel, _ p: CGPoint, mods: NSEvent.ModifierFlags = [], clicks: Int = 1, view: CGPoint = .zero) {
        guard let h = CanvasTools.handler(for: session.tool, doc: d) else { return }
        h.down(ev(p, mods, clicks: clicks, view: view), doc: d, session: session)
        h.up(ev(p, mods, clicks: clicks, view: view), doc: d, session: session)
    }

    func key(_ d: DocumentModel, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) -> Bool {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil,
                                       characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code),
              let h = CanvasTools.handler(for: session.tool, doc: d) else { return false }
        return h.key(e, doc: d, session: session)
    }

    func rect(_ d: DocumentModel, _ id: UUID?) -> CGRect? { id.flatMap { d.document.layer($0)?.artboardRect } }

    // MARK: Artboards

    func artboards() async {
        // tools: V and ⇧V cycle Move and Artboard
        session.tool = .move
        session.selectTool(key: "v", cycle: true)
        check("tools: ⇧V goes to the Artboard tool", session.tool == .artboard, session.tool.rawValue)
        session.selectTool(key: "v", cycle: true)
        check("tools: ⇧V again back to Move", session.tool == .move, session.tool.rawValue)
        check("tools: the Artboard tool is in the V group", PSTool.move.group == [.move, .artboard] && PSTool.artboard.isAvailable)
        check("tools: Artboard has its own cursor", PSCursorLogic.spec(.init(tool: "artboard")).glyph == .artboard)

        guard let d = makeDocument() else { check("artboards: document", false); return }
        let red = d.activeLayerID!

        // Layer ▸ New ▸ Artboard…
        d.newArtboard(name: "Phone", size: CGSize(width: 150, height: 200))
        let phone = d.activeLayerID
        check("new artboard: made and selected", d.activeLayer?.isArtboard == true && d.activeLayer?.name == "Phone")
        check("new artboard: at the canvas origin", rect(d, phone) == CGRect(x: 0, y: 0, width: 150, height: 200), "\(String(describing: rect(d, phone)))")
        check("new artboard: one History step", d.undoLabel == "New Artboard", d.undoLabel ?? "-")
        check("new artboard: kind label", d.activeLayer?.kindLabel == "Artboard")
        check("new artboard: white background shows", pixel(d, 100, 150) == (255, 255, 255, 255), "\(pixel(d, 100, 150))")
        d.setArtboardRect(phone!, CGRect(x: 160, y: 0, width: 150, height: 200))
        check("properties: W/H/X/Y set the rectangle", rect(d, phone) == CGRect(x: 160, y: 0, width: 150, height: 200))
        check("pasteboard: a layer outside the artboards still draws", pixel(d, 60, 60) == (255, 0, 0, 255), "\(pixel(d, 60, 60))")

        // the Artboard tool: drag on the pasteboard past the canvas makes one and grows the canvas
        session.tool = .artboard
        drag(d, from: CGPoint(x: 420, y: 20), to: CGPoint(x: 560, y: 120))
        let made = d.activeLayerID
        check("artboard tool: drag makes an artboard", d.activeLayer?.isArtboard == true && d.activeLayer?.name == "Artboard 1",
              d.activeLayer?.name ?? "-")
        check("artboard tool: its rectangle", rect(d, made) == CGRect(x: 420, y: 20, width: 140, height: 100), "\(String(describing: rect(d, made)))")
        check("artboard tool: the canvas grew to fit", d.document.canvas.width == 560 && d.document.canvas.height == 300,
              "\(d.document.canvas.width)x\(d.document.canvas.height)")
        check("artboard tool: one History step", d.undoLabel == "New Artboard", d.undoLabel ?? "-")

        // resize from the right edge handle
        drag(d, from: CGPoint(x: 560, y: 70), to: CGPoint(x: 600, y: 70))
        check("artboard tool: the right edge resizes", rect(d, made) == CGRect(x: 420, y: 20, width: 180, height: 100), "\(String(describing: rect(d, made)))")
        check("artboard tool: resize is a step", d.undoLabel == "Resize Artboard", d.undoLabel ?? "-")
        check("artboard tool: handle cursor", ArtboardToolHandler.shared.handle(at: CGPoint(x: 600, y: 70), doc: d) == .right)

        // the "+" below the selected artboard (⌥ duplicates)
        d.addArtboardBeside(made!, side: .bottom, duplicate: false)
        let below = d.activeLayerID
        check("plus: a new artboard below, same size", rect(d, below) == CGRect(x: 420, y: 220, width: 180, height: 100),
              "\(String(describing: rect(d, below)))")
        check("plus: the canvas grew down", d.document.canvas.height == 320, "\(d.document.canvas.height)")
        d.undo()
        check("plus: undo removes it", d.document.artboards.count == 2)

        // Artboard from Layers: Red moves in, clipped to its rectangle
        d.select([red])
        d.artboardFromLayers(name: "Hero", size: nil)
        let hero = d.activeLayerID
        check("from layers: Red is inside", d.document.layer(hero!)?.children.map(\.id) == [red])
        check("from layers: sized to Red", rect(d, hero) == CGRect(x: 40, y: 40, width: 40, height: 40), "\(String(describing: rect(d, hero)))")
        check("from layers: the Background stays out", d.document.layers.first?.isBackground == true)
        // the artboard overlaps Phone; Red shows only inside Hero
        check("from layers: Red renders", pixel(d, 60, 60).0 == 255 && pixel(d, 60, 60).1 == 0, "\(pixel(d, 60, 60))")

        // Move tool: moving an artboard takes its layers; grows the canvas left
        session.tool = .move
        session.autoSelect = false
        d.select([hero!])
        drag(d, from: CGPoint(x: 60, y: 60), to: CGPoint(x: 10, y: 60))
        check("move tool: the artboard moved", rect(d, hero)?.origin.x == 0, "\(String(describing: rect(d, hero)))")
        let shift = 10.0      // it went to -10: the canvas grew 10 px to the left
        check("move tool: the canvas grew left", d.document.canvas.width == 610, "\(d.document.canvas.width)")
        check("move tool: Red moved with it", d.document.layer(red)?.content.transform?.x == 60 - 50 + shift,
              "\(String(describing: d.document.layer(red)?.content.transform?.x))")
        check("move tool: Phone shifted with the canvas", rect(d, phone)?.origin.x == 160 + shift, "\(String(describing: rect(d, phone)))")
        check("move tool: one Move step", d.undoLabel == "Move", d.undoLabel ?? "-")
        // auto-select on an empty artboard area picks the artboard
        session.autoSelect = true
        d.select([red])
        let emptyPoint = CGPoint(x: rect(d, made)!.midX, y: rect(d, made)!.midY)
        drag(d, from: emptyPoint, to: CGPoint(x: emptyPoint.x + 5, y: emptyPoint.y))
        check("move tool: Auto-Select picks an empty artboard", d.activeLayerID == made, d.activeLayer?.name ?? "-")
        check("move tool: …and moves it", rect(d, made)?.minX == 435, "\(String(describing: rect(d, made)))")
        session.autoSelect = false

        // nudging with the Artboard tool
        session.tool = .artboard
        d.select([made!])
        _ = key(d, 124)            // →
        check("artboard tool: → nudges 1 px", rect(d, made)?.minX == 436, "\(String(describing: rect(d, made)))")

        // background colours in Properties
        d.setArtboardBackground(phone!, .black)
        let pr = rect(d, phone)!
        check("background: black", pixel(d, Int(pr.maxX) - 5, Int(pr.maxY) - 5) == (0, 0, 0, 255), "\(pixel(d, Int(pr.maxX) - 5, Int(pr.maxY) - 5))")
        d.setArtboardBackground(phone!, .transparent)
        check("background: transparent shows the Background below", pixel(d, Int(pr.maxX) - 5, Int(pr.maxY) - 5) == (255, 255, 255, 255))
        d.setArtboardBackground(phone!, .other, color: RGB(0, 0, 1))
        check("background: other colour", pixel(d, Int(pr.maxX) - 5, Int(pr.maxY) - 5) == (0, 0, 255, 255), "\(pixel(d, Int(pr.maxX) - 5, Int(pr.maxY) - 5))")

        // presets and orientation
        d.applyArtboardPreset(made!, ArtboardPreset.named("Instagram Square")!)
        check("preset: Instagram Square", rect(d, made)?.size == CGSize(width: 1080, height: 1080) && d.document.layer(made!)?.artboard?.presetName == "Instagram Square")
        d.applyArtboardPreset(made!, ArtboardPreset.named("Web 1280")!)
        d.orientArtboard(made!, portrait: true)
        check("orientation: Make Portrait swaps", rect(d, made)?.size == CGSize(width: 800, height: 1280), "\(String(describing: rect(d, made)?.size))")

        // Layers panel icon kind, and the canvas label hit (selection through the label is a click → select)
        check("layers panel: artboards are groups", d.document.layer(made!)?.isGroup == true)

        // Artboards to Files and Export As per artboard
        let files = (try? ArtboardOps.exportFiles(d.document, renderer: d.renderer, to: out.appendingPathComponent("files"), prefix: "Doc_",
                                                  type: .png)) ?? []
        check("artboards to files: one file each", files.count == d.document.artboards.count, "\(files.map(\.lastPathComponent))")
        check("artboards to files: named after them", files.contains { $0.lastPathComponent == "Doc_Hero.png" })
        if let hf = files.first(where: { $0.lastPathComponent == "Doc_Hero.png" }), let src = CGImageSourceCreateWithURL(hf as CFURL, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            check("artboards to files: Hero is 40×40", img.width == 40 && img.height == 40, "\(img.width)x\(img.height)")
        }
        var opts = ExportOptions(); opts.format = .jpeg
        switch await ArtboardExportAs.run(d, options: opts, psd: false, folder: out.appendingPathComponent("exportAs")) {
        case .success(let f): check("export as: each artboard", f.count == d.document.artboards.count && f.allSatisfy { $0.pathExtension == "jpg" })
        case .failure(let e): check("export as: each artboard", false, e.localizedDescription)
        }

        // .photon save and load, PSD round trip
        let saved = out.appendingPathComponent("Artboards.photon")
        do {
            let p = try d.package.saveAs(to: saved, d.document)
            let back = try p.read()
            check(".photon: artboards come back", back.artboards.map(\.artboard) == d.document.artboards.map(\.artboard))
        } catch { check(".photon: save", false, error.localizedDescription) }
        if let (data, _) = try? PSDExport.data(d.document, renderer: d.renderer),
           let pkg = try? DocumentPackage.newUntitled(), let back = try? PSDImport.read(data: data, into: pkg).document {
            check("psd: artboards come back as artboards", back.artboards.map(\.name) == d.document.artboards.map(\.name),
                  "\(back.artboards.map(\.name))")
            check("psd: rectangles kept", back.artboards.compactMap(\.artboardRect) == d.document.artboards.compactMap(\.artboardRect))
        } else { check("psd: round trip", false) }

        // Artboard from Group
        guard let g = makeDocument(300, 200, red: CGPoint(x: 150, y: 100)) else { return }
        g.groupSelected()
        let gid = g.activeLayerID
        NewArtboardDialog.run(g, mode: .fromGroup, name: "From Group", size: NewArtboardDialog.defaultSize(g, mode: .fromGroup), preset: nil)
        check("from group: the group is the artboard", g.document.layer(gid!)?.isArtboard == true && g.document.layer(gid!)?.name == "From Group")
        check("from group: sized to its contents", rect(g, gid) == CGRect(x: 130, y: 80, width: 40, height: 40), "\(String(describing: rect(g, gid)))")
        check("from group: one step", g.undoLabel == "Artboard from Group", g.undoLabel ?? "-")
        g.undo()
        check("from group: undo", g.document.layer(gid!)?.isArtboard == false)

        // dialogs open (and close) without trouble
        NewArtboardDialog.present(g, mode: .new)
        try? await Task.sleep(for: .milliseconds(300))
        check("dialog: New Artboard opens", PSDialog.isOpen)
        PSDialog.closeCurrent()
        ArtboardsToFilesDialog.present(d)
        try? await Task.sleep(for: .milliseconds(300))
        check("dialog: Artboards to Files opens", PSDialog.isOpen)
        PSDialog.closeCurrent()
    }

    // MARK: Slices

    func slices() async {
        session.tool = .crop
        session.selectTool(key: "c", cycle: true)
        check("tools: ⇧C goes to Perspective Crop", session.tool == .perspectiveCrop, session.tool.rawValue)
        session.selectTool(key: "c", cycle: true)
        check("tools: ⇧C goes on to Slice", session.tool == .slice, session.tool.rawValue)
        session.selectTool(key: "c", cycle: true)
        check("tools: ⇧C again to Slice Select", session.tool == .sliceSelect, session.tool.rawValue)
        session.selectTool(key: "c", cycle: true)
        check("tools: ⇧C back to Crop", session.tool == .crop, session.tool.rawValue)
        check("tools: slice cursors", PSCursorLogic.spec(.init(tool: "slice")).glyph == .slice
              && PSCursorLogic.spec(.init(tool: "sliceSelect")).glyph == .sliceSelect)

        guard let d = makeDocument() else { check("slices: document", false); return }
        let ui = SliceUI.shared
        session.tool = .slice
        drag(d, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 150))
        check("slice tool: a user slice", d.document.slices.map(\.rect) == [CGRect(x: 100, y: 100, width: 100, height: 50)],
              "\(d.document.slices.map(\.rect))")
        check("slice tool: one History step", d.undoLabel == "Slice", d.undoLabel ?? "-")
        check("slice tool: five numbered slices with the autos", SliceOps.numbered(d.document).count == 5)
        check("slice tool: shows slices", ui.visible(session))
        // ⇧ draws a square
        drag(d, from: CGPoint(x: 10, y: 200), to: CGPoint(x: 60, y: 220), mods: .shift)
        check("slice tool: ⇧ makes it square", d.document.slices.last?.rect == CGRect(x: 10, y: 200, width: 50, height: 50),
              "\(String(describing: d.document.slices.last?.rect))")
        // Fixed Size style
        ui.style = .fixedSize; ui.styleWidth = 30; ui.styleHeight = 20
        drag(d, from: CGPoint(x: 300, y: 10), to: CGPoint(x: 310, y: 15))
        check("slice tool: Fixed Size", d.document.slices.last?.rect.size == CGSize(width: 30, height: 20), "\(String(describing: d.document.slices.last?.rect))")
        ui.style = .normal

        // Slice Select: click, ⇧-click, move, resize, nudge, delete
        session.tool = .sliceSelect
        let first = d.document.slices[0].id, second = d.document.slices[1].id
        click(d, CGPoint(x: 150, y: 120))
        check("slice select: click selects", ui.selection(d) == [first])
        click(d, CGPoint(x: 30, y: 220), mods: .shift)
        check("slice select: ⇧-click adds", ui.selection(d) == [first, second])
        drag(d, from: CGPoint(x: 150, y: 120), to: CGPoint(x: 160, y: 130))
        check("slice select: drag moves the selected", d.document.slices[0].rect.origin == CGPoint(x: 110, y: 110)
              && d.document.slices[1].rect.origin == CGPoint(x: 20, y: 210), "\(d.document.slices.map(\.rect))")
        check("slice select: one Move Slice step", d.undoLabel == "Move Slice", d.undoLabel ?? "-")
        ui.select([first], in: d)
        drag(d, from: CGPoint(x: 210, y: 135), to: CGPoint(x: 230, y: 135))      // right edge handle
        check("slice select: handle resizes", d.document.slices[0].rect == CGRect(x: 110, y: 110, width: 120, height: 50), "\(d.document.slices[0].rect)")
        _ = key(d, 125, .shift)          // ⇧↓
        check("slice select: ⇧↓ nudges 10 px", d.document.slices[0].rect.minY == 120, "\(d.document.slices[0].rect)")
        // an auto slice: promote it
        click(d, CGPoint(x: 5, y: 5))
        check("slice select: an auto slice selects", ui.selectedAuto[d.id] != nil && ui.selection(d).isEmpty)
        d.promoteAutoSlice()
        check("promote: it's a user slice", d.document.slices.count == 4 && ui.selection(d).count == 1)
        // the right-click menu
        if let items = ArtboardSliceMenus.items(doc: d, session: session, point: CGPoint(x: 150, y: 140)) {
            check("context menu: Photoshop's slice items", items.filter { !$0.isSeparator }.map(\.title) == [
                "Delete Slice", "Edit Slice Options…", "Promote to User Slice", "Combine Slices", "Divide Slice…",
                "Bring to Front", "Bring Forward", "Send Backward", "Send to Back"], items.map(\.title).joined(separator: ", "))
        } else { check("context menu: slice items", false) }
        // divide, combine, arrange
        ui.select([first], in: d)
        let pieces = d.document.slices.count
        var ids: [UUID] = []
        d.sliceEdit("Divide Slice") { ids = SliceOps.divide(first, rows: 1, columns: 3, in: &$0) }
        check("divide: three across", d.document.slices.count == pieces + 2 && ids.count == 3)
        ui.select(Set(ids), in: d)
        d.combineSlices()
        check("combine: back to one", d.document.slices.count == pieces && d.document.slices.contains { $0.rect == CGRect(x: 110, y: 120, width: 120, height: 50) })
        ui.select([second], in: d)
        d.arrangeSlices(.front)
        check("arrange: Bring to Front", d.document.slices.last?.id == second)
        // Delete
        _ = key(d, 51)
        check("delete: the selected slice goes", !d.document.slices.contains { $0.id == second } && d.undoLabel == "Delete Slice")
        // Slice Options
        if let s = d.document.slices.first {
            SliceOptionsDialog.present(d, slice: s.id)
            try? await Task.sleep(for: .milliseconds(300))
            check("dialog: Slice Options opens", PSDialog.isOpen)
            PSDialog.closeCurrent()
            d.sliceEdit("Slice Options") { $0.slices[0].name = "banner"; $0.slices[0].url = "https://example.com" }
        }
        // Slices From Guides
        d.change(label: "New Guide") { $0.guides = [DocGuide(vertical: true, position: 200), DocGuide(vertical: false, position: 100)] }
        d.slicesFromGuides()
        check("slices from guides: four", d.document.slices.count == 4 && SliceOps.numbered(d.document).allSatisfy { !$0.isAuto })
        d.undo()
        check("slices from guides: undo", d.document.slices.first?.name == "banner")

        // Save for Web
        let folder = out.appendingPathComponent("web/images")
        switch await SaveForWebDialog.run(d, which: .allUser, format: .jpeg, quality: 60, to: folder) {
        case .success(let r):
            check("save for web: one image per user slice", r.files.count == d.document.slices.count, "\(r.files.map(\.lastPathComponent))")
            check("save for web: a named slice keeps its name", r.files.contains { $0.lastPathComponent == "banner.jpg" })
            check("save for web: default names", r.files.contains { $0.lastPathComponent.hasPrefix(d.title + "_") })
        case .failure(let e): check("save for web", false, e.localizedDescription)
        }
        switch await SaveForWebDialog.run(d, which: .all, format: .png, quality: 60, to: out.appendingPathComponent("web-all")) {
        case .success(let r): check("save for web: All Slices", r.files.count == SliceOps.numbered(d.document).count)
        case .failure(let e): check("save for web: All Slices", false, e.localizedDescription)
        }
        SaveForWebDialog.present(d)
        try? await Task.sleep(for: .milliseconds(300))
        check("dialog: Save for Web opens", PSDialog.isOpen)
        PSDialog.closeCurrent()

        // .photon keeps them; View ▸ Show ▸ Slices
        if let data = try? DocumentPackage.encode(d.document), let back = try? JSONDecoder().decode(PhotonDocument.self, from: data) {
            check(".photon: slices kept", back.slices == d.document.slices)
        }
        session.tool = .move
        ui.show = false
        check("view: Show ▸ Slices off hides them", !ui.visible(session, doc: d))
        ui.show = true
        check("view: on shows them", ui.visible(session, doc: d))
        d.clearSlices()
        check("view: Clear Slices", d.document.slices.isEmpty && d.undoLabel == "Clear Slices")
    }

    // MARK: Demos for snapshots

    /// Three artboards with content, the Artboard tool on the middle one (handles and "+" show).
    func artboardsDemo() async {
        guard let d = makeDocument(900, 600, red: CGPoint(x: 120, y: 160), background: false), let pkg = Optional(d.package) else { return }
        let red = d.activeLayerID!
        d.select([red])
        d.artboardFromLayers(name: "iPhone", size: CGSize(width: 240, height: 420))
        if let blue = square(pkg, (40, 90, 230), size: 120) {
            var l = DocumentLayerOps.bitmapLayer(asset: blue, name: "Blue", canvas: DocCanvas(width: 120, height: 120))
            l.content.transform = LayerTransform(x: 470, y: 180)
            d.change(label: "Add") { $0.layers.append(l) }
            d.select([l.id])
            d.artboardFromLayers(name: "Tablet", size: CGSize(width: 300, height: 380))
        }
        if let tablet = d.activeLayerID { d.setArtboardRect(tablet, CGRect(x: 360, y: 100, width: 300, height: 380)) }
        d.newArtboard(name: "Web", size: CGSize(width: 260, height: 180), at: CGRect(x: 720, y: 100, width: 260, height: 180))
        if let web = d.activeLayerID { d.setArtboardBackground(web, .other, color: RGB(1, 0.85, 0.3)) }
        if let tablet = d.document.artboards.first(where: { $0.name == "Tablet" }) { d.select([tablet.id]) }
        session.tool = .artboard
        d.fitOnScreen()
        print("ps-artboards-demo:", d.document.canvas.width, "x", d.document.canvas.height, d.document.artboards.map { "\($0.name) \($0.artboardRect!)" })
        try? await Task.sleep(for: .milliseconds(800))
    }

    /// A document with two user slices (one selected), Slice Select up.
    func slicesDemo() async {
        guard let d = makeDocument(600, 400, red: CGPoint(x: 300, y: 200)) else { return }
        d.change(label: "Slices") {
            $0.slices = [DocSlice(rect: CGRect(x: 60, y: 60, width: 200, height: 120)), DocSlice(rect: CGRect(x: 280, y: 180, width: 160, height: 160))]
        }
        SliceUI.shared.select([d.document.slices[1].id], in: d)
        session.tool = .sliceSelect
        d.fitOnScreen()
        print("ps-slices-demo:", SliceOps.numbered(d.document).map { "\($0.number)\($0.isAuto ? "a" : "u") \($0.rect)" })
        try? await Task.sleep(for: .milliseconds(800))
    }
}
