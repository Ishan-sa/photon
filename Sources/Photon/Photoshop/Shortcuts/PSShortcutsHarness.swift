import AppKit
import PhotonCore

extension PSHarness {
    /// Shortcut flags:
    ///   --ps-shortcut-suite            posts real key events (NSApp.postEvent → the app's key handling)
    ///                                  for a large sample of docs/shortcuts.md's Photoshop rows on a
    ///                                  test document with a placed photo, and checks the state after
    ///                                  each; prints PASS/FAIL lines and a summary
    ///   --ps-press "spec;spec"         post keys (e.g. "cmd+l;shift+opt+m") and print the state
    ///   --ps-menu-keys                 every menu key equivalent: duplicates, and dispatched table
    ///                                  entries the menus don't show
    ///   --ps-view rulers,grid,guides   switch View extras on (for snapshots); --ps-guide v:400 / h:300
    ///   --ps-open-window shortcuts|preferences|brush [search]   open one of the shortcut windows
    static func shortcuts(_ a: [String], session: DocumentSession) async {
        PSClipboard.pasteboard = NSPasteboard(name: NSPasteboard.Name("photon.harness.\(ProcessInfo.processInfo.processIdentifier)"))
        if let v = value(a, "--ps-view") {
            let o = PSViewOptions.shared
            for f in v.split(separator: ",") {
                switch f {
                case "rulers": o.rulers = true
                case "grid": o.grid = true
                case "guides": o.guides = true
                case "nosnap": o.snap = false
                case "proof": o.proofColors = true
                case "gamut": o.gamutWarning = true
                case "noextras": o.extras = false
                default: break
                }
            }
        }
        if let d = session.active {
            for g in values(a, "--ps-guide") {
                let p = g.split(separator: ":")
                if p.count == 2, let pos = Double(p[1]) { PSNewGuideDialog.add(d, vertical: p[0] == "v", position: pos) }
            }
        }
        if let w = value(a, "--ps-open-window") {
            let parts = w.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count > 1 { PSShortcutsWindow.harnessSearch = parts[1] }
            switch parts[0] {
            case "shortcuts": PSShortcutsWindow.show()
            case "preferences": PSPreferencesWindow.show()
            case "brush": WorkspaceController.shared.toggle(PanelID.brushSettings)
            default: break
            }
            try? await Task.sleep(for: .milliseconds(600))
            if let out = value(a, "--ps-window-snapshot") { snapshotPanel(to: URL(fileURLWithPath: out)) }
        }
        // --ps-drag x1,y1,x2,y2: a mouse drag in window points (top-left), e.g. out of a ruler
        for spec in values(a, "--ps-drag") {
            let n = spec.split(separator: ",").compactMap { Double($0) }
            guard n.count == 4, let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { continue }
            try? await Task.sleep(for: .milliseconds(400))
            let h = w.contentView?.bounds.height ?? 0
            func ev(_ t: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: h - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            w.makeKey()
            w.sendEvent(ev(.leftMouseDown, n[0], n[1]))
            for t in stride(from: 0.1, through: 1.0, by: 0.1) {
                try? await Task.sleep(for: .milliseconds(16))
                w.sendEvent(ev(.leftMouseDragged, n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t))
            }
            w.sendEvent(ev(.leftMouseUp, n[2], n[3]))
            try? await Task.sleep(for: .milliseconds(300))
            if let d = session.active { print("ps-drag:", spec, "guides:", d.document.guides.map { "\($0.vertical ? "v" : "h"):\(Int($0.position))" }) }
        }
        if let spec = value(a, "--ps-press") {
            for k in spec.split(separator: ";").map(String.init) {
                await press(k)
                print("ps-press:", k, "→", state(session))
            }
        }
        if a.contains("--ps-menu-keys") { menuKeys() }
        if a.contains("--ps-shortcut-suite") { await ShortcutSuite(session: session, folder: value(a, "--open")).run() }
    }

    // MARK: Posting keys

    /// Posts a key press through the app's event queue (so local monitors and the menus see it, as
    /// with a real keyboard). `spec`: "cmd+shift+n", "f5", "shift+tab", "opt+[", "space"…
    /// `phase`: both (down then up), or only "down" / "up".
    static func press(_ spec: String, phase: String = "both", at: TimeInterval? = nil) async {
        guard let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.contentView?.className.contains("Hosting") == true })
            ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { return }
        let combo = PSKeyCombo(spec)
        var mods: NSEvent.ModifierFlags = []
        if combo.command { mods.insert(.command) }
        if combo.shift { mods.insert(.shift) }
        if combo.option { mods.insert(.option) }
        if combo.control { mods.insert(.control) }
        var code: UInt16 = 0
        var chars = ""
        switch combo.key {
        case .char(let c):
            code = PSShortcutActions.baseCharacters.first { $0.value == c && $0.key < 65 }?.key ?? 0
            chars = c
            if combo.shift {
                let shifted: [String: String] = ["[": "{", "]": "}", "=": "+", "-": "_", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?",
                                                 "\\": "|", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*",
                                                 "9": "(", "0": ")"]
                chars = shifted[c] ?? c.uppercased()
            }
        case .function(let n):
            code = PSShortcutActions.functionKeys.first { $0.value == n }?.key ?? 0
            chars = String(Character(UnicodeScalar(NSF1FunctionKey + n - 1)!))
        case .tab: code = 48; chars = "\t"
        case .space: code = 49; chars = " "
        case .delete: code = 51; chars = "\u{7f}"
        case .escape: code = 53; chars = "\u{1b}"
        case .enter: code = 36; chars = "\r"
        case .left: code = 123; chars = "\u{F702}"
        case .right: code = 124; chars = "\u{F703}"
        case .down: code = 125; chars = "\u{F701}"
        case .up: code = 126; chars = "\u{F700}"
        }
        let types: [NSEvent.EventType] = phase == "down" ? [.keyDown] : phase == "up" ? [.keyUp] : [.keyDown, .keyUp]
        // a tap is 80 ms by the events' own times, however busy the Mac is
        let t0 = at ?? ProcessInfo.processInfo.systemUptime
        for (i, type) in types.enumerated() {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: t0 + Double(i) * 0.08,
                                        windowNumber: w.windowNumber, context: nil, characters: chars,
                                        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        try? await Task.sleep(for: .milliseconds(120))
    }

