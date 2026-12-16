import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct DevelopSectionTests {
    init() { _ = Sandbox.ready }

    @Test func presenceLensAndEffectsKeys() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": [
            "texture=10", "clarity=20", "dehaze=-5", "distortion=12", "vignetting=-20", "vignettingMidpoint=30",
            "defringe=true", "lensProfile=false", "vignette=-30", "vignetteRoundness=40", "vignetteHighlights=10",
            "grain=15", "grainSize=60", "grainRoughness=70", "vignetteFeather=80", "vignetteMidpoint=20"]])
        let e = try #require(try Sidecar.load(for: p))
        #expect(e.light.texture == 10 && e.light.clarity == 20 && e.light.dehaze == -5)
        #expect(e.lens.distortion == 12 && e.lens.vignetting == -20 && e.lens.vignettingMidpoint == 30)
        #expect(e.lens.removeChromaticAberration && !e.lens.profile)
        #expect(e.effects.vignetteAmount == -30 && e.effects.vignetteRoundness == 40 && e.effects.vignetteHighlights == 10)
        #expect(e.effects.vignetteFeather == 80 && e.effects.vignetteMidpoint == 20)
        #expect(e.effects.grainAmount == 15 && e.effects.grainSize == 60 && e.effects.grainRoughness == 70)
        // a patch works the same way
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "patch": ["lens": ["profile": true], "effects": ["grainAmount": 0]]])
        let e2 = try #require(try Sidecar.load(for: p))
        #expect(e2.lens.profile && e2.effects.grainAmount == 0 && e2.effects.grainSize == 60)
    }

    @Test func presenceLensAndEffectsRanges() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        func fails(_ set: String, _ fragment: String) async {
            do {
                _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": [.string(set)]])
                Issue.record("expected \(set) to fail")
            } catch {
                #expect(error.localizedDescription.contains(fragment), "\(error.localizedDescription)")
            }
        }
        await fails("clarity=101", "light.clarity")
        await fails("dehaze=-101", "light.dehaze")
        await fails("distortion=150", "lens.distortion")
        await fails("vignettingMidpoint=-1", "lens.vignettingMidpoint")
        await fails("vignette=-101", "effects.vignetteAmount")
        await fails("vignetteHighlights=-5", "effects.vignetteHighlights")
        await fails("grainSize=101", "effects.grainSize")
        await fails("defringe=maybe", "lens.removeChromaticAberration")
        #expect(try Sidecar.load(for: p) == nil)
    }

    @Test func infoSaysWhetherALensProfileExists() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let info = try await Sandbox.call("photo_info", ["photo": .string(p.path)])
        #expect(info["lensProfileSupported"] == false)          // a JPEG never has one
    }

    @Test func guidesViewShowsLensCorrections() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d, w: 120, h: 80)
        let ref = try PhotoRef.resolve(p.path)
        let plain = try Operations.preview(ref, view: .guides, longEdge: 120)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["distortion=80"]])
        let corrected = try Operations.preview(ref, view: .guides, longEdge: 120)
        #expect(pixels(plain) != pixels(corrected))
    }

    func pixels(_ cg: CGImage) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let ctx = CGContext(data: &px, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return px
    }
}

@Suite struct AutoToneAndHistogramTests {
    init() { _ = Sandbox.ready }

    @Test func autoToneBrightensADarkPhotoAndKeepsTheRest() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d, tint: (-70, -70, -70))
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["clarity=12", "temperature=8"]])
        let r = try await Sandbox.call("auto_tone", ["photo": .string(p.path)])
        let e = try #require(try Sidecar.load(for: p))
        #expect(e.light.exposure > 0)
        #expect(r["exposure"]?.number == e.light.exposure && r["blacks"]?.number == e.light.blacks)
        #expect(e.light.clarity == 12 && e.light.temperature == 8)
        #expect(Set(r.object?.keys.map { $0 } ?? []) == Set(Operations.toneKeys + ["photo"]))
    }

    @Test func statsReadTheBins() {
        var h = Histogram()
        h.luminance = [Float](repeating: 0, count: Histogram.bins)
        h.red = h.luminance; h.green = h.luminance; h.blue = h.luminance
        h.luminance[0] = 50; h.luminance[Histogram.bins - 1] = 50        // half black, half white
        h.red[Histogram.bins - 1] = 1; h.green[0] = 1; h.blue[0] = 1
        h.highlightClipping = 0.5; h.shadowClipping = 0.25; h.crushedShadows = 0.125
        let s = Operations.histogramStats(h)
        #expect(s["highlightClippingPercent"] == 50 && s["shadowClippingPercent"] == 25 && s["crushedShadowsPercent"] == 12.5)
        #expect(s["luminancePercentiles"]?["p25"] == 1 && s["luminancePercentiles"]?["p75"] == 255)
        #expect(s["meanLuminance"] == 128)
        #expect(s["meanRGB"] == [255, 1, 1])
        let buckets = s["luminanceBuckets"]?.array ?? []
        #expect(buckets.count == 16 && buckets.first == 50 && buckets.last == 50)
    }

    @Test func histogramToolAndPreviewReportClipping() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let before = try await Sandbox.call("histogram", ["photo": .string(p.path)])
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["exposure=4"]])
        let after = try await Sandbox.call("histogram", ["photo": .string(p.path)])
        #expect((after["highlightClippingPercent"]?.number ?? 0) > (before["highlightClippingPercent"]?.number ?? 0))
        #expect((after["meanLuminance"]?.number ?? 0) > (before["meanLuminance"]?.number ?? 0))
        let original = try await Sandbox.call("histogram", ["photo": .string(p.path), "view": "original"])
        #expect(original["meanLuminance"] == before["meanLuminance"])
        let r = try await Tools.call("render_preview", ["photo": .string(p.path), "long_edge": 64])
        #expect(r.json["histogram"]?["highlightClippingPercent"] != nil)
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("histogram", ["photo": .string(p.path), "view": "guides"]) }
    }
}

