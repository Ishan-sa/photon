import AppKit
import PhotonCore

// Owner: selections agent. Harness flags for selections, run in the order given.

extension PSHarness {
    /// --ps-select-rect x,y,w,h[,add|subtract|intersect] · --ps-select-ellipse x,y,w,h[,op] (through the Marquee tool)
    /// --ps-select-lasso x1,y1,x2,y2,…[,op] (freehand) · --ps-select-poly x1,y1,…[,op] (Polygonal Lasso clicks)
    /// --ps-select-all · --ps-deselect · --ps-reselect · --ps-inverse · --ps-feather <px> (options bar)
    /// --ps-sel-style normal|ratio:w:h|size:w:h · --ps-sel-move dx,dy (drag inside the outline) · --ps-sel-nudge dx,dy
    /// --ps-layer-via-copy · --ps-layer-via-cut · --ps-mask-from-selection [reveal|hide] · --ps-clear
    /// --ps-fill-sel #rrggbb[,opacity] · --ps-stroke-sel width,#rrggbb,inside|center|outside · --ps-crop-sel
    /// --ps-save-sel <name> · --ps-load-sel <name>[:op] · --ps-load-layer <layer name>[:mask]
    /// --ps-quick-mask (toggle) · --ps-qm-stroke x1,y1,x2,y2[,black] (Brush in Quick Mask) · --ps-sel-undo <n>
    /// --ps-sel-sheet fill|stroke|save|load · --ps-sel-tool <rawValue> · --ps-sel-dump <out.png> · --ps-sel-wait <s> · --ps-sel-late (report again after --ps-keys)
    static func selections(_ a: [String], session: DocumentSession) async {
        _ = SelectionOptionsBar.registerOnce
        guard a.contains(where: { $0.hasPrefix("--ps-sel") || $0.hasPrefix("--ps-select") || selectionFlags.contains($0) }) else { return }
        guard let doc = session.active else { print("ps-sel: no document"); return }
        var i = 0
        func arg() -> String? { i + 1 < a.count ? a[i + 1] : nil }
        while i < a.count {
            let flag = a[i]
            switch flag {
            case "--ps-select-rect", "--ps-select-ellipse":
                if let v = arg() { marquee(v, ellipse: flag.hasSuffix("ellipse"), doc: doc, session: session) }
            case "--ps-select-lasso", "--ps-select-poly":
                if let v = arg() { lasso(v, polygon: flag.hasSuffix("poly"), doc: doc, session: session) }
            case "--ps-select-all": doc.selectAll()
            case "--ps-deselect": doc.deselect()
            case "--ps-reselect": doc.reselect()
            case "--ps-inverse": doc.inverseSelection()
            case "--ps-feather": if let v = arg().flatMap(Double.init) { SelectionUI.shared.options.feather = v }
            case "--ps-sel-style":
                if let v = arg() {
                    let p = v.split(separator: ":").map(String.init)
                    var o = SelectionUI.shared.options
                    switch p.first {
                    case "ratio": o.style = .fixedRatio; o.ratioW = Double(p[opt: 1] ?? "") ?? 1; o.ratioH = Double(p[opt: 2] ?? "") ?? 1
                    case "size": o.style = .fixedSize; o.fixedW = Double(p[opt: 1] ?? "") ?? 64; o.fixedH = Double(p[opt: 2] ?? "") ?? 64
                    default: o.style = .normal
                    }
                    SelectionUI.shared.options = o
                }
            case "--ps-sel-move":
                if let v = arg(), let n = numbers(v), n.count == 2 { moveOutline(dx: n[0], dy: n[1], doc: doc, session: session) }
            case "--ps-sel-nudge":
                if let v = arg(), let n = numbers(v), n.count == 2 { doc.nudgeSelection(dx: n[0], dy: n[1]) }
            case "--ps-layer-via-copy": doc.layerViaCopy()
            case "--ps-layer-via-cut": doc.layerViaCut()
            case "--ps-mask-from-selection": doc.maskFromSelection(hide: arg() == "hide")
            case "--ps-clear": doc.clearSelectedArea()
            case "--ps-fill-sel":
                if let v = arg() {
                    let p = v.split(separator: ",").map(String.init)
                    if let c = hexColor(p[0]) { doc.fillSelection(c, opacity: (Double(p[opt: 1] ?? "") ?? 100) / 100) }
                }
            case "--ps-stroke-sel":
                if let v = arg() {
                    let p = v.split(separator: ",").map(String.init)
                    if p.count >= 2, let w = Double(p[0]), let c = hexColor(p[1]) {
                        doc.strokeSelection(width: w, color: c, alignment: StrokeAlignment(rawValue: p[opt: 2] ?? "") ?? .center)
                    }
                }
            case "--ps-crop-sel": doc.cropToSelection()
            case "--ps-save-sel": if let v = arg() { doc.saveSelection(name: v) }
            case "--ps-load-sel":
                if let v = arg() {
                    let p = v.split(separator: ":").map(String.init)
                    if let s = doc.document.savedSelections.last(where: { $0.name == p[0] }) {
                        doc.loadSelection(s.id, op: SelectionOp(rawValue: p[opt: 1] ?? "") ?? .replace)
                    } else { print("ps-sel: no saved selection \(p[0])") }
                }
            case "--ps-load-layer":
                if let v = arg() {
                    let p = v.split(separator: ":").map(String.init)
                    if let l = doc.document.allLayers.last(where: { $0.name == p[0] }) {
                        doc.loadLayerAsSelection(l.id, mask: p[opt: 1] == "mask", op: .replace)
                    } else { print("ps-sel: no layer \(p[0])") }
                }
            case "--ps-quick-mask": doc.toggleQuickMask()
            case "--ps-qm-stroke":
                if let v = arg(), let n = numbers(v), n.count >= 4 { quickMaskStroke(n, black: v.hasSuffix("black"), doc: doc, session: session) }
            case "--ps-sel-undo": for _ in 0..<(arg().flatMap(Int.init) ?? 1) { doc.undo() }
            case "--ps-sel-tool": if let t = arg().flatMap(PSTool.init(rawValue:)) { session.tool = t }
            case "--ps-sel-sheet": if let s = arg().flatMap(SelectionSheet.init(rawValue:)) { SelectionUI.shared.sheet = s }
            case "--ps-sel-dump": if let v = arg() { dump(doc, to: v) }
            case "--ps-sel-wait": try? await Task.sleep(for: .seconds(arg().flatMap(Double.init) ?? 1))
            default: break
            }
            i += 1
        }
        let b = doc.selectionBounds.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "-"
        print("ps-sel:", doc.selection.map { "base:\($0.base) items:\($0.items.map { "\($0.op.rawValue):\(shapeName($0.shape))" }) invert:\($0.invert)" } ?? "none",
              "bounds:", b, "quickMask:", doc.quickMask, "saved:", doc.document.savedSelections.map(\.name))
        print("ps-history:", doc.historyLabels.suffix(12))
        if a.contains("--ps-sel-late") {       // again after later flags (--ps-keys) have run
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1300))
                print("ps-sel-late:", doc.selection.map { "items:\($0.items.count) base:\($0.base)" } ?? "none",
                      "quickMask:", doc.quickMask, "history:", doc.historyLabels.suffix(12))
            }
        }
        // let the outline trace finish before the snapshot
        _ = SelectionOutlines.shared.outline(doc: doc, scale: doc.viewScale, wait: true)
    }

    private static let selectionFlags: Set<String> = [
        "--ps-inverse", "--ps-deselect", "--ps-reselect", "--ps-layer-via-copy", "--ps-layer-via-cut", "--ps-mask-from-selection",
        "--ps-clear", "--ps-fill-sel", "--ps-stroke-sel", "--ps-crop-sel", "--ps-save-sel", "--ps-load-sel", "--ps-load-layer",
        "--ps-quick-mask", "--ps-qm-stroke", "--ps-feather",
    ]

    private static func event(_ p: CGPoint, _ doc: DocumentModel, mods: NSEvent.ModifierFlags = [], clicks: Int = 1) -> CanvasEvent {
        let k = max(doc.viewScale, 0.05)
        return CanvasEvent(point: p, viewPoint: CGPoint(x: p.x * k, y: p.y * k), modifiers: mods, clickCount: clicks)
    }

    private static func mods(_ op: String?) -> NSEvent.ModifierFlags {
        switch op {
        case "add": [.shift]
        case "subtract": [.option]
        case "intersect": [.shift, .option]
        default: []
        }
    }

    private static func marquee(_ v: String, ellipse: Bool, doc: DocumentModel, session: DocumentSession) {
        let parts = v.split(separator: ",").map(String.init)
        guard parts.count >= 4, let n = numbers(parts[0..<4].joined(separator: ",")) else { return }
        let saved = session.tool
        session.tool = ellipse ? .ellipseMarquee : .rectMarquee
        let h = MarqueeToolHandler.shared, m = mods(parts[opt: 4])
        let a = CGPoint(x: n[0], y: n[1]), b = CGPoint(x: n[0] + n[2], y: n[1] + n[3])
        h.down(event(a, doc, mods: m), doc: doc, session: session)
        for t in stride(from: 0.25, through: 1.0, by: 0.25) {
            h.drag(event(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), doc), doc: doc, session: session)
        }
        h.up(event(b, doc), doc: doc, session: session)
        session.tool = saved
    }

    private static func lasso(_ v: String, polygon: Bool, doc: DocumentModel, session: DocumentSession) {
        let parts = v.split(separator: ",").map(String.init)
        let op = parts.last.flatMap { Double($0) == nil ? $0 : nil }
        let n = parts.compactMap { Double($0) }.map { CGFloat($0) }
        guard n.count >= 6 else { return }
        let pts = stride(from: 0, to: n.count - 1, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
        let saved = session.tool
        session.tool = polygon ? .polygonLasso : .lasso
        let h = LassoToolHandler.shared, m = mods(op)
        if polygon {
            for (k, p) in pts.enumerated() {
                h.down(event(p, doc, mods: k == 0 ? m : []), doc: doc, session: session)
                h.up(event(p, doc), doc: doc, session: session)
            }
            h.down(event(pts[0], doc), doc: doc, session: session)      // click the start to close
            h.up(event(pts[0], doc), doc: doc, session: session)
        } else {
            h.down(event(pts[0], doc, mods: m), doc: doc, session: session)
            for (a, b) in zip(pts, pts.dropFirst() + [pts[0]]) {
                for t in stride(from: 0.1, through: 1.0, by: 0.1) {
                    h.drag(event(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), doc), doc: doc, session: session)
                }
            }
            h.up(event(pts[0], doc), doc: doc, session: session)
        }
        session.tool = saved
    }

    private static func moveOutline(dx: CGFloat, dy: CGFloat, doc: DocumentModel, session: DocumentSession) {
        guard let b = doc.selectionBounds else { return }
        let saved = session.tool
        session.tool = .rectMarquee
        let h = MarqueeToolHandler.shared
        // a point inside: the centre of the bounds if selected, else search a small grid
        var start = CGPoint(x: b.midX, y: b.midY)
        if !doc.selectionContains(start) {
            outer: for fy in stride(from: 0.1, through: 0.9, by: 0.1) {
                for fx in stride(from: 0.1, through: 0.9, by: 0.1) {
                    let p = CGPoint(x: b.minX + b.width * fx, y: b.minY + b.height * fy)
                    if doc.selectionContains(p) { start = p; break outer }
                }
            }
        }
        h.down(event(start, doc), doc: doc, session: session)
        h.drag(event(CGPoint(x: start.x + dx / 2, y: start.y + dy / 2), doc), doc: doc, session: session)
        h.drag(event(CGPoint(x: start.x + dx, y: start.y + dy), doc), doc: doc, session: session)
        h.up(event(CGPoint(x: start.x + dx, y: start.y + dy), doc), doc: doc, session: session)
        session.tool = saved
    }

    private static func quickMaskStroke(_ n: [CGFloat], black: Bool, doc: DocumentModel, session: DocumentSession) {
        let saved = (session.tool, session.foreground)
        session.tool = .brush
        session.foreground = black ? .black : .white
        if !doc.quickMask { doc.toggleQuickMask() }
        let h = MaskPaintToolHandler.shared
        let steps = 24
        for k in 0...steps {
            let t = CGFloat(k) / CGFloat(steps)
            let e = event(CGPoint(x: n[0] + (n[2] - n[0]) * t, y: n[1] + (n[3] - n[1]) * t), doc)
            k == 0 ? h.down(e, doc: doc, session: session) : h.drag(e, doc: doc, session: session)
            if k == steps { h.up(e, doc: doc, session: session) }
        }
        (session.tool, session.foreground) = saved
    }

    static func hexColor(_ s: String) -> RGB? {
        let h = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard h.count == 6, let v = Int(h, radix: 16) else { return nil }
        return RGB(Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
    }

    /// The selection as a grey PNG (canvas aspect, ≤1500 px), white = selected.
    private static func dump(_ doc: DocumentModel, to path: String) {
        let r = DocumentSelection.rasterSize(canvas: doc.document.size, maxEdge: 1500)
        let bmp = DocumentSelection.bitmap(doc.selection, width: r.width, height: r.height, rasters: doc.selectionRasters)
        if let cg = bmp.cgImage { try? DocumentPackage.writePNG(cg, to: URL(fileURLWithPath: path)); print("ps-sel-dump:", path, r.width, "x", r.height) }
    }
}

private extension Array {
    subscript(opt i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