    /// One line of what the shortcuts change.
    static func state(_ s: DocumentSession) -> String {
        let o = PSViewOptions.shared, ws = WorkspaceController.shared
        var parts: [String] = []
        if let d = s.active {
            let l = d.activeLayer
            parts.append("layers=\(d.document.allLayers.count)")
            parts.append("active=\(l?.name ?? "-")")
            parts.append("selected=\(d.selectedLayers.map(\.name))")
            if let l {
                parts.append("blend=\(l.isGroup && { if case .group(let g) = l.content { return g.passThrough }; return false }() ? "passThrough" : l.blend.rawValue)")
                parts.append("opacity=\(Int((l.opacity * 100).rounded())) fill=\(Int((l.fill * 100).rounded()))")
                parts.append("locks=\(l.locks.all ? "all" : l.locks.transparency ? "transparency" : "-") visible=\(l.visible) clipped=\(l.clipped)")
            }
            parts.append("selection=\(d.selection != nil) guides=\(d.document.guides.count) undo=\(d.undoLabel ?? "-") zoom=\(d.zoomLabel)")
        }
        parts.append("tool=\(s.tool.rawValue) fg=\(s.foreground.r),\(s.foreground.g),\(s.foreground.b) brush=\(Int(s.brushSize))/\(Int(s.brushHardness))")
        parts.append("chrome=\(ws.chrome) screen=\(PSScreenMode.current) rulers=\(o.rulers) extras=\(o.extras) guidesOn=\(o.guides) grid=\(o.grid) snap=\(o.snap) lockGuides=\(o.lockGuides) proof=\(o.proofColors) gamut=\(o.gamutWarning)")
        return parts.joined(separator: " ")
    }

    /// The menu bar's key equivalents: duplicates within it, and dispatched entries without an item.
    static func menuKeys() {
        let seen = menuEquivalents()
        let dups = seen.filter { $0.value.count > 1 }
        for (k, v) in dups.sorted(by: { $0.key < $1.key }) { print("menu-keys: DUPLICATE \(k):", v.joined(separator: " | ")) }
        print("menu-keys:", seen.count, "key equivalents,", dups.count, "duplicates")
    }

    /// Every key the menu bar shows ("⇧⌘n") → the items showing it ("File ▸ New…").
    static func menuEquivalents() -> [String: [String]] {
        var seen: [String: [String]] = [:]
        func walk(_ m: NSMenu, _ path: String) {
            m.delegate?.menuNeedsUpdate?(m); m.update()
            for i in m.items where !i.isSeparatorItem && !i.isHidden {
                if let sub = i.submenu { walk(sub, path + " ▸ " + i.title); continue }
                guard !i.keyEquivalent.isEmpty else { continue }
                let f = i.keyEquivalentModifierMask
                var k = i.keyEquivalent
                var shift = f.contains(.shift)
                if k != k.lowercased() { shift = true; k = k.lowercased() }       // "N" means ⇧N
                let key = (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "") + (shift ? "⇧" : "") + (f.contains(.command) ? "⌘" : "") + k
                seen[key, default: []].append(path + " ▸ " + i.title)
            }
        }
        for item in NSApp.mainMenu?.items ?? [] { if let m = item.submenu { walk(m, item.title) } }
        return seen
    }

