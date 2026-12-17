import AppKit
import PhotonCore

// Owner: history/info/actions agent. Harness flags:
//   --ps-actions-file <json>         the actions store to use (default: the built-in actions, never saved)
//   --ps-action-record <name>        a new action, recording from the start (before the other features' flags)
//   --ps-panels history,info,actions show these panels open (others in the right dock fold)
//   --ps-history-snapshot [name]     New Snapshot (repeatable)
//   --ps-history-source <n|name>     the History Brush source: a History row or a snapshot's name
//   --ps-history-brush x1,y1,x2,y2   a History Brush stroke (canvas px, through the tool; repeatable)
//   --ps-history-goto <n>            click History row n
//   --ps-history-revert <name>       click a snapshot
//   --ps-history-delete <n>          the trash on History row n
//   --ps-history-new-doc             Create New Document from Current State
//   --ps-act-adjust <kind>  --ps-act-set key=value  --ps-act-image-size WxH  --ps-act-flatten
//                                    edits made the app's way (recorded when recording)
//   --ps-action-stop                 stop recording
//   --ps-act-tab <n>                 make document tab n active
//   --ps-action-play <name>          play an action on the active document
//   --ps-action-batch <name> <folder> <out>  Batch (photos in folder → JPEGs in out)
//   --ps-sampler x,y                 a Color Sampler (repeatable)
//   --ps-info x,y                    the pointer there, for the Info panel
extension PSHarness {
    /// Runs first: the actions store and recording, so the other features' edits get recorded.
    static func actionsStart(_ a: [String], session: DocumentSession) async {
        HistoryBrushToolHandler.installOptionsBar()
        if let f = value(a, "--ps-actions-file") { ActionsModel.shared.useStore(URL(fileURLWithPath: f)) }
        if let n = value(a, "--ps-action-record") {
            ActionsModel.shared.newAction(named: n, record: true)
            print("ps-actions: recording “\(n)”")
        }
    }

