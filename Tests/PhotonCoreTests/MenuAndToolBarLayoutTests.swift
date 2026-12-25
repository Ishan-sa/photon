import Foundation
import Testing
@testable import PhotonCore

struct MenuAndToolBarLayoutTests {
    // MARK: Menus

    @Test func commandsAreNamedByIdPlaceOrMenu() throws {
        #expect(try MenuLayout.ids(named: "edit.cut") == ["edit.cut"])
        #expect(try MenuLayout.ids(named: "Edit > fill") == ["edit.fill"])
        #expect(try MenuLayout.ids(named: "Layer ▸ Layer Mask").contains("layerMask.apply"))
        #expect(throws: PresetProblem.self) { try MenuLayout.ids(named: "Edit ▸ Nothing") }
        #expect(throws: PresetProblem.self) { try MenuLayout.ids(named: "tool:move") }
        #expect(throws: PresetProblem.self) { try MenuLayout.ids(named: "") }
    }

    @Test func aMenuHidesWhenAllOfItIsHidden() throws {
        var m = MenuLayout()
        let ids = try MenuLayout.ids(named: "Edit ▸ Purge")
        m.show(false, Array(ids.dropLast()))
        #expect(!m.hides(["Edit", "Purge"]))
        m.show(false, ids)
        #expect(m.hides(["Edit", "Purge"]) && !m.hides(["Edit"]) && !m.hides(["Nowhere"]))
        m.show(true, ids)
        #expect(m == .defaults)
    }

    @Test func menuSetsGoToDiskAndBack() throws {
        let dir = PresetMergeTests.folder(), store = MenuLayout.store(in: dir)
        var e = NamedSetEditor(store: store)
        #expect(e.names == ["Photon Defaults"] && !e.isModified)
        e.change { $0.show(false, ["edit.fill"]); $0.color(.blue, ["edit.cut"]) }
        #expect(e.title == "Photon Defaults (modified)" && e.hasChanges)
        try e.save(as: "Retouching")
        #expect(throws: PresetProblem.self) { try e.save(as: "photon defaults") }
        #expect(store.sets().isEmpty)                                        // nothing before OK
        try e.commit()
        #expect(store.current().set == "Retouching" && store.current().value.hidden == ["edit.fill"] && store.current().value.colors == ["edit.cut": .blue])
        var f = NamedSetEditor(store: store)
        #expect(f.isUserSet && !f.isModified && !f.hasChanges)
        f.restoreDefaults()
        #expect(f.value == .defaults && f.names.count == 2)
        f.undo()
        #expect(f.setName == "Retouching")
        try f.use("Photon Defaults")
        try f.commit()
        #expect(store.current().value == .defaults && store.sets().keys.sorted() == ["Retouching"])
    }

