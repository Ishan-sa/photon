import CoreImage
import Foundation

/// Auto white balance: finds temperature/tint so the probably-neutral parts of the photo (or, failing
/// that, the whole photo) average to grey.
/// `auto` and `neutral(at:)` give a RAW absolute Kelvin and tint (Lightroom's sliders) and a
/// JPEG relative ones; the older `estimate` functions return relative values for either.
public enum AutoWhiteBalance {
    static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])

    static func meanRGB(_ img: CIImage) -> (Double, Double, Double) {
        let f = CIFilter(name: "CIAreaAverage")!
        f.setValue(img, forKey: kCIInputImageKey)
        f.setValue(CIVector(cgRect: img.extent), forKey: kCIInputExtentKey)
        var px = [Float](repeating: 0, count: 4)
        context.render(f.outputImage!, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)
        return (Double(max(px[0], 1e-6)), Double(max(px[1], 1e-6)), Double(max(px[2], 1e-6)))
    }

    public static func estimate(_ src: SourceImage, light: LightParams) -> (temperature: Double, tint: Double) {
        var l = light
        func blueRed(_ t: Double) -> Double {
            l.temperature = t
            let m = meanRGB(src.image(light: l, maxDimension: 256))
            return log(m.2 / m.0)
        }
        func greenMag(_ t: Double) -> Double {
            l.tint = t
            let m = meanRGB(src.image(light: l, maxDimension: 256))
            return log(m.1 / ((m.0 + m.2) / 2))
        }
        // log(B/R) falls as temperature rises; log(G/avg(R,B)) falls as tint rises.
        for _ in 0..<2 {
            l.temperature = secant(blueRed, start: l.temperature, range: -100...100)
            l.tint = secant(greenMag, start: l.tint, range: -100...100)
        }
        return ((l.temperature * 10).rounded() / 10, (l.tint * 10).rounded() / 10)
    }

    /// Auto white balance (the menu's Auto): `light` with its white balance replaced so the photo
    /// averages to neutral grey. RAW: absolute Kelvin and tint; others: relative sliders.
    public static func auto(_ src: SourceImage, light: LightParams) -> LightParams {
        // Gray-world alone fails when one colour fills the frame (a green screen, foliage, a
        // coloured wall): it "neutralises" that colour and casts everything else. So, like
        // Lightroom, judge from the pixels that are probably neutral: low saturation, neither
        // near-black nor blown, picked once on the as-shot render. With too few of them, fall
        // back to the whole frame, and keep Auto within a believable distance of as-shot.
        let start = light
        let probe = src.image(light: start, maxDimension: 256)
        let neutral = neutralCandidates(probe)
        let mean: (LightParams) -> (Double, Double, Double) = { l in
            let img = src.image(light: l, maxDimension: 256)
            if let n = neutral, let m = maskedMean(img, n) { return m }
            return meanRGB(img)
        }
        var l = solve(src, start, mean: mean)
        if let shot = src.whiteBalance(start), let k = l.whiteBalance.kelvin, let t = l.whiteBalance.tint {
            // a camera's as-shot guess is rarely off by more than this; beyond it the estimate is the scene's colour
            l.whiteBalance.kelvin = (min(max(k, shot.kelvin / 1.6), shot.kelvin * 1.6) / 10).rounded() * 10
            l.whiteBalance.tint = min(max(t, shot.tint - 40), shot.tint + 40).rounded()
        } else {
            l.temperature = min(max(l.temperature, start.temperature - 60), start.temperature + 60)
            l.tint = min(max(l.tint, start.tint - 40), start.tint + 40)
        }
        l.whiteBalance.mode = .auto
        return l
    }

    /// Indices of probably-neutral pixels in a small render, or nil when there are too few (< 3%).
    static func neutralCandidates(_ img: CIImage) -> [Int]? {
        guard let px = bitmap(img) else { return nil }
        var idx: [Int] = []
        let n = px.count / 4
        for i in 0..<n {
            let r = Double(px[i * 4]), g = Double(px[i * 4 + 1]), b = Double(px[i * 4 + 2])
            let mx = max(r, g, b), mn = min(r, g, b)
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            // linear light: skip near-black (noise) and near-clipped (no colour information)
            guard lum > 0.01, mx < 0.92, mx > 0 else { continue }
            if (mx - mn) / mx < 0.35 { idx.append(i) }
        }
        return Double(idx.count) >= Double(n) * 0.03 ? idx : nil
    }

    static func maskedMean(_ img: CIImage, _ idx: [Int]) -> (Double, Double, Double)? {
        guard let px = bitmap(img), !idx.isEmpty else { return nil }
        var r = 0.0, g = 0.0, b = 0.0
        for i in idx where i * 4 + 2 < px.count {
            r += Double(px[i * 4]); g += Double(px[i * 4 + 1]); b += Double(px[i * 4 + 2])
        }
        let n = Double(idx.count)
        return (max(r / n, 1e-6), max(g / n, 1e-6), max(b / n, 1e-6))
    }

    /// Linear RGBA floats of a (small) image, row-major.
    static func bitmap(_ img: CIImage) -> [Float]? {
        let w = Int(img.extent.width), h = Int(img.extent.height)
        guard w > 0, h > 0, w * h <= 1_000_000 else { return nil }
        var px = [Float](repeating: 0, count: w * h * 4)
        context.render(img, toBitmap: &px, rowBytes: w * 16, bounds: img.extent, format: .RGBAf,
                       colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)
        return px
    }

    /// The white balance eyedropper: `e.light` with its white balance replaced so the area around
    /// `p` (normalised, the warped photo before crop, top-left origin) becomes neutral grey.
    public static func neutral(_ src: SourceImage, _ e: EditSettings, at p: CGPoint) -> LightParams {
        solve(src, e.light) { l in
            let img = region(src, e, light: l, at: p, toned: false)
            return img.extent.isEmpty ? (1, 1, 1) : meanRGB(img)
        }
    }

    /// Finds the white balance that makes `mean` neutral. A RAW is searched in absolute Kelvin
    /// (log scale, the whole 2,000–50,000 K range) and tint −150…150.
    static func solve(_ src: SourceImage, _ light: LightParams, mean: (LightParams) -> (Double, Double, Double)) -> LightParams {
        var l = light
        l.whiteBalance.mode = nil
        if let wb = src.whiteBalance(light) {
            l.setRAWWhiteBalance(kelvin: wb.kelvin, tint: wb.tint)
            let kr = WhiteBalance.kelvinRange
            func blueRed(_ x: Double) -> Double { l.whiteBalance.kelvin = exp2(x); let m = mean(l); return log(m.2 / m.0) }
            func greenMag(_ t: Double) -> Double { l.whiteBalance.tint = t; let m = mean(l); return log(m.1 / ((m.0 + m.2) / 2)) }
            for _ in 0..<2 {
                let x = secant(blueRed, start: log2(l.whiteBalance.kelvin ?? wb.kelvin), range: log2(kr.lowerBound)...log2(kr.upperBound), step: 0.25)
                l.whiteBalance.kelvin = exp2(x)
                l.whiteBalance.tint = secant(greenMag, start: l.whiteBalance.tint ?? wb.tint, range: WhiteBalance.tintRange, step: 20)
            }
            l.whiteBalance.kelvin = l.whiteBalance.kelvin.map { ($0 / 10).rounded() * 10 }
            l.whiteBalance.tint = l.whiteBalance.tint.map { $0.rounded() }
            return l
        }
        l.whiteBalance = WhiteBalance()
        func blueRed(_ t: Double) -> Double { l.temperature = t; let m = mean(l); return log(m.2 / m.0) }
        func greenMag(_ t: Double) -> Double { l.tint = t; let m = mean(l); return log(m.1 / ((m.0 + m.2) / 2)) }
        for _ in 0..<2 {
            l.temperature = secant(blueRed, start: l.temperature, range: -100...100)
            l.tint = secant(greenMag, start: l.tint, range: -100...100)
        }
        l.temperature = (l.temperature * 10).rounded() / 10
        l.tint = (l.tint * 10).rounded() / 10
        return l
    }

    /// The developed photo (no layers, no crop) around a normalised point `p` (top-left origin).
    static func region(_ src: SourceImage, _ e: EditSettings, light: LightParams, at p: CGPoint, toned: Bool) -> CIImage {
        var img = Pipeline.turn(src.image(light: light, maxDimension: 768), e.quarterTurns)
        if toned { img = Pipeline.tone(img, light, exposureInKernel: !src.isRAW) }
        img = Pipeline.warp(img, e.transform)
        let w = img.extent.width, h = img.extent.height
        let r = max(2, min(w, h) * 0.012)
        let c = CGPoint(x: p.x * w, y: (1 - p.y) * h)
        return img.cropped(to: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r).intersection(img.extent))
    }

    /// White balance that makes the area around `p` neutral grey (the eyedropper).
    public static func estimate(_ src: SourceImage, _ e: EditSettings, at p: CGPoint) -> (temperature: Double, tint: Double) {
        var l = e.light
        func mean() -> (Double, Double, Double) {
            let img = region(src, e, light: l, at: p, toned: false)
            return img.extent.isEmpty ? (1, 1, 1) : meanRGB(img)
        }
        func blueRed(_ t: Double) -> Double { l.temperature = t; let m = mean(); return log(m.2 / m.0) }
        func greenMag(_ t: Double) -> Double { l.tint = t; let m = mean(); return log(m.1 / ((m.0 + m.2) / 2)) }
        for _ in 0..<2 {
            l.temperature = secant(blueRed, start: l.temperature, range: -100...100)
            l.tint = secant(greenMag, start: l.tint, range: -100...100)
        }
        return ((l.temperature * 10).rounded() / 10, (l.tint * 10).rounded() / 10)
    }

    /// The developed colour (sRGB-ish, gamma 2.2) around `p`, as masks see it.
    public static func sampleColor(_ src: SourceImage, _ e: EditSettings, at p: CGPoint) -> RGB {
        let img = region(src, e, light: e.light, at: p, toned: true)
        guard !img.extent.isEmpty else { return .white }
        let m = meanRGB(img)
        func enc(_ v: Double) -> Double { pow(min(max(v, 0), 1), 1 / 2.2) }
        return RGB(enc(m.0), enc(m.1), enc(m.2))
    }

    static func secant(_ f: (Double) -> Double, start: Double, range: ClosedRange<Double>, step: Double = 15) -> Double {
        var x0 = start, x1 = min(range.upperBound, start + step)
        if x1 == x0 { x1 = start - step }
        var f0 = f(x0), f1 = f(x1)
        for _ in 0..<10 {
            if abs(f1) < 0.002 || f1 == f0 { break }
            let x2 = min(max(x1 - f1 * (x1 - x0) / (f1 - f0), range.lowerBound), range.upperBound)
            x0 = x1; f0 = f1; x1 = x2; f1 = f(x1)
        }
        return x1
    }
}
