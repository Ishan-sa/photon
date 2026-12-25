import Foundation
import Testing
@testable import PhotonCore

/// Lightroom's Photo ▸ Stacking, on letters for photos.
struct StackEditTests {
    /// "a b(c d e)f": photos in the order shown; brackets hold a stack, its top first (square: a folded one).
    struct Table: Equatable {
        var order: [String], stacks: [String: PhotoStack] = [:]
        init(_ s: String) {
            order = []
            var n = 0, at = 0, inside: String?, folded = false
            for ch in s where ch != " " {
                if ch == "(" || ch == "[" { n += 1; inside = "s\(n)"; at = 0; folded = ch == "["; continue }
                if ch == ")" || ch == "]" { inside = nil; continue }
                order.append(String(ch))
                if let i = inside { stacks[String(ch)] = PhotoStack(id: i, top: at == 0, collapsed: folded, place: at); at += 1 }
            }
        }
        var items: [(id: String, stack: PhotoStack?)] { order.map { ($0, stacks[$0]) } }
        mutating func apply(_ changes: [(id: String, stack: PhotoStack?)]) { for c in changes { stacks[c.id] = c.stack } }
        mutating func run(_ e: StackEdit, _ chosen: String, active: String? = nil) {
            var n = 0
            apply(StackLayout.changes(e, selected: Set(chosen.map(String.init)), active: active ?? chosen.first.map(String.init), in: items) { n += 1; return "new\(n)" })
        }
        /// The stacks, each from the top: "bcd", folded ones with a minus.
        var piles: Set<String> { Set(StackLayout.members(items).map { ($0.collapsed ? "-" : "") + $0.ids.joined() }) }
        var shown: String { let h = StackLayout.hidden(items); return StackLayout.together(items).filter { !h.contains($0) }.joined() }
    }

    func after(_ e: StackEdit, _ chosen: String, _ start: String, active: String? = nil) -> Set<String> {
        var t = Table(start); t.run(e, chosen, active: active); return t.piles
    }

    @Test func grouping() {
        #expect(after(.group, "bd", "abcde", active: "d") == ["-db"])
        #expect(after(.group, "ab", "abc", active: "c") == ["-ab"])          // the active photo isn't one of them
        #expect(after(.group, "a", "abc") == [])
        #expect(after(.group, "ab", "a[bcd]e", active: "a") == ["-abcd"])      // a folded stack comes whole
        #expect(after(.group, "ab", "a(bcd)e", active: "a") == ["-ab", "cd"])   // an open one gives the photo
        #expect(after(.group, "ab", "a(bc)d", active: "a") == ["-ab"])         // one left alone is in no stack
    }

    @Test func takingApart() {
        #expect(after(.unstack, "c", "a(bcd)(ef)") == ["ef"])
        #expect(after(.remove, "b", "a(bcd)e") == ["cd"])                    // the next one is the top
        #expect(after(.remove, "bc", "a(bcd)e") == [])
        #expect(after(.split, "cd", "(abcd)") == ["ab", "cd"])
        #expect(after(.split, "bd", "(abcde)") == ["ace", "bd"])
        #expect(after(.split, "c", "(abcde)") == ["ab", "cde"])              // one alone: with those below it
        #expect(after(.split, "e", "(abcde)") == ["abcd"])
        // not for the top on its own, or all of them
        #expect(StackLayout.changes(.split, selected: ["a"], active: "a", in: Table("(abc)").items).isEmpty)
        #expect(StackLayout.changes(.split, selected: ["a", "b", "c"], active: "a", in: Table("(abc)").items).isEmpty)
    }

