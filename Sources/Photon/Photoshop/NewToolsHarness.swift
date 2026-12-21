import AppKit
import PhotonCore

// Harness flags for the leftovers' tools (run after the selection and painting flags):
//   --ps-single-row y[,add|subtract|intersect]  --ps-single-column x[,op]   (clicks through the tool)
//   --ps-magnetic x1,y1;x2,y2;…[;op][;close=straight|edge]
//        the Magnetic Lasso: a click at the first point, the pointer moved (button up) along the
//        rest, Return to close; prints the fastening points and the selection's bounds
//   --ps-magnetic-width n  --ps-magnetic-contrast n  --ps-magnetic-frequency n
//   --ps-magnetic-delete   (before closing: Delete twice, then the trace carries on)
//   --ps-magnetic-keys     ([ ] change the Width; Esc cancels a trace)
//   --ps-liquify-cursors   (with Liquify open: each tool's pointer, PASS/FAIL lines)
//   --ps-tip-cursors       (brush-tip cursors: sizes, zoom, preferences; PASS/FAIL lines)
//   --ps-pixel tool,x1,y1,x2,y2[,alt][,…]   a Blur / Sharpen / Smudge / Mixer Brush stroke (tool: blur|sharpen|
//        smudge|mixerBrush; alt holds ⌥ at mouse-down; repeatable, in order)
//   --ps-pixel-probe x,y;x,y…   the composite's colour there, before the strokes and after
//   --ps-pixel-size n  --ps-pixel-hardness n  --ps-pixel-strength n  --ps-pixel-mode <mode>  --ps-pixel-sample-all  --ps-pixel-finger  --ps-pixel-protect on|off
//   --ps-mixer wet,load,mix,flow (%)  --ps-mixer-load x,y (⌥-click)  --ps-mixer-solid  --ps-mixer-clean
//   --ps-mixer-keep (don't load / clean after each stroke)  --ps-pixel-live tool,x1,y1,x2,y2 (left mid-drag: the preview)
//   --ps-mixer-preset "Very Wet, Heavy Mix" (any case/punctuation)  --ps-mixer-no-load  --ps-mixer-no-clean
//        (a --ps-pixel stroke can carry preset=veryWetHeavyMix and fg=rrggbb of its own)
extension PSHarness {
    static func newTools(_ a: [String], session: DocumentSession) async {
        NewToolOptions.install()
        guard a.contains(where: { $0.hasPrefix("--ps-single-") || $0.hasPrefix("--ps-magnetic") || $0 == "--ps-tip-cursors"
            || $0.hasPrefix("--ps-pixel") || $0.hasPrefix("--ps-mixer") || $0 == "--ps-liquify-cursors" }) else { return }
        if a.contains("--ps-liquify-cursors") { liquifyCursors() }
        guard let doc = session.active else { print("ps-new-tools: no document"); return }
        let ml = MagneticLassoUI.shared
        if let v = value(a, "--ps-magnetic-width").flatMap(Double.init) { ml.options.width = v }
        if let v = value(a, "--ps-magnetic-contrast").flatMap(Double.init) { ml.options.contrast = v }
        if let v = value(a, "--ps-magnetic-frequency").flatMap(Double.init) { ml.options.frequency = v }
        for v in values(a, "--ps-single-row") { singleLine(v, column: false, doc: doc, session: session) }
        for v in values(a, "--ps-single-column") { singleLine(v, column: true, doc: doc, session: session) }
        for v in values(a, "--ps-magnetic") { await magnetic(v, delete: a.contains("--ps-magnetic-delete"), doc: doc, session: session) }
        if a.contains("--ps-magnetic-keys") { magneticKeys(doc: doc, session: session) }
        if a.contains("--ps-tip-cursors") { tipCursors(doc: doc, session: session) }
        await pixelBrushes(a, doc: doc, session: session)
    }

    // MARK: Liquify

