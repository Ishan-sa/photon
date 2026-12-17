import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc liquify` / photon_doc_liquify: Liquify from the command line and MCP.
@Suite struct DocLiquifyToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func layer(_ url: URL) throws -> DocLayer {
        try #require(try DocumentPackage(directory: url).read().allLayers.first { $0.canHaveSmartFilters })
    }

    @Test func brushToolsBuildOneLiquifyFilter() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "p.jpg", w: 120, h: 80)
        let r0 = try await cli(["doc", "new", "--from", photo.path])
        let url = URL(fileURLWithPath: try #require(r0["doc"]?.string))
        let name = try layer(url).name

        var r = try await cli(["doc", "liquify", url.path, name])
        #expect(r["liquify"] == .null)
        r = try await cli(["doc", "liquify", url.path, name, "forward-warp", "40,40,60,40", "size=40"])
        #expect(r["liquify"]?["n"] == 1)
        var l = try layer(url)
        #expect(l.filters.map(\.kind) == [.liquify] && l.filterMask != nil)
        let m = try #require(l.filters[0].liquify)
        #expect(m.maxOffset > 5 && m.source(of: CGPoint(x: 55, y: 40)).x < 52)

        // more work goes into the same filter
        _ = try await cli(["doc", "liquify", url.path, name, "twirl", "80,40", "size=30", "ticks=5", "alt=on"])
        _ = try await cli(["doc", "liquify", url.path, name, "freeze", "10,10", "size=20"])
        l = try layer(url)
        #expect(l.filters.count == 1 && l.filters[0].liquify?.hasFreeze == true)
        // reconstruct by amount, then restore
        let before = try #require(l.filters[0].liquify?.maxOffset)
        _ = try await cli(["doc", "liquify", url.path, name, "reconstruct", "amount=50"])
        #expect(abs((try layer(url).filters[0].liquify?.maxOffset ?? 0) - before / 2) < 0.5)
        _ = try await cli(["doc", "liquify", url.path, name, "restore"])
        #expect(try layer(url).filters[0].liquify?.isIdentity == true)
        // new adds a second Liquify on top
        _ = try await cli(["doc", "liquify", url.path, name, "new"])
        #expect(try layer(url).filters.map(\.kind) == [.liquify, .liquify])

        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "wobble", "1,1"]) }
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "forward-warp", "1,1"]) }
    }
}
