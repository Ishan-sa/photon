import CoreImage
import Foundation

/// Gray-world auto white balance: finds temperature/tint so the photo averages to neutral.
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

    static func secant(_ f: (Double) -> Double, start: Double, range: ClosedRange<Double>) -> Double {
        var x0 = start, x1 = min(range.upperBound, start + 15)
        if x1 == x0 { x1 = start - 15 }
        var f0 = f(x0), f1 = f(x1)
        for _ in 0..<10 {
            if abs(f1) < 0.002 || f1 == f0 { break }
            let x2 = min(max(x1 - f1 * (x1 - x0) / (f1 - f0), range.lowerBound), range.upperBound)
            x0 = x1; f0 = f1; x1 = x2; f1 = f(x1)
        }
        return x1
    }
}
