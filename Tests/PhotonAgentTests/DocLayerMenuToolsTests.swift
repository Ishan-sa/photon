import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// The Select and Layer menus' smaller commands: Grow, Similar, Matting, From Transparency,
/// Combine Shapes, Reverse, Delete Hidden Layers and the Layers panel's filter.
@Suite struct DocLayerMenuToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    /// 200 × 100, transparent, with a red pixel disc "Dot" (its edge soft).
    func newDoc() async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("m.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "200", "--height", "100", "--background", "transparent"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "Dot"])
        _ = try await cli(["doc", "area", url.path, "Dot", "fill", "ellipse:20,20,60,60", "--color", "#cc3333"])
        return url
    }

    @Test func growAndSimilar() async throws {
        let url = try await newDoc()
        _ = try await cli(["doc", "area", url.path, "Dot", "fill", "rect:120,20,40,40", "--color", "#cc3333"])
        func bounds(_ modify: String) async throws -> CGRect {
            _ = try await cli(["doc", "selection", url.path, "save", "S", "rect:45,45,10,10", "--modify", modify])
            let d = try read(url), pkg = DocumentPackage(directory: url)
            let saved = try #require(d.savedSelections.first { $0.name == "S" })
            return try #require(DocumentSelection.bounds(saved.mask, canvas: d.size, rasters: DocumentSelection.rasters(pkg)))
        }
        let g = try await bounds("grow=20"), s = try await bounds("similar=20")
        #expect(abs(g.minX - 20) < 3 && abs(g.maxX - 80) < 3)
        #expect(abs(s.minX - 20) < 3 && abs(s.maxX - 160) < 3)
        await #expect(throws: AgentError.self) { try await cli(["doc", "selection", url.path, "save", "S", "rect:45,45,10,10", "--modify", "grow=300"]) }
    }

    @Test func mattingAndFromTransparency() async throws {
        let url = try await newDoc()
        #expect(try await cli(["doc", "matting", url.path, "Dot", "defringe", "--width", "2"])["done"]?.string == "Defringe")
        #expect(try await cli(["doc", "matting", url.path, "Dot", "decontaminate", "--amount", "50"])["done"]?.string == "Color Decontaminate")
        #expect(try await cli(["doc", "matting", url.path, "Dot", "remove-white"])["done"]?.string == "Remove White Matte")
        await #expect(throws: AgentError.self) { try await cli(["doc", "matting", url.path, "Dot", "defringe", "--width", "500"]) }
        _ = try await cli(["doc", "mask", url.path, "Dot", "from-transparency"])
        #expect(try read(url).allLayers.first { $0.name == "Dot" }?.mask != nil)
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, "Dot", "from-transparency"]) }
    }

    @Test func layersInOrder() async throws {
        let url = try await newDoc()
        for (n, s) in [("A", "rect:10,10,50,50"), ("B", "rect:40,40,50,50"), ("C", "ellipse:100,10,40,40")] {
            _ = try await cli(["doc", "add-layer", url.path, "--shape", s, "--fill", "#3366cc", "--name", n])
        }
        func names() throws -> [String] { DocOperations.rows(try read(url)).map(\.layer.name) }
        let was = try names()
        _ = try await cli(["doc", "arrange", url.path, "reverse", "A", "C"])
        #expect(try names() == was.map { $0 == "A" ? "C" : $0 == "C" ? "A" : $0 })
        #expect(try await cli(["doc", "arrange", url.path, "subtract-front", "A", "B"])["combined"]?.number == 2)
        #expect(try names().filter { ["A", "B"].contains($0) } == ["A"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "arrange", url.path, "unite", "A", "Dot"]) }

        #expect(try await cli(["doc", "info", url.path, "--filter", "kind:shape"])["count"]?.number == 2)
        #expect(try await cli(["doc", "info", url.path, "--filter", "name:dot"])["count"]?.number == 1)
        await #expect(throws: AgentError.self) { try await cli(["doc", "info", url.path, "--filter", "kind:cat"]) }

        await #expect(throws: AgentError.self) { try await cli(["doc", "arrange", url.path, "delete-hidden"]) }
        _ = try await cli(["doc", "set", url.path, "C", "visible=false"])
        _ = try await cli(["doc", "arrange", url.path, "delete-hidden"])
        #expect(try !names().contains("C") && names().contains("Dot"))
    }
}
