import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc retouch clone` with the Clone Source panel's settings.
@Suite struct CloneSourceToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    private func made(_ dir: URL, _ name: String, _ shapes: [(String, String)], width: Int = 200) async throws -> String {
        let doc = dir.appendingPathComponent(name + ".photon").path
        _ = try await cli(["doc", "new", doc, "--width", "\(width)", "--height", "100", "--background", "#ffffff"])
        for (r, c) in shapes { _ = try await cli(["doc", "add-layer", doc, "--shape", r, "--fill", c]) }
        return doc
    }
    private func at(_ doc: String, _ x: Int, _ y: Int) throws -> [Int] {
        let p = DocumentPackage(directory: URL(fileURLWithPath: doc)), s = try #require(DocInfo.sample(try p.read(), renderer: DocumentRenderer(package: p), at: CGPoint(x: x, y: y)))
        return [s.r, s.g, s.b].map { $0 > 0.5 ? 1 : 0 }
    }

    @Test func turned() async throws {
        let dir = Sandbox.dir()
        let doc = try await made(dir, "a", [("rect:10,10,10,10", "#ff0000"), ("rect:20,10,10,10", "#0000ff")])
        let r = try await cli(["doc", "retouch", doc, "clone", "120,60", "--source", "20,15", "--scale", "200", "--flip", "horizontal", "--size", "60", "--hardness", "100"])
        #expect(r["strokesAdded"] == 1, "\(r)")
        #expect(try at(doc, 135, 60) == [1, 0, 0] && at(doc, 105, 60) == [0, 0, 1] && at(doc, 120, 85) == [1, 1, 1])
        // a source on the stroke's own start is fine once it is turned
        _ = try await cli(["doc", "retouch", doc, "clone", "20,15", "--source", "20,15", "--angle", "180", "--size", "30", "--hardness", "100"])
        #expect(try at(doc, 15, 15) == [0, 0, 1] && at(doc, 25, 15) == [1, 0, 0])
    }

    @Test func anotherDocument() async throws {
        let dir = Sandbox.dir()
        let doc = try await made(dir, "b", []), other = try await made(dir, "c", [("rect:10,10,40,40", "#00aa00")], width: 80)
        _ = try await cli(["doc", "retouch", doc, "clone", "100,50", "--source", "30,30", "--source-doc", other, "--size", "30", "--hardness", "100"])
        #expect(try at(doc, 100, 50) == [0, 1, 0] && at(doc, 130, 50) == [1, 1, 1])
        // the source document isn't needed any more
        try FileManager.default.removeItem(atPath: other)
        #expect(try at(doc, 100, 50) == [0, 1, 0])
    }

    @Test func alignedOff() async throws {
        let doc = try await made(Sandbox.dir(), "d", [("rect:10,10,20,20", "#ff0000")])
        _ = try await cli(["doc", "retouch", doc, "clone", "80,60;160,60", "--source", "20,20", "--size", "10", "--hardness", "100"])
        #expect(try at(doc, 80, 60) == [1, 0, 0] && at(doc, 160, 60) == [1, 1, 1])
        _ = try await cli(["doc", "retouch", doc, "clone", "80,80;160,80", "--source", "20,20", "--size", "10", "--hardness", "100", "--aligned", "false"])
        #expect(try at(doc, 80, 80) == [1, 0, 0] && at(doc, 160, 80) == [1, 0, 0])
    }

    @Test func refuses() async throws {
        let doc = try await made(Sandbox.dir(), "e", [])
        for bad in [["--source", "50,50"], ["--source", "20,20", "--scale", "0"], ["--source", "20,20", "--scale", "10,20,30"], ["--source", "20,20", "--flip", "sideways"],
                    ["--source", "20,20", "--source-doc", "/nowhere.photon"], ["--source", "20,20", "--angle", "900"]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["doc", "retouch", doc, "clone", "50,50"] + bad) }
        }
        await #expect(throws: AgentError.self) { try await cli(["doc", "retouch", doc, "spot-healing", "50,50", "--scale", "200"]) }
    }
}
