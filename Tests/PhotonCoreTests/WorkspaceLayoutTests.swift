import Foundation
import Testing
@testable import PhotonCore

private let P = PanelID.self

struct WorkspaceLayoutTests {
    private var develop: WorkspaceLayout { WorkspaceLayout.builtIn(.lightroom, "Develop")! }

    /// Every panel of the layout's mode appears exactly once across docks, floats and closed.
    private func isComplete(_ l: WorkspaceLayout) -> Bool {
        let all = l.left.panels + l.right.panels + l.floating.map(\.id) + l.closed
        let known = PanelID.panels(for: l.mode)
        return all.count == known.count && Set(all) == Set(known)
    }

    @Test func builtInsAreCompleteAndDistinct() {
        #expect(WorkspaceLayout.builtIns.filter { $0.mode == .lightroom }.map(\.name) == ["Develop", "Develop Classic", "Color", "Minimal"])
        #expect(WorkspaceLayout.builtIns.filter { $0.mode == .photoshop }.map(\.name) == ["Essentials", "Photography", "Retouch"])
        for b in WorkspaceLayout.builtIns {
            #expect(isComplete(b.layout), "\(b.name)")
            #expect(b.layout.mode == b.mode)
        }
        // Lightroom: filmstrip, no tall tool bar, the tool strip under the histogram, Layers closed
        let lr = develop
        #expect(lr.left.panels == [P.navigator, P.presets, P.snapshots, P.history])
        #expect(Array(lr.right.panels.prefix(2)) == [P.histogram, P.toolStrip])
        #expect(!lr.toolBarVisible && lr.filmstripVisible)
        #expect(lr.placement(of: P.layers) == .closed)
        // Develop Classic: one dock
        let classic = WorkspaceLayout.builtIn(.lightroom, "Develop Classic")!
        #expect(classic.left.panels.isEmpty && !classic.left.visible)
        // Photoshop: tool bar, Properties + Layers + Adjustments + History, no filmstrip
        let ps = WorkspaceLayout.builtIn(.photoshop, "Essentials")!
        #expect(ps.right.panels == [P.properties, P.layers, P.adjustments, P.paths, P.character, P.paragraph, P.patterns, P.styles, P.history])
        #expect(ps.toolBarVisible && !ps.filmstripVisible)
        // Minimal: histogram and Basic, no filmstrip
        let minimal = WorkspaceLayout.builtIn(.lightroom, "Minimal")!
        #expect(minimal.right.panels.contains(P.basic) && minimal.right.panels.contains(P.histogram))
        #expect(!minimal.filmstripVisible)
    }

    @Test func photoshopModeHasNoLightroomPanels() {
        #expect(Set(PanelID.photoshop) == [P.navigator, P.cloneSource, P.toolPresets, P.histogram, P.properties, P.layers, P.channels, P.adjustments, P.paths, P.character, P.paragraph, P.characterStyles, P.paragraphStyles, P.glyphs, P.colorPicker, P.swatches, P.gradients, P.brushes, P.brushSettings, P.patterns, P.styles, P.layerComps, P.notes, P.history, P.info, P.actions])
        // Window ▸ Channels opens under Layers
        var l = WorkspaceLayout.builtIn(.photoshop, "Essentials")!
        l.show(P.channels)
        #expect(Array(l.right.panels.prefix(4)) == [P.properties, P.layers, P.channels, P.adjustments])
        for b in WorkspaceLayout.builtIns where b.mode == .photoshop {
            let ids = b.layout.left.panels + b.layout.right.panels + b.layout.floating.map(\.id) + b.layout.closed
            #expect(ids.allSatisfy { PanelID.photoshop.contains($0) }, "\(b.name)")
            #expect(!b.layout.filmstripVisible && b.layout.toolBarVisible)
        }
        // Photography adds the histogram
        #expect(WorkspaceLayout.builtIn(.photoshop, "Photography")!.right.panels.first == P.histogram)
        // Lightroom keeps every panel
        #expect(PanelID.panels(for: .lightroom) == PanelID.all)
    }

