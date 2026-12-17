import AppKit
import PhotonCore

extension SelectAndMaskModel {
    /// True while a refinement is computing or queued.
    var isRefining: Bool { running || pendingRefine }

    /// Waits until the picture is loaded and the last refinement has landed.
    func settle(timeout: Double = 120) async {
        let t0 = Date()
        while Date().timeIntervalSince(t0) < timeout, !loaded || isRefining || busy != nil {
            try? await Task.sleep(for: .milliseconds(30))
        }
        try? await Task.sleep(for: .milliseconds(60))
    }
}

extension PSHarness {
    /// Select and Mask flags, run in the order given (coordinates in canvas px):
    ///   --sm-open                     Select ▸ Select and Mask… on the selection
    ///   --sm-open-mask                Properties ▸ Select and Mask… on the active layer's mask
    ///   --sm-view onionSkin|marchingAnts|overlay|onBlack|onWhite|blackWhite|onLayers   (or its key letter)
    ///   --sm-set k=v,…                radius smart smooth feather contrast shift decontaminate amount output opacity
    ///   --sm-tool quickSelection|refineEdge|brush|objectSelection|lasso|hand|zoom
    ///   --sm-size <px>                brush size
    ///   --sm-stroke x1,y1,x2,y2,…[,subtract]   a stroke with the current tool (object selection: the first and last points)
    ///   --sm-subject                  the options bar's Select Subject
    ///   --sm-keys f,x,j,…             keys through the workspace's key handling
    ///   --sm-zoom <percent>[,x,y]|fit   (x,y: the canvas point to centre)
    ///   --sm-snapshot <file>          the window as it is now (like --snapshot)
    ///   --sm-matte-png <file>         the refined matte (work size) as a grey PNG
    ///   --sm-ok  --sm-cancel
    static func selectAndMask(_ a: [String], session: DocumentSession) async {
        var i = 0
        while i < a.count {
            let flag = a[i], arg = i + 1 < a.count ? a[i + 1] : ""
            i += 1
            guard flag.hasPrefix("--sm-") else { continue }
            if flag == "--sm-open" || flag == "--sm-open-mask" {
                guard let doc = session.active else { print("sm: no document"); continue }
                let t0 = Date()
                SelectAndMask.open(doc, maskOf: flag == "--sm-open-mask" ? doc.activeLayerID : nil)
                try? await Task.sleep(for: .milliseconds(100))
                await SelectAndMask.shared.model?.settle()
                if let m = SelectAndMask.shared.model {
                    print("sm: open \(m.target == .selection ? "selection" : "mask") \(m.width)x\(m.height) in \(ms(t0)) selected:", m.result.selectedCount)
                }
                continue
            }
            guard let m = SelectAndMask.shared.model else { print("sm: \(flag) with the workspace closed"); continue }
            let parts = arg.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            let nums = parts.compactMap { Double($0) }
            switch flag {
            case "--sm-view":
                if let v = SMViewMode(rawValue: arg) ?? SMViewMode.allCases.first(where: { String($0.key) == arg.lowercased() }) { m.view = v }
                else { print("sm: unknown view", arg) }
            case "--sm-set":
                for p in parts {
                    let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
                    guard kv.count == 2 else { continue }
                    let v = Double(kv[1].replacingOccurrences(of: "%", with: "").replacingOccurrences(of: "px", with: "")) ?? 0
                    let on = ["on", "true", "yes", "1"].contains(kv[1].lowercased())
                    switch kv[0].lowercased() {
                    case "radius": m.settings.radius = v
                    case "smart": m.settings.smartRadius = on
                    case "smooth": m.settings.smooth = v
                    case "feather": m.settings.feather = v
                    case "contrast": m.settings.contrast = v
                    case "shift": m.settings.shiftEdge = v
                    case "decontaminate": m.settings.decontaminate = on
                    case "amount": m.settings.decontaminateAmount = v
                    case "output": if let o = RefineOutput(rawValue: kv[1]) { m.settings.output = o } else { print("sm: unknown output", kv[1]) }
                    case "opacity": m.amounts[m.view] = v; m.refreshPreview()
                    case "showedge": m.showEdge = on
                    case "original": m.showOriginal = on
                    default: print("sm: unknown setting", kv[0])
                    }
                }
                let t0 = Date()
                await m.settle()
                print("sm: set \(arg) refined in \(ms(t0)) selected:", m.result.selectedCount, "output:", m.settings.output.rawValue)
            case "--sm-tool":
                if let t = SMTool(rawValue: arg) { m.tool = t } else { print("sm: unknown tool", arg) }
            case "--sm-size":
                if let v = nums.first { m.brushSize = v }
            case "--sm-stroke":
                let pts = stride(from: 0, to: nums.count - 1, by: 2).map { CGPoint(x: nums[$0], y: nums[$0 + 1]) }
                guard let first = pts.first, let last = pts.last else { continue }
                let sub = parts.contains("subtract")
                let t0 = Date()
                switch m.tool {
                case .quickSelection:
                    for _ in 0..<200 where !m.quickReady { try? await Task.sleep(for: .milliseconds(30)) }
                    m.quickBegan(at: first, subtract: sub)
                    for p in dense(pts) { m.quickDragged(to: p, subtract: sub) }
                    m.quickEnded(subtract: sub)
                case .brush, .refineEdge:
                    m.brushBegan(at: first, subtract: sub)
                    for p in dense(pts) { m.brushDragged(to: p, subtract: sub) }
                    m.brushEnded()
                case .lasso:
                    m.liveStroke = dense(pts)
                    m.lassoEnded(subtract: sub)
                case .objectSelection:
                    m.objectSelect(CGRect(x: min(first.x, last.x), y: min(first.y, last.y), width: abs(last.x - first.x), height: abs(last.y - first.y)), subtract: sub)
                case .hand, .zoom:
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
                await m.settle()
                print("sm: \(m.tool.rawValue) stroke in \(ms(t0)) selected:", m.result.selectedCount)
            case "--sm-subject":
                let t0 = Date()
                m.selectSubject()
                await m.settle()
                print("sm: subject in \(ms(t0)) selected:", m.result.selectedCount)
            case "--sm-keys":
                guard let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { continue }
                for k in parts {
                    let (code, chars): (UInt16, String) = switch k {
                    case "return": (36, "\r")
                    case "escape": (53, "\u{1b}")
                    default: (0, k)
                    }
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: w.windowNumber, context: nil, characters: chars,
                                                    charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                            _ = SelectAndMask.handleKey(e, down: type == .keyDown)
                        }
                    }
                }
                print("sm: keys \(arg) → view \(m.view.rawValue) original \(m.showOriginal) edge \(m.showEdge) tool \(m.tool.rawValue)")
            case "--sm-zoom":
                if arg == "fit" { m.fit() } else if let z = nums.first {
                    m.setZoom(z / 100 / PSView.backing)
                    if nums.count >= 3 {           // centred on a canvas point
                        let c = m.canvasSize, sc = m.scale
                        m.pan = CGSize(width: (c.width / 2 - nums[1]) * sc, height: (c.height / 2 - nums[2]) * sc)
                    }
                }
            case "--sm-snapshot":
                try? await Task.sleep(for: .milliseconds(400))
                snapshot(to: URL(fileURLWithPath: arg))
                print("sm: snapshot", arg)
            case "--sm-matte-png":
                if let cg = m.result.cgImage() { try? DocumentPackage.writePNG(cg, to: URL(fileURLWithPath: arg)) }
            case "--sm-ok":
                let t0 = Date()
                let doc = m.doc
                m.commit()
                for _ in 0..<6000 where SelectAndMask.isOpen && (m.busy != nil || m.progress != nil) { try? await Task.sleep(for: .milliseconds(20)) }
                let l = doc.activeLayer
                print("sm: ok \(m.settings.output.rawValue) in \(ms(t0)) open:", SelectAndMask.isOpen,
                      "selection:", doc.selection != nil, "active:", l?.name ?? "-", "mask:", l?.mask.map { "\($0.mask.items.count) items" } ?? "none",
                      "history:", doc.historyLabels.last ?? "")
            case "--sm-cancel":
                m.cancel()
            default:
                print("sm: unknown flag", flag)
            }
        }
    }

    /// Points every few px along a polyline (a mouse drag sends many).
    private static func dense(_ pts: [CGPoint]) -> [CGPoint] {
        guard pts.count > 1 else { return pts }
        var out: [CGPoint] = [pts[0]]
        for (a, b) in zip(pts, pts.dropFirst()) {
            let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 4))
            for j in 1...n { let t = Double(j) / Double(n); out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
        }
        return out
    }

    private static func ms(_ t0: Date) -> String { "\(Int(Date().timeIntervalSince(t0) * 1000)) ms" }
}
