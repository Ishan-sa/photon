import AppKit
import PhotonCore
import SwiftUI
import Vision

/// `--ps-panels-suite [folder]`: Window ▸ Navigator and Clone Source, with real clicks in their panels.
/// Prints PASS or FAIL per check, and saves pictures.
@MainActor final class PanelsSuite {
    private let session = DocumentSession.shared
    private let folder: URL?
    private var passed = 0, failed = 0

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-panels-suite") else { return }
        let dir = a.indices.contains(i + 1) && !a[i + 1].hasPrefix("--") ? URL(fileURLWithPath: a[i + 1]) : nil
        await PanelsSuite(folder: dir).run()
    }

    private init(folder: URL?) {
        self.folder = folder
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }
    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private var window: NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) } }

    private func picture(_ name: String) async {
        await pause(400)
        guard let folder, let v = window?.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    /// The words in the panels on the right, read off their picture.
    private func words() async -> String {
        guard let v = window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return "" }
        v.cacheDisplay(in: v.bounds, to: rep)
        // the panels: beside a big empty canvas the reader finds nothing
        guard let whole = rep.cgImage, let cg = whole.cropping(to: CGRect(x: whole.width * 3 / 4, y: 0, width: whole.width / 4, height: whole.height * 2 / 3)) else { return "" }
        let found: [VNRecognizedTextObservation]
        do { found = try await VisionTurn.readText(cg) } catch { print("words:", error); return "" }
        return found.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " | ")
    }

    /// Where a marked part of a panel is, window points (bottom left).
    private func spot(_ name: String) -> CGRect? {
        SuiteSpot.all.allObjects.first { $0.name == name && $0.window === window }.map { $0.convert($0.bounds, to: nil) }
    }
    private func mouse(_ from: CGPoint, to: CGPoint? = nil, _ mods: NSEvent.ModifierFlags = []) async {
        guard let w = window else { return }
        var steps: [(NSEvent.EventType, CGPoint)] = [(.leftMouseDown, from)]
        if let to { for i in 1...6 { let t = CGFloat(i) / 6; steps.append((.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))) } }
        steps.append((.leftMouseUp, to ?? from))
        for (t, p) in steps {
            if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
            await pause(40)
        }
        await pause(250)
    }
    private func click(_ name: String) async {
        guard let r = spot(name) else { check("“\(name)” is there", false); return }
        await mouse(CGPoint(x: r.midX, y: r.midY))
    }

    private func menu(_ title: String) async {
        for _ in 0..<2 {
            guard let m = NSApp.mainMenu?.items.first(where: { $0.title == "Window" })?.submenu else { continue }
            m.delegate?.menuNeedsUpdate?(m); m.update()
            if let i = m.items.firstIndex(where: { $0.title == title }) { m.performActionForItem(at: i); await pause(400); return }
            await pause(150)
        }
        check("Window ▸ \(title) is in the menu", false)
    }

    private func box(_ r: CGRect, _ c: RGB, _ name: String) -> DocLayer {
        DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(origin: .zero, size: r.size)), fill: FillContent(.solid(c)), transform: LayerTransform(x: r.midX, y: r.midY))), name: name)
    }
    private func colour(_ d: DocumentModel, _ x: CGFloat, _ y: CGFloat) -> String {
        guard let s = DocInfo.sample(d.document, renderer: d.renderer, at: CGPoint(x: x, y: y)) else { return "-" }
        return s.r > 0.7 && s.g < 0.4 ? "red" : s.b > 0.7 && s.r < 0.4 ? "blue" : s.r > 0.9 && s.g > 0.9 ? "white" : "\(s.eightBit)"
    }

    private func run() async {
        guard let d = session.active else { print("FAIL no document"); return }
        let ws = WorkspaceController.shared
        ws.update(animated: false) { l in for id in PanelID.photoshop { l.close(id) } }
        await pause(500)
        d.change(label: "Add") { $0.layers += [self.box(CGRect(x: 100, y: 100, width: 60, height: 60), RGB(1, 0.1, 0.1), "Red"), self.box(CGRect(x: 160, y: 100, width: 60, height: 60), RGB(0.1, 0.2, 1), "Blue")] }
        d.selectedLayerIDs = [d.document.layers.last!.id]            // strokes copy what is up to the active layer
        await navigator(d)
        await clone(d)
        await other(d)
        await toolPresets(d)
        print("ps-panels-suite: \(passed) passed, \(failed) failed")
    }

    private func navigator(_ d: DocumentModel) async {
        await menu("Navigator")
        check("Window ▸ Navigator opens it", WorkspaceController.shared.layout.isShowing(PanelID.navigator))
        await pause(700)
        d.fitOnScreen(); await pause(200)
        await click("Zoom in")
        check("the plus zooms to the next step", d.zoom != nil && DocumentModel.zoomSteps.contains { abs($0 - d.effectiveZoom) < 1e-6 }, "\(d.effectiveZoom)")
        d.setZoom(4); await pause(200)
        guard let r = spot("Navigator picture") else { check("its picture is there", false); return }
        let k = min(r.width / d.canvasSize.width, r.height / d.canvasSize.height)
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.midX + (x - d.canvasSize.width / 2) * k, y: r.midY - (y - d.canvasSize.height / 2) * k) }
        await mouse(at(200, 150))
        let c = d.navigatorCentre
        check("a click brings that place to the middle", abs(c.x - 200) < 8 && abs(c.y - 150) < 8, "\(c)")
        await mouse(at(210, 155), to: at(510, 355))
        let e = d.navigatorCentre
        check("dragging the box moves the view with it", abs(e.x - c.x - 300) < 10 && abs(e.y - c.y - 200) < 10, "\(e)")
        await picture("navigator.png")
        let read = await words()
        check("it shows the zoom", read.contains("400%"), read)
        d.setViewRotation(.pi / 6); await pause(200)
        await mouse(at(250, 420))
        let t = d.navigatorCentre
        check("also with the view turned", abs(t.x - 250) < 8 && abs(t.y - 420) < 8, "\(t)")
        await picture("navigator-turned.png")
        d.resetViewRotation(); d.fitOnScreen()
        await menu("Navigator")
        check("and closes it", !WorkspaceController.shared.layout.isShowing(PanelID.navigator))
    }

    private func event(_ x: CGFloat, _ y: CGFloat, _ m: NSEvent.ModifierFlags = []) -> CanvasEvent { CanvasEvent(point: CGPoint(x: x, y: y), viewPoint: .zero, modifiers: m) }
    private func dab(_ d: DocumentModel, _ x: CGFloat, _ y: CGFloat) async {
        let h = RetouchToolHandler.shared
        h.down(event(x, y), doc: d, session: session); h.drag(event(x + 4, y), doc: d, session: session); h.up(event(x + 4, y), doc: d, session: session)
        await pause(150)
    }
    private func key(_ code: UInt16, _ c: String) {
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [.option, .shift], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil,
                                        characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) { _ = PSKeys.handle(e, down: t == .keyDown) }
        }
    }

    private func clone(_ d: DocumentModel) async {
        let st = CloneSources.shared, h = RetouchToolHandler.shared
        session.tool = .cloneStamp; session.brushSize = 100; session.brushHardness = 100; session.brushOpacity = 100
        await menu("Clone Source")
        check("Window ▸ Clone Source opens it", WorkspaceController.shared.layout.isShowing(PanelID.cloneSource))
        check("nothing is set yet", st.slot.point == nil)
        h.down(event(160, 130, .option), doc: d, session: session)
        check("⌥-click sets the first source", st.slot.point == CGPoint(x: 160, y: 130) && st.slot.name.hasPrefix(d.title), st.slot.name)
        st.linked = true; st.scale(w: 150)
        check("W takes H along", st.slot.turn == CloneTurn(scaleX: 1.5, scaleY: 1.5))
        st.slot.turn.scaleX.negate()
        h.hover(event(500, 400), doc: d, session: session)
        await pause(700)
        await picture("overlay.png")
        await dab(d, 500, 400)
        check("a stroke copies it bigger and mirrored", colour(d, 470, 400) == "blue" && colour(d, 530, 400) == "red" && colour(d, 500, 440) != "white", "\(colour(d, 470, 400)) \(colour(d, 530, 400))")
        check("the offset is kept", st.slot.offset == CGPoint(x: 340, y: 270), "\(String(describing: st.slot.offset))")
        check("one step", d.undoLabel == "Clone Stamp Tool" || d.undoLabel == PSTool.cloneStamp.label, d.undoLabel ?? "-")
        await pause(200)
        let read = await words()
        check("the panel shows it", read.contains("340") && read.contains("270") && read.contains("150") && read.contains("Show Overlay"), read)
        await picture("clone-source.png")
        d.undo()

        await click("Reset transform")
        check("the reset button straightens it", st.slot.turn.isPlain)
        key(30, "]"); key(47, ">"); key(124, "\u{F703}"); key(125, "\u{F701}")
        check("⌥⇧ with ], > and arrows", abs(st.slot.turn.scaleX - 1.01) < 1e-9 && st.slot.turn.angle == 1 && st.slot.point == CGPoint(x: 161, y: 131), "\(st.slot)")
        st.slot.turn = CloneTurn(); st.slot.point = CGPoint(x: 160, y: 130)

        await click("Clone source 2")
        check("the second source is its own", st.current == 1 && st.slot.point == nil)
        h.down(event(120, 130, .option), doc: d, session: session)
        st.setOffset(x: 500, y: 0)
        await dab(d, 620, 130)
        check("a typed offset is where it goes", colour(d, 620, 130) == "red" && colour(d, 665, 130) == "blue", "\(colour(d, 620, 130)) \(colour(d, 665, 130))")
        d.undo()
        await click("Clone source 1")
        check("back to the first", st.current == 0 && st.slot.point == CGPoint(x: 160, y: 130))

        st.clipped = false; st.opacity = 0.5; st.blend = .difference
        h.hover(event(500, 300), doc: d, session: session); await pause(700)
        await picture("overlay-whole.png")
        st.clipped = true; st.opacity = 1; st.blend = .normal
        h.hover(nil, doc: d, session: session)
    }

    private func toolPresets(_ d: DocumentModel) async {
        let m = ToolPresets.shared, p = PaintSettings.shared
        // every option has a place, holds what it's given and goes back
        var lost: [String] = [], kept: [String] = [], back: [String] = []
        for t in PSTool.allCases {
            let all = ToolSettings.of(t.rawValue)
            for s in all where ToolOptions.binding(s.key, for: t) == nil { lost.append("\(t).\(s.key)") }
            var want: [String: PresetValue] = [:]
            for s in all {
                switch s.kind {
                case .number(let r): want[s.key] = .number(min(max(((r.lowerBound + min(r.upperBound, 200)) / 2).rounded(), r.lowerBound), r.upperBound))
                case .flag: want[s.key] = .flag(s.standard?.flag != true)
                case .choice(let l): want[s.key] = .text(l.last!)
                case .object: break
                }
            }
            ToolOptions.write(want, to: t)
            let got = ToolOptions.read(t)
            for (k, v) in want where got[k] != v { kept.append("\(t).\(k) \(v) → \(String(describing: got[k]))") }
            ToolOptions.reset(t)
            let r = ToolOptions.read(t)
            for s in all { if let v = s.standard, case .object = s.kind {} else if let v = s.standard, r[s.key] != v { back.append("\(t).\(s.key) \(String(describing: r[s.key]))") } }
        }
        check("every tool option has its place in the app", lost.isEmpty, lost.joined(separator: ", "))
        check("each holds what a preset gives it", kept.isEmpty, kept.joined(separator: ", "))
        check("Reset Tool puts each back", back.isEmpty, back.joined(separator: ", "))
        ToolOptions.resetAll()

        await menu("Tool Presets")
        check("Window ▸ Tool Presets opens it", WorkspaceController.shared.layout.isShowing(PanelID.toolPresets))
        m.currentOnly = true; session.tool = .dodge; await pause(400)
        var read = await words()
        check("it lists the tool's presets", read.contains("Lift Shadows") && !read.contains("Hard Line"), read)
        await click("Tool preset Lift Shadows")
        check("a click sets the options", session.brushSize == 300 && session.brushOpacity == 6 && p.toneRange == .shadows, "\(session.brushSize) \(session.brushOpacity) \(p.toneRange)")
        await picture("tool-presets.png")

        await click("Current Tool Only")
        await pause(300); read = await words()
        check("unticked, it lists every tool's", read.contains("Hard Line") && !m.currentOnly, read)
        await click("Tool preset Hard Line")
        check("one of another tool takes that tool", session.tool == .brush && session.brushSize == 8 && session.brushHardness == 100 && p.smoothing == 40, "\(session.tool) \(session.brushSize)")

        session.brushSize = 77; session.foreground = RGB(1, 0, 0); p.brushMode = .blend(.multiply)
        let made = m.add("Suite Red", color: true)
        check("New Tool Preset keeps the options and the colour", made?.settings["size"] == .number(77) && made?.settings["mode"] == .text("multiply") && made?.foreground == RGB(1, 0, 0), "\(String(describing: made?.settings))")
        session.brushSize = 10; session.foreground = .black; p.brushMode = .normal; session.tool = .move
        await pause(300)
        await click("Tool preset Suite Red")
        check("picked, they're back", session.tool == .brush && session.brushSize == 77 && session.foreground == RGB(1, 0, 0) && p.brushMode == .blend(.multiply), "\(session.tool) \(session.brushSize)")
        if let q = made { m.rename(q, to: "Suite Crimson") }
        await pause(300)
        await picture("tool-presets-all.png")
        check("renamed", m.saved.map(\.name) == ["Suite Crimson"])
        await click("Delete tool preset")
        check("the bin deletes it", m.saved.isEmpty && ToolPresetLibrary.shared.saved.isEmpty)
        m.picked = ToolPreset.builtIn[0].id
        await click("Delete tool preset")
        check("but not Photon's own", ToolPreset.builtIn.count == m.shown(for: .move).count)

        let was = NSApp.windows.filter(\.isVisible).count
        await click("Tool preset picker"); await pause(500)
        check("the options bar's tool opens them too", NSApp.windows.filter(\.isVisible).count == was + 1, "\(NSApp.windows.filter(\.isVisible).count) windows, \(was) before")
        if let w = NSApp.windows.first(where: { $0.isVisible && $0 !== window && $0.className.contains("Popover") }), let v = w.contentView, let folder, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("tool-picker.png"))
        }
        await click("Tool preset picker")
        ToolOptions.resetAll(); m.currentOnly = true; session.tool = .move; session.foreground = .black
        await menu("Tool Presets")
        check("and closes it", !WorkspaceController.shared.layout.isShowing(PanelID.toolPresets))
    }

    private func other(_ d: DocumentModel) async {
        let st = CloneSources.shared, h = RetouchToolHandler.shared
        let made = d.package
        guard let folder else { return }
        let before = session.documents.count
        // a second document whose picture is all blue
        let p = DocumentPackage(directory: folder.appendingPathComponent("blue.photon"))
        var doc = PhotonDocument(canvas: DocCanvas(width: 300, height: 200), layers: [])
        doc.layers = [box(CGRect(x: 0, y: 0, width: 300, height: 200), RGB(0.1, 0.2, 1), "All")]
        do { try p.write(doc) } catch { check("a second document", false, "\(error)"); return }
        session.open(p.directory)
        for _ in 0..<60 where session.documents.count == before { await pause(50) }
        guard session.documents.count == before + 1, let o = session.active, o !== d else { check("a second document opens", false); return }
        await pause(400)
        st.current = 2
        h.down(event(150, 100, .option), doc: o, session: session)
        session.activate(d); await pause(300)
        h.hover(event(500, 400), doc: d, session: session)
        for _ in 0..<100 where st.reading { await pause(50) }
        await picture("overlay-other.png")
        await dab(d, 500, 400)
        check("cloned from the other document", colour(d, 500, 400) == "blue" && colour(d, 700, 400) == "white", "\(colour(d, 500, 400)) \(colour(d, 700, 400))")
        check("its picture is in this document's package", d.document.referencedFiles.contains { FileManager.default.fileExists(atPath: made.assetURL($0).path) })
        session.remove(o); await pause(200)
        check("a closed document's source goes with it", st.slot.point == nil && colour(d, 500, 400) == "blue")
        d.undo()
        st.current = 0
    }
}
