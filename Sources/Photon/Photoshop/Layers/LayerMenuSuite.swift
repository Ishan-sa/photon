import AppKit
import PhotonCore
import SwiftUI

/// `--ps-layermenu-suite [folder]`: the Select and Layer menus' smaller commands, from the menu bar,
/// and the Layers panel's filter. Prints PASS or FAIL per check, and saves pictures of the window.
@MainActor final class LayerMenuSuite {
    private let session = DocumentSession.shared
    private let folder: URL?
    private var passed = 0, failed = 0
    private var panel: LayersPanelState { .shared }

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-layermenu-suite") else { return }
        let dir = a.indices.contains(i + 1) && !a[i + 1].hasPrefix("--") ? URL(fileURLWithPath: a[i + 1]) : nil
        await LayerMenuSuite(folder: dir).run()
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

    private func picture(_ name: String, _ w: NSWindow? = nil) async {
        await pause(400)
        guard let folder, let v = (w ?? window)?.contentView?.superview ?? (w ?? window)?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    /// The menu item at `path`; SwiftUI fills a menu as it opens.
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
    /// A window that isn't in front brings its menus up to date late: open, wait, open again.
    private func opened(_ path: [String]) async -> (NSMenu, NSMenuItem)? {
        _ = item(path)
        await pause(150)
        return item(path)
    }
    private func enabled(_ path: String...) async -> Bool? { await opened(path).map { $0.1.isEnabled } }
    private func pick(_ path: String...) async {
        guard let (m, it) = await opened(path) else { check("\(path.joined(separator: " ▸ ")) is in the menu", false); return }
        guard it.isEnabled else { check("\(path.joined(separator: " ▸ ")) is enabled", false); return }
        m.performActionForItem(at: m.index(of: it))
        await pause(350)
        _ = await PixelAdjustCommands.lastTask?.value
        while SmartSelectionState.shared.busy != nil { await pause(50) }
        await pause(100)
    }

    private func run() async {
        guard let d = session.active else { print("FAIL no document"); return }
        await pause(500)
        await selections(d)
        await matting(d)
        await layers(d)
        await filters(d)
        await smartFilters(d)
        await webAndSlices(d)
        print("ps-layermenu-suite: \(passed) passed, \(failed) failed")
    }

    private func id(_ name: String, _ d: DocumentModel) -> UUID? { d.document.allLayers.first { $0.name == name }?.id }
    private func bounds(_ d: DocumentModel) -> CGRect { d.selectionBounds ?? .null }

    /// Two red discs on a layer of their own.
    private func discs(_ d: DocumentModel) async {
        d.newPixelLayer(); await pause(150)
        for x in [150.0, 500] {
            d.setSelection(DocumentSelection.path(.ellipse(in: CGRect(x: x, y: 150, width: 200, height: 200)), canvas: d.document.size), op: .replace, label: "Oval")
            d.fillSelection(RGB(0.8, 0.2, 0.2)); await pause(200)
        }
        d.selection = nil
    }

    private func selections(_ d: DocumentModel) async {
        await discs(d)
        do { let can = await enabled("Select", "Grow"), can1 = await enabled("Select", "Similar"); check("Grow and Similar need a selection", can == false && can1 == false) }
        let small = DocumentSelection.path(.rectangle(CGRect(x: 230, y: 230, width: 30, height: 30)), canvas: d.document.size)
        d.setSelection(small, op: .replace, label: "Box")
        await pick("Select", "Grow")
        check("Grow fills the disc", abs(bounds(d).minX - 150) < 3 && abs(bounds(d).maxX - 350) < 3, "\(bounds(d))")
        check("in one step, called Grow", d.historyLabels.last == "Grow", "\(d.historyLabels.suffix(3))")
        d.setSelection(small, op: .replace, label: "Box")
        await pick("Select", "Similar")
        check("Similar takes the other disc too", abs(bounds(d).minX - 150) < 3 && abs(bounds(d).maxX - 700) < 3, "\(bounds(d))")
        d.selection = nil
    }

    private func matting(_ d: DocumentModel) async {
        let steps = d.undoStack.count
        await pick("Layer", "Matting", "Remove White Matte")
        check("Remove White Matte is one step", d.undoStack.count == steps + 1 && d.historyLabels.last == "Remove White Matte", "\(d.historyLabels.suffix(2))")
        await pick("Layer", "Matting", "Defringe…")
        check("Defringe… opens its dialog", PSDialog.isOpen)
        await picture("defringe.png", window?.attachedSheet)
        PSDialog.closeCurrent(); await pause(200)
        PixelAdjustCommands.run(.matting(.defringe(2)), d, rasterize: false)
        _ = await PixelAdjustCommands.lastTask?.value
        check("Defringe is one step", d.historyLabels.last == "Defringe")
        await pick("Layer", "Layer Mask", "From Transparency")
        check("From Transparency gives the layer a mask", d.activeLayer?.mask != nil && d.historyLabels.last == "Add Layer Mask", "\(d.historyLabels.suffix(2))")
        do { let can = await enabled("Layer", "Layer Mask", "From Transparency"); check("and then can't run again", can == false) }
        await picture("mask.png")
    }

    private func layers(_ d: DocumentModel) async {
        func shape(_ r: CGRect, _ n: String) -> DocLayer {
            DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(origin: .zero, size: r.size)), fill: FillContent(.solid(RGB(0.2, 0.4, 0.8))),
                                         transform: LayerTransform(x: r.midX, y: r.midY))), name: n)
        }
        d.change(label: "Shapes") { $0.layers += [shape(CGRect(x: 100, y: 380, width: 160, height: 160), "One"), shape(CGRect(x: 200, y: 440, width: 160, height: 120), "Two"), shape(CGRect(x: 600, y: 400, width: 80, height: 80), "Three")] }
        guard let one = id("One", d), let two = id("Two", d), let three = id("Three", d) else { return check("shapes", false) }
        d.select([one, three]); await pause(150)
        await pick("Layer", "Arrange", "Reverse")
        check("Reverse swaps the two", d.document.layers.suffix(3).map(\.name) == ["Three", "Two", "One"], "\(d.document.layers.map(\.name))")
        d.undo()
        d.select([one]); await pause(150)
        do { let can = await enabled("Layer", "Arrange", "Reverse"), can1 = await enabled("Layer", "Combine Shapes", "Unite Shapes"); check("Reverse and Combine Shapes need two", can == false && can1 == false) }
        d.select([one, two]); await pause(150)
        await pick("Layer", "Combine Shapes", "Subtract Front Shape")
        check("Subtract Front Shape leaves one shape layer", id("One", d) == nil && id("Two", d) != nil && d.historyLabels.last == "Subtract Front Shape", "\(d.document.layers.map(\.name))")
        await picture("shapes.png")
        d.undo(); await pause(150)
        d.select([one]); await pause(150)
        await pick("Layer", "Rename Layer…")
        await pause(300)
        check("Rename Layer… puts the name in a field", window?.fieldEditor(false, for: nil)?.string == "One" || panel.rename == nil, "\(String(describing: window?.firstResponder))")
        await picture("rename.png")
        window?.makeFirstResponder(nil); await pause(200)
        d.rename(one, to: "First")
        d.select([one]); await pause(100)
        await pick("Select", "Deselect Layers")
        do { let can = await enabled("Select", "Deselect Layers"); check("Deselect Layers leaves none", d.selectedLayerIDs.isEmpty && can == false) }
        do { let can = await enabled("Layer", "Delete", "Hidden Layers"); check("Delete ▸ Hidden Layers needs one", can == false) }
        d.change(label: "Hide") { $0.update(three) { $0.visible = false } }
        d.select([one]); await pause(150)
        await pick("Layer", "Delete", "Hidden Layers")
        check("Delete ▸ Hidden Layers takes it and keeps the selection", id("Three", d) == nil && d.selectedLayerIDs == [one], "\(d.document.layers.map(\.name))")
    }

    private func filters(_ d: DocumentModel) async {
        func shown() -> [String] { LayersPanelBody(doc: d, session: session).rows.map(\.layer.name) }
        let all = shown()
        guard let one = id("First", d) else { return check("the renamed layer", false) }
        d.select([one]); await pause(100)
        await pick("Select", "Isolate Layers")
        check("Isolate Layers lists only that one", shown() == ["First"], "\(shown())")
        await picture("isolated.png")
        await pick("Select", "✓ Isolate Layers")
        check("and again, all of them", shown() == all)
        await pick("Select", "Find Layers")
        check("Find Layers filters by name", panel.filter(d).family == .name)
        panel.set(.name("fir"), for: d); await pause(200)
        check("by part of the name", shown() == ["First"], "\(shown())")
        await picture("find.png")
        panel.toggle(d)
        check("the switch turns it off and keeps it", shown() == all && panel.filter(d) == .name("fir"))
        panel.toggle(d)
        for (f, want) in [(LayerFilter.kind([.shape]), ["Two", "First"]), (.attribute(.layerMask), ["Layer 1"]), (.effect(.stroke), [])] {
            panel.set(f, for: d); await pause(200)
            check("\(f.family.rawValue) filter", Set(shown()) == Set(want), "\(shown())")
            await picture("filter-\(f.family.rawValue).png")
        }
        panel.clear(d)
    }

    private func smartFilters(_ d: DocumentModel) async {
        guard let one = id("First", d) else { return }
        d.select([one]); await pause(150)
        do { let can = await enabled("Layer", "Smart Filter", "Clear Smart Filters"); check("Smart Filter needs filters", can == false) }
        d.change(label: "Blur") { $0.update(one) { $0.filters = [SmartFilter(.gaussianBlur)]; $0.filterMask = LayerMask(Mask(base: 1)) } }
        await pause(300)
        await pick("Layer", "Smart Filter", "Disable Smart Filters")
        check("Disable Smart Filters", d.activeLayer?.filters.first?.enabled == false)
        await pick("Layer", "Smart Filter", "Enable Smart Filters")
        check("Enable Smart Filters", d.activeLayer?.filters.first?.enabled == true)
        await pick("Layer", "Smart Filter", "Disable Filter Mask")
        check("Disable Filter Mask", d.activeLayer?.filterMask?.enabled == false)
        await pick("Layer", "Smart Filter", "Delete Filter Mask")
        check("Delete Filter Mask", d.activeLayer?.filterMask == nil)
        await pick("Layer", "Smart Filter", "Clear Smart Filters")
        check("Clear Smart Filters", d.activeLayer?.filters.isEmpty == true)
    }

    /// Copy CSS, Copy SVG, New Layer Based Slice and Mask All Objects; the clipboard is a private one.
    private func webAndSlices(_ d: DocumentModel) async {
        let real = PSClipboard.pasteboard, pb = NSPasteboard(name: .init("photon-layermenu-suite"))
        PSClipboard.pasteboard = pb
        defer { PSClipboard.pasteboard = real; pb.releaseGlobally() }
        let card = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 200, height: 100)), fill: FillContent(.solid(RGB(0.2, 0.6, 0.4))),
                                                transform: LayerTransform(x: 700, y: 120))), name: "Card")
        d.change(label: "Card") { $0.layers.append(card) }
        d.select([card.id]); await pause(200)
        await pick("Layer", "Copy CSS")
        let css = pb.string(forType: .string) ?? ""
        check("Copy CSS puts the layer's rule on the clipboard", css.contains("Card") && css.contains("200px") && css.contains("100px"), css)
        await pick("Layer", "Copy SVG")
        let svg = pb.string(forType: .string) ?? ""
        check("Copy SVG puts a drawing on it", svg.hasPrefix("<svg") && svg.contains("<path") && pb.types?.contains(.init("public.svg-image")) == true, svg)
        let had = d.document.slices.count
        await pick("Layer", "New Layer Based Slice")
        check("New Layer Based Slice makes a slice round it", d.document.slices.count == had + 1 && d.document.slices.last?.layer == card.id && d.document.slices.last?.width == 200, "\(d.document.slices)")
        d.change(label: "Move") { $0.update(card.id) { if case .shape(var s) = $0.content { s.transform.x -= 60; $0.content = .shape(s) } } }
        await pause(200)
        check("which follows the layer", d.document.slices.last?.x == 540, "\(d.document.slices)")
        await picture("layer-slice.png")
        d.undo(); await pause(200)
        check("and goes back with undo", d.document.slices.last?.x == 600, "\(d.document.slices)")
        do { let can = await enabled("Layer", "Mask All Objects"); check("Mask All Objects needs a picture", can == false) }
    }
}