    private static func liquifyCursors() {
        guard let m = LiquifyWorkspace.current?.model else { print("ps-liquify-cursors: open Liquify first (--ps-liquify)"); return }
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool, _ got: NSCursor) {
            if ok { pass += 1 } else { fail += 1 }
            print(ok ? "PASS" : "FAIL", "liquify cursor:", name, "→", PSCursors.describe(got))
        }
        let saved = (m.tool, m.brush, m.altDown, m.spaceHand)
        defer { m.tool = saved.0; m.brush = saved.1; m.altDown = saved.2; m.spaceHand = saved.3 }
        m.brush.size = (60 / m.scale).rounded()
        m.brush.density = 50
        let d = (m.brush.size * m.scale).rounded()
        for t in LiquifyTool.allCases where t.isBrush {
            m.tool = t
            let c = LiquifyCursors.cursor(m)
            check("\(t.rawValue) at \(Int(d)) pt", PSCursors.describe(c) == "tip \(Int(d)) +crosshair", c)
        }
        m.tool = .forwardWarp
        check("Forward Warp: no outline on the canvas", !LiquifyCursors.outlineOnCanvas(m), LiquifyCursors.cursor(m))
        m.brush.size = (900 / m.scale).rounded()
        check("a huge brush: precise, outlined on the canvas", LiquifyCursors.cursor(m) === PSCursors.cursor(.precise) && LiquifyCursors.outlineOnCanvas(m),
              LiquifyCursors.cursor(m))
        m.tool = .hand
        check("Hand", LiquifyCursors.cursor(m) === NSCursor.openHand, LiquifyCursors.cursor(m))
        m.tool = .zoom
        check("Zoom", LiquifyCursors.cursor(m) === PSCursors.cursor(.zoom(.zoomIn)), LiquifyCursors.cursor(m))
        m.altDown = true
        check("Zoom ⌥", LiquifyCursors.cursor(m) === PSCursors.cursor(.zoom(.zoomOut)), LiquifyCursors.cursor(m))
        m.altDown = false
        m.tool = .forwardWarp
        m.spaceHand = true
        check("Space: the hand", LiquifyCursors.cursor(m) === NSCursor.openHand, LiquifyCursors.cursor(m))
        print("ps-liquify-cursors:", pass, "passed,", fail, "failed")
    }

    // MARK: Blur / Sharpen / Smudge / Mixer Brush

    private static func pixelBrushes(_ a: [String], doc: DocumentModel, session: DocumentSession) async {
        guard a.contains(where: { $0.hasPrefix("--ps-pixel") || $0.hasPrefix("--ps-mixer") }) else { return }
        let s = PixelBrushSettings.shared
        if let v = value(a, "--ps-pixel-strength").flatMap(Double.init) { s.blurStrength = v; s.sharpenStrength = v; s.smudgeStrength = v }
        if let m = value(a, "--ps-pixel-mode").flatMap(PhotonCore.BlendMode.parse) { for t in [PSTool.blur, .sharpen, .smudge] { s.modes[t] = m } }
        if let v = value(a, "--ps-pixel-size").flatMap(Double.init) { session.brushSize = v }
        if let v = value(a, "--ps-pixel-hardness").flatMap(Double.init) { session.brushHardness = v }
        if a.contains("--ps-pixel-sample-all") { s.sampleAll = [.blur, .sharpen, .smudge, .mixerBrush] }
        if a.contains("--ps-pixel-finger") { s.fingerPainting = true }
        if let v = value(a, "--ps-pixel-protect") { s.protectDetail = v != "off" }
        if let v = value(a, "--ps-mixer") {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count == 4 { s.mixer = PixelBrush.Mixer(wet: n[0] / 100, load: n[1] / 100, mix: n[2] / 100, flow: n[3] / 100) }
        }
        if let v = value(a, "--ps-mixer-preset") {
            if let p = PixelBrush.MixerPreset.parse(v) { s.choose(p) } else { print("ps-mixer-preset: unknown", v) }
            print("ps-mixer-preset:", s.preset?.label ?? "Custom", String(format: "wet %.0f load %.0f mix %.0f flow %.0f",
                                                                     s.mixer.wet * 100, s.mixer.load * 100, s.mixer.mix * 100, s.mixer.flow * 100))
        }
        if a.contains("--ps-mixer-no-load") { s.loadAfterStroke = false }
        if a.contains("--ps-mixer-no-clean") { s.cleanAfterStroke = false }
        if a.contains("--ps-mixer-solid") { s.loadSolidColorsOnly = true }
        if a.contains("--ps-mixer-keep") { s.loadAfterStroke = false; s.cleanAfterStroke = false }
        if a.contains("--ps-mixer-clean") { s.clean() }
        let probes: [CGPoint] = (value(a, "--ps-pixel-probe") ?? "").split(separator: ";").compactMap { p in
            let n = p.split(separator: ",").compactMap { Double($0) }
            return n.count == 2 ? CGPoint(x: n[0], y: n[1]) : nil
        }
        func probe(_ tag: String) {
            guard !probes.isEmpty else { return }
            print("ps-pixel-probe \(tag):", probes.map { p in
                let c = DocCanvasNSView.sample(doc, at: p)
                return "(\(Int(p.x)),\(Int(p.y)))=" + (c.map { String(format: "%.2f/%.2f/%.2f", $0.r, $0.g, $0.b) } ?? "clear")
            }.joined(separator: " "))
        }
        probe("before")
        let h = PixelBrushToolHandler.shared
        if let v = value(a, "--ps-mixer-load"), let n = Optional(v.split(separator: ",").compactMap { Double($0) }), n.count == 2 {
            let saved = session.tool
            session.tool = .mixerBrush
            let p = CGPoint(x: n[0], y: n[1])
            h.down(toolEvent(p, doc, mods: [.option]), doc: doc, session: session)
            h.up(toolEvent(p, doc, mods: [.option]), doc: doc, session: session)
            session.tool = saved
            let r = s.load.reservoir
            print("ps-mixer-load:", r.map { "\($0.width)x\($0.height)" } ?? "empty", "from canvas:", s.loadedFromCanvas,
                  "first px:", r.map { String(format: "%.2f/%.2f/%.2f/%.2f", $0.px[0], $0.px[1], $0.px[2], $0.px[3]) } ?? "-")
        }
        func stroke(_ v: String, release: Bool) {
            let parts = v.split(separator: ",").map(String.init)
            guard let t = parts.first.flatMap(PSTool.init(rawValue:)), t.isPixelBrush else { print("ps-pixel: bad tool in", v); return }
            let n = parts.dropFirst().compactMap { Double($0) }.map { CGFloat($0) }
            guard n.count >= 4 else { return }
            let saved = session.tool
            session.tool = t
            let mods: NSEvent.ModifierFlags = parts.contains("alt") ? [.option] : []
            // per stroke: preset=veryWetHeavyMix (letters only), fg=rrggbb
            if let p = parts.first(where: { $0.hasPrefix("preset=") }).flatMap({ PixelBrush.MixerPreset.parse(String($0.dropFirst(7))) }) { s.choose(p) }
            if let hex = parts.first(where: { $0.hasPrefix("fg=") }).map({ String($0.dropFirst(3)) }), hex.count == 6, let v = UInt32(hex, radix: 16) {
                session.foreground = RGB(Double(v >> 16 & 255) / 255, Double(v >> 8 & 255) / 255, Double(v & 255) / 255)
            }
            let steps = 30
            for i in 0...steps {
                let u = CGFloat(i) / CGFloat(steps)
                let p = CGPoint(x: n[0] + (n[2] - n[0]) * u, y: n[1] + (n[3] - n[1]) * u)
                let e = toolEvent(p, doc, mods: i == 0 ? mods : [])
                i == 0 ? h.down(e, doc: doc, session: session) : h.drag(e, doc: doc, session: session)
                if i == steps, release { h.up(e, doc: doc, session: session) }
            }
            if release { session.tool = saved }
            print("ps-pixel:", v, "history:", doc.historyLabels.suffix(2), "active:", doc.activeLayer?.name ?? "-", "alert:", session.alert ?? "-",
                  "load:", String(format: "%.2f", s.load.amount), "pickup:", s.load.pickup != nil, "reservoir:", s.load.reservoir != nil,
                  "preset:", s.preset?.label ?? "Custom")
        }
        for v in values(a, "--ps-pixel") { stroke(v, release: true) }
        probe("after")
        for l in doc.document.allLayers {
            guard case .paint(let p) = l.content, !p.items.isEmpty else { continue }
            let patches = p.items.compactMap { i -> String? in
                guard case .stroke(let st) = i, st.sourceAssetID != nil else { return nil }
                return st.sourceRect.map { r in "patch(\(r.map { String(format: "%.3f", $0) }.joined(separator: ",")))" } ?? "history"
            }
            print("ps-pixel-layer:", l.name, patches)
        }
        if let v = value(a, "--ps-pixel-live") { stroke(v, release: false) }
    }

    private static func toolEvent(_ p: CGPoint, _ doc: DocumentModel, mods: NSEvent.ModifierFlags = [], clicks: Int = 1) -> CanvasEvent {
        let k = max(doc.viewScale, 0.05)
        return CanvasEvent(point: p, viewPoint: CGPoint(x: p.x * k, y: p.y * k), modifiers: mods, clickCount: clicks)
    }

    private static func opMods(_ s: String?) -> NSEvent.ModifierFlags {
        switch s {
        case "add": [.shift]
        case "subtract": [.option]
        case "intersect": [.shift, .option]
        default: []
        }
    }

    private static func selectionLine(_ doc: DocumentModel) -> String {
        let b = doc.selectionBounds.map { "\(Int($0.minX.rounded())),\(Int($0.minY.rounded())) \(Int($0.width.rounded()))x\(Int($0.height.rounded()))" } ?? "-"
        return "bounds: \(b) items: \(doc.selection?.items.count ?? 0) history: \(doc.historyLabels.suffix(3))"
    }

    private static func singleLine(_ v: String, column: Bool, doc: DocumentModel, session: DocumentSession) {
        let parts = v.split(separator: ",").map(String.init)
        guard let n = parts.first.flatMap(Double.init) else { return }
        let saved = session.tool
        session.tool = column ? .singleColumnMarquee : .singleRowMarquee
        let p = column ? CGPoint(x: n + 0.4, y: doc.document.size.height / 2) : CGPoint(x: doc.document.size.width / 2, y: n + 0.4)
        let h = SingleLineMarqueeHandler.shared
        h.down(toolEvent(p, doc, mods: opMods(parts.count > 1 ? parts[1] : nil)), doc: doc, session: session)
        h.up(toolEvent(p, doc), doc: doc, session: session)
        session.tool = saved
        print(column ? "ps-single-column:" : "ps-single-row:", v, selectionLine(doc))
    }

    private static func magnetic(_ v: String, delete: Bool, doc: DocumentModel, session: DocumentSession) async {
        let parts = v.split(separator: ";").map(String.init)
        let pts = parts.compactMap { p -> CGPoint? in
            let n = p.split(separator: ",").compactMap { Double($0) }
            return n.count == 2 ? CGPoint(x: n[0], y: n[1]) : nil
        }
        let op = parts.first { ["add", "subtract", "intersect"].contains($0) }
        let straight = parts.contains("close=straight")
        guard pts.count >= 2 else { print("ps-magnetic: needs two points or more"); return }
        let saved = session.tool
        session.tool = .magneticLasso
        let h = MagneticLassoToolHandler.shared
        await h.waitForEdges(doc)
        h.down(toolEvent(pts[0], doc, mods: opMods(op)), doc: doc, session: session)
        h.up(toolEvent(pts[0], doc), doc: doc, session: session)
        var deleted = false
        for (a, b) in zip(pts, pts.dropFirst()) {
            for t in stride(from: 0.1, through: 1.0, by: 0.1) {
                h.hover(toolEvent(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), doc), doc: doc, session: session)
            }
            if delete, !deleted, let t = MagneticLassoUI.shared.traces[doc.id], t.anchors.count >= 3 {
                deleted = true
                let before = t.anchors.count
                for _ in 0..<2 { _ = h.key(keyEvent(51), doc: doc, session: session) }
                print("ps-magnetic-delete: anchors", before, "→", MagneticLassoUI.shared.traces[doc.id]?.anchors.count ?? 0)
            }
        }
        let t = MagneticLassoUI.shared.traces[doc.id]
        print("ps-magnetic-trace: anchors", t?.anchors.count ?? 0, "points", t?.outline.count ?? 0,
              "snapped:", t.map { tr in tr.anchorPoints.map { "(\(Int($0.x.rounded())),\(Int($0.y.rounded())))" }.joined(separator: " ") } ?? "-")
        _ = h.key(keyEvent(36, option: straight), doc: doc, session: session)        // Return closes
        session.tool = saved
        print("ps-magnetic:", selectionLine(doc), "trace left:", MagneticLassoUI.shared.traces[doc.id] != nil)
    }

    private static func magneticKeys(doc: DocumentModel, session: DocumentSession) {
        let h = MagneticLassoToolHandler.shared
        let w0 = MagneticLassoUI.shared.options.width
        _ = h.key(keyEvent(30, chars: "]"), doc: doc, session: session)
        _ = h.key(keyEvent(30, chars: "]"), doc: doc, session: session)
        let w1 = MagneticLassoUI.shared.options.width
        _ = h.key(keyEvent(33, chars: "["), doc: doc, session: session)
        let w2 = MagneticLassoUI.shared.options.width
        print(w1 == w0 + 2 && w2 == w0 + 1 ? "PASS" : "FAIL", "magnetic [ ]: width", w0, "→", w1, "→", w2)
        // Esc drops a trace
        h.down(toolEvent(CGPoint(x: 10, y: 10), doc), doc: doc, session: session)
        h.up(toolEvent(CGPoint(x: 10, y: 10), doc), doc: doc, session: session)
        let had = MagneticLassoUI.shared.traces[doc.id] != nil
        _ = h.key(keyEvent(53), doc: doc, session: session)
        let gone = MagneticLassoUI.shared.traces[doc.id] == nil
        print(had && gone ? "PASS" : "FAIL", "magnetic Esc cancels the trace")
        // Caps Lock: the Width circle
        session.tool = .magneticLasso
        let m = doc.mapping(view: doc.viewSize.width > 0 ? doc.viewSize : CGSize(width: 1000, height: 700))
        let c = CanvasCursorContext(modifiers: .capsLock, point: .zero, viewPoint: .zero, mapping: m)
        let cur = h.cursor(c, doc: doc, session: session)
        print("magnetic Caps Lock cursor:", PSCursors.describe(cur), "scale:", String(format: "%.2f", Double(m.scale)))
    }

    static func keyEvent(_ code: UInt16, chars: String = "", option: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: option ? [.option] : [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    // MARK: Brush-tip cursors

    private static func tipCursors(doc: DocumentModel, session: DocumentSession) {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool, _ got: String) {
            if ok { pass += 1 } else { fail += 1 }
            print(ok ? "PASS" : "FAIL", "tip cursor:", name, "→", got)
        }
        let prefs = PSPreferences.shared
        let saved = (session.tool, session.brushSize, session.brushHardness, prefs.paintingCursors, prefs.crosshairInBrushTip)
        defer {
            session.tool = saved.0; session.brushSize = saved.1; session.brushHardness = saved.2
            prefs.paintingCursors = saved.3; prefs.crosshairInBrushTip = saved.4
        }
        let m = doc.mapping(view: doc.viewSize.width > 0 ? doc.viewSize : CGSize(width: 1000, height: 700))
        let centre = CGPoint(x: doc.document.size.width / 2, y: doc.document.size.height / 2)
        func cursor(_ f: NSEvent.ModifierFlags = []) -> NSCursor {
            DocCanvasNSView.cursor(doc: doc, session: session,
                                   context: CanvasCursorContext(modifiers: f, point: centre, viewPoint: m.toView(centre), mapping: m))
        }
        func d(_ c: NSCursor) -> String { PSCursors.describe(c) }
        prefs.paintingCursors = .normalBrushTip
        prefs.crosshairInBrushTip = false
        session.brushHardness = 100
        let scale = m.scale
        // every painting tool shows its tip
        let painting: [PSTool] = [.brush, .pencil, .eraser, .historyBrush, .spotHealing, .healing, .remove, .cloneStamp,
                                  .dodge, .burn, .sponge, .blur, .sharpen, .smudge, .mixerBrush]
        session.brushSize = (40 / scale).rounded()
        let want = (session.brushSize * scale).rounded()
        for t in painting {
            session.tool = t
            let c = cursor()
            let hard = BrushTipCursors.hardness(t, session: session)
            let expect = PSBrushTip.outline(diameter: session.brushSize * scale, hardness: hard, style: .normalBrushTip).rounded()
            check("\(t.rawValue) at \(Int(want)) pt", d(c) == "tip \(Int(expect))", d(c))
        }
        session.tool = .brush
        // ⌥ (eyedropper) and Caps Lock (precise) are left alone; ⌘ borrows the Move tool
        check("brush ⌥ eyedropper", cursor(.option) === PSCursors.cursor(.eyedropper), d(cursor(.option)))
        check("brush Caps Lock precise", cursor(.capsLock) === PSCursors.cursor(.precise), d(cursor(.capsLock)))
        check("brush ⌘ move", cursor(.command) === PSCursors.cursor(.move), d(cursor(.command)))
        session.tool = .cloneStamp
        check("clone stamp ⌥ target", cursor(.option) === PSCursors.cursor(.target), d(cursor(.option)))
        session.tool = .mixerBrush
        check("mixer brush ⌥ target", cursor(.option) === PSCursors.cursor(.target), d(cursor(.option)))
        session.tool = .brush
        // soft brushes: Normal rings at half strength, Full Size at the whole size
        session.brushHardness = 0
        let soft = session.brushSize * scale
        check("soft, Normal Brush Tip", d(cursor()) == "tip \(Int((soft / 2).rounded()))", d(cursor()))
        prefs.paintingCursors = .fullSizeBrushTip
        check("soft, Full Size Brush Tip", d(cursor()) == "tip \(Int(soft.rounded()))", d(cursor()))
        // the crosshair preference
        prefs.crosshairInBrushTip = true
        check("Show Crosshair in Brush Tip", d(cursor()).hasSuffix("+crosshair"), d(cursor()))
        prefs.crosshairInBrushTip = false
        // [ and ]: a new size, a new cursor (and the old one is reused when it comes back)
        let before = cursor()
        session.brushSize = (session.brushSize * 1.2).rounded()
        let bigger = cursor()
        check("] makes a bigger tip", bigger !== before && d(bigger) != d(before), "\(d(before)) → \(d(bigger))")
        session.brushSize = (session.brushSize / 1.2).rounded()
        check("[ back: the cached cursor", cursor() === before, d(cursor()))
        // zoom changes the tip on screen
        let z = doc.zoom
        doc.zoom = (doc.zoom ?? doc.effectiveZoom) * 2
        let m2 = doc.mapping(view: doc.viewSize.width > 0 ? doc.viewSize : CGSize(width: 1000, height: 700))
        let zoomed = DocCanvasNSView.cursor(doc: doc, session: session,
                                            context: CanvasCursorContext(modifiers: [], point: centre, viewPoint: m2.toView(centre), mapping: m2))
        check("zoomed in 2×: the tip doubles", d(zoomed) == "tip \(Int((session.brushSize * m2.scale).rounded()))", d(zoomed))
        doc.zoom = z
        // too small / too big: the precise crosshair (a big tip is outlined over the canvas)
        session.brushSize = 2 / scale
        check("tiny brush: precise", cursor() === PSCursors.cursor(.precise), d(cursor()))
        session.brushSize = 600 / scale
        check("huge brush: precise", cursor() === PSCursors.cursor(.precise), d(cursor()))
        check("huge brush: outlined over the canvas", BrushTipCursors.outlineOverCanvas(diameter: 600, hardness: 100), "")
        check("40 pt brush: not outlined over the canvas", !BrushTipCursors.outlineOverCanvas(diameter: 40, hardness: 100), "")
        // the preferences that don't draw the tip
        session.brushSize = 40 / scale
        prefs.paintingCursors = .precise
        check("Precise preference", cursor() === PSCursors.cursor(.precise), d(cursor()))
        prefs.paintingCursors = .standard
        check("Standard preference", cursor() === PSCursors.cursor(.brushCentre), d(cursor()))
        prefs.paintingCursors = .normalBrushTip
        // Quick Selection: the tip with its sign
        session.tool = .quickSelection
        check("quick selection tip +", d(cursor()) == "tip \(Int((40).rounded())) plus", d(cursor()))
        check("quick selection ⌥ tip −", d(cursor(.option)) == "tip 40 minus", d(cursor(.option)))
        // the Block eraser keeps its square
        session.tool = .eraser
        PaintSettings.shared.eraserMode = .block
        check("block eraser: not a tip", BrushTipCursors.describe(cursor()) == nil, d(cursor()))
        PaintSettings.shared.eraserMode = .brush
        print("ps-tip-cursors:", pass, "passed,", fail, "failed")
    }
}
