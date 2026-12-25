import AppKit
import PhotonCore
import SwiftUI
import Vision

/// `--ps-editmenu-suite [folder]`: Find and Replace Text, Check Spelling, Paste Special, Purge, Search
/// and the Type menu's font commands, from the menu bar. The pasteboard is a private one. Prints PASS
/// or FAIL per check, and saves pictures.
@MainActor final class EditMenuSuite {
    private let session = DocumentSession.shared
    private let folder: URL?
    private var passed = 0, failed = 0
    private var editor: TypeEditor { .shared }

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-editmenu-suite") else { return }
        let dir = a.indices.contains(i + 1) && !a[i + 1].hasPrefix("--") ? URL(fileURLWithPath: a[i + 1]) : nil
        PSClipboard.pasteboard = NSPasteboard(name: .init("photon-editmenu-\(ProcessInfo.processInfo.processIdentifier)"))
        await EditMenuSuite(folder: dir).run()
        PSClipboard.pasteboard.releaseGlobally()
        PSClipboard.pasteboard = .general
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

    private func text(_ d: DocumentModel, _ id: UUID) -> TextContent? { if case .text(let t)? = d.document.layer(id)?.content { t } else { nil } }
    private func add(_ d: DocumentModel, _ s: String, y: Double, font: String = "HelveticaNeue") -> UUID {
        var r = TextRun(s); r.font = font; r.size = 40
        let l = DocLayer(.text(TextContent(runs: [r], transform: LayerTransform(x: d.document.size.width / 2, y: y))))
        d.change(label: "Add") { $0.insert(l, above: $0.layers.last?.id) }
        return l.id
    }

    private func run() async {
        guard let d = session.active else { print("FAIL no document"); return }
        await pause(500)
        let shut = await enabled("Edit", "Find and Replace Text…")
        check("Find and Replace Text needs type", shut == false)
        let a = add(d, "Open house Sunday", y: 100), b = add(d, "Sunday hosue", y: 200)
        d.select([a]); await pause(200)
        await find(d, a, b)
        await spelling(d, a, b)
        await clipboard(d, a, b)
        await fonts(d, a)
        await search(d, a)
        await areas(d)
        await purge(d)
        print("ps-editmenu-suite: \(passed) passed, \(failed) failed")
    }

    private func find(_ d: DocumentModel, _ a: UUID, _ b: UUID) async {
        await pick("Edit", "Find and Replace Text…")
        guard let m = FindReplaceDialog.current else { check("the dialog opened", false); return }
        m.search.find = "sunday"; m.change = "Monday"
        m.next(); await pause(200)
        check("Find Next selects the word in its layer", editor.editing?.layerID == a && editor.selection == NSRange(location: 11, length: 6), "\(editor.selection)")
        await picture("find.png", NSApp.windows.first { AdjustPanel.owns($0) })
        await picture("found.png", window)
        m.next(); await pause(200)
        check("again goes round to the next layer", editor.editing?.layerID == b && editor.selection == NSRange(location: 0, length: 6), "\(editor.selection) \(m.message)")
        m.changeThis(); await pause(200)
        check("Change replaces it", text(d, b)?.plainText == "Monday hosue", text(d, b)?.plainText ?? "")
        check("and can't be pressed twice", !m.canChange)
        let steps = d.undoStack.count
        m.changeAll(); await pause(200)
        check("Change All takes the rest in one step", text(d, a)?.plainText == "Open house Monday" && editor.editing == nil && d.undoLabel == "Find and Replace Text" && d.undoStack.count == steps + 2, "\(d.historyLabels.suffix(3))")
        m.search.find = "nowhere"; m.next()
        check("what isn't there is said", m.message.contains("wasn't found"), m.message)
        FindReplaceDialog.finish()
        check("Done closes it", !AdjustPanel.isOpen)
    }

