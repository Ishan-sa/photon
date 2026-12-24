import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// photon-cli collection / smart-collection and their MCP tools, on a scratch library folder.
@Suite(.serialized) struct CollectionToolsTests {
    init() { _ = Sandbox.ready }

    final class Box: @unchecked Sendable { var out: [String] = []; var err: [String] = [] }

    private func cli(_ argv: [String], _ box: Box) async -> Int32 {
        await CLI.run(argv, print: { box.out.append($0) }, error: { box.err.append($0) })
    }
    private func last(_ box: Box) throws -> JSON { try JSON.parse(box.out.last!) }

    @Test func collectionsFromTheCommandLine() async throws {
        let d = Sandbox.dir()
        let a = Sandbox.photo(d, "a.jpg"), b = Sandbox.photo(d, "b.jpg"), c = Sandbox.photo(d, "c.jpg")
        let box = Box()
        let set = "Trips \(UUID().uuidString.prefix(6))"
        #expect(await cli(["collection", "create", set, "--kind", "set"], box) == 0, "\(box.err)")
        #expect(await cli(["collection", "create", "Dubai", a.path, b.path, "--set", set], box) == 0, "\(box.err)")
        #expect(try last(box)["count"] == 2)
        #expect(try last(box)["path"]?.string == "\(set)/Dubai")
        #expect(await cli(["collection", "add", "\(set)/Dubai", c.path, a.path], box) == 0)
        #expect(try last(box)["added"] == 1 && last(box)["count"] == 3)
        #expect(await cli(["collection", "remove", "\(set)/Dubai", b.path], box) == 0)
        #expect(await cli(["collection", "show", "\(set)/Dubai"], box) == 0)
        #expect(try last(box)["photos"]?.array?.compactMap { $0.string.map { URL(fileURLWithPath: $0).lastPathComponent } } == ["a.jpg", "c.jpg"])
        #expect(await cli(["collection", "set-target", "\(set)/Dubai"], box) == 0)
        #expect(try last(box)["target"]?.string == "\(set)/Dubai")
        #expect(await cli(["collection", "rename", "\(set)/Dubai", "--to", "Dubai 2026"], box) == 0)
        #expect(await cli(["collection", "duplicate", "\(set)/Dubai 2026"], box) == 0)
        #expect(try last(box)["name"]?.string == "Dubai 2026 Copy")
        #expect(await cli(["collection", "list"], box) == 0)
        let listed = try last(box)
        #expect(listed["target"]?.string == "\(set)/Dubai 2026")
        #expect(listed["collections"]?.array?.contains { $0["path"]?.string == "\(set)/Dubai 2026 Copy" } == true)
        // the photos aren't touched; the library file has it all
        #expect(try Sidecar.load(for: a) == nil)
        let lib = CollectionStore().load()
        #expect(lib.find("\(set)/Dubai 2026")?.photos.count == 2)
        #expect(await cli(["collection", "add", "\(set)", a.path], box) != 0)       // not into a set
        #expect(box.err.last?.contains("only be added to a collection") == true)
        #expect(await cli(["collection", "create", "Dubai 2026", "--set", set], box) != 0)   // the name is taken there
        #expect(await cli(["collection", "set-target", "quick"], box) == 0)
        #expect(try last(box)["target"]?.string == "Quick Collection")
        #expect(await cli(["collection", "delete", set], box) == 0)
        #expect(try last(box)["count"] == 3)
        #expect(CollectionStore().load().find("\(set)/Dubai 2026") == nil)
    }

    /// "Keywords contains <parent>" finds a photo that only has the child, and !contains leaves it out.
    @Test func smartCollectionsMatchParentKeywords() async throws {
        let d = Sandbox.dir(), box = Box(), id = UUID().uuidString.prefix(6)
        let a = Sandbox.photo(d, "a.jpg"), b = Sandbox.photo(d, "b.jpg")
        #expect(await cli(["keywords", a.path, "Region\(id) > Town\(id)"], box) == 0, "\(box.err)")
        #expect(await cli(["keywords", b.path, "Sky\(id)"], box) == 0)
        #expect(Sidecar.metadata(for: a)?.keywords == ["Town\(id)"])
        for (rule, want) in [("contains", "a.jpg"), ("!contains", "b.jpg")] {
            #expect(await cli(["smart-collection", "create", "\(rule) \(id)", "--rules", "keywords \(rule) region\(id)", "--folder", d.path], box) == 0, "\(box.err)")
            #expect(try last(box)["photos"]?.array?.compactMap { $0.string.map { URL(fileURLWithPath: $0).lastPathComponent } } == [want])
        }
        #expect(await cli(["list", d.path, "--text", "region\(id)"], box) == 0)
        #expect(try last(box)["photos"]?.array?.compactMap { $0["name"]?.string } == ["a.jpg"])
    }

