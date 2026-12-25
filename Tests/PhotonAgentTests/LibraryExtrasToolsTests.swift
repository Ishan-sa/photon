import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct LibraryExtrasToolsTests {
    init() { _ = Sandbox.ready }

    final class Box: @unchecked Sendable { var out: [String] = []; var err: [String] = [] }

    private func cli(_ argv: [String], _ box: Box) async -> Int32 {
        await CLI.run(argv, print: { box.out.append($0) }, error: { box.err.append($0) })
    }

    @Test func keywordsQuickCollectionAndStacksFromTheCommandLine() async throws {
        let d = Sandbox.dir()
        let a = Sandbox.photo(d, "a.jpg"), b = Sandbox.photo(d, "b.jpg"), c = Sandbox.photo(d, "c.jpg")
        let box = Box()
        #expect(await cli(["keywords", a.path, b.path, "sunset, beach"], box) == 0, "\(box.err)")
        #expect(Sidecar.metadata(for: a)?.keywords == ["sunset", "beach"])
        #expect(await cli(["keywords", a.path, "Beach, dubai"], box) == 0)
        #expect(Sidecar.metadata(for: a)?.keywords == ["sunset", "beach", "dubai"])
        #expect(await cli(["keywords", a.path, "sunset", "--mode", "remove"], box) == 0)
        #expect(Sidecar.metadata(for: a)?.keywords == ["beach", "dubai"])
        #expect(await cli(["keywords", b.path, "x", "--mode", "set"], box) == 0)
        #expect(Sidecar.metadata(for: b)?.keywords == ["x"])
        // the text filter finds keywords
        #expect(await cli(["list", d.path, "--text", "dubai"], box) == 0)
        #expect(try JSON.parse(box.out.last!)["photos"]?.array?.compactMap { $0["name"]?.string } == ["a.jpg"])

        #expect(await cli(["quick-collection", a.path, c.path, "add"], box) == 0)
        #expect(Sidecar.metadata(for: c)?.quick == true)
        #expect(try JSON.parse(box.out.last!)["photos"]?.array?.first?["quickCollection"] == true)
        #expect(await cli(["quick-collection", a.path, b.path, "toggle"], box) == 0)      // mixed: both go in
        #expect(Sidecar.metadata(for: b)?.quick == true && Sidecar.metadata(for: a)?.quick == true)

        #expect(await cli(["stack", a.path, b.path, c.path, "--top", b.path], box) == 0, "\(box.err)")
        let sa = try #require(Sidecar.metadata(for: a)?.stack), sb = try #require(Sidecar.metadata(for: b)?.stack)
        #expect(sa.id == sb.id && sb.top && !sa.top && sa.collapsed)
        #expect(await cli(["stack", a.path, "--mode", "expand"], box) == 0)
        #expect(Sidecar.metadata(for: c)?.stack?.collapsed == false)
        #expect(await cli(["stack", c.path, "--mode", "unstack"], box) == 0)
        #expect(Sidecar.metadata(for: a)?.stack == nil && Sidecar.metadata(for: b)?.stack == nil)
        // keywords and the rest never become edits
        #expect(try Sidecar.load(for: a) == EditSettings())
        #expect(await cli(["stack", a.path], box) != 0)          // one photo isn't a stack
    }

    /// The rest of Photo ▸ Stacking, and a collection's own stacks.
    @Test func stacking() async throws {
        let d = Sandbox.dir(), box = Box()
        let p = ["a.jpg", "b.jpg", "c.jpg", "d.jpg"].map { Sandbox.photo(d, $0).path }
        func piles() -> [String] {
            StackLayout.members(p.map { ($0, Sidecar.metadata(for: URL(fileURLWithPath: $0))?.stack) }).map { $0.ids.map { ($0 as NSString).lastPathComponent.prefix(1) }.joined() }
        }
        #expect(await cli(["stack"] + p + ["--top", p[2]], box) == 0, "\(box.err)")
        #expect(piles() == ["cabd"])
        for (mode, photo, want) in [("up", 3, ["cadb"]), ("down", 2, ["acdb"]), ("top", 1, ["bacd"]), ("remove", 0, ["bcd"]), ("split", 2, ["cd"])] {
            #expect(await cli(["stack", p[photo], "--mode", mode], box) == 0, "\(mode) \(box.err)")
            #expect(piles() == want, "\(mode)")
        }
        #expect(await cli(["stack", p[2], "--mode", "up"], box) != 0)               // it's the top one
        #expect(await cli(["stack", p[0], "--mode", "collapse"], box) != 0)         // in no stack
        #expect(await cli(["stack", p[2], p[3], "--mode", "down"], box) != 0)
        #expect(await cli(["stack", p[2], "--mode", "sideways"], box) != 0)

        let name = "Stacks \(UUID().uuidString.prefix(6))"
        #expect(await cli(["collection", "create", name, p[0], p[1], p[2]], box) == 0, "\(box.err)")
        #expect(await cli(["stack", p[1], p[0], "--collection", name], box) == 0, "\(box.err)")
        #expect(await cli(["stack", p[0], "--mode", "expand", "--collection", name], box) == 0, "\(box.err)")
        #expect(piles() == ["cd"])                                                 // the folder's stay as they were
        #expect(await cli(["collection", "show", name], box) == 0)
        let shown = try JSON.parse(box.out.last!)["stacks"]?.array
        #expect(shown?.count == 1 && shown?[0]["collapsed"] == false && shown?[0]["photos"]?.array?.compactMap { $0.string.map { ($0 as NSString).lastPathComponent } } == ["b.jpg", "a.jpg"])
        #expect(await cli(["stack", p[0], p[3], "--collection", name], box) != 0)   // d isn't in it
        #expect(await cli(["smart-collection", "create", name + " s", "--rules", "rating >= 4"], box) == 0, "\(box.err)")
        #expect(await cli(["stack", p[0], p[1], "--collection", name + " s"], box) != 0)
        for n in [name, name + " s"] { #expect(await cli(["collection", "delete", n], box) == 0) }
    }

    /// The app's ⌥1 to ⌥9, ⌥0 and ⇧K. (The only test of the set in use, the recent ones and the
    /// shortcut: the suite shares one library folder.)
    @Test func keywordSetsAndTheShortcutFromTheCommandLine() async throws {
        let d = Sandbox.dir(), a = Sandbox.photo(d, "a.jpg"), b = Sandbox.photo(d, "b.jpg"), box = Box()
        func run(_ argv: String...) async throws -> JSON {
            let code = await cli(argv, box)
            #expect(code == 0, "\(argv) \(box.err.last ?? "")")
            return code == 0 ? try JSON.parse(box.out.last!) : .null
        }
        func words(_ u: URL) -> [String] { Sidecar.metadata(for: u)?.keywords ?? [] }
        func strings(_ j: JSON?) -> [String] { j?.array?.compactMap(\.string) ?? [] }

        let l = try await run("keyword-set", "list")
        #expect(l["sets"]?.array?.prefix(4).compactMap { $0["name"]?.string } == ["Recent Keywords", "Outdoor Photography", "Portrait Photography", "Wedding Photography"])
        #expect(strings(try await run("keyword-set", "create", "ksDubai", "--keywords", "ksMarina, , ksPlaces > ksPalm")["keywords"]) == ["ksMarina", "", "ksPalm"] + Array(repeating: "", count: 6))
        #expect(KeywordStore().load()["ksPalm"]?.parent == "ksPlaces" && KeywordStore().load()["ksMarina"] == nil)
        #expect(await cli(["keyword-set", "create", "KSDUBAI"], box) != 0 && box.err.last!.contains("already"))
        #expect(await cli(["keyword-set", "create", "ksTen", "--keywords", "1,2,3,4,5,6,7,8,9,10"], box) != 0)
        #expect(strings(try await run("keyword-set", "edit", "ksDubai", "--slot", "2", "--keywords", "ksCreek", "--to", "ksUAE")["keywords"]).prefix(3) == ["ksMarina", "ksCreek", "ksPalm"])

        // on some of the photos: all of them get it; on all: it comes off
        _ = try await run("keywords", a.path, "ksPalm")
        #expect(strings(try await run("keyword-set", "apply", "ksUAE", a.path, b.path, "--slot", "3")["added"]) == ["ksPalm"])
        #expect(words(a) == ["ksPalm"] && words(b) == ["ksPalm"])
        #expect(strings(try await run("keyword-set", "apply", "ksUAE", a.path, b.path, "--slot", "3")["removed"]) == ["ksPalm"])
        #expect(words(a) == [] && words(b) == [])
        #expect(try await run("keyword-set", "use", "ksUAE")["inUse"] == true)
        _ = try await run("keyword-set", "apply", a.path, "--slot", "1")                       // from the set in use
        #expect(words(a) == ["ksMarina"] && KeywordStore().load()["ksMarina"] != nil)
        #expect(await cli(["keyword-set", "apply", "ksUAE", a.path, "--slot", "9"], box) != 0 && box.err.last!.contains("no keyword 9"))
        #expect(await cli(["keyword-set", "apply", "ksNone", a.path, "--slot", "1"], box) != 0 && box.err.last!.contains("No keyword set"))
        #expect(await cli(["keyword-set", "apply", "ksUAE", a.path, "--slot", "10"], box) != 0)
        #expect(await cli(["keyword-set", "apply", "ksUAE", "--slot", "1"], box) != 0)          // no photo
        #expect(strings(try await run("keyword-set", "show", "Recent Keywords")["keywords"]).contains("ksMarina"))
        #expect(await cli(["keyword-set", "edit", "Recent Keywords", "--keywords", "x"], box) != 0)
        #expect(await cli(["keyword-set", "delete", "Outdoor Photography"], box) != 0)
        #expect(try await run("keyword-set", "edit", "Outdoor Photography", "--slot", "1", "--keywords", "ksDunes")["changed"] == true)
        #expect(strings(try await run("keyword-set", "restore", "Outdoor Photography")["keywords"]).first == "Landscape")
        #expect(try await run("keyword-set", "previous")["name"] == "Wedding Photography")
        #expect(try await run("keyword-set", "next")["name"] == "ksUAE")

        // the shortcut
        #expect(await cli(["keyword-shortcut", "clear"], box) == 0)
        #expect(await cli(["keyword-shortcut", "toggle", a.path], box) != 0 && box.err.last!.contains("no keyword shortcut"))
        #expect(strings(try await run("keyword-shortcut", "set", "ksMarina")["shortcut"]) == ["ksMarina"])
        #expect(strings(try await run("keyword-shortcut", "toggle", a.path, b.path)["added"]) == ["ksMarina"])
        #expect(words(a) == ["ksMarina"] && words(b) == ["ksMarina"])
        // renamed and deleted in the Keyword List
        _ = try await run("keyword-list", "edit", "ksMarina", "--to", "ksHarbour", "--folder", d.path)
        #expect(strings(try await run("keyword-shortcut", "show")["shortcut"]) == ["ksHarbour"] && words(a) == ["ksHarbour"])
        #expect(strings(try await run("keyword-set", "show", "ksUAE")["keywords"]).first == "ksHarbour")
        #expect(strings(try await run("keyword-shortcut", "toggle", a.path, "--mode", "remove")["removed"]) == ["ksHarbour"] && words(a) == [])
        _ = try await run("keyword-list", "delete", "ksHarbour", "--folder", d.path)
        #expect(strings(try await run("keyword-shortcut", "show")["shortcut"]) == [])
        #expect(try await run("keyword-set", "delete", "ksUAE")["deleted"] == "ksUAE")
        #expect(await cli(["keyword-set", "show", "ksUAE"], box) != 0)
    }
}