    @Test func savedPhotoshopWorkspacesDropLightroomPanels() throws {
        // a Photoshop layout saved before the modes had their own panels
        var old = WorkspaceLayout(mode: .photoshop, left: DockLayout(panels: [P.presets, P.toneCurve, P.hsl]),
                                  right: DockLayout(panels: [P.histogram, P.basic, P.layers, P.history]))
        old.collapsed = [P.calibration, P.layers]
        var s = WorkspaceStore(mode: .photoshop)
        s.states[WorkspaceStore.key(.photoshop, "Essentials")] = old
        s.custom = [CustomWorkspace(mode: .photoshop, name: "Mine", layout: old)]
        let back = try WorkspaceStore.decoded(s.encoded())
        for l in [back.layout(.photoshop, "Essentials"), back.custom[0].layout, back.layout(.photoshop, "Mine")] {
            #expect(l.left.panels.isEmpty)
            #expect(l.right.panels == [P.histogram, P.layers, P.history])
            #expect(l.collapsed == [P.layers])
            #expect(isComplete(l))
        }
        // Lightroom layouts keep theirs
        #expect(back.layout(.lightroom, "Develop").right.panels.contains(P.basic))
    }

    @Test func reorderWithinADock() {
        var l = develop
        l.move(P.crop, to: .right, before: P.basic)
        let i = l.right.panels.firstIndex(of: P.crop)!
        #expect(l.right.panels[i + 1] == P.basic)
        #expect(isComplete(l))
        // to the end
        l.move(P.histogram, to: .right)
        #expect(l.right.panels.last == P.histogram)
        // before itself: nothing changes
        let before = l
        l.move(P.basic, to: .right, before: P.basic)
        #expect(l == before)
    }

    @Test func moveToTheOtherDockShowsIt() {
        var l = WorkspaceLayout.builtIn(.lightroom, "Develop Classic")!
        #expect(!l.left.visible)
        l.move(P.history, to: .left)
        #expect(l.left.panels == [P.history] && l.left.visible)
        #expect(!l.right.panels.contains(P.history))
        #expect(l.placement(of: P.history) == .docked(.left, index: 0))
        #expect(isComplete(l))
    }

    @Test func closeAndReopenReturnsHome() {
        var l = develop
        l.close(P.snapshots)
        #expect(l.placement(of: P.snapshots) == .closed)
        #expect(!l.isShowing(P.snapshots))
        l.show(P.snapshots)
        // back in the left dock, between Presets and History (canonical order)
        #expect(l.left.panels == [P.navigator, P.presets, P.snapshots, P.history])
        // toggle closes, toggle again reopens
        l.toggle(P.toneCurve)
        #expect(!l.isOpen(P.toneCurve))
        l.toggle(P.toneCurve)
        #expect(l.homeDock(of: P.toneCurve) == .right && l.isShowing(P.toneCurve))
        let i = l.right.panels.firstIndex(of: P.toneCurve)!
        #expect(l.right.panels[i - 1] == P.basic)
        // a closed panel with no home opens on the right
        l.show(P.adjustments)
        #expect(l.homeDock(of: P.adjustments) == .right)
        #expect(isComplete(l))
    }

    @Test func togglingAPanelInAHiddenDockShowsTheDock() {
        var l = develop
        l.setDockVisible(.left, false)
        #expect(!l.isShowing(P.presets) && l.isOpen(P.presets))
        l.toggle(P.presets)
        #expect(l.left.visible && l.left.panels.contains(P.presets))
    }

    @Test func floatAndDock() {
        var l = develop
        l.float(P.history, frame: PanelFrame(x: 10, y: 20, width: 300, height: 400))
        #expect(l.placement(of: P.history) == .floating)
        #expect(l.floating == [FloatingPanel(id: P.history, frame: PanelFrame(x: 10, y: 20, width: 300, height: 400), home: .left)])
        l.setFloatingFrame(P.history, PanelFrame(x: 50, y: 60, width: 320, height: 500))
        #expect(l.floating[0].frame?.x == 50)
        l.dockPanel(P.history)
        #expect(l.left.panels.last == P.history && l.floating.isEmpty)
        // closing a float, then reopening, returns it to its dock
        l.float(P.basic)
        l.close(P.basic)
        #expect(l.placement(of: P.basic) == .closed)
        l.show(P.basic)
        #expect(l.homeDock(of: P.basic) == .right && l.isShowing(P.basic))
        #expect(isComplete(l))
    }

