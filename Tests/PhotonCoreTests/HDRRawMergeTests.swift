import CoreImage
import Foundation
import simd
import Testing
@testable import PhotonCore

/// HDR merges of RAW brackets whose frames behave like a real decoder's near white and black (found
/// on real Sony brackets, 2026-12-21): the channels burn out at different levels, with a shoulder,
/// or are folded to about white with a few rebuilt pixels above it; and the decoder takes a fixed
/// black offset off every frame, whatever its exposure.
@Suite(.serialized) struct HDRRawMergeTests {
    enum White: CaseIterable {
        /// Clips at 1, nothing else.
        case plain
        /// Each channel has its own limit, reached through a shoulder.
        case channels
        /// Burnt out sky reads a flat 0.91, its green falling as the light grows; one pixel in a hundred is rebuilt above that.
        case folded
    }
    static let w = 720, h = 480
    static let evs = [-2.0, 0, 2]

    /// Linear light at the middle exposure: a smooth cool sky that crosses the brightest frame's white,
    /// over a dark, detailed ground (`sky` 0: all ground).
    static func scene(_ x: Int, _ y: Int, sky: Double = 1) -> SIMD3<Float> {
        let u = Double(x) / Double(w), v = Double(y) / Double(h)
        if v < 0.5, sky > 0 {
            let l = Float((0.12 + 0.5 * u + 0.06 * sin(v * 9)) * sky)
            return SIMD3(0.97, 1, 1.03) * l
        }
        let k = (x / 24 + 31 * (y / 24)) % 17, l = Float(0.004 * exp2(Double(k) * 0.3))
        return SIMD3(1.1, 1, 0.85) * l
    }

    static func decoded(_ s: SIMD3<Float>, _ white: White, _ x: Int, _ y: Int) -> SIMD3<Float> {
        switch white {
        case .plain: return simd_min(s, SIMD3(repeating: 1))
        case .channels:
            let limit = SIMD3<Float>(1, 0.74, 0.9)
            var o = s
            for c in 0..<3 where s[c] > 0.8 * limit[c] { let r = 0.2 * limit[c]; o[c] = limit[c] - r * exp(-(s[c] - 0.8 * limit[c]) / r) }
            return o
        case .folded:
            // (the Sony's: red 1.012 and green 0.93 where burnt out, 1.11 where rebuilt; here as shares of that)
            let p = s.max()
            guard p > 0.86 else { return s }
            if (x * 7919 + y * 104729) % 100 == 0 { return SIMD3(1, 0.96, 0.98) }
            return SIMD3(0.91, max(0.835, 0.89 - 0.03 * (p - 0.86)), max(0.84, 0.9 - 0.03 * (p - 0.86)))
        }
    }

    /// Writes the bracket as RAWs. `said`: the exposures the EXIF gives when they aren't the real ones.
    static func shoot(_ dir: URL, _ white: White, evs: [Double] = evs, said: [Double]? = nil, times: [Double]? = nil, black: Float = 0, sky: Double = 1, from second: Int = 0, thing: [Int]? = nil, name: String = "raw") throws -> [URL] {
        try evs.enumerated().map { k, ev in
            var img = PlanarImage(width: w, height: h)
            let n = w * h, g = Float(exp2(ev))
            for y in 0..<h { for x in 0..<w {
                var light = scene(x, y, sky: sky)
                if let t = thing?[k], thingAt(t, x, y) { light = thingLight }
                let v = decoded(light * g, white, x, y) - black
                for c in 0..<3 { img.data[c * n + y * w + x] = max(0, v[c]) }
            } }
            let e = EnhanceDNGWriter.EXIF(dateTimeOriginal: String(format: "2026:12:21 10:00:%02d", second + k), iso: 100,
                                          exposureTime: times?[k] ?? 1.0 / 32 * exp2((said ?? evs)[k]), fNumber: 8, focalLength: 24)
            let url = dir.appendingPathComponent("\(name)-\(second + k).dng")
            try EnhanceDNGWriter.write(img, metadata: .init(make: "Synth", model: "RAW", exif: e), to: url)
            return url
        }
    }

