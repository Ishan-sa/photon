import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// Find and Replace Text, Check Spelling, fonts and Paste Outside from the command line.
@Suite struct DocTextToolsTests {
    init() { _ = Sandbox.ready }

    private func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    private func newDoc(_ name: String) async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6)).photon")
        _ = try await cli(["doc", "new", url.path, "--width", "600", "--height", "200", "--background", "white", "--ppi", "72"])
        return url
    }
    private func words(_ url: URL) throws -> [String] {
        try DocumentPackage(directory: url).read().allLayers.compactMap { if case .text(let t) = $0.content { t.plainText } else { nil } }
    }

    @Test func findReplaceAndSpelling() async throws {
        let url = try await newDoc("words")
        _ = try await cli(["doc", "add-layer", url.path, "--text", "🙂 Open hosue Sunday", "--size", "30", "--name", "A"])
        _ = try await cli(["doc", "add-layer", url.path, "--text", "sunday", "--size", "30", "--name", "B"])
        var r = try await cli(["doc", "text", url.path, "find", "sunday"])
        #expect(r["count"]?.number == 2)
        let a = r["places"]?.array?.first { $0["layer"]?.string == "A" }
        #expect(a?["range"]?.array?.compactMap(\.number) == [13, 19])                 // characters, the emoji one of them
        r = try await cli(["doc", "text", url.path, "spelling", "--language", "en", "--ignore", "sunday"])
        #expect(r["mistakes"]?.array?.first?["word"]?.string == "hosue" && r["count"]?.number == 1)
        r = try await cli(["doc", "text", url.path, "spelling", "--language", "en", "--ignore", "hosue", "--ignore", "sunday"])
        #expect(r["count"]?.number == 0)
        r = try await cli(["doc", "text", url.path, "replace", "hosue", "house"])
        #expect(r["changed"]?.number == 1)
        _ = try await cli(["doc", "text", url.path, "replace", "Sunday", "Monday", "--case-sensitive"])
        #expect(try words(url) == ["🙂 Open house Monday", "sunday"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "text", url.path, "replace", "nowhere", "x"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "text", url.path, "replace", "Monday"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "text", url.path, "find", "x", "--language", "en"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "text", url.path, "spelling", "--language", "zz"]) }
    }

    @Test func fontsAndMatching() async throws {
        let url = try await newDoc("fonts")
        _ = try await cli(["doc", "add-layer", url.path, "--text", "Harbour View", "--size", "64", "--name", "A"])
        _ = try await cli(["doc", "set", url.path, "A", "text.font=Georgia-Bold"])
        var r = try await cli(["doc", "text", url.path, "fonts"])
        #expect(r["fonts"]?.array?.first?["font"]?.string == "Georgia-Bold" && r["fonts"]?.array?.first?["missing"]?.bool == false)
        r = try await cli(["doc", "text", url.path, "match-font", "--limit", "3"])
        #expect(r["matches"]?.array?.count == 3 && r["matches"]?.array?.first?["font"]?.string == "Georgia-Bold", "\(r.serialized())")
        r = try await cli(["doc", "text", url.path, "replace-font", "--font", "georgia-bold", "--to", "Futura-Medium"])
        #expect(r["changed"]?.number == 1)
        await #expect(throws: AgentError.self) { try await cli(["doc", "text", url.path, "replace-font", "--font", "Georgia-Bold", "--to", "Futura-Medium"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "text", url.path, "match-font", "--rect", "700,0,50,50"]) }
        r = try await cli(["doc", "text", url.path, "update"])
        #expect(r["changed"]?.number == 0)
    }

    @Test func pasteOutside() async throws {
        let url = try await newDoc("outside")
        _ = try await cli(["doc", "copy", url.path, "--into", "rect:0,0,100,200", "--outside", "--name", "P"])
        let pkg = DocumentPackage(directory: url), d = try pkg.read()
        let l = try #require(d.allLayers.first { $0.name == "P" })
        var alone = d
        alone.layers = [l]
        let r = DocumentRenderer(package: pkg)
        // the copy is centred on the area (its middle at 50), so it covers the canvas to 350
        let v = [50.0, 200].map { DocInfo.sample(alone, renderer: r, at: CGPoint(x: $0, y: 100))?.alpha ?? -1 }
        #expect(l.mask != nil && v[0] < 0.01 && v[1] > 0.99, "\(v)")
        await #expect(throws: AgentError.self) { try await cli(["doc", "copy", url.path, "--outside"]) }
    }
}
