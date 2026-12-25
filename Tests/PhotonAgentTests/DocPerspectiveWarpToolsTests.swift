import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// doc perspective-warp / photon_doc_perspective_warp.
@Suite struct DocPerspectiveWarpToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func layer(_ url: URL, _ name: String) throws -> DocLayer { try #require(try DocumentPackage(directory: url).read().allLayers.first { $0.name == name }) }

    func document(_ name: String) async throws -> URL {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, w: 300, h: 200), url = dir.appendingPathComponent(name)
        _ = try await cli(["doc", "new", url.path, "--width", "300", "--height", "200", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--image", photo.path, "--name", "Photo"])
        return url
    }

    @Test func aSmartFilterWithTwoFaces() async throws {
        let url = try await document("faces.photon")
        // two planes 3 px apart are joined
        var out = try await cli(["doc", "perspective-warp", url.path, "Photo", "40,60 140,30 143,170 36,150; 143,31 260,55 266,150 145,169", "--auto", "vertical"])
        var w = try #require(out["perspectiveWarp"])
        #expect(w["planes"]?.array?.count == 2 && w["joined"]?.array?.count == 1 && w["straight"]?.array?.count == 3)
        #expect(w["straight"]?.array?.allSatisfy { $0["direction"] == "vertical" } == true)
        let to = try #require(w["planes"]?.array?.first?["to"]?.array).compactMap { $0.array?.first?.number }
        #expect(to[0] == to[3] && to[1] == to[2])
        var f = try #require(try layer(url, "Photo").filters.first)
        #expect(f.kind == .perspectiveWarp && f.perspectiveWarp?.planes.count == 2 && f.perspectiveWarp?.isIdentity == false)
        #expect(try layer(url, "Photo").filterMask != nil)
        // the same filter again: a pin, and a side let go
        out = try await Sandbox.call("photon_doc_perspective_warp", ["doc": .string(url.path), "layer": "Photo", "filter": 1, "free": "38,100", "pins": "40,60>20,50"])
        f = try #require(try layer(url, "Photo").filters.first)
        #expect(try layer(url, "Photo").filters.count == 1 && f.perspectiveWarp?.straight.count == 2)
        #expect(out["perspectiveWarp"]?["planes"]?.array?.first?["to"]?.array?.first == [20, 50])
        // JSON planes with their new corners, in any order round
        out = try await Sandbox.call("photon_doc_perspective_warp", ["doc": .string(url.path), "layer": "Photo", "filter": 1,
                                                                     "planes": [["at": [[200, 60], [200, 140], [100, 140], [100, 60]], "to": [[220, 40], [220, 160], [100, 140], [100, 60]]]]])
        w = try #require(out["perspectiveWarp"])
        #expect(w["planes"]?.array?.first?["to"] == [[100, 60], [220, 40], [220, 160], [100, 140]] && w["pinsMoved"] == 2 && w["planes"]?.array?.first?["offHomography"] == 0)
        out = try await cli(["doc", "perspective-warp", url.path, "Photo", "--filter", "1", "--remove-warp"])
        #expect(out["perspectiveWarp"]?["pinsMoved"] == 0 && out["perspectiveWarp"]?["planes"]?.array?.count == 1)
        out = try await cli(["doc", "perspective-warp", url.path, "Photo"])
        #expect(out["perspectiveWarps"]?.array?.count == 1)
    }

    @Test func aPixelLayerForGood() async throws {
        let url = try await document("pixels.photon")
        _ = try await cli(["doc", "rasterize", url.path, "Photo"])
        let was = try layer(url, "Photo")
        let out = try await cli(["doc", "perspective-warp", url.path, "Photo", "100,60 200,60 200,140 100,140 > 100,60 240,30 240,170 100,140"])
        let now = try layer(url, "Photo")
        #expect(now.filters.isEmpty && now.content != was.content && out["notes"]?.array?.count == 1)
        guard case .paint = now.content else { Issue.record("not a pixel layer"); return }
    }

    @Test func whatItRefuses() async throws {
        let url = try await document("no.photon"), box = "100,60 200,60 200,140 100,140"
        for bad in [["1,2 3,4"], ["100,60 200,140 200,60 100,140,3"], ["100,60 101,60 101,140 100,140"], [box + "; 150,80 250,80 250,120 150,120"], [box + " > 100,60 200,60 90,20 100,140"],
                    [box, "--auto", "sideways"], [box, "--pins", "100,60>400,400"], [box, "--filter", "1"], ["--auto", "both"]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "perspective-warp", url.path, "Photo"] + bad) }
        }
        #expect(try layer(url, "Photo").filters.isEmpty)
        _ = try await cli(["doc", "add-layer", url.path, "--adjustment", "invert", "--name", "Invert"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "perspective-warp", url.path, "Invert", box]) }
    }
}
