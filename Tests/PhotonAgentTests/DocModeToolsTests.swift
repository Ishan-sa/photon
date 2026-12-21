import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc mode` (Image ▸ Mode ▸ 8 / 16 Bits/Channel), `doc new --bits`, bit depth in `doc info`,
/// and `convert-profile`'s intents.
@Suite struct DocModeToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    @Test func modeShowsAndChangesTheBitDepth() async throws {
        let url = Sandbox.dir().appendingPathComponent("mode.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "64", "--height", "16", "--color-space", "proPhotoRGB", "--bits", "16", "--replace"])
        var d = try read(url)
        #expect(d.canvas.bitDepth == 16 && d.canvas.colorSpace == .proPhotoRGB)
        let info = try await cli(["doc", "info", url.path])
        #expect(info["canvas"]?["bitDepth"] == 16 && info["canvas"]?["mode"] == "RGB/16")

        var r = try await cli(["doc", "mode", url.path])
        #expect(r["after"] == "RGB/16" && r["profile"] == "ProPhoto RGB")
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#336699", "--name", "Blue"])
        _ = try await cli(["doc", "convert-profile", url.path, "proPhotoRGB", "--flatten"])     // Flatten Image
        r = try await cli(["doc", "mode", url.path, "8"])
        #expect(r["before"] == "RGB/16" && r["after"] == "RGB/8" && r["dither"] == true)
        d = try read(url)
        #expect(d.canvas.bitDepth == 8)
        if case .paint(let p) = d.layers[0].content, let a = p.bitmapAssetID {
            #expect(DocumentPackage(directory: url).bitmap(a)?.bitsPerComponent == 8)
        } else { Issue.record("flattened pixels") }
        r = try await Sandbox.call("photon_doc_mode", ["doc": .string(url.path), "bits": 16])
        #expect(r["after"] == "RGB/16")
        await #expect(throws: AgentError.self) { try await cli(["doc", "mode", url.path, "32"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "new", url.path, "--width", "4", "--height", "4", "--bits", "12", "--replace"]) }
    }

    @Test func convertReportsTheIntentItUses() async throws {
        let url = Sandbox.dir().appendingPathComponent("intent.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "8", "--height", "8", "--replace"])
        var r = try await cli(["doc", "convert-profile", url.path, "prophoto", "--intent", "perceptual"])
        #expect(r["intent"] == "perceptual" && r["effectiveIntent"] == "relativeColorimetric" && r["whitePointShift"] == false)
        r = try await cli(["doc", "convert-profile", url.path, "sRGB", "--intent", "absolute"])
        #expect(r["effectiveIntent"] == "absoluteColorimetric" && r["whitePointShift"] == true)
        // the Background (white) is yellow now: ProPhoto's D50 white in sRGB
        let d = try read(url)
        if case .fill(let f) = d.layers[0].content, case .solid(let c) = f.kind {
            #expect(c.r > 0.99 && c.b < 0.9, "\(c)")
        } else { Issue.record("Background fill") }
    }
}
