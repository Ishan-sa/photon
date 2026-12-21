import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Content-Aware Fill, Patch, Content-Aware Move, Red Eye and Content-Aware Scale.
struct ContentAwareTests {
    /// Stripes with grain: a texture with structure (the stripes) and noise.
    static func texture(_ w: Int, _ h: Int, seed: UInt64 = 7) -> CAImage {
        var img = CAImage(width: w, height: h)
        var rng = SplitMix(seed: seed)
        for y in 0..<h { for x in 0..<w {
            let n = Float(rng.int(1000)) / 1000 - 0.5
            let s = 0.5 + 0.25 * sin(Float(x) * 0.7) + 0.08 * n
            let i = y * w + x
            img.rgb[i * 3] = s; img.rgb[i * 3 + 1] = s * 0.8 + 0.1; img.rgb[i * 3 + 2] = 0.3 + 0.1 * n
        } }
        return img
    }

    static func stats(_ img: CAImage, _ where_: (Int) -> Bool, channel c: Int = 0) -> (mean: Float, sd: Float) {
        var s: Float = 0, s2: Float = 0, n: Float = 0
        for i in 0..<img.count where where_(i) { let v = img.rgb[i * 3 + c]; s += v; s2 += v * v; n += 1 }
        let m = s / max(n, 1)
        return (m, (max(0, s2 / max(n, 1) - m * m)).squareRoot())
    }

