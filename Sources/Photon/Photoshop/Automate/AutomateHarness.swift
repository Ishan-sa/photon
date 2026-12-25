import AppKit
import PhotonCore

/// `--ps-automate`: Crop and Straighten Photos on a drawn scan, Image ▸ Duplicate and Trim, with
/// the two dialogs' pictures. Prints PASS or FAIL per check.
enum AutomateHarness {
    @MainActor static func run(_ a: [String]) async {
        guard a.contains("--ps-automate") else { return }
        let session = DocumentSession.shared
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func wait(_ ms: Int = 300) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func picture(_ name: String) {
            guard let n = a.firstIndex(of: "--snapshot"), let v = NSApp.windows.first(where: { $0.isSheet })?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[n + 1]).deletingPathExtension().appendingPathExtension("\(name).png"))
        }
        func photo(_ n: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ angle: Double, _ c: RGB) -> DocLayer {
            var t = LayerTransform(x: x, y: y)
            t.rotation = angle
            let l = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: w, height: h)), fill: FillContent(.solid(c)), transform: t)), name: n)
            return l
        }
        session.newDocument(width: 1600, height: 1200, ppi: 300, background: .white, color: .white, colorSpace: .sRGB, name: "scan")
        guard let scan = session.active else { check("a scan to work on", false); return }
        scan.change(label: "Scan") { d in
            d.layers.append(photo("A", 420, 400, 600, 450, 4, RGB(0.2, 0.3, 0.6)))
            d.layers.append(photo("B", 1150, 420, 500, 600, -6, RGB(0.6, 0.3, 0.2)))
            d.layers.append(photo("C", 700, 930, 700, 300, 0, RGB(0.2, 0.5, 0.3)))
        }
        scan.selectedLayerIDs = scan.document.layers.first.map { [$0.id] } ?? []
        let before = scan.document, count = session.documents.count
        func straighten() async { await withCheckedContinuation { c in CropStraighten.run(scan) { c.resume() } } }
        await straighten()
        let made = Array(session.documents.dropFirst(count))
        check("a document for each photo", made.count == 3 && made.map(\.title) == ["scan copy", "scan copy 2", "scan copy 3"])
        let sizes = made.map { ($0.document.canvas.width, $0.document.canvas.height) }
        print("sizes", sizes)
        check("upright, at their own size", zip(sizes, [(600, 450), (500, 600), (700, 300)]).allSatisfy { abs($0.0 - $1.0) <= 3 && abs($0.1 - $1.1) <= 3 })
        check("new and unsaved, the scan as it was", made.allSatisfy { $0.isDirty && $0.fileURL == nil } && scan.document == before)
        session.activate(scan)
        scan.selection = DocumentSelection.rect(CGRect(x: 840, y: 60, width: 720, height: 700), canvas: scan.document.size)
        await straighten()
        check("only what's selected", session.documents.count == count + 4 && session.documents.last?.title == "scan copy 4")
        scan.selection = DocumentSelection.rect(CGRect(x: 1300, y: 900, width: 200, height: 200), canvas: scan.document.size)
        session.alert = nil
        await straighten()
        check("nothing there: it says so", session.documents.count == count + 4 && session.alert?.contains("selection") == true)
        session.alert = nil; scan.selection = nil

        session.activate(scan)
        DuplicateDocumentDialog.present(scan); await wait(500)
        check("Duplicate opens", PSDialog.isOpen); picture("duplicate"); PSDialog.closeCurrent(); await wait()
        let copy = session.duplicate(scan)
        check("the duplicate has every layer", copy?.document.layers == scan.document.layers && copy?.package.directory != scan.package.directory && copy?.title == "scan copy 5")
        copy?.change(label: "Hide") { $0.layers[1].visible = false }
        check("and is its own document", scan.document == before)
        let merged = session.duplicate(scan, as: "flat", merged: true)
        check("merged: one Background", merged?.document.layers.count == 1 && merged?.document.layers.first?.isBackground == true && merged?.title == "flat")

        if let m = merged {
            session.activate(m)
            TrimDialog.present(m); await wait(500)
            check("Trim opens", PSDialog.isOpen); picture("trim"); PSDialog.closeCurrent(); await wait()
            m.trim(basis: .topLeftColor, sides: [.top, .left])
            let one = m.document.canvas
            check("Trim Away top and left only", one.width < 1600 && one.height < 1200 && one.width > 1450 && one.height > 1050)
            m.trim(basis: .bottomRightColor)
            check("then the other two", m.document.canvas.width < one.width && m.document.canvas.height < one.height)
            m.undo(); m.undo()
            check("undone", m.document.canvas.width == 1600 && m.document.canvas.height == 1200)
        }
        if let b = made.dropFirst().first { session.activate(b) }
        await wait(600)
        await HDRProHarness.run({ n, ok, why in check(ok || why.isEmpty ? n : "\(n): \(why)", ok) }, picture: picture)
        print("automate suite: \(passed) passed, \(failed) failed")
    }
}
