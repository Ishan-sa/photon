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
}
