import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite(.serialized) struct EnhanceToolsTests {
    init() { _ = Sandbox.ready }

    final class Box: @unchecked Sendable { var out: [String] = []; var err: [String] = [] }

    private func cli(_ argv: [String], _ box: Box) async -> Int32 {
        await CLI.run(argv, print: { box.out.append($0) }, error: { box.err.append($0) })
    }

    /// A RAW for the tests: a small linear DNG (not one Enhance made).
    private func raw(_ dir: URL, _ name: String = "IMG_1.dng") throws -> URL {
        let w = 240, h = 160, n = w * h          // Apple's decoder wants ~200 px or more
        var img = PlanarImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let v = 0.05 + 0.4 * Float(x) / Float(w)
            img.data[y * w + x] = v; img.data[n + y * w + x] = v; img.data[2 * n + y * w + x] = v * 0.9
        } }
        let url = dir.appendingPathComponent(name)
        try EnhanceDNGWriter.write(img, metadata: .init(make: "Test", model: "Camera", software: "Photon tests"), to: url)
        return url
    }

    @Test func rawDetailsMakesAStackedDNGWithTheOriginalsSettings() async throws {
        let d = Sandbox.dir()
        let r = try raw(d)
        let box = Box()
        #expect(await cli(["set-settings", r.path, "--set", "exposure=0.4", "--set", "noise=20"], box) == 0, "\(box.err)")
        #expect(await cli(["rate", r.path, "4"], box) == 0, "\(box.err)")
        #expect(await cli(["enhance", r.path, "--raw-details", "--stack"], box) == 0, "\(box.err)")
        let o = try JSON.parse(box.out.last!)
        let out = d.appendingPathComponent("IMG_1-Enhanced-RD.dng")
        #expect(o["output"]?.string.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == out.standardizedFileURL.path)
        #expect(o["suffix"] == "Enhanced-RD" && o["width"] == 240 && o["stacked"] == true)
        #expect(FileManager.default.fileExists(atPath: out.path))
        let s = try #require(try Sidecar.load(for: out))
        #expect(s.light.exposure == 0.4 && s.detail.noiseLuminance == 20)          // Raw Details keeps manual NR
        let m = try #require(Sidecar.metadata(for: out)), om = try #require(Sidecar.metadata(for: r))
        #expect(m.rating == 4 && m.stack?.top == true && om.stack?.id == m.stack?.id)
        // the new photo is in the folder's list, and an enhanced photo can't be enhanced again
        #expect(await cli(["list", d.path], box) == 0)
        #expect(try JSON.parse(box.out.last!)["photos"]?.array?.compactMap { $0["name"]?.string }.contains("IMG_1-Enhanced-RD.dng") == true)
        #expect(await cli(["enhance", out.path, "--raw-details"], box) != 0)
        #expect(box.err.last?.contains("Enhance") == true || box.err.last?.contains("enhance") == true)
    }

    @Test func denoiseAndSuperResolutionNeedTheModels() async throws {
        let d = Sandbox.dir()
        let r = try raw(d)
        let jpg = Sandbox.photo(d, "a.jpg")
        let box = Box()
        #expect(await cli(["enhance", r.path], box) != 0)                         // Denoise 50 by default
        #expect(box.err.last?.contains("install-enhance-models") == true, "\(box.err)")
        #expect(await cli(["enhance", jpg.path, "--super-resolution"], box) != 0)
        #expect(box.err.last?.contains("install-enhance-models") == true)
        #expect(await cli(["enhance", jpg.path, "--denoise", "40"], box) != 0)    // a JPEG takes only Super Resolution
        #expect(box.err.last?.contains("RAW") == true)
        #expect(await cli(["enhance", r.path, "--denoise", "140"], box) != 0)
        #expect(!FileManager.default.fileExists(atPath: d.appendingPathComponent("IMG_1-Enhanced-NR.dng").path))
    }

    @Test func installEnhanceModelsReportsWhatsThere() async throws {
        let out = try await Sandbox.call("photon_install_enhance_models", [:])
        let models = try #require(out["models"]?.array)
        #expect(models.count == 2 && models.allSatisfy { $0["installed"] == false })
        #expect(out["howToInstall"]?.string?.contains("install.sh") == true)
        let d = Sandbox.dir()
        do {
            _ = try await Sandbox.call("photon_install_enhance_models", ["path": .string(d.path)])
            Issue.record("an empty folder installs nothing")
        } catch {
            #expect("\(error)".contains("No Enhance models"))
        }
    }

    @Test func optionsFollowTheFlags() throws {
        func o(_ j: JSON) throws -> EnhanceOptions { try EnhanceTools.options(try Arguments(j)) }
        #expect(try o([:]) == EnhanceOptions(denoise: true, amount: 50, createStack: false))
        #expect(try o(["denoise": 30, "super_resolution": true, "stack": true]) == EnhanceOptions(denoise: true, amount: 30, superResolution: true, createStack: true))
        #expect(try o(["super_resolution": true]).denoise == false)
        #expect(try o(["raw_details": true]) == EnhanceOptions(denoise: false, rawDetails: true, createStack: false))
    }
}
