import AppKit
import PhotonCore

extension PSHarness {
    /// Cursor flags (need a document, e.g. --new-doc 1200x800):
    ///   --ps-cursor-sheet <out.png>   a labelled contact sheet: every tool × (none, ⇧, ⌥, ⇧⌥, ⌘,
    ///                                 Caps Lock) through the real canvas code, then the
    ///                                 pointer-dependent states (handles, inside a selection, Pen
    ///                                 hits…); the hot spot is the red dot; prints the table too
    ///   --ps-cursor-live              posts real flagsChanged events at the canvas (with a stand-in
    ///                                 pointer) and checks the cursor follows them, the options
    ///                                 bar's mode, and stays put during a drag; PASS/FAIL lines
    static func cursors(_ a: [String], session: DocumentSession) async {
        if let out = value(a, "--ps-cursor-sheet") { await CursorSheet(session: session).write(to: URL(fileURLWithPath: out)) }
        if a.contains("--ps-cursor-live") { await CursorLiveCheck(session: session).run() }
    }
}

// MARK: - The contact sheet

@MainActor private struct CursorSheet {
    let session: DocumentSession

    static let columns: [(String, NSEvent.ModifierFlags)] = [("none", []), ("⇧", .shift), ("⌥", .option), ("⇧⌥", [.shift, .option]),
                                                             ("⌘", .command), ("Caps Lock", .capsLock)]

    struct Row {
        var label: String
        var cells: [(String, NSCursor)]
    }

