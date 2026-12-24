import AppKit
import PhotonCore
import SwiftUI

// Harness checks of Edit ▸ Keyboard Shortcuts…: the dialog's own model, then real key presses.
//
//   --ps-keys-suite            remaps commands and tools and presses the old and the new keys
//   --ps-keys-demo <state>     leaves the dialog up for --snapshot: menus, conflict, goto, refused, tools, fixed, naming, search

extension PSHarness {
    static func keys(_ a: [String], session: DocumentSession) async {
        if a.contains("--ps-keys-suite") { await KeysSuite(session: session).run() }
        guard let state = value(a, "--ps-keys-demo") else { return }
        PSShortcutsWindow.show()
        guard let m = PSShortcutsWindow.harnessModel else { return }
        switch state {
        case "conflict":
            m.open = ["Edit"]
            m.record("edit.copy", replacing: PSKeyCombo("cmd+c"))
            m.type(PSKeyCombo("cmd+x"))
        case "goto":
            m.open = ["File"]
            m.record("file.quickExport", replacing: nil)
            m.type(PSKeyCombo("cmd+l"))
            m.acceptAndGoToConflict()
        case "refused":
            m.open = ["File"]
            m.record("file.close", replacing: PSKeyCombo("cmd+w"))
            m.type(PSKeyCombo("cmd+space"))
        case "tools":
            m.list = .tools
            m.record("tool:brush", replacing: PSKeyCombo("b"))
        case "fixed": m.list = .fixed; m.open = ["Tools", "Selections", "Painting"]
        case "naming": m.newSet()
        case "search": m.search = "layer mask"
        default: break
        }
        try? await Task.sleep(for: .milliseconds(500))
    }
}

@MainActor private final class KeysSuite {
    let session: DocumentSession
    private var passed = 0, failed = 0
    private let store = PSShortcutStore()

    init(session: DocumentSession) { self.session = session }

