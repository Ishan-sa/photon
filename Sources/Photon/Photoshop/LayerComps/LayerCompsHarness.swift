import AppKit
import PhotonCore

/// `--ps-layer-comps <folder>`: comps made, applied, updated, undone and exported on a scratch
/// document, and the panel left open for the picture. Prints PASS or FAIL per check.
enum LayerCompsHarness {
    @MainActor static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-layer-comps"), i + 1 < a.count, let doc = DocumentSession.shared.active else { return }
        let out = URL(fileURLWithPath: a[i + 1])
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func wait(_ ms: Int = 150) async { try? await Task.sleep(for: .milliseconds(ms)) }
        let ws = WorkspaceController.shared
        if !ws.layout.isShowing(PanelID.layerComps) { ws.toggle(PanelID.layerComps) }
        check("the panel opens", ws.layout.isShowing(PanelID.layerComps))

        var car = DocLayer(.fill(FillContent(.solid(RGB(0.8, 0.1, 0.1)))), name: "Red")
        car.visible = true
        var title = DocLayer(.text(TextContent(runs: [{ var r = TextRun("FOR SALE"); r.size = 60; return r }()], transform: LayerTransform(x: 300, y: 120))), name: "Title")
        title.opacity = 1
        doc.change(label: "Set Up") { $0.layers += [car, title] }
        doc.newLayerComp(ask: false)
        check("a comp is shown once made", doc.document.comps.count == 1 && doc.document.currentComp == doc.document.comps[0].id)
        let first = doc.document.comps[0].id
        doc.change(label: "Another Look") { d in
            d.update(car.id) { $0.visible = false }
            d.update(title.id) { $0.content.transform?.x = 600; $0.content.transform?.y = 500; $0.opacity = 0.5 }
        }
        check("an edit moves on to Last Document State", doc.document.currentComp == nil)
        LayerCompOptions.present(doc, nil)
        await wait(400)
        check("New Layer Comp opens", PSDialog.isOpen)
        if let n = a.firstIndex(of: "--snapshot"), let v = NSApp.windows.first(where: { $0.isSheet })?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[n + 1]).deletingPathExtension().appendingPathExtension("dialog.png"))
        }
        PSDialog.closeCurrent()
        doc.change(label: "New Layer Comp") { $0.addComp(name: "Clean", comment: "without the red") }
        let second = doc.document.comps[1].id
        doc.applyLayerComp(first)
        check("applying puts the layers back", doc.document.layer(car.id)?.visible == true && doc.document.layer(title.id)?.content.transform?.x == 300 && doc.document.layer(title.id)?.opacity == 1)
        doc.stepLayerComp(1)
        check("next", doc.document.currentComp == second && doc.document.layer(title.id)?.opacity == 0.5)
        doc.stepLayerComp(1)
        check("next goes round", doc.document.currentComp == first)
        doc.undo()
        check("undo", doc.document.currentComp == second)
        doc.change(label: "Nudge") { $0.update(title.id) { $0.content.transform?.x = 640 } }
        doc.applyLayerComp(first)
        doc.restoreLastDocumentState()
        check("Last Document State", doc.document.layer(title.id)?.content.transform?.x == 640 && doc.document.currentComp == nil)
        doc.updateLayerComps([second], .position)
        check("Update Position", doc.document.comp(second)?.layers.first { $0.id == title.id }?.transform?.x == 640 && doc.document.currentComp == second)
        // a longer title is a wider one: it stays where each comp has it
        let was = doc.document.layer(title.id).flatMap { doc.document.bounds(of: $0) }
        doc.change(label: "Edit Type") { $0.update(title.id) { l in
            if case .text(var t) = l.content { t.runs[0].text = "FOR SALE NOW"; l.content = .text(t) } } }
        let now = doc.document.layer(title.id)
        check("edited text keeps matching", was != now.flatMap { doc.document.bounds(of: $0) } && doc.document.currentComp == second)
        for (pdf, type) in [(false, ArtboardFileType.jpeg), (true, .jpeg), (false, .jpeg)] {
            switch await LayerCompsExportView.export(doc, ids: [], folder: out, prefix: "Listing", pdf: pdf, type: type, quality: 80) {
            case .success(let f): check("export \(f.map(\.lastPathComponent).joined(separator: ", "))", f.count == (pdf ? 1 : 2))
            case .failure(let e): check("export: \(e.localizedDescription)", false)
            }
        }
        doc.change(label: "Delete Layer") { d in d.layers.removeAll { $0.id == car.id } }
        check("a deleted layer is missed", doc.document.comps.allSatisfy { $0.missing(in: doc.document) == 1 })
        LayerCompsExportView.present(doc, pdf: false)
        await wait(300)
        check("Layer Comps to Files opens", PSDialog.isOpen)
        PSDialog.closeCurrent()
        // for the picture: this panel and Layers only, one comp picked up again
        for id in PanelID.photoshop where id != PanelID.layerComps && id != PanelID.layers && ws.layout.isShowing(id) { ws.toggle(id) }
        doc.updateLayerComps([second]); doc.applyLayerComp(first)
        await wait(400)
        print("layer comps suite: \(passed) passed, \(failed) failed")
    }
}