    func write(to url: URL) async {
        guard let doc = session.active else { print("ps-cursor-sheet: needs a document (--new-doc WxH)"); return }
        let saved = session.tool
        let m = doc.mapping(view: doc.viewSize.width > 0 ? doc.viewSize : CGSize(width: 1000, height: 700))
        let centre = CGPoint(x: doc.document.size.width / 2, y: doc.document.size.height / 2)
        func ctx(_ f: NSEvent.ModifierFlags, at p: CGPoint = centre) -> CanvasCursorContext {
            CanvasCursorContext(modifiers: f, point: p, viewPoint: m.toView(p), mapping: m)
        }
        var rows: [Row] = []
        // every tool, through the canvas's own resolution
        for t in PSTool.allCases {
            session.tool = t
            rows.append(Row(label: t.label.replacingOccurrences(of: " Tool", with: ""),
                            cells: Self.columns.map { ($0.0, DocCanvasNSView.cursor(doc: doc, session: session, context: ctx($0.1))) }))
        }
        session.tool = saved
        // pointer-dependent and options-bar states (PhotonCore's table and the art directly)
        func spec(_ tool: PSTool, _ f: NSEvent.ModifierFlags = [], mode: SelectionOp = .replace,
                  _ tweak: (inout PSCursorLogic.Input) -> Void = { _ in }) -> NSCursor {
            ctx(f).standard(tool, mode: mode, tweak)
        }
        let c = PSCursors.cursor
        rows.append(Row(label: "Selection tools: inside the selection", cells: [
            ("Marquee", spec(.rectMarquee) { $0.insideSelection = true }), ("Lasso", spec(.lasso) { $0.insideSelection = true }),
            ("⇧ inside", spec(.rectMarquee, .shift) { $0.insideSelection = true }),
            ("Add mode", spec(.rectMarquee, mode: .add) { $0.insideSelection = true })]))
        rows.append(Row(label: "Options bar mode (no keys)", cells: [
            ("Marquee Add", spec(.rectMarquee, mode: .add)), ("Lasso Subtract", spec(.lasso, mode: .subtract)),
            ("Wand Intersect", spec(.magicWand, mode: .intersect)), ("Quick Subtract", spec(.quickSelection, mode: .subtract)),
            ("Object Add", spec(.objectSelection, mode: .add)), ("⌥ over Add", spec(.magicWand, .option, mode: .add))]))
        rows.append(Row(label: "Free Transform / Move handles", cells: [
            ("scale 0°", c(PSCursorSpec(.scale(angle: 0)))), ("scale 45°", c(PSCursorSpec(.scale(angle: 45)))),
            ("scale 90°", c(PSCursorSpec(.scale(angle: 90)))), ("scale 135°", c(PSCursorSpec(.scale(angle: 135)))),
            ("rotate 45°", c(PSCursorSpec(.rotate(angle: 45)))), ("rotate 225°", c(PSCursorSpec(.rotate(angle: 225))))]))
        rows.append(Row(label: "Free Transform: keys", cells: [
            ("inside (move)", c(PSCursorSpec(.blackArrow))), ("⌘ distort", c(PSCursorSpec(.whiteArrow))),
            ("⇧⌘ skew side", c(PSCursorSpec(.skew(angle: 0)))), ("⇧⌘ skew 90°", c(PSCursorSpec(.skew(angle: 90)))),
            ("reference pt", c(PSCursorSpec(.target))), ("Crop rotate", c(PSCursorSpec(.rotate(angle: 315))))]))
        rows.append(Row(label: "Pen: what a click does", cells: [
            ("new path *", c(PSCursorSpec(.pen, badge: .star))), ("add +", c(PSCursorSpec(.pen, badge: .plus))),
            ("delete −", c(PSCursorSpec(.pen, badge: .minus))), ("close o", c(PSCursorSpec(.pen, badge: .circle))),
            ("continue /", c(PSCursorSpec(.pen, badge: .slash))), ("⌥ convert ^", c(PSCursorSpec(.convertPoint)))]))
        rows.append(Row(label: "Type / Zoom / Hand", cells: [
            ("over text", spec(.type) { $0.overText = true }), ("vertical, over", spec(.verticalType) { $0.overText = true }),
            ("zoom at max", spec(.zoom) { $0.zoomAtMax = true }), ("⌥ zoom at min", spec(.zoom, .option) { $0.zoomAtMin = true }),
            ("hand", .openHand), ("hand dragging", .closedHand)]))
        rows.append(Row(label: "Type on a path", cells: [
            ("on a path", spec(.type) { $0.overPath = true }), ("in a shape", spec(.type) { $0.insidePath = true }),
            ("vertical, on", spec(.verticalType) { $0.overPath = true }), ("start mark", c(PSCursorSpec(.typeGrip(.start)))),
            ("end mark", c(PSCursorSpec(.typeGrip(.end)))), ("the text", c(PSCursorSpec(.typeGrip(.text))))]))
        rows.append(Row(label: "Pickers and samplers", cells: [
            ("Color Range +", c(PSCursorSpec(.eyedropper, badge: .plus))), ("Color Range ⌥ −", c(PSCursorSpec(.eyedropper, badge: .minus))),
            ("over sampler", c(PSCursorSpec(.blackArrow))), ("⌥ over sampler", c(PSCursorSpec(.scissors))),
            ("shape ⇧ combine", spec(.rectangle, .shift) { $0.shapeCombines = true }),
            ("S&M brush ⌥", c(PSCursorSpec(.brushSign(.minus))))]))
        // the painting tools' pointer is the brush tip (Paint/BrushTipCursor.swift), and the Magnetic Lasso's Caps Lock Width
        let tip = BrushTipCursors.cursor
        rows.append(Row(label: "Brush tip (Normal / Full Size, crosshair)", cells: [
            ("hard 30 pt", tip(PSBrushTipSpec(diameter: 30))), ("soft 60 → 50%", tip(PSBrushTipSpec(diameter: 30))),
            ("crosshair", tip(PSBrushTipSpec(diameter: 40, crosshair: true))), ("8 pt", tip(PSBrushTipSpec(diameter: 8))),
            ("Quick Sel +", tip(PSBrushTipSpec(diameter: 40, sign: .plus))), ("Quick Sel −", tip(PSBrushTipSpec(diameter: 40, sign: .minus)))]))
        rows.append(Row(label: "New tools: keys", cells: [
            ("Magnetic ⌥", spec(.magneticLasso, .option)), ("Magnetic ⇪ Width", BrushTipCursors.widthCircle(diameter: 20 * m.scale)),
            ("Single Row ⇧", spec(.singleRowMarquee, .shift)), ("Single Col ⇧⌥", spec(.singleColumnMarquee, [.shift, .option])),
            ("Mixer ⌥ load", spec(.mixerBrush, .option)), ("Blur ⇪", spec(.blur, .capsLock))]))
        let image = render(rows)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        do {
            try png.write(to: url)
            print("ps-cursor-sheet:", url.path, "rows:", rows.count)
        } catch { print("ps-cursor-sheet: can't write", url.path, error.localizedDescription) }
        for r in rows {
            print("cursor:", r.label, "|", r.cells.map { "\($0.0)=\(PSCursors.describe($0.1))" }.joined(separator: "  "))
        }
    }