    /// Something that moves: a square half against the sky, half against the ground.
    static let thingLight = SIMD3<Float>(0.05, 0.03, 0.02)
    static func thingAt(_ left: Int, _ x: Int, _ y: Int) -> Bool { x >= left && x < left + 60 && y >= h / 2 - 40 && y < h / 2 + 40 }

    static func merge(_ urls: [URL], _ amount: HDRMergeOptions.Deghost = .none) throws -> HDRMerge.Result {
        var o = HDRMergeOptions(); o.deghost = amount; o.autoAlign = false
        return try HDRMerge.merge(try urls.map { try MergeSource(url: $0) }, options: o, maxDimension: nil)
    }

    /// The largest error in the sky (EV, any channel), away from its edges.
    static func skyError(_ p: MergePixels, sky: Double = 1) -> Double {
        var worst = 0.0
        for y in 6..<(p.h / 2 - 8) { for x in 6..<(p.w - 6) {
            let t = scene(x, y, sky: sky)
            for c in 0..<3 { worst = max(worst, Double(abs(log2(max(p.px[(y * p.w + x) * 4 + c], 1e-6) / t[c])))) }
        } }
        return worst
    }

    @Test(arguments: White.allCases, [HDRMergeOptions.Deghost.none, .low, .medium])
    func aBurntOutSkyComesFromTheDarkerFrames(_ white: White, _ amount: HDRMergeOptions.Deghost) throws {
        let dir = TestImages.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = try Self.merge(try Self.shoot(dir, white), amount)
        let e = Self.skyError(MergePixels(r.image))
        #expect(e < 0.06, "\(white), deghost \(amount): the sky is up to \(e) EV off")
    }