    /// The front utility panel (Keyboard Shortcuts, Preferences, Brush Settings) as a PNG.
    static func snapshotPanel(to url: URL) {
        guard let w = NSApp.windows.last(where: { $0.isVisible && $0 is NSPanel }), let v = w.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// `--ps-shortcut-suite`: real key events for a large sample of rows, each checked.
@MainActor final class ShortcutSuite {
    let session: DocumentSession
    let folder: String?
    var passed = 0, failed: [String] = []

    init(session: DocumentSession, folder: String?) { self.session = session; self.folder = folder }

    var doc: DocumentModel { session.active! }
    var active: DocLayer? { doc.activeLayer }

    func check(_ keys: String, _ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS \(keys) — \(what)") } else { failed.append("\(keys) — \(what)"); print("FAIL \(keys) — \(what) \(detail()) | \(PSHarness.state(session))") }
    }

    /// Several keys are typed 0.2 s apart by their own times, however busy the Mac is.
    func press(_ keys: String) async {
        let t0 = ProcessInfo.processInfo.systemUptime
        for (i, k) in keys.split(separator: " ").enumerated() { await PSHarness.press(String(k), at: t0 + Double(i) * 0.2) }
    }

    func run() async {
        print("suite: start")
        // a test document with a placed photo (on a paint layer's worth of room above the fills)
        let d = PSHarness.testDocument(width: 1600, height: 1000, index: 0)
        session.add(d)
        if let folder, let photo = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
            .first(where: { ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }) {
            session.place([photo], into: d, at: nil)
            d.commitTransform()
        }
        session.tool = .move
        try? await Task.sleep(for: .milliseconds(600))
        guard let photo = d.document.allLayers.first(where: { if case .image = $0.content { return true }; return false }) else {
            print("suite: no photo placed"); return
        }
        d.select([photo.id])

        await tools()
        await screen()
        await layers(photo.id)
        await adjustments(photo.id)
        await dodgeBurn(photo.id)
        await clipboard(photo.id)
        await view()
        await panels()
        await editAndSelect(photo.id)
        await contextMenus(photo.id)
        await isolation()
        await filters(photo.id)

        print("suite: \(passed) passed, \(failed.count) failed")
        for f in failed { print("suite FAILED:", f) }
    }

    // MARK: Tools

    func tools() async {
        let pairs: [(String, PSTool)] = [("v", .move), ("m", .rectMarquee), ("shift+m", .ellipseMarquee), ("l", .lasso), ("w", .objectSelection),
                                         ("c", .crop), ("i", .eyedropper), ("j", .spotHealing), ("shift+j", .healing), ("b", .brush),
                                         ("shift+b", .pencil), ("s", .cloneStamp), ("e", .eraser), ("g", .gradient), ("shift+g", .paintBucket),
                                         ("p", .pen), ("t", .type), ("a", .pathSelection), ("u", .rectangle), ("h", .hand), ("r", .rotateView), ("z", .zoom)]
        for (k, t) in pairs {
            await press(k)
            check(k, "tool \(t.rawValue)", session.tool == t)
        }
        session.tool = .brush
        await press("y")
        check("y", "History Brush", session.tool == .historyBrush)
        session.tool = .brush
        session.foreground = RGB(1, 0, 0); session.background = RGB(0, 0, 1)
        await press("x")
        check("x", "swap colours", session.foreground == RGB(0, 0, 1) && session.background == RGB(1, 0, 0))
        await press("d")
        check("d", "default colours", session.foreground == RGB(0, 0, 0) && session.background == RGB(1, 1, 1))
        let size = session.brushSize
        await press("]")
        check("]", "brush size up", session.brushSize > size)
        await press("[")
        let h = session.brushHardness
        await press("shift+]")
        check("⇧]", "hardness up", session.brushHardness > h || h == 100)
        await press("shift+[")
        await press(".")
        check(".", "next brush preset", PSBrushPresets.index != nil)
        let first = PSBrushPresets.index
        await press(".")
        await press(",")
        check(", .", "previous brush preset", PSBrushPresets.index == first)
        await press("5")
        check("5 (brush)", "tool opacity 50%", session.brushOpacity == 50)
        try? await Task.sleep(for: .seconds(1))
        await press("0")
        try? await Task.sleep(for: .seconds(1))
        session.tool = .move
        await press("q")
        check("q", "Quick Mask on", doc.quickMask)
        await press("q")
        await PSHarness.press("cmd+space", phase: "down")
        check("⌘Space (held)", "temporary zoom in", PSViewOptions.shared.tempZoom == .zoomIn)
        await PSHarness.press("cmd+space", phase: "up")
        check("⌘Space (up)", "temporary zoom off", PSViewOptions.shared.tempZoom == nil)
        await PSHarness.press("opt+cmd+space", phase: "down")
        check("⌥⌘Space (held)", "temporary zoom out", PSViewOptions.shared.tempZoom == .zoomOut)
        await PSHarness.press("opt+cmd+space", phase: "up")
        await PSHarness.press("space", phase: "down")
        check("Space (held)", "temporary hand", session.spaceHand)
        await PSHarness.press("space", phase: "up")
        check("Space (up)", "hand off", !session.spaceHand)
        await PSHarness.press("opt+space", phase: "down")
        check("⌥Space (held)", "temporary zoom out", PSViewOptions.shared.tempZoom == .zoomOut)
        await PSHarness.press("opt+space", phase: "up")
        check("⌥Space (up)", "temporary zoom off", PSViewOptions.shared.tempZoom == nil)
        await springLoaded(doc)
    }

    /// Photoshop's spring-loaded tools: hold a tool key, let go, the tool before it is back; a
    /// tap still switches for good. ⌘ with a painting tool is the Move tool.
    func springLoaded(_ doc: DocumentModel) async {
        session.tool = .brush
        await PSHarness.press("z", phase: "down")
        check("Z (held)", "Zoom tool while held", session.tool == .zoom)
        try? await Task.sleep(for: .milliseconds(450))
        await PSHarness.press("z", phase: "up")
        check("Z (released after a hold)", "back to the Brush", session.tool == .brush)
        await PSHarness.press("r", phase: "down")
        check("R (held)", "Rotate View while held", session.tool == .rotateView)
        session.springNoteUse()                              // the view turned with the key down
        await PSHarness.press("r", phase: "up")
        check("R (used, released at once)", "back to the Brush", session.tool == .brush)
        await PSHarness.press("l", phase: "down")
        session.springNoteUse()
        _ = session.springKeyUp(keyCode: 37, at: ProcessInfo.processInfo.systemUptime, dragging: true)  // let go mid-drag: waits for the drag
        check("L (released mid-drag)", "Lasso until the drag ends", session.tool == .lasso)
        session.springDragEnded()
        check("L (drag ended)", "back to the Brush", session.tool == .brush)
        await PSHarness.press("z")                            // a tap
        try? await Task.sleep(for: .milliseconds(400))
        check("Z (tap)", "Zoom for good", session.tool == .zoom && !session.spring.isHolding)
        session.tool = .brush
        await PSHarness.press("shift+m")
        check("⇧M", "cycles, no spring", session.tool.group.contains(.rectMarquee) && !session.spring.isHolding)
        session.tool = .brush
        let c = CanvasCursorContext(modifiers: .command)
        let held = DocCanvasNSView.cursor(doc: doc, session: session, context: c)
        check("⌘ (Brush)", "Move tool cursor", held === CanvasCursorContext(modifiers: []).standard(.move))
        let dup = DocCanvasNSView.cursor(doc: doc, session: session, context: CanvasCursorContext(modifiers: [.command, .option]))
        check("⌘⌥ (Brush)", "Move duplicate cursor", dup === CanvasCursorContext(modifiers: .option).standard(.move))
        session.tool = .pen
        let pen = DocCanvasNSView.cursor(doc: doc, session: session, context: c)
        check("⌘ (Pen)", "keeps Direct Selection", pen !== CanvasCursorContext(modifiers: []).standard(.move))
        // Bird's Eye View: H held, press, frame moved, release — same zoom, new spot
        session.tool = .brush
        doc.setZoom(2)
        try? await Task.sleep(for: .milliseconds(300))
        let before = doc.mapping.toCanvas(CGPoint(x: doc.viewSize.width / 2, y: doc.viewSize.height / 2))
        await PSHarness.press("h", phase: "down")
        session.springNoteUse()                              // the press a real mouse-down makes
        let v = DocCanvasNSView.live.allObjects.first { $0.window != nil }
        let size = v?.bounds.size ?? .zero
        let ok = v?.harnessBirdsEye(from: CGPoint(x: size.width / 2, y: size.height / 2),
                                    to: CGPoint(x: size.width * 0.2, y: size.height * 0.25)) ?? false
        let after = doc.mapping.toCanvas(CGPoint(x: doc.viewSize.width / 2, y: doc.viewSize.height / 2))
        check("H + press (Bird's Eye)", "back at 200% somewhere else",
              ok && abs(doc.effectiveZoom - 2) < 0.01 && hypot(after.x - before.x, after.y - before.y) > 20,
              "zoom \(doc.effectiveZoom) centre \(before) → \(after)")
        await PSHarness.press("h", phase: "up")
        check("H (released)", "back to the Brush", session.tool == .brush)
        doc.fitOnScreen()
        // the Hand tool's ⌘ / ⌥: the Zoom tool's cursors
        session.tool = .hand
        let hz = DocCanvasNSView.cursor(doc: doc, session: session, context: CanvasCursorContext(modifiers: .command))
        let ho = DocCanvasNSView.cursor(doc: doc, session: session, context: CanvasCursorContext(modifiers: .option))
        check("⌘ / ⌥ (Hand)", "zoom in / out cursors", hz === PSCursors.cursor(.zoom(.zoomIn)) && ho === PSCursors.cursor(.zoom(.zoomOut)))
        // X with the Crop tool: the box turns portrait ↔ landscape (not the colours)
        session.tool = .crop
        doc.cropState.box = TransformBox(rect: CGRect(x: 0, y: 0, width: 300, height: 200))
        let fg = session.foreground
        await press("x")
        let b = doc.cropState.box
        check("X (Crop)", "crop box turns portrait", b?.width == 200 && b?.height == 300 && session.foreground == fg)
        doc.cancelCrop()
        session.tool = .move
    }

    // MARK: Screen and panels

    func screen() async {
        let ws = WorkspaceController.shared
        await press("f")
        check("F", "Full Screen with Menu Bar", PSScreenMode.current == .fullWithMenuBar && ws.chrome == .normal)
        await press("f")
        check("F F", "Full Screen (everything hidden)", PSScreenMode.current == .full && ws.chrome == .allHidden)
        await press("shift+f")
        check("⇧F", "back a mode", PSScreenMode.current == .fullWithMenuBar)
        await press("f f")
        check("F", "Standard", PSScreenMode.current == .standard && ws.chrome == .normal)
        await press("tab")
        check("Tab", "panels and tool bar hidden", ws.chrome == .allHidden && !ws.showsToolBar)
        await press("tab")
        check("Tab", "shown again", ws.chrome == .normal)
        await press("shift+tab")
        check("⇧Tab", "panels hidden, tool bar kept", ws.chrome == .docksHidden && ws.showsToolBar)
        await press("shift+tab")
    }

    // MARK: Layer

    func layers(_ photo: UUID) async {
        let n = doc.document.allLayers.count
        await press("opt+shift+cmd+n")
        check("⌥⇧⌘N", "new layer, no dialog", doc.document.allLayers.count == n + 1 && { if case .paint = active?.content { return true }; return false }())
        let paintID = doc.activeLayerID
        await press("shift+cmd+n")
        check("⇧⌘N", "New Layer dialog opens", PSDialog.isOpen)
        PSNewLayerDialog.closeCurrent?()
        try? await Task.sleep(for: .milliseconds(300))
        check("⇧⌘N", "dialog closed by Cancel, nothing added", !PSDialog.isOpen && doc.document.allLayers.count == n + 1)
        PSNewLayerDialog.make(.init(name: "Dodge", clipToPrevious: true, color: .red, mode: .overlay, opacity: 60), in: doc)
        check("⇧⌘N OK", "dialog values make the layer",
              active?.name == "Dodge" && active?.blend == .overlay && active?.clipped == true && active?.colorLabel == .red && abs((active?.opacity ?? 0) - 0.6) < 0.001)
        doc.undo()
        doc.select([photo])
        for b in PSShortcutTable.blendLetters {
            await press("shift+opt+\(b.letter)")
            check("⇧⌥\(b.letter.uppercased())", "blend \(b.mode)", active?.blend.rawValue == b.mode)
        }
        await press("shift+opt+n")
        await press("shift+=")
        check("⇧+", "next blend mode (Dissolve)", active?.blend == .dissolve)
        await press("shift+=")
        check("⇧+ ⇧+", "then Darken", active?.blend == .darken)
        await press("shift+-")
        await press("shift+-")
        check("⇧− ⇧−", "back to Normal", active?.blend == .normal)
        await press("shift+opt+q")
        check("⇧⌥Q", "Behind is the brush's only: layer unchanged", active?.blend == .normal)
        // with the Brush the same keys set the brush's Mode, not the layer's
        session.tool = .brush
        await press("shift+opt+m")
        check("⇧⌥M (Brush)", "brush Mode Multiply, layer unchanged", PaintSettings.shared.brushMode == .blend(.multiply) && active?.blend == .normal)
        await press("shift+=")
        check("⇧+ (Brush)", "brush Mode steps to Color Burn", PaintSettings.shared.brushMode == .blend(.colorBurn))
        await press("shift+opt+r")
        check("⇧⌥R (Brush)", "brush Mode Clear", PaintSettings.shared.brushMode == .clear)
        await press("shift+opt+n")
        // the Gradient tool and the Paint Bucket have Modes of their own; a gradient can't Clear
        session.tool = .gradient
        await press("shift+opt+s")
        check("⇧⌥S (Gradient)", "gradient Mode Screen, brush and layer unchanged",
              PaintSettings.shared.gradientMode == .blend(.screen) && PaintSettings.shared.brushMode == .normal && active?.blend == .normal)
        await press("shift+opt+r")
        check("⇧⌥R (Gradient)", "no Clear for a gradient", PaintSettings.shared.gradientMode == .blend(.screen))
        await press("shift+opt+n")
        session.tool = .paintBucket
        await press("shift+opt+m")
        check("⇧⌥M (Paint Bucket)", "bucket Mode Multiply, the others unchanged",
              PaintSettings.shared.bucketMode == .blend(.multiply) && PaintSettings.shared.gradientMode == .normal && PaintSettings.shared.brushMode == .normal && active?.blend == .normal)
        await press("shift+opt+n")
        session.tool = .move
        // opacity / fill keys with Move
        await press("5")
        try? await Task.sleep(for: .seconds(1))
        check("5", "layer opacity 50%", abs((active?.opacity ?? 0) - 0.5) < 0.001)
        await press("4 5")
        try? await Task.sleep(for: .seconds(1))
        check("4 5", "layer opacity 45% (two digits)", abs((active?.opacity ?? 0) - 0.45) < 0.001)
        // the app busy for a second between them: still 62, by when the keys went down
        let steps = doc.historyLabels.count
        let t = ProcessInfo.processInfo.systemUptime
        PaintKeys.digit(6, shift: false, at: t, doc: doc, session: session)
        try? await Task.sleep(for: .seconds(1))
        PaintKeys.digit(2, shift: false, at: t + 0.2, doc: doc, session: session)
        check("6 2, handled late", "layer opacity 62%, and undo takes it back", abs((active?.opacity ?? 0) - 0.62) < 0.001 && doc.historyLabels.count > steps && doc.undoLabel == "Opacity Change")
        while doc.historyLabels.count > steps, doc.canUndo { doc.undo(); if abs((active?.opacity ?? 0) - 0.45) < 0.001 { break } }
        check("… undone", "45% again", abs((active?.opacity ?? 0) - 0.45) < 0.001)
        await press("shift+3")
        try? await Task.sleep(for: .seconds(1))
        check("⇧3", "layer fill 30%", abs((active?.fill ?? 0) - 0.3) < 0.001)
        await press("0 shift+0")
        try? await Task.sleep(for: .seconds(1))
        // stepping
        let rows = PSLayerNavigation.rows(doc.document)
        let i = rows.firstIndex(of: photo)!
        await press("opt+[")
        check("⌥[", "previous (lower) layer", doc.activeLayerID == rows[(i + 1) % rows.count])
        await press("opt+]")
        check("⌥]", "next (upper) layer", doc.activeLayerID == photo)
        await press("shift+opt+[")
        check("⇧⌥[", "adds the layer below", doc.selectedLayerIDs.count == 2 && doc.selectedLayerIDs.contains(photo))
        await press("opt+.")
        check("⌥.", "top layer", doc.activeLayerID == rows.first && doc.selectedLayerIDs.count == 1)
        await press("opt+,")
        check("⌥,", "bottom layer", doc.activeLayerID == rows.last)
        doc.select([photo])
        await press("cmd+/")
        check("⌘/", "lock all", active?.locks.all == true)
        await press("cmd+/")
        check("⌘/ ⌘/", "unlocked", active?.locks.all == false)
        await press("/")
        check("/", "lock transparent pixels", active?.locks.transparency == true)
        await press("/")
        await press("cmd+,")
        check("⌘,", "hide layer", active?.visible == false)
        await press("cmd+,")
        check("⌘, ⌘,", "shown again", active?.visible == true)
        let count = doc.document.allLayers.count
        let pos = doc.historyPosition
        await press("cmd+j")
        check("⌘J", "layer via copy", doc.document.allLayers.count == count + 1)
        await press("cmd+[")
        await press("cmd+]")
        check("⌘[ ⌘]", "arrange keeps the layer", doc.document.allLayers.count == count + 1)
        await press("cmd+g")
        check("⌘G", "group", active?.isGroup == true)
        await press("shift+cmd+g")
        check("⇧⌘G", "ungroup", active?.isGroup == false)
        for _ in pos..<doc.historyPosition { await press("cmd+z") }
        check("⌘Z…", "undo back to before ⌘J", doc.document.allLayers.count == count)
        await press("opt+cmd+a")
        check("⌥⌘A", "all layers", doc.selectedLayerIDs.count > 2)
        doc.select([photo])
        _ = paintID
    }

    // MARK: Image

    func adjustments(_ photo: UUID) async {
        let kinds: [(String, Adjustment.Kind)] = [("cmd+l", .levels), ("cmd+m", .curves), ("cmd+u", .hueSaturation), ("cmd+b", .colorBalance),
                                                  ("opt+shift+cmd+b", .blackWhite), ("cmd+i", .invert), ("shift+cmd+u", .hueSaturation)]
        for (k, kind) in kinds {
            doc.select([photo]); doc.targetsMask = false
            let n = doc.document.allLayers.count
            await press(k)
            let ok: Bool = {
                guard let l = active, case .adjustment(let a) = l.content else { return false }
                return a.kind == kind && l.clipped && doc.document.allLayers.count == n + 1
            }()
            check(k, "\(kind.label) layer clipped to the photo", ok)
            if k == "shift+cmd+u", case .adjustment(.hueSaturation(let h))? = active?.content {
                check(k, "Desaturate = saturation −100", h.master.saturation == -100)
            }
            await press("cmd+z")
        }
        check("⌘L…", "Properties shows", WorkspaceController.shared.layout.isShowing(PanelID.properties))
        for (k, name) in [("shift+cmd+l", "Auto Tone"), ("opt+shift+cmd+l", "Auto Contrast"), ("shift+cmd+b", "Auto Color")] {
            doc.select([photo])
            await press(k)
            let ok: Bool = {
                guard let l = active, case .adjustment(.levels(let lv)) = l.content else { return false }
                return l.name == name && l.clipped && lv != Levels()
            }()
            check(k, "\(name): clipped Levels with values", ok)
            await press("cmd+z")
        }
        doc.select([photo])
        let n = doc.document.allLayers.count
        await press("opt+shift+cmd+n")
        await press("opt+cmd+z")
        check("⌥⌘Z", "toggle last state: undone", doc.document.allLayers.count == n)
        await press("opt+cmd+z")
        check("⌥⌘Z ⌥⌘Z", "toggle last state: redone", doc.document.allLayers.count == n + 1)
        await press("cmd+z")
        doc.select([photo])
        // pixels & colour agent: ⇧⌘F fades the last Image ▸ Adjustments command, and only that kind of step
        await press("cmd+l")
        await press("shift+cmd+f")
        check("⇧⌘F", "Fade opens after Image ▸ Adjustments ▸ Levels", PSDialog.isOpen && FadeCommand.cancelCurrent != nil)
        FadeCommand.cancelCurrent?()
        check("⇧⌘F Cancel", "Fade cancelled: no step", doc.undoLabel == "New Levels Layer", doc.undoLabel ?? "-")
        await press("cmd+z")
        doc.select([photo])
        await press("opt+shift+cmd+n")
        await press("shift+cmd+f")
        check("⇧⌘F", "Fade is greyed after New Layer", !PSDialog.isOpen)
        FadeCommand.cancelCurrent?()
        await press("cmd+z")
        doc.select([photo])
    }

    // MARK: Dodge / Burn / Sponge

    /// One key, down and up `held` seconds apart by the events' times, with the app stalled for
    /// `stall` seconds before it gets to the key-up.
    func key(_ c: String, code: UInt16, held: Double, stall: Double) {
        let t = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType, _ time: Double) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: time, windowNumber: 0, context: nil,
                             characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)
        }
        if let e = event(.keyDown, t) { _ = PSKeys.handle(e, down: true) }
        Thread.sleep(forTimeInterval: stall)
        if let e = event(.keyUp, t + held) { _ = PSKeys.handle(e, down: false) }
    }

    func dodgeBurn(_ photo: UUID) async {
        doc.select([photo])
        session.tool = .move
        key("o", code: 31, held: 0.08, stall: 1)
        check("O", "a tap while the app is busy still switches the tool", session.tool == .dodge)
        session.tool = .move
        key("o", code: 31, held: 1, stall: 0)
        check("O held", "the tool comes back on release", session.tool == .move)
        await press("o")
        check("O", "Dodge Tool", session.tool == .dodge)
        await press("shift+o")
        check("⇧O", "Burn Tool", session.tool == .burn)
        await press("shift+o")
        check("⇧O ⇧O", "Sponge Tool", session.tool == .sponge)
        await press("shift+o")
        check("⇧O ×3", "back to Dodge", session.tool == .dodge)
        let h = DodgeBurnToolHandler.shared
        func stroke(_ y: CGFloat, _ mods: NSEvent.ModifierFlags = []) {
            let pts = (0...10).map { CGPoint(x: 300 + CGFloat($0) * 60, y: y) }
            h.down(CanvasEvent(point: pts[0], viewPoint: .zero, modifiers: mods), doc: doc, session: session)
            for p in pts.dropFirst() { h.drag(CanvasEvent(point: p, viewPoint: .zero, modifiers: mods), doc: doc, session: session) }
            h.up(CanvasEvent(point: pts.last!, viewPoint: .zero, modifiers: mods), doc: doc, session: session)
        }
        let before = PSAutoLevels.histograms(of: doc.document, renderer: doc.renderer)
        let fg = session.foreground
        stroke(400)
        let db = active
        let strokes: [PaintItem] = { if case .paint(let p) = db?.content { return p.items }; return [] }()
        check("O + drag", "Dodge paints white on a 50% grey Overlay layer",
              db?.name == DodgeBurnToolHandler.dodgeBurnName && db?.blend == .overlay && strokes.count == 2 && session.foreground == fg)
        let after = PSAutoLevels.histograms(of: doc.document, renderer: doc.renderer)
        func mean(_ h: PSAutoLevels.Histograms?) -> Double {
            guard let h else { return 0 }
            let n = h.red.reduce(0, +)
            return Double(h.red.enumerated().map { $0.offset * $0.element }.reduce(0, +)) / Double(max(n, 1))
        }
        check("O + drag", "the composite got lighter", mean(after) > mean(before), "\(mean(before)) → \(mean(after))")
        session.tool = .burn
        stroke(600)
        check("⇧O + drag", "Burn reuses the layer", doc.activeLayerID == db?.id
              && { if case .paint(let p) = active?.content { return p.items.count == 3 }; return false }())
        session.tool = .sponge
        stroke(500)
        let sp = active
        check("Sponge + drag", "paints a hidden Hue/Saturation layer's mask",
              sp?.name == DodgeBurnToolHandler.spongeName && (sp?.mask?.mask.items.count ?? 0) == 1 && doc.targetsMask)
        for _ in 0..<5 { doc.undo() }
        session.tool = .move
        doc.select([photo])
    }

    // MARK: Edit: clipboard and fills

    func clipboard(_ photo: UUID) async {
        let pb = PSClipboard.pasteboard
        doc.select([photo])
        doc.setSelection(DocumentSelection.rect(CGRect(x: 200, y: 100, width: 400, height: 300), canvas: doc.document.size))
        await press("cmd+c")
        let img = DocumentSession.pasteboardImage(pb)
        check("⌘C", "selection bounds copied (400×300)", img?.width == 400 && img?.height == 300, "got \(img?.width ?? 0)x\(img?.height ?? 0)")
        let n = doc.document.allLayers.count
        await press("shift+cmd+v")
        let t = active?.content.transform
        check("⇧⌘V", "pasted in place", doc.document.allLayers.count == n + 1 && abs((t?.x ?? 0) - 400) < 1 && abs((t?.y ?? 0) - 250) < 1,
              "at \(t?.x ?? -1),\(t?.y ?? -1)")
        await press("cmd+z")
        doc.select([photo])
        await press("opt+shift+cmd+v")
        check("⌥⇧⌘V", "paste into: new layer with a mask, no selection", active?.mask != nil && doc.selection == nil && doc.document.allLayers.count == n + 1)
        await press("cmd+z")
        check("⌘Z", "undo brings the selection back", doc.selection != nil)
        doc.select([photo])
        await press("cmd+v")
        check("⌘V", "paste", doc.document.allLayers.count == n + 1)
        await press("cmd+z")
        doc.select([photo])
        await press("shift+cmd+c")
        check("⇧⌘C", "copy merged", DocumentSession.pasteboardImage(pb)?.width == 400)
        doc.select([photo])
        await press("cmd+x")
        check("⌘X", "cut: copied and hidden through a mask", active?.mask != nil && DocumentSession.pasteboardImage(pb)?.width == 400)
        await press("cmd+z")
        // fills on a new pixel layer
        await press("opt+shift+cmd+n")
        await press("opt+delete")
        let fills: Int = { if case .paint(let p) = active?.content { return p.items.count }; return 0 }()
        check("⌥⌫", "fill with foreground", fills == 1)
        await press("cmd+delete")
        check("⌘⌫", "fill with background", { if case .paint(let p) = active?.content { return p.items.count }; return 0 }() == 2)
        await press("shift+opt+delete")
        func lastFillKeepsAlpha() -> Bool {
            if case .paint(let p) = active?.content, case .fill(let f)? = p.items.last { return f.preserveAlpha == true }
            return false
        }
        check("⇧⌥⌫", "fill preserving transparency", { if case .paint(let p) = active?.content { return p.items.count }; return 0 }() == 3
              && doc.undoLabel == "Fill" && lastFillKeepsAlpha())
        // with Lock Transparent Pixels (/), a plain fill keeps the layer's alpha too (painting agent)
        await press("/")
        await press("opt+delete")
        check("/ ⌥⌫", "fill on a transparency-locked layer keeps its alpha", active?.locks.transparency == true && lastFillKeepsAlpha())
        await press("cmd+z cmd+z")
        await press("cmd+z cmd+z cmd+z cmd+z")
        await press("cmd+d")
        check("⌘D", "deselect", doc.selection == nil)
        await press("shift+cmd+d")
        check("⇧⌘D", "reselect", doc.selection != nil)
        await press("shift+cmd+i")
        check("⇧⌘I", "inverse", doc.selection != nil && doc.undoLabel == "Select Inverse")
        await press("shift+f6")
        check("⇧F6", "Feather sheet", session.sheet == .modifySelection("feather"))
        session.sheet = nil
        try? await Task.sleep(for: .milliseconds(300))
        await press("cmd+d")
        await press("cmd+a")
        check("⌘A", "select all", doc.selection != nil)
        await press("cmd+d")
        doc.select([photo])
    }

    // MARK: View

    func view() async {
        let o = PSViewOptions.shared
        let z = doc.effectiveZoom
        await press("cmd+=")
        check("⌘+", "zoom in", doc.effectiveZoom > z)
        await press("cmd+-")
        await press("cmd+1")
        check("⌘1", "100%", abs(doc.effectiveZoom - 1) < 0.001)
        await press("cmd+0")
        check("⌘0", "fit", doc.zoom == nil)
        for (k, kp, name) in [("cmd+r", \PSViewOptions.rulers, "rulers"), ("cmd+'", \PSViewOptions.grid, "grid"),
                              ("shift+cmd+;", \PSViewOptions.snap, "snap"), ("opt+cmd+;", \PSViewOptions.lockGuides, "lock guides"),
                              ("cmd+h", \PSViewOptions.extras, "extras"), ("cmd+;", \PSViewOptions.guides, "guides"),
                              ("cmd+y", \PSViewOptions.proofColors, "proof colours"), ("shift+cmd+y", \PSViewOptions.gamutWarning, "gamut warning")] {
            let before = o[keyPath: kp]
            await press(k)
            check(k, "\(name) toggled", o[keyPath: kp] != before)
            await press(k)
            check(k, "\(name) back", o[keyPath: kp] == before)
        }
    }

    func panels() async {
        let ws = WorkspaceController.shared
        let layers = ws.layout.isShowing(PanelID.layers)
        let right = ws.layout.right.visible
        await press("f7")
        check("F7", "Layers panel toggled", ws.layout.isShowing(PanelID.layers) != layers)
        await press("f7")
        await press("f8")
        check("F8", "Info n/a: the Photos mode's Right Panel untouched", ws.layout.right.visible == right)
        await press("f5")
        check("F5", "Brush Settings panel", WorkspaceController.shared.layout.isShowing(PanelID.brushSettings))
        await press("f5")
        let colour = ws.layout.isShowing(PanelID.colorPicker)
        await press("f6")
        check("F6", "Color panel toggled", ws.layout.isShowing(PanelID.colorPicker) != colour)
        await press("f6")
        await press("cmd+k")
        check("⌘K", "Preferences", PSPreferencesWindow.isOpen)
        PSPreferencesWindow.close()
        await press("opt+shift+cmd+k")
        check("⌥⇧⌘K", "Keyboard Shortcuts", PSShortcutsWindow.isOpen)
        PSShortcutsWindow.close()
        // a second document for ⌃Tab
        session.add(PSHarness.testDocument(width: 800, height: 600, index: 1))
        let second = session.activeID
        await press("ctrl+tab")
        check("⌃Tab", "next document", session.activeID != second)
        await press("ctrl+shift+tab")
        check("⌃⇧Tab", "previous document", session.activeID == second)
        if let d = session.active, d.id == second { session.remove(d) }
    }

    func editAndSelect(_ photo: UUID) async {
        doc.select([photo])
        await press("cmd+t")
        check("⌘T", "Free Transform", doc.transformState.isActive)
        await press("esc")
        check("Esc", "cancel", !doc.transformState.isActive)
        await press("cmd+n")
        check("⌘N", "New sheet", session.sheet == .newDocument)
        session.sheet = nil
        try? await Task.sleep(for: .milliseconds(300))
        await press("opt+cmd+i")
        check("⌥⌘I", "Image Size sheet", session.sheet == .imageSize)
        session.sheet = nil
        try? await Task.sleep(for: .milliseconds(300))
        await press("opt+shift+cmd+s")
        check("⌥⇧⌘S", "Save for Web (slices) dialog", PSDialog.isOpen)
        PSDialog.closeCurrent()
        try? await Task.sleep(for: .milliseconds(300))
        await press("cmd+p")
        check("⌘P", "print prepared at canvas size", PSPrint.lastPrepared == CGSize(width: 1600, height: 1000))
        // masks
        await press("cmd+\\")
        doc.addMask(revealAll: true)
        doc.targetsMask = false
        await press("cmd+\\")
        check("⌘\\", "target the mask", doc.targetsMask)
        await press("cmd+2")
        check("⌘2", "target the layer", !doc.targetsMask)
        await press("\\")
        check("\\", "mask overlay", doc.maskToolState.showOverlay)
        await press("\\")
        doc.undo()
        // arrows: Move nudges
        session.tool = .move
        let x = active?.content.transform?.x ?? 0
        await press("right shift+right")
        check("→ ⇧→", "nudge 1 + 10 px", abs((active?.content.transform?.x ?? 0) - x - 11) < 0.01)
        await press("cmd+z cmd+z")
    }

    /// The canvas right-click menus (Chrome/CanvasContextMenu.swift): built for the state, chosen
    /// items act, and a real right-click / ⌃-click opens them without touching the document.
    func contextMenus(_ photo: UUID) async {
        let d = doc
        if d.transformState.isActive { d.cancelTransform() }
        d.deselect()
        d.select([photo])
        session.tool = .move
        MoveToolSettings.showTransformControls = true
        guard let box = d.transformBoxForSelection() else { check("context menus", "photo has a box", false); return }
        let c = box.center
        func titles(_ p: CGPoint) -> [String] { CanvasContextMenuProbe.menu(d, session: session, at: p).items.filter { !$0.isSeparator }.map(\.title) }
        func pick(_ t: String, _ p: CGPoint) -> Bool { CanvasContextMenuProbe.pick(t, doc: d, session: session, at: p) }
        let transformMenu = ["Free Transform", "Scale", "Rotate", "Skew", "Distort", "Perspective", "Warp", "Split Warp Horizontally", "Split Warp Vertically",
                             "Split Warp Crosswise", "Remove Warp Split", "Content-Aware Scale", "Puppet Warp", "Perspective Warp",
                             "Rotate 180°", "Rotate 90° Clockwise", "Rotate 90° Counter Clockwise", "Flip Horizontal", "Flip Vertical"]
        check("right-click (Move, in the box)", "Free Transform menu", titles(c) == transformMenu, "\(titles(c))")
        check("… ▸ Skew", "Free Transform in Skew mode", pick("Skew", c) && d.transformState.session?.mode == .skew)
        let r = await CanvasContextMenuProbe.rightClick(d, at: c)
        check("right-click (Free Transform)", "the menu opens, nothing changes", r.hasPrefix("menu opened (19 items: Free Transform") && r.hasSuffix("document unchanged"), r)
        check("… ▸ Rotate 180°", "the box turns", pick("Rotate 180°", c) && abs(abs(d.transformState.session?.box.rotation ?? 0) - 180) < 0.5)
        check("… ▸ Distort", "mode switches", pick("Distort", c) && d.transformState.session?.mode == .distort)
        await press("esc")
        check("Esc", "transform cancelled", !d.transformState.isActive)
        // outside the box: the layers under the pointer
        let outside = CGPoint(x: 3, y: 3)
        // a painted layer with nothing there isn't one of them
        let under = d.layerHits(outside).compactMap { d.document.layer($0)?.name }
        if !box.contains(outside) {
            check("right-click (Move, outside)", "layer picker lists the layers under the pointer", titles(outside) == under && under.contains("Background"), "\(titles(outside))")
            check("… ▸ Background", "selects it", pick("Background", outside) && active?.name == "Background")
        }
        d.select([photo])
        // selection tools
        session.tool = .rectMarquee
        d.selectAll()
        let sel = CanvasContextMenuProbe.menu(d, session: session, at: c).items
        check("right-click (Marquee, selection)", "Deselect ⌘D first, Content-Aware Fill… last",
              sel.first?.title == "Deselect" && sel.first?.shortcut?.symbol == "⌘D" && sel.first?.enabled == true && sel.last?.title == "Content-Aware Fill…")
        check("… ▸ Deselect", "no selection", pick("Deselect", c) && d.selection == nil)
        check("right-click (Marquee, none)", "Select All / Reselect", Array(titles(c).prefix(2)) == ["Select All", "Reselect"])
        check("… ▸ Reselect", "selection back", pick("Reselect", c) && d.selection != nil)
        let layers = d.document.allLayers.count
        check("… ▸ Layer via Copy", "a new layer", pick("Layer via Copy", c) && d.document.allLayers.count == layers + 1)
        d.undo()
        d.deselect()
        d.select([photo])
        // painting tools: the brush preset picker, nothing painted
        session.tool = .brush
        let b = await CanvasContextMenuProbe.rightClick(d, at: c, control: true)
        check("⌃-click (Brush)", "brush preset picker, nothing painted", b == "brush preset picker shown; document unchanged", b)
        PSBrushPicker.close()
        // crop ratios
        session.tool = .crop
        check("right-click (Crop) ▸ 1 : 1", "square crop box", pick("1 : 1 (Square)", c) && d.cropState.box.map { abs($0.width - $0.height) < 0.5 } == true)
        check("… ▸ Reset", "crop box gone", pick("Reset", c) && !d.cropState.isActive)
        // zoom tool
        session.tool = .zoom
        check("right-click (Zoom) ▸ 200%", "zoom 200%", pick("200%", c) && d.zoomLabel == "200%", d.zoomLabel)
        d.fitOnScreen()
        session.tool = .move
    }

    /// Lightroom mode never sees Photoshop's keys and vice versa.
    /// ⇧⌘R: Filter ▸ Lens Correction opens its dialog on the photo; Cancel adds nothing.
    func filters(_ photo: UUID) async {
        doc.select([photo])
        let before = doc.document.layer(photo)?.filters.count ?? 0
        await press("shift+cmd+r")
        check("⇧⌘R", "Lens Correction dialog", SmartFilterDialog.current?.state.filter.kind == .lensCorrection)
        SmartFilterDialog.current?.cancel()
        try? await Task.sleep(for: .milliseconds(100))
        check("⇧⌘R Cancel", "no filter added", SmartFilterDialog.current == nil && doc.document.layer(photo)?.filters.count == before)
    }

    func isolation() async {
        let ws = WorkspaceController.shared
        let before = doc.document
        ws.switchMode(.lightroom)
        try? await Task.sleep(for: .milliseconds(500))
        await press("shift+opt+m")
        await press("cmd+/")
        await press("opt+shift+cmd+n")
        check("(Photos) ⇧⌥M ⌘/ ⌥⇧⌘N", "Compose keys don't touch the document", doc.document == before)
        ws.switchMode(.photoshop)
        try? await Task.sleep(for: .milliseconds(500))
    }
}
