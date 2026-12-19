import AppKit
import PhotonCore
import SwiftUI

// Owner: track 3. Harness flags for Puppet Warp, Split Warp, custom shapes, linked layers and
// Layer ▸ Rasterize (run hidden: PHOTON_WINDOW_SCREEN=LG … --harness … --quit).
//
//   --t3-select A,B            select layers by name (the last is active)
//   --t3-link                  the chain button on the selection · --t3-select-linked · --t3-link-off <name> (⇧-click)
//   --t3-move dx,dy            Move-tool drag of the selection (linked layers follow)
//   --t3-active <name>        then select just that layer (after the moves)
//   --t3-rasterize <kind>      Layer ▸ Rasterize ▸ kind (type, shape, fillContent, vectorMask, smartObject, layerStyle, layer, allLayers)
//   (more in the sections below)

extension PSHarness {
    static func track3(_ a: [String], session: DocumentSession) async {
        guard let doc = session.active else { return }
        if let v = value(a, "--t3-select") {
            let names = v.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            let ids = names.compactMap { n in doc.document.allLayers.first { $0.name == n }?.id }
            doc.select(ids)
            print("t3-select:", doc.selectedLayers.map(\.name))
        }
        if a.contains("--t3-link") {
            doc.toggleLinkLayers()
            print("t3-link:", doc.document.linkGroups.map { $0.compactMap { doc.document.layer($0)?.name } }, "history:", doc.historyLabels)
        }
        if let n = value(a, "--t3-link-off"), let l = doc.document.allLayers.first(where: { $0.name == n }) {
            doc.toggleLinkEnabled(l.id)
            print("t3-link-off:", n, doc.document.layer(l.id)?.linkDisabled ?? false)
        }
        if a.contains("--t3-select-linked") {
            doc.selectLinkedLayers()
            print("t3-select-linked:", doc.selectedLayers.map(\.name))
        }
        if let v = value(a, "--t3-move") {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count == 2, let b = doc.transformBoxForSelection() {
                func ev(_ p: CGPoint) -> CanvasEvent { CanvasEvent(point: p, viewPoint: .zero, modifiers: []) }
                let c = b.center
                let was = session.autoSelect
                session.autoSelect = false
                MoveToolHandler.shared.down(ev(c), doc: doc, session: session)
                MoveToolHandler.shared.drag(ev(CGPoint(x: c.x + n[0], y: c.y + n[1])), doc: doc, session: session)
                MoveToolHandler.shared.up(ev(CGPoint(x: c.x + n[0], y: c.y + n[1])), doc: doc, session: session)
                session.autoSelect = was
                print("t3-move:", doc.document.allLayers.compactMap { l in l.content.transform.map { "\(l.name)@\(Int($0.x)),\(Int($0.y))" } })
            }
        }
        if let n = value(a, "--t3-active"), let l = doc.document.allLayers.first(where: { $0.name == n }) { doc.select([l.id]) }
        if let k = value(a, "--t3-rasterize") {
            if let kind = LayerRasterize.Kind.named(k) {
                doc.rasterize(kind)
                print("t3-rasterize:", kind.label, doc.activeLayer.map { "\($0.name) \($0.kindLabel) styles=\($0.styles.count)" } ?? "-",
                      "history:", doc.historyLabels.suffix(2))
            } else { print("t3-rasterize: unknown kind", k) }
        }
        await track3Shapes(a, session: session)
    }
}

// MARK: - Shapes

extension PSHarness {
    /// --t3-tool triangle|customShape · --t3-shape-pick <name or id> · --t3-shape-sizing unconstrained|definedProportions|definedSize
    /// --t3-triangle-radius r · --t3-shape-drag x1,y1,x2,y2[:shift|opt] (the shape tool's handler, canvas px; repeatable)
    /// --t3-define-shape <name> (Edit ▸ Define Custom Shape… from the active layer / current path; the
    /// harness keeps defined shapes in a temporary folder, never the user's presets)
    static func track3Shapes(_ a: [String], session: DocumentSession) async {
        guard let doc = session.active, a.contains(where: { $0.hasPrefix("--t3-") }) else { return }
        CustomShapeLibrary.shared = CustomShapeLibrary(folder: FileManager.default.temporaryDirectory
            .appendingPathComponent("photon-harness-shapes-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true))
        let st = CustomShapeSettings.shared
        if let t = value(a, "--t3-tool").flatMap(PSTool.init(rawValue:)) { session.tool = t }
        if let v = value(a, "--t3-shape-sizing").flatMap(CustomShapeSizing.init(rawValue:)) { st.sizing = v }
        if let v = value(a, "--t3-triangle-radius").flatMap(Double.init) { st.triangleCorner = v }
        if let n = value(a, "--t3-define-shape") {
            if let p = doc.definableShapePath, let s = DefineCustomShapeDialog.define(name: n, path: p) {
                print("t3-define-shape:", s.name, s.id, "size:", Int(s.size.width), Int(s.size.height))
            } else { print("t3-define-shape: nothing to define") }
        }
        if let k = value(a, "--t3-shape-pick") {
            if let s = CustomShapeLibrary.shared.find(k) { st.shapeID = s.id }
            print("t3-shape-pick:", st.shape.name)
        }
        let drags = values(a, "--t3-shape-drag")
        if !drags.isEmpty {
            for _ in 0..<40 where doc.viewSize.width == 0 { try? await Task.sleep(for: .milliseconds(100)) }
            ShapeToolOptionsBar.install()
        }
        for v in drags {
            let spec = v.split(separator: ":").map(String.init)
            let n = spec[0].split(separator: ",").compactMap { Double($0) }
            guard n.count == 4 else { continue }
            if !session.tool.isShapeTool { session.tool = .customShape }
            let mods: NSEvent.ModifierFlags = switch spec.count > 1 ? spec[1] : "" { case "shift": .shift; case "opt": .option; default: [] }
            let h = ShapeToolHandler.shared, m = doc.mapping
            func ev(_ x: Double, _ y: Double) -> CanvasEvent { CanvasEvent(point: CGPoint(x: x, y: y), viewPoint: m.toView(CGPoint(x: x, y: y)), modifiers: mods) }
            h.down(ev(n[0], n[1]), doc: doc, session: session)
            for t in stride(from: 0.1, through: 1.0, by: 0.1) { h.drag(ev(n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t), doc: doc, session: session) }
            h.up(ev(n[2], n[3]), doc: doc, session: session)
            if let l = doc.activeLayer, case .shape(let s) = l.content {
                let b = ShapeGeometry.canvasPath(s).bounds
                print("t3-shape-drag:", session.tool.rawValue, l.name, "live:", s.live.map(ShapeGeometry.label) ?? "none",
                      "bounds:", Int(b.minX), Int(b.minY), Int(b.width), Int(b.height))
            }
        }
    }
}
