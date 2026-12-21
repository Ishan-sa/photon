import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// The Mixer Brush's paint model (reservoir + pickup, Wet / Load / Mix / Flow, Photoshop's presets
/// and the load / clean toggles), and Blur / Sharpen / Smudge Strength, at 8 and 16 bits.
struct MixerBrushModelTests {
    typealias M = PixelBrush.Mixer

    /// A `w`×20 strip: black up to `split`, white after.
    static func strip(_ w: Int = 200, split: Int = 0) -> PixelPatch {
        var p = PixelPatch(width: w, height: 20, color: RGB(1, 1, 1))
        for y in 0..<20 { for x in 0..<split { let i = (y * w + x) * 4; p.px[i] = 0; p.px[i + 1] = 0; p.px[i + 2] = 0 } }
        return p
    }

    func at(_ p: PixelPatch, _ x: Int, _ y: Int = 10) -> SIMD4<Float> {
        let i = (y * p.width + x) * 4
        return SIMD4(p.px[i], p.px[i + 1], p.px[i + 2], p.px[i + 3])
    }

    /// A stroke along the strip's middle from x0 to x1 (radius 3, hard, 1 px spacing).
    func paint(_ p: inout PixelPatch, _ m: M, brush: inout PixelBrush.MixerBrushLoad, from x0: CGFloat = 5, to x1: CGFloat = 195) {
        let dabs = PixelBrush.dabs([CGPoint(x: x0, y: 10), CGPoint(x: x1, y: 10)], spacing: 1)
        PixelBrush.mix(&p, dabs: dabs, radius: 3, hardness: 100, settings: m, brush: &brush, spacing: 1)
    }

    /// Where along the stroke a red load stops showing (green back above 0.5 on white), or nil.
    func runsOut(_ m: M) -> Int? {
        var p = Self.strip()
        var b = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
        paint(&p, m, brush: &b)
        return (8..<190).first { at(p, $0).y > 0.5 }
    }

    // MARK: Presets

