import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// Type on a path, type masks, styles, glyphs and OpenType settings from the command line.
@Suite struct DocTypeStyleToolsTests {
    init() { _ = Sandbox.ready }

    private func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    private func newDoc(_ name: String) async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6)).photon")
        _ = try await cli(["doc", "new", url.path, "--width", "600", "--height", "400", "--background", "white", "--ppi", "72"])
        return url
    }

    private func doc(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }
    private func text(_ url: URL, _ name: String) throws -> TextContent {
        guard case .text(let t)? = try doc(url).allLayers.first(where: { $0.name == name })?.content else { throw AgentError.notFound(name) }
        return t
    }

    @Test func typeOnAPathAndInAShape() async throws {
        let url = try await newDoc("path")
        _ = try await cli(["doc", "add-layer", url.path, "--text", "Round the bend", "--size", "20", "--name", "T"])
        var r = try await cli(["doc", "type", url.path, "T", "on-path", "--path", "ellipse:200,100,200,200", "--start", "25%", "--end", "75%"])
        var t = try text(url, "T")
        #expect(t.isOnPath && t.canvasPath?.bounds == CGRect(x: 200, y: 100, width: 200, height: 200))
        #expect(r["path"]?["start"]?.number == 25 && r["path"]?["end"]?.number == 75 && r["path"]?["flipped"]?.bool == false)
        r = try await cli(["doc", "type", url.path, "T", "on-path", "--flip", "--move", "20"])
        t = try text(url, "T")
        #expect(t.path?.flipped == true && (r["path"]?["start"]?.number ?? 0) > 25)
        // a stretch too short for the text says so
        r = try await cli(["doc", "type", url.path, "T", "on-path", "--start", "0", "--end", "5"])
        #expect(r["path"]?["overflows"]?.bool == true)
        await #expect(throws: AgentError.self) { try await cli(["doc", "type", url.path, "T", "on-path", "--start", "300"]) }
        _ = try await cli(["doc", "type", url.path, "T", "off-path"])
        #expect(try text(url, "T").path == nil)
        await #expect(throws: AgentError.self) { try await cli(["doc", "type", url.path, "T", "off-path"]) }
        _ = try await cli(["doc", "type", url.path, "T", "in-shape", "--path", "ellipse:100,100,300,200"])
        t = try text(url, "T")
        #expect(t.isInShape && t.boxWidth == 300 && t.boxHeight == 200)
        await #expect(throws: AgentError.self) { try await cli(["doc", "type", url.path, "T", "in-shape", "--path", "svg:M0 0L50 50"]) }
    }

    @Test func typeMaskMakesASelection() async throws {
        let url = try await newDoc("mask")
        _ = try await cli(["doc", "add-layer", url.path, "--text", "MASK", "--size", "120", "--name", "T"])
        let r = try await cli(["doc", "type", url.path, "T", "select", "--name", "Letters"])
        #expect(r["selection"]?.string == "Letters")
        _ = try await cli(["doc", "type", url.path, "T", "select", "--name", "letters"])
        #expect(try doc(url).savedSelections.map(\.name) == ["Letters"])
    }

    @Test func openTypeAxesAndGlyphs() async throws {
        let url = try await newDoc("features")
        _ = try await cli(["doc", "add-layer", url.path, "--text", "office 1/2", "--font", "HelveticaNeue", "--size", "40", "--name", "T"])
        _ = try await cli(["doc", "set", url.path, "T", "text.standardLigatures=off", "text.fractions=on", "text.stylisticSets=1+3"])
        var r = try text(url, "T").runs[0]
        #expect(!r.has(.standardLigatures) && r.has(.fractions) && r.has(.contextualAlternates) && r.stylisticSets == [1, 3])
        _ = try await cli(["doc", "set", url.path, "T", "text.stylisticSets=none", "text.standardLigatures=on", "text.fractions=off"])
        #expect(try text(url, "T").runs[0].openType == nil)
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "T", "text.axis.wght=300"]) }

        let g = try await cli(["doc", "glyphs", "HelveticaNeue", "--category", "numbers"])
        let one = try #require(g["glyphs"]?.array?.first { $0["text"]?.string == "1" }?["glyph"]?.number)
        #expect((g["count"]?.number ?? 0) >= 10)
        _ = try await cli(["doc", "type", url.path, "T", "glyph", "--text", "2", "--glyph", "\(Int(one))"])
        r = try #require(try text(url, "T").runs.first { $0.text == "2" })
        #expect(r.alternate == AlternateGlyph(font: "HelveticaNeue", glyph: Int(one)))
        _ = try await cli(["doc", "type", url.path, "T", "glyph", "--text", "2", "--glyph", "none"])
        #expect(try text(url, "T").runs.allSatisfy { $0.alternate == nil })
    }

    @Test func styles() async throws {
        let url = try await newDoc("styles")
        _ = try await cli(["doc", "add-layer", url.path, "--text", "Title\nBody words", "--size", "20", "--name", "T"])
        var r = try await cli(["doc", "type-styles", url.path, "new", "Strong", "fauxBold=on", "color=#ff0000"])
        #expect(r["characterStyles"]?.array?.count == 1)
        #expect(try doc(url).styles.character[0].fields == [.fauxBold, .color])
        _ = try await cli(["doc", "type-styles", url.path, "apply", "Strong", "--layer", "T", "--text", "words"])
        var t = try text(url, "T")
        #expect(t.runs.filter { $0.fauxBold }.map(\.text) == ["words"])
        // changing the style changes the text; an override stays
        _ = try await cli(["doc", "type-styles", url.path, "edit", "strong", "color=#0000ff"])
        t = try text(url, "T")
        #expect(t.runs.last?.color == RGB(0, 0, 1) && t.runs.first?.color != RGB(0, 0, 1))
        _ = try await cli(["doc", "type", url.path, "T", "style", "--text", "words", "underline=on", "color=#00ff00"])
        r = try await cli(["doc", "type-styles", url.path])
        #expect(r["characterStyles"]?.array?.first?["overridden"]?.array?.count == 1)
        _ = try await cli(["doc", "type-styles", url.path, "redefine", "Strong", "--layer", "T"])
        #expect(try doc(url).styles.character[0].character.underline && doc(url).styles.character[0].character.color == RGB(0, 1, 0))
        _ = try await cli(["doc", "type", url.path, "T", "style", "--text", "words", "fauxBold=off"])
        _ = try await cli(["doc", "type-styles", url.path, "clear", "--layer", "T", "--text", "words"])
        #expect(try text(url, "T").runs.last?.fauxBold == true)

        _ = try await cli(["doc", "type-styles", url.path, "new", "Heading", "--kind", "paragraph", "size=48", "align=center"])
        _ = try await cli(["doc", "type-styles", url.path, "apply", "Heading", "--layer", "T", "--paragraphs", "1"])
        t = try text(url, "T")
        #expect(t.runs[0].size == 48 && t.paragraphStyle(0).alignment == .center && t.paragraphStyle(1).alignment != .center && t.runs.last?.size == 20)

        // into another document; names already there stay
        let two = try await newDoc("styles-2")
        r = try await cli(["doc", "type-styles", two.path, "load", "--from", url.path])
        #expect(r["loaded"]?.number == 2)
        r = try await cli(["doc", "type-styles", two.path, "load", "--from", url.path])
        #expect(r["loaded"]?.number == 0)
        _ = try await cli(["doc", "type-styles", url.path, "delete", "Heading"])
        #expect(try doc(url).styles.paragraph.isEmpty && text(url, "T").runs[0].size == 48)
        await #expect(throws: AgentError.self) { try await cli(["doc", "type-styles", url.path, "apply", "Nothing", "--layer", "T"]) }
    }
}
