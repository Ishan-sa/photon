import AppKit
import PhotonCore

/// `--lr-stacks-suite <scratch folder>`: Photo ▸ Stacking from the keys and the right-click menu, in a folder
/// and in a collection, on copies of an open photo. Leaves the collection's stack open in the Grid for the picture.
enum StacksHarness {
    @MainActor static func run(_ a: [String], model m: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-stacks-suite"), a.indices.contains(i + 1) else { return }
        let out = URL(fileURLWithPath: a[i + 1], isDirectory: true), fm = FileManager.default
        let shoot = out.appendingPathComponent("stacks")
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool, _ got: @autoclosure () -> String = "") { print(ok ? "PASS" : "FAIL", n, ok ? "" : got()); if ok { passed += 1 } else { failed += 1 } }
        func until(_ seconds: Double = 15, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
            return done()
        }
        func id(_ n: String) -> URL { m.items.first { $0.id.lastPathComponent == n + ".jpg" }?.id ?? shoot }
        func name(_ u: URL?) -> String { u?.deletingPathExtension().lastPathComponent ?? "-" }
        func shown() -> String { m.visibleItems.map { name($0.id) }.joined() }
        func select(_ s: String) { m.select(id(String(s.first!))); m.selection = Set(s.map { id(String($0)) }) }
        func press(_ k: String) async { LibraryHarness.press(k); try? await Task.sleep(for: .milliseconds(120)) }
        func menu(_ n: String, on photo: String) -> LRMenuItem? { m.items.first { $0.id == id(photo) }.flatMap { find(LRContextMenu.photo(m, $0, place: .grid), n) } }
        func choose(_ n: String, on photo: String) -> Bool {
            guard let i = menu(n, on: photo), i.enabled, case .action(let run) = i.kind else { return false }
            run(); return true
        }
        do {
            try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
            guard let from = m.items.first(where: { !$0.isVideo }) else { throw CocoaError(.fileNoSuchFile) }
            for n in "abcdef" { try fm.copyItem(at: from.master, to: shoot.appendingPathComponent("\(n).jpg")) }
        } catch { print("stacks suite: 0 passed, 1 failed (\(error))"); return }
        m.open(shoot)
        _ = await until { m.items.count == 6 }
        m.goToGrid()
        check("photos are open", shown() == "abcdef", shown())

        // in the folder
        select("dbe")
        await press("cmd+g")
        check("⌘G: one folded stack, the current photo on top", shown() == "acdf" && name(m.currentID) == "d" && m.stackPositions[id("b")].map { $0 == (2, 3) } == true, shown())
        await press("s")
        check("S opens it, its photos together under the top one", shown() == "acdbef", shown())
        select("e"); await press("shift+[")
        check("⇧[ moves up", shown() == "acdebf" && name(m.currentID) == "e", shown())
        await press("shift+]")
        check("⇧] moves down", shown() == "acdbef", shown())
        check("and neither rates the photo", m.metadata(id("e")).rating == 0 && name(m.currentID) == "e")
        await press("shift+s")
        check("⇧S: on top", shown() == "acedbf", shown())
        m.undoLast()
        check("⌘Z puts it back", shown() == "acdbef", shown())
        check("the menu knows what can move", !m.canStack(.moveDown) && m.canStack(.moveUp) && m.canStack(.split) && !m.canStack(.group))
        check("Split Stack at the last one", choose("Split Stack", on: "e") && shown() == "acdbef" && m.stackPositions[id("e")] == nil && m.stackPositions[id("b")]?.count == 2)
        m.undoLast()
        check("Remove from Stack: the next is the top", choose("Remove from Stack", on: "d") && shown() == "abecdf" && m.stackPositions[id("d")] == nil, shown())
        m.undoLast()
        m.dropInUserOrder(id("e"), gap: 3)
        check("dragged inside the open stack: a new place in it, the sort stays", shown() == "acdebf" && m.librarySort.criterion == .fileName, shown())
        select("e"); await press("s")
        check("S on a photo inside folds it, the top one current", shown() == "acdf" && name(m.currentID) == "d", shown() + " " + name(m.currentID))
        check("Sidecar has it", Sidecar.metadata(for: id("b"))?.stack.map { !$0.top && $0.place == 2 && $0.collapsed } == true)

        // a collection has its own
        let made = m.collections.change(m) { try $0.create("Stacks", kind: .collection, photos: "abcdef".map { shoot.appendingPathComponent("\($0).jpg") }) }
        guard let c = made else { print("stacks suite: \(passed) passed, \(failed + 1) failed (no collection)"); return }
        m.collections.show(c, model: m)
        _ = await until { m.collections.active == c && m.items.count == 6 }
        check("the folder's stack doesn't show in a collection", shown() == "abcdef", shown())
        select("cf")
        await press("cmd+g")
        check("⌘G there", shown() == "abcde" && m.collections.lib[c]?.stacks.count == 2 && Sidecar.metadata(for: id("c"))?.stack == nil, shown())
        m.undoLast()
        check("⌘Z there", shown() == "abcdef" && m.collections.lib[c]?.stacks.isEmpty == true, shown())
        m.redoLast()
        check("and again", shown() == "abcde", shown())
        m.stack(.expandAll)
        check("Expand All Stacks", shown() == "abcfde", shown())
        // a photo made from one of them goes on top of it there too
        try? fm.copyItem(at: id("f"), to: shoot.appendingPathComponent("g.jpg"))
        m.join([(PhotoItem(master: shoot.appendingPathComponent("g.jpg")), id("f"))], under: [id("f")])
        check("a new photo made from one is on top of the stack", shown() == "abdegcf" && m.stackPositions[id("g")].map { $0 == (1, 3) } == true, shown())

        let smart = m.collections.change(m) { try $0.create("All of them", kind: .smart, rules: SmartRuleGroup(rules: [SmartRule(.rating, .atLeast, "0")])) }
        if let s = smart {
            m.collections.show(s, model: m)
            _ = await until { m.collections.active == s && m.items.count >= 6 }
            let n = m.visibleItems.count
            select("ab"); m.stack(.group)
            check("a smart collection has no stacks, and takes none", n == m.items.count && m.visibleItems.count == n && m.stackPositions.isEmpty && !m.canStack(.group))
        }
        m.open(shoot)
        _ = await until { m.collections.active == nil && m.items.count == 7 }
        check("the folder's stack is as it was", shown() == "acdfg", shown())
        m.collections.show(c, model: m)
        _ = await until { m.collections.active == c }
        select("c")
        check("and the collection's", shown() == "abdegcf", shown())
        try? await Task.sleep(for: .milliseconds(600))
        print("stacks suite: \(passed) passed, \(failed) failed")
    }

    private static func find(_ items: [LRMenuItem], _ name: String) -> LRMenuItem? {
        for i in items {
            if case .action = i.kind, i.title.hasPrefix(name) { return i }
            if case .submenu(let sub) = i.kind, let f = find(sub, name) { return f }
        }
        return nil
    }
}