@Suite struct PresetToolTests {
    init() { _ = Sandbox.ready }

    @Test func saveApplyListAndDelete() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d), q = Sandbox.photo(d, "b.jpg")
        let name = "Look \(UUID().uuidString.prefix(6))"
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["contrast=30", "exposure=1", "grain=20", "sharpen=50"]])
        let saved = try await Sandbox.call("save_preset", ["photo": .string(p.path), "name": .string(name), "groups": ["light,effects"]])
        #expect(saved["preset"]?["groups"] == ["light", "effects"])
        #expect(FileManager.default.fileExists(atPath: saved["file"]?.string ?? ""))

        _ = try await Sandbox.call("apply_preset", ["photo": .string(q.path), "preset": .string(name.uppercased())])
        let e = try #require(try Sidecar.load(for: q))
        #expect(e.light.contrast == 30 && e.effects.grainAmount == 20)
        #expect(e.light.exposure == 0 && e.detail.sharpenAmount == 0)      // not in the preset's groups

        let list = try await Sandbox.call("list_presets", ["photo": .string(q.path)])
        let mine = try #require(list["presets"]?.array?.first { $0["name"]?.string == name })
        #expect(mine["applied"] == true && mine["builtIn"] == false)
        #expect(list["presets"]?.array?.contains { $0["name"] == "Moody" && $0["builtIn"] == true && $0["applied"] == false } == true)

        // same name again needs replace; then it overwrites the same preset
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("save_preset", ["photo": .string(p.path), "name": .string(name)]) }
        let again = try await Sandbox.call("save_preset", ["photo": .string(p.path), "name": .string(name), "replace": true])
        #expect(again["replaced"] == true && again["preset"]?["id"] == saved["preset"]?["id"])
        #expect(Operations.presetStore.list().filter { $0.name == name }.count == 1)

        _ = try await Sandbox.call("delete_preset", ["preset": .string(name)])
        #expect(!Operations.presetStore.list().contains { $0.name == name })
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("delete_preset", ["preset": .string(name)]) }
    }

    @Test func builtInsApplyButCantBeOverwrittenOrDeleted() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        _ = try await Sandbox.call("apply_preset", ["photo": .string(p.path), "preset": "b&w classic"])
        #expect(try Sidecar.load(for: p)?.light.saturation == -100)
        let id = try #require(Preset.builtIns.first { $0.name == "Moody" }?.id.uuidString)
        _ = try await Sandbox.call("apply_preset", ["photo": .string(p.path), "preset": .string(id)])
        #expect(try Sidecar.load(for: p)?.light.highlights == -60)
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("save_preset", ["photo": .string(p.path), "name": "Punchy"]) }
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("delete_preset", ["preset": "Punchy"]) }
        await #expect(throws: AgentError.self) {
            _ = try await Sandbox.call("save_preset", ["photo": .string(p.path), "name": "Odd", "groups": ["sparkle"]])
        }
        await #expect(throws: AgentError.self) { _ = try await Sandbox.call("apply_preset", ["photo": .string(p.path), "preset": "Nope"]) }
    }

    @Test func savePresetFromTheCommandLine() throws {
        let (t, a) = try CLI.parse(["save-preset", "p.jpg", "Warm", "--group", "light", "--group", "whiteBalance", "--replace"])
        #expect(t.name == "save_preset")
        #expect(a == ["photo": "p.jpg", "name": "Warm", "groups": ["light", "whiteBalance"], "replace": true])
        let (u, b) = try CLI.parse(["presets"])
        #expect(u.name == "list_presets" && b == [:])
    }
}