    static func historyInfoActions(_ a: [String], session: DocumentSession) async {
        let mine = a.contains { $0.hasPrefix("--ps-history") || $0.hasPrefix("--ps-act") || $0 == "--ps-panels" || $0 == "--ps-sampler" || $0 == "--ps-info" }
        guard mine else { return }
        let actions = ActionsModel.shared
        if let v = value(a, "--ps-panels") {
            let ids = v.split(separator: ",").map(String.init)
            WorkspaceController.shared.update(animated: false) { l in
                for id in ids where !l.isShowing(id) { l.show(id) }
                for id in l.right.panels where !ids.contains(id) && !l.collapsed.contains(id) { l.toggleCollapsed(id) }
                for id in ids where l.collapsed.contains(id) { l.toggleCollapsed(id) }
            }
        }
        var i = 0
        while i < a.count {
            let flag = a[i], v = i + 1 < a.count ? a[i + 1] : nil
            i += 1
            if flag == "--ps-act-tab", let n = v.flatMap(Int.init), session.documents.indices.contains(n) {
                session.activate(session.documents[n])
                continue
            }
            guard let doc = session.active else { continue }
            switch flag {
            case "--ps-history-snapshot":
                let name = v.flatMap { $0.hasPrefix("--") ? nil : $0 }
                let s = doc.takeSnapshot(name: name)
                print("ps-history: snapshot", s.name)
            case "--ps-history-source":
                guard let v else { continue }
                if let n = Int(v), let d = doc.historyDocument(at: n) {
                    doc.historyBrushSource = DocumentModel.BrushSource(label: doc.historyLabels[n], document: d, snapshotID: nil)
                } else if let s = doc.snapshots.first(where: { $0.name == v || ($0.isOpening && v == doc.title) }) {
                    doc.historyBrushSource = DocumentModel.BrushSource(label: s.isOpening ? doc.title : s.name, document: s.document, snapshotID: s.id)
                }
                print("ps-history: brush source", HistoryBrushToolHandler.sourceLabel(doc))
            case "--ps-history-brush":
                guard let v else { continue }
                let n = v.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
                guard n.count >= 4 else { continue }
                let saved = session.tool
                session.tool = .historyBrush
                let h = HistoryBrushToolHandler.shared
                for k in 0...40 {
                    let u = CGFloat(k) / 40
                    let p = CGPoint(x: n[0] + (n[2] - n[0]) * u, y: n[1] + (n[3] - n[1]) * u)
                    let e = CanvasEvent(point: p, viewPoint: CGPoint(x: p.x * 4, y: p.y * 4), modifiers: [])
                    k == 0 ? h.down(e, doc: doc, session: session) : h.drag(e, doc: doc, session: session)
                    if k == 40 { h.up(e, doc: doc, session: session) }
                }
                session.tool = a.contains("--ps-tool") ? saved : .historyBrush
                print("ps-history: brush from", HistoryBrushToolHandler.sourceLabel(doc), "active:", doc.activeLayer?.name ?? "-",
                      "alert:", session.alert ?? "-")
            case "--ps-history-goto":
                if let n = v.flatMap(Int.init) { doc.goToHistory(n) }
            case "--ps-history-revert":
                if let v, let s = doc.snapshots.first(where: { $0.name == v || ($0.isOpening && v == doc.title) }) { doc.revert(toSnapshot: s.id) }
            case "--ps-history-delete":
                if let n = v.flatMap(Int.init) { doc.deleteHistory(from: n) }
            case "--ps-history-new-doc":
                if let m = HistoryActions.newDocument(from: doc.document, name: doc.historyLabels[doc.historyPosition], doc: doc, session: session) {
                    print("ps-history: new document", m.title, m.document.layers.map(\.name))
                }
            case "--ps-act-adjust":
                if let v, let k = Adjustment.Kind.allCases.first(where: { $0.rawValue.lowercased() == v.lowercased() }) { doc.newAdjustmentLayer(k) }
            case "--ps-act-set":
                guard let v, let id = doc.activeLayerID else { continue }
                let kv = v.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                doc.change(label: kv[0].capitalized) { d in d.update(id) { try? DocumentLayerOps.set(kv[0], kv[1], on: &$0) } }
            case "--ps-act-image-size":
                let n = (v ?? "").split(separator: "x").compactMap { Int($0) }
                if n.count == 2 { doc.resizeImage(width: n[0], height: n[1]) }
            case "--ps-act-flatten":
                doc.flatten()
            case "--ps-action-stop":
                actions.stopRecording()
                if let s = actions.selected { print("ps-actions: recorded", s.name, s.steps.map(\.title)) }
            case "--ps-action-play":
                guard let v, let act = actions.action(named: v) else { print("ps-actions: no action", v ?? ""); continue }
                actions.selectedActionID = act.id
                actions.expanded.insert(act.id)
                actions.play(act.id, on: doc, interactive: false)
                print("ps-actions: played", act.name, "on", doc.title, "→", doc.document.layers.map { "\($0.name)[\($0.kindLabel)]" },
                      "\(doc.document.canvas.width)x\(doc.document.canvas.height)", "history:", doc.historyLabels.suffix(4))
            case "--ps-action-batch":
                guard let v, i + 1 < a.count, let act = actions.action(named: v) else { continue }
                let src = URL(fileURLWithPath: a[i]), out = URL(fileURLWithPath: a[i + 1])
                let results = DocActionBatch.run(act, inputs: DocActionBatch.inputs([src]), options: .init(folder: out))
                print("ps-actions: batch", act.name, results.map { "\($0.input.lastPathComponent)→\($0.outputs.map(\.lastPathComponent))\($0.error.map { " error \($0)" } ?? "")" })
            case "--ps-sampler":
                let n = (v ?? "").split(separator: ",").compactMap { Double($0) }
                if n.count == 2 { ColorSamplers.shared.add(CGPoint(x: n[0], y: n[1]), to: doc) }
            case "--ps-info":
                let n = (v ?? "").split(separator: ",").compactMap { Double($0) }
                guard n.count == 2 else { continue }
                InfoPointer.shared.read(doc, at: CGPoint(x: n[0], y: n[1]))
                let s = InfoPointer.shared.sample
                print("ps-info: at", n, "rgb", s.map { "\($0.eightBit)" } ?? "-", "hsb", s.map { "\(DocInfo.hsb($0.rgb))" } ?? "-",
                      "samplers", ColorSamplers.shared.of(doc).map { p in DocInfo.sample(doc.document, renderer: doc.renderer, at: p).map { "\($0.eightBit)" } ?? "-" })
            default: break
            }
        }
        if let d = session.active {
            print("ps-history:", d.historyLabels.suffix(6), "position:", d.historyPosition, "snapshots:", d.snapshots.map { $0.isOpening ? d.title : $0.name },
                  "source:", HistoryBrushToolHandler.sourceLabel(d))
        }
    }
}
