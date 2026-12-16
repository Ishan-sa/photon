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
