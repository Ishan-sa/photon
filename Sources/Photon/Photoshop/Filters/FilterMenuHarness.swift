import AppKit
import PhotonCore

/// `--ps-filter-menu-suite`: every filter of Photoshop's Filter menu through its command and its
/// dialog, the toolbox's colours, placing the flare, Last Filter. Prints PASS or FAIL per check.
enum FilterMenuHarness {
    @MainActor static func run(_ a: [String]) async {
        guard a.contains("--ps-filter-menu-suite") else { return }
        let session = DocumentSession.shared
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func wait(_ ms: Int = 200) async { try? await Task.sleep(for: .milliseconds(ms)) }
        session.newDocument(width: 900, height: 600, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, name: "filters")
        guard let doc = session.active else { check("a document to work on", false); return }
        doc.change(label: "Shape") { d in
            d.layers.append(DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 600, height: 400)), fill: FillContent(.solid(RGB(0.25, 0.4, 0.6))),
                                                         transform: LayerTransform(x: 450, y: 300))), name: "Shape"))
        }
        guard let id = doc.document.layers.last?.id else { check("a layer", false); return }
        doc.select([id])
        let plain = doc.document
        // new document, Filter ▸ Render ▸ Clouds: straight onto the white Background
        if let bg = doc.document.layers.first {
            doc.select([bg.id])
            SmartFilterDialog.open(.clouds, in: doc)
            check("Clouds on a new document's Background", bg.isBackground && doc.document.layers.first?.filters.last?.kind == .clouds)
            doc.convertBackground()
            check("made a layer, it keeps them", doc.document.layers.first?.isBackground == false && doc.document.layers.first?.hasActiveSmartFilters == true)
            doc.change(label: "Clear") { $0 = plain }
            doc.select([id])
        }
        session.foreground = RGB(1, 0, 0); session.background = RGB(0, 0, 1)

        for (title, kinds) in SmartFilterKind.menus where title != "Other" {
            var ok = true
            for k in kinds {
                SmartFilterDialog.open(k, in: doc)
                if let d = SmartFilterDialog.current {
                    if !k.hasDialog || d.panel.title != k.label { ok = false; print("dialog", k) }
                    d.commit()
                } else if k.hasDialog { ok = false; print("no dialog", k) }
                let f = doc.document.layer(id)?.filters.last
                if f?.kind != k || doc.historyLabels.last != k.label { ok = false; print("not added", k, doc.historyLabels.last ?? "-") }
                if k.usesColors, f?.foreground != RGB(1, 0, 0) || f?.background != RGB(0, 0, 1) { ok = false; print("colours", k) }
                doc.change(label: "Clear") { $0 = plain }
            }
            check("Filter ▸ \(title): \(kinds.count) filters", ok)
        }

        SmartFilterDialog.open(.lensFlare, in: doc)
        if let d = SmartFilterDialog.current {
            if AppDelegate.screenMissing { check("a hidden run's dialog is invisible as it opens", d.panel.alphaValue == 0 && d.panel.ignoresMouseEvents) }
            let side = SmartFilterDialogView.square
            // the whole layer is in the square: its top left corner, then its middle
            let k = d.state.zoom / 2
            d.state.placeFlare(CGPoint(x: side / 2 - 300 * k, y: side / 2 - 200 * k), side: side)
            check("the flare goes where it's clicked: a corner", abs(d.state.filter.value("centerx")) < 0.2 && abs(d.state.filter.value("centery")) < 0.2)
            d.state.placeFlare(CGPoint(x: side / 2, y: side / 2), side: side)
            check("and the middle", d.state.filter.value("centerx") == 50 && d.state.filter.value("centery") == 50)
            d.state.placeFlare(CGPoint(x: -500, y: 900), side: side)
            check("never off the layer", d.state.filter.value("centerx") == 0 && d.state.filter.value("centery") == 100)
            await wait()
            d.cancel()
        } else { check("Lens Flare's dialog", false) }
        check("Cancel leaves nothing", doc.document == plain)

        SmartFilterDialog.open(.clouds, in: doc)
        let one = doc.document.layer(id)?.filters.last
        session.foreground = RGB(0, 1, 0)
        doc.applyLastFilter()
        let two = doc.document.layer(id)?.filters.last
        check("Last Filter: other clouds, in today's colours", one?.kind == .clouds && two?.kind == .clouds && one?.seed != two?.seed && two?.foreground == RGB(0, 1, 0))
        print("filter menu suite: \(passed) passed, \(failed) failed")
    }
}