    @Test func smartCollectionsFromTheCommandLine() async throws {
        let d = Sandbox.dir()
        let a = Sandbox.photo(d, "a.jpg"), b = Sandbox.photo(d, "b.jpg"), c = Sandbox.photo(d, "c.jpg")
        try Sidecar.saveMetadata(LibraryMetadata(rating: 5, keywords: ["beach"]), for: a)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 4, label: .red), for: b)
        var s = EditSettings(); s.light.exposure = 0.7
        try Sidecar.save(s, for: c)
        let box = Box()
        let name = "Best \(UUID().uuidString.prefix(6))"
        #expect(await cli(["smart-collection", "create", name, "--rules", "rating >= 4; keywords contains beach", "--folder", d.path], box) == 0, "\(box.err)")
        #expect(try last(box)["photos"]?.array?.count == 1)
        #expect(try last(box)["rules"]?.string == "rating atLeast 4; keywords contains beach")
        // the folder is known to the library now: show finds it without --folder
        #expect(await cli(["smart-collection", "edit", name, "--match", "any"], box) == 0, "\(box.err)")
        let names = try last(box)["photos"]?.array?.compactMap { $0.string.map { URL(fileURLWithPath: $0).lastPathComponent } }.filter { ["a.jpg", "b.jpg", "c.jpg"].contains($0) }
        #expect(Set(names ?? []) == ["a.jpg", "b.jpg"])
        #expect(await cli(["smart-collection", "edit", name, "--rules", "any(label is red; adjusted); rating < 5", "--match", "all"], box) == 0, "\(box.err)")
        let n2 = try last(box)["photos"]?.array?.compactMap { $0.string.map { URL(fileURLWithPath: $0).lastPathComponent } }
        #expect(Set(n2 ?? []).intersection(["a.jpg", "b.jpg", "c.jpg"]) == ["b.jpg", "c.jpg"])
        // JSON rules through MCP
        let out = try await Tools.call("photon_smart_collection", ["action": "edit", "name": .string(name),
            "rules_json": ["match": "all", "rules": [["field": "rating", "operator": "is", "value": 5]]], "to": .string(name + " 5")])
        #expect(out.json["rules"]?.string == "rating is 5")
        #expect(out.json["photos"]?.array?.compactMap { $0.string.map { URL(fileURLWithPath: $0).lastPathComponent } }.contains("a.jpg") == true)
        // export as Lightroom's .lrsmcol and import it again
        let file = d.appendingPathComponent("best.lrsmcol")
        #expect(await cli(["smart-collection", "export", name + " 5", "--file", file.path], box) == 0, "\(box.err)")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("criteria = \"rating\"") && text.contains("type = \"LibrarySmartCollection\""))
        #expect(await cli(["smart-collection", "import", "--file", file.path], box) == 0, "\(box.err)")
        #expect(try last(box)["name"]?.string == name + " 5 2")       // the name was taken
        #expect(try last(box)["rules"]?.string == "rating is 5")
        // Photon's JSON too
        let jfile = d.appendingPathComponent("best.json")
        #expect(await cli(["smart-collection", "export", name + " 5", "--file", jfile.path], box) == 0)
        #expect(await cli(["smart-collection", "import", "--file", jfile.path, "--name", "From JSON \(name)"], box) == 0, "\(box.err)")
        #expect(try last(box)["rules"]?.string == "rating is 5")
        #expect(await cli(["smart-collection", "list"], box) == 0)
        #expect(try last(box)["smartCollections"]?.array?.contains { $0["name"]?.string == "Five Stars" } == true)   // Lightroom's defaults
        #expect(await cli(["smart-collection", "create", "Bad", "--rules", "rating contains 3"], box) != 0)
        #expect(await cli(["smart-collection", "show", "Five Stars", "--folder", d.path], box) == 0)
        #expect(try last(box)["photos"]?.array?.compactMap { $0.string.map { URL(fileURLWithPath: $0).lastPathComponent } } == ["a.jpg"])
        #expect(await cli(["collection", "delete", name + " 5"], box) == 0)
    }
}