    private func spelling(_ d: DocumentModel, _ a: UUID, _ b: UUID) async {
        await pick("Edit", "Check Spelling…")
        guard let m = SpellingDialog.current else { check("Check Spelling opened", false); return }
        m.language = "en"; await pause(200)
        check("Check Spelling stops at the wrong word", m.mistake?.word == "hosue" && editor.selection == NSRange(location: 7, length: 5), "\(String(describing: m.mistake))")
        await picture("spelling.png", NSApp.windows.first { AdjustPanel.owns($0) })
        m.change = "house"
        m.changeThis(); await pause(200)
        check("Change puts the right one there", text(d, b)?.plainText == "Monday house" && m.mistake == nil, text(d, b)?.plainText ?? "")
        SpellingDialog.finish()
        editor.commit(); await pause(100)
    }

    private func clipboard(_ d: DocumentModel, _ a: UUID, _ b: UUID) async {
        editor.editLayer(a, in: d, selectAll: false); await pause(150)
        editor.setSelection(NSRange(location: 5, length: 5))
        editor.applyCharacter("Size") { $0.size = 64; $0.font = "Georgia-Bold" }; await pause(100)
        editor.copyText()
        check("copied type is words on the pasteboard too", PSClipboard.pasteboard.string(forType: .string) == "house")
        editor.commit()
        editor.editLayer(b, in: d, selectAll: false); await pause(150)
        editor.setSelection(NSRange(location: 12, length: 0))
        editor.pasteText(formatted: true); await pause(150)
        check("Paste brings the formatting", text(d, b)?.plainText == "Monday househouse" && text(d, b)?.runs.last?.size == 64 && text(d, b)?.runs.last?.font == "Georgia-Bold", "\(text(d, b)?.runs.map { "\($0.text) \($0.size)" } ?? [])")
        editor.setSelection(NSRange(location: 0, length: 0))
        await pick("Edit", "Paste Special", "Paste without Formatting")
        check("Paste without Formatting takes the caret's", text(d, b)?.plainText.hasPrefix("houseMonday") == true && text(d, b)?.runs.first?.size == 40, "\(text(d, b)?.runs.map { "\($0.text) \($0.size)" } ?? [])")
        await pick("Type", "Paste Lorem Ipsum")
        check("Paste Lorem Ipsum types it at the caret", text(d, b)?.plainText.hasPrefix("houseLorem ipsum") == true)
        editor.cancel(); await pause(150)
        check("Esc takes it all back", text(d, b)?.plainText == "Monday house")
        let off = await enabled("Type", "Paste Lorem Ipsum")
        check("Lorem Ipsum needs type being edited", off == false)
    }

    private func fonts(_ d: DocumentModel, _ a: UUID) async {
        let c = add(d, "Missing", y: 300, font: "NoSuchFont-Bold"); await pause(100)
        await pick("Type", "Manage Missing Fonts…")
        guard let m = MissingFontsDialog.model else { check("Manage Missing Fonts opened", false); return }
        check("it lists the font that isn't here", m.fonts.map(\.font) == ["NoSuchFont-Bold"])
        m.into["NoSuchFont-Bold"] = "Georgia-Bold"
        await picture("missing.png", window?.attachedSheet)
        PSDialog.closeCurrent(); m.apply(); await pause(150)
        check("OK sets its type in the other", text(d, c)?.runs.first?.font == "Georgia-Bold")
        // the same words' font, from the picture
        guard let l = d.document.layer(c), let round = d.renderer.visibleBounds(of: l, in: d.document) else { return }
        let box = round.insetBy(dx: -8, dy: -8)
        d.setSelection(DocumentSelection.path(.rectangle(box), canvas: d.document.size), op: .replace, label: "Box")
        d.select([a]); await pause(150)
        await pick("Type", "Match Font…")
        guard let f = MatchFontDialog.model else { check("Match Font opened", false); return }
        await f.task?.value
        check("Match Font reads the line and names its font", f.text == "Missing" && f.matches.first?.font == "Georgia-Bold", "\(f.text) \(f.matches.prefix(3)) \(f.message)")
        await picture("match.png", window?.attachedSheet)
        PSDialog.closeCurrent(); f.apply(); await pause(150)
        check("OK sets the selected type in it", text(d, a)?.runs.allSatisfy { $0.font == "Georgia-Bold" } == true)
        d.selection = nil
        let foreign = await enabled("Type", "Update All Text Layers")
        check("Update All Text Layers needs type from a PSD", foreign == false)
    }

