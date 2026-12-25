import AppKit
import PhotonCore
import SwiftUI

/// `--ps-presets-suite [folder]`: Edit ▸ Presets, Menus… and Toolbar…, from the menu bar. Needs a scratch
/// PHOTON_SUPPORT_DIR. Prints PASS or FAIL per check, and saves pictures.
@MainActor final class PresetsSuite {
    private let session = DocumentSession.shared
    private let folder: URL
    private var passed = 0, failed = 0

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-presets-suite") else { return }
        guard ProcessInfo.processInfo.environment["PHOTON_SUPPORT_DIR"] != nil else { print("FAIL ps-presets-suite needs PHOTON_SUPPORT_DIR"); return }
        let dir = a.indices.contains(i + 1) && !a[i + 1].hasPrefix("--") ? URL(fileURLWithPath: a[i + 1]) : FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        await PresetsSuite(folder: dir).run()
    }
    private init(folder: URL) { self.folder = folder }

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }
    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private var window: NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.sheetParent == nil } }

    private func picture(_ name: String, _ w: NSWindow?) async {
        await pause(400)
        guard let v = w?.contentView?.superview ?? w?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }
    private func dialog(_ name: String) async { await picture(name, window?.attachedSheet) }

    // MARK: Menus

    private func menu(_ path: [String]) -> NSMenu? {
        var m = NSApp.mainMenu
        for t in path {
            m?.delegate?.menuNeedsUpdate?(m!); m?.update()
            m = m?.items.first { $0.title == t }?.submenu
        }
        m?.delegate?.menuNeedsUpdate?(m!); m?.update()
        return m
    }
    private func opened(_ path: String...) async -> NSMenu? { _ = menu(path); await pause(200); return menu(path) }
    private func titles(_ m: NSMenu?) -> [String] { m?.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "-" : $0.title } ?? [] }
    private func pick(_ path: String...) async {
        let name = path.joined(separator: " ▸ ")
        _ = menu(Array(path.dropLast())); await pause(150)
        guard let m = menu(Array(path.dropLast())), let it = m.items.first(where: { $0.title == path.last }) else { return check("\(name) is in the menu", false) }
        guard it.isEnabled else { return check("\(name) is enabled", false) }
        m.performActionForItem(at: m.index(of: it))
        await pause(350)
    }
    /// Lines at an end or next to another.
    private func looseLines(_ t: [String]) -> Bool { t.first == "-" || t.last == "-" || zip(t, t.dropFirst()).contains { $0 == "-" && $1 == "-" } }

    private func run() async {
        await pause(500)
        await manager()
        await exchange()
        await menus()
        await toolbar()
        print("ps-presets-suite: \(passed) passed, \(failed) failed")
    }

    // MARK: Presets

    private func tile() -> CGImage {
        let c = CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 96, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        c.setFillColor(red: 1, green: 0.8, blue: 0.2, alpha: 1); c.fillEllipse(in: CGRect(x: 6, y: 6, width: 12, height: 12))
        return c.makeImage()!
    }

    private func manager() async {
        do {
            for n in ["Dots", "Spots"] { try PatternLibrary.shared.add(name: n, image: tile(), id: UUID().uuidString) }
            for (n, w) in [("Square", 20.0), ("Wide", 40), ("Wider", 60)] { try CustomShapeLibrary.shared.add(name: n, path: .rectangle(CGRect(x: 0, y: 0, width: w, height: 20))) }
        } catch { check("the libraries can be written", false, "\(error)") }
        await pick("Edit", "Presets", "Preset Manager…")
        guard let m = PresetManagerDialog.model else { return check("Preset Manager opened", false) }
        check("it starts with the brushes", m.kind == .brushes && !m.items.isEmpty)
        await dialog("manager-brushes.png")
        for k in PresetKind.allCases where k != .brushes {
            m.kind = k; await pause(150)
            check("\(k.label) shows its presets", !m.items.isEmpty && m.items.allSatisfy { m.pictures[$0.id] != nil }, "\(m.items.count) presets, \(m.pictures.count) pictures")
            await dialog("manager-\(k.rawValue).png")
        }
        m.kind = .shapes
        func mine() -> [String] { m.items.filter { !$0.builtIn }.map(\.name) }
        func id(_ n: String) -> String { m.items.first { $0.name == n }?.id ?? "" }
        check("the user's come first, Photon's own apart", mine() == ["Square", "Wide", "Wider"] && m.sections.map(\.title) == [nil, "Photon's Own"], "\(m.sections.map(\.title))")
        m.picked = [id("Heart")]
        check("Photon's own can be saved but not changed", !m.canChange && !m.canRename && !m.toSave.isEmpty)
        m.picked = [id("Wide"), id("Wider")]
        check("two can go up, not down", m.canMove(up: true) && !m.canMove(up: false) && !m.canRename)
        m.move(up: true); await pause(100)
        check("Move Up takes both", mine() == ["Wide", "Wider", "Square"], "\(mine())")
        m.move(m.sections[0], IndexSet(integer: 2), 1)
        check("a drag puts one between them", mine() == ["Wide", "Square", "Wider"], "\(mine())")
        m.picked = [id("Square")]; m.rename(); await dialog("manager-rename.png")
        m.naming = "Box"; m.finishNaming()
        check("Rename", mine() == ["Wide", "Box", "Wider"] && m.naming == nil && CustomShapeLibrary.shared.defined.map(\.name) == mine(), "\(mine())")
        m.picked = [id("Wide"), id("Wider")]
        let f = folder.appendingPathComponent("two.photonpresets")
        m.save(to: f)
        check("Save Set writes the two", (try? PresetFile.read(f))?.shapes.map(\.name) == ["Wide", "Wider"], m.note ?? "")
        m.delete(); await dialog("manager-delete.png")
        check("Delete asks first", m.asking && mine().count == 3)
        m.reallyDelete()
        check("then deletes", mine() == ["Box"] && !m.asking, "\(mine())")
        m.load(f)
        check("Load brings them back at the end", mine() == ["Box", "Wide", "Wider"], "\(mine()) \(m.note ?? "")")
        m.load(f)
        check("and again adds nothing", mine() == ["Box", "Wide", "Wider"], m.note ?? "")
        m.kind = .gradients; m.load(f)
        check("a file with none of the kind is refused", m.failed, m.note ?? "")
        await dialog("manager-refused.png")
        m.kind = .patterns
        m.picked = [id("Dots")]; m.rename(); m.naming = "Polka"; m.finishNaming()
        check("the Patterns panel has the new name", PatternLibrary.shared.all.contains { $0.name == "Polka" })
        PresetManagerDialog.close(); await pause(200)
    }

    private func exchange() async {
        await pick("Edit", "Presets", "Export/Import Presets…")
        guard let m = PresetExchangeDialog.model else { return check("Export/Import Presets opened", false) }
        check("everything of the user's is ticked", m.mine.count > 10 && m.mine.has(.patterns) == true, "\(m.mine.count)")
        m.mine.flip(.patterns, m.mine.items[.patterns]![0].id)
        check("some of a kind shows as mixed", m.mine.has(.patterns) == nil)
        m.open = ["Export PresetsPatterns", m.side.rawValue + PresetKind.patterns.rawValue]
        await dialog("export.png")
        m.mine.set(true)
        let f = folder.appendingPathComponent("all.photonpresets"), out = folder.appendingPathComponent("folder", isDirectory: true)
        m.export(to: f, folder: false)
        check("exports to a file", !m.failed && FileManager.default.fileExists(atPath: f.path), m.note ?? "")
        m.export(to: out, folder: true)
        check("and to a folder", !m.failed && FileManager.default.fileExists(atPath: out.appendingPathComponent("Patterns.photonpresets").path), m.note ?? "")
        try? CustomShapeLibrary.shared.rename(CustomShapeLibrary.shared.defined[1].id, to: "Box 9")
        let before = PresetKind.allCases.map { k in PresetLibraries.items(k).filter { !$0.builtIn }.map(\.name) }
        m.side = .bring; await dialog("import-empty.png")
        m.read(f)
        m.open.insert(m.side.rawValue + PresetKind.shapes.rawValue); m.open.insert(m.side.rawValue + PresetKind.brushes.rawValue)
        await dialog("import.png")
        m.bring()
        let after = PresetKind.allCases.map { k in PresetLibraries.items(k).filter { !$0.builtIn }.map(\.name) }
        check("importing adds the missing one and keeps the rest", !m.failed && zip(before, after).allSatisfy { a, b in Array(b.prefix(a.count)) == a } && after.joined().count == before.joined().count + 1, m.note ?? "")
        await dialog("imported.png")
        let odd = folder.appendingPathComponent("odd.photonpresets")
        try? Data("{}".utf8).write(to: odd)
        m.read(odd)
        check("another file is refused with a reason", m.failed && m.theirs.count == 0, m.note ?? "")
        PresetExchangeDialog.close(); await pause(200)
    }

    // MARK: Menus…

    private func menus() async {
        let all = titles(await opened("Edit", "Presets"))
        check("the submenu has both", all == ["Preset Manager…", "Export/Import Presets…"], "\(all)")
        let edit = titles(await opened("Edit"))
        await pick("Edit", "Menus…")
        guard let m = PSShortcutsWindow.harnessModel else { return check("Menus opened", false) }
        check("Menus… opens on its side of the dialog", m.pane == .menus)
        m.menus.open = ["Edit"]
        m.menus.flip(["edit.fill"]); m.menus.flip(MenuLayout.commands(in: ["Edit", "Purge"]).map(\.id)); m.menus.flip(["edit.copyMerged", "transform.skew"])
        m.menus.flip(["image.imageSize", "layerMask.enable", "window.toolBar", "file.batch"])
        m.menus.sets.change { $0.color(.violet, ["edit.freeTransform"]); $0.color(.green, ["image.grayscale", "edit.cut"]) }
        await dialog("menus.png")
        m.menus.sets.naming = "Mine"; m.menus.sets.finishNaming()
        check("New Set", m.menus.sets.editor.setName == "Mine" && m.menus.sets.problem == nil, m.menus.sets.problem ?? "")
        check("nothing changes before OK", !MenuSettings.shared.hides("edit.fill"))
        check("OK", m.commit()); PSShortcutsWindow.close(); await pause(500)

        var now = titles(await opened("Edit"))
        check("the hidden ones are gone", !now.contains("Fill…") && !now.contains("Purge") && !now.contains("Copy Merged") && now.contains("Stroke…"), "\(now)")
        check("Show All Menu Items is there", now.contains("Show All Menu Items"))
        check("no lines on their own", !looseLines(now) || looseLines(edit), "\(now)")
        print("Edit:", now.joined(separator: " | "))
        let transform = titles(await opened("Edit", "Transform"))
        check("in a submenu too", !transform.contains("Skew") && transform.last == "Show All Menu Items", "\(transform)")
        let image = titles(await opened("Image")), mask = titles(await opened("Layer", "Layer Mask")), automate = titles(await opened("File", "Automate"))
        check("and in the others", !image.contains("Image Size…") && image.last == "Show All Menu Items" && !mask.contains("Disable") && !automate.contains("Batch…"), "\(image) \(mask) \(automate)")
        check("the submenus' lines are tidy", !looseLines(mask) && !looseLines(automate) && !looseLines(transform) && !looseLines(image), "\(mask) \(automate)")
        let w = titles(await opened("Window"))
        check("a panel's own switch too", !w.contains("Tool Bar") && w.contains("Options Bar") && w.contains("Show All Menu Items"))
        let ft = await opened("Edit")?.items.first { $0.title == "Free Transform" }, gray = await opened("Image", "Mode")?.items.first { $0.title == "Grayscale" }
        check("a colour is a chip in front", ft?.image != nil && gray?.image != nil, "\(String(describing: ft?.image)) \(String(describing: gray?.image))")
        check("the hidden one keeps its key", PSKeySettings.shared.map.keys("edit.fill").isEmpty == false && PSShortcutActions.isEnabled("edit.keyboardShortcuts"))
        await pick("Edit", "Show All Menu Items")
        await pause(300)
        now = titles(await opened("Edit"))
        check("Show All brings them back", now == edit, "\(now)")
        MenuSettings.shared.menusClosed(); await pause(300)
        now = titles(await opened("Edit"))
        check("until the menu closes", !now.contains("Fill…"))

        await pick("Edit", "Keyboard Shortcuts…")
        check("Keyboard Shortcuts… opens on the keys", PSShortcutsWindow.harnessModel?.pane == .keys)
        await dialog("shortcuts.png")
        PSShortcutsWindow.harnessModel?.menus.sets.attempt { try $0.use("Photon Defaults") }
        _ = PSShortcutsWindow.harnessModel?.commit(); PSShortcutsWindow.close(); await pause(400)
        now = titles(await opened("Edit"))
        check("Photon Defaults shows everything", now == edit, "\(now)")
    }

    // MARK: Toolbar…

    private func toolbar() async {
        let bar = ToolBarSettings.shared
        await picture("bar-default.png", window)
        check("the bar starts as Photon's", bar.groups == PSTool.groups && bar.extras.isEmpty)
        await pick("Edit", "Toolbar…")
        guard let m = ToolbarDialog.model else { return check("Toolbar opened", false) }
        m.picked = ["note", "count"]; m.send(to: .extras)
        _ = m.drag(["dodge"]); m.drop(.into("brush"))
        _ = m.drag(["burn", "sponge"]); m.drop(.list(.toolbar, before: "move"))
        m.picked = ["pencil", "mixerBrush"]; m.group()
        check("dragged and grouped", m.layout.extras == [["note", "count"]] && m.layout.toolbar[0] == ["burn", "sponge"] && m.layout.toolbar.contains(["brush", "dodge"]) && m.layout.toolbar.contains(["pencil", "mixerBrush"]), "\(m.layout)")
        m.sets.change { $0.widgets.remove(.quickMask) }
        m.picked = ["note"]
        await dialog("toolbar.png")
        check("nothing changes before Done", bar.groups == PSTool.groups)
        m.save(folder.appendingPathComponent("bar.json"))
        m.sets.naming = "Lean"; m.sets.finishNaming()
        check("Done", m.commit()); ToolbarDialog.close(); await pause(400)
        check("the bar has the new groups", bar.groups[0] == [.burn, .sponge] && bar.extras == [[.note, .count]] && !bar.shows(.quickMask))
        await picture("bar.png", window)

        session.tool = .move
        session.selectTool(key: "i", cycle: false)
        for _ in 0..<3 { session.selectTool(key: "i", cycle: true) }
        check("⇧I still reaches the Extra Tools", session.tool == .note, "\(session.tool)")
        await picture("bar-extra.png", window)
        session.selectTool(key: "o", cycle: false)
        let first = session.tool
        session.selectTool(key: "o", cycle: true)
        let second = session.tool
        session.selectTool(key: "o", cycle: true)
        check("a letter goes through its tools wherever they are", Set([first, second, session.tool]) == [.dodge, .burn, .sponge], "\(first) \(second) \(session.tool)")
        PSChromeState.shared.flyout = -1; await pause(500)
        await picture("extras.png", NSApp.windows.first { $0.isVisible && $0.className.contains("Popover") })
        PSChromeState.shared.flyout = nil; await pause(400)

        ToolbarDialog.present(); await pause(300)
        ToolbarDialog.model?.sets.change { $0.disablesExtraShortcuts = true }
        check("Done again", ToolbarDialog.model?.commit() == true); ToolbarDialog.close(); await pause(300)
        session.selectTool(key: "i", cycle: false)
        var seen: Set<PSTool> = []
        for _ in 0..<6 { session.selectTool(key: "i", cycle: true); seen.insert(session.tool) }
        check("Disable Shortcuts leaves them out", seen == [.eyedropper, .colorSampler, .ruler], "\(seen)")

        ToolbarDialog.present(); await pause(300)
        ToolbarDialog.model?.load(folder.appendingPathComponent("bar.json"))
        check("Load Preset adds a set", ToolbarDialog.model?.sets.editor.setName == "bar" && ToolbarDialog.model?.layout.disablesExtraShortcuts == false, ToolbarDialog.model?.sets.problem ?? "")
        ToolbarDialog.model?.sets.change { $0.clear() }
        await dialog("toolbar-cleared.png")
        check("Clear Tools puts all away", ToolbarDialog.model?.layout.toolbar.isEmpty == true)
        _ = ToolbarDialog.model?.commit(); ToolbarDialog.close(); await pause(400)
        await picture("bar-empty.png", window)
        ToolbarDialog.present(); await pause(300)
        ToolbarDialog.model?.sets.attempt { $0.restoreDefaults() }
        _ = ToolbarDialog.model?.commit(); ToolbarDialog.close(); await pause(300)
        check("Restore Defaults", bar.groups == PSTool.groups && bar.extras.isEmpty && bar.shows(.quickMask))
        // what photon-cli changes shows here by itself
        try? ToolBarLayout.store().save(current: ToolBarLayout(toolbar: [["brush"], ["move"]], extras: []), set: "Photon Defaults"); await pause(2500)
        check("a change from photon-cli arrives", bar.groups.first?.first == .brush, "\(bar.groups.prefix(2))")
        try? ToolBarLayout.store().save(current: .defaults, set: "Photon Defaults"); bar.reload()
        session.tool = .move
    }
}
