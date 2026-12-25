import AppKit
import PhotonCore

/// `--ps-align-suite`: Auto-Align Layers, Auto-Blend Layers, Load Files into Stack and Photomerge
/// through the menu bar's items and their dialogs, on pictures cut from a drawn scene. PASS or FAIL per check.
enum AlignHarness {
    @MainActor static func run(_ a: [String]) async {
        guard a.contains("--ps-align-suite") else { return }
        let session = DocumentSession.shared
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") { print(ok ? "PASS" : "FAIL", n, ok ? "" : detail()); if ok { passed += 1 } else { failed += 1 } }
        func wait(_ ms: Int = 300) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func until(_ s: Double = 60, _ done: () -> Bool) async { for _ in 0..<Int(s * 20) where !done() { await wait(50) } }
        func picture(_ name: String) {
            guard let n = a.firstIndex(of: "--snapshot"), let v = NSApp.windows.first(where: { $0.isSheet })?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[n + 1]).deletingPathExtension().appendingPathExtension("\(name).png"))
        }
        func on(_ id: String) -> Bool { PSShortcutActions.action(id)?.enabled() == true }
        func choose(_ id: String) { PSShortcutActions.action(id)?.run(nil) }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("photon-align-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let shots: [URL]
        do {
            try FileManager.default.createDirectory(at: work.appendingPathComponent("shots"), withIntermediateDirectories: true)
            shots = try Self.shots(in: work.appendingPathComponent("shots"))
        } catch { check("pictures to work on", false, error.localizedDescription); return }

        // the menus
        for (id, path) in [("edit.autoAlign", ["Edit"]), ("edit.autoBlend", ["Edit"]), ("file.loadFilesIntoStack", ["File", "Scripts"]), ("file.photomerge", ["File", "Automate"])] {
            check("\(id) is in \(path.joined(separator: " ▸ "))", PSCommandTable.commands(.menus).contains { $0.id == id && $0.path == path })
        }

        // File ▸ Scripts ▸ Load Files into Stack…
        var count = session.documents.count
        check("Load Files into Stack is on", on("file.loadFilesIntoStack"))
        choose("file.loadFilesIntoStack"); await wait(400)
        guard let load = LoadStackModel.current else { check("Load Layers opens", false); return }
        check("Load Layers opens, both boxes off, OK off", PSDialog.isOpen && !load.align && !load.smartObject && !load.ready)
        load.files.use = .folder
        load.files.add([work.appendingPathComponent("shots")]); await until { !load.files.looking }
        check("a folder's files, in name order", load.files.entries.map(\.source.name) == shots.map(\.lastPathComponent), "\(load.files.entries.map(\.source.name))")
        await wait(300); picture("load-layers")
        load.start(close: { LoadStackModel.current = nil; PSDialog.closeCurrent() })
        await until { load.run.done == nil }; await wait(500)
        guard session.documents.count == count + 1, let doc = session.active else { check("the stack opens", false, session.alert ?? ""); return }
        check("the stack opens: a layer per file, the first on top", doc.document.layers.reversed().map(\.name) == shots.map(\.lastPathComponent))
        check("at the biggest file's size, new and unsaved", doc.document.canvas.width == 420 && doc.document.canvas.height == 320 && doc.isDirty && doc.fileURL == nil)

        // Edit ▸ Auto-Align Layers…
        let all = doc.document.layers.map(\.id)
        doc.selectedLayerIDs = [doc.document.layers[0].id]
        check("one layer: Auto-Align and Auto-Blend are dimmed", !on("edit.autoAlign") && !on("edit.autoBlend"))
        doc.selectedLayerIDs = all
        check("three layers: they are on", on("edit.autoAlign") && on("edit.autoBlend"))
        let start = doc.document, steps = doc.undoStack.count
        choose("edit.autoAlign"); await wait(400)
        guard let align = AutoAlignModel.current else { check("Auto-Align Layers opens", false); return }
        check("Auto-Align Layers opens with Auto", PSDialog.isOpen && align.projection == .auto); picture("auto-align")
        PSDialog.closeCurrent(); AutoAlignModel.current = nil; await wait(200)
        check("Cancel changes nothing", doc.document == start && doc.undoStack.count == steps)
        choose("edit.autoAlign"); await wait(300)
        if let m = AutoAlignModel.current {
            m.projection = .reposition
            m.run(close: { AutoAlignModel.current = nil; PSDialog.closeCurrent() })
            await until { !m.running }; await wait(400)
        }
        let aligned = doc.document
        check("OK gives one step", doc.undoStack.count == steps + 1 && doc.undoLabel == "Auto-Align Layers", session.alert ?? "")
        check("the canvas holds them all", aligned.canvas.width == 420 + 260 && aligned.canvas.height == 320 + 12, "\(aligned.canvas.width) × \(aligned.canvas.height)")
        doc.undo(); check("Undo puts them back", doc.document == start)
        doc.redo(); check("Redo lines them up again", doc.document == aligned)

        // Edit ▸ Auto-Blend Layers…
        doc.selectedLayerIDs = all
        choose("edit.autoBlend"); await wait(400)
        guard let blend = AutoBlendModel.current else { check("Auto-Blend Layers opens", false); return }
        check("Auto-Blend Layers opens: Panorama, tones on, fill off", blend.options == .init(method: .panorama, seamlessTones: true, fill: false)); picture("auto-blend")
        blend.run(close: { AutoBlendModel.current = nil; PSDialog.closeCurrent() })
        await until { !blend.running }; await wait(400)
        check("OK gives one step, with a mask on every layer", doc.undoStack.count == steps + 2 && doc.undoLabel == "Auto-Blend Layers" && doc.document.layers.count == 3 && doc.document.layers.allSatisfy { $0.mask != nil }, session.alert ?? "")
        doc.undo(); check("Undo takes the masks away", doc.document == aligned)

        // what can't be aligned or blended
        doc.newAdjustmentLayer(.curves); await wait(200)
        doc.selectedLayerIDs = doc.document.layers.map(\.id)
        check("an adjustment layer among them: dimmed", !on("edit.autoAlign") && !on("edit.autoBlend"))
        doc.undo()
        session.newDocument(width: 200, height: 100, ppi: 72, background: .white, color: .white, colorSpace: .workingCMYK, name: "inks")
        if let c = session.active {
            for n in ["A", "B"] { c.change(label: "Layer") { $0.layers.append(DocLayer(.paint(PaintContent(width: 200, height: 100, transform: LayerTransform(x: 100, y: 50))), name: n)) } }
            c.selectedLayerIDs = c.document.layers.suffix(2).map(\.id)
            check("CMYK Color: dimmed, the files' commands are not", !on("edit.autoAlign") && !on("edit.autoBlend") && on("file.photomerge") && on("file.loadFilesIntoStack"))
        }

        // File ▸ Automate ▸ Photomerge…
        count = session.documents.count
        choose("file.photomerge"); await wait(400)
        guard let pm = PhotomergeModel.current else { check("Photomerge opens", false); return }
        check("Photomerge opens: Auto, Blend on, fill off", pm.options == .init(layout: .auto, blend: true, fill: false) && !pm.ready)
        pm.files.add(shots); await until { !pm.files.looking }
        await wait(300); picture("photomerge")
        pm.options.layout = .reposition; pm.options.fill = true
        pm.start(close: { PhotomergeModel.current = nil; PSDialog.closeCurrent() })
        await until(120) { pm.run.done == nil }; await wait(500)
        let made = session.active
        check("the panorama opens", session.documents.count == count + 1 && made?.title == "Untitled_Panorama1", session.alert ?? made?.title ?? "")
        check("a masked layer per photo, the filled one on top", made?.document.layers.count == 4 && made?.document.layers.prefix(3).allSatisfy { $0.mask != nil } == true
              && made?.document.layers.last?.name.hasSuffix("(merged)") == true, "\(made?.document.layers.map(\.name) ?? [])")
        check("what was filled is selected", made?.selection != nil)
        await wait(600)
        print("align suite: \(passed) passed, \(failed) failed", session.alert ?? "")
    }

    /// Three 420 × 320 pictures of one drawn scene, each 130 px further right, the second 12 px higher and brighter.
    private static func shots(in dir: URL) throws -> [URL] {
        let w = 900, h = 400
        guard let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        g.setFillColor(CGColor(red: 0.45, green: 0.55, blue: 0.65, alpha: 1)); g.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var seed: UInt64 = 77
        func r() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 40) / CGFloat(1 << 24) }
        for _ in 0..<420 {
            g.setFillColor(CGColor(red: r(), green: r(), blue: r(), alpha: 1))
            let b = CGRect(x: r() * CGFloat(w), y: r() * CGFloat(h), width: 6 + 40 * r() * r(), height: 6 + 40 * r() * r())
            if r() < 0.5 { g.fillEllipse(in: b) } else { g.fill(b) }
        }
        guard let scene = g.makeImage() else { return [] }
        return try (0..<3).map { i in
            guard let cut = scene.cropping(to: CGRect(x: 20 + 130 * i, y: i == 1 ? 28 : 40, width: 420, height: 320)) else { throw CocoaError(.fileWriteUnknown) }
            let u = dir.appendingPathComponent("shot \(i + 1).png")
            guard let d = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(d, cut, nil)
            guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
            return u
        }
    }
}
