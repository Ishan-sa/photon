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

        for (title, kinds) in SmartFilterKind.menus {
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
        doc.change(label: "Clear") { $0 = plain }

        // Custom's table, Shear's curve, Displace's map
        SmartFilterDialog.open(.custom, in: doc)
        if let d = SmartFilterDialog.current {
            check("Custom opens as Photoshop's does", d.state.filter.weights[12] == 5 && d.state.filter.weights[7] == -1 && d.state.filter.weights[0] == 0)
            check("a box takes a minus before its digits", ["-", "-1", "-12", "12x", "-4567", ""].map { WeightField.typed($0).text } == ["-", "-1", "-12", "12", "-456", ""]
                && ["-", "-12", ""].map { WeightField.typed($0).weight } == [0, -12, 0])
            d.state.filter.weights = Array(repeating: 1, count: 25); d.state.filter["scale"] = 25
            d.pressOK()
            SmartFilterDialog.open(.custom, in: doc)
            check("and remembers the table used last", SmartFilterDialog.current?.state.filter.weights == Array(repeating: 1, count: 25))
            SmartFilterDialog.current?.cancel()
        } else { check("Custom's dialog", false) }
        doc.change(label: "Clear") { $0 = plain }

        SmartFilterDialog.open(.shear, in: doc)
        if let d = SmartFilterDialog.current {
            let side = ShearBox.side, st = d.state
            var held = st.dragShear(nil, to: CGPoint(x: side / 2, y: side / 2), side: side)
            check("a click on Shear's line adds a point", held == 1 && st.filter.shear?.points.count == 3)
            held = st.dragShear(held, to: CGPoint(x: side * 0.75, y: side / 2), side: side)
            check("dragging it bends the line", st.filter.shear?.points[1] == .init(0.5, 0.25))
            var end = st.dragShear(nil, to: CGPoint(x: side / 2, y: 0), side: side)
            end = st.dragShear(end, to: CGPoint(x: 0, y: side / 2), side: side)
            check("the ends stay at the top and bottom", end == 0 && st.filter.shear?.points.first == .init(0, -0.5))
            held = st.dragShear(held, to: CGPoint(x: side * 2, y: side / 2), side: side)
            check("dragged off the box, a point goes", held == -1 && st.filter.shear?.points.count == 2)
            d.commit()
            check("OK keeps the curve", doc.document.layer(id)?.filters.last?.shear?.points.first?.shift == -0.5)
        } else { check("Shear's dialog", false) }
        doc.change(label: "Clear") { $0 = plain }

        SmartFilterDialog.open(.displace, in: doc)
        if let d = SmartFilterDialog.current, let cg = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage() {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("photon-map-\(UUID().uuidString).png")
            try? DocumentPackage.writePNG(cg, to: file)
            check("a file that isn't a picture is refused", !d.useMap(URL(fileURLWithPath: "/etc/hosts")) && d.state.mapMessage != nil && d.state.filter.displaceMap == nil)
            check("Displace takes its map", d.useMap(file) && d.state.mapMessage == nil)
            try? FileManager.default.removeItem(at: file)
            d.pressOK()
            check("OK with a map applies it", SmartFilterDialog.current == nil && doc.document.layer(id)?.filters.last?.displaceMap != nil)
            // Last Filter in another document takes the map along
            session.newDocument(width: 200, height: 200, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, name: "other")
            if let other = session.active, other !== doc, let bg = other.document.layers.first {
                other.select([bg.id])
                other.applyLastFilter()
                let m = other.document.layers.first?.filters.last?.displaceMap
                check("Last Filter in another document brings the map", m.map { FileManager.default.fileExists(atPath: other.package.assetURL($0.assetID).path) } == true)
            } else { check("another document", false) }
        } else { check("Displace's dialog", false) }
        print("filter menu suite: \(passed) passed, \(failed) failed")
    }
}
