import CoreImage
import Foundation

/// Lightroom's Auto (tone): picks Exposure, Contrast, Highlights, Shadows, Whites and Blacks
/// for this photo.
///
/// The photo is rendered small through the Develop pipeline with its current settings but the six
/// tone sliders at zero, and its luminance measured the way the tone kernel sees it (gamma 2.2).
/// The kernel's luminance curve depends only on a pixel's own luminance and is monotonic for the
/// ranges searched here, so a percentile of the result is the curve applied to that percentile of
/// the measurement: the sliders are found by bisection on the CPU, with no further rendering.
/// Exposure on a raster photo scales that luminance exactly; a RAW applies exposure in its decoder
/// (before the camera curve), so a RAW is rendered again at the chosen exposure and refined.
public enum AutoTone {
    static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                                             .cacheIntermediates: false])
    /// Long edge of the measured render.
    static let measureEdge: CGFloat = 512

    /// The photo's Light with the tone sliders set automatically; white balance, presence and
    /// colour sliders are kept as they are.
    public static func estimate(_ src: SourceImage, _ e: EditSettings) -> LightParams {
        var base = e
        base.light.exposure = 0
        base.light.contrast = 0; base.light.highlights = 0; base.light.shadows = 0
        base.light.whites = 0; base.light.blacks = 0

        guard var stats = measure(src, base) else { return e.light }
        // How far small bright areas (lamps, specular) may be pushed, judged on the photo as shot:
        // a RAW's decoder clips what a later render pushes past white, so later renders can't tell.
        let softCap = softExposureCap(stats)
        var renderedEV = 0.0
        var solution = solve(stats, evRange: -4...4, softCap: softCap, video: src.isVideo)
        if src.isRAW {
            // exposure lives in the decoder: render again at the estimate until it settles
            for _ in 0..<2 where abs(solution.ev) > 0.1 {
                let next = min(max(renderedEV + solution.ev, -4), 4)
                base.light.exposure = next
                guard let s = measure(src, base) else { break }
                renderedEV = next; stats = s
                solution = solve(stats, evRange: (-4 - renderedEV)...(4 - renderedEV), softCap: softCap - renderedEV)
            }
        }

        var l = e.light
        // `+ 0` turns −0 into 0, so the panel never shows "-0"
        l.exposure = (min(max(renderedEV + solution.ev, -4), 4) * 100).rounded() / 100 + 0
        l.contrast = solution.tone.contrast.rounded() + 0
        l.highlights = solution.tone.highlights.rounded() + 0
        l.shadows = solution.tone.shadows.rounded() + 0
        l.whites = solution.tone.whites.rounded() + 0
        l.blacks = solution.tone.blacks.rounded() + 0
        return l
    }

    // MARK: Tone curve (mirrors the basicTone kernel's luminance path)

    struct Tone: Equatable {
        var contrast = 0.0, highlights = 0.0, shadows = 0.0, whites = 0.0, blacks = 0.0
    }

    @inline(__always) static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// The kernel's output luminance for input luminance `L0` (gamma 2.2, after exposure).
    static func curve(_ L0: Double, _ t: Tone) -> Double {
        var L = L0
        let k = t.contrast / 100
        if k != 0 {
            let c = min(max(L, 0), 1)
            let shaped = k > 0 ? c * c * (3 - 2 * c) : 0.5 - sin(asin(min(max(1 - 2 * c, -1), 1)) / 3)
            L += (shaped - c) * abs(k) * 0.8
        }
        if t.highlights != 0 { L += t.highlights / 100 * 0.25 * smoothstep(0.45, 1, L) }
        if t.shadows != 0 { L += t.shadows / 100 * 0.25 * smoothstep(0, 0.15, L) * (1 - smoothstep(0.2, 0.6, L)) }
        if t.whites != 0 { L += t.whites / 100 * 0.15 * smoothstep(0.6, 1, L) }
        if t.blacks != 0 { L += t.blacks / 100 * 0.15 * (1 - smoothstep(0, 0.35, L)) }
        return max(L, 0)
    }

    // MARK: Measurement

    /// Luminance of the rendered photo as the tone kernel computes it (gamma 2.2), before the
    /// tone sliders.
    struct Stats {
        static let bins = 8192
        static let top = 2.0
        /// Cumulative histogram: cum[i] = pixels in bins below i.
        var cum: [Int] = []
        var count = 0
        /// Pixels not already at white that could reach it: luminance, brightest channel ÷ luminance.
        /// Each stands for `hotWeight` pixels (a strided sample, to keep the search quick).
        var hotLum: [Double] = [], hotPeak: [Double] = []
        var hotWeight = 1.0
        /// Pixels that could reach black: luminance, each standing for `coldWeight` pixels.
        var coldLum: [Double] = []
        var coldWeight = 1.0

        /// The luminance below which a share `q` of the pixels lie (interpolated within a bin).
        func quantile(_ q: Double) -> Double {
            guard count > 0 else { return 0 }
            let want = q * Double(count)
            var lo = 0, hi = Stats.bins          // first bin whose cumulative top reaches `want`
            while lo < hi {
                let mid = (lo + hi) / 2
                if Double(cum[mid + 1]) >= want { hi = mid } else { lo = mid + 1 }
            }
            let i = min(lo, Stats.bins - 1)
            let n = Double(cum[i + 1] - cum[i])
            let f = n > 0 ? min(max((want - Double(cum[i])) / n, 0), 1) : 0
            return (Double(i) + f) / Double(Stats.bins) * Stats.top
        }

        /// Bright candidates after exposure scale `s`: (luminance, peak ratio).
        func hot(_ s: Double) -> [(Double, Double)] {
            var out: [(Double, Double)] = []
            for i in hotLum.indices where hotLum[i] * s * hotPeak[i] > 0.75 { out.append((hotLum[i] * s, hotPeak[i])) }
            return out
        }

        /// Dark candidates after exposure scale `s`.
        func cold(_ s: Double) -> [Double] {
            var out: [Double] = []
            for L in coldLum where L * s < 0.2 { out.append(L * s) }
            return out
        }

        /// Share of all pixels newly pushed to white (any channel) by `t`.
        func clipped(_ hot: [(Double, Double)], _ t: Tone) -> Double {
            var n = 0
            for (L, peak) in hot where curve(L, t) * peak >= 0.995 { n += 1 }
            return Double(n) * hotWeight / Double(max(count, 1))
        }

        /// Share of all pixels at (near) black after `t`.
        func crushed(_ cold: [Double], _ t: Tone) -> Double {
            var n = 0
            for L in cold where curve(L, t) <= 0.03 { n += 1 }
            return Double(n) * coldWeight / Double(max(count, 1))
        }
    }

    /// Renders the photo small (Develop stage and crop; no layers, sharpening or effects) and
    /// measures it.
    static func measure(_ src: SourceImage, _ e: EditSettings) -> Stats? {
        var img = Pipeline.develop(src, e, maxDimension: measureEdge)
        if !e.crop.isFull { img = Pipeline.applyCrop(img, e.crop) }
        // a panorama's empty edges don't count
        if let m = Pipeline.coverage(src, e, maxDimension: measureEdge, crop: true, matching: img) {
            img = img.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: m])
                .cropped(to: img.extent)
        }
        let ext = img.extent.integral
        let w = Int(ext.width), h = Int(ext.height)
        guard w > 0, h > 0, w * h < 4_000_000 else { return nil }
        var buf = [Float](repeating: 0, count: w * h * 4)
        context.render(img, toBitmap: &buf, rowBytes: w * 16, bounds: ext, format: .RGBAf,
                       colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)

        var hist = [Int](repeating: 0, count: Stats.bins)
        var lum = [Double](repeating: -1, count: w * h)       // -1 = not part of the photo
        var peak = [Double](repeating: 0, count: w * h)
        var count = 0, hotN = 0, coldN = 0
        buf.withUnsafeBufferPointer { p in
            hist.withUnsafeMutableBufferPointer { hb in
                lum.withUnsafeMutableBufferPointer { lb in
                    peak.withUnsafeMutableBufferPointer { pb in
                        for i in 0..<(w * h) {
                            let o = i * 4
                            guard p[o + 3] > 0.5 else { continue }          // outside a Transform warp
                            let r = Double(powf(max(p[o], 0), 1 / 2.2))
                            let g = Double(powf(max(p[o + 1], 0), 1 / 2.2))
                            let b = Double(powf(max(p[o + 2], 0), 1 / 2.2))
                            let L = 0.2126 * r + 0.7152 * g + 0.0722 * b
                            hb[min(Int(L / Stats.top * Double(Stats.bins)), Stats.bins - 1)] += 1
                            count += 1
                            let m = max(r, g, b)
                            lb[i] = L; pb[i] = m
                            if L > 0.01 && m < 0.995 { hotN += 1 }
                            if L < 0.3 { coldN += 1 }
                        }
                    }
                }
            }
        }
        guard count > 0 else { return nil }
        var st = Stats()
        st.count = count
        st.cum = [Int](repeating: 0, count: Stats.bins + 1)
        for i in 0..<Stats.bins { st.cum[i + 1] = st.cum[i] + hist[i] }
        // strided samples, at most ~5000 each
        let limit = 5000
        let hotStride = max(1, (hotN + limit - 1) / limit), coldStride = max(1, (coldN + limit - 1) / limit)
        st.hotWeight = Double(hotStride); st.coldWeight = Double(coldStride)
        var hi = 0, ci = 0
        for i in 0..<(w * h) where lum[i] >= 0 {
            let L = lum[i]
            if L > 0.01 && peak[i] < 0.995 {
                if hi % hotStride == 0 { st.hotLum.append(L); st.hotPeak.append(peak[i] / L) }
                hi += 1
            }
            if L < 0.3 {
                if ci % coldStride == 0 { st.coldLum.append(L) }
                ci += 1
            }
        }
        return st
    }

    // MARK: Solving

    struct Solution { var ev: Double; var tone: Tone }

    /// Exposure brightens a photo whose key tone is below `darkKey` up to it, and darkens one above
    /// `brightKey` down to it (gamma 2.2; 18% grey is 0.46). Between them it's left alone: bright
    /// and dark scenes are often meant to look that way.
    static let darkKey = 0.44, brightKey = 0.6

    /// The most exposure (relative to the render) that keeps the brightest 1.5% under white; a
    /// dark photo may go a little past it (Highlights brings small bright areas back).
    static func softExposureCap(_ st: Stats) -> Double {
        2.2 * log2(1.0 / max(st.quantile(0.985), 0.01))
    }

    /// Exposure change (relative to the measured render) and slider values.
    /// `video`: without Highlights and Shadows, which video doesn't have.
    static func solve(_ st: Stats, evRange: ClosedRange<Double>, softCap: Double, video: Bool = false) -> Solution {
        // key tone: between the median and the geometric mean of the middle 90%, so neither a big
        // sky nor a big shadow decides it alone
        var logSum = 0.0, n = 0.0
        for q in stride(from: 0.05, through: 0.951, by: 0.05) { logSum += log(max(st.quantile(q), 0.01)); n += 1 }
        let key = max(sqrt(st.quantile(0.5) * exp(logSum / n)), 0.005)
        // large bright areas (the brightest 10%) stay under 0.95, where Highlights can still shape
        // them: this render shows them as they are
        let hardCap = 2.2 * log2(0.95 / max(st.quantile(0.90), 0.01))

        var t = Tone()
        var ev = 0.0
        for _ in 0..<3 {
            ev = exposure(key: key, tone: t, hardCap: hardCap, softCap: softCap, range: evRange)
            t = sliders(st, scale: pow(2, ev / 2.2), start: t, video: video)
        }
        return Solution(ev: ev, tone: t)
    }

    /// Exposure that brings the key tone into the well-exposed band, within the highlight caps.
    static func exposure(key: Double, tone t: Tone, hardCap: Double, softCap: Double, range: ClosedRange<Double>) -> Double {
        let toneAt = { (ev: Double) in curve(key * pow(2, ev / 2.2), t) }
        var ev = 0.0
        if toneAt(0) < darkKey {
            ev = bisect(range, increasing: true, darkKey, steps: 30, toneAt)
            // past the soft cap, go only a little further
            if ev > softCap { ev = max(softCap + min(0.25 * (ev - softCap), 0.5), min(softCap, 0)) }
            ev = min(ev, max(hardCap, 0))
        } else if toneAt(0) > brightKey {
            ev = 0.6 * bisect(range, increasing: true, brightKey, steps: 30, toneAt)
        }
        return min(max(ev, range.lowerBound), range.upperBound)
    }

    /// Bisection for a value in `range` where `f` (monotonic) meets `target`.
    static func bisect(_ range: ClosedRange<Double>, increasing: Bool, _ target: Double, steps: Int = 16,
                       _ f: (Double) -> Double) -> Double {
        var lo = range.lowerBound, hi = range.upperBound
        for _ in 0..<steps {
            let mid = (lo + hi) / 2
            if (f(mid) < target) == increasing { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    static func sliders(_ st: Stats, scale s: Double, start: Tone, video: Bool = false) -> Tone {
        var t = start
        let q = { (p: Double) in st.quantile(p) * s }
        let q002 = q(0.002), q10 = q(0.10), q25 = q(0.25), q75 = q(0.75), q95 = q(0.95), q98 = q(0.98), q997 = q(0.997)
        func with(_ apply: (inout Tone) -> Void) -> Tone { var x = t; apply(&x); return x }

        // Highlights: bring bright areas (top 5%) under 0.9 and the top 2% under 0.94
        t.highlights = 0
        let h1 = curve(q95, t) > 0.9 ? bisect(-100...0, increasing: true, 0.9) { v in curve(q95, with { $0.highlights = v }) } : 0
        let h2 = curve(q98, t) > 0.94 ? bisect(-100...0, increasing: true, 0.94) { v in curve(q98, with { $0.highlights = v }) } : 0
        t.highlights = video ? 0 : min(h1, h2)
        // Shadows: open the darker part (10th percentile) up to 0.13
        t.shadows = 0
        if !video, curve(q10, t) < 0.13 {
            t.shadows = bisect(0...50, increasing: true, 0.13) { v in curve(q10, with { $0.shadows = v }) }
        }
        // Contrast: conservative, 40% of the way to a mid spread of 0.3; lowering it barely (a
        // contrasty photo usually means it)
        let c = bisect(-40...40, increasing: true, 0.3) { v in let x = with { $0.contrast = v }; return curve(q75, x) - curve(q25, x) }
        t.contrast = min(max(c * 0.4, -5), 15)

        // Whites: the brightest 0.3% near white, clipping few pixels the other sliders didn't
        let white = bisect(-25...40, increasing: true, 0.96) { v in curve(q997, with { $0.whites = v }) }
        let hot = st.hot(s)
        let floor = min(white, 0)
        let clipLimit = max(0.003, st.clipped(hot, with { $0.whites = floor }))
        t.whites = white
        if white > floor, st.clipped(hot, t) > clipLimit {
            t.whites = bisect(floor...white, increasing: true, clipLimit) { v in st.clipped(hot, with { $0.whites = v }) }
        }
        // Blacks: the darkest 0.2% down near black, crushing few more pixels than are already;
        // lifted only when a lot of the photo sits at black (deep shadows are usually meant to be)
        let cold = st.cold(s)
        let crushedNow = st.crushed(cold, with { $0.blacks = 0 })
        t.blacks = 0
        if curve(q002, t) > 0.04 {
            t.blacks = bisect(-60...0, increasing: true, 0.04) { v in curve(q002, with { $0.blacks = v }) }
            let limit = crushedNow + 0.003
            if st.crushed(cold, t) > limit {
                t.blacks = bisect(t.blacks...0, increasing: false, limit) { v in st.crushed(cold, with { $0.blacks = v }) }
            }
        } else if crushedNow > 0.02 {
            t.blacks = bisect(0...15, increasing: false, 0.02) { v in st.crushed(cold, with { $0.blacks = v }) }
        }
        return t
    }
}
