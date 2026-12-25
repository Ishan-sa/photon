import AppKit
import PhotonCore
import SwiftUI

/// `--ps-swatches-suite`: Window ▸ Color, Swatches and Gradients through the menu bar, F6 and the
/// panels with real mouse events. Prints PASS or FAIL per check.
/// `--ps-swatches-png <folder>`: with it, saves pictures of the window with each kind of Color panel.
/// Not covered, because it needs a drag session or a file dialog: the drags themselves (what they do
/// when let go is), and choosing the files (reading and writing them is).
@MainActor final class SwatchesSuite {
    let session = DocumentSession.shared
    let ws = WorkspaceController.shared
    let folder: URL?
    private var passed = 0, failed = 0
    private var colour: ColorPanelModel { .shared }
    private var swatches: SwatchesPanelModel { .shared }
    private var gradients: GradientsPanelModel { .shared }

    static func run(_ a: [String]) async {
        guard a.contains("--ps-swatches-suite") else { return }
        await SwatchesSuite(folder: PSHarness.value(a, "--ps-swatches-png").map { URL(fileURLWithPath: $0) }).run()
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
    private var sheet: NSWindow? { NSApp.windows.compactMap(\.attachedSheet).first }

    /// The middle of what's marked `label` (`suiteSpot`), in the window it's in.
    private func place(_ label: String, in w: NSWindow? = nil) -> NSPoint? {
        guard let w = w ?? window else { return nil }
        return SuiteSpot.all.allObjects.first { $0.name == label && $0.window === w && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 }
            .map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) }
    }

    private func post(_ t: NSEvent.EventType, _ p: NSPoint, _ m: NSEvent.ModifierFlags, _ clicks: Int, in w: NSWindow) {
        if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: clicks, pressure: t == .leftMouseUp ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
    }

    @discardableResult
    private func click(_ label: String, _ m: NSEvent.ModifierFlags = [], clicks: Int = 1, off: CGSize = .zero, in w: NSWindow? = nil) async -> Bool {
        guard let w = w ?? window, let p = place(label, in: w).map({ NSPoint(x: $0.x + off.width, y: $0.y + off.height) }) else { print("  no element", label); return false }
        for n in 1...clicks {
            post(.leftMouseDown, p, m, n, in: w); await pause(40)
            post(.leftMouseUp, p, m, n, in: w); await pause(60)
        }
        await pause(250)
        return true
    }

    /// The Color panel's tracks, top to bottom then left to right.
    private var tracks: [NSView] {
        func all(_ v: NSView) -> [NSView] { v is ColorTrack.TrackView ? [v] : v.subviews.flatMap(all) }
        return (window?.contentView.map(all) ?? []).sorted {
            let a = $0.convert($0.bounds, to: nil), b = $1.convert($1.bounds, to: nil)
            return abs(a.maxY - b.maxY) > 6 ? a.maxY > b.maxY : a.minX < b.minX
        }
    }

    /// A press on track `i`, a drag along `pts` (fractions across and down) and the release. Returns
    /// the longest any one of the events took, in ms.
    @discardableResult
    private func drag(_ i: Int, _ pts: [CGPoint], _ m: NSEvent.ModifierFlags = [], during: () -> Void = {}) async -> Double {
        guard tracks.indices.contains(i), let w = window else { check("track \(i) is there", false, "\(tracks.count) tracks"); return .infinity }
        let v = tracks[i]
        func at(_ p: CGPoint) -> NSPoint { v.convert(CGPoint(x: p.x * v.bounds.width, y: p.y * v.bounds.height), to: nil) }
        var worst = 0.0
        for (n, p) in pts.enumerated() {
            guard let e = NSEvent.mouseEvent(with: n == 0 ? .leftMouseDown : .leftMouseDragged, location: at(p), modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            let t = Date()
            w.sendEvent(e)
            // what the panels draw for it, too
            w.contentView?.layoutSubtreeIfNeeded(); CATransaction.flush()
            worst = max(worst, Date().timeIntervalSince(t) * 1000)
            await pause(12)
            during()
        }
        if let e = NSEvent.mouseEvent(with: .leftMouseUp, location: at(pts.last ?? .zero), modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) { w.sendEvent(e) }
        await pause(120)
        return worst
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
        await pause(250)
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    private func near(_ a: RGB, _ b: RGB, _ by: Double = 0.012) -> Bool { abs(a.r - b.r) <= by && abs(a.g - b.g) <= by && abs(a.b - b.b) <= by }

    // MARK: The checks

    func run() async {
        defer { print("swatches suite: \(passed) passed, \(failed) failed") }
        guard let d = session.active else { return check("a document is open", false) }
        // only these panels, so all of them are in view
        ws.update(animated: false) { l in for id in PanelID.photoshop { l.close(id) } }
        await panels()
        await color(d)
        await swatchesPanel(d)
        await gradientsPanel(d)
        await gradientTool(d)
        await dropping(d)
        await profiles()
        await intensity()
    }

    private func panels() async {
        check("none of them is open", ![PanelID.colorPicker, PanelID.swatches, PanelID.gradients].contains { ws.layout.isShowing($0) })
        await PSHarness.press("f6"); await pause(400)
        check("F6 opens the Color panel, not the Color Picker", ws.layout.isShowing(PanelID.colorPicker) && session.sheet == nil && tracks.count == 2, "\(tracks.count) tracks")
        await PSHarness.press("f6"); await pause(400)
        check("F6 closes it", !ws.layout.isShowing(PanelID.colorPicker))
        for (t, id) in [("Color", PanelID.colorPicker), ("Swatches", PanelID.swatches), ("Gradients", PanelID.gradients)] {
            await choose(item("Window", t))
            check("Window ▸ \(t) opens it", ws.layout.isShowing(id) && item("Window", t)?.state == .on)
        }
    }

    // MARK: Color

    private func color(_ d: DocumentModel) async {
        colour.chosen = .hueCube; colour.isForeground = true
        session.foreground = .black; session.background = .white
        await pause(300)
        // the cube: red's corner, then the hue strip
        let rev = d.revision, placed = DocCanvasNSView.placed
        await drag(0, [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 0)])
        check("Hue Cube: its top right corner is the pure hue", near(session.foreground, RGB(1, 0, 0)), "\(session.foreground)")
        await drag(1, [CGPoint(x: 0.5, y: 0.9), CGPoint(x: 0.5, y: 2.0 / 3)])
        check("the strip turns the hue", near(session.foreground, RGB(0, 1, 0), 0.03), "\(session.foreground)")
        await save("hue-cube.png")
        await drag(0, [CGPoint(x: 0.2, y: 0.3)], .option)
        check("⌥-click sets the background and leaves the foreground", near(session.background, RGB(0.56, 0.7, 0.56), 0.03) && near(session.foreground, RGB(0, 1, 0), 0.03), "\(session.background)")
        check("the colours used are the recent ones", PaintSettings.shared.recentColors.first == session.background && PaintSettings.shared.recentColors.contains(session.foreground))

        // boxes
        await click("Set background color", off: CGSize(width: 7, height: -7))
        check("a click on the background box makes it active", !colour.isForeground && session.sheet == nil)
        let fg = session.foreground
        await drag(0, [CGPoint(x: 0, y: 0)])
        check("the cube now changes the background", near(session.background, .white) && session.foreground == fg, "\(session.background)")
        await click("Set background color", off: CGSize(width: 7, height: -7))
        check("a click on the active box opens the Color Picker for it", session.sheet == .colorPicker(foreground: false) && sheet != nil)
        session.sheet = nil; await pause(500)
        await click("Set foreground color", off: CGSize(width: -7, height: 7))
        check("and the foreground box takes over again", colour.isForeground && session.sheet == nil)

        // sliders
        colour.chosen = .rgb; session.foreground = RGB(0.2, 0.4, 0.6); await pause(300)
        check("RGB Sliders: three and the ramp", tracks.count == 4, "\(tracks.count)")
        await drag(0, [CGPoint(x: 0.1, y: 0.3), CGPoint(x: 1, y: 0.3)])
        check("R to its end", near(session.foreground, RGB(1, 0.4, 0.6)), "\(session.foreground)")
        await drag(1, [CGPoint(x: 0.3, y: 0.3), CGPoint(x: -0.5, y: 0.3)])
        check("past the edge stops at 0", near(session.foreground, RGB(1, 0, 0.6)), "\(session.foreground)")
        await save("rgb.png")

        // smoothness: a long drag, the document untouched
        let drawn = colour.drawn
        await pause(400)
        let was = (d.revision, DocCanvasNSView.placed)
        let path = (0...90).map { CGPoint(x: 0.5 + 0.5 * sin(Double($0) / 9), y: 0.3) }
        var rendering = false
        let worst = await drag(2, path) { rendering = rendering || CanvasContextMenuProbe.canvas(d)?.isRendering == true }
        check("a long drag doesn't redraw the document", was == (d.revision, DocCanvasNSView.placed) && !rendering && rev == d.revision,
              "revision \(was.0) → \(d.revision), placed \(was.1) → \(DocCanvasNSView.placed), rendering \(rendering)")
        print(String(format: "  slowest of 91 drag events %.1f ms (debug build), %d pictures drawn; canvas placed %d times in the cube's drags", worst, colour.drawn - drawn, was.1 - placed))
        check("no event of it stalls", worst < 100, String(format: "%.1f ms", worst))
        let again = colour.drawn
        await drag(2, path)
        check("the same drag again draws no new ramps", colour.drawn == again, "\(colour.drawn - again)")

        colour.chosen = .hsb; session.foreground = RGB(0.5, 0.5, 0.5); await pause(300)
        await drag(0, [CGPoint(x: 0.25, y: 0.3), CGPoint(x: 1.0 / 3, y: 0.3)])
        check("HSB: a grey keeps the hue it's given", session.foreground == RGB(0.5, 0.5, 0.5) && abs(colour.values()[0] - 120) < 2, "\(colour.values())")
        await drag(1, [CGPoint(x: 0.5, y: 0.3), CGPoint(x: 1, y: 0.3)])
        check("so raising S gives that hue", near(session.foreground, RGB(0, 0.5, 0), 0.02), "\(session.foreground)")
        await save("hsb.png")
        colour.chosen = .lab; session.foreground = .white; await pause(300)
        check("Lab of white", zip(colour.values(), [100, 0, 0]).allSatisfy { abs($0 - $1) < 0.05 }, "\(colour.values())")
        colour.set([54.29, 80.81, 69.89]); check("and of red", near(session.foreground, RGB(1, 0, 0), 0.01), "\(session.foreground)")
        await save("lab.png")
        colour.chosen = .web; session.foreground = RGB(0.5, 0.5, 0.5); await pause(300)
        await drag(0, [CGPoint(x: 0.63, y: 0.3)])
        check("Web Color Sliders stop at multiples of 33", PSColorMath.hex(session.foreground).hasPrefix("99") && PSColorMath.webSafe(session.foreground) == session.foreground, PSColorMath.hex(session.foreground))
        await save("web.png")
        colour.chosen = .gray; await pause(300)
        await drag(0, [CGPoint(x: 0.1, y: 0.3), CGPoint(x: 1, y: 0.3)])
        check("Grayscale Slider: K 100 is black", near(session.foreground, .black) && tracks.count == 2, "\(session.foreground)")
        colour.chosen = .brightnessCube; session.foreground = RGB(1, 0, 0); await pause(300)
        await drag(0, [CGPoint(x: 0.5, y: 0)])
        check("Brightness Cube: hue across", near(session.foreground, RGB(0, 1, 1), 0.03), "\(session.foreground)")
        await drag(1, [CGPoint(x: 0.5, y: 0.5)])
        check("brightness beside it", near(session.foreground, RGB(0, 0.5, 0.5), 0.03), "\(session.foreground)")
        await save("brightness-cube.png")
        colour.chosen = .wheel; session.foreground = RGB(1, 0, 0); await pause(300)
        func wheel(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x + 1) / 2, y: (p.y + 1) / 2) }
        await drag(0, [wheel(HueWheel.point(hue: 0.1, radius: 0.9)), wheel(HueWheel.point(hue: 2.0 / 3, radius: 0.5))])
        check("Color Wheel: the ring turns the hue", near(session.foreground, RGB(0, 0, 1), 0.03), "\(session.foreground)")
        await drag(0, [wheel(HueWheel.point(s: 0.5, b: 1))])
        check("the triangle has saturation and brightness", near(session.foreground, RGB(0.5, 0.5, 1), 0.03), "\(session.foreground)")
        await save("wheel.png")

        session.foreground = RGB(1, 0.5, 0)
        colour.copyHTML(); let html = ColorPanelModel.pasteboard.string(forType: .string)
        colour.copyHex()
        check("Copy Color as HTML and Hex Code", html == "color=\"#ff8000\"" && ColorPanelModel.pasteboard.string(forType: .string) == "ff8000", html ?? "-")
    }

    // MARK: Swatches

    private func swatchesPanel(_ d: DocumentModel) async {
        check("Photon's five groups", swatches.sheet.groups.map(\.name) == ["Pure", "Light", "Pastel", "Dark", "Grays"])
        colour.chosen = .rgb; await pause(300)
        let rev = d.revision
        await click("Orange")
        check("a click sets the foreground", near(session.foreground, RGB(1, 0.5, 0), 0.001) && PaintSettings.shared.recentColors.first == session.foreground, "\(session.foreground)")
        await click("Azure", .command)
        check("⌘-click sets the background", near(session.background, RGB(0, 0.5, 1), 0.001) && near(session.foreground, RGB(1, 0.5, 0), 0.001), "\(session.background)")
        await click("Dark Red", .option)
        check("⌥-click too", near(session.background, RGB(0.5, 0, 0), 0.001), "\(session.background)")
        check("none of them changes the document", d.revision == rev)
        await click("Grays")
        check("a click on a folder closes it", place("50% Gray") == nil && place("Orange") != nil)
        await click("Grays")
        check("and opens it", place("50% Gray") != nil)
        swatches.search = "pastel"; await pause(300)
        check("Search leaves what matches", place("Pastel Blue") != nil && place("Orange") == nil)
        swatches.search = ""; await pause(300)

        // new, renamed, moved, deleted: saved each time
        session.foreground = RGB(0.1, 0.45, 0.95)
        swatches.addGroup("Client"); await pause(300)
        await click("Create new swatch from the foreground color (⌥-click: without asking for a name)", .option)
        let mine = swatches.sheet.groups.last?.swatches.first
        check("⌥ on New Swatch adds the foreground to the selected group", mine?.color == session.foreground && mine?.name == "Swatch 1", "\(String(describing: mine))")
        guard let mine else { return }
        await click("Create new swatch from the foreground color (⌥-click: without asking for a name)")
        let asked = NSApp.windows.first { $0.isVisible && $0 !== window && String(describing: Swift.type(of: $0)).contains("Popover") }
        check("without it the name is asked", asked != nil && swatches.sheet.groups.last?.swatches.count == 1)
        if let asked { await click("Cancel", in: asked) }
        swatches.change { $0.rename(mine.id, to: "Brand Blue") }
        func onDisk() -> SwatchSheet { SwatchLibrary(file: SwatchLibrary.defaultFile).sheet }
        check("renamed, in Photon's support folder", onDisk().swatch(mine.id)?.name == "Brand Blue")
        let first = swatches.sheet.groups[0].swatches[0].id
        _ = PresetDrag.start(.swatch(mine.id))
        check("let go on another swatch it goes in front of it", swatches.drop(on: first) && onDisk().groups[0].swatches.first?.name == "Brand Blue" && PresetDrag.item == nil)
        _ = PresetDrag.start(.swatchGroup(swatches.sheet.groups.last!.id))
        check("a folder goes in front of another", swatches.drop(on: swatches.sheet.groups[0].id) && onDisk().groups.first?.name == "Client")
        _ = PresetDrag.start(.color(RGB(0.3, 0.3, 0.9)))
        check("a recent colour let go below them all is a new swatch", swatches.drop(on: nil) && onDisk().loose.last?.color == RGB(0.3, 0.3, 0.9))
        swatches.delete(swatches.sheet.loose.last!.id)
        check("deleted", onDisk().loose.isEmpty)
        await save("swatches.png")
        for l in PresetLook.allCases { swatches.look = l; await save("swatches-\(l.rawValue).png") }
        swatches.look = .smallThumbnail

        // files
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-swatch-files-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for f in SwatchFile.Format.allCases {
            swatches.selected = swatches.sheet.groups[1].id
            let url = dir.appendingPathComponent("Out.\(f.rawValue)"), names = swatches.exported.all.map(\.name)
            swatches.export(to: url, as: f)
            let count = swatches.sheet.groups.count
            swatches.importFiles([url])
            check("export and import .\(f.rawValue)", swatches.sheet.groups.count == count + 1 && swatches.sheet.groups.last?.swatches.map(\.name) == names
                  && swatches.sheet.groups.last?.name == (f == .aco ? "Out" : "Pure"), "\(swatches.sheet.groups.map(\.name))")
        }
        let bad = dir.appendingPathComponent("Bad.ase"), before = swatches.sheet
        try? Data("ASEF nonsense".utf8).write(to: bad)
        swatches.importFiles([bad])
        check("a damaged file is refused with a message", swatches.sheet == before && session.alert?.contains("Bad.ase") == true, session.alert ?? "-")
        session.alert = nil; await pause(500)

        // the Color Picker's button
        session.foreground = RGB(0.9, 0.1, 0.4); swatches.selected = nil
        session.sheet = .colorPicker(foreground: true); await pause(700)
        let pressed = await click("Add to Swatches", in: sheet)
        check("the Color Picker's Add to Swatches adds one", pressed && swatches.sheet.loose.last.map { near($0.color, RGB(0.9, 0.1, 0.4)) } == true, "\(swatches.sheet.loose)")
        session.sheet = nil; await pause(500)
    }

    // MARK: Gradients

    private func fill(_ d: DocumentModel) -> GradientFill? {
        if case .fill(let f) = d.activeLayer?.content, case .gradient(let g) = f.kind { return g }
        return nil
    }

    private func gradientsPanel(_ d: DocumentModel) async {
        ws.update(animated: false) { l in l.close(PanelID.swatches) }
        await pause(400)
        let start = d.document
        if let l = d.document.layers.first { d.select([l.id]) }
        await click("Copper")
        ws.update(animated: false) { l in l.close(PanelID.properties) }      // a new fill layer shows its own
        await pause(400)
        let copper = GradientPreset.builtIn().first { $0.name == "Copper" }!.gradient
        check("a click makes a Gradient Fill layer", d.document.allLayers.count == start.allLayers.count + 1 && fill(d)?.stops == copper.stops, "\(String(describing: d.activeLayer?.name))")
        check("one step, with Photoshop's name", d.undoLabel == "New Gradient Fill Layer", d.undoLabel ?? "-")
        if let id = d.activeLayerID, var g = fill(d) {
            g.angle = 33; g.style = .radial
            d.change(label: "Lay Out") { $0.update(id) { $0.content = .fill(FillContent(.gradient(g))) } }
        }
        await click("Chrome")
        check("on a selected one it changes the colours and keeps the layout", fill(d)?.angle == 33 && fill(d)?.style == .radial && fill(d)?.stops.count == 5
              && d.undoLabel == "Modify Gradient Fill Layer" && d.document.allLayers.count == start.allLayers.count + 1, d.undoLabel ?? "-")
        await PSHarness.press("cmd+z")
        check("⌘Z takes that back in one step", fill(d)?.stops == copper.stops && fill(d)?.angle == 33)

        // saved ones
        gradients.addGroup("Skies")
        gradients.add(name: "Dusk")
        let l = GradientPresetLibrary(file: GradientPresetLibrary.defaultFile)
        check("New Gradient saves the layer's in the selected group", l.saved.first { $0.name == "Dusk" }.map { $0.group == "Skies" && $0.gradient.stops == copper.stops } == true)
        gradients.add(name: "dusk")
        check("a name that's taken gets a number", l.saved.map(\.name) == ["Dusk", "dusk 1"], "\(l.saved.map(\.name))")
        _ = PresetDrag.start(.gradient(l.saved[1]))
        check("a drag puts it in front of another", gradients.drop(on: .preset("Dusk")) && l.saved.map(\.name) == ["dusk 1", "Dusk"])
        gradients.rename(.preset("dusk 1"), to: "Dawn"); gradients.rename(.group("Skies"), to: "Sky")
        check("rename both", l.saved.map(\.name) == ["Dawn", "Dusk"] && l.groups == ["Sky"] && l.saved.allSatisfy { $0.group == "Sky" })
        gradients.rename(.preset("Dawn"), to: "Copper")
        check("a taken name is refused", l.saved.first?.name == "Dawn" && session.alert != nil)
        session.alert = nil; await pause(500)
        await save("gradients.png")
        for k in PresetLook.allCases { gradients.look = k; await save("gradients-\(k.rawValue).png") }
        gradients.look = .smallThumbnail
        gradients.delete(.preset("Dawn"))
        check("delete one", l.saved.map(\.name) == ["Dusk"])
        gradients.delete(.group("Sky"))
        check("delete the group and what's in it", l.saved.isEmpty && l.groups.isEmpty)
        gradients.delete(.preset("Copper"))
        check("Photon's own stay", GradientPreset.builtIn().contains { $0.name == "Copper" })
    }

    // MARK: The Gradient tool

    private func gradientTool(_ d: DocumentModel) async {
        while d.canUndo { d.undo() }
        let settings = PaintSettings.shared, tool = session.tool
        session.tool = .gradient
        session.foreground = RGB(1, 0, 0); session.background = RGB(0, 0, 1)
        if let l = d.document.layers.first { d.select([l.id]) }
        await pause(500)
        /// Draws one across the canvas; what it painted.
        func draw() -> GradientFill? {
            let h = PaintToolHandler.shared
            for (i, x) in [100, 400, 800, 800].enumerated() {
                let e = CanvasEvent(point: CGPoint(x: x, y: 300), viewPoint: CGPoint(x: x, y: 300), modifiers: [], pressure: 1)
                i == 0 ? h.down(e, doc: d, session: session) : i < 3 ? h.drag(e, doc: d, session: session) : h.up(e, doc: d, session: session)
            }
            if case .paint(let p) = d.activeLayer?.content, case .gradient(let g) = p.items.last { return g.gradient }
            return nil
        }
        let n = d.document.allLayers.count, copper = GradientPreset.builtIn().first { $0.name == "Copper" }!.gradient
        check("the tool starts with foreground to background", settings.gradient == .foregroundToBackground && draw()?.stops.map(\.color) == [session.foreground, session.background])
        d.undo()
        await click("Copper")
        check("with the tool, a click in the panel only picks the gradient", settings.gradient.name == "Copper" && d.document.allLayers.count == n, "\(settings.gradient.name), \(d.document.allLayers.count) layers")
        check("and the tool draws it", draw()?.stops == copper.stops)
        d.undo()
        check("in one step", d.document.allLayers.count == n)
        // the options bar's own
        await click("Gradient presets"); await pause(500)
        let popover = NSApp.windows.first { w in w.isVisible && SuiteSpot.all.allObjects.contains { $0.name == "Tool Chrome" && $0.window === w } }
        check("the options bar's arrow opens the presets", popover != nil)
        if let popover {
            if let folder, let v = popover.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("tool-presets.png"))
            }
            await click("Tool Foreground to Transparent", in: popover); await pause(500)
            check("a click there picks one and closes them", settings.gradient == .foregroundToTransparent && !popover.isVisible, settings.gradient.name)
        }
        settings.gradient = .foregroundToTransparent
        session.foreground = RGB(0, 1, 0)
        let green = draw()
        check("Foreground to Transparent follows the colour", green?.stops.allSatisfy { $0.color == RGB(0, 1, 0) } == true && green?.opacity(at: 1) == 0 && green?.opacity(at: 0) == 1)
        if let id = d.activeLayerID, let i = d.renderer.render(PhotonDocument(canvas: d.document.canvas, layers: [d.document.layer(id)!]), scale: 0.1) as CIImage? {
            var b = [UInt8](repeating: 0, count: 90 * 60 * 4)
            DocumentRenderer.context.render(i, toBitmap: &b, rowBytes: 360, bounds: CGRect(x: 0, y: 0, width: 90, height: 60), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            // it's on the Background itself: green to the white that was there, solid all along
            let row = [5, 45, 85].map { Int(b[(30 * 90 + $0) * 4]) }, solid = [5, 45, 85].allSatisfy { b[(30 * 90 + $0) * 4 + 3] == 255 }
            check("and fades out in the picture", solid && d.document.layer(id)?.isBackground == true && row[0] < 25 && (100...155).contains(row[1]) && row[2] > 240, "\(row) \(solid)")
        }
        await save("gradient-tool.png")
        d.undo()
        settings.gradientTransparency = false
        check("Transparency off leaves it out", draw()?.isOpaque == true)
        d.undo()
        settings.gradientTransparency = true; settings.gradient = .foregroundToBackground
        session.tool = tool
        await pause(300)
    }

    // MARK: Let go on the canvas

    private func dropping(_ d: DocumentModel) async {
        while d.canUndo { d.undo() }
        d.change(label: "Scene") { doc in
            doc.layers.append(DocLayer(.shape(ShapeContent(path: .ellipse(in: CGRect(x: 0, y: 0, width: 220, height: 160)), fill: FillContent(.solid(RGB(0.1, 0.3, 0.9))),
                                                           transform: LayerTransform(x: 250, y: 430))), name: "Shape"))
            var r = TextRun("Swatch"); r.size = 160; r.color = .black
            doc.layers.append(DocLayer(.text(TextContent(runs: [r], transform: LayerTransform(x: 450, y: 180))), name: "Type"))
        }
        await pause(300)
        let red = RGB(1, 0, 0), gradient = GradientPreset.builtIn()[3].gradient
        func layer(_ n: String) -> DocLayer? { d.document.allLayers.first { $0.name == n } }
        let scene = d.document
        d.dropPreset(.solid(red), at: CGPoint(x: 250, y: 430))
        var shape: ShapeContent? { if case .shape(let s) = layer("Shape")?.content { s } else { nil } }
        check("a swatch on a shape fills it", shape?.fill?.kind == .solid(red) && d.undoLabel == "Change Fill", d.undoLabel ?? "-")
        d.dropPreset(.gradient(gradient), at: CGPoint(x: 250, y: 430))
        check("a gradient too", shape?.fill?.kind.isGradient == true)
        d.undo(); d.undo()
        check("two steps back", d.document == scene)
        if let t = layer("Type") {
            d.select([t.id])
            d.applyGradientPreset(gradient)
            check("a gradient on type is its Gradient Overlay", layer("Type")?.styles.contains { $0.kind == .gradientOverlay } == true && d.undoLabel == "Gradient Overlay", d.undoLabel ?? "-")
            d.undo()
        }
        // away from both: the document's first layer or nothing
        let n = d.document.allLayers.count
        d.dropPreset(.solid(red), at: CGPoint(x: 860, y: 560))
        check("anywhere else it's a new Color Fill layer", d.document.allLayers.count == n + 1 && d.undoLabel == "New Color Fill Layer", d.undoLabel ?? "-")
        let v = CanvasContextMenuProbe.canvas(d)
        check("the canvas takes the panels' drags", v?.registeredDraggedTypes.contains(NSPasteboard.PasteboardType(PresetDrag.type)) == true)
        d.undo()
    }

    // MARK: 32 Bits/Channel

    private func intensity() async {
        session.newDocument(width: 300, height: 200, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, bitDepth: 32, name: "Light")
        await pause(500)
        guard let d = session.active, d.canvas.isFloat else { check("a 32-bit document", false); return }
        colour.chosen = .rgb; colour.isForeground = true
        session.foreground = RGB(1, 0.5, 0)
        check("0 stops at first", colour.stops == 0)
        colour.stops = 2.5
        func most() -> Double { DocumentPixels.lightNumbers(session.foreground, in: .sRGB).r }
        check("Intensity +2.5 is 5.66 times the light", abs(most() - pow(2, 2.5)) < 0.01, "\(most())")
        check("the sliders stay where they were", colour.values().map { Int($0.rounded()) } == [255, 128, 0], "\(colour.values())")
        colour.set([0, 0, 255])
        check("another colour keeps the intensity", abs(colour.stops - 2.5) < 1e-6 && abs(DocumentPixels.lightNumbers(session.foreground, in: .sRGB).b - pow(2, 2.5)) < 0.01)
        colour.stops = -3
        check("below 0 it's darker, and the sliders stay", colour.values() == [0, 0, 255] && abs(DocumentPixels.lightNumbers(session.foreground, in: .sRGB).b - 0.125) < 0.001)
        session.foreground = ColorIntensity.apply(3, to: RGB(1, 0.5, 0), in: .sRGB)
        check("a bright colour from elsewhere shows its stops", abs(colour.stops - 3) < 0.01 && colour.values().map { Int($0.rounded()) } == [255, 128, 0], "\(colour.stops)")
        d.change(label: "Fill") { $0.layers.append(DocLayer(.fill(FillContent(.solid(self.session.foreground))), name: "Bright")) }
        let l = DocInfo.sample(d.document, renderer: d.renderer, at: CGPoint(x: 100, y: 100))?.light
        check("a fill with it is 8 times white", l.map { abs($0.r - 8) < 0.05 } == true, "\(String(describing: l))")
        await save("intensity-panel.png")
        session.sheet = .colorPicker(foreground: true)
        await pause(700)
        if let w = NSApp.windows.first(where: { $0.sheetParent != nil }), let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            if let folder { try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("intensity-picker.png")) }
            check("the Color Picker has Intensity", place("Intensity", in: w) != nil)
        } else { check("the Color Picker opens", false) }
        session.sheet = nil
        await pause(400)
    }

    // MARK: Other profiles

    private func profiles() async {
        colour.chosen = .rgb; colour.isForeground = true
        session.newDocument(width: 300, height: 200, ppi: 72, background: .white, color: .white, colorSpace: .displayP3, bitDepth: 8, name: "P3")
        await pause(500)
        ws.update(animated: false) { l in if !l.isShowing(PanelID.colorPicker) { l.show(PanelID.colorPicker) } }
        await pause(300)
        colour.set([0, 255, 0])
        check("in a Display P3 document the numbers are its own", session.foreground.r < -0.1 && colour.values() == [0, 255, 0] && near(colour.numbers, RGB(0, 1, 0), 0.002), "\(session.foreground) \(colour.values())")
        session.foreground = RGB(1, 0, 0)
        check("sRGB's red reads 234 51 35 there", zip(colour.values(), [234, 51, 35]).allSatisfy { abs($0 - $1) < 1 }, "\(colour.values())")

        session.newDocument(width: 300, height: 200, ppi: 72, background: .white, color: .white, colorSpace: .workingGray, bitDepth: 8, name: "Grey")
        await pause(500)
        check("a Grayscale document has K, whatever was chosen", colour.kind == .gray && tracks.count == 2, "\(tracks.count)")
        await drag(0, [CGPoint(x: 0.1, y: 0.3), CGPoint(x: 0.3, y: 0.3)])
        let k = DocumentPixels.inkPercent(number: colour.numbers.r)
        check("K 30 is 30% ink, as the Color Picker shows it", abs(k - 30) <= 1 && session.foreground.r == session.foreground.g, "\(k)")
        await save("grey.png")
        if let d = session.active {
            d.applyGradientPreset(GradientPreset.builtIn()[3].gradient)
            check("a gradient there is grey", fill(d)?.stops.allSatisfy { abs($0.color.r - $0.color.g) < 1e-6 && abs($0.color.g - $0.color.b) < 1e-6 } == true)
        }
    }
}

/// Where the suite finds what it clicks: SwiftUI has no way to ask for a view's place from outside.
/// Only a run of the suite has them.
final class SuiteSpot: NSView {
    static let on = ["--ps-swatches-suite", "--ps-brushes-suite", "--ps-panels-suite", "--ps-arrange-suite"].contains { CommandLine.arguments.contains($0) }
    static let all = NSHashTable<SuiteSpot>.weakObjects()
    var name = ""
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    struct Marker: NSViewRepresentable {
        let name: String
        func makeNSView(context: Context) -> SuiteSpot { let v = SuiteSpot(); SuiteSpot.all.add(v); return v }
        func updateNSView(_ v: SuiteSpot, context: Context) { v.name = name }
    }
}

extension View {
    @ViewBuilder func suiteSpot(_ name: String) -> some View {
        if SuiteSpot.on { background(SuiteSpot.Marker(name: name)) } else { self }
    }
}