    /// Rows of cells; each cursor drawn at 2× on a light and a dark half, hot spot in red.
    private func render(_ rows: [Row]) -> NSImage {
        let labelW: CGFloat = 250, cell: CGFloat = 112, rowH: CGFloat = 104, header: CGFloat = 34
        let cols = rows.map(\.cells.count).max() ?? 6
        let size = NSSize(width: labelW + CGFloat(cols) * cell + 12, height: header + CGFloat(rows.count) * rowH + 12)
        return NSImage(size: size, flipped: true) { _ in
            NSColor(white: 0.93, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            let title: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.black]
            let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.darkGray]
            let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.black]
            NSAttributedString(string: "Compose canvas cursors (Photon)", attributes: title).draw(at: NSPoint(x: 10, y: 9))
            for (i, col) in Self.columns.enumerated() {
                NSAttributedString(string: col.0, attributes: title).draw(at: NSPoint(x: labelW + CGFloat(i) * cell + 8, y: 9))
            }
            for (ri, r) in rows.enumerated() {
                let y = header + CGFloat(ri) * rowH
                if ri % 2 == 1 { NSColor(white: 0.88, alpha: 1).setFill(); NSRect(x: 0, y: y, width: size.width, height: rowH).fill() }
                NSAttributedString(string: r.label, attributes: label)
                    .draw(in: NSRect(x: 10, y: y + 8, width: labelW - 16, height: rowH - 12))
                for (ci, cellItem) in r.cells.enumerated() {
                    let x = labelW + CGFloat(ci) * cell
                    let box = NSRect(x: x + 4, y: y + 6, width: cell - 12, height: 74)
                    // light half, dark half: the halo has to read on both
                    NSColor(white: 0.97, alpha: 1).setFill(); NSRect(x: box.minX, y: box.minY, width: box.width / 2, height: box.height).fill()
                    NSColor(calibratedRed: 0.16, green: 0.2, blue: 0.26, alpha: 1).setFill()
                    NSRect(x: box.midX, y: box.minY, width: box.width / 2, height: box.height).fill()
                    let cur = cellItem.1
                    let s = cur.image.size
                    let k: CGFloat = min(2, 66 / max(s.width, s.height, 1))
                    let r = NSRect(x: box.midX - s.width * k / 2, y: box.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
                    cur.image.draw(in: r)
                    let hs = cur.hotSpot
                    NSColor.systemRed.setFill()
                    NSBezierPath(ovalIn: NSRect(x: r.minX + hs.x * k - 2.5, y: r.minY + hs.y * k - 2.5, width: 5, height: 5)).fill()
                    NSAttributedString(string: cellItem.0, attributes: small).draw(at: NSPoint(x: x + 5, y: y + 84))
                }
            }
            return true
        }
    }
}

// MARK: - Live check

/// Real flagsChanged events through the app's event queue, a stand-in pointer over the canvas.
@MainActor private struct CursorLiveCheck {
    let session: DocumentSession
    @MainActor final class Tally { var pass = 0, fail = 0 }
    let tally = Tally()

