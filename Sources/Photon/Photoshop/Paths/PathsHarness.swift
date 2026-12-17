import AppKit
import PhotonCore
import SwiftUI

// Owner: paths agent. Harness flags for paths and vector masks, applied in this order:
//
//   --ps-pen "x,y;x,y,ox,oy;…[;close]"   a component in canvas px (x,y,ox,oy: smooth, out handle at ox,oy)
//                                        (repeatable; into the targeted path)
//   --ps-path-op combine|subtract|intersect|exclude   operation for the following --ps-pen components
//   --ps-save-path <name>                  Save Path
//   --ps-vector-mask reveal|hide|path      Layer ▸ Vector Mask
//   --ps-target-vector-mask                the Pen tools edit the active layer's vector mask
//   --ps-path-to-selection  --ps-work-path-from-selection  --ps-fill-path  --ps-stroke-path
//   --ps-rasterize-vector-mask  --ps-delete-vector-mask
//   --ps-path-selection                    Path Selection with every component selected
//   --ps-direct-select all|<subpath>       Direct Selection with those anchors selected (handles show)
//   --ps-pen-hover x,y                     the Pen with the pointer here (rubber band)
//   --ps-expand-paths                      unfold the Paths panel in the dock
extension PSHarness {
    static func paths(_ a: [String], session: DocumentSession) async {
        PathTools.registerOptions()
        guard let doc = session.active else { return }
        let st = doc.pathState
        for (i, arg) in a.enumerated() where i + 1 < a.count {
            let v = a[i + 1]
            switch arg {
            case "--ps-path-op":
                if let op = PathOperation(rawValue: v) { PathOptions.shared.operation = op }
            case "--ps-pen":
                var parts = v.split(separator: ";").map(String.init)
                let closed = parts.last == "close"
                if closed { parts.removeLast() }
                let nodes: [PathNode] = parts.compactMap { s in
                    let n = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                    guard n.count >= 2 else { return nil }
                    let p = CGPoint(x: n[0], y: n[1])
                    guard n.count >= 4 else { return PathNode(p) }
                    let o = CGPoint(x: n[2], y: n[3])
                    return PathNode(p, in: CGPoint(x: 2 * p.x - o.x, y: 2 * p.y - o.y), out: o, kind: .smooth)
                }
                guard !nodes.isEmpty else { continue }
                var index = 0
                doc.editTargetPath(label: "Add Anchor Point") { p in
                    p.subpaths.append(.init(nodes: nodes, closed: closed, operation: p.subpaths.isEmpty ? .combine : PathOptions.shared.operation))
                    index = p.subpaths.count - 1
                }
                st.drawing = closed ? nil : index
                session.tool = .pen
            case "--ps-save-path":
                doc.saveWorkPath(name: v)
            case "--ps-vector-mask":
                switch v {
                case "reveal": doc.addVectorMask(revealAll: true)
                case "hide": doc.addVectorMask(revealAll: false)
                default: doc.vectorMaskFromCurrentPath()
                }
            case "--ps-direct-select":
                session.tool = .directSelection
                let p = doc.targetPath
                st.selectedAnchors = Int(v).map { PathEditing.anchors(of: $0, in: p) } ?? PathEditing.allAnchors(p)
                st.drawing = nil
            case "--ps-pen-hover":
                let n = v.split(separator: ",").compactMap { Double($0) }
                if n.count == 2 { session.tool = .pen; st.hover = CGPoint(x: n[0], y: n[1]) }
            default:
                break
            }
        }
        if a.contains("--ps-target-vector-mask") { doc.targetsVectorMask = true }
        if a.contains("--ps-path-to-selection") { doc.selectionFromPath(op: .replace) }
        if a.contains("--ps-work-path-from-selection") { doc.workPathFromSelection() }
        if a.contains("--ps-fill-path") { doc.fillPath(color: session.foreground) }
        if a.contains("--ps-stroke-path") { doc.strokePath(session: session) }
        if a.contains("--ps-rasterize-vector-mask") { doc.rasterizeVectorMask() }
        if a.contains("--ps-delete-vector-mask") { doc.deleteVectorMask() }
        if a.contains("--ps-path-selection") {
            session.tool = .pathSelection
            st.selectedSubpaths = Set(doc.targetPath.subpaths.indices)
            st.drawing = nil
        }
        if a.contains("--ps-expand-paths") {
            WorkspaceController.shared.update(animated: false) { l in
                if !l.isShowing(PanelID.paths) { l.show(PanelID.paths) }
                if l.collapsed.contains(PanelID.paths) { l.toggleCollapsed(PanelID.paths) }
            }
        }
        if a.contains(where: { $0.hasPrefix("--ps-pen") || $0.hasPrefix("--ps-path") || $0.contains("vector-mask") || $0 == "--ps-direct-select" }) {
            let p = doc.targetPath
            print("ps-paths: target", doc.pathName(doc.pathTarget), "subpaths", p.subpaths.map { "\($0.nodes.count)\($0.closed ? "c" : "o")" },
                  "saved", doc.document.paths.map(\.name), "work", doc.document.workPath?.subpaths.count ?? 0,
                  "vectorMask", doc.activeLayer?.vectorMask.map { "\($0.path.subpaths.count) inv=\($0.invert)" } ?? "-",
                  "selection", doc.selection?.items.count ?? -1, "history", doc.historyLabels.suffix(4))
        }
    }
}

/// Registers the path tools' options bar views.
@MainActor enum PathTools {
    private static var registered = false
    static func registerOptions() {
        guard !registered else { return }
        registered = true
        for t in [PSTool.pen, .freeformPen, .addAnchor, .deleteAnchor, .convertPoint, .pathSelection, .directSelection] {
            PSOptionsBar.register(t) { session, doc in AnyView(PathOptionsBar(session: session, doc: doc)) }
        }
    }
}
