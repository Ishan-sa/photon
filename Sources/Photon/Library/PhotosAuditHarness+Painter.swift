import AppKit
import PhotonCore

/// The Painter (⌥⌘K) in the audit suite: real key presses and mouse events on the Grid's cells.
extension PhotosAuditSuite {
    func painter() async {
        let photos = ["a.jpg", "b.jpg", "c.jpg", "d.jpg"]
        m.open(folder("painter", photos))
        await wait("the painter folder") { self.m.items.count == 4 }
        m.goToGrid()
        let cell = m.gridCellSize
        m.gridCellSize = 120            // the four photos in one row
        defer { m.gridCellSize = cell }
        await settle()
        let p = m.painter
        func spot(_ n: String, _ x: CGFloat = 0.5, _ y: CGFloat = 0.45) -> CGPoint {
            guard let id = item(n)?.id, let r = GridCellFrames.frame(id, strip: false) else { check(false, "painter: \(n) isn't on screen"); return .zero }
            return CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y)
        }
        func mark<T>(_ f: (LibraryMetadata) -> T) -> [T] { photos.compactMap { item($0).map { f(self.m.metadata($0.id)) } } }
        func press(_ k: String) async { LibraryHarness.press(k); await settle(250) }
        func click(_ n: String, _ x: CGFloat = 0.5, _ y: CGFloat = 0.45) async { await LRMouseHarness.click(at: spot(n, x, y), count: 1); await settle(250) }
        func drag(_ a: String, _ b: String, _ mods: NSEvent.ModifierFlags = []) async { await LRMouseHarness.drag(from: spot(a), to: spot(b), mods: mods); await settle(250) }

        check(Set(photos.map { spot($0).y }).count == 1, "the four photos are in one row")
        pick("a.jpg")
        await press("cmd+opt+k")
        check(p.isActive(m), "⌥⌘K takes the Painter in hand")

        // nothing typed: nothing painted
        p.paint = .keywords; p.keywords = " "
        await drag("a.jpg", "c.jpg")
        check(mark(\.keywords) == [[], [], [], []] && !p.isPainting, "with no keywords typed a drag paints nothing")

        // keywords across three photos: one step, the selection as it was
        p.keywords = "Dubai, pool"
        await drag("a.jpg", "c.jpg")
        check(mark { Set($0.keywords) } == [["Dubai", "pool"], ["Dubai", "pool"], ["Dubai", "pool"], []], "a drag puts the keywords on the three photos it crosses: \(mark(\.keywords))")
        check(m.selection == [item("a.jpg")!.id], "and leaves the selection alone")
        m.undoLast()
        check(mark(\.keywords) == [[], [], [], []], "one ⌘Z takes the whole drag back: \(mark(\.keywords))")
        m.redoLast()
        check(mark(\.keywords.count) == [2, 2, 2, 0], "⇧⌘Z puts it on again: \(mark(\.keywords.count))")
        p.keywords = "Dubai"
        await drag("b.jpg", "c.jpg", .option)
        check(mark(\.keywords) == [["Dubai", "pool"], ["pool"], ["pool"], []], "with ⌥ it erases that keyword only: \(mark(\.keywords))")

        // a click anywhere in a cell paints: its own stars and flag don't take it
        p.paint = .rating; p.rating = 4
        await click("b.jpg")
        await click("d.jpg", 0.09, 0.92)
        check(mark(\.rating) == [0, 4, 0, 4], "a click paints the rating, also on a cell's own stars: \(mark(\.rating))")
        p.paint = .label; p.label = .green
        await click("c.jpg")
        p.paint = .flag; p.flag = .reject
        await click("c.jpg")
        check(mark(\.label)[2] == .green && mark(\.flag) == [.none, .none, .reject, .none], "a label and a flag: \(mark(\.label)), \(mark(\.flag))")
        m.undoLast()
        check(mark(\.flag)[2] == .none && mark(\.label)[2] == .green, "⌘Z takes back the last one only")

