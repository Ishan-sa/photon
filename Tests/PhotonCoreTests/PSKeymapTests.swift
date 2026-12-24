import Foundation
import Testing
@testable import PhotonCore

/// Compose's editable keys: the command table, sets, conflicts and what a file can get wrong.
struct PSKeymapTests {
    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func editor(_ body: (PSShortcutStore) throws -> Void) throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("photon-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: f) }
        try body(PSShortcutStore(folder: f))
    }

    private func key(_ s: String) -> PSKeyCombo { PSKeyCombo(s) }

    // MARK: The table

    @Test func commandsAreUniqueAndKeyedOnesAreAllThere() {
        let ids = PSCommandTable.all.map(\.id)
        #expect(Set(ids).count == ids.count, "\(Dictionary(grouping: ids) { $0 }.filter { $1.count > 1 }.keys)")
        #expect(ids.count > 250)
        for c in PSCommandTable.all { #expect(!c.title.isEmpty && c.title != c.id && !c.path.isEmpty, "\(c.id)") }
        // every ⌘ or function key the table dispatches can be changed, but the fills and the channels by number
        for x in PSShortcutTable.all where x.dispatched && !PSCommandTable.isEditable(x.id) {
            #expect(x.id.hasPrefix("edit.fill") || ["channel.select", "channel.load"].contains(x.id) || x.combos.allSatisfy { !$0.command }, "\(x.id) can't be changed")
        }
    }

    @Test func defaultsAreKeysOneCouldType() {
        for c in PSCommandTable.all { for k in c.defaults { #expect(PSKeyRules.refusal(of: k, for: c) == nil, "\(c.id) \(k)") } }
        for c in PSCommandTable.all { #expect(PSKeymap.defaults.keys(c.id) == c.defaults, "\(c.id)") }
    }

    /// The tools are the app's, in its groups, with its names.
    @Test func toolsMatchTheApp() throws {
        let text = try String(contentsOf: Self.repo.appendingPathComponent("Sources/Photon/Photoshop/PSTool.swift"), encoding: .utf8)
        let start = try #require(text.range(of: "static let groups")), end = try #require(text.range(of: "var group:", range: start.upperBound..<text.endIndex))
        let groups = text[start.upperBound..<end.lowerBound].components(separatedBy: "\n").filter { $0.contains("[.") }.map { l in
            l.components(separatedBy: CharacterSet(charactersIn: "[], ")).filter { $0.hasPrefix(".") }.map { String($0.dropFirst()) }
        }
        #expect(PSCommandTable.toolGroups.map { $0.map(\.0) } == groups)
        for c in PSCommandTable.tools { if let t = c.tool { #expect(text.contains("case .\(t): \"\(c.title)\""), "\(c.title)") } }
    }

    // MARK: Keys as text

    @Test func parsing() {
        for (text, spec) in ["shift+cmd+n": "shift+cmd+n", "⇧⌘N": "shift+cmd+n", "Command-Shift-N": "shift+cmd+n", "cmd++": "cmd+=", "⌘−": "cmd+-", "⌘-": "cmd+-",
                             "F5": "f5", "opt F9": "opt+f9", "{": "shift+[", "b": "b", "f": "f", "ctrl+cmd+f": "ctrl+cmd+f", "alt+cmd+esc": "opt+cmd+esc",
                             "cmd+left": "cmd+left"] {
            #expect(PSKeyCombo(parsing: text)?.spec == spec, "\(text) → \(PSKeyCombo(parsing: text)?.spec ?? "nil")")
        }
        for bad in ["", "cmd", "hello", "cmd+nn", "f99", "é", "shift"] { #expect(PSKeyCombo(parsing: bad) == nil, "\(bad)") }
        for c in PSCommandTable.all { for k in c.defaults { #expect(PSKeyCombo(parsing: k.spec) == k && PSKeyCombo(k.spec) == k, "\(k.spec)") } }
    }

    // MARK: Rules

    @Test func whatMayBeAShortcut() throws {
        let cut = try #require(PSCommandTable.command("edit.cut")), brush = try #require(PSCommandTable.command("tool:brush"))
        let smaller = try #require(PSCommandTable.command("paint.smaller"))
        for ok in ["cmd+k", "ctrl+opt+shift+cmd+7", "f3", "shift+f12", "cmd+;"] { #expect(PSKeyRules.refusal(of: key(ok), for: cut) == nil, "\(ok)") }
        for bad in ["k", "opt+k", "shift+k", "ctrl+k", "cmd+left", "cmd+return", "f13", "cmd+tab", "cmd+space", "shift+cmd+4", "cmd+q", "cmd+delete", "f11", "ctrl+cmd+l"] {
            #expect(PSKeyRules.refusal(of: key(bad), for: cut) != nil, "\(bad)")
        }
        #expect(PSKeyRules.refusal(of: key("cmd+tab"), for: cut) == "macOS keeps ⌘Tab (switching apps). Choose another key.")
        #expect(PSKeyRules.refusal(of: key("cmd+q"), for: cut) == "⌘Q is “Quit” and can't be changed. Choose another key.")
        #expect(PSKeyRules.refusal(of: key("k"), for: cut) == "A menu shortcut must include ⌘ or be a function key.")
        for ok in ["n", "z"] { #expect(PSKeyRules.refusal(of: key(ok), for: brush) == nil) }
        for bad in ["cmd+n", "shift+n", "[", "1", "f5", "tab", "space", "\\"] { #expect(PSKeyRules.refusal(of: key(bad), for: brush) != nil, "\(bad)") }
        for ok in ["-", "shift+;", "n"] { #expect(PSKeyRules.refusal(of: key(ok), for: smaller) == nil, "\(ok)") }
        for bad in ["1", "cmd+[", "\\", "shift+=", "tab"] { #expect(PSKeyRules.refusal(of: key(bad), for: smaller) != nil, "\(bad)") }
    }

    // MARK: Merging

    @Test func aTakenKeyLeavesItsOldCommand() {
        var m = PSKeymap()
        let lost = m.set("layer.flatten", [key("cmd+x")])
        #expect(lost.map(\.id) == ["edit.cut"])
        #expect(m.command(for: key("cmd+x"))?.id == "layer.flatten" && m.keys("edit.cut").isEmpty)
        #expect(m.changes == ["layer.flatten": ["cmd+x"], "edit.cut": []])
        // back at the defaults nothing is left over
        m.set("layer.flatten", [])
        m.set("edit.cut", [key("cmd+x")])
        #expect(m.isDefault && m == .defaults)
    }

    @Test func oneKeyOfSeveralIsLost() {
        var m = PSKeymap()
        m.set("layer.flatten", [key("shift+cmd+=")])
        #expect(m.keys("view.zoomIn") == [key("cmd+=")])
    }

    @Test func toolsShareALetterOnlyInTheirGroup() {
        var m = PSKeymap()
        #expect(m.others(using: key("b"), than: "tool:pencil").isEmpty)
        #expect(m.others(using: key("v"), than: "tool:brush").map(\.id) == ["tool:move", "tool:artboard"])
        m.set("tool:pencil", [key("n")])
        #expect(m.letter(tool: "pencil") == "n" && m.letter(tool: "brush") == "b" && m.letter(tool: "blur") == nil)
        m.set("tool:rotateView", [key("h")])                    // Hand and Rotate View are one group
        #expect(m.letter(tool: "hand") == "h" && m.letter(tool: "rotateView") == "h" && m.command(for: key("r")) == nil)
        m.set("tool:eraser", [key("d")])
        #expect(m.keys("tool.defaultColors").isEmpty)
    }

    @Test func filesCanSayAnything() {
        let m = PSKeymap(changes: [
            "future.command": ["cmd+x"],                        // unknown: kept, ignored
            "edit.copy": ["banana", "cmd+tab"],                 // nothing usable: its default
            "edit.paste": ["banana", "ctrl+cmd+v"],             // the good one
            "layer.flatten": ["cmd+l", "cmd+l"],                // takes Levels' key, once
            "image.trim": ["cmd+l"],                            // so does this: only one gets it
            "tool:brush": ["n", "m"],                           // a tool has one letter
        ])
        #expect(m.changes["future.command"] == ["cmd+x"])
        #expect(m.keys("edit.cut") == [key("cmd+x")] && m.keys("edit.copy") == [key("cmd+c")] && m.keys("edit.paste") == [key("ctrl+cmd+v")])
        #expect(m.keys("image.levels").isEmpty && m.keys("layer.flatten") + m.keys("image.trim") == [key("cmd+l")])
        #expect(m.letter(tool: "brush") == "n" && m.letter(tool: "rectMarquee") == "m")
        var seen: [PSKeyCombo: PSCommand] = [:]
        for c in PSCommandTable.all { for k in m.keys(c.id) {
            if let o = seen[k] { #expect(PSKeymap.share(o, c), "\(k): \(o.id), \(c.id)") }
            seen[k] = c
        } }
    }

    // MARK: The editor and its files

    @Test func conflictsAreSaidThenAccepted() throws {
        try editor { store in
            var e = PSShortcutEditor(store: store)
            let p = try e.propose(key("cmd+x"), for: "layer.flatten")
            #expect(p.warning == "⌘X is already in use and will be removed from Edit ▸ Cut if accepted.")
            #expect(e.map.isDefault)
            e.accept(p)
            #expect(e.map.keys("layer.flatten") == [key("cmd+x")] && e.map.keys("edit.cut").isEmpty && e.title == "Photon Defaults (modified)")
            #expect(try e.propose(key("v"), for: "tool:brush").warning == "V is already in use and will be removed from Move Tool and Artboard Tool if accepted.")
            // Use Default takes the key back, and says so
            let d = try e.proposeDefault(for: "edit.cut")
            #expect(d.warning == "⌘X is already in use and will be removed from Layer ▸ Flatten Image if accepted.")
            e.accept(d)
            #expect(e.map.keys("edit.cut") == [key("cmd+x")] && e.map.keys("layer.flatten").isEmpty && !e.isModified)
            e.undo(); e.undo()
            #expect(e.map.isDefault && !e.canUndo && !e.hasChanges)
            #expect(throws: PSShortcutProblem.self) { try e.propose(key("k"), for: "edit.cut") }
            #expect(throws: PSShortcutProblem("There's no command “nope”.")) { try e.propose(key("cmd+k"), for: "nope") }
            #expect(throws: PSShortcutProblem("The keys of “Fill with Background” can't be changed.")) { try e.propose(key("cmd+k"), for: "edit.fillBackground") }
        }
    }

    @Test func addingReplacingAndRemoving() throws {
        try editor { store in
            var e = PSShortcutEditor(store: store)
            e.accept(try e.propose(key("f3"), for: "file.save"))
            #expect(e.map.keys("file.save") == [key("cmd+s"), key("f3")])
            e.accept(try e.propose(key("f4"), for: "file.save", replacing: key("cmd+s")))
            #expect(e.map.keys("file.save") == [key("f4"), key("f3")])
            try e.remove(key("f4"), from: "file.save")
            #expect(e.map.keys("file.save") == [key("f3")])
            try e.remove(from: "file.save")
            #expect(e.map.keys("file.save").isEmpty && e.map.isChanged("file.save"))
            e.accept(try e.propose(key("n"), for: "tool:brush"))
            #expect(e.map.keys("tool:brush") == [key("n")])
        }
    }

    @Test func nothingIsWrittenBeforeOK() throws {
        try editor { store in
            var e = PSShortcutEditor(store: store)
            e.accept(try e.propose(key("f3"), for: "file.save"))
            try e.save(as: "Mine")
            #expect(!FileManager.default.fileExists(atPath: store.folder.path) && e.title == "Mine")
            try e.commit()
            var f = PSShortcutEditor(store: store)
            #expect(f.names == ["Photon Defaults", "Mine"] && f.title == "Mine" && f.map == e.map && !f.hasChanges)
            f.accept(try f.propose(key("f4"), for: "file.save"))
            #expect(f.title == "Mine (modified)")
            try f.commit()                                       // OK without saving the set: in use, still modified
            var g = PSShortcutEditor(store: store)
            #expect(g.title == "Mine (modified)" && g.map.keys("file.save").count == 3)
            g.reset()
            #expect(g.title == "Mine" && g.map.keys("file.save").count == 2)
            try g.use("photon defaults")
            #expect(g.map.isDefault && !g.isUserSet && g.title == "Photon Defaults")
        }
    }

    @Test func setsAreSavedChangedAndDeleted() throws {
        try editor { store in
            var e = PSShortcutEditor(store: store)
            #expect(throws: PSShortcutProblem.self) { try e.save(as: " photon defaults ") }
            #expect(throws: PSShortcutProblem.self) { try e.save(as: "  ") }
            #expect(throws: PSShortcutProblem.self) { try e.use("nope") }
            #expect(throws: PSShortcutProblem.self) { try e.delete("Photon Defaults") }
            e.accept(try e.propose(key("f3"), for: "file.save"))
            try e.save(as: "A/B: one")
            try e.commit()
            e.accept(try e.propose(key("f4"), for: "file.save"))
            try e.save(as: "a/b: ONE")                           // the same set, whatever the case
            try e.commit()
            #expect(store.sets().mapValues { $0["file.save"]?.count } == ["A/B: one": 3])
            try e.delete("A/B: one")
            #expect(e.title == "Photon Defaults" && store.sets().count == 1)
            e.undo()
            #expect(e.title == "A/B: one" && !e.hasChanges)
            try e.delete("A/B: one")
            try e.commit()
            #expect(store.sets().isEmpty && store.current() == .init())
        }
    }

    @Test func damagedAndNewerFiles() throws {
        try editor { store in
            let sets = store.folder.appendingPathComponent("Sets")
            try FileManager.default.createDirectory(at: sets, withIntermediateDirectories: true)
            func put(_ s: String, _ u: URL) throws { try Data(s.utf8).write(to: u) }
            try put("{ not json", store.folder.appendingPathComponent("Current.json"))
            try put("[1, 2]", sets.appendingPathComponent("Broken.json"))
            try put(#"{"version": 9, "name": "Newer", "extra": {"a": 1}, "shortcuts": {"edit.cut": ["cmd+k", 5], "warp.drive": ["cmd+j"], "file.new": "f3", "file.open": 7}}"#,
                    sets.appendingPathComponent("Newer.json"))
            var e = PSShortcutEditor(store: store)
            #expect(e.map.isDefault && e.names == ["Photon Defaults", "Newer"])
            try e.use("Newer")
            #expect(e.map.keys("edit.cut") == [key("cmd+k")] && e.map.keys("file.new") == [key("f3")] && e.map.keys("file.open") == [key("cmd+o")])
            #expect(e.map.keys("edit.preferences").isEmpty && e.map.keys("layer.viaCopy") == [key("cmd+j")])
            // a set called like the damaged file doesn't write over it
            try e.save(as: "Broken")
            try e.commit()
            #expect(try String(contentsOf: sets.appendingPathComponent("Broken.json"), encoding: .utf8) == "[1, 2]")
            #expect(store.sets()["Broken"]?["warp.drive"] == ["cmd+j"])
            // the set the keys came from is gone: they're changes to the defaults
            try put(#"{"set": "Gone", "shortcuts": {"file.new": ["f3"]}}"#, store.folder.appendingPathComponent("Current.json"))
            #expect(PSShortcutEditor(store: store).title == "Photon Defaults (modified)")
        }
    }

    // MARK: Summarize

    @Test func summary() {
        var m = PSKeymap()
        m.set("layer.flatten", [key("cmd+x")])
        let h = PSShortcutSummary.html(m, set: "R&D <1>")
        #expect(h.contains("<h1>R&amp;D &lt;1&gt;</h1>"))
        #expect(h.contains("Flatten Image</td><td class=\"changed\">⌘X</td>") && h.contains("<td>Cut</td><td class=\"changed\">none</td>"))
        #expect(h.contains("Brush Tool</td><td>B</td>") && h.contains("Layer Mask</td></tr>") && h.contains("⌥-click mask thumbnail"))
        for c in PSCommandTable.all { #expect(h.contains(PSShortcutSummary.escape(c.title)), "\(c.id)") }
    }
}
