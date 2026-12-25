import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// 32 Bits/Channel through the commands: `doc mode --bits 32`, `doc hdr-toning`, `doc preview-32`, the files, and what is refused.
@Suite struct DocFloatToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    @Test func aWholeJob() async throws {
        let dir = Sandbox.dir(), url = dir.appendingPathComponent("light.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "64", "--height", "40", "--background", "#808080", "--replace"])
        var r = try await cli(["doc", "mode", url.path, "32"])
        #expect(r["after"] == "RGB/32" && r["bitDepth"] == 32)
        _ = try await cli(["doc", "add-layer", url.path, "--adjustment", "exposure", "--params", "{\"exposure\": 3}"])
        r = try await cli(["doc", "sample-color", url.path, "10,10"])
        let light = r["samples"]?.array?.first?["light"]?.array?.compactMap(\.number) ?? []
        #expect(light.count == 3 && abs(light[0] - 1.727) < 0.03, "\(light)")                 // 0.216 three stops up

        for e in ["exr", "hdr", "pfm", "tif"] {
            let out = dir.appendingPathComponent("light.\(e)")
            r = try await cli(["doc", "export", url.path, "--out", out.path, "--existing", "replace"])
            #expect(r["path"]?.string == out.path)
            let again = dir.appendingPathComponent("again-\(e).photon")
            _ = try await cli(["doc", "new", again.path, "--from", out.path, "--replace"])
            let d = try read(again)
            #expect(d.canvas.bitDepth == 32, "\(e)")
            r = try await cli(["doc", "sample-color", again.path, "10,10"])
            let l = r["samples"]?.array?.first?["light"]?.array?.compactMap(\.number) ?? []
            #expect(l.count == 3 && abs(l[0] - light[0]) < 0.03, "\(e): \(l)")
        }

        r = try await cli(["doc", "preview-32", url.path, "--exposure", "-1.5"])
        #expect(r["exposure"] == -1.5 && r["method"] == "Exposure and Gamma")
        #expect(try read(url).canvas.floatPreview?.exposure == -1.5)

        r = try await cli(["doc", "hdr-toning", url.path, "highlight-compression", "--bits", "8"])
        #expect(r["before"] == "RGB/32" && r["after"] == "RGB/8")
        let d = try read(url)
        #expect(d.canvas.bitDepth == 8 && d.layers.count == 1 && d.layers[0].isBackground && d.canvas.floatPreview == nil)
    }

    @Test func coloursBrighterThanWhite() async throws {
        let url = Sandbox.dir().appendingPathComponent("bright.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "64", "--height", "40", "--bits", "32", "--replace"])
        func light() async throws -> [Double] { try await cli(["doc", "sample-color", url.path, "20,20"])["samples"]?.array?.first?["light"]?.array?.compactMap(\.number) ?? [] }
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#ff0000+3", "--name", "Lamp"])
        var l = try await light()
        #expect(l.count == 3 && abs(l[0] - 8) < 0.05 && abs(l[1]) < 0.01, "\(l)")
        _ = try await cli(["doc", "set", url.path, "Lamp", "color=white-1"])
        l = try await light()
        #expect(l.count == 3 && l.allSatisfy { abs($0 - 0.5) < 0.005 }, "\(l)")
        for bad in ["#ff0000+30", "#ff0000+x", "+2"] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["doc", "add-layer", url.path, "--fill", bad]) }
        }
    }

    @Test func refusals() async throws {
        let dir = Sandbox.dir(), url = dir.appendingPathComponent("no.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "32", "--height", "32", "--bits", "32", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#336699", "--name", "Blue"])
        _ = try await cli(["doc", "rasterize", url.path, "Blue"])
        for bad in [["doc", "add-layer", url.path, "--adjustment", "curves"], ["doc", "set", url.path, "Blue", "blend=screen"], ["doc", "filter", url.path, "Blue", "add", "median"],
                    ["doc", "equalize", url.path, "Blue"], ["doc", "mode", url.path, "--mode", "cmyk"], ["doc", "hdr-toning", url.path, "equalize-histogram", "--gamma", "2"],
                    ["doc", "preview-32", url.path, "--method", "highlight-compression", "--gamma", "2"]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(bad) }
        }
        _ = try await cli(["doc", "filter", url.path, "Blue", "add", "gaussian-blur", "radius=3"])
        _ = try await cli(["doc", "set", url.path, "Blue", "blend=multiply"])
        #expect(try read(url).layers.count == 2)
        let small = dir.appendingPathComponent("small.photon")
        _ = try await cli(["doc", "new", small.path, "--width", "8", "--height", "8", "--replace"])
        await #expect(throws: (any Error).self) { try await cli(["doc", "export", small.path, "--out", dir.appendingPathComponent("s.exr").path]) }
        await #expect(throws: (any Error).self) { try await cli(["doc", "preview-32", small.path]) }
        await #expect(throws: (any Error).self) { try await cli(["doc", "new", dir.appendingPathComponent("c.photon").path, "--width", "8", "--height", "8", "--mode", "cmyk", "--bits", "32"]) }
    }
}