    @Test func presetsAreTheUsefulCombinationsMenu() {
        #expect(PixelBrush.MixerPreset.allCases.map(\.label) == [
            "Dry", "Dry, Light Load", "Dry, Heavy Load", "Moist", "Moist, Light Mix", "Moist, Heavy Mix",
            "Wet", "Wet, Light Mix", "Wet, Heavy Mix", "Very Wet", "Very Wet, Light Mix", "Very Wet, Heavy Mix",
        ])
        #expect(PixelBrush.MixerPreset.groups.flatMap { $0 } == PixelBrush.MixerPreset.allCases)
        #expect(PixelBrush.MixerPreset.dry.percents == (0, 50, 0))
        #expect(PixelBrush.MixerPreset.moist.percents == (10, 5, 50))
        #expect(PixelBrush.MixerPreset.wetHeavyMix.percents == (50, 50, 100))
        #expect(PixelBrush.MixerPreset.veryWetLightMix.percents == (100, 50, 0))
        // choosing one keeps Flow; a brush matching none is Custom (nil)
        let m = PixelBrush.MixerPreset.veryWet.applied(to: M(wet: 0.2, load: 0.2, mix: 0.2, flow: 0.4))
        #expect(m == M(wet: 1, load: 0.5, mix: 0.5, flow: 0.4))
        #expect(PixelBrush.MixerPreset.matching(m) == .veryWet)
        #expect(PixelBrush.MixerPreset.matching(M(wet: 0.33, load: 0.5, mix: 0.5)) == nil)
        // a dry brush ignores Mix, so any Mix still reads as Dry
        #expect(PixelBrush.MixerPreset.matching(M(wet: 0, load: 0.5, mix: 0.8)) == .dry)
        #expect(PixelBrush.MixerPreset.parse("very-wet, heavy mix") == .veryWetHeavyMix)
        #expect(PixelBrush.MixerPreset.parse("DryLightLoad") == .dryLightLoad)
        #expect(PixelBrush.MixerPreset.parse("Soggy") == nil)
    }

    // MARK: Load, Flow

    @Test func lowerLoadsDryOutSoonerAndFullLoadNever() throws {
        let light = try #require(runsOut(M(wet: 0, load: 0.05, mix: 0, flow: 1)))
        let medium = try #require(runsOut(M(wet: 0, load: 0.2, mix: 0, flow: 1)))
        #expect(light < medium, "\(light) \(medium)")
        #expect(runsOut(M(wet: 0, load: 1, mix: 0, flow: 1)) == nil)
        // Dry, Light Load: gone within a few brush widths
        #expect(light < 40)
    }

    @Test func flowIsTheDepositRateAndDrainsWithIt() throws {
        var p = Self.strip(), b = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
        paint(&p, M(wet: 0, load: 1, mix: 0, flow: 0.1), brush: &b, from: 50, to: 50)
        let one = at(p, 50)
        #expect(abs(one.y - 0.9) < 0.01, "\(one)")                // one dab at 10%: a tenth of the way to red
        // lower Flow drains the reservoir more slowly
        let fast = try #require(runsOut(M(wet: 0, load: 0.1, mix: 0, flow: 1)))
        var q = Self.strip(), c = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
        paint(&q, M(wet: 0, load: 0.1, mix: 0, flow: 0.5), brush: &c)
        #expect(c.amount > 0 || (8..<200).first { at(q, $0).y > 0.75 } ?? 0 > fast)
    }

    // MARK: Wet, Mix

    @Test func aDryBrushIgnoresMixAndPicksNothingUp() {
        var a = Self.strip(split: 100), b = Self.strip(split: 100)
        var la = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0)), lb = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
        paint(&a, M(wet: 0, load: 1, mix: 0, flow: 1), brush: &la)
        paint(&b, M(wet: 0, load: 1, mix: 1, flow: 1), brush: &lb)
        #expect(a == b)
        #expect(at(a, 150) == SIMD4(1, 0, 0, 1))                   // pure reservoir red, even after the black
    }

    @Test func mixIsCanvasPaintToReservoirPaint() {
        // a wet red brush over black: Mix 0 lays the red, Mix 100 only the canvas's black
        func over(_ mix: Double) -> SIMD4<Float> {
            var p = Self.strip(split: 200), b = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
            paint(&p, M(wet: 1, load: 1, mix: mix, flow: 1), brush: &b, from: 20, to: 120)
            return at(p, 110)
        }
        let none = over(0), half = over(0.5), all = over(1)
        #expect(none.x > half.x && half.x > all.x, "\(none) \(half) \(all)")
        #expect(all.x < 0.02)
        #expect(none.x > 0.45)
    }

    @Test func wetterBrushesStreakTheCanvasFurther() {
        // a red brush from black into white: the wetter it is, the more black it drags into the white
        func dragged(_ wet: Double) -> Float {
            var p = Self.strip(split: 60), b = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
            paint(&p, M(wet: wet, load: 1, mix: 0.5, flow: 1), brush: &b, from: 20, to: 120)
            return (61..<124).reduce(0) { $0 + (1 - at(p, $1).x) }      // red lost to the black
        }
        let moist = dragged(0.1), wet = dragged(0.5), veryWet = dragged(1)
        #expect(moist < wet && wet < veryWet, "\(moist) \(wet) \(veryWet)")
    }

    @Test func aLightlyWetBrushLaysMostlyItsOwnPaint() {
        // Moist, Heavy Mix still starts out as the reservoir's colour: the bristles hold it until they pick up the canvas
        var p = Self.strip(split: 200), b = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
        paint(&p, PixelBrush.MixerPreset.moistHeavyMix.applied(to: M()), brush: &b, from: 20, to: 22)
        #expect(at(p, 21).x > 0.4, "\(at(p, 21))")
    }

    // MARK: Load / clean after each stroke

    @Test func loadAndCleanAfterEachStroke() {
        let red = PixelPatch(width: 1, height: 1, color: RGB(1, 0, 0))
        var used = PixelBrush.MixerBrushLoad(reservoir: red, amount: 0.2, pickup: PixelPatch(width: 1, height: 1, color: RGB(0, 0, 0)))
        var b = used
        b.afterStroke(load: true, clean: true, source: red)            // both on: clean and refilled
        #expect(b == PixelBrush.MixerBrushLoad(reservoir: red, amount: 1, pickup: nil))
        b = used
        b.afterStroke(load: false, clean: true, source: red)           // clean only: empty
        #expect(b.isClean)
        b = used
        b.afterStroke(load: true, clean: false, source: red)           // load only: refilled, still dirty
        #expect(b.amount == 1 && b.pickup != nil)
        b = used
        b.afterStroke(load: false, clean: false, source: red)          // neither: as it was
        #expect(b == used)
        used.afterStroke(load: true, clean: true, source: nil)         // nothing to load from: clean
        #expect(used.isClean)
    }

    @Test func aDirtyBrushCarriesTheLastStrokesPaint() {
        // a wet, empty brush drags black; not cleaned, it smears grey onto clean white next stroke
        var p = Self.strip(split: 100), b = PixelBrush.MixerBrushLoad()
        let m = M(wet: 1, load: 1, mix: 1, flow: 1)
        paint(&p, m, brush: &b, from: 60, to: 90)
        var white = Self.strip()
        var dirty = b
        paint(&white, m, brush: &dirty, from: 50, to: 60)
        #expect(at(white, 52).x < 0.8, "\(at(white, 52))")
        var cleaned = b
        cleaned.afterStroke(load: false, clean: true, source: nil)
        var white2 = Self.strip()
        paint(&white2, m, brush: &cleaned, from: 50, to: 60)
        #expect(at(white2, 52).x > 0.99)
    }

    // MARK: 16 bits

    /// A wide (half-float) image of a `w`×20 patch.
    func wideImage(_ p: PixelPatch) throws -> CGImage {
        let ctx = try #require(DocumentPixels.workingContext(p.width, p.height, wide: true))
        DocumentPixels.store(p.px, into: ctx)
        return try #require(ctx.makeImage())
    }

    func patch(_ img: CGImage) throws -> PixelPatch { try #require(PixelPatch(cgImage: img)) }

    @Test func mixerAndSmudgeKeepSixteenBitPrecisionAndWideColours() throws {
        // a colour between two 8-bit steps, and one outside sRGB (extended numbers)
        let fine = RGB(0.3012, 0.6007, 0.1003), outside = RGB(1.18, 0.02, -0.05)
        var src = PixelPatch(width: 120, height: 20, color: RGB(0.9, 0.9, 0.9))
        for y in 0..<20 { for x in 0..<40 {
            let i = (y * 120 + x) * 4, c = x < 20 ? fine : outside
            src.px[i] = Float(c.r); src.px[i + 1] = Float(c.g); src.px[i + 2] = Float(c.b)
        } }
        let wide = try wideImage(src)
        #expect(PixelBrush.isWide(wide))
        // Smudge 100% from the fine colour carries it exactly
        var job = PixelBrush.Job(kind: .smudge, points: [CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 10)], radius: 4)
        job.hardness = 100; job.strength = 100
        var none = PixelBrush.MixerBrushLoad()
        let (s, rect) = try #require(PixelBrush.work(job, source: wide, brush: &none))
        #expect(PixelBrush.isWide(s))
        let sp = try patch(s)
        let e = at(sp, 95 - Int(rect.minX), 10 - Int(rect.minY))
        #expect(abs(e.x - 0.3012) < 0.0005 && abs(e.y - 0.6007) < 0.0005 && abs(e.z - 0.1003) < 0.0005, "\(e)")
        // the same at 8 bits lands on an 8-bit step
        let narrow = try #require(src.cgImage())
        #expect(!PixelBrush.isWide(narrow))
        let (s8, _) = try #require(PixelBrush.work(job, source: narrow, brush: &none))
        let e8 = at(try patch(s8), 95 - Int(rect.minX), 10 - Int(rect.minY))
        #expect(abs(e8.x * 255 - (e8.x * 255).rounded()) < 1e-3 && abs(e8.x - 0.3012) < 0.003)
        // a dry Mixer Brush loaded with the wide colour lays it down unclipped
        var mj = PixelBrush.Job(kind: .mixer, points: [CGPoint(x: 60, y: 10), CGPoint(x: 100, y: 10)], radius: 4)
        mj.hardness = 100; mj.mixer = M(wet: 0, load: 1, mix: 0, flow: 1)
        var load = PixelBrush.MixerBrushLoad.color(outside)
        let (mi, mr) = try #require(PixelBrush.work(mj, source: wide, brush: &load))
        let me = at(try patch(mi), 80 - Int(mr.minX), 10 - Int(mr.minY))
        #expect(abs(me.x - 1.18) < 0.002 && me.z < -0.04, "\(me)")
        // and a wet one mixing wide paint stays wide
        mj.mixer = PixelBrush.MixerPreset.veryWet.applied(to: M())
        mj.points = [CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 10)]
        var clean = PixelBrush.MixerBrushLoad()
        let (wi, wr) = try #require(PixelBrush.work(mj, source: wide, brush: &clean))
        let we = at(try patch(wi), 45 - Int(wr.minX), 10 - Int(wr.minY))
        #expect(we.x > 0.9 && PixelBrush.isWide(wi), "\(we)")    // the outside-sRGB red smeared over the grey
    }

    @Test func eightBitResultsMatchSixteenBitToAStep() throws {
        // the model is the same arithmetic at both depths: they differ only by 8-bit rounding
        var src = Self.strip(160, split: 60)
        for y in 0..<20 { for x in 60..<160 { src.px[(y * 160 + x) * 4 + 1] = 0.5 } }   // white → magenta-ish right side
        var job = PixelBrush.Job(kind: .mixer, points: [CGPoint(x: 30, y: 10), CGPoint(x: 140, y: 10)], radius: 5)
        job.hardness = 80; job.mixer = PixelBrush.MixerPreset.wet.applied(to: M())
        var a = PixelBrush.MixerBrushLoad.color(RGB(0.2, 0.4, 0.9)), b = a
        let narrow = try #require(src.cgImage()), wide = try wideImage(src)
        let (i8, r8) = try #require(PixelBrush.work(job, source: narrow, brush: &a))
        let (i16, r16) = try #require(PixelBrush.work(job, source: wide, brush: &b))
        #expect(r8 == r16)
        let p8 = try patch(i8), p16 = try patch(i16)
        let worst = zip(p8.px, p16.px).map { abs($0 - $1) }.max() ?? 1
        #expect(worst < 2.5 / 255, "\(worst)")
        #expect(abs(a.amount - b.amount) < 1e-9)
    }

    // MARK: Blur / Sharpen / Smudge Strength

    @Test func smudgeStrengthAt25_50_100() {
        // from black into white: how far the black is carried
        func carried(_ s: Double) -> Int {
            var p = Self.strip(split: 40)
            PixelBrush.smudge(&p, dabs: PixelBrush.dabs([CGPoint(x: 30, y: 10), CGPoint(x: 190, y: 10)], spacing: 1), radius: 4,
                              hardness: 100, strength: s, finger: nil)
            return (40..<186).first { at(p, $0).x > 0.5 } ?? 186
        }
        let q = carried(0.25), h = carried(0.5), f = carried(1)
        #expect(q < h && h < f, "\(q) \(h) \(f)")
        #expect(q < 50)                                            // 25%: a short smear
        #expect(f == 186)                                          // 100%: the start colour the whole stroke
        // Finger Painting starts with the foreground colour, even on white
        var p = Self.strip()
        PixelBrush.smudge(&p, dabs: PixelBrush.dabs([CGPoint(x: 100, y: 10), CGPoint(x: 160, y: 10)], spacing: 1), radius: 4,
                          hardness: 100, strength: 0.5, finger: RGB(0, 0, 1))
        #expect(at(p, 102).x < 0.5 && at(p, 102).z > 0.99, "\(at(p, 102))")
        #expect(at(p, 158).x > at(p, 102).x)                       // fading towards the white it picks up
    }

    @Test func blurAndSharpenStrengthAt25_50_100() throws {
        let img = try #require(PixelBrushTests.halves().cgImage())
        func edge(_ k: PixelBrush.Focus, _ s: Double, protect: Bool = true, from base: CGImage) throws -> Float {
            let img = try #require(PixelBrush.focus(base, k, strength: s, protectDetail: protect))
            let out = try patch(img)
            return out.px[(20 * 60 + 29) * 4]                      // just on the black side of the edge
        }
        let b25 = try edge(.blur, 25, from: img), b50 = try edge(.blur, 50, from: img), b100 = try edge(.blur, 100, from: img)
        #expect(b25 < b50 && b50 < b100, "\(b25) \(b50) \(b100)")
        #expect(b25 > 0.01)
        // Sharpen: stronger is steeper; without Protect Detail it's harsher than with it
        let soft = try #require(PixelBrush.focus(img, .blur, strength: 100, protectDetail: true))
        func contrast(_ i: CGImage) throws -> Float { let p = try patch(i); return p.px[(20 * 60 + 33) * 4] - p.px[(20 * 60 + 26) * 4] }
        func sharpened(_ s: Double, protect: Bool = true) throws -> Float {
            try contrast(try #require(PixelBrush.focus(soft, .sharpen, strength: s, protectDetail: protect)))
        }
        let base = try contrast(soft), s25 = try sharpened(25), s50 = try sharpened(50), s100 = try sharpened(100)
        #expect(base < s25 && s25 < s50 && s50 < s100, "\(base) \(s25) \(s50) \(s100)")
        let harsh = try sharpened(100, protect: false)
        #expect(harsh > s100, "\(harsh) \(s100)")
    }
}
