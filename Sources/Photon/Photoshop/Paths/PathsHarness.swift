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
//   --ps-path-tool <tool>  --ps-canvas-drag x1,y1,x2,y2[:shift|opt|cmd]  --ps-canvas-key return|escape|delete
//                                        drive the tool's handler with canvas-px pointer events, in order
//   --ps-undo-path                         ⌘Z
extension PSHarness {
    static func paths(_ a: [String], session: DocumentSession) async {
        PathTools.registerOptions()
        guard let doc = session.active else { return }
        let st = doc.pathState
        if a.contains("--ps-canvas-drag") {
            // pointer events need the canvas laid out (view points ↔ canvas px)
            for _ in 0..<40 where doc.viewSize.width == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        }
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
            case "--ps-path-tool":
                if let t = PSTool(rawValue: v) { session.tool = t }
            case "--ps-canvas-drag":
                // x1,y1,x2,y2[:shift|opt|cmd] in canvas px through the tool's handler (a click when the points match)
                let spec = v.split(separator: ":").map(String.init)
                let n = spec[0].split(separator: ",").compactMap { Double($0) }
                guard n.count == 4, let h = CanvasTools.handler(for: session.tool, doc: doc) else { continue }
                let mods: NSEvent.ModifierFlags = switch spec.count > 1 ? spec[1] : "" {
                case "shift": .shift
                case "opt": .option
                case "cmd": .command
                default: []
                }
                let m = doc.mapping
                func ev(_ x: Double, _ y: Double) -> CanvasEvent {
                    let c = CGPoint(x: x, y: y)
                    return CanvasEvent(point: c, viewPoint: m.toView(c), modifiers: mods)
                }
                h.down(ev(n[0], n[1]), doc: doc, session: session)
                if n[0] != n[2] || n[1] != n[3] {
                    for t in stride(from: 0.1, through: 1.0, by: 0.1) {
                        h.drag(ev(n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t), doc: doc, session: session)
                    }
                }
                h.up(ev(n[2], n[3]), doc: doc, session: session)
                h.hover(ev(n[2], n[3]), doc: doc, session: session)
                let tp = doc.targetPath
                print("ps-canvas-drag", session.tool.rawValue, v, "→", tp.subpaths.map { "\($0.nodes.count)\($0.closed ? "c" : "o")" },
                      "drawing", st.drawing ?? -1, "anchors", st.selectedAnchors.count, "subs", st.selectedSubpaths.sorted(), "last", doc.historyLabels.last ?? "")
            case "--ps-canvas-key":
                let code: UInt16 = switch v { case "return": 36; case "escape": 53; default: 51 }
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code),
                   let h = CanvasTools.handler(for: session.tool, doc: doc) {
                    print("ps-paths key", v, h.key(e, doc: doc, session: session))
                }
            case "--ps-undo-path":
                doc.undo()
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
        if a.contains(where: { $0.hasPrefix("--ps-pen") || $0.hasPrefix("--ps-path") || $0.hasPrefix("--ps-canvas-") || $0.contains("vector-mask") || $0 == "--ps-direct-select" }) {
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
