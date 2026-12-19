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
    }
}