    @Test func movingInside() {
        #expect(after(.moveToTop, "c", "(abcd)") == ["cabd"])
        #expect(after(.moveUp, "c", "(abcd)") == ["acbd"])
        #expect(after(.moveDown, "a", "(abcd)") == ["bacd"])
        for (e, p) in [(StackEdit.moveToTop, "a"), (.moveUp, "a"), (.moveDown, "d")] {
            #expect(StackLayout.changes(e, selected: [p], active: p, in: Table("(abcd)").items).isEmpty)
        }
        // made before stacks had an order: the top, then as shown
        var old = Table("abcd")
        for p in ["a", "b", "c", "d"] { old.stacks[p] = PhotoStack(id: "s", top: p == "c", collapsed: false) }
        #expect(old.piles == ["cabd"])
        old.run(.moveDown, "a")
        #expect(old.piles == ["cbad"])
    }

    @Test func folding() {
        var t = Table("a(bcd)e[fg]")
        #expect(t.shown == "abcdef")
        t.run(.toggle, "c"); #expect(t.piles == ["-bcd", "-fg"] && t.shown == "abef")
        t.run(.expandAll, "a"); #expect(t.piles == ["bcd", "fg"])
        t.run(.collapseAll, "a"); #expect(t.shown == "abef")
        t.run(.expand, "f"); #expect(t.piles == ["-bcd", "fg"])
        #expect(StackLayout.changes(.toggle, selected: ["a"], active: "a", in: t.items).isEmpty)
        // a photo whose others are gone is in no stack
        let alone = [(id: "x", stack: Optional(PhotoStack(id: "s", top: false, collapsed: true)))]
        #expect(StackLayout.hidden(alone).isEmpty && StackLayout.positions(alone).isEmpty)
    }

    /// A stack's photos are shown together, under its top, however the sort has them.
    @Test func together() {
        var t = Table("abcdef")
        for (i, p) in ["e", "a", "c"].enumerated() { t.stacks[p] = PhotoStack(id: "s", top: i == 0, collapsed: false, place: i) }
        #expect(StackLayout.together(t.items).joined() == "bdeacf")
        #expect(StackLayout.positions(t.items)["c"]?.index == 3 && StackLayout.positions(t.items)["e"]?.count == 3)
        // dropped inside its open stack: a new place there; anywhere else that's the sort's business
        let shown = ["b", "d", "e", "a", "c", "f"]
        var u = t
        u.apply(StackLayout.dropped("c", gap: 2, shown: shown, in: t.items)); #expect(u.piles == ["cea"])
        u = t; u.apply(StackLayout.dropped("e", gap: 5, shown: shown, in: t.items)); #expect(u.piles == ["ace"])
        u = t; u.apply(StackLayout.dropped("c", gap: 3, shown: shown, in: t.items)); #expect(u.piles == ["eca"])
        #expect(StackLayout.dropped("c", gap: 0, shown: shown, in: t.items).isEmpty && StackLayout.dropped("b", gap: 3, shown: shown, in: t.items).isEmpty)
    }

    /// A collection's stacks: kept with it, gone with the photos, copied with it, and none in other sorts of collection.
    @Test func inACollection() throws {
        func u(_ n: String) -> URL { URL(fileURLWithPath: "/tmp/none/\(n).jpg") }
        var lib = CollectionLibrary()
        let id = try lib.create("Best", kind: .collection, photos: ["a", "b", "c"].map(u)), smart = try lib.create("Four", kind: .smart)
        let on: [(id: URL, stack: PhotoStack?)] = ["b", "a", "x"].enumerated().map { (u($1), PhotoStack(id: "s", top: $0 == 0, collapsed: true, place: $0)) }
        try lib.setStacks(on, in: id)
        #expect(lib[id]?.stacks.count == 2)                                   // x isn't in it
        #expect(throws: CollectionError.self) { try lib.setStacks(on, in: smart) }
        let back = try JSONDecoder().decode(CollectionLibrary.self, from: JSONEncoder().encode(lib))
        #expect(back == lib && back[id]?.stacks[CollectionLibrary.key(u("a"))]?.place == 1)
        let twin = try lib.duplicate(id)
        try lib.remove([u("a")], from: id)
        #expect(lib[id]?.stacks.count == 1 && lib[twin]?.stacks.count == 2)
        try lib.setStacks([(u("b"), nil)], in: twin)
        #expect(lib[twin]?.stacks.count == 1)
    }
}