    private func check(_ what: String, _ ok: Bool, _ got: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failed += 1 }
        print("ps-keys:", ok ? "ok  " : "FAIL", what, ok ? "" : got())
    }

    private func press(_ specs: String) async {
        for s in specs.split(separator: " ") { await PSHarness.press(String(s)) }
    }

    /// Opens the dialog with its key, changes keys in it, and leaves with OK (or Cancel).
    private func dialog(ok: Bool = true, _ body: (PSShortcutsModel) async -> Void) async {
        PSShortcutsWindow.show()
        try? await Task.sleep(for: .milliseconds(300))
        guard let m = PSShortcutsWindow.harnessModel else { return check("the dialog opens", false) }
        await body(m)
        if ok { check("OK saves", m.commit(), m.note ?? "") }
        PSShortcutsWindow.close()
        try? await Task.sleep(for: .milliseconds(400))
    }

    private func menu(_ key: String) -> [String] { PSHarness.menuEquivalents()[key] ?? [] }

    func run() async {
        guard let doc = session.active else { return print("ps-keys suite: no document") }
        guard CommandLine.arguments.contains("--harness"), ProcessInfo.processInfo.environment["PHOTON_SUPPORT_DIR"] != nil else {
            return print("ps-keys suite: needs PHOTON_SUPPORT_DIR")          // never the user's own keys
        }
        table()
        await commands(doc)
        await refusals()
        await tools()
        await sets()
        await outside()
        await dialog { m in m.use(PSShortcutStore.defaultName) }
        check("back at Photon Defaults", PSKeySettings.shared.map.isDefault)
        print("ps-keys suite: \(passed) passed, \(failed) failed")
    }

    // MARK: The table and the app agree

    private func table() {
        let lost = PSCommandTable.all.filter { $0.tool == nil && PSShortcutActions.action($0.id) == nil }.map(\.id)
        check("every command in the list does something", lost.isEmpty, "\(lost)")
        let tools = PSCommandTable.all.compactMap(\.tool)
        check("every tool is in the list, once", tools.count == Set(tools).count && Set(tools) == Set(PSTool.allCases.map(\.rawValue)),
              "\(Set(tools).symmetricDifference(PSTool.allCases.map(\.rawValue)))")
        let groups = PSCommandTable.all.filter { $0.tool != nil }.reduce(into: [Int: Set<String>]()) { $0[$1.group ?? -1, default: []].insert($1.tool!) }
        let mine = Set(PSTool.groups.map { Set($0.map(\.rawValue)) })
        check("the tools' groups are the tool bar's", Set(groups.values) == mine, "\(Set(groups.values).symmetricDifference(mine))")
        let names = PSCommandTable.all.filter { c in c.tool.map { t in PSTool(rawValue: t).map { !c.title.hasPrefix($0.label) && !$0.label.hasPrefix(c.title) } ?? true } ?? false }
        check("the tools' names are the tool bar's", names.isEmpty, "\(names.map(\.title))")
    }

    // MARK: Menu commands

    private func commands(_ doc: DocumentModel) async {
        let count = { doc.document.allLayers.count }
        check("⇧⌘N is New Layer to begin with", menu("⇧⌘n") == ["Layer ▸ New ▸ Layer…"], "\(menu("⇧⌘n"))")

        // Cancel changes nothing
        await dialog(ok: false) { m in
            m.record("layer.flatten", replacing: nil)
            m.type(PSKeyCombo("ctrl+cmd+9"))
            m.accept()
            check("a free key is taken", m.editor.map.keys("layer.flatten") == [PSKeyCombo("ctrl+cmd+9")])
        }
        check("Cancel changes nothing", PSKeySettings.shared.map.isDefault && store.current().changes.isEmpty)

        // typed on the keyboard, with a conflict
        await dialog { m in
            m.record("layer.duplicate", replacing: nil)
            check("typing a key is being read", PSShortcutRecorder.isRecording)
            let n = count()
            await press("cmd+j")
            check("⌘J is offered, not run", count() == n && m.pending != nil, "\(count()) layers")
            check("the conflict is said", m.note == "⌘J is already in use and will be removed from Layer ▸ New ▸ Layer via Copy if accepted.", m.note ?? "-")
            check("OK waits for Accept", !m.commit())
            await press("esc")
            check("Esc drops it", m.pending == nil && !m.recording && PSShortcutsWindow.isOpen)
            m.record("layer.duplicate", replacing: nil)
            m.type(PSKeyCombo("cmd+j"))
            m.acceptAndGoToConflict()
            check("Accept and Go To Conflict goes there", m.selected == "layer.viaCopy" && m.recording)
            await press("ctrl+cmd+j")
            m.accept()
            m.record("edit.puppetWarp", replacing: nil)
            m.type(PSKeyCombo("f2"))
            m.record("layer.newDialog", replacing: PSKeyCombo("shift+cmd+n"))         // leaving a row keeps its free key
            m.type(PSKeyCombo("ctrl+cmd+n"))
            m.accept()
            check("the set is marked (modified)", m.editor.title == "Photon Defaults (modified)", m.editor.title)
        }
        check("the menus show the new keys", menu("⌘j") == ["Layer ▸ Duplicate Layer…"] && menu("⌃⌘j") == ["Layer ▸ New ▸ Layer via Copy"]
              && menu("⌃⌘n") == ["Layer ▸ New ▸ Layer…"] && menu("⇧⌘n").isEmpty, "\(menu("⌘j")) \(menu("⌃⌘j")) \(menu("⌃⌘n")) \(menu("⇧⌘n"))")
        check("a tooltip shows the new key", psKeyHint("layer.newDialog") == " (⌃⌘N)", psKeyHint("layer.newDialog"))
        session.tool = .rectMarquee
        if case .items(let items) = CanvasContextMenu.menu(doc: doc, session: session, point: CGPoint(x: 50, y: 50), viewPoint: .zero) {
            check("the right-click menu's key too", items.first { $0.id == "layer.newDialog" }?.shortcut?.symbol == "⌃⌘N", "\(items)")
        }
        session.tool = .move

        let n = count()
        await press("cmd+j")
        check("⌘J now duplicates the layer", count() == n + 1 && doc.undoLabel?.contains("Duplicate") == true, "\(count()) \(doc.undoLabel ?? "-")")
        await press("cmd+z")
        await press("shift+cmd+n")
        check("⇧⌘N does nothing any more", !PSDialog.isOpen && count() == n)
        await press("ctrl+cmd+n")
        check("⌃⌘N opens New Layer", PSDialog.isOpen)
        PSDialog.closeCurrent()
        try? await Task.sleep(for: .milliseconds(300))
        await press("ctrl+cmd+j")
        check("⌃⌘J is Layer via Copy", count() == n + 1, doc.undoLabel ?? "-")
        await press("cmd+z")

        // as after a restart: read from the file
        check("the file has them", PSKeymap(changes: PSShortcutStore().current().changes) == PSKeySettings.shared.map)

        // ⌘C given away still copies in a text field
        await dialog { m in
            m.record("layer.flatten", replacing: nil)
            m.type(PSKeyCombo("cmd+c"))
            m.accept()
        }
        check("⌘C is Flatten Image", menu("⌘c") == ["Layer ▸ Flatten Image"], "\(menu("⌘c"))")
        await dialog { m in m.use(PSShortcutStore.defaultName) }
    }

    private func refusals() async {
        await dialog(ok: false) { m in
            m.record("file.new", replacing: PSKeyCombo("cmd+n"))
            for (k, part) in [("b", "must include ⌘"), ("opt+b", "must include ⌘"), ("cmd+tab", "macOS keeps ⌘Tab"), ("cmd+space", "macOS keeps ⌘Space")] {
                m.type(PSKeyCombo(k))
                check("a menu command can't have \(k)", m.pending == nil && m.problem?.contains(part) == true, m.problem ?? "-")
            }
            m.list = .tools
            m.record("tool:brush", replacing: nil)
            m.type(PSKeyCombo("cmd+b"))
            check("a tool can't have ⌘B", m.pending == nil && m.problem?.contains("single letter") == true, m.problem ?? "-")
            m.type(PSKeyCombo("m"))
            check("nor share M without a warning", m.hasConflict, m.note ?? "-")
            m.undo()
            check("Undo drops what was typed", m.pending == nil && !m.hasConflict && m.editor.map.isDefault)
        }
    }

    // MARK: Tools

    private func tools() async {
        await dialog { m in
            m.list = .tools
            for t in ["dodge", "burn", "sponge"] {
                m.record("tool:" + t, replacing: PSKeyCombo("o"))
                m.type(PSKeyCombo("y"))
                m.accept()
            }
            m.record("tool:historyBrush", replacing: nil)
            m.type(PSKeyCombo("o"))
            m.accept()
            m.record("tool.swapColors", replacing: PSKeyCombo("x"))
            m.type(PSKeyCombo("n"))
            m.accept()
        }
        check("the tool bar shows Y for Dodge", PSTool.dodge.keyLabel == "Y" && PSTool.historyBrush.keyLabel == "O", PSTool.dodge.keyLabel)
        session.tool = .move
        await press("y")
        check("Y is the Dodge Tool", session.tool == .dodge, session.tool.rawValue)
        await press("shift+y")
        check("⇧Y goes on to Burn", session.tool == .burn, session.tool.rawValue)
        await press("shift+y shift+y")
        check("and round to Dodge", session.tool == .dodge, session.tool.rawValue)
        await press("o")
        check("O is the History Brush", session.tool == .historyBrush, session.tool.rawValue)
        session.tool = .move
        let t = ProcessInfo.processInfo.systemUptime
        await PSHarness.press("y", phase: "down", at: t)
        check("Y held: Dodge", session.tool == .dodge, session.tool.rawValue)
        await PSHarness.press("y", phase: "up", at: t + 1)
        check("Y let go: back to Move", session.tool == .move, session.tool.rawValue)
        let (fg, bg) = (session.foreground, session.background)
        await press("x")
        check("X does nothing now", session.foreground == fg && session.background == bg)
        await press("n")
        check("N swaps the colours", session.foreground == bg && session.background == fg)
        await press("n")
        await dialog { m in
            m.list = .tools
            m.select("tool:dodge")
            m.useDefault()
            check("Use Default asks when the letter's taken", m.hasConflict, m.note ?? "-")
            m.accept()
            m.record("paint.larger", replacing: PSKeyCombo("]"))
            m.type(PSKeyCombo("k"))
            if m.hasConflict { m.accept() }
        }
        session.tool = .brush
        let size = session.brushSize
        await press("]")
        check("] does nothing now", session.brushSize == size)
        await press("k")
        check("K makes the brush larger", session.brushSize > size, "\(size) → \(session.brushSize)")
        await press("[")
        session.tool = .move
    }

    // MARK: Sets

    private func sets() async {
        await dialog { m in
            m.use(PSShortcutStore.defaultName)
            m.record("layer.flatten", replacing: nil)
            m.type(PSKeyCombo("ctrl+cmd+9"))
            m.accept()
            m.newSet()
            m.naming = "photon defaults"
            m.finishNaming()
            check("a set can't be called Photon Defaults", m.naming != nil && m.problem != nil)
            m.naming = "Suite / Keys"
            m.finishNaming()
            check("the new set is in use, unmodified", m.editor.title == "Suite / Keys" && !m.editor.isModified, m.editor.title)
        }
        check("the set is a file", store.sets()["Suite / Keys"] == ["layer.flatten": ["ctrl+cmd+9"]], "\(store.sets())")
        await dialog(ok: false) { m in
            check("the set is there again", m.editor.setName == "Suite / Keys")
            m.select("layer.flatten")
            m.delete()
            check("Delete Shortcut", m.editor.map.keys("layer.flatten").isEmpty && m.editor.title == "Suite / Keys (modified)")
            m.undo()
            check("Undo brings it back", m.editor.map.keys("layer.flatten") == [PSKeyCombo("ctrl+cmd+9")])
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ps-keys-\(UUID().uuidString).html")
            m.summarize(to: url)
            let html = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            check("Summarize writes the keys", html.contains("Flatten Image") && html.contains("⌃⌘9") && html.contains("Suite / Keys"))
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// photon-cli changing the file while the app runs.
    private func outside() async {
        var e = PSShortcutEditor()
        if let p = try? e.propose(PSKeyCombo("ctrl+cmd+8"), for: "layer.flatten") { e.accept(p) }
        try? e.commit()
        for _ in 0..<40 where PSKeySettings.shared.map.keys("layer.flatten").count != 2 { try? await Task.sleep(for: .milliseconds(100)) }
        check("a change from outside is taken up", PSKeySettings.shared.map.keys("layer.flatten").count == 2)
        // a damaged file: Photon's keys
        try? Data("{ not json".utf8).write(to: PSShortcutStore.defaultFolder.appendingPathComponent("Current.json"))
        PSKeySettings.shared.reload()
        check("a damaged file means the defaults", PSKeySettings.shared.map.isDefault)
    }
}
