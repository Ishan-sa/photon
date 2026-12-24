import AppKit
import PhotonCore
import SwiftUI

/// `--ps-brushes-suite`: Window ▸ Brush Settings and Brushes, Edit ▸ Define Brush Preset…, .abr and .grd files,
/// the tools that paint with the brush, and the Background and Magic Erasers. Prints PASS or FAIL per check.
/// `--ps-brushes-png <folder>`: with it, saves pictures of the panels and of what was painted.
/// Not covered, because it needs a drag session, a file dialog or a pen: the drags themselves (what they do
/// when let go is), choosing the files (reading and writing them is), and real pressure (events with one are made).
@MainActor final class BrushesSuite {
    let session = DocumentSession.shared
    let ws = WorkspaceController.shared
    let folder: URL?
    private var passed = 0, failed = 0
    private var brushes: Brushes { .shared }
    private var panel: BrushesPanelModel { .shared }

    static func run(_ a: [String]) async {
        guard a.contains("--ps-brushes-suite") else { return }
        await BrushesSuite(folder: PSHarness.value(a, "--ps-brushes-png").map { URL(fileURLWithPath: $0) }).run()
    }

    init(folder: URL?) {
        self.folder = folder
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }
    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    // MARK: Finding and clicking

    private var window: NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) } }

    private func place(_ label: String, in w: NSWindow? = nil) -> NSPoint? {
        guard let w = w ?? window else { return nil }
        return SuiteSpot.all.allObjects.first { $0.name == label && $0.window === w && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 }
            .map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) }
    }

    @discardableResult
    private func click(_ label: String, in w: NSWindow? = nil) async -> Bool {
        guard let w = w ?? window, let p = place(label, in: w) else { print("  no element", label); return false }
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
            await pause(60)
        }
        await pause(300)
        return true
    }

    private func item(_ path: String...) -> NSMenuItem? {
        var menu = NSApp.mainMenu, hit: NSMenuItem?
        for title in path {
            guard let m = menu else { return nil }
            m.delegate?.menuNeedsUpdate?(m); m.update()
            hit = m.items.first { $0.title == title }
            menu = hit?.submenu
        }
        return hit
    }
    private func choose(_ i: NSMenuItem?) async {
        if let i, let m = i.menu { m.performActionForItem(at: m.index(of: i)) }
        await pause(500)
    }

    private func save(_ name: String) async {
        guard let folder, let v = window?.contentView else { return }
        await pause(300)
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }
    private func save(_ w: NSWindow, _ name: String) {
        guard let folder, let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        // (a popover's own background isn't in it)
        let img = NSImage(size: v.bounds.size, flipped: false) { r in NSColor(white: 0.16, alpha: 1).setFill(); r.fill(); return rep.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
        guard let data = img.tiffRepresentation, let out = NSBitmapImageRep(data: data) else { return }
        try? out.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }
    /// The document's picture.
    private func savePicture(_ d: DocumentModel, _ name: String) {
        guard let folder, let cg = d.renderer.cgImage(d.renderer.render(d.document, scale: 1), colorSpace: .sRGB) else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    // MARK: Painting

    /// A stroke with `tool` through canvas points; `pressure` of 0…1 along it.
    private func paint(_ d: DocumentModel, _ tool: PSTool, _ pts: [CGPoint], pressure: (Double) -> Double = { _ in 1 }, modifiers: NSEvent.ModifierFlags = []) async {
        session.tool = tool
        guard let h = CanvasTools.handler(for: tool, doc: d) else { return }
        for (i, p) in pts.enumerated() {
            let e = CanvasEvent(point: p, viewPoint: p, modifiers: modifiers, pressure: pressure(Double(i) / Double(max(pts.count - 1, 1))))
            i == 0 ? h.down(e, doc: d, session: session) : h.drag(e, doc: d, session: session)
        }
        if let p = pts.last { h.up(CanvasEvent(point: p, viewPoint: p, modifiers: modifiers, pressure: 0), doc: d, session: session) }
        GreysWork.shared.land()
        for _ in 0..<100 where d.maskToolState.busy != nil { await pause(50) }
        await pause(60)
    }
    private func line(_ y: Double, _ x0: Double = 60, _ x1: Double = 840, wave: Double = 0) -> [CGPoint] {
        (0...60).map { let t = Double($0) / 60; return CGPoint(x: x0 + (x1 - x0) * t, y: y + sin(t * 2 * .pi) * wave) }
    }

    /// RGBA of the document (or of one layer alone), 900 × 600.
    private func pixels(_ d: DocumentModel, layer: UUID? = nil) -> RGBABitmap {
        var doc = d.document
        if let layer { doc.layers = doc.layers.filter { $0.id == layer } }
        let c = doc.canvas
        return RGBABitmap(ciImage: d.renderer.render(doc, scale: 1).composited(over: CIImage(color: .clear)).cropped(to: CGRect(x: 0, y: 0, width: c.width, height: c.height)))
    }
    private func alpha(_ b: RGBABitmap, _ x: Int, _ y: Int) -> Int { Int(b.pixels[(y * b.width + x) * 4 + 3]) }
    private func covered(_ b: RGBABitmap) -> Int { stride(from: 3, to: b.pixels.count, by: 4).reduce(0) { $0 + (b.pixels[$1] > 20 ? 1 : 0) } }

    /// A selection in canvas px.
    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Mask {
        Mask(base: 0, items: [MaskItem(.add, .path(VectorPath.rectangle(CGRect(x: x / 900, y: y / 600, width: w / 900, height: h / 600))))])
    }

    private func newLayer(_ d: DocumentModel) -> UUID {
        d.newPixelLayer()
        return d.activeLayerID!
    }

    // MARK: The checks

    func run() async {
        defer { print("brushes suite: \(passed) passed, \(failed) failed") }
        session.newDocument(width: 900, height: 600, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, bitDepth: 8, name: "Brushes")
        await pause(700)
        guard let d = session.active else { return check("a document is open", false) }
        ws.update(animated: false) { l in for id in PanelID.photoshop { l.close(id) } }
        brushes.reset()
        session.foreground = .black; session.background = .white
        session.brushOpacity = 100; session.brushFlow = 100; session.brushHardness = 100; session.brushSize = 40
        await panels()
        await settings(d)
        await presets(d)
        await define(d)
        await files()
        await tools(d)
        await erasers()
        brushes.reset()
    }

    private func panels() async {
        await PSHarness.press("f5"); await pause(500)
        check("F5 opens Brush Settings", ws.layout.isShowing(PanelID.brushSettings))
        await PSHarness.press("f5"); await pause(500)
        check("F5 closes it", !ws.layout.isShowing(PanelID.brushSettings))
        for (t, id) in [("Brush Settings", PanelID.brushSettings), ("Brushes", PanelID.brushes)] {
            await choose(item("Window", t))
            check("Window ▸ \(t) opens it", ws.layout.isShowing(id) && item("Window", t)?.state == .on)
        }
    }

    private func settings(_ d: DocumentModel) async {
        ws.update(animated: false) { l in l.close(PanelID.brushes) }
        await pause(400)
        check("every section is there", BrushSection.allCases.allSatisfy { place($0.label) != nil }, BrushSection.allCases.filter { place($0.label) == nil }.map(\.label).joined(separator: ", "))
        check("a plain round brush paints as ever (nothing kept with the stroke)", brushes.mark(for: .brush, session, doc: d) == nil)
        for s in BrushSection.allCases where s.hasPage {
            await click(s.label)
            check("\(s.label) opens and is on", BrushSettingsPanelModel.shared.section == s && brushes.isOn(s))
            await save("settings-\(s.rawValue).png")
        }
        await click("Brush Tip Shape")
        await click("Tip 3")
        check("a click on a tip takes it", brushes.settings.tip.sample != nil, "\(brushes.settings.tip)")
        await save("settings-tip-picked.png")
        await click("Shape Dynamics on")
        check("the tick turns a section off", !brushes.isOn(.shape))
        await click("Shape Dynamics on")
        await click("Wet Edges")
        check("Wet Edges has no page, just a tick", brushes.isOn(.wetEdges) && BrushSettingsPanelModel.shared.section != .wetEdges)
        await click("Scattering lock")
        let kept = brushes.settings.scatter
        brushes.choose(BrushSheet.standard.named("Hard Round")!, remember: false)
        check("a locked section stays when a preset is picked", brushes.locked == [.scatter] && brushes.settings.scatter == kept && !brushes.isOn(.shape) && !brushes.isOn(.wetEdges))
        brushes.locked = []
        brushes.reset()
        // in a wide floating panel the pages are beside the sections
        if let folder {
            PSHarness.viewPNG(BrushSettingsPanel(session: session).environment(\.panelWidth, 520).frame(width: 520), to: folder.appendingPathComponent("settings-wide.png"), label: "brush-settings")
        }
    }

    private func presets(_ d: DocumentModel) async {
        ws.update(animated: false) { l in l.close(PanelID.brushSettings); if !l.isShowing(PanelID.brushes) { l.show(PanelID.brushes) } }
        await pause(500)
        session.brushSize = 25
        await click("Chalk")
        check("a click picks a preset with its size", brushes.picked?.name == "Chalk" && session.brushSize == 60 && brushes.isPicked && brushes.settings.tip.sample != nil)
        check("and it's the first of the recent ones", BrushLibrary.shared.recent.first?.name == "Chalk" && place("Recent Chalk") != nil)
        session.brushSize = 90
        check("another size is a changed preset", brushes.settings.tip.diameter == 90 && brushes.isPicked)
        await save("brushes.png")
        panel.search = "round"; await pause(300)
        check("Search leaves what matches", place("Soft Round") != nil && place("Chalk") == nil)
        panel.search = ""; await pause(300)
        // new, renamed, moved, deleted: saved each time
        func disk() -> BrushSheet { BrushLibrary(file: BrushLibrary.defaultFile).sheet }
        panel.addGroup("Mine"); panel.add(name: "My Chalk", tool: true, color: true)
        let mine = disk().named("Mine/My Chalk")
        check("New Brush keeps the brush, the tool's settings and the colour in the selected group", mine?.brush.tip.diameter == 90 && mine?.tool?.opacity == 1 && mine?.color == .black, "\(String(describing: mine))")
        guard let mine else { return }
        panel.rename(mine.id, to: "Big Chalk")
        _ = PresetDrag.start(.brush(mine.id))
        check("a drag puts it in front of another", panel.drop(on: disk().named("Spatter")!.id) && disk().groups.first { $0.name == "Special Effects Brushes" }?.brushes.first?.name == "Big Chalk")
        panel.delete(mine.id)
        check("deleted", disk().brush(mine.id) == nil)
        await pause(300)
        await click("Create new brush"); await pause(700)
        let asked = NSApp.windows.first { w in w.isVisible && SuiteSpot.all.allObjects.contains { $0.name == "OK" && $0.window === w } }
        check("the button asks for a name", asked != nil, NSApp.windows.filter(\.isVisible).map { "\(Swift.type(of: $0))" }.joined(separator: ", "))
        if let asked {
            save(asked, "new-brush.png")
            await click("Cancel", in: asked)
        }
        // , and . step through them
        session.tool = .brush
        brushes.choose(BrushSheet.standard.named("Soft Round")!, remember: false)
        PSBrushPresets.step(1)
        check(". takes the next preset", brushes.picked?.name == "Hard Round", brushes.picked?.name ?? "-")
        await pause(500)
        await click("Brush presets"); await pause(700)
        let picker = NSApp.windows.first { w in w.isVisible && w !== window && SuiteSpot.all.allObjects.contains { $0.name == "Hard Round" && $0.window === w } }
        check("the options bar's arrow opens the presets", picker != nil)
        if let picker {
            save(picker, "picker.png")
            await click("Hard Round Pressure Size", in: picker)
            check("a click there picks one", brushes.picked?.name == "Hard Round Pressure Size", brushes.picked?.name ?? "-")
            if picker.isVisible { picker.close() }
        }
        brushes.reset()
    }

    private func define(_ d: DocumentModel) async {
        let id = newLayer(d)
        session.brushSize = 30; session.brushHardness = 100
        await paint(d, .brush, [CGPoint(x: 100, y: 100), CGPoint(x: 160, y: 100)])
        await paint(d, .brush, [CGPoint(x: 130, y: 70), CGPoint(x: 130, y: 130)])
        d.selection = box(60, 40, 150, 120)
        let p = d.defineBrushPreset("Plus")
        check("Define Brush Preset: the dark part of the selection, trimmed", p.map { abs($0.brush.tip.diameter - 90) <= 2 } == true, "\(String(describing: p?.brush.tip.diameter))")
        check("Edit ▸ Define Brush Preset… is there", item("Edit", "Define Brush Preset…")?.isEnabled == true)
        d.selection = nil
        if let p {
            panel.selected = nil
            panel.add(p)
            check("the new brush is in hand", brushes.picked?.id == p.id && abs(session.brushSize - p.brush.tip.diameter) <= 1)
            let l = newLayer(d)
            await paint(d, .brush, [CGPoint(x: 400, y: 300)])
            let b = pixels(d, layer: l)
            check("a click stamps it", alpha(b, 400, 300) > 200 && alpha(b, 400, 265) > 200 && alpha(b, 435, 300) > 200 && alpha(b, 430, 270) < 10, "\(alpha(b, 400, 300)) \(alpha(b, 430, 270))")
            panel.delete(p.id)
        }
        _ = id
        d.selection = box(810, 540, 45, 30)
        check("nothing dark makes no brush", d.defineBrushPreset("None") == nil)
        d.selection = nil
        while d.canUndo { d.undo() }
        brushes.reset()
    }

    private func files() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-brush-files-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let shelf = BrushShelf.shared
        shelf.change { $0 = .standard }
        let url = dir.appendingPathComponent("Dry Set.abr")
        panel.selected = shelf.sheet.groups[1].id
        let out = panel.exported.all.map(\.name)
        panel.export(to: url)
        let n = shelf.sheet.groups.count
        check("opening an .abr loads it; a photo goes on", PresetFiles.take([url, URL(fileURLWithPath: "/tmp/a.jpg")]).map(\.lastPathComponent) == ["a.jpg"])
        check("its brushes are after the others, in their group", shelf.sheet.groups.count == n + 1 && shelf.sheet.groups.last?.brushes.map(\.name) == out && shelf.sheet.groups.last?.brushes.first?.brush.texture != nil,
              "\(shelf.sheet.groups.map(\.name))")
        session.alert = nil
        let bad = dir.appendingPathComponent("Bad.abr"), before = shelf.sheet
        try? Data([0, 6, 0, 2, 0x38, 0x42, 0x49, 0x4D, 1, 2, 3]).write(to: bad)
        _ = PresetFiles.take([bad])
        check("a damaged one is refused with a message", shelf.sheet == before && session.alert?.contains("Bad.abr") == true, session.alert ?? "-")
        session.alert = nil; await pause(400)
        let grd = dir.appendingPathComponent("Sky.grd"), g = GradientsPanelModel.shared
        try? GradientFile.write([GradientPreset("Suite Dusk", GradientPreset.builtIn()[3].gradient, group: "Suite")], to: grd)
        check("a .grd loads beside the gradient presets", PresetFiles.take([grd]).isEmpty && GradientPresetLibrary.shared.saved.contains { $0.name == "Suite Dusk" && $0.group == "Suite" })
        g.delete(.group("Suite"))
        shelf.change { $0 = .standard }
        panel.selected = nil
    }

    private func tools(_ d: DocumentModel) async {
        ws.update(animated: false) { l in l.close(PanelID.brushes) }
        // one of each preset, as a picture to look at
        var used: [(String, Int)] = []
        let row: [String] = ["Chalk", "Charcoal", "Bristle", "Watercolor", "Spatter", "Confetti"]
        for (i, n) in row.enumerated() {
            let l = newLayer(d)
            session.foreground = RGB(0.1, 0.25, 0.55)
            brushes.choose(shelfBrush(n), remember: false)
            await paint(d, .brush, line(60 + Double(i) * 95, wave: 20)) { 0.15 + 0.85 * sin($0 * .pi) }
            used.append((n, covered(pixels(d, layer: l))))
            if case .paint(let p) = d.document.layer(l)?.content, case .stroke(let s) = p.items.last {
                check("\(n): one stroke, with its brush kept", p.items.count == 1 && s.stroke.brush?.settings.samples == brushes.settings.samples)
            } else { check("\(n) painted a stroke", false) }
        }
        check("they all painted", used.allSatisfy { $0.1 > 1500 }, "\(used)")
        savePicture(d, "strokes.png")
        await save("strokes-window.png")

        // the preview while dragging is what the stroke is
        for n in ["Chalk", "Spatter", "Watercolor"] {
            let l = newLayer(d)
            brushes.choose(shelfBrush(n), remember: false)
            session.foreground = .black
            session.tool = .brush
            let pts = line(300, wave: 40)
            guard let h = CanvasTools.handler(for: .brush, doc: d) else { continue }
            for (i, p) in pts.enumerated() {
                let e = CanvasEvent(point: p, viewPoint: p, modifiers: [], pressure: 1)
                i == 0 ? h.down(e, doc: d, session: session) : h.drag(e, doc: d, session: session)
            }
            let live = PaintPreview.shared.isActive
            h.up(CanvasEvent(point: pts.last!, viewPoint: pts.last!, modifiers: [], pressure: 1), doc: d, session: session)
            GreysWork.shared.land(); await pause(80)
            check("\(n) shows while it's painted", live && covered(pixels(d, layer: l)) > 1000)
        }

        // the other tools take the same brush
        let l = newLayer(d)
        session.foreground = RGB(0.8, 0.2, 0.1)
        brushes.reset(); session.brushSize = 200; session.brushHardness = 100
        await paint(d, .brush, line(300))
        let full = covered(pixels(d, layer: l))
        brushes.choose(shelfBrush("Spatter"), remember: false)
        await paint(d, .eraser, line(300))
        let left = covered(pixels(d, layer: l))
        check("the Eraser takes away the shape of the brush", left < full && left > full / 5, "\(full) → \(left)")
        for t in [PSTool.smudge, .blur, .mixerBrush, .dodge, .cloneStamp, .pencil] {
            let undo = d.revision
            if t == .cloneStamp { await paint(d, t, [CGPoint(x: 300, y: 300)], modifiers: .option) }
            let before = pixels(d)
            await paint(d, t, line(320, 100, 700, wave: 30))
            check("\(t.label) paints with it", d.revision != undo && pixels(d).pixels != before.pixels, session.alert ?? "")
            session.alert = nil
        }
        savePicture(d, "tools.png")
        while d.canUndo { d.undo() }
        await pause(300)
        brushes.reset()
    }
    private func shelfBrush(_ n: String) -> BrushPreset { BrushSheet.standard.named(n)! }

    // MARK: The erasers

    private func erasers() async {
        // a red disc on blue, on the Background itself
        session.newDocument(width: 900, height: 600, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, bitDepth: 8, name: "Erasers")
        await pause(700)
        guard let d = session.active, let back = d.document.layers.first else { return check("a document for the erasers", false) }
        session.brushSize = 1200; session.brushHardness = 100; session.foreground = RGB(0.15, 0.4, 0.9)
        d.select([back.id])
        await paint(d, .brush, [CGPoint(x: 450, y: 300)])
        session.brushSize = 300; session.foreground = RGB(0.9, 0.25, 0.1)
        await paint(d, .brush, [CGPoint(x: 450, y: 300)])
        let start = d.document
        await PSHarness.press("e"); await PSHarness.press("shift+e")
        check("⇧E goes from the Eraser to the Background Eraser", session.tool == .backgroundEraser, session.tool.rawValue)
        await PSHarness.press("shift+e")
        check("then the Magic Eraser", session.tool == .magicEraser, session.tool.rawValue)
        let s = EraserSettings.shared
        s.tolerance = 25; s.sampling = .continuous; s.limits = .contiguous
        session.brushSize = 120
        // round the disc, its centre in the blue
        let ring = (0...120).map { let a = Double($0) / 120 * 2 * .pi; return CGPoint(x: 450 + cos(a) * 185, y: 300 + sin(a) * 185) }
        session.tool = .backgroundEraser
        guard let h = CanvasTools.handler(for: .backgroundEraser, doc: d) else { return }
        for (i, p) in ring.enumerated() {
            let e = CanvasEvent(point: p, viewPoint: p, modifiers: [], pressure: 1)
            i == 0 ? h.down(e, doc: d, session: session) : h.drag(e, doc: d, session: session)
            if i == 60 { await save("background-eraser-live.png") }
        }
        h.up(CanvasEvent(point: ring[0], viewPoint: ring[0], modifiers: [], pressure: 0), doc: d, session: session)
        GreysWork.shared.land(); await pause(200)
        var b = pixels(d)
        check("the blue goes along the stroke, the disc stays", alpha(b, 450 + 185, 300) == 0 && alpha(b, 450, 300) == 255 && alpha(b, 450 + 135, 300) == 255 && alpha(b, 20, 20) == 255,
              "\(alpha(b, 635, 300)) \(alpha(b, 450, 300)) \(alpha(b, 585, 300)) \(alpha(b, 20, 20))")
        check("the Background is “Layer 0” now", d.document.layers.first?.name == "Layer 0" && d.document.layers.first?.isBackground == false, d.document.layers.first?.name ?? "-")
        await save("background-eraser.png"); savePicture(d, "background-eraser-picture.png")
        check("in one step", d.undoLabel == "Background Eraser", d.undoLabel ?? "-")
        d.undo()
        check("undo has the Background back", d.document == start)
        s.protectForeground = true; session.foreground = RGB(0.15, 0.4, 0.9)
        await paint(d, .backgroundEraser, [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)])
        check("Protect Foreground Color keeps it", alpha(pixels(d), 150, 100) == 255)
        s.protectForeground = false; session.alert = nil
        while d.document != start, d.canUndo { d.undo() }

        session.tool = .magicEraser
        s.magicTolerance = 32; s.contiguous = true; s.magicOpacity = 100
        await d.magicErase(at: CGPoint(x: 20, y: 20), session: session)
        b = pixels(d)
        check("the Magic Eraser clears the blue in one click", alpha(b, 20, 20) == 0 && alpha(b, 880, 580) == 0 && alpha(b, 450, 300) == 255 && d.undoLabel == "Magic Eraser", d.undoLabel ?? "-")
        await save("magic-eraser.png")
        d.undo()
        s.magicOpacity = 50
        await d.magicErase(at: CGPoint(x: 20, y: 20), session: session)
        check("at half opacity it leaves half", abs(alpha(pixels(d), 20, 20) - 128) <= 2, "\(alpha(pixels(d), 20, 20))")
        s.magicOpacity = 100
        d.undo()
        d.change(label: "Lock") { $0.update(start.layers[0].id) { $0.locks.all = true } }
        await d.magicErase(at: CGPoint(x: 20, y: 20), session: session)
        check("a locked layer is refused with a reason", session.alert?.contains("magic eraser") == true || session.alert?.contains("locked") == true, session.alert ?? "-")
        session.alert = nil
        if d.canUndo { d.undo() }
    }
}