    /// Against a sky that's burnt out in the brightest frame too, only the reference's moment is left.
    @Test(arguments: White.allCases, [HDRMergeOptions.Deghost.low, .medium])
    func somethingThatMovesIsFoundInRAWs(_ white: White, _ amount: HDRMergeOptions.Deghost) throws {
        let dir = TestImages.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        let urls = try Self.shoot(dir, white, thing: [360, 460, 560])
        let ref = MergePixels(try MergeSource(url: urls[1]).linear(maxDimension: nil))
        /// Mean difference from the reference photo (EV, green) over a thing's place, away from its edges.
        func off(_ p: MergePixels, _ left: Int) -> Double {
            var sum = 0.0, n = 0.0
            for y in (Self.h / 2 - 34)..<(Self.h / 2 - 6) { for x in (left + 6)..<(left + 54) {
                let i = (y * p.w + x) * 4 + 1
                sum += Double(abs(log2(max(p.px[i], 1e-6) / ref.px[i]))); n += 1
            } }
            return sum / n
        }
        let still = MergePixels(try Self.merge(urls).image), r = try Self.merge(urls, amount), p = MergePixels(r.image)
        #expect(r.ghostMask != nil)
        #expect(off(still, 560) > 1 && off(still, 460) > 1, "nothing to remove")
        for left in [360, 460, 560] { #expect(off(p, left) < 0.02, "\(white), \(amount), at \(left): \(off(p, left)) EV off") }
    }

    @Test func theDecodersBlackOffsetIsNotAnExposureStep() throws {
        let dir = TestImages.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = try Self.merge(try Self.shoot(dir, .folded, sky: 0))
        for (f, ev) in zip(r.frames, Self.evs) { #expect(abs(log2(f.gain) + ev) < 0.01, "\(ev): \(log2(f.gain))") }
        // and the merge's shadows are the scene's, not the scene less an offset
        let p = MergePixels(r.image)
        var off = 0.0, n = 0.0
        for y in stride(from: Self.h / 2 + 12, to: Self.h, by: 24) { for x in stride(from: 12, to: Self.w, by: 24) {
            off += Double(abs(log2(max(p.px[(y * p.w + x) * 4 + 1], 1e-6) / Self.scene(x, y, sky: 0).y))); n += 1
        } }
        #expect(off / n < 0.03, "shadows are \(off / n) EV off")
    }

    @Test func exifStandsUnlessThePixelsAgreeAmongThemselves() throws {
        let dir = TestImages.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        // an offset that's in the pixels themselves: the shadows say +2.6, the mid-tones +2.1
        let offset = try Self.merge(try Self.shoot(dir, .plain, black: 0.004, sky: 0, name: "offset"))
        #expect(abs(log2(offset.frames[0].gain) - 2) < 0.01, "\(log2(offset.frames[0].gain))")
        // the light itself changed by a stop between the shots: every brightness says so, and it counts
        let changed = try Self.merge(try Self.shoot(dir, .plain, evs: [-3, 0, 2], said: [-2, 0, 2], sky: 0, name: "changed"))
        #expect(abs(log2(changed.frames[0].gain) - 3) < 0.05, "\(log2(changed.frames[0].gain))")
        #expect(abs(log2(changed.frames[2].gain) + 2) < 0.01)
    }

    /// Cameras write a shutter's name: 1/15 is 1/16 s, 1/6 is 1/6.35 s. Two real stops read 1.91 and 2.06.
    @Test(arguments: ["60 15 4", "100 25 6"])
    func roundedShutterNamesAreReadAsTheTimesTheyStandFor(_ names: String) throws {
        let times: [Double] = names.split(separator: " ").map { 1 / Double($0)! }
        let dir = TestImages.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = try Self.merge(try Self.shoot(dir, .plain, times: times, sky: 0))
        for (f, ev) in zip(r.frames, Self.evs) { #expect(abs(log2(f.gain) + ev) < 0.01, "\(ev): \(log2(f.gain))") }
        // a step the names can't explain stays the EXIF's, small as it is
        let odd = try Self.merge(try Self.shoot(dir, .plain, evs: [-2.25, 0, 2], said: [-2, 0, 2], sky: 0, name: "odd"))
        #expect(abs(log2(odd.frames[0].gain) - 2) < 0.01, "\(log2(odd.frames[0].gain))")
    }

    /// The merged file developed as shot has the reference photo's blacks and mid-tones.
    @Test func theMergeLooksLikeItsReference() throws {
        let dir = TestImages.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        let urls = try Self.shoot(dir, .folded)
        var o = HDRMergeOptions(); o.deghost = .none; o.autoAlign = false; o.autoSettings = false
        let out = try PhotoMerge.mergeHDR(urls, options: o, output: dir.appendingPathComponent("m.dng"))
        func shown(_ u: URL, _ ev: Double) throws -> MergePixels {
            var s = EditSettings(); s.light.exposure = ev
            return MergePixels(Pipeline.render(try SourceImage(url: u, isRAW: true), s, maxDimension: nil))
        }
        for ev in [0.0, 1.5] {
            let a = try shown(out.url, ev), b = try shown(urls[1], ev)
            // under the decoder's black offset it shows a little tinted noise where the merge is black
            let offset = Float(try MergeSource(url: urls[1]).blackOffset)
            #expect(offset > 0.001)
            var worst: Float = 0, black: Float = 0
            func srgb(_ v: Float) -> Float { let c = min(max(v, 0), 1); return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
            for y in stride(from: Self.h / 2 + 12, to: Self.h, by: 24) { for x in stride(from: 12, to: Self.w, by: 24) {
                for c in 0..<3 { let i = (y * a.w + x) * 4 + c; let d = abs(srgb(a.px[i]) - srgb(b.px[i])); if Self.scene(x, y).min() > offset { worst = max(worst, d) } else { black = max(black, srgb(a.px[i])) } }
            } }
            #expect(worst < 1.5 / 255, "at \(ev) EV: \(worst * 255) levels off")
            #expect(black < 20.0 / 255, "at \(ev) EV: the blacks are at \(black * 255)")
        }
    }

    @Test func hdrPanoramaMergesItsBracketsTheSameWay() throws {
        let dir = TestImages.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        let urls = try Self.shoot(dir, .folded, name: "a") + Self.shoot(dir, .folded, sky: 0.9, from: 20, name: "b")
        var o = HDRMergeOptions(); o.deghost = .none
        let (frames, _) = try PhotoMerge.panoFrames(urls, hdr: true, hdrOptions: o, maxDimension: nil)
        #expect(frames.count == 2)
        for (f, sky) in zip(frames, [1.0, 0.9]) {
            let e = Self.skyError(MergePixels(f.image), sky: sky)
            #expect(e < 0.06, "the sky is up to \(e) EV off")
        }
    }
}