    @Test func whatPhotonDoesntKnowIsLeftOut() throws {
        let v = try JSONDecoder().decode(MenuLayout.self, from: Data(#"{"hidden":["edit.cut","no.such","tool:move"],"colors":{"edit.cut":"red","edit.copy":"plaid","x":"blue"}}"#.utf8)).checked
        #expect(v.hidden == ["edit.cut"] && v.colors == ["edit.cut": .red])
    }

    // MARK: Tool bar

    @Test func toolsMoveBetweenGroupsAndLists() {
        var t = ToolBarLayout()
        t.move(["lasso"], intoGroupOf: "move", before: "artboard")
        #expect(t.toolbar[0] == ["move", "lasso", "artboard"])
        t.move(["frame"], to: .extras)
        #expect(t.extras == [["frame"]] && t.isExtra("frame") && !t.toolbar.contains { $0.isEmpty })
        t.move(["zoom", "hand"], to: .toolbar, before: "move")
        #expect(t.toolbar[0] == ["zoom", "hand"] && t.toolbar.last == ["rotateView"])
        #expect(Set((t.toolbar + t.extras).flatMap { $0 }) == Set(ToolBarLayout.allTools))
        // onto itself, and tools there are not
        let same = t
        t.move(["zoom"], intoGroupOf: "zoom"); t.move(["nope"], to: .extras)
        #expect(t == same)
    }

    @Test func groupedToolsStayWhereTheFirstWas() {
        var t = ToolBarLayout()
        let i = t.place(of: "brush")!.group
        t.group(["pencil", "mixerBrush"])
        #expect(t.toolbar[i] == ["brush"] && t.toolbar[i + 1] == ["pencil", "mixerBrush"])
        t.group(["brush", "note"])
        #expect(t.toolbar[i] == ["brush", "note"] && t.toolbar[i + 1] == ["pencil", "mixerBrush"])
        t.group(["zoom"])
        #expect(t.toolbar.last == ["zoom"])
    }

    @Test func toolsSentAwayAndBackLandWhereTheyWere() {
        var t = ToolBarLayout()
        t.send(["polygonLasso"], to: .extras)
        t.send(["lasso", "magneticLasso"], to: .extras)
        #expect(t.extras == [["polygonLasso", "lasso", "magneticLasso"]])
        t.send(["polygonLasso", "lasso", "magneticLasso"], to: .toolbar)
        #expect(t.extras.isEmpty && t.toolbar[2] == ["polygonLasso", "lasso", "magneticLasso"] && t.toolbar.count == 21)
        t.send(["pencil"], to: .extras)
        t.send(["pencil"], to: .toolbar)
        #expect(t.place(of: "pencil")?.group == 8)
        t.clear()
        #expect(t.toolbar.isEmpty && t.extras.count == 21)
        t.send(ToolBarLayout.allTools, to: .toolbar)
        #expect(Set(t.toolbar.flatMap { $0 }) == Set(ToolBarLayout.allTools) && t.extras.isEmpty)
    }

    @Test func aToolIsAlwaysThereOnceWhateverTheFileSays() throws {
        let v = try JSONDecoder().decode(ToolBarLayout.self, from: Data(#"{"toolbar":[["move","move","ghost"],[],["pencil"]],"extras":[["move","lasso"]],"widgets":["colors","clock"]}"#.utf8)).checked
        let all = (v.toolbar + v.extras).flatMap { $0 }
        #expect(all.count == ToolBarLayout.allTools.count && Set(all).count == all.count)
        #expect(v.toolbar[0] == ["move", "artboard"] && v.toolbar[1] == ["pencil", "brush", "mixerBrush"] && v.extras == [["lasso", "polygonLasso", "magneticLasso"]])
        #expect(v.widgets == [.colors] && !v.disablesExtraShortcuts)
    }

    @Test func theLinesOfPhotonsBarAreWhereTheyWere() {
        let s = ToolBarLayout().toolbar.map(ToolBarLayout.section)
        #expect(s.indices.dropFirst().filter { s[$0] != s[$0 - 1] } == [1, 4, 6, 11, 15])
    }

    @Test func aToolBarFileLoadsUnderAFreeName() throws {
        let dir = PresetMergeTests.folder(), file = dir.appendingPathComponent("Theirs.json")
        var theirs = ToolBarLayout(); theirs.send(["count"], to: .extras); theirs.widgets = [.colors]
        try NamedSetStore<ToolBarLayout>.data(theirs, name: "Mine").write(to: file)
        var e = NamedSetEditor(store: ToolBarLayout.store(in: dir))
        e.change { $0.clear() }
        try e.save(as: "Mine")
        try e.load(file)
        #expect(e.setName == "Mine 2" && e.value == theirs && e.sets["Mine"]?.toolbar.isEmpty == true)
        try e.use("Mine")
        try e.load(file)
        #expect(e.setName == "Mine 2" && e.sets.count == 2)
        #expect(throws: PresetProblem.self) { try e.load(dir.appendingPathComponent("none.json")) }
        try e.commit()
        #expect(ToolBarLayout.store(in: dir).current().value == theirs)
    }

    @Test func toolsAreFoundByName() throws {
        #expect(try ToolBarLayout.tool(named: "Lasso Tool") == "lasso")
        #expect(try ToolBarLayout.tool(named: "rectangular marquee") == "rectMarquee")
        #expect(throws: PresetProblem.self) { try ToolBarLayout.tool(named: "hammer") }
    }
}
