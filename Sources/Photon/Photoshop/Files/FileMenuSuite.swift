import AppKit
import PhotonCore
import SwiftUI
import Vision

/// `--ps-filemenu-suite [folder]`: Close Others, Revert, Open as Smart Object, File Info, Print One Copy
/// and the Layer menu's Quick Export and Export As, from the menu bar. Never opens a panel or prints.
/// Prints PASS or FAIL per check, and saves pictures.
@MainActor final class FileMenuSuite {
    private let session = DocumentSession.shared
    private let folder: URL?
    private var passed = 0, failed = 0

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-filemenu-suite") else { return }
        let dir = a.indices.contains(i + 1) && !a[i + 1].hasPrefix("--") ? URL(fileURLWithPath: a[i + 1]) : nil
        await FileMenuSuite(folder: dir).run()
    }

    private init(folder: URL?) {
        self.folder = folder
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }
    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private var window: NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) } }

    private func picture(_ name: String, _ w: NSWindow?) async {
        await pause(400)
        guard let folder, let v = w?.contentView?.superview ?? w?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    private func item(_ path: [String]) -> (NSMenu, NSMenuItem)? {
        var m = NSApp.mainMenu
        for (i, title) in path.enumerated() {
            guard let menu = m else { return nil }
            menu.delegate?.menuNeedsUpdate?(menu); menu.update()
            guard let it = menu.items.first(where: { $0.title == title }) else { return nil }
            if i == path.count - 1 { return (menu, it) }
            m = it.submenu
        }
        return nil
    }
    private func opened(_ path: [String]) async -> (NSMenu, NSMenuItem)? {
        _ = item(path)
        await pause(150)
        return item(path)
    }
    private func pick(_ path: String...) async {
        let name = path.joined(separator: " ▸ ")
        guard let (m, it) = await opened(path) else { check("\(name) is in the menu", false); return }
        guard it.isEnabled else { check("\(name) is enabled", false); return }
        m.performActionForItem(at: m.index(of: it))
        await pause(300)
    }
    private func enabled(_ path: String...) async -> Bool? { await opened(path)?.1.isEnabled }

    /// The words a window shows, read off its picture.
    private static func words(_ w: NSWindow?) async -> String {
        guard let v = w?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return "" }
        v.cacheDisplay(in: v.bounds, to: rep)
        guard let cg = rep.cgImage else { return "" }
        let found: [VNRecognizedTextObservation]
        do { found = try await VisionTurn.readText(cg) } catch { print("words:", error); return "" }
        return found.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " | ")
    }

    private func box(_ r: CGRect, _ name: String) -> DocLayer {
        DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(origin: .zero, size: r.size)), fill: FillContent(.solid(RGB(0.8, 0.3, 0.2))), transform: LayerTransform(x: r.midX, y: r.midY))), name: name)
    }

    private func run() async {
        guard let d = session.active, let folder else { print("FAIL no document or folder"); return }
        await pause(500)
        check("Revert needs a saved document", await enabled("File", "Revert") == false)
        let a = box(CGRect(x: 100, y: 100, width: 200, height: 120), "Sign"), b = box(CGRect(x: 500, y: 300, width: 80, height: 60), "Dot")
        d.change(label: "Add") { $0.layers += [a, b] }
        await info(d)
        await revert(d, a.id, folder)
        await layers(d, a.id, b.id, folder)
        await others(d, folder)
        print("ps-filemenu-suite: \(passed) passed, \(failed) failed")
    }

    private func info(_ d: DocumentModel) async {
        await pick("File", "File Info…")
        guard let m = FileInfoModel.current, PSDialog.isOpen else { check("File Info opened", false); return }
        m.info[.title] = "Open house"; m.info[.author] = "A. Photographer"; m.info[.copyrightNotice] = "© 2026"; m.info.copyrightStatus = .copyrighted; m.info.rating = 4
        m.keywords = "kitchen; sea view, kitchen"
        for p in FileInfoModel.Pane.allCases {
            m.pane = p
            await picture("info-\(p.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")).png", window?.attachedSheet)
        }
        let read = await Self.words(window?.attachedSheet)
        check("Camera Data says there is none", read.contains("no camera data"), read)
        m.pane = .basic; await pause(200)
        let basic = await Self.words(window?.attachedSheet)
        check("Basic shows its fields", basic.contains("Document Title") && basic.contains("Open house") && basic.contains("Copyright Status"), basic)
        m.apply(); PSDialog.closeCurrent(); await pause(300)
        let i = d.document.fileInfo
        check("OK keeps it as one step", i?[.title] == "Open house" && i?.keywords == ["kitchen", "sea view"] && i?.rating == 4 && d.undoLabel == "File Info", "\(String(describing: i))")
        d.undo()
        check("undo takes it back", d.document.fileInfo == nil)
        d.redo()
    }

    private func revert(_ d: DocumentModel, _ a: UUID, _ folder: URL) async {
        check("saved", session.saveAs(d, to: folder.appendingPathComponent("flyer.photon")) && !d.isDirty)
        check("nothing to revert after saving", await enabled("File", "Revert") == false)
        d.change(label: "Move") { $0.update(a) { $0.content.transform?.x = 700 } }
        await pick("File", "Revert")
        check("Revert goes back to the saved state", d.document.layer(a)?.content.transform?.x == 200 && !d.isDirty && d.undoLabel == "Revert", "\(d.undoLabel ?? "-") \(d.isDirty)")
        d.undo()
        check("undo brings the changes back", d.document.layer(a)?.content.transform?.x == 700)
        d.redo()
    }

    private func layers(_ d: DocumentModel, _ a: UUID, _ b: UUID, _ folder: URL) async {
        d.select([a, b]); await pause(200)
        check("Quick Export as PNG is on", await enabled("Layer", "Quick Export as PNG") == true)
        await pick("Layer", "Export As…")
        if case .exportLayers(let ids)? = session.sheet { check("Export As is for the selected layers", Set(ids) == [a, b]) } else { check("Export As is for the selected layers", false) }
        await pause(400)
        let read = await Self.words(window?.attachedSheet)
        check("its sheet names them", read.contains("2 layers") && read.contains("Sign"), read)
        await picture("export-layers.png", window?.attachedSheet)
        session.sheet = nil; await pause(400)
        var o = ExportOptions(); o.format = .png
        switch await DocumentSession.exportLayers([a, b], of: d, options: o, to: folder.appendingPathComponent("layers")) {
        case .success(let f): check("each is its own file, cut to the layer", f.map(\.size) == [CGSize(width: 200, height: 120), CGSize(width: 80, height: 60)] && f.map(\.url.lastPathComponent) == ["Sign.png", "Dot.png"], "\(f)")
        case .failure(let e): check("each is its own file, cut to the layer", false, "\(e)")
        }
        await pick("File", "Print One Copy")
        check("Print One Copy doesn't ask", !PSPrint.lastAsked && PSPrint.lastPrepared == CGSize(width: d.document.canvas.width, height: d.document.canvas.height))
        await pick("File", "Print…")
        check("Print does", PSPrint.lastAsked)
    }

    private func others(_ d: DocumentModel, _ folder: URL) async {
        check("Open as Smart Object is in the menu", await enabled("File", "Open as Smart Object…") == true)
        guard let so = session.openAsSmartObject(folder.appendingPathComponent("layers/Sign.png")) else { check("opened as a smart object", false); return }
        await pause(400)
        check("opened as a smart object", session.active === so && so.document.layers.count == 1 && so.document.layers[0].kindLabel == "Smart Object" && so.document.size == CGSize(width: 200, height: 120), so.title)
        await picture("smart-object.png", window)
        check("it can be saved to a folder", session.saveAs(so, to: folder.appendingPathComponent("so.photon")))       // so closing doesn't ask
        session.activate(d); await pause(200)
        check("both are saved", session.save(d) && !d.isDirty && !so.isDirty)
        guard !so.isDirty else { return }
        await pick("File", "Close Others")
        check("Close Others leaves this one", session.documents.count == 1 && session.active === d, "\(session.documents.count)")
        check("and then has nothing to do", await enabled("File", "Close Others") == false)
    }
}