    @Test func fillCoversTheHoleAndMatchesTheSurroundings() {
        let w = 80, h = 64
        var img = Self.texture(w, h)
        let hole = (0..<(w * h)).map { i -> Bool in let x = i % w, y = i / w; return x >= 30 && x < 50 && y >= 22 && y < 42 }
        // what's in the hole now: magenta, which must not survive
        for i in 0..<(w * h) where hole[i] { img.rgb[i * 3] = 1; img.rgb[i * 3 + 1] = 0; img.rgb[i * 3 + 2] = 1 }
        let sample = ContentAwareSynth.autoSample(hole: hole, width: w, height: h)
        let out = ContentAwareSynth.fill(img, hole: hole, sample: sample)
        for i in 0..<(w * h) {
            if hole[i] {
                #expect(!(out.rgb[i * 3] > 0.9 && out.rgb[i * 3 + 1] < 0.1), "magenta left at \(i % w),\(i / w)")
            } else {
                #expect(out.rgb[i * 3] == img.rgb[i * 3] && out.rgb[i * 3 + 2] == img.rgb[i * 3 + 2])
            }
        }
        let ring = (0..<(w * h)).map { sample[$0] }
        for c in 0..<3 {
            let a = Self.stats(out, { hole[$0] }, channel: c), b = Self.stats(out, { ring[$0] }, channel: c)
            #expect(abs(a.mean - b.mean) < 0.05, "channel \(c) mean \(a.mean) vs \(b.mean)")
            // texture kept: not a smooth smear
            if c == 0 { #expect(a.sd > b.sd * 0.6 && a.sd < b.sd * 1.4, "sd \(a.sd) vs \(b.sd)") }
        }
        // the stripes continue: each filled column has about the same red as that column outside
        var err: Float = 0, n: Float = 0
        for x in 30..<50 {
            let inside = Self.stats(out, { hole[$0] && $0 % w == x }).mean
            let outside = Self.stats(out, { !hole[$0] && $0 % w == x && ring[$0] }).mean
            err += abs(inside - outside); n += 1
        }
        #expect(err / n < 0.08, "column error \(err / n)")
    }

    @Test func whatWasInTheHoleLeavesNoGhost() {
        // a bright arrow-like blob on dark grainy tarmac: the fill must not keep a trace of it
        let w = 90, h = 70
        var img = Self.texture(w, h, seed: 21)
        for i in 0..<(w * h) { for c in 0..<3 { img.rgb[i * 3 + c] = 0.15 + (img.rgb[i * 3 + c] - 0.5) * 0.1 } }
        let blob = (0..<(w * h)).map { i -> Bool in let x = i % w, y = i / w; return abs(x - 45) + abs(y - 35) < 14 }
        for i in 0..<(w * h) where blob[i] { img.rgb[i * 3] = 0.9; img.rgb[i * 3 + 1] = 0.9; img.rgb[i * 3 + 2] = 0.9 }
        let hole = CAMask.dilate(blob, width: w, height: h, radius: 3)
        for ca in ContentAwareFillSettings.ColorAdaptation.allCases {
            var o = ContentAwareSynth.Options()
            o.colorAdaptation = ca.strength
            let out = ContentAwareSynth.fill(img, hole: hole, sample: ContentAwareSynth.autoSample(hole: hole, width: w, height: h), options: o)
            let inside = Self.stats(out, { blob[$0] }).mean, around = Self.stats(out, { !hole[$0] }).mean
            #expect(abs(inside - around) < 0.04, "\(ca): blob area \(inside) vs \(around)")
        }
    }

    @Test func fillOnlyCopiesFromTheSamplingArea() {
        // left half red, right half green; the hole is in the green half but only red may be sampled
        let w = 64, h = 40
        var img = CAImage(width: w, height: h)
        for i in 0..<(w * h) {
            let red = i % w < 32
            img.rgb[i * 3] = red ? 0.9 : 0.1; img.rgb[i * 3 + 1] = red ? 0.1 : 0.8; img.rgb[i * 3 + 2] = 0.1
        }
        let hole = (0..<(w * h)).map { i -> Bool in let x = i % w, y = i / w; return x >= 40 && x < 52 && y >= 14 && y < 26 }
        let sample = (0..<(w * h)).map { $0 % w < 30 }
        var o = ContentAwareSynth.Options()
        o.colorAdaptation = 0
        let out = ContentAwareSynth.fill(img, hole: hole, sample: sample, options: o)
        let m = Self.stats(out, { hole[$0] }, channel: 0).mean
        #expect(m > 0.7, "fill should come from the red sampling area, red mean \(m)")
    }

    @Test func rotationScaleAndMirrorStillFill() {
        let w = 56, h = 48
        var img = Self.texture(w, h, seed: 3)
        let hole = (0..<(w * h)).map { i -> Bool in let x = i % w, y = i / w; return (x - 28) * (x - 28) + (y - 24) * (y - 24) < 64 }
        for i in 0..<(w * h) where hole[i] { img.rgb[i * 3] = 1; img.rgb[i * 3 + 1] = 0; img.rgb[i * 3 + 2] = 1 }
        var s = ContentAwareFillSettings()
        s.rotation = .medium; s.scale = true; s.mirror = true; s.colorAdaptation = .high
        let out = ContentAwareSynth.fill(img, hole: hole, sample: ContentAwareSynth.autoSample(hole: hole, width: w, height: h), options: s.synthOptions)
        let mag = (0..<(w * h)).filter { hole[$0] && out.rgb[$0 * 3] > 0.9 && out.rgb[$0 * 3 + 1] < 0.1 }.count
        #expect(mag == 0)
        #expect(abs(Self.stats(out, { hole[$0] }).mean - Self.stats(img, { !hole[$0] }).mean) < 0.08)
    }

    @Test func harmonicFieldIsSmooth() {
        // a ramp on the border: the inside must solve to the same ramp
        let w = 40, h = 30
        var v = [Float](repeating: 0, count: w * h * 3)
        let unknown = (0..<(w * h)).map { i in let x = i % w, y = i / w; return x > 0 && y > 0 && x < w - 1 && y < h - 1 }
        for i in 0..<(w * h) where !unknown[i] { for c in 0..<3 { v[i * 3 + c] = Float(i % w) / Float(w - 1) } }
        let out = CABlend.harmonic(v, unknown: unknown, width: w, height: h)
        var worst: Float = 0
        for i in 0..<(w * h) where unknown[i] { worst = max(worst, abs(out[i * 3] - Float(i % w) / Float(w - 1))) }
        #expect(worst < 0.02, "ramp error \(worst)")
    }

    /// A smooth gradient, a dark blemish, and clean texture elsewhere.
    static func blemished(_ w: Int, _ h: Int) -> CAImage {
        var img = CAImage(width: w, height: h)
        var rng = SplitMix(seed: 11)
        for y in 0..<h { for x in 0..<w {
            let base = 0.3 + 0.4 * Float(x) / Float(w)              // brighter to the right
            let n = (Float(rng.int(1000)) / 1000 - 0.5) * 0.06
            let i = y * w + x
            let spot = (x - 20) * (x - 20) + (y - 20) * (y - 20) < 36
            let v = spot ? 0.05 : base + n
            img.rgb[i * 3] = v; img.rgb[i * 3 + 1] = v; img.rgb[i * 3 + 2] = v
        } }
        return img
    }

    static func ciImage(_ img: CAImage) -> CIImage { CIImage(cgImage: img.cgImage()!) }

    @Test func patchBlendsTheSourceTextureIntoTheDestination() throws {
        let w = 96, h = 48
        let img = Self.blemished(w, h)
        let canvas = CGSize(width: w, height: h)
        let sel = DocumentSelection.image(DocumentSelection.ellipse(CGRect(x: 10, y: 10, width: 20, height: 20), canvas: canvas),
                                          width: w, height: h, rasters: nil)
        var o = ContentAwarePatchOp.Options()
        o.mode = .source
        // drag the patch 50 px right, onto clean (and brighter) texture
        let p = try ContentAwarePatchOp.run(composite: Self.ciImage(img), selection: sel, canvas: canvas, offset: CGPoint(x: 50, y: 0), options: o)
        // composite the patch and look at the result
        var out = img
        let patch = CAImage(cgImage: p.image)
        for y in 0..<Int(p.box.height) { for x in 0..<Int(p.box.width) {
            let cx = Int(p.box.minX) + x, cy = Int(p.box.minY) + y
            let a = patch.alpha[y * patch.width + x]
            for c in 0..<3 { out.rgb[(cy * w + cx) * 3 + c] = out.rgb[(cy * w + cx) * 3 + c] * (1 - a) + patch.rgb[(y * patch.width + x) * 3 + c] * a }
        } }
        // the blemish is gone, and the result has the brightness of where it is, not of the source
        let inside = Self.stats(out, { i in let x = i % w, y = i / w; return (x - 20) * (x - 20) + (y - 20) * (y - 20) < 36 })
        let expected: Float = 0.3 + 0.4 * 20 / Float(w)
        #expect(abs(inside.mean - expected) < 0.05, "patched mean \(inside.mean), expected about \(expected)")
        #expect(inside.sd > 0.005, "texture carried over")
        // no seam: just inside vs just outside the patch's edge
        var seam: Float = 0, n: Float = 0
        for y in 12..<28 {
            for x in 8..<32 {
                let d = Float((x - 20) * (x - 20) + (y - 20) * (y - 20)).squareRoot()
                if d > 9, d < 11 { seam += abs(out.rgb[(y * w + x) * 3] - img.rgb[(y * w + x) * 3]); n += 1 }
            }
        }
        #expect(seam / max(n, 1) < 0.05, "edge differs by \(seam / max(n, 1))")
    }

    @Test func seamlessCloningTakesTheDestinationsColour() {
        let w = 40, h = 30
        let base = CAImage(width: w, height: h, color: (0.6, 0.6, 0.6))
        let patch = CAImage(width: w, height: h, color: (0.2, 0.2, 0.2))
        let region = (0..<(w * h)).map { i in let x = i % w, y = i / w; return x > 10 && x < 30 && y > 8 && y < 22 }
        let out = CABlend.seamless(patch: patch, base: base, region: region)
        let m = Self.stats(out, { region[$0] }).mean
        #expect(abs(m - 0.6) < 0.02, "a flat patch takes the base's level, got \(m)")
    }

    @Test func contentAwareMoveFillsTheHoleAndPlacesTheObject() throws {
        let w = 120, h = 60
        var img = Self.texture(w, h, seed: 5)
        // a bright square "object" at 20…36
        for y in 22..<38 { for x in 20..<36 { let i = y * w + x; img.rgb[i * 3] = 1; img.rgb[i * 3 + 1] = 1; img.rgb[i * 3 + 2] = 1 } }
        let canvas = CGSize(width: w, height: h)
        let sel = DocumentSelection.image(DocumentSelection.rect(CGRect(x: 18, y: 20, width: 20, height: 20), canvas: canvas), width: w, height: h, rasters: nil)
        let p = try ContentAwareMoveOp.run(composite: Self.ciImage(img), selection: sel, canvas: canvas, offset: CGPoint(x: 60, y: 0), options: .init())
        var out = img
        let patch = CAImage(cgImage: p.image)
        for y in 0..<patch.height { for x in 0..<patch.width {
            let cx = Int(p.box.minX) + x, cy = Int(p.box.minY) + y
            guard cx < w, cy < h else { continue }
            let a = patch.alpha[y * patch.width + x]
            for c in 0..<3 { out.rgb[(cy * w + cx) * 3 + c] = out.rgb[(cy * w + cx) * 3 + c] * (1 - a) + patch.rgb[(y * patch.width + x) * 3 + c] * a }
        } }
        // old place: no longer white; new place: white
        let old = Self.stats(out, { i in let x = i % w, y = i / w; return x >= 24 && x < 32 && y >= 26 && y < 34 }, channel: 2).mean
        let new = Self.stats(out, { i in let x = i % w, y = i / w; return x >= 84 && x < 92 && y >= 26 && y < 34 }, channel: 2).mean
        #expect(old < 0.6, "the hole is filled from the texture (blue \(old))")
        #expect(new > 0.85, "the object landed (blue \(new))")
    }

    @Test func seamCarvingRemovesLowEnergySeamsFirst() {
        // left half: busy texture; right half: flat
        let w = 40, h = 24
        var rng = SplitMix(seed: 9)
        let luma = (0..<(w * h)).map { i -> Float in i % w < 20 ? Float(rng.int(1000)) / 1000 : 0.5 }
        let narrow = ContentAwareScale.seamMap(luma: luma, width: w, height: h, targetWidth: 30)
        for row in narrow {
            #expect(row.count == 30)
            for x in 0..<19 { #expect(row.contains(x), "busy column \(x) was removed") }
        }
        let wide = ContentAwareScale.seamMap(luma: luma, width: w, height: h, targetWidth: 50)
        for row in wide {
            #expect(row.count == 50)
            var counts = [Int](repeating: 0, count: w)
            for x in row { counts[x] += 1 }
            #expect(counts[0..<19].allSatisfy { $0 == 1 }, "busy columns were duplicated")
        }
    }

    @Test func protectKeepsAreasWhole() {
        let w = 30, h = 10
        let luma = [Float](repeating: 0.5, count: w * h)       // all flat: seams anywhere
        var protect = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) where (i % w) >= 5 && (i % w) < 15 { protect[i] = 1 }
        let m = ContentAwareScale.seamMap(luma: luma, width: w, height: h, targetWidth: 20, protect: protect)
        for row in m { for x in 5..<15 { #expect(row.contains(x)) } }
    }

    @Test func scaleKeepsTheBusyPartAtFullWidth() {
        // left 30 px: stripes; right 30 px: flat; narrowing to 40 keeps the stripes' period
        let w = 60, h = 20
        var img = CAImage(width: w, height: h)
        for i in 0..<(w * h) {
            let x = i % w
            let v: Float = x < 30 ? (x / 3 % 2 == 0 ? 0.9 : 0.1) : 0.5
            img.rgb[i * 3] = v; img.rgb[i * 3 + 1] = v; img.rgb[i * 3 + 2] = v
        }
        let out = ContentAwareScale.scale(img, width: 40, height: 20)
        #expect(out.width == 40 && out.height == 20)
        // count stripe edges in the middle row: 9 transitions in 30 px survive
        var edges = 0
        let y = 10
        for x in 1..<40 where (out.rgb[(y * 40 + x) * 3] > 0.5) != (out.rgb[(y * 40 + x - 1) * 3] > 0.5) { edges += 1 }
        #expect(edges >= 9, "stripes squeezed: \(edges) edges")
    }

    /// Skin, an eye (white with a red pupil) and a red dot elsewhere.
    static func face() -> CAImage {
        let w = 64, h = 64
        var img = CAImage(width: w, height: h, color: (0.85, 0.66, 0.56))
        func disc(_ cx: Int, _ cy: Int, _ r: Int, _ c: (Float, Float, Float)) {
            for y in 0..<h { for x in 0..<w where (x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r {
                let i = y * w + x; img.rgb[i * 3] = c.0; img.rgb[i * 3 + 1] = c.1; img.rgb[i * 3 + 2] = c.2
            } }
        }
        disc(32, 32, 12, (0.95, 0.95, 0.95))
        disc(32, 32, 6, (0.8, 0.12, 0.1))
        disc(6, 6, 3, (0.9, 0.1, 0.1))            // a red thing far away
        return img
    }

    @Test func redEyeDarkensOnlyTheRedBlob() throws {
        let img = Self.face()
        let m = try #require(ContentAwareRedEye.detect(img, at: CGPoint(x: 31, y: 33)))
        #expect(m[32 * 64 + 32] > 0.8)
        #expect(m[6 * 64 + 6] == 0, "the other red thing isn't part of the pupil")
        #expect(m[32 * 64 + 22] < 0.05, "the white of the eye stays")
        #expect(m[50 * 64 + 50] == 0, "skin stays")
        let out = ContentAwareRedEye.correct(img, mask: m, darken: 50)
        let c = out.pixel(32, 32), before = img.pixel(32, 32)
        #expect(c.0 < before.0 * 0.4, "pupil darkened")
        #expect(abs(c.0 - c.1) < 0.1, "and no longer red")
        #expect(out.pixel(6, 6) == img.pixel(6, 6))
        #expect(out.pixel(50, 50) == img.pixel(50, 50))
        #expect(out.pixel(22, 32) == img.pixel(22, 32))
        // nothing red near the click: nothing found
        #expect(ContentAwareRedEye.detect(CAImage(width: 32, height: 32, color: (0.85, 0.66, 0.56)), at: CGPoint(x: 16, y: 16)) == nil)
    }

    @Test func pupilSizeGrowsTheArea() throws {
        let img = Self.face()
        let small = try #require(ContentAwareRedEye.detect(img, at: CGPoint(x: 32, y: 32), pupilSize: 10))
        let big = try #require(ContentAwareRedEye.detect(img, at: CGPoint(x: 32, y: 32), pupilSize: 100))
        #expect(big.filter { $0 > 0.5 }.count > small.filter { $0 > 0.5 }.count)
    }

    // MARK: What the PatchMatch engine has to get right on photos

    @Test func sharpTextureWinsOverANearbyBlurOfTheSameColour() {
        // left: sharp grain around 0.5; right: the same grain blurred to a flat 0.5 (an
        // out-of-focus area). The hole is in the sharp part, the blur well within reach.
        let w = 120, h = 80
        var rng = SplitMix(seed: 31)
        var img = CAImage(width: w, height: h)
        let grain = (0..<(w * h)).map { _ in Float(rng.int(1000)) / 1000 - 0.5 }
        let soft = CAMask.blur(grain, width: w, height: h, radius: 6, passes: 3)
        for i in 0..<(w * h) {
            let v = 0.5 + 0.3 * (i % w < 64 ? grain[i] : soft[i])
            img.rgb[i * 3] = v; img.rgb[i * 3 + 1] = v * 0.9; img.rgb[i * 3 + 2] = v * 0.8
        }
        let hole = (0..<(w * h)).map { i -> Bool in let x = i % w, y = i / w; return x >= 30 && x < 52 && y >= 28 && y < 52 }
        let out = ContentAwareSynth.fill(img, hole: hole, sample: ContentAwareSynth.autoSample(hole: hole, width: w, height: h))
        let sharp = Self.stats(img, { i in i % w < 64 && !hole[i] }), filled = Self.stats(out, { hole[$0] })
        #expect(abs(filled.mean - sharp.mean) < 0.03, "mean \(filled.mean) vs \(sharp.mean)")
        #expect(filled.sd > sharp.sd * 0.7, "the fill is grainy like its surroundings (sd \(filled.sd) vs \(sharp.sd)), not a smooth smear")
        // and grainy at the pixel scale: neighbours differ as much as they do outside
        func roughness(_ im: CAImage, _ inside: (Int) -> Bool) -> Float {
            var s: Float = 0, n: Float = 0
            for i in 0..<(w * h) where i % w < w - 1 && inside(i) && inside(i + 1) { s += abs(im.rgb[i * 3] - im.rgb[(i + 1) * 3]); n += 1 }
            return s / max(n, 1)
        }
        #expect(roughness(out, { hole[$0] }) > roughness(img, { i in i % w < 64 && !hole[i] }) * 0.6)
    }

    @Test func aHorizonRunsThroughTheHole() {
        // sky above row 40, ground below, both grainy; the hole straddles the line
        let w = 120, h = 80
        var rng = SplitMix(seed: 5)
        var img = CAImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let n = (Float(rng.int(1000)) / 1000 - 0.5) * 0.06
            let c: (Float, Float, Float) = y < 40 ? (0.3, 0.5, 0.8) : (0.4, 0.35, 0.2)
            let i = y * w + x
            img.rgb[i * 3] = c.0 + n; img.rgb[i * 3 + 1] = c.1 + n; img.rgb[i * 3 + 2] = c.2 + n
        } }
        let hole = (0..<(w * h)).map { i -> Bool in let x = i % w, y = i / w; return x >= 45 && x < 75 && y >= 24 && y < 56 }
        for i in 0..<(w * h) where hole[i] { img.rgb[i * 3] = 1; img.rgb[i * 3 + 1] = 0; img.rgb[i * 3 + 2] = 0 }
        let out = ContentAwareSynth.fill(img, hole: hole, sample: ContentAwareSynth.autoSample(hole: hole, width: w, height: h))
        var wrong = 0, total = 0
        for y in 24..<56 where abs(y - 40) > 3 { for x in 45..<75 {
            let b = out.rgb[(y * w + x) * 3 + 2]
            total += 1
            if (y < 40) != (b > 0.5) { wrong += 1 }
        } }
        #expect(Float(wrong) / Float(total) < 0.03, "\(wrong) of \(total) pixels on the wrong side of the horizon")
        // the line stays where it was in every column
        for x in 45..<75 {
            let line = (24..<56).first { out.rgb[($0 * w + x) * 3 + 2] < 0.5 } ?? 56
            #expect(abs(line - 40) <= 2, "column \(x): horizon at row \(line)")
        }
    }

    @Test func aPlainGradientBackgroundIsRebuiltWithoutSeams() {
        // a person-shaped blob on a smooth two-way gradient: the fill must be the gradient
        let w = 110, h = 80
        func bg(_ x: Int, _ y: Int) -> (Float, Float, Float) {
            (0.25 + 0.5 * Float(x) / Float(w), 0.35 + 0.4 * Float(y) / Float(h), 0.6 - 0.2 * Float(x + y) / Float(w + h))
        }
        var img = CAImage(width: w, height: h)
        var hole = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            let inBlob = pow(Float(x - 55) / 20, 2) + pow(Float(y - 44) / 22, 2) < 1 || pow(Float(x - 55) / 7, 2) + pow(Float(y - 18) / 9, 2) < 1
            let c = inBlob ? (0.8, 0.2, 0.15) : bg(x, y)
            img.rgb[i * 3] = c.0; img.rgb[i * 3 + 1] = c.1; img.rgb[i * 3 + 2] = c.2
            hole[i] = inBlob
        } }
        hole = CAMask.dilate(hole, width: w, height: h, radius: 2)
        let out = ContentAwareSynth.fill(img, hole: hole, sample: ContentAwareSynth.autoSample(hole: hole, width: w, height: h))
        var worst: Float = 0, sum: Float = 0, n: Float = 0
        for y in 0..<h { for x in 0..<w where hole[y * w + x] {
            let t = bg(x, y), i = (y * w + x) * 3
            let e = max(abs(out.rgb[i] - t.0), abs(out.rgb[i + 1] - t.1), abs(out.rgb[i + 2] - t.2))
            worst = max(worst, e); sum += e; n += 1
        } }
        #expect(sum / n < 0.012, "mean error \(sum / n)")
        #expect(worst < 0.04, "worst error \(worst): a seam or a blotch")
    }

    @Test func fillsAreDeterministic() {
        let w = 56, h = 44
        let img = Self.texture(w, h, seed: 12)
        let hole = (0..<(w * h)).map { i -> Bool in let x = i % w, y = i / w; return x >= 20 && x < 34 && y >= 14 && y < 30 }
        let sample = ContentAwareSynth.autoSample(hole: hole, width: w, height: h)
        var o = ContentAwareSynth.Options()
        o.mirror = true
        let a = ContentAwareSynth.fill(img, hole: hole, sample: sample, options: o)
        let b = ContentAwareSynth.fill(img, hole: hole, sample: sample, options: o)
        #expect(a.rgb == b.rgb, "same input, same seed: the same pixels, whatever the threads did")
    }

    @Test func settingsDecodeLeniently() throws {
        let s = try JSONDecoder().decode(ContentAwareFillSettings.self, from: Data(#"{"sampling":"custom","rotation":"weird"}"#.utf8))
        #expect(s.sampling == .custom && s.rotation == .none && s.output == .newLayer && s.engine == "content-aware")
    }
}
