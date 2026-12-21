import AppKit
import Foundation
import PhotonCore

/// Harness flags for Liquify (owner: Liquify agent), applied in this order to the active layer:
///
///   --ps-liquify                     Filter ▸ Liquify… (a new Liquify); --ps-liquify-edit n reopens filter n
///   --ps-liquify-brush k=v,…         size, density, pressure, rate, pin (on/off)
///   --ps-liquify-stroke tool:x1,y1,x2,y2[,ticks]   a stroke through the workspace's pointer calls
///                                    (document px; repeatable; tool by name or key; ticks: held still)
///   --ps-liquify-mask all|none|invert
///   --ps-liquify-reconstruct <pct>   --ps-liquify-restore   --ps-liquify-undo
///   --ps-liquify-view mesh,mask,backdrop,noimage   --ps-liquify-zoom fit|<pct>   --ps-liquify-tool <name>
///   --snapshot out.png               with the workspace open, also writes out.liquify.png
///   --ps-liquify-ok | --ps-liquify-cancel
///   --ps-liquify-keys "shift+cmd+x;s;…"   real key events, first (⇧⌘X opens it; then tool keys, ⌘Z…)
///   Face-Aware Liquify, Mask / Load Mesh / View options, the suite: see LiquifyFaceHarness.swift
extension PSHarness {
    static func liquify(_ a: [String], session: DocumentSession) async {
        guard a.contains(where: { $0.hasPrefix("--ps-liquify") }), let doc = session.active else { return }
        if a.contains("--ps-liquify") { LiquifyWorkspace.open(in: doc) }
        if let n = value(a, "--ps-liquify-edit").flatMap(Int.init), let id = doc.activeLayerID {
            LiquifyWorkspace.edit(layer: id, index: n - 1, in: doc)
        }
        if let spec = value(a, "--ps-liquify-keys") {
            for k in spec.split(separator: ";").map(String.init) {
                await press(k)
                try? await Task.sleep(for: .milliseconds(150))
                let m = LiquifyWorkspace.current?.model
                print("ps-liquify-key:", k, "→ open:", LiquifyWorkspace.isOpen, "tool:", m?.tool.rawValue ?? "-",
                      "brush:", m.map { Int($0.brush.size) } ?? 0, "undo:", m?.canUndo ?? false, "mesh:", m?.mesh.summary ?? "-",
                      "doc tool:", session.tool.rawValue, "history:", doc.historyLabels)
            }
        }
        guard let w = LiquifyWorkspace.current else { report(doc); return }
        let m = w.model
        for _ in 0..<100 where !m.loaded { try? await Task.sleep(for: .milliseconds(100)) }
        for spec in values(a, "--ps-liquify-brush") {
            for kv in spec.split(separator: ",") {
                let p = kv.split(separator: "=").map(String.init)
                guard p.count == 2 else { continue }
                let v = Double(p[1]) ?? (p[1] == "on" ? 1 : 0)
                switch p[0] {
                case "size": m.brush.size = v
                case "density": m.brush.density = v
                case "pressure": m.brush.pressure = v
                case "rate": m.brush.rate = v
                case "pin": m.brush.pinEdges = v >= 0.5
                default: print("ps-liquify-brush: unknown", p[0])
                }
            }
        }
        for spec in values(a, "--ps-liquify-stroke") {
            let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let t = LiquifyTool.named(parts[0]) else { print("ps-liquify-stroke: tool:x1,y1,x2,y2"); continue }
            let n = parts[1].split(separator: ",").compactMap { Double($0) }
            guard n.count >= 2 else { continue }
            m.tool = t
            let a = CGPoint(x: n[0], y: n[1]), b = n.count >= 4 ? CGPoint(x: n[2], y: n[3]) : a
            let steps = 16
            let pts = (0...steps).map { i in CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / CGFloat(steps), y: a.y + (b.y - a.y) * CGFloat(i) / CGFloat(steps)) }
            m.stroke(pts, ticks: n.count >= 5 ? Int(n[4]) : 0)
        }
        switch value(a, "--ps-liquify-mask") {
        case "all"?: m.maskAll()
        case "none"?: m.maskNone()
        case "invert"?: m.maskInvert()
        default: break
        }
        if let r = value(a, "--ps-liquify-reconstruct").flatMap(Double.init) { m.reconstructAmount = r; m.reconstruct() }
        if a.contains("--ps-liquify-restore") { m.restoreAll() }
        for _ in a.filter({ $0 == "--ps-liquify-undo" }) { m.undo() }
        if let v = value(a, "--ps-liquify-view") {
            let o = Set(v.split(separator: ",").map(String.init))
            m.showMesh = o.contains("mesh"); m.showMask = o.contains("mask") || !o.contains("nomask")
            m.showBackdrop = o.contains("backdrop"); m.showImage = !o.contains("noimage")
        }
        if let t = value(a, "--ps-liquify-tool").flatMap(LiquifyTool.named) { m.tool = t }
        await liquifyOptions(a, w)                                       // LiquifyFaceHarness.swift
        try? await Task.sleep(for: .milliseconds(300))                  // let the window lay out
        switch value(a, "--ps-liquify-zoom") {
        case "fit"?: m.fit()
        case let z?: if let pct = Double(z) { m.setZoom(pct / 100 / PSView.backing) }
        case nil: break
        }
        if let h = values(a, "--ps-liquify-stroke").last?.split(separator: ":").last?.split(separator: ",").compactMap({ Double($0) }), h.count >= 2 {
            m.hover = CGPoint(x: h.count >= 4 ? h[2] : h[0], y: h.count >= 4 ? h[3] : h[1])   // the brush outline where the stroke ended
        }
        await liquifyFaceHover(a, w)
        for _ in 0..<100 where !m.settled { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(200))
        print("ps-liquify:", w.panel.title, "screen:", w.panel.screen?.localizedName ?? "?", "frame:", w.panel.frame,
              "mesh:", m.mesh.summary, "faces:", m.faceCount, "tool:", m.tool.rawValue, "brush:", Int(m.brush.size), "undo:", m.canUndo,
              "preview:", m.rendered.map { "\($0.width)x\($0.height)" } ?? "none")
        if let out = value(a, "--snapshot") {
            let url = URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("liquify.png")
            w.snapshot(to: url)
            print("ps-liquify snapshot:", url.path)
        }
        if a.contains("--ps-liquify-ok") { w.commit() } else if a.contains("--ps-liquify-cancel") { w.cancel() } else { return }
        try? await Task.sleep(for: .milliseconds(100))
        report(doc)
    }

    private static func report(_ doc: DocumentModel) {
        guard let l = doc.activeLayer else { return }
        print("ps-liquify layer:", l.name, "filters:", l.filters.map { "\($0.kind.label) [\($0.summary)]" },
              "open:", LiquifyWorkspace.isOpen, "history:", doc.historyLabels)
    }
}