    @Test func widthsAndHeightsClamp() {
        var l = develop
        l.setWidth(.right, 50)
        #expect(l.right.width == WorkspaceLayout.minDockWidth)
        l.setWidth(.right, 9000)
        #expect(l.right.width == WorkspaceLayout.maxDockWidth)
        l.setWidth(.left, .nan)
        #expect(l.left.width == WorkspaceLayout.defaultDockWidth)
        l.setFilmstripHeight(10)
        #expect(l.filmstripHeight == WorkspaceLayout.minFilmstripHeight)
        l.setFilmstripHeight(1000)
        #expect(l.filmstripHeight == WorkspaceLayout.maxFilmstripHeight)
    }

    @Test func docksShrinkToKeepTheCanvas() {
        var l = develop
        l.setWidth(.left, 600); l.setWidth(.right, 600)
        // plenty of room: as set
        #expect(l.dockWidths(available: 2400) == (600, 600))
        // a 1000-pt window: both shrink in proportion, never below the minimum
        let w = l.dockWidths(available: 956)
        #expect(w.left == w.right && w.left >= WorkspaceLayout.minDockWidth)
        #expect(w.left + w.right <= 956 - WorkspaceLayout.minCanvasWidth)
        // too small to keep the canvas: the docks stop at their minimum
        #expect(l.dockWidths(available: 600) == (WorkspaceLayout.minDockWidth, WorkspaceLayout.minDockWidth))
        // hidden docks take nothing
        l.setDockVisible(.left, false)
        #expect(l.dockWidths(available: 2400).left == 0)
        #expect(l.dockWidths(available: 1400, leftShown: false, rightShown: false) == (0, 0))
    }

    @Test func dropIndex() {
        let mids = [50.0, 150, 250]
        #expect(WorkspaceLayout.dropIndex(pointerY: 10, cardMidYs: mids) == 0)
        #expect(WorkspaceLayout.dropIndex(pointerY: 100, cardMidYs: mids) == 1)
        #expect(WorkspaceLayout.dropIndex(pointerY: 999, cardMidYs: mids) == 3)
        #expect(WorkspaceLayout.dropIndex(pointerY: 0, cardMidYs: []) == 0)
    }

    @Test func normalizeRepairsBadData() {
        var l = WorkspaceLayout()
        l.right.panels = [P.basic, P.basic, "nonsense", P.hsl]
        l.left.panels = [P.hsl]
        l.right.width = -5
        let n = l.normalized()
        // duplicates and unknown ids go; the first place a panel appears (left dock first) wins
        #expect(n.left.panels == [P.hsl])
        #expect(n.right.panels == [P.basic])
        #expect(n.right.width == WorkspaceLayout.minDockWidth)
        #expect(isComplete(n))
    }

    @Test func layoutJSONRoundTripAndOldSaves() throws {
        var l = develop
        l.float(P.history, frame: PanelFrame(x: 1, y: 2, width: 3, height: 4))
        l.toggleCollapsed(P.basic)
        l.setFilmstripHeight(150)
        let data = try JSONEncoder().encode(l)
        #expect(try JSONDecoder().decode(WorkspaceLayout.self, from: data) == l)
        // a save from before modes / chrome toggles still loads, with defaults
        let old = #"{"left":{"panels":["presets"],"width":300,"visible":true},"right":{"panels":["basic"],"width":330,"visible":true}}"#
        let o = try JSONDecoder().decode(WorkspaceLayout.self, from: Data(old.utf8))
        #expect(o.left.panels == ["presets"] && o.right.width == 330)
        #expect(o.filmstripVisible && o.filmstripHeight == WorkspaceLayout.defaultFilmstripHeight)
        #expect(isComplete(o.normalized()))
    }
}

struct WorkspaceStoreTests {
    @Test func defaultsPerMode() {
        var s = WorkspaceStore()
        #expect(s.mode == .lightroom && s.current == "Develop")
        #expect(s.layout == WorkspaceLayout.builtIn(.lightroom, "Develop"))
        s.switchMode(.photoshop)
        #expect(s.current == "Essentials" && s.layout.mode == .photoshop)
    }

