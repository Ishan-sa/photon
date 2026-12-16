import Testing
import CoreImage
import Foundation
@testable import PhotonCore

/// Auto (tone) on synthetic photos written to a temp folder.
struct AutoToneTests {
    /// A textured scene: `f` maps a 0…1 pattern value (and the pixel) to an 8-bit grey level.
    static func photo(_ name: String, _ f: @escaping (Double, Int, Int) -> Double) throws -> SourceImage {
        let url = TestImages.dir().appendingPathComponent(name)
        let cg = TestImages.cgImage(300, 200) { x, y in
            // smooth gradient plus fine texture, so every tone level is populated
            let t = 0.5 * Double(x) / 299 + 0.3 * Double(y) / 199 + 0.2 * (0.5 + 0.5 * sin(Double(x * 7 + y * 3) * 0.37))
            let v = UInt8(min(max(f(t, x, y), 0), 255).rounded())
            return (v, v, v)
        }
        TestImages.write(cg, to: url)
        return try SourceImage(url: url, isRAW: false)
    }

    /// Luminance (gamma, 0…1) percentiles and clipped share of the edited photo.
    static func measure(_ src: SourceImage, _ e: EditSettings) -> (median: Double, p99: Double, clipped: Double) {
        let (w, h, p) = TestImages.srgb8(Pipeline.render(src, e, maxDimension: nil))
        var lum: [Double] = []
        var clipped = 0
        for i in 0..<(w * h) {
            let r = Double(p[i * 4]), g = Double(p[i * 4 + 1]), b = Double(p[i * 4 + 2])
            lum.append((0.2126 * r + 0.7152 * g + 0.0722 * b) / 255)
            if max(r, g, b) >= 254 { clipped += 1 }
        }
        lum.sort()
        return (lum[lum.count / 2], lum[lum.count * 99 / 100], Double(clipped) / Double(w * h))
    }

    static func applying(_ l: LightParams, to e: EditSettings) -> EditSettings { var e = e; e.light = l; return e }

    @Test func darkPhotoIsBrightened() throws {
        let src = try Self.photo("dark.png") { t, _, _ in 4 + 55 * t }
        let l = AutoTone.estimate(src, EditSettings())
        #expect(l.exposure > 0.8, "\(l)")
        #expect(l.shadows >= 0 && l.highlights <= 0)
        let before = Self.measure(src, EditSettings()), after = Self.measure(src, Self.applying(l, to: EditSettings()))
        #expect(after.median > before.median + 0.15, "median \(before.median) → \(after.median)")
        #expect(after.median > 0.3 && after.median < 0.6, "median \(after.median)")
        #expect(after.clipped < 0.01, "clipped \(after.clipped)")
    }

    @Test func brightPhotoIsDarkenedAndClippingReduced() throws {
        // overexposed: everything bright, the top fifth blown
        let src = try Self.photo("bright.png") { t, _, _ in 175 + 110 * t }
        let l = AutoTone.estimate(src, EditSettings())
        #expect(l.exposure < -0.2, "\(l)")
        let before = Self.measure(src, EditSettings()), after = Self.measure(src, Self.applying(l, to: EditSettings()))
        #expect(after.median < before.median, "median \(before.median) → \(after.median)")
        #expect(after.clipped < before.clipped * 0.5, "clipped \(before.clipped) → \(after.clipped)")
    }

    @Test func wellExposedPhotoChangesLittle() throws {
        // every level from black to white equally often: a full, well-spread histogram
        let src = try Self.photo("normal.png") { _, x, y in Double((x * 7 + y * 13) * 37 % 256) }
        let l = AutoTone.estimate(src, EditSettings())
        #expect(abs(l.exposure) < 0.35, "\(l)")
        for v in [l.contrast, l.highlights, l.shadows, l.whites, l.blacks] { #expect(abs(v) <= 30, "ev \(l.exposure) c \(l.contrast) h \(l.highlights) s \(l.shadows) w \(l.whites) b \(l.blacks)") }
        let before = Self.measure(src, EditSettings()), after = Self.measure(src, Self.applying(l, to: EditSettings()))
        #expect(abs(after.median - before.median) < 0.08, "median \(before.median) → \(after.median)")
    }

    @Test func smallBrightAreaIsKeptFromBlowingOut() throws {
        // a dark room with a bright window in one corner (about 8% of the frame)
        let src = try Self.photo("window.png") { t, x, y in x > 240 && y < 55 ? 200 + 40 * t : 6 + 45 * t }
        let l = AutoTone.estimate(src, EditSettings())
        #expect(l.exposure > 0.3, "\(l)")
        let after = Self.measure(src, Self.applying(l, to: EditSettings()))
        #expect(after.clipped < 0.02, "clipped \(after.clipped) with \(l)")
    }

    @Test func deterministicAndIndependentOfCurrentTone() throws {
        let src = try Self.photo("det.png") { t, _, _ in 10 + 120 * t }
        let again = try SourceImage(url: src.url, isRAW: false)
        var e = EditSettings()
        let a = AutoTone.estimate(src, e)
        let b = AutoTone.estimate(src, e)
        let c = AutoTone.estimate(again, e)
        #expect(a == b && a == c)
        // the photo's current tone sliders don't change the answer
        e.light.exposure = 2; e.light.contrast = 50; e.light.highlights = -80; e.light.shadows = 60
        e.light.whites = 30; e.light.blacks = -40
        let d = AutoTone.estimate(src, e)
        #expect(d.exposure == a.exposure && d.contrast == a.contrast && d.highlights == a.highlights
                && d.shadows == a.shadows && d.whites == a.whites && d.blacks == a.blacks)
    }

    @Test func keepsEverythingButTheToneSliders() throws {
        let src = try Self.photo("keep.png") { t, _, _ in 8 + 90 * t }
        var e = EditSettings()
        e.light.temperature = 12; e.light.tint = -5; e.light.vibrance = 20; e.light.saturation = -10
        e.light.texture = 15; e.light.clarity = 25; e.light.dehaze = 5
        let l = AutoTone.estimate(src, e)
        #expect(l.temperature == 12 && l.tint == -5 && l.vibrance == 20 && l.saturation == -10)
        #expect(l.texture == 15 && l.clarity == 25 && l.dehaze == 5)
        #expect(l.exposure >= -4 && l.exposure <= 4)
        for v in [l.contrast, l.highlights, l.shadows, l.whites, l.blacks] { #expect(v >= -100 && v <= 100 && v == v.rounded()) }
    }

    @Test func curveMatchesKernel() throws {
        // the CPU copy of the tone kernel's luminance curve must match the kernel itself
        let cg = TestImages.cgImage(256, 1) { x, _ in (UInt8(x), UInt8(x), UInt8(x)) }
        let img = CIImage(cgImage: cg)
        var l = LightParams()
        l.contrast = 15; l.highlights = -40; l.shadows = 35; l.whites = 20; l.blacks = -25
        let out = TestImages.pixels(Pipeline.tone(img, l, exposureInKernel: true)).p
        let inp = TestImages.pixels(img).p
        let t = AutoTone.Tone(contrast: 15, highlights: -40, shadows: 35, whites: 20, blacks: -25)
        for x in stride(from: 8, to: 256, by: 16) {
            let L0 = pow(Double(inp[x * 4]), 1 / 2.2)
            let want = AutoTone.curve(L0, t)
            let got = pow(Double(out[x * 4]), 1 / 2.2)
            #expect(abs(got - want) < 0.01, "x \(x): kernel \(got) curve \(want)")
        }
    }
}
