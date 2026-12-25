import AppKit
import PhotonCore
import SwiftUI

/// `--ps-plugins-suite <dir>`: Filter ▸ Plug-ins… and a plug-in's own command, with plug-ins the suite makes itself.
/// Prints PASS or FAIL per check and leaves pictures in <dir>. Needs PHOTON_SUPPORT_DIR: never the person's own plug-ins.
@MainActor final class PlugInsSuite {
    let dir: URL
    private let session = DocumentSession.shared
    private var ui: PlugInUI { .shared }
    private var passed = 0, failed = 0

    static func run(_ a: [String]) async {
        guard let d = PSHarness.value(a, "--ps-plugins-suite") else { return }
        guard ProcessInfo.processInfo.environment["PHOTON_SUPPORT_DIR"] != nil else { return print("ps-plugins suite: needs PHOTON_SUPPORT_DIR") }
        await PlugInsSuite(URL(fileURLWithPath: d, isDirectory: true)).run()
    }

    init(_ d: URL) { dir = d; try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }
    private func pause(_ ms: Int = 400) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private func wait(_ done: () -> Bool) async { for _ in 0..<800 where !done() { await pause(50) } }

    // MARK: Menus and pictures

    private func item(_ path: String...) -> NSMenuItem? {
        var menu = NSApp.mainMenu, hit: NSMenuItem?
        for title in path {
            guard let m = menu else { return nil }
            m.delegate?.menuNeedsUpdate?(m); m.update()
            hit = m.items.first { $0.title == title }
            menu = hit?.submenu
        }
        return hit
    }
    private func choose(_ i: NSMenuItem?) async {
        if let i, let m = i.menu { m.performActionForItem(at: m.index(of: i)) }
        await pause()
    }
    private func save(_ v: NSView?, _ name: String) async {
        await pause(500)
        guard let v else { return }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
    }
    private func picture(_ d: DocumentModel) -> CGImage? { d.renderer.cgImage(d.renderer.render(d.document, scale: 1), colorSpace: .sRGB) }
    private func savePicture(_ d: DocumentModel, _ name: String) {
        guard let cg = picture(d) else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
    }
    private func bytes(_ d: DocumentModel) -> [UInt8] {
        guard let cg = picture(d) else { return [] }
        var b = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        CGContext(data: &b, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
            .draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return b
    }
    private func pixel(_ b: [UInt8], _ x: Int, _ y: Int) -> [Int] { let i = (y * 600 + x) * 4; return i + 3 < b.count ? b[i..<(i + 4)].map(Int.init) : [] }

    // MARK: Plug-ins of its own

    private func folder(_ n: String, _ manifest: String, _ files: [String: String]) -> URL {
        let u = dir.appendingPathComponent("made/\(n)", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        try? Data(manifest.utf8).write(to: u.appendingPathComponent("plugin.json"))
        for (k, v) in files { try? Data(v.utf8).write(to: u.appendingPathComponent(k)) }
        return u
    }
    private func duotone(_ version: String, _ mix: String = "amount / 100") -> URL {
        folder("duotone-\(version)", """
        {"format": 1, "identifier": "test.photon.duotone", "name": "Duotone", "version": "\(version)", "kind": "filter", "file": "duotone.metal",
         "author": "Photon's tests", "license": "MIT", "description": "Shadows in one color, highlights in another.",
         "parameters": [{"key": "amount", "label": "Amount", "min": 0, "max": 100, "default": 80, "unit": "%"},
                        {"key": "pair", "label": "Colors", "choices": ["Blue and Cream", "Green and Pink"], "default": 0},
                        {"key": "swap", "label": "Swap Colors", "toggle": true, "default": 0}]}
        """, ["duotone.metal": """
        float4 filter() {
            float4 c = pixel(0, 0);
            float l = dot(c.rgb, float3(0.2126, 0.7152, 0.0722));
            float3 a = pair == 0 ? float3(0.05, 0.12, 0.4) : float3(0.02, 0.3, 0.2);
            float3 b = pair == 0 ? float3(1.0, 0.94, 0.8) : float3(1.0, 0.75, 0.85);
            float3 t = swap ? mix(b, a, l) : mix(a, b, l);
            return float4(mix(c.rgb, t, \(mix)), c.a);
        }
        """])
    }

    func run() async {
        session.newDocument(width: 600, height: 400, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, name: "plug-ins")
        guard let doc = session.active else { return check("a document to work on", false) }
        doc.change(label: "Shapes") { d in
            for (i, c) in [RGB(0.85, 0.25, 0.2), RGB(0.2, 0.55, 0.3), RGB(0.95, 0.75, 0.2)].enumerated() {
                d.layers.append(DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 160, height: 280)), fill: FillContent(.solid(c)), transform: LayerTransform(x: 120 + Double(i) * 180, y: 200))), name: "Shape \(i + 1)"))
            }
        }
        doc.select([doc.document.layers.last!.id])
        await pause(800)

        // Filter ▸ Plug-ins…
        await choose(item("Filter", "Plug-ins…"))
        check("Filter ▸ Plug-ins… opens its window", PlugInsDialog.panel?.isVisible == true)
        await save(PlugInsDialog.panel?.contentView, "1-none")
        await ui.install([duotone("1.0")])
        check("installed, and off", ui.installed.first?.name == "Duotone" && ui.installed.first?.enabled == false && ui.message?.isError == false, ui.message?.text ?? "")
        check("an off one isn't in the Filter menu", item("Filter", "Duotone…") == nil)
        _ = await ui.install([folder("warm", #"{"format": 1, "identifier": "test.photon.warm", "name": "Warm Table", "version": "2.1", "kind": "lut", "file": "warm.cube", "author": "Photon's tests"}"#,
                                     ["warm.cube": "LUT_3D_SIZE 2\n0 0 0\n1 0.1 0\n0 0.9 0\n1 0.95 0\n0 0 0.7\n1 0 0.7\n0 0.9 0.7\n1 1 0.7\n"])])
        await ui.install([folder("soft", #"{"format": 1, "identifier": "test.photon.soft", "name": "Soft Edge", "version": "1.0", "kind": "filter", "file": "s.metal", "reach": 8, "parameters": [{"key": "size", "label": "Size", "min": 1, "max": 8, "default": 6, "unit": "px"}]}"#, [:])])
        check("one without its file is refused, with the reason", ui.message?.isError == true && ui.installed.count == 2, ui.message?.text ?? "")
        await ui.install([folder("loop", #"{"format": 1, "identifier": "test.photon.loop", "name": "Never Ends", "version": "1.0", "kind": "filter", "file": "s.metal"}"#, ["s.metal": "float4 filter() { while (true) { } return pixel(0, 0); }"])])
        check("one that would never end is refused", ui.message?.isError == true && ui.message?.text.contains("while") == true && ui.installed.count == 2, ui.message?.text ?? "")
        await save(PlugInsDialog.panel?.contentView, "2-refused")
        // damaged after it was installed
        let warm = PlugInLibrary.current.folder.appendingPathComponent("test.photon.warm")
        for p in ui.installed { await ui.turn(p, on: true) }
        check("both on", ui.usable.map(\.name).sorted() == ["Duotone", "Warm Table"], ui.message?.text ?? "")
        await pause(600)
        check("and in the Filter menu", item("Filter", "Duotone…")?.isEnabled == true && item("Filter", "Warm Table…") != nil)
        await save(PlugInsDialog.panel?.contentView, "3-on")
        PlugInsDialog.close()

        // Filter ▸ Duotone…: its dialog, live on the canvas
        let plain = bytes(doc), was = doc.document, steps = doc.historyLabels.count
        await choose(item("Filter", "Duotone…"))
        guard let d = SmartFilterDialog.current else { return check("Filter ▸ Duotone… opens a dialog", false) }
        check("Filter ▸ Duotone… opens a dialog with its settings", d.panel.title == "Duotone" && d.state.filter.params.map(\.label) == ["Amount", "Colors", "Swap Colors"] && d.state.filter.value("amount") == 80)
        check("live on the canvas", bytes(doc) != plain)
        d.state.filter["pair"] = 1
        await wait { !d.state.busy }
        await save(d.panel.contentView, "4-dialog")
        d.cancel()
        check("Cancel leaves nothing", doc.document == was && doc.historyLabels.count == steps && bytes(doc) == plain)
        await choose(item("Filter", "Duotone…"))
        SmartFilterDialog.current?.pressOK()
        await pause()
        let done = bytes(doc)
        check("OK is one step in History, by its name", doc.historyLabels.last == "Duotone" && doc.historyLabels.count == steps + 1)
        check("only its own layer changes", pixel(done, 120, 200) == pixel(plain, 120, 200) && pixel(done, 480, 200) != pixel(plain, 480, 200))
        savePicture(doc, "5-applied")
        doc.undo(); check("⌘Z", bytes(doc) == plain); doc.redo(); check("⇧⌘Z", bytes(doc) == done)

        // Last Filter, through a selection, on another layer
        doc.select([doc.document.layers[1].id])
        doc.setSelection(DocumentSelection.rect(CGRect(x: 40, y: 60, width: 80, height: 280), canvas: doc.document.size))
        doc.applyLastFilter()
        await pause()
        let part = bytes(doc)
        check("Last Filter, inside the selection only", pixel(part, 80, 200) != pixel(plain, 80, 200) && pixel(part, 160, 200) == pixel(plain, 160, 200), "\(pixel(part, 80, 200)) \(pixel(part, 160, 200)) \(pixel(plain, 80, 200))")
        doc.setSelection(nil)
        savePicture(doc, "6-selection")

        // saved, removed, opened again
        let file = dir.appendingPathComponent("kept.photon")
        check("saved", session.saveAs(doc, to: file))
        let results = file.appendingPathComponent("filters")
        await wait { (try? FileManager.default.contentsOfDirectory(atPath: results.path))?.filter { $0.hasSuffix(".png") }.count ?? 0 >= 2 }
        await pause(800)
        session.remove(doc); doc.renderer.invalidate()
        if let p = ui.installed.first(where: { $0.name == "Duotone" }) { await ui.remove(p) }
        check("removed", ui.installed.map(\.name) == ["Warm Table"] && item("Filter", "Duotone…") == nil)
        session.open(file)
        guard let again = session.active, again !== doc else { return check("opened again", false, session.alert ?? "") }
        await pause()
        check("it says what it needs", session.notice?.contains("Duotone") == true, session.notice ?? "nothing")
        print("  “\(session.notice ?? "")”")
        let kept = bytes(again)
        let worst = zip(kept, part).map { abs(Int($0) - Int($1)) }.max() ?? 255
        check("and shows the last result", kept.count == part.count && worst <= 2, "\(worst)")
        again.select([again.document.layers.last!.id])
        await save(rows(again), "7-layers-missing")
        SmartFilterDialog.edit(layer: again.document.layers.last!.id, index: 0, in: again)
        await save(SmartFilterDialog.current?.panel.contentView, "8-dialog-missing")
        SmartFilterDialog.current?.cancel()

        // a newer version: Update
        await ui.install([duotone("1.1", "amount / 200")])
        if let p = ui.installed.first(where: { $0.name == "Duotone" }) { await ui.turn(p, on: true) }
        await pause()
        let top = again.document.layers.last!
        check("another version asks before it changes the picture", top.filters.first?.plugInStatus == .otherVersion("1.1") && bytes(again) == kept, "\(String(describing: top.filters.first?.plugInStatus))")
        SmartFilterDialog.edit(layer: top.id, index: 0, in: again)
        await save(SmartFilterDialog.current?.panel.contentView, "9-dialog-update")
        SmartFilterDialog.current?.cancel()
        again.updatePlugIn(top.id, at: 0)
        await pause()
        check("Update runs the new one", again.document.layers.last?.filters.first?.plugIn?.version == "1.1" && again.document.layers.last?.filters.first?.plugInStatus == .ready && bytes(again) != kept)

        // a file changed behind its back turns it off
        try? Data("LUT_3D_SIZE 2\nnonsense".utf8).write(to: warm.appendingPathComponent("warm.cube"))
        ui.reload(files: true)
        await choose(item("Filter", "Plug-ins…"))
        let w = ui.installed.first { $0.id == "test.photon.warm" }
        check("a damaged one is off and says why", w?.enabled == false && w?.problem != nil, w?.problem ?? "nothing")
        await save(PlugInsDialog.panel?.contentView, "10-damaged")
        PlugInsDialog.close()
        // Image Units: listed, asked about, on; nothing of theirs is started in an automated run
        let sup = PlugInLibrary.current.unitFolders[0], made = { (n: String, program: Bool) in
            let u = sup.appendingPathComponent(n + ".plugin/Contents")
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            var i: [String: Any] = ["CFBundleIdentifier": "test.photon.\(n.lowercased())", "CFBundleName": n, "CFBundleShortVersionString": "1.2", "CIPlugInFilterList": [n + "Filter": [String: Any]()]]
            if program { i["CFBundleExecutable"] = n }
            try? PropertyListSerialization.data(fromPropertyList: i, format: .xml, options: 0).write(to: u.appendingPathComponent("Info.plist"))
        }
        made("Emboss", true); made("Ripples", false)
        let shop = sup.deletingLastPathComponent().appendingPathComponent("Photoshop Plug-ins/Maker/Sharp.plugin/Contents")
        try? FileManager.default.createDirectory(at: shop, withIntermediateDirectories: true)
        try? PropertyListSerialization.data(fromPropertyList: ["CFBundlePackageType": "8BFM", "CFBundleName": "Sharp Maker 3"], format: .xml, options: 0).write(to: shop.appendingPathComponent("Info.plist"))
        await choose(item("Filter", "Plug-ins…"))
        check("Image Units are listed and off", ui.units.map(\.unit.name) == ["Emboss", "Ripples"] && ui.units.allSatisfy { !$0.enabled } && ui.units[1].unit.problem != nil)
        check("a Photoshop plug-in is named, with why it can't run", ui.photoshop.map(\.name) == ["Sharp Maker 3"])
        await save(PlugInsDialog.panel?.contentView, "11-units")
        if let u = ui.units.first { await ui.turn(unit: u, on: true) }
        await pause(600)
        check("one that's on is in the Filter menu", item("Filter", "Stub EmbossFilter…") != nil, ui.message?.text ?? "")
        await save(PlugInsDialog.panel?.contentView, "12-unit-on")
        PlugInsDialog.close()
        let b4 = bytes(again)
        await choose(item("Filter", "Stub EmbossFilter…"))
        check("and opens a dialog of its settings", SmartFilterDialog.current?.state.filter.params.map(\.label) == ["Radius"] && bytes(again) != b4)
        SmartFilterDialog.current?.cancel()
        print("ps-plugins suite: \(passed) passed, \(failed) failed")
    }

    /// The Layers panel by itself.
    private func rows(_ d: DocumentModel) -> NSView {
        let v = NSHostingView(rootView: DocLayersPanel(session: session).environment(\.panelWidth, nil).environment(\.colorScheme, .dark).padding(10).frame(width: 320, height: 460, alignment: .top).background(Color(white: 0.11)))
        let w = QuietPanel(contentRect: NSRect(x: -20000, y: -20000, width: 320, height: 460), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua); w.contentView = v; w.isReleasedWhenClosed = false
        holder = w
        return v
    }
    private var holder: NSPanel?
}