        // a metadata preset: its texts and keywords, and only those come off with ⌥
        try? MetadataPresetStore().save(MetadataPreset(name: "Studio Work", texts: PhotoTexts(copyright: "© Sample"), keywords: ["studio"]))
        MetadataPresetList.shared.reload()
        p.paint = .metadata; p.metadataPreset = nil
        await click("a.jpg")
        check(m.metadata(item("a.jpg")!.id).texts.isEmpty, "no metadata preset chosen: nothing painted")
        p.metadataPreset = "Studio Work"
        await drag("a.jpg", "c.jpg")
        check(mark(\.texts.copyright) == ["© Sample", "© Sample", "© Sample", nil] && mark { $0.keywords.contains("studio") } == [true, true, true, false], "a metadata preset on three photos: \(mark(\.keywords))")
        await drag("a.jpg", "b.jpg", .option)
        check(mark(\.texts.copyright) == [nil, nil, "© Sample", nil] && mark(\.keywords)[0] == ["Dubai", "pool"], "⌥ takes it off two: \(mark(\.keywords))")
        m.undoLast(); m.undoLast()
        check(mark { !$0.texts.isEmpty || $0.keywords.contains("studio") } == [false, false, false, false], "two strokes, two steps back")
        // the Metadata panel's and the right-click menu's
        pick("d.jpg")
        if case .submenu(let l)? = LRContextMenu.photo(m, item("d.jpg")!, place: .grid).first(where: { $0.title == "Metadata Presets" })?.kind, case .action(let run)? = l.first?.kind { run() }
        let d = m.metadata(item("d.jpg")!.id)
        check(d.texts.copyright == "© Sample" && d.keywords == ["studio"] && MetadataPresetList.shared.named("studio work")?.isOn(d, texts: m.texts(item("d.jpg")!)) == true, "right-click ▸ Metadata Presets puts it on: \(d.keywords)")
        m.undoLast()
        check(m.metadata(item("d.jpg")!.id).texts.isEmpty, "⌘Z takes it off")

        // settings and turns are written when the button comes up, one step for all
        if let preset = p.presets.first(where: { $0.apply(to: EditSettings()) != EditSettings() }) {
            p.paint = .settings; p.preset = nil
            await click("a.jpg")
            check(m.settings(for: item("a.jpg")!.id).isDefault, "no preset chosen: nothing painted")
            p.preset = preset.id
            await drag("a.jpg", "d.jpg")
            check(photos.allSatisfy { !self.m.settings(for: self.item($0)!.id).isDefault }, "“\(preset.name)” is on the four photos: \(photos.filter { !self.m.settings(for: self.item($0)!.id).isDefault })")
            await drag("a.jpg", "b.jpg", .option)
            check(!m.settings(for: item("a.jpg")!.id).isDefault, "settings have no eraser")
            m.undoLast()
            check(photos.allSatisfy { self.m.settings(for: self.item($0)!.id).isDefault }, "and one ⌘Z takes it off all of them")
        } else { check(false, "painter: no preset to paint") }
        func turns() -> [Int] { photos.map { self.m.settings(for: self.item($0)!.id).quarterTurns } }
        p.paint = .rotation; p.turn = .right
        await drag("b.jpg", "c.jpg")
        check(turns() == [0, 1, 1, 0], "a drag turns two photos right: \(turns())")
        await drag("c.jpg", "d.jpg", .option)
        check(turns() == [0, 1, 0, 3], "turns right, and left with ⌥: \(turns())")
        m.undoLast(); m.undoLast()
        check(turns() == [0, 0, 0, 0], "two strokes, two steps back: \(turns())")

        // the target collection: the Quick Collection, then one of the user's
        p.paint = .target
        await drag("a.jpg", "b.jpg")
        check(mark(\.quick) == [true, true, false, false], "the Quick Collection when there's no other target: \(mark(\.quick))")
        let c = m.collections
        if let id = c.change(m, { try $0.create("Painted", kind: .collection) }) {
            c.toggleTarget(id, model: m)
            await click("d.jpg")
            check(c.lib[id]?.photos.count == 1, "a click adds to the target collection: \(c.lib[id]?.photos.count ?? -1)")
            await LRMouseHarness.click(at: spot("d.jpg"), count: 1, mods: .option); await settle(400)
            check(c.lib[id]?.photos.isEmpty == true, "and ⌥ takes it out")
            c.toggleTarget(id, model: m)
        } else { check(false, "painter: no collection made") }

        // a filter that takes painted photos away
        p.paint = .flag; p.flag = .pick
        m.updateFilter { $0.flags = [.none] }
        await settle(300)
        await click("a.jpg")
        check(names(m.visibleItems) == ["b.jpg", "c.jpg", "d.jpg"] && mark(\.flag) == [.pick, .none, .none, .none], "with “unflagged” filtered a click paints the one photo: \(mark(\.flag))")
        m.updateFilter { $0 = LibraryFilter() }
        await settle(300)

        await press("esc")
        check(!p.isOn && m.viewLayout == .grid, "Esc puts the Painter down")
        await click("b.jpg")          // (not a drag: with the can down that starts a real one, over every screen)
        check(mark(\.flag) == [.pick, .none, .none, .none], "and the photos aren't painted any more")
    }
}