    private func search(_ d: DocumentModel, _ a: UUID) async {
        await pick("Edit", "Search…")
        guard let m = CommandSearchDialog.model else { check("Search opened", false); return }
        m.query = "lasso"; await pause(150)
        check("Search finds tools", m.hits.contains { if case .command(let c) = $0 { c.title.contains("Lasso") } else { false } })
        m.query = "open house"; await pause(100)
        check("and layers", m.hits.contains { if case .layer(let l) = $0 { l.id == a } else { false } })
        m.query = "select all"; await pause(100)
        m.query = "flip"; m.move(1); await pause(100)
        await picture("search.png", window?.attachedSheet)
        check("the arrows move down the list", m.picked == 1)
        let shown = await Self.words(window?.attachedSheet)
        check("the list shows what was typed last", !shown.contains("Lasso") && shown.contains("Flip Horizontal"), shown)
        PSDialog.closeCurrent(); await pause(100)
        if let h = CommandSearch.find("Invert").first(where: { $0.id == "select.inverse" || $0.id == "image.invert" }) { check("Search finds Invert", h.id == "image.invert", h.id) }
        CommandSearchModel.run(.command(PSCommandTable.command("select.all")!)); await pause(150)
        check("a command found runs", d.selection != nil)
        d.selection = nil
        CommandSearchModel.run(.layer(d.document.layer(a)!))
        check("a layer found is selected", d.selectedLayerIDs == [a])
    }

    private func areas(_ d: DocumentModel) async {
        d.newPixelLayer(); await pause(100)
        let id = d.activeLayerID!, box = CGRect(x: 40, y: 40, width: 80, height: 80)
        func select(_ r: CGRect) { d.setSelection(DocumentSelection.path(.rectangle(r), canvas: d.document.size), op: .replace, label: "Box") }
        select(box)
        d.fillSelection(RGB(0.9, 0.1, 0.1)); await pause(150)
        PSClipboard.copy(d, merged: false)
        select(CGRect(x: 40, y: 40, width: 40, height: 80))
        await pick("Edit", "Paste Special", "Paste Outside")
        func alpha(_ id: UUID, _ x: Double, _ y: Double) -> Double {
            var alone = d.document
            alone.layers = alone.layers.filter { $0.id == id }
            return Double(DocInfo.sample(alone, renderer: d.renderer, at: CGPoint(x: x, y: y))?.alpha ?? -1)
        }
        if let n = d.activeLayerID, n != id {
            let v = [alpha(n, 60, 80), alpha(n, 100, 80)]
            check("Paste Outside shows only outside the selection", v[0] < 0.01 && v[1] > 0.99 && d.undoLabel == "Paste Outside", "\(v) \(d.undoLabel ?? "")")
        } else { check("Paste Outside made a layer", false) }
        d.select([id]); select(CGRect(x: 40, y: 40, width: 80, height: 40)); await pause(100)
        await pick("Edit", "Clear")
        check("Clear is Delete with a selection", alpha(id, 60, 60) < 0.01 && alpha(id, 60, 100) > 0.99 && d.undoLabel == "Clear")
        d.selection = nil
    }

    private func purge(_ d: DocumentModel) async {
        let before = d.document
        await pick("Edit", "Purge", "Clipboard")
        await picture("purge.png", window?.attachedSheet)
        check("Purge asks first", PSDialog.isOpen && PSClipboard.hasOwn)
        PSDialog.closeCurrent()
        Purge.clipboard.run(); await pause(100)
        let left = await enabled("Edit", "Purge", "Clipboard")
        check("Purge Clipboard empties it", !PSClipboard.hasImage && left == false)
        Purge.histories.run()
        check("Purge Histories leaves the document and no way back", d.document == before && !d.canUndo && !d.canRedo && d.historyLabels.count == 1 && d.openingState == before)
        check("and it still has unsaved changes", d.isDirty)
        PSClipboard.pasteboard.clearContents()
        PSClipboard.pasteboard.setString("someone else's", forType: .string)
        Purge.clipboard.run()
        check("another app's copy is left alone", PSClipboard.pasteboard.string(forType: .string) == "someone else's")
    }
}
