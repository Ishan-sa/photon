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

    /// `doc new --mode grayscale`, `doc mode --mode`, and what a Grayscale document refuses.
    @Test func grayscaleAndBack() async throws {
        let dir = Sandbox.dir(), url = dir.appendingPathComponent("grey.photon")
        var r = try await cli(["doc", "new", url.path, "--width", "32", "--height", "16", "--mode", "grayscale", "--bits", "16", "--replace"])
        #expect(try read(url).canvas == DocCanvas(width: 32, height: 16, ppi: try read(url).canvas.ppi, colorSpace: .grayGamma22, bitDepth: 16))
        #expect(try await cli(["doc", "info", url.path])["canvas"]?["mode"] == "Gray/16")
        for bad in [["doc", "new", url.path, "--width", "4", "--height", "4", "--mode", "grayscale", "--color-space", "sRGB", "--replace"],
                    ["doc", "new", url.path, "--width", "4", "--height", "4", "--mode", "multitone", "--replace"],
                    ["doc", "mode", url.path, "--mode", "nothing"], ["doc", "mode", url.path, "--flatten"],
                    ["doc", "add-layer", url.path, "--adjustment", "hueSaturation"],
                    ["doc", "assign-profile", url.path, "sRGB"]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(bad) }
        }

        let rgb = dir.appendingPathComponent("rgb.photon")
        _ = try await cli(["doc", "new", rgb.path, "--width", "32", "--height", "16", "--replace"])
        _ = try await cli(["doc", "add-layer", rgb.path, "--fill", "#ff0000", "--name", "Red"])
        _ = try await cli(["doc", "add-layer", rgb.path, "--adjustment", "vibrance"])
        r = try await cli(["doc", "mode", rgb.path, "--mode", "grayscale", "--bits", "16"])
        #expect(r["before"] == "RGB/8" && r["after"] == "Gray/16" && r["profile"] == "Gray Gamma 2.2" && r["mode"] == "grayscale")
        if case .array(let gone)? = r["discarded"] { #expect(gone.count == 1) } else { Issue.record("discarded") }
        #expect(try read(rgb).layers.count == 2)
        // red's light is 22% of white's, which is number 129 in Gray Gamma 2.2
        if case .array(let s)? = try await cli(["doc", "sample-color", rgb.path, "4,4"])["samples"] { #expect(s.first?["k"] == 49) } else { Issue.record("sample") }
        // out as a Grayscale PSD, and in again
        let psd = dir.appendingPathComponent("grey.psd"), back = dir.appendingPathComponent("back.photon")
        _ = try await cli(["doc", "export-psd", rgb.path, "--out", psd.path])
        #expect(try PSDFile.parse(Data(contentsOf: psd)).colorMode == 1)
        _ = try await cli(["doc", "import-psd", psd.path, "--out", back.path])
        #expect(try read(back).canvas.modeLabel == "Gray/16" && read(back).layers.map(\.name).contains("Red"))
        r = try await cli(["doc", "mode", rgb.path, "--mode", "rgb", "--bits", "8"])
        #expect(r["after"] == "RGB/8" && r["profile"] == "sRGB IEC61966-2.1")
        if case .fill(let f) = try read(rgb).layers[1].content, case .solid(let c) = f.kind { #expect(abs(c.r - c.g) < 1e-6 && abs(c.g - c.b) < 1e-6) } else { Issue.record("fill") }
    }
}
