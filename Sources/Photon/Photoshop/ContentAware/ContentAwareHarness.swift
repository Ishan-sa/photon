import AppKit
import PhotonCore

// Owner: content-aware agent. Harness flags, run in the order given (canvas px):
//   --ca-fill-open                 Edit ▸ Content-Aware Fill… on the selection (waits for the preview)
//   --ca-set k=v,…                 sampling=auto|rectangular|custom color=none|default|high|veryHigh
//                                  rotation=none|low|medium|high|full scale=on mirror=on output=newLayer|currentLayer|duplicateLayer engine=<id>
//   --ca-brush <px>                Sampling Brush size
//   --ca-sample x1,y1,x2,y2,…      a Sampling Brush stroke (adds);  --ca-sample-sub …  (subtracts)
//   --ca-snapshot <file>           the window as it is now (like --snapshot)
//   --ca-ok  --ca-cancel           apply / close the workspace
//   --ca-fill-quick                Edit ▸ Fill ▸ Content-Aware
//   --ca-lasso x1,y1,…             draw around an area with the Patch tool (a selection)
//   --ca-patch-opt k=v,…           mode=source|destination ca=on structure=1…7 color=0…10 diffusion=1…7
//   --ca-patch dx,dy               drag the selection with the Patch tool
//   --ca-move-opt k=v,…            mode=move|extend structure=1…7 color=0…10
//   --ca-move dx,dy                drag the selection with Content-Aware Move
//   --ca-redeye-opt size=50,darken=50   --ca-redeye x,y   (a click with the Red Eye tool)
//   --ca-scale-begin               Edit ▸ Content-Aware Scale on the active layer
//   --ca-scale w%,h%               the target size (percent);  --ca-scale-rect x,y,w,h  (canvas px)
//   --ca-scale-drag hx,hy,x,y      drag the handle at hx,hy to x,y
//   --ca-scale-protect none|skin|selection|<saved selection name>
//   --ca-scale-commit  --ca-scale-cancel
//   --ca-tool patch|contentAwareMove|redEye
extension PSHarness {
    static func contentAware(_ a: [String], session: DocumentSession) async {
        guard a.contains(where: { $0.hasPrefix("--ca-") }) else { return }
        ContentAwareToolOptions.install()
        var i = 0
        while i < a.count {
            let flag = a[i], arg = i + 1 < a.count ? a[i + 1] : ""
            i += 1
            guard flag.hasPrefix("--ca-") else { continue }
            guard let doc = session.active else { print("ca: no document"); continue }
            let nums = arg.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.map { CGFloat($0) }
            let pairs = arg.split(separator: ",").compactMap { p -> (String, String)? in
                let kv = p.split(separator: "=", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
                return kv.count == 2 ? (kv[0].lowercased(), kv[1]) : nil
            }
            let t0 = Date()
            switch flag {
            case "--ca-fill-open":
                ContentAwareFillWorkspace.open(doc)
                await settle()
                if let m = ContentAwareFillWorkspace.shared.model {
                    print("ca: workspace open in \(ms(t0)) box:", m.overlayBox.integral, "sampling px:", sampled(m), "error:", m.error ?? "-")
                }
            case "--ca-set":
                guard let m = ContentAwareFillWorkspace.shared.model else { print("ca: --ca-set with the workspace closed"); continue }
                var s = m.settings
                for (k, v) in pairs {
                    let on = ["on", "true", "yes", "1"].contains(v.lowercased())
                    switch k {
                    case "sampling": s.sampling = .init(rawValue: v) ?? s.sampling
                    case "color": s.colorAdaptation = .init(rawValue: v) ?? s.colorAdaptation
                    case "rotation": s.rotation = .init(rawValue: v) ?? s.rotation
                    case "scale": s.scale = on
                    case "mirror": s.mirror = on
                    case "output": s.output = .init(rawValue: v) ?? s.output
                    case "engine": s.engine = v
                    default: print("ca: unknown setting", k)
                    }
                }
                m.settings = s
                await settle()
                print("ca: settings", s.sampling.rawValue, s.colorAdaptation.rawValue, s.rotation.rawValue, "scale:", s.scale, "mirror:", s.mirror,
                      "output:", s.output.rawValue, "in \(ms(t0)), sampling px:", sampled(m))
            case "--ca-brush":
                if let v = nums.first { ContentAwareFillWorkspace.shared.model?.brushSize = Double(v) }
            case "--ca-sample", "--ca-sample-sub":
                guard let m = ContentAwareFillWorkspace.shared.model, nums.count >= 2 else { continue }
                let pts = stride(from: 0, to: nums.count - 1, by: 2).map { CGPoint(x: nums[$0], y: nums[$0 + 1]) }
                let sub = flag.hasSuffix("sub")
                m.subtract = sub
                m.strokeBegan(at: pts[0], option: false)
                for p in pts.dropFirst() { m.strokeMoved(to: p) }
                m.strokeEnded()
                m.subtract = false
                await settle()
                print("ca: sampling stroke (\(sub ? "subtract" : "add")) in \(ms(t0)), sampling px:", sampled(m))
            case "--ca-snapshot":
                try? await Task.sleep(for: .milliseconds(400))
                snapshot(to: URL(fileURLWithPath: arg))
                print("ca: snapshot", arg)
            case "--ca-ok":
                ContentAwareFillWorkspace.shared.model?.apply()
                await ContentAwareActions.waitUntilIdle()
                report("fill", doc, t0)
            case "--ca-cancel":
                ContentAwareFillWorkspace.close()
            case "--ca-fill-quick":
                ContentAwareFillWorkspace.quickFill(doc)
                await ContentAwareActions.waitUntilIdle()
                report("fill (Edit ▸ Fill)", doc, t0)
            case "--ca-tool":
                if let t = PSTool(rawValue: arg) { session.tool = t }
            case "--ca-lasso":
                guard nums.count >= 6 else { continue }
                let saved = session.tool
                if ![.patch, .contentAwareMove].contains(session.tool) { session.tool = .patch }
                let h = ContentAwareToolHandler.shared
                let pts = stride(from: 0, to: nums.count - 1, by: 2).map { CGPoint(x: nums[$0], y: nums[$0 + 1]) }
                if doc.selection != nil { doc.setSelection(nil, label: "Deselect") }
                for (k, p) in pts.enumerated() {
                    let e = CanvasEvent(point: p, viewPoint: p, modifiers: [])
                    k == 0 ? h.down(e, doc: doc, session: session) : h.drag(e, doc: doc, session: session)
                }
                h.up(CanvasEvent(point: pts.last!, viewPoint: pts.last!, modifiers: []), doc: doc, session: session)
                session.tool = saved
                print("ca: lasso selection", doc.selectionBounds.map { "\($0.integral)" } ?? "none")
            case "--ca-patch-opt":
                var o = ContentAwareUI.shared.patch
                for (k, v) in pairs {
                    switch k {
                    case "mode": o.mode = .init(rawValue: v) ?? o.mode
                    case "ca", "contentaware": o.contentAware = ["on", "true", "yes", "1"].contains(v.lowercased())
                    case "structure": o.structure = Int(v) ?? o.structure
                    case "color": o.color = Int(v) ?? o.color
                    case "diffusion": o.diffusion = Int(v) ?? o.diffusion
                    default: print("ca: unknown patch option", k)
                    }
                }
                ContentAwareUI.shared.patch = o
            case "--ca-move-opt":
                var o = ContentAwareUI.shared.move
                for (k, v) in pairs {
                    switch k {
                    case "mode": o.mode = .init(rawValue: v) ?? o.mode
                    case "structure": o.structure = Int(v) ?? o.structure
                    case "color": o.color = Int(v) ?? o.color
                    default: print("ca: unknown move option", k)
                    }
                }
                ContentAwareUI.shared.move = o
            case "--ca-patch", "--ca-move":
                guard nums.count >= 2, let b = doc.selectionBounds else { print("ca: \(flag) needs a selection and dx,dy"); continue }
                let saved = session.tool
                session.tool = flag == "--ca-patch" ? .patch : .contentAwareMove
                let h = ContentAwareToolHandler.shared
                let start = CGPoint(x: b.midX, y: b.midY)
                // grab inside the outline (the centre may be outside for odd shapes)
                let grab = doc.selectionContains(start) ? start : CGPoint(x: b.minX + b.width * 0.5, y: b.minY + b.height * 0.55)
                h.down(CanvasEvent(point: grab, viewPoint: grab, modifiers: []), doc: doc, session: session)
                for k in 1...8 {
                    let p = CGPoint(x: grab.x + nums[0] * CGFloat(k) / 8, y: grab.y + nums[1] * CGFloat(k) / 8)
                    h.drag(CanvasEvent(point: p, viewPoint: p, modifiers: []), doc: doc, session: session)
                }
                let end = CGPoint(x: grab.x + nums[0], y: grab.y + nums[1])
                h.up(CanvasEvent(point: end, viewPoint: end, modifiers: []), doc: doc, session: session)
                await ContentAwareActions.waitUntilIdle()
                session.tool = saved
                report(flag == "--ca-patch" ? "patch" : "move", doc, t0)
            case "--ca-redeye-opt":
                for (k, v) in pairs {
                    if k == "size", let n = Double(v) { ContentAwareUI.shared.pupilSize = n }
                    if k == "darken", let n = Double(v) { ContentAwareUI.shared.darken = n }
                }
            case "--ca-redeye":
                guard nums.count >= 2 else { continue }
                let saved = session.tool
                session.tool = .redEye
                let p = CGPoint(x: nums[0], y: nums[1])
                ContentAwareToolHandler.shared.down(CanvasEvent(point: p, viewPoint: p, modifiers: []), doc: doc, session: session)
                ContentAwareToolHandler.shared.up(CanvasEvent(point: p, viewPoint: p, modifiers: []), doc: doc, session: session)
                await ContentAwareActions.waitUntilIdle()
                session.tool = saved
                report("red eye", doc, t0)
            case "--ca-scale-begin":
                ContentAwareScaleMode.begin(doc)
                if let s = ContentAwareScaleMode.shared.session { print("ca: scale begins, layer bounds", s.source) }
            case "--ca-scale":
                guard let s = ContentAwareScaleMode.shared.session, nums.count >= 2 else { continue }
                s.widthPercent = Double(nums[0]); s.heightPercent = Double(nums[1])
                await scaleSettle()
                print("ca: scale target", s.target, "preview:", s.preview.map { "\($0.width)x\($0.height)" } ?? "-", "in \(ms(t0))")
            case "--ca-scale-rect":
                guard let s = ContentAwareScaleMode.shared.session, nums.count >= 4 else { continue }
                s.target = CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
                s.schedulePreview()
                await scaleSettle()
                print("ca: scale target", s.target, "in \(ms(t0))")
            case "--ca-scale-drag":
                guard ContentAwareScaleMode.shared.session != nil, nums.count >= 4 else { continue }
                let h = ContentAwareScaleHandler.shared
                let a = CGPoint(x: nums[0], y: nums[1]), b = CGPoint(x: nums[2], y: nums[3])
                h.down(CanvasEvent(point: a, viewPoint: a, modifiers: []), doc: doc, session: session)
                h.drag(CanvasEvent(point: b, viewPoint: b, modifiers: []), doc: doc, session: session)
                h.up(CanvasEvent(point: b, viewPoint: b, modifiers: []), doc: doc, session: session)
                await scaleSettle()
                print("ca: scale target", ContentAwareScaleMode.shared.session?.target ?? .zero, "in \(ms(t0))")
            case "--ca-scale-protect":
                guard let s = ContentAwareScaleMode.shared.session else { continue }
                switch arg.lowercased() {
                case "none": s.protect = .none
                case "skin": s.protect = .skin
                case "selection": s.protect = .current
                default:
                    if let saved = doc.document.savedSelections.first(where: { $0.name == arg }) { s.protect = .saved(saved.id) }
                    else { print("ca: no saved selection", arg) }
                }
                await scaleSettle()
            case "--ca-scale-commit":
                ContentAwareScaleMode.commit()
                while ContentAwareScaleMode.shared.session != nil { try? await Task.sleep(for: .milliseconds(50)) }
                try? await Task.sleep(for: .milliseconds(100))
                report("content-aware scale", doc, t0)
            case "--ca-scale-cancel":
                ContentAwareScaleMode.cancel()
            default:
                print("ca: unknown flag", flag)
            }
        }
    }

    /// Waits for the workspace's preview (and loading) to finish.
    private static func settle(timeout: Double = 300) async {
        let t0 = Date()
        try? await Task.sleep(for: .milliseconds(80))
        while Date().timeIntervalSince(t0) < timeout, let m = ContentAwareFillWorkspace.shared.model, m.busy != nil || m.previewing {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func scaleSettle(timeout: Double = 300) async {
        let t0 = Date()
        try? await Task.sleep(for: .milliseconds(60))
        while Date().timeIntervalSince(t0) < timeout, let s = ContentAwareScaleMode.shared.session, s.previewing {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func sampled(_ m: CAFModel) -> Int {
        guard let ov = m.samplingOverlay else { return 0 }
        return CAImage(cgImage: ov).alpha.filter { $0 > 0.5 }.count
    }

    private static func report(_ what: String, _ doc: DocumentModel, _ t0: Date) {
        let active = doc.activeLayer
        var detail = ""
        if let l = active, case .adjustment(.retouch(let r)) = l.content { detail = "fills: \(r.fills.map(\.engine))" }
        if let l = active, l.mask != nil { detail += " masked" }
        print("ca: \(what) in \(ms(t0)) active:", active.map { "\($0.name)[\($0.kindLabel)]" } ?? "-", detail,
              "history:", doc.historyLabels.suffix(3), ContentAwareUI.shared.lastMessage ?? "")
    }

    private static func ms(_ t0: Date) -> String { "\(Int(Date().timeIntervalSince(t0) * 1000)) ms" }
}