    @Test func changesPersistIntoTheActiveWorkspaceAndResetRestores() {
        var s = WorkspaceStore()
        s.layout.setWidth(.right, 420)
        s.layout.close(PanelID.history)
        #expect(s.layout.right.width == 420)
        s.switchTo("Develop Classic")
        #expect(s.layout.right.width == WorkspaceLayout.defaultDockWidth)
        s.switchTo("Develop")
        #expect(s.layout.right.width == 420 && !s.layout.isOpen(PanelID.history))
        s.reset()
        #expect(s.layout == WorkspaceLayout.builtIn(.lightroom, "Develop"))
    }

    @Test func eachModeKeepsItsOwnLastWorkspaceAndLayout() throws {
        var s = WorkspaceStore()
        s.switchTo("Color")
        s.layout.setWidth(.right, 380)
        s.switchMode(.photoshop)
        s.switchTo("Retouch")
        s.layout.float(PanelID.layers)
        s.switchMode(.lightroom)
        #expect(s.current == "Color" && s.layout.right.width == 380)
        s.switchMode(.photoshop)
        #expect(s.current == "Retouch" && s.layout.placement(of: PanelID.layers) == .floating)
        // switching to a workspace of the other mode by name switches mode too
        let r1 = s.switchTo("Minimal"); #expect(r1)
        #expect(s.mode == .lightroom && s.current == "Minimal")
        let r2 = s.switchTo("No Such Workspace"); #expect(!r2)
        // the whole store survives a JSON round trip
        let back = try WorkspaceStore.decoded(s.encoded())
        #expect(back == s)
        var b = back
        b.switchMode(.photoshop)
        #expect(b.current == "Retouch" && b.layout.placement(of: PanelID.layers) == .floating)
    }

    @Test func newResetAndDeleteCustomWorkspaces() {
        var s = WorkspaceStore()
        s.layout.move(PanelID.history, to: .right)
        s.layout.setWidth(.right, 450)
        let r3 = s.saveNew("Develop"); #expect(!r3)                // built-in name
        let r4 = s.saveNew("   "); #expect(!r4)
        let r5 = s.saveNew(" Mine "); #expect(r5)
        #expect(s.current == "Mine" && s.names(.lightroom).last == "Mine")
        #expect(!s.names(.photoshop).contains("Mine"))
        #expect(s.layout.right.width == 450)
        // later changes persist, Reset returns to how it was saved
        s.layout.setWidth(.right, 300)
        s.reset()
        #expect(s.layout.right.width == 450 && s.layout.right.panels.last == PanelID.history)
        // the built-in it came from is untouched by Mine's changes but kept its own edits
        s.switchTo("Develop")
        #expect(s.layout.right.width == 450)
        // built-ins can't be deleted; deleting the active custom one falls back to the default
        let r6 = s.delete("Develop"); #expect(!r6)
        s.switchTo("Mine")
        let r7 = s.delete("Mine"); #expect(r7)
        #expect(s.current == "Develop" && !s.exists(.lightroom, "Mine"))
        // the same name can exist in both modes
        s.switchMode(.photoshop)
        let r8 = s.saveNew("Mine"); #expect(r8)
        #expect(s.exists(.photoshop, "Mine") && !s.exists(.lightroom, "Mine"))
    }

    @Test func savedLayoutKeepsItsMode() {
        var s = WorkspaceStore(mode: .photoshop)
        var l = s.layout
        l.mode = .lightroom                         // a stray mode can't move a layout across
        s.layout = l
        #expect(s.layout.mode == .photoshop)
    }

    @Test func theTimelineIsRememberedAndClosedInOldLayouts() throws {
        var l = WorkspaceLayout.builtIn(.photoshop, "Essentials")!
        #expect(!l.timelineVisible && !l.measurementLogVisible)
        l.timelineVisible = true; l.measurementLogVisible = true
        let data = try JSONEncoder().encode(l)
        #expect(try JSONDecoder().decode(WorkspaceLayout.self, from: data).timelineVisible && JSONDecoder().decode(WorkspaceLayout.self, from: data).measurementLogVisible)
        var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["timelineVisible"] = nil; old["measurementLogVisible"] = nil
        #expect(try !JSONDecoder().decode(WorkspaceLayout.self, from: JSONSerialization.data(withJSONObject: old)).timelineVisible)
    }
}
