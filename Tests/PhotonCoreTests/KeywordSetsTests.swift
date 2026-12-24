import Foundation
import Testing
@testable import PhotonCore

/// Lightroom's keyword sets and keyword shortcut.
@Suite struct KeywordSetsTests {
    @Test func theSetsLightroomComesWith() throws {
        let s = KeywordSets()
        #expect(s.all.map(\.name) == ["Recent Keywords", "Outdoor Photography", "Portrait Photography", "Wedding Photography"])
        #expect(s.current.name == "Recent Keywords" && s.current.keywords == Array(repeating: "", count: 9))
        for b in KeywordSet.builtIn { #expect(b.keywords.count == 9 && Set(b.keywords).count == 9 && !b.keywords.contains("")) }
        let w = try #require(s["wedding photography"])
        #expect(w.keyword(1) == "Bride" && w.keyword(9) == "Black & White" && w.keyword(0) == nil && w.keyword(10) == nil)
    }

    @Test func optionZeroGoesRoundTheSetsBothWays() throws {
        var s = KeywordSets()
        try s.save(KeywordSet("Dubai", ["Marina"]))
        var seen: [String] = []
        for _ in 0..<5 { s.cycle(); seen.append(s.current.name) }
        #expect(seen == ["Outdoor Photography", "Portrait Photography", "Wedding Photography", "Dubai", "Recent Keywords"])
        s.cycle(back: true)
        #expect(s.current.name == "Dubai")
        try s.delete("dubai")
        #expect(s.current.name == "Recent Keywords")                     // the one shown is gone
        #expect(throws: KeywordSetError.notFound("Dubai")) { try s.show("Dubai") }
    }

    @Test func setsAreMadeChangedRenamedAndRestored() throws {
        var s = KeywordSets()
        try s.create(KeywordSet(" Dubai ", ["Marina", " ", " Palm ", "4", "5", "6", "7", "8", "9", "10"]))
        #expect(s["Dubai"]?.keywords == ["Marina", "", "Palm", "4", "5", "6", "7", "8", "9"] && s["Dubai"]?.keyword(2) == nil)
        #expect(throws: KeywordSetError.taken("Dubai")) { try s.create(KeywordSet("dubai")) }
        #expect(throws: KeywordSetError.taken("Wedding Photography")) { try s.create(KeywordSet("wedding photography")) }
        #expect(throws: KeywordSetError.badName) { try s.save(KeywordSet("  ")) }
        #expect(throws: KeywordSetError.recent) { try s.save(KeywordSet("Recent Keywords", ["a"])) }
        try s.show("Dubai")
        try s.rename("Dubai", to: "UAE")
        #expect(s.current.name == "UAE" && s["Dubai"] == nil)
        #expect(throws: KeywordSetError.taken("Outdoor Photography")) { try s.rename("UAE", to: "outdoor photography") }
        // Lightroom's own: changed and restored, never renamed or deleted
        try s.save(KeywordSet("wedding photography", ["Mehendi"]))
        #expect(s["Wedding Photography"]?.keyword(1) == "Mehendi" && s.isChanged("Wedding Photography") && s.all.count == 5)
        #expect(throws: KeywordSetError.builtIn("Wedding Photography")) { try s.delete("Wedding Photography") }
        #expect(throws: KeywordSetError.builtIn("Wedding Photography")) { try s.rename("Wedding Photography", to: "x") }
        try s.restore("Wedding Photography")
        #expect(s["Wedding Photography"] == KeywordSet.builtIn[2] && !s.isChanged("Wedding Photography"))
    }

    @Test func recentKeywordsKeepTheNewestNine() {
        var s = KeywordSets()
        s.used(["a", "b"])
        s.used(["c"])
        s.used(["B"])
        #expect(s.recent == ["B", "c", "a"])
        s.used(["a"], inPlace: true)                                     // from Recent Keywords itself: stays put
        #expect(s.recent == ["B", "c", "a"] && s.current.keyword(3) == "a")
        s.used((1...12).map { "k\($0)" })
        #expect(s.recent == (1...9).map { "k\($0)" })
    }

    @Test func renamingAndDeletingAKeywordReachesThem() throws {
        var s = KeywordSets()
        try s.create(KeywordSet("S", ["Dubai", "Palm"]))
        s.used(["dubai", "Palm"]); s.setShortcut(["Dubai", " dubai", "Sky"])
        #expect(s.shortcut == ["Dubai", "Sky"])
        s.renamed("Dubai", to: "UAE")
        #expect(s["S"]?.keywords.prefix(2) == ["UAE", "Palm"] && s.recent == ["UAE", "Palm"] && s.shortcut == ["UAE", "Sky"])
        s.deleted(["uae", "Marina"])
        #expect(s.recent == ["Palm"] && s.shortcut == ["Sky"] && s["S"]?.keyword(1) == "UAE")       // a set keeps its words
    }

    @Test func onlyNestedWordsGoInTheKeywordList() throws {
        var l = KeywordList()
        #expect(try l.typedPlace(" Beach ") == "Beach" && l.tags.isEmpty)
        #expect(try l.typedPlace("Places > Dubai") == "Dubai" && l.path(of: "Dubai") == "Places|Dubai")
        #expect(try l.typedPlace("dubai") == "Dubai" && l.typedPlace("  ") == "")
        #expect(throws: KeywordError.self) { try l.typedPlace("a, b") }
        #expect(try l.typed("a, dubai; A") == ["a", "Dubai"])
    }

    @Test func theyAreKeptInTheLibraryFolder() throws {
        let store = KeywordSetStore(folder: FileManager.default.temporaryDirectory.appending(path: "kwsets-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.folder) }
        #expect(store.load() == KeywordSets())
        try store.update { s in try s.create(KeywordSet("Mine", ["a"])); try s.show("Mine"); s.used(["b"]); s.setShortcut(["c"]) }
        let s = store.load()
        #expect(s.current == KeywordSet("Mine", ["a"]) && s.recent == ["b"] && s.shortcut == ["c"])
        // one that can't be read is left out, the rest stay
        try Data(#"{"version":1,"sets":[{"name":"Ok","keywords":["x"]},{"nope":1},{"name":"ok"}],"recent":["r","R"]}"#.utf8).write(to: store.file)
        #expect(store.load().saved == [KeywordSet("Ok", ["x"])] && store.load().recent == ["r"] && store.load().current.name == "Recent Keywords")
        // one from a newer Photon isn't written over without a copy
        try Data(#"{"version":99,"sets":[]}"#.utf8).write(to: store.file)
        try store.update { $0.used(["z"]) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.folder.path).contains { $0.hasSuffix(".bak") })
    }
}
