import AppKit
import Foundation
import PhotonCore

/// Harness flags for smart filters (owner: smart filters agent), applied in this order to the
/// active layer (`--ps-select-layer` picks it):
///
///   --ps-filter kind[:k=v,k=v]       add a filter (repeatable), e.g. gaussian:radius=12
///   --ps-filter-move from,to         reorder (numbers from 1 = first applied)
///   --ps-filter-toggle n             the eye on filter n
///   --ps-filter-blending-set n:k=v   a filter's blend/opacity (e.g. 1:opacity=50%,blend=screen)
///   --ps-filter-target-mask          target the filter mask (Brush / Gradient paint it)
///   --ps-filter-paint x1,y1,x2,y2[,size]   a black Brush stroke through the tools (canvas px)
///   --ps-filter-gradient x1,y1,x2,y2 a Gradient tool drag through the tools (canvas px)
///   --ps-last-filter                 Filter ▸ Last Filter (⌃⌘F)
///   --ps-filter-dialog kind          open the filter's dialog (a new filter); --ps-filter-edit n reopens
///                                    filter n's; --ps-filter-blending n opens its Blending Options
///   --ps-filter-dialog-set k=v       change the open dialog's values (repeatable)
///   --ps-filter-dialog-zoom <pct>    the dialog's preview zoom
///   --ps-filter-ok | --ps-filter-cancel   close the dialog
///   --snapshot out.png               with a dialog open, also writes out.filter.png
extension PSHarness {
    static func smartFilters(_ a: [String], session: DocumentSession) async {
        let flags = a.filter { $0.hasPrefix("--ps-filter") || $0 == "--ps-last-filter" }
        guard !flags.isEmpty, let doc = session.active else { return }
        for spec in values(a, "--ps-filter") {
            let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
            guard let k = SmartFilterKind.named(parts[0]) else { print("ps-filter: unknown kind", parts[0]); continue }
            do {
                let f = try SmartFilterParams.apply(parts.count > 1 ? try SmartFilterParams.pairs([parts[1]]) : [], to: SmartFilter(k))
                doc.addSmartFilter(f)
            } catch { print("ps-filter:", error) }
        }
        guard let id = doc.activeLayerID else { return }
        if let mv = value(a, "--ps-filter-move") {
            let n = mv.split(separator: ",").compactMap { Int($0) }
            if n.count == 2 { doc.moveSmartFilter(id, from: n[0] - 1, to: n[1] - 1) }
        }
        for t in values(a, "--ps-filter-toggle") { if let n = Int(t) { doc.toggleSmartFilter(id, at: n - 1) } }
        for spec in values(a, "--ps-filter-blending-set") {
            let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let n = Int(parts[0]), let l = doc.document.layer(id), l.filters.indices.contains(n - 1),
                  let f = try? SmartFilterParams.apply(try SmartFilterParams.pairs([parts[1]]), to: l.filters[n - 1]) else { continue }
            doc.replaceSmartFilter(id, at: n - 1, with: f, label: "Edit Filter Blending Options")
        }
        if a.contains("--ps-filter-target-mask") { doc.targetFilterMask(id) }
        for spec in values(a, "--ps-filter-paint") {
            let n = spec.split(separator: ",").compactMap { Double($0) }
            guard n.count >= 4 else { continue }
            session.tool = .brush
            session.foreground = .black
            if n.count > 4 { session.brushSize = n[4] }
            session.brushHardness = 0
            drag(from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3]), doc: doc, session: session)
        }
        if let spec = value(a, "--ps-filter-gradient") {
            let n = spec.split(separator: ",").compactMap { Double($0) }
            if n.count == 4 {
                session.tool = .gradient
                session.foreground = .black; session.background = .white
                drag(from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3]), doc: doc, session: session)
            }
        }
        if a.contains("--ps-last-filter") { doc.applyLastFilter() }

        if let k = value(a, "--ps-filter-dialog").flatMap(SmartFilterKind.named) { SmartFilterDialog.open(k, in: doc) }
        if let n = value(a, "--ps-filter-edit").flatMap(Int.init) { SmartFilterDialog.edit(layer: id, index: n - 1, in: doc) }
        if let n = value(a, "--ps-filter-blending").flatMap(Int.init) { SmartFilterDialog.blending(layer: id, index: n - 1, in: doc) }
        if let dlg = SmartFilterDialog.current {
            await lensCorrection(a, dialog: dlg, session: session)   // --ps-lens-* (LensCorrectionHarness.swift)
            let sets = values(a, "--ps-filter-dialog-set")
            if !sets.isEmpty, let f = try? SmartFilterParams.apply(try SmartFilterParams.pairs(sets), to: dlg.state.filter) {
                dlg.state.filter = f
                dlg.apply()
            }
            if let z = value(a, "--ps-filter-dialog-zoom").flatMap(Double.init) { dlg.state.zoom = z / 100 }
            for _ in 0..<40 where dlg.state.image == nil || dlg.state.busy { try? await Task.sleep(for: .milliseconds(150)) }   // the preview square renders
            print("ps-filter-dialog:", dlg.panel.title, "values:", dlg.state.filter.summary, "zoom:", Int(dlg.state.zoom * 100),
                  "preview:", dlg.state.image.map { "\($0.width)x\($0.height)" } ?? "none",
                  "screen:", dlg.panel.screen?.localizedName ?? "?")
            if let out = value(a, "--snapshot") {
                let url = URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("filter.png")
                dlg.snapshot(to: url)
                print("ps-filter-dialog snapshot:", url.path)
            }
            if a.contains("--ps-filter-ok") { dlg.commit() } else if a.contains("--ps-filter-cancel") { dlg.cancel() }
        }
        if let l = doc.document.layer(id) {
            print("ps-filters:", l.name, l.filters.enumerated().map { "\($0.offset + 1). \($0.element.kind.label)\($0.element.enabled ? "" : " (off)") [\($0.element.summary)] \($0.element.blend.rawValue) \(Int(($0.element.opacity * 100).rounded()))%" },
                  "mask:", l.filterMask.map { "items \($0.mask.items.count) base \($0.mask.base) enabled \($0.enabled)" } ?? "none",
                  "targetsFilterMask:", doc.targetsFilterMask, "last:", SmartFilterUI.shared.last?.kind.label ?? "-",
                  "history:", doc.historyLabels)
        }
    }

    /// A pointer drag through the active tool's handler, as the canvas would send it.
    private static func drag(from a: CGPoint, to b: CGPoint, doc: DocumentModel, session: DocumentSession) {
        guard let h = CanvasTools.handler(for: session.tool, doc: doc) else { return }
        let steps = 24
        func ev(_ t: CGFloat) -> CanvasEvent {
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            return CanvasEvent(point: p, viewPoint: CGPoint(x: p.x * 4, y: p.y * 4), modifiers: [])
        }
        h.down(ev(0), doc: doc, session: session)
        for i in 1...steps { h.drag(ev(CGFloat(i) / CGFloat(steps)), doc: doc, session: session) }
        h.up(ev(1), doc: doc, session: session)
    }
}
