import CoreGraphics
import CoreImage
import Foundation

/// The Info panel's numbers: the composite's colour under a point (RGB, HSB, Lab), and lengths in
/// the ruler units.
public enum DocInfo {
    /// A colour read from the composite: gamma-encoded 0…1 in the document's colour space, and its
    /// opacity (0 where the canvas is transparent).
    public struct Sample: Equatable, Sendable {
        public var r, g, b, alpha: Double
        /// A CMYK document's inks there, or a Lab one's numbers (`Ink.lab`).
        public var ink: Ink?
        /// A 32 Bits/Channel document's numbers there: light in its profile's colours, 1 is white and brighter is more.
        public var light: RGB?
        public init(r: Double, g: Double, b: Double, alpha: Double) { self.r = r; self.g = g; self.b = b; self.alpha = alpha }
        public var rgb: RGB { RGB(r, g, b) }
        /// 0–255, as the Info panel shows 8-bit values.
        public var eightBit: (r: Int, g: Int, b: Int) { (DocInfo.eightBit(r), DocInfo.eightBit(g), DocInfo.eightBit(b)) }
    }

    /// The composite at canvas pixel `p` (top-left origin), averaged over `size`×`size` pixels
    /// (Photoshop's Sample Size: 1 = point sample, 3, 5…). nil outside the canvas.
    public static func sample(_ doc: PhotonDocument, renderer: DocumentRenderer, at p: CGPoint, size: Int = 1, layers: Set<UUID>? = nil) -> Sample? {
        let W = doc.canvas.width, H = doc.canvas.height
        let x = Int(floor(p.x)), y = Int(floor(p.y))
        guard x >= 0, y >= 0, x < W, y < H else { return nil }
        let n = max(1, size), half = n / 2
        let x0 = max(0, x - half), y0 = max(0, y - half), x1 = min(W, x - half + n), y1 = min(H, y - half + n)
        let w = x1 - x0, h = y1 - y0
        // CI's y is up
        let r = CGRect(x: x0, y: H - y1, width: w, height: h)
        let whole = layers.map { renderer.render(doc, layers: $0, scale: 1) } ?? renderer.render(doc, scale: 1)
        let k = Double(w * h)
        /// The pixels of `img` there, added up.
        func sum(_ img: CIImage, _ space: CGColorSpace?) -> [Double] {
            var px = [Float](repeating: 0, count: w * h * 4)
            px.withUnsafeMutableBytes { buf in
                DocumentRenderer.context.render(img.cropped(to: r), toBitmap: buf.baseAddress!, rowBytes: w * 16, bounds: r, format: .RGBAf, colorSpace: space)
            }
            var s = [0.0, 0.0, 0.0, 0.0]
            for i in 0..<(w * h) { for c in 0..<4 { s[c] += Double(px[i * 4 + c]) } }
            return s
        }
        if let inks = whole.carriedInk {
            let a = sum(inks.cmy, nil), b = sum(inks.k, nil), t = a[3] / k
            guard t > 1e-6 else { return Sample(r: 0, g: 0, b: 0, alpha: 0) }
            func ink(_ v: Double) -> Double { min(max(1 - v / a[3], 0), 1) }
            let i = Ink(ink(a[0]), ink(a[1]), ink(a[2]), inks.profile.isLab ? -1 : ink(b[0])), look = inks.profile.color(i)
            var o = Sample(r: min(max(look.r, 0), 1), g: min(max(look.g, 0), 1), b: min(max(look.b, 0), 1), alpha: min(max(t, 0), 1))
            o.ink = i
            return o
        }
        if doc.canvas.isFloat {
            let space = doc.canvas.colorSpace, s = sum(whole, space.lightSpace), a = s[3] / k
            guard a > 1e-6 else { return Sample(r: 0, g: 0, b: 0, alpha: 0) }
            let l = RGB(s[0] / k / a, s[1] / k / a, s[2] / k / a), n = DocumentPixels.documentNumbers(DocumentPixels.compositorColor(light: l, from: space), in: space)
            var o = Sample(r: min(max(n.r, 0), 1), g: min(max(n.g, 0), 1), b: min(max(n.b, 0), 1), alpha: min(max(a, 0), 1))
            o.light = l
            return o
        }
        let s = sum(whole, doc.canvas.colorSpace.cgSpace)
        let a = s[3] / k
        guard a > 1e-6 else { return Sample(r: 0, g: 0, b: 0, alpha: 0) }
        func c(_ v: Double) -> Double { min(max(v / k / a, 0), 1) }
        return Sample(r: c(s[0]), g: c(s[1]), b: c(s[2]), alpha: min(max(a, 0), 1))
    }

    public static func eightBit(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }

    /// Hue (degrees), saturation and brightness (%), as Photoshop's HSB readout.
    public static func hsb(_ c: RGB) -> (h: Int, s: Int, b: Int) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
        var h = 0.0
        if d > 1e-9 {
            if mx == c.r { h = (c.g - c.b) / d } else if mx == c.g { h = 2 + (c.b - c.r) / d } else { h = 4 + (c.r - c.g) / d }
            h *= 60
            if h < 0 { h += 360 }
        }
        let s = mx > 0 ? d / mx : 0
        return (Int(h.rounded()) % 360, Int((s * 100).rounded()), Int((mx * 100).rounded()))
    }

    /// CIE L*a*b* (D50, as Photoshop reports it) of an sRGB colour.
    public static func lab(_ c: RGB) -> (l: Int, a: Int, b: Int) {
        let x = LabColor(c)
        return (Int(x.l.rounded()), Int(x.a.rounded()), Int(x.b.rounded()))
    }

    /// A length in the ruler units (`perPixel` units per canvas pixel), with Photoshop's precision:
    /// whole pixels/percent, two decimals for inches/cm/points, one for mm.
    public static func format(_ px: Double, perPixel: Double, unit: String) -> String {
        let v = px * perPixel
        switch unit {
        case "px", "%": return String(Int(v.rounded()))
        case "mm": return String(format: "%.1f", v)
        default: return String(format: "%.2f", v)
        }
    }
}
