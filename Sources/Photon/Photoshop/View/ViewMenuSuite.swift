import AppKit
import PhotonCore
import SwiftUI

/// `--ps-viewmenu-suite [folder]`: the View menu's zooms, mirrored view, Pattern Preview, Show, Proof
/// Setup and guide layouts, from the menu bar. Prints PASS or FAIL per check, and saves pictures.
@MainActor final class ViewMenuSuite {
    private let session = DocumentSession.shared
    private let folder: URL?
    private var passed = 0, failed = 0
    private var view: PSViewOptions { .shared }

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-viewmenu-suite") else { return }
        let dir = a.indices.contains(i + 1) && !a[i + 1].hasPrefix("--") ? URL(fileURLWithPath: a[i + 1]) : nil
        await ViewMenuSuite(folder: dir).run()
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
    private var canvas: DocCanvasNSView? { DocCanvasNSView.live.allObjects.first { $0.window != nil && $0.doc === session.active } }
    private func drawn() async {
        await pause(200)
        for _ in 0..<100 where canvas?.isRendering == true { await pause(50) }
    }

    private func save(_ rep: NSBitmapImageRep, _ name: String) {
        guard let folder else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }
    private func picture(_ name: String, _ w: NSWindow?) async {
        await pause(400)
        guard let v = w?.contentView?.superview ?? w?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        save(rep, name)
    }
    /// The canvas with what lies over it: the picture from the canvas itself, the overlays from the window.
    private func shot(_ name: String) async -> NSBitmapImageRep? {
        await drawn()
        guard let img = canvas?.snapshotImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: img)
        save(rep, name)
        return rep
    }
    /// The colour the canvas shows at a view point.
    private func color(_ rep: NSBitmapImageRep?, _ p: CGPoint) -> NSColor? {
        guard let rep, let b = canvas?.bounds, b.width > 0 else { return nil }
        let k = CGFloat(rep.pixelsWide) / b.width
        return rep.colorAt(x: Int(p.x * k), y: Int(p.y * k))?.usingColorSpace(.sRGB)
    }
    private func isRed(_ c: NSColor?) -> Bool { c.map { $0.redComponent > 0.6 && $0.greenComponent < 0.4 && $0.blueComponent < 0.4 } ?? false }

    private func item(_ path: [String]) -> (NSMenu, NSMenuItem)? {
        var m = NSApp.mainMenu
        for (i, title) in path.enumerated() {
            guard let menu = m else { return nil }
            menu.delegate?.menuNeedsUpdate?(menu); menu.update()
            guard let it = menu.items.first(where: { $0.title == title || $0.title == "✓ " + title }) else { return nil }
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
        guard let (m, it) = await opened(["View"] + path) else { check("\(name) is in the menu", false); return }
        guard it.isEnabled else { check("\(name) is enabled", false); return }
        m.performActionForItem(at: m.index(of: it))
        await pause(250)
    }

    private func run() async {
        guard let d = session.active else { print("FAIL no document"); return }
        await pause(500)
        // a red box at the left, and one over the right edge
        d.newPixelLayer(); await pause(150)
        d.setSelection(DocumentSelection.path(.rectangle(CGRect(x: 100, y: 200, width: 100, height: 100)), canvas: d.document.size), op: .replace, label: "Box")
        d.fillSelection(RGB(0.9, 0.1, 0.1)); await pause(200)
        d.selection = nil
        await zooms(d)
        await mirror(d)
        await pattern(d)
        await show(d)
        await proofs(d)
        await guides(d)
        print("ps-viewmenu-suite: \(passed) passed, \(failed) failed")
    }

    private func zooms(_ d: DocumentModel) async {
        await pick("200%")
        check("200% is two screen pixels to one", abs(d.effectiveZoom - 2) < 1e-6, "\(d.effectiveZoom)")
        await pick("Fit Layer(s) on Screen")
        let c = d.mapping.toView(CGPoint(x: 150, y: 250)), v = d.viewSize
        check("Fit Layer(s) on Screen fills the view with the box", d.effectiveZoom > 5 && abs(c.x - v.width / 2) < 2 && abs(c.y - v.height / 2) < 2, "\(d.effectiveZoom) \(c) \(v)")
        await pick("Print Size")
        check("Print Size goes by the Screen Resolution", abs(d.effectiveZoom - 72 / d.document.canvas.ppi) < 1e-6, "\(d.effectiveZoom)")
        await pick("Actual Size")
        check("Actual Size goes by the screen's own size", d.effectiveZoom > 0.2 && abs(d.effectiveZoom - ScreenInches.pixelsPerInch / d.document.canvas.ppi) < 1e-3, "\(d.effectiveZoom)")
        let board = await opened(["View", "Fit Artboard on Screen"])?.1.isEnabled
        check("Fit Artboard on Screen needs an artboard", board == false)
        d.fitOnScreen()
    }

    private func mirror(_ d: DocumentModel) async {
        let before = d.document, box = CGPoint(x: 150, y: 250), plain = d.mapping.toView(box)
        await pick("Flip Horizontal")
        let m = d.mapping, v = m.toView(box)
        check("Flip Horizontal mirrors the view", d.viewFlipped && abs(v.x - (2 * m.center.x - plain.x)) < 0.01 && abs(v.y - plain.y) < 0.01, "\(plain) \(v)")
        check("and leaves the document alone", d.document == before)
        let rep = await shot("mirror.png")
        check("the picture is where the pointer finds it", isRed(color(rep, v)) && !isRed(color(rep, plain)))
        d.setViewRotation(0.5); d.setZoom(0.8 * PSView.backing, anchor: d.mapping.toView(box))
        let p = CGPoint(x: 333, y: 222), back = d.mapping.toCanvas(d.mapping.toView(p))
        check("turned and zoomed, points go there and back", abs(back.x - p.x) < 1e-6 && abs(back.y - p.y) < 1e-6, "\(back)")
        let turned = await shot("mirror-turned.png"), at = d.mapping.toView(box)
        check("and the picture is still under them", isRed(color(turned, at)), "\(at)")
        let anchor = CGPoint(x: 300, y: 260), was = d.mapping.toCanvas(anchor)
        d.setZoom(3, anchor: anchor)
        let now = d.mapping.toCanvas(anchor)
        check("zooming keeps the point under the pointer", abs(was.x - now.x) < 0.5 && abs(was.y - now.y) < 0.5, "\(was) \(now)")
        view.rulers = true
        await picture("mirror-window.png", window)
        view.rulers = false
        d.resetViewRotation(); d.fitOnScreen()
        await pick("Flip Horizontal")
        check("a second time puts it back", !d.viewFlipped)
    }

    private func pattern(_ d: DocumentModel) async {
        d.change(label: "Move") { doc in
            if let i = doc.layers.lastIndex(where: { $0.content.transform != nil && !$0.isBackground }) { var t = doc.layers[i].content.transform!; t.x -= 150; doc.layers[i].content.transform = t }
        }
        // the box's middle is on the left edge now
        await pick("Pattern Preview")
        check("Pattern Preview is on", d.showsPattern)
        d.setZoom(0.5 * PSView.backing)
        let rep = await shot("pattern.png"), m = d.mapping, w = d.document.size.width
        check("the box comes back at the right edge", isRed(color(rep, m.toView(CGPoint(x: w - 20, y: 250)))) && isRed(color(rep, m.toView(CGPoint(x: 20, y: 250)))))
        check("and in the tiles beside the canvas", isRed(color(rep, m.toView(CGPoint(x: -20, y: 250)))) || m.toView(CGPoint(x: -20, y: 250)).x < 0)
        check("the document has no more layers for it", d.document.layers.count == 2, "\(d.document.layers.count)")
        if let img = d.definePatternImage() {
            let c = NSBitmapImageRep(cgImage: img)
            check("Define Pattern takes the wrapped tile", isRed(c.colorAt(x: img.width - 10, y: 250)?.usingColorSpace(.sRGB)))
        } else { check("Define Pattern has a picture", false) }
        await pick("Pattern Preview")
        let off = await shot("pattern-off.png")
        check("off again, nothing is repeated", !d.showsPattern && !isRed(color(off, m.toView(CGPoint(x: w - 20, y: 250)))))
        d.undo(); d.fitOnScreen()
    }

    private func show(_ d: DocumentModel) async {
        let old = ShowExtras.all.map(\.1.wrappedValue)
        await pick("Show", "Layer Edges")
        check("Layer Edges is on", view.layerEdges && view.extras)
        d.setZoom(12); d.fit(CGRect(x: 80, y: 180, width: 40, height: 30))
        await picture("edges-and-pixels.png", window)
        d.fitOnScreen()
        await pick("Show", "Selection Edges")
        check("Selection Edges hides only the ants", !view.showsSelectionEdges && view.extras)
        await pick("Show", "None")
        check("None hides them all", ShowExtras.all.allSatisfy { !$0.1.wrappedValue })
        await pick("Show", "All")
        check("All shows them all", ShowExtras.all.allSatisfy(\.1.wrappedValue) && view.extras)
        await pick("Show", "Show Extras Options…")
        check("Show Extras Options… opens its dialog", PSDialog.isOpen)
        await picture("show-extras.png", window?.attachedSheet)
        PSDialog.closeCurrent(); await pause(300)
        for (i, v) in old.enumerated() { ShowExtras.all[i].1.wrappedValue = v }
    }

    private func proofs(_ d: DocumentModel) async {
        let at = CGPoint(x: 150, y: 250)
        await pick("Proof Setup", "Working Cyan Plate")
        check("choosing a proof shows it", view.proofColors && view.proofSetup == .profile(.plates(id: InkProfile.working.id, .cyan)))
        let c = color(await shot("cyan-plate.png"), d.mapping.toView(at))
        check("red has little cyan: a light grey", c.map { abs($0.redComponent - $0.blueComponent) < 0.03 && $0.redComponent > 0.6 } ?? false, "\(String(describing: c))")
        await pick("Proof Setup", "Color Blindness - Deuteranopia-type")
        let b = color(await shot("deuteranopia.png"), d.mapping.toView(at))
        check("red and green read alike", b.map { abs($0.redComponent - $0.greenComponent) < 0.03 } ?? false, "\(String(describing: b))")
        await pick("Proof Setup", "Custom…")
        check("Custom… opens its dialog", PSDialog.isOpen && view.proofSetup == .custom)
        await picture("proof-custom.png", window?.attachedSheet)
        PSDialog.closeCurrent(); await pause(300)
        await pick("Proof Setup", "Photo's Proof Profile")
        check("Photo's Proof Profile is back", view.proofSetup == .photo)
        view.proofColors = false
    }

    private func guides(_ d: DocumentModel) async {
        d.change(label: "Clear Guides") { $0.guides.removeAll() }
        await pick("New Guides From Shape")
        check("New Guides From Shape goes round the box", d.document.guides.map(\.position) == [100, 200, 200, 300], "\(d.document.guides.map(\.position))")
        let steps = d.undoStack.count
        await pick("New Guide Layout…")
        await pause(300)
        check("New Guide Layout… shows its guides live", PSDialog.isOpen && d.document.guides.count > 4 && d.undoStack.count == steps, "\(d.document.guides.count)")
        await picture("guide-layout.png", window?.attachedSheet)
        await picture("guide-layout-window.png", window)
        if let s = window?.attachedSheet, let e = key("\r", 36, s) { _ = s.performKeyEquivalent(with: e) }
        await pause(400)
        check("OK is one step", !PSDialog.isOpen && d.undoStack.count == steps + 1 && d.historyLabels.last == "New Guide Layout", "\(d.historyLabels.suffix(2))")
        await pick("New Guide Layout…")
        await pause(300)
        let kept = d.undoStack.count
        if let s = window?.attachedSheet, let e = key("\u{1b}", 53, s) { _ = s.performKeyEquivalent(with: e) }
        await pause(400)
        check("Cancel leaves no step", !PSDialog.isOpen && !d.isInGesture && d.undoStack.count == kept, "\(d.undoStack.count) \(kept)")
        PSDialog.closeCurrent()
    }

    private func key(_ c: String, _ code: UInt16, _ w: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                         characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)
    }
}
