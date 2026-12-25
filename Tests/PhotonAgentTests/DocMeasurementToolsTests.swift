import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc measurement`. One after another: the log is one file.
@Suite(.serialized) struct DocMeasurementToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func measuring() async throws {
        let dir = Sandbox.dir(), doc = dir.appendingPathComponent("m.photon").path
        _ = try await cli(["doc", "new", doc, "--width", "400", "--height", "300"])
        _ = try await cli(["doc", "measurement", "delete", "--rows", "all"])
        #expect(try await cli(["doc", "measurement", "scale", doc])["scale"]?["text"] == "1 pixels = 1.0000 pixels")
        var r = try await cli(["doc", "measurement", "scale", doc, "--pixel-length", "50", "--logical-length", "2", "--units", "m"])
        #expect(r["scale"]?["factor"] == 25)
        r = try await cli(["doc", "measurement", "record", doc, "--selection", "rect:0,0,100,50", "--selection", "rect:200,100,50,50"])
        let m = try #require(r["measurements"]?.array)
        #expect(m.map { $0["label"]?.string } == ["Measurement 1", "Measurement 1 - Feature 1", "Measurement 1 - Feature 2"] && m[0]["area"] == 12 && m[1]["perimeter"] == 12 && m[0]["document"] == "m.photon" && m[0]["grayMean"] == 255)
        r = try await cli(["doc", "measurement", "record", doc, "--line", "0,0,30,40"])
        #expect(r["measurements"]?.array?.first?["length"] == 2 && r["measurements"]?.array?.first?["n"] == 4)
        _ = try await cli(["doc", "count", "add", doc, "--at", "10,10/20,20/30,30"])
        #expect(try await cli(["doc", "measurement", "record", doc, "--count", "active"])["measurements"]?.array?.first?["count"] == 3)
        for bad in [["record", doc], ["record", doc, "--line", "1,1,1,1"], ["record", doc, "--count", "none"], ["scale", doc, "--pixel-length", "0"], ["log", doc], ["delete"], ["delete", "--rows", "99"], ["what"], ["marker", doc, "--length", "99"], ["log", "--sort", "nope"]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "measurement"] + bad) }
        }
        r = try await cli(["doc", "measurement", "log", "--sort", "area", "--descending"])
        #expect(r["measurements"]?.array?.compactMap { $0["n"]?.number } == [1, 2, 3, 4, 5])
        // what's recorded
        r = try await cli(["doc", "measurement", "data-points", "--source", "ruler", "--points", "Length", "--points", "angle"])
        #expect(r["ruler"] == ["length", "angle"] && r["count"]?.array?.count == 7)
        #expect(try await cli(["doc", "measurement", "record", doc, "--line", "0,0,30,40"])["measurements"]?.array?.first?["document"] == nil)
        _ = try await cli(["doc", "measurement", "data-points", "--points", "all"])
        // out
        let out = dir.appendingPathComponent("m.txt")
        r = try await cli(["doc", "measurement", "export", "--out", out.path, "--rows", "2,3"])
        #expect(r["rows"] == 2)
        #expect(try String(contentsOf: out, encoding: .utf16).components(separatedBy: "\n").count == 4)
        await #expect(throws: AgentError.self) { try await cli(["doc", "measurement", "export", "--out", out.path]) }
        r = try await cli(["doc", "measurement", "delete", "--rows", "1,2,3"])
        #expect(r["measurements"]?.array?.count == 3)
        // presets and the marker
        _ = try await cli(["doc", "measurement", "presets", "--preset", "Site plan", "--pixel-length", "20", "--logical-length", "1", "--units", "ft"])
        r = try await cli(["doc", "measurement", "scale", doc, "--preset", "Site plan"])
        #expect(r["scale"]?["units"] == "ft")
        r = try await cli(["doc", "measurement", "marker", doc, "--length", "10", "--color", "white", "--text-position", "top"])
        #expect(r["pixels"] == 200 && r["layer"]?["name"] == "Measurement Scale Marker")
        _ = try await cli(["doc", "measurement", "marker", doc, "--length", "5", "--replace"])
        #expect(ScaleMarker.markers(in: try DocumentPackage(directory: URL(fileURLWithPath: doc)).read()).count == 1)
        r = try await cli(["doc", "measurement", "presets", "--preset", "Site plan", "--delete"])
        #expect(r["presets"]?.array?.isEmpty == true)
        #expect(try await cli(["doc", "measurement", "scale", doc, "--preset", "default"])["scale"]?["factor"] == 1)
    }
}