    func check(_ name: String, _ want: NSCursor) async {
        // the cursor follows a posted event a moment later; under load that can take longer than
        // the 120 ms `flags` waits, so give it up to 0.6 s before calling it wrong
        for _ in 0..<10 where NSCursor.current !== want { try? await Task.sleep(for: .milliseconds(60)) }
        let got = NSCursor.current
        if got === want { tally.pass += 1; print("PASS cursor:", name, "→", PSCursors.describe(got)) } else {
            tally.fail += 1; print("FAIL cursor:", name, "want", PSCursors.describe(want), "got", PSCursors.describe(got))
        }
    }

    func flags(_ f: NSEvent.ModifierFlags, in w: NSWindow) async {
        let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                 isARepeat: false, keyCode: f.contains(.shift) ? 56 : f.contains(.option) ? 58 : f.contains(.capsLock) ? 57 : 55)!
        NSApp.postEvent(e, atStart: false)
        try? await Task.sleep(for: .milliseconds(120))
    }

    func run() async {
        var found: DocCanvasNSView?
        for _ in 0..<40 {
            found = DocCanvasNSView.live.allObjects.first { $0.doc === session.active && $0.window != nil }
            if found != nil { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let doc = session.active, let view = found, let w = view.window else {
            print("ps-cursor-live: needs a document on screen (--new-doc WxH); canvases:",
                  DocCanvasNSView.live.allObjects.map { "\($0.doc?.title ?? "-") window:\($0.window != nil)" })
            return
        }
        try? await Task.sleep(for: .milliseconds(400))
        let p = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        // the real pointer test: the canvas (not an overlay drawn over it) is what's under the pointer
        if let cv = w.contentView, let frame = cv.superview {
            let hit = cv.hitTest(frame.convert(view.convert(p, to: nil), from: nil))
            let ok = hit === view || hit?.isDescendant(of: view) == true
            if ok { tally.pass += 1 } else { tally.fail += 1 }
            print(ok ? "PASS" : "FAIL", "cursor: hit test over the canvas finds it →", hit.map { "\(type(of: $0))" } ?? "nil")
        }
        DocCanvasNSView.harnessPointer = p
        DocCanvasNSView.harnessFlags = []
        defer { DocCanvasNSView.harnessPointer = nil; DocCanvasNSView.harnessFlags = nil }
        let saved = (session.tool, SelectionUI.shared.options.mode)
        doc.deselect()

        let selectionTools: [(PSTool, PSCursorGlyph)] = [(.rectMarquee, .crosshair), (.ellipseMarquee, .crosshair), (.lasso, .lasso),
                                                        (.polygonLasso, .polygonLasso), (.magicWand, .magicWand), (.objectSelection, .objectSelection),
                                                        (.singleRowMarquee, .crosshair), (.singleColumnMarquee, .crosshair)]
        for (t, g) in selectionTools {
            session.tool = t
            try? await Task.sleep(for: .milliseconds(120))
            await flags([], in: w);                    await check("\(t.rawValue) none", PSCursors.cursor(g))
            await flags(.shift, in: w);                await check("\(t.rawValue) ⇧", PSCursors.cursor(g, badge: .plus))
            await flags(.option, in: w);               await check("\(t.rawValue) ⌥", PSCursors.cursor(g, badge: .minus))
            await flags([.shift, .option], in: w);     await check("\(t.rawValue) ⇧⌥", PSCursors.cursor(g, badge: .cross))
            if !PSCursorLogic.capsLockExempt.contains(t.rawValue) {
                await flags(.capsLock, in: w);         await check("\(t.rawValue) Caps Lock", PSCursors.cursor(.precise))
            }
            await flags([], in: w)
        }
        session.tool = .quickSelection
        try? await Task.sleep(for: .milliseconds(120))
        // its sign rides in the brush tip (Paint/BrushTipCursor.swift)
        func asTip(_ c: NSCursor, _ f: NSEvent.ModifierFlags = []) -> NSCursor {
            BrushTipCursors.replace(c, tool: session.tool, doc: doc, session: session, context: view.cursorContext(f))
        }
        await flags([], in: w);       await check("quickSelection none", asTip(PSCursors.cursor(.brushSign(.plus))))
        await flags(.option, in: w);  await check("quickSelection ⌥", asTip(PSCursors.cursor(.brushSign(.minus)), .option))
        await flags([], in: w)

        // the Magnetic Lasso: its own glyph and badges, Caps Lock its Width as a circle
        session.tool = .magneticLasso
        try? await Task.sleep(for: .milliseconds(120))
        await flags([], in: w);                 await check("magneticLasso none", PSCursors.cursor(.magneticLasso))
        await flags(.shift, in: w);             await check("magneticLasso ⇧", PSCursors.cursor(.magneticLasso, badge: .plus))
        await flags(.option, in: w);            await check("magneticLasso ⌥", PSCursors.cursor(.magneticLasso, badge: .minus))
        await flags(.capsLock, in: w)
        await check("magneticLasso Caps Lock: the Width", BrushTipCursors.widthCircle(diameter: MagneticLassoUI.shared.options.width * 2 * view.mapping.scale))
        await flags([], in: w)
        // the painting tools: the brush tip is the pointer, and follows [ ] and the zoom
        session.brushHardness = 100
        session.brushSize = (40 / view.mapping.scale).rounded()
        func tipNow() -> NSCursor {
            switch BrushTipCursors.choice(diameter: session.brushSize * view.mapping.scale, hardness: 100, capsLock: false) {
            case .tip(let s): BrushTipCursors.cursor(s)
            default: PSCursors.cursor(.precise)
            }
        }
        for t in [PSTool.brush, .blur, .smudge, .mixerBrush, .dodge, .cloneStamp] {
            session.tool = t
            try? await Task.sleep(for: .milliseconds(120))
            await flags([], in: w); await check("\(t.rawValue) brush tip", tipNow())
        }
        session.tool = .brush
        session.brushSize = (session.brushSize * 1.5).rounded()
        try? await Task.sleep(for: .milliseconds(200))
        await check("brush tip after ] (observed, no key event)", tipNow())
        await flags(.capsLock, in: w); await check("brush Caps Lock: precise", PSCursors.cursor(.precise))
        await flags([], in: w)
        // Preferences ▸ Cursors ▸ Show Only Crosshair While Painting: a real press on the canvas
        // (a stroke) shows the crosshair, the release brings the tip back; off, the tip stays
        func press(_ type: NSEvent.EventType) async {
            let at = view.convert(p, to: nil)
            if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                w.sendEvent(e)
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        let prefs = PSPreferences.shared
        let savedOnly = prefs.onlyCrosshairWhilePainting
        prefs.onlyCrosshairWhilePainting = true
        await check("brush, Show Only Crosshair While Painting, not painting: the tip", tipNow())
        await press(.leftMouseDown)
        await check("brush, Show Only Crosshair While Painting, painting: the crosshair", PSCursors.cursor(.precise))
        await press(.leftMouseDragged)
        await check("brush, Show Only Crosshair While Painting, mid-stroke: the crosshair", PSCursors.cursor(.precise))
        await press(.leftMouseUp)
        await check("brush, Show Only Crosshair While Painting, released: the tip", tipNow())
        prefs.onlyCrosshairWhilePainting = false
        await press(.leftMouseDown)
        await check("brush, option off, painting: the tip", tipNow())
        await press(.leftMouseUp)
        prefs.onlyCrosshairWhilePainting = savedOnly
        session.tool = .mixerBrush
        try? await Task.sleep(for: .milliseconds(120))
        await flags(.option, in: w); await check("mixerBrush ⌥: load from the canvas", PSCursors.cursor(.target))
        await flags([], in: w)

        // the options bar's mode, no key events: the observation refresh
        session.tool = .rectMarquee
        try? await Task.sleep(for: .milliseconds(120))
        SelectionUI.shared.options.mode = .add
        try? await Task.sleep(for: .milliseconds(200))
        await check("marquee options bar Add", PSCursors.cursor(.crosshair, badge: .plus))
        await flags(.option, in: w); await check("marquee Add mode + ⌥", PSCursors.cursor(.crosshair, badge: .minus))
        await flags([], in: w)
        SelectionUI.shared.options.mode = .replace
        try? await Task.sleep(for: .milliseconds(200))
        await check("marquee options bar New", PSCursors.cursor(.crosshair))

        // inside a selection in New mode: the move-selection arrow
        doc.selectAll()
        try? await Task.sleep(for: .milliseconds(200))
        await flags([], in: w);       await check("marquee inside selection", PSCursors.cursor(.moveSelection))
        await flags(.shift, in: w);   await check("marquee inside selection ⇧", PSCursors.cursor(.crosshair, badge: .plus))
        await flags([], in: w)
        doc.deselect()

        // a drag keeps the cursor it began with (⇧ at mouse-down: add; ⌥ pressed mid-drag changes nothing)
        await flags(.shift, in: w)
        let lw = view.convert(p, to: nil)
        func mouse(_ t: NSEvent.EventType, _ dx: CGFloat, _ f: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: NSPoint(x: lw.x + dx, y: lw.y - dx), modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: mouse(.leftMouseDown, 0, .shift))
        view.mouseDragged(with: mouse(.leftMouseDragged, 20, .shift))
        await flags([.shift, .option], in: w)
        await check("marquee mid-drag ⌥ keeps the add cursor", PSCursors.cursor(.crosshair, badge: .plus))
        view.mouseDragged(with: mouse(.leftMouseDragged, 40, [.shift, .option]))
        view.mouseUp(with: mouse(.leftMouseUp, 40, [.shift, .option]))
        try? await Task.sleep(for: .milliseconds(150))
        await check("after the drag the keys count again", PSCursors.cursor(.crosshair, badge: .cross))
        await flags([], in: w)
        doc.deselect()

        // other tools' modifier states
        let others: [(PSTool, NSEvent.ModifierFlags, NSCursor)] = [
            (.move, [], PSCursors.cursor(.move)), (.move, .option, PSCursors.cursor(.moveDuplicate)),
            (.zoom, [], PSCursors.cursor(.zoom(.zoomIn))), (.zoom, .option, PSCursors.cursor(.zoom(.zoomOut))),
            (.cloneStamp, .option, PSCursors.cursor(.target)),
            (.healing, .option, PSCursors.cursor(.target)), (.brush, .option, PSCursors.cursor(.eyedropper)),
            (.brush, .capsLock, PSCursors.cursor(.precise)), (.blur, .capsLock, PSCursors.cursor(.precise)), (.paintBucket, .option, PSCursors.cursor(.eyedropper)),
            (.pen, [], PSCursors.cursor(.pen, badge: .star)), (.pen, .command, PSCursors.cursor(.whiteArrow)),
            (.pathSelection, .option, PSCursors.cursor(.blackArrow, badge: .plus)),
            (.directSelection, .option, PSCursors.cursor(.whiteArrow, badge: .plus)),
            (.patch, .shift, PSCursors.cursor(.patch, badge: .plus)), (.eyedropper, .capsLock, PSCursors.cursor(.precise)),
        ]
        for (t, f, want) in others {
            session.tool = t
            try? await Task.sleep(for: .milliseconds(120))
            await flags(f, in: w)
            await check("\(t.rawValue) \(PSCursors.describe(f))", want)
            await flags([], in: w)
        }
        // Space: the hand, then the tool again
        session.tool = .lasso
        try? await Task.sleep(for: .milliseconds(120))
        session.spaceHand = true; DocCanvasNSView.refreshCursors()
        await check("Space hand", .openHand)
        session.spaceHand = false; DocCanvasNSView.refreshCursors()
        await check("Space released: the tool's own", PSCursors.cursor(.lasso))

        session.tool = saved.0
        SelectionUI.shared.options.mode = saved.1
        print("ps-cursor-live:", tally.pass, "passed,", tally.fail, "failed")
    }
}
