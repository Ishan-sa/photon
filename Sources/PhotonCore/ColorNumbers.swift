import CoreGraphics
import Foundation

// The numbers of Compose's Color Picker and Color panel: HSB, Lab, hex and web-safe, the panel's
// sliders, and the pictures of its cubes, wheel and ramps.

public enum PSColorMath {
    /// Hue (0…1), saturation and brightness (0…1) → RGB.
    public static func rgb(h: Double, s: Double, b: Double) -> RGB {
        let hh = (h.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let i = Int(hh), f = hh - Double(i)
        let p = b * (1 - s), q = b * (1 - s * f), t = b * (1 - s * (1 - f))
        switch i {
        case 0: return RGB(b, t, p)
        case 1: return RGB(q, b, p)
        case 2: return RGB(p, b, t)
        case 3: return RGB(p, q, b)
        case 4: return RGB(t, p, b)
        default: return RGB(b, p, q)
        }
    }

    /// RGB → (hue, saturation, brightness); `keepHue` is used when the colour has no hue (greys).
    public static func hsb(_ c: RGB, keepHue: Double = 0) -> (h: Double, s: Double, b: Double) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
        let s = mx > 0 ? d / mx : 0
        guard d > 1e-9 else { return (keepHue, s, mx) }
        var h: Double
        if mx == c.r { h = (c.g - c.b) / d } else if mx == c.g { h = 2 + (c.b - c.r) / d } else { h = 4 + (c.r - c.g) / d }
        h /= 6
        if h < 0 { h += 1 }
        return (h, s, mx)
    }

    public static func hex(_ c: RGB) -> String {
        String(format: "%02X%02X%02X", byte(c.r), byte(c.g), byte(c.b))
    }

    public static func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }

    /// "#rrggbb", "rrggbb" or "rgb".
    public static func rgb(hex s: String) -> RGB? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") { t.removeFirst() }
        if t.count == 3 { t = t.map { "\($0)\($0)" }.joined() }
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        return RGB(Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
    }

    /// The nearest of the 216 web colours: every number a multiple of 33 (hex).
    public static func webSafe(_ c: RGB) -> RGB {
        func snap(_ v: Double) -> Double { (min(max(v, 0), 1) * 5).rounded() / 5 }
        return RGB(snap(c.r), snap(c.g), snap(c.b))
    }

    /// Copy Color's Hex Code, and Copy Color as HTML, of a document's numbers.
    public static func hexCode(_ c: RGB) -> String { hex(c).lowercased() }
    public static func html(_ c: RGB) -> String { "color=\"#\(hexCode(c))\"" }
}

extension RGB {
    /// Inside sRGB.
    var clipped: RGB {
        func c(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
        return RGB(c(r), c(g), c(b))
    }
}

/// CIE L*a*b* (D50, as Photoshop shows it) of the compositor's numbers.
public struct LabColor: Equatable, Hashable, Sendable {
    public var l, a, b: Double
    public init(l: Double, a: Double, b: Double) { self.l = l; self.a = a; self.b = b }

    private static let white = (x: 0.96422, y: 1.0, z: 0.82521)

    public init(_ c: RGB) {
        func lin(_ v: Double) -> Double {
            let m = abs(v)
            return (m <= 0.04045 ? m / 12.92 : pow((m + 0.055) / 1.055, 2.4)) * (v < 0 ? -1 : 1)
        }
        let r = lin(c.r), g = lin(c.g), b = lin(c.b)
        // sRGB → XYZ (D50, Bradford-adapted)
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let x = f((0.4360747 * r + 0.3850649 * g + 0.1430804 * b) / Self.white.x)
        let y = f((0.2225045 * r + 0.7168786 * g + 0.0606169 * b) / Self.white.y)
        let z = f((0.0139322 * r + 0.0971045 * g + 0.7141733 * b) / Self.white.z)
        self.init(l: 116 * y - 16, a: 500 * (x - y), b: 200 * (y - z))
    }

    /// The compositor's numbers; outside 0…1 for a colour sRGB doesn't have.
    public var rgb: RGB {
        let fy = (l + 16) / 116, fx = fy + a / 500, fz = fy - b / 200
        func g(_ t: Double) -> Double { t * t * t > 216.0 / 24389 ? t * t * t : (116 * t - 16) * 27 / 24389 }
        let x = g(fx) * Self.white.x, y = g(fy) * Self.white.y, z = g(fz) * Self.white.z
        func gamma(_ v: Double) -> Double {
            let m = abs(v)
            return (m <= 0.0031308 ? m * 12.92 : 1.055 * pow(m, 1 / 2.4) - 0.055) * (v < 0 ? -1 : 1)
        }
        return RGB(gamma(3.1338561 * x - 1.6168667 * y - 0.4906146 * z),
                   gamma(-0.9787684 * x + 1.9161415 * y + 0.0334540 * z),
                   gamma(0.0719453 * x - 0.2289914 * y + 1.4052427 * z))
    }
}

/// The Color panel's sliders. Colours go in and out as the document's own numbers.
public enum ColorSliders: String, Codable, CaseIterable, Sendable {
    case gray, rgb, hsb, cmyk, lab, web

    public struct Channel: Equatable, Sendable {
        public var label: String
        public var range: ClosedRange<Double>
        public var unit = ""
    }

    public var channels: [Channel] {
        switch self {
        case .gray: [Channel(label: "K", range: 0...100, unit: "%")]
        case .rgb, .web: ["R", "G", "B"].map { Channel(label: $0, range: 0...255) }
        case .hsb: [Channel(label: "H", range: 0...360, unit: "°"), Channel(label: "S", range: 0...100, unit: "%"), Channel(label: "B", range: 0...100, unit: "%")]
        case .cmyk: ["C", "M", "Y", "K"].map { Channel(label: $0, range: 0...100, unit: "%") }
        case .lab: [Channel(label: "L", range: 0...100), Channel(label: "a", range: -128...127), Channel(label: "b", range: -128...127)]
        }
    }

    /// Where the sliders stand for the document's numbers `n`. `keeping`: where they stood, for the
    /// hue of a grey and the saturation of black.
    public func values(_ n: RGB, in space: DocColorSpace, keeping old: [Double]? = nil) -> [Double] {
        switch self {
        case .gray:
            // a colour's grey as Image ▸ Mode ▸ Grayscale makes it
            let v = space.isGray ? n.r : DocumentPixels.documentNumbers(DocumentPixels.compositorColor(n, from: space), in: .workingGray).r
            return [(1 - v) * 100]
        case .rgb: return [n.r * 255, n.g * 255, n.b * 255]
        case .web: let w = PSColorMath.webSafe(n); return [w.r * 255, w.g * 255, w.b * 255]
        case .hsb:
            let kept = old?.count == 3 ? old! : [0, 0, 0]
            let x = PSColorMath.hsb(n, keepHue: kept[0] / 360)
            return [x.h * 360, x.b > 0 ? x.s * 100 : kept[1], x.b * 100]
        case .cmyk:
            // a CMYK document's own inks; elsewhere the working space's, and where the sliders stood
            // while they still make this colour
            if space.isCMYK, let p = space.ink { return p.ink(n).values.map { $0 * 100 } }
            if let old, old.count == 4 {
                let was = numbers(old, in: space)
                if max(abs(was.r - n.r), abs(was.g - n.g), abs(was.b - n.b)) < 0.002 { return old }
            }
            return InkProfile.working.separate(DocumentPixels.compositorColor(n, from: space)).values.map { $0 * 100 }
        case .lab: let c = n.ink?.lab ?? LabColor(DocumentPixels.compositorColor(n, from: space)); return [c.l, c.a, c.b]
        }
    }

    /// The document's numbers for where the sliders stand (a Lab colour the profile lacks: clipped).
    public func numbers(_ v: [Double], in space: DocColorSpace) -> RGB {
        guard v.count == channels.count else { return .black }
        switch self {
        case .gray:
            let k = 1 - v[0] / 100, n = RGB(k, k, k)
            return space.isGray ? n : DocumentPixels.documentNumbers(DocumentPixels.compositorColor(n, from: .workingGray), in: space)
        case .rgb: return RGB(v[0] / 255, v[1] / 255, v[2] / 255)
        case .web: return PSColorMath.webSafe(RGB(v[0] / 255, v[1] / 255, v[2] / 255))
        case .hsb: return PSColorMath.rgb(h: v[0] / 360, s: v[1] / 100, b: v[2] / 100)
        case .cmyk:
            let c = (space.isLab ? .working : space.ink ?? .working).color(Ink(v[0] / 100, v[1] / 100, v[2] / 100, v[3] / 100))
            return space.isCMYK ? c : DocumentPixels.documentNumbers(c.plain, in: space)
        case .lab:
            let c = LabColor(l: v[0], a: v[1], b: v[2])
            return space.isLab ? InkProfile.lab(c) : DocumentPixels.documentNumbers(c.rgb, in: space)
        }
    }

    /// The colours along channel `i`'s track with the others where they are, `n` of them.
    public func ramp(_ i: Int, _ v: [Double], in space: DocColorSpace, count n: Int) -> [RGB] {
        guard channels.indices.contains(i), v.count == channels.count, n > 1 else { return [] }
        let r = channels[i].range
        return (0..<n).map { k in
            var x = v
            x[i] = r.lowerBound + (r.upperBound - r.lowerBound) * Double(k) / Double(n - 1)
            return numbers(x, in: space)
        }
    }
}

/// The Color panel's pictures, in the document's numbers with its profile on them.
public enum ColorArt {
    /// A picture from a colour for each pixel (x and y 0…1 from the top left).
    public static func picture(_ w: Int, _ h: Int, _ space: DocColorSpace, _ colour: (Double, Double) -> RGB) -> CGImage? {
        guard w > 0, h > 0 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBufferPointer { p in
            for y in 0..<h {
                let v = h > 1 ? Double(y) / Double(h - 1) : 0
                for x in 0..<w {
                    let c = colour(w > 1 ? Double(x) / Double(w - 1) : 0, v), i = (y * w + x) * 4
                    p[i] = UInt8(PSColorMath.byte(c.r)); p[i + 1] = UInt8(PSColorMath.byte(c.g)); p[i + 2] = UInt8(PSColorMath.byte(c.b)); p[i + 3] = 255
                }
            }
        }
        guard let d = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space.cgSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: d, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A track: `colours` from left to right (or top to bottom).
    public static func strip(_ colours: [RGB], vertical: Bool = false, _ space: DocColorSpace) -> CGImage? {
        guard !colours.isEmpty else { return nil }
        let n = colours.count, at = { (t: Double) in colours[min(Int((t * Double(n - 1)).rounded()), n - 1)] }
        return vertical ? picture(1, n, space) { _, y in at(y) } : picture(n, 1, space) { x, _ in at(x) }
    }

    /// Hue Cube: saturation across, brightness up, of one hue.
    public static func hueField(_ h: Double, size: Int, _ space: DocColorSpace) -> CGImage? {
        let c = PSColorMath.rgb(h: h, s: 1, b: 1)
        return picture(size, size, space) { s, y in
            let b = 1 - y
            return RGB(b * (1 - s * (1 - c.r)), b * (1 - s * (1 - c.g)), b * (1 - s * (1 - c.b)))
        }
    }

    /// Brightness Cube: hue across, saturation up, at one brightness.
    public static func brightnessField(_ b: Double, size: Int, _ space: DocColorSpace) -> CGImage? {
        picture(size, size, space) { x, y in PSColorMath.rgb(h: min(x, 0.9999), s: 1 - y, b: b) }
    }

    /// Every hue, light at the top to dark at the bottom: the bar under the sliders.
    public static func spectrum(_ w: Int, _ h: Int, _ space: DocColorSpace) -> CGImage? { picture(w, h, space) { spectrum(at: $0, $1) } }
    public static func spectrum(at x: Double, _ y: Double) -> RGB {
        let t = min(max(y, 0), 1) * 2
        return PSColorMath.rgb(h: min(max(x, 0), 0.9999), s: min(t, 1), b: min(2 - t, 1))
    }
}

/// The Color Wheel: a ring of hues round a triangle of one hue, its corners the pure colour (at the
/// top), white (bottom left) and black (bottom right). Points are −1…1 across the wheel, y down.
public enum HueWheel {
    public static let inner = 0.8
    private static let radius = 0.76
    public static let corners = (0..<3).map { i -> CGPoint in
        let a = -Double.pi / 2 - Double(i) * 2 * .pi / 3
        return CGPoint(x: cos(a) * radius, y: sin(a) * radius)
    }

    /// The hue (0…1) in a direction from the middle: red to the right, then as the angle grows.
    public static func hue(at p: CGPoint) -> Double {
        let a = atan2(-Double(p.y), Double(p.x)) / (2 * .pi)
        return a < 0 ? a + 1 : a
    }
    public static func point(hue h: Double, radius r: Double) -> CGPoint { CGPoint(x: cos(h * 2 * .pi) * r, y: -sin(h * 2 * .pi) * r) }

    /// How much of the pure colour, white and black is at `p` (one below 0: outside the triangle).
    static func weights(_ p: CGPoint) -> (hue: Double, white: Double, black: Double) {
        let (a, b, c) = (corners[0], corners[1], corners[2])
        func cross(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> Double { Double((q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)) }
        let all = cross(a, b, c)
        return (cross(p, b, c) / all, cross(a, p, c) / all, cross(a, b, p) / all)
    }

    public static func isInTriangle(_ p: CGPoint) -> Bool { let w = weights(p); return min(w.hue, w.white, w.black) >= 0 }

    /// `p`, or the point of the triangle nearest it.
    static func nearest(_ p: CGPoint) -> CGPoint {
        if isInTriangle(p) { return p }
        return (0..<3).map { i -> CGPoint in
            let s = corners[i], e = corners[(i + 1) % 3], d = CGPoint(x: e.x - s.x, y: e.y - s.y)
            let t = min(max(((p.x - s.x) * d.x + (p.y - s.y) * d.y) / (d.x * d.x + d.y * d.y), 0), 1)
            return CGPoint(x: s.x + d.x * t, y: s.y + d.y * t)
        }.min { hypot(p.x - $0.x, p.y - $0.y) < hypot(p.x - $1.x, p.y - $1.y) }!
    }

    /// Saturation and brightness at the point of the triangle nearest `p`.
    public static func saturationBrightness(at p: CGPoint) -> (s: Double, b: Double) {
        let w = weights(nearest(p)), b = min(max(w.hue + w.white, 0), 1)
        return (b > 1e-9 ? min(max(w.hue / b, 0), 1) : 0, b)
    }
    /// Where a saturation and brightness are in the triangle.
    public static func point(s: Double, b: Double) -> CGPoint {
        let w = [s * b, (1 - s) * b, 1 - b]
        return CGPoint(x: zip(w, corners).reduce(0) { $0 + $1.0 * $1.1.x }, y: zip(w, corners).reduce(0) { $0 + $1.0 * $1.1.y })
    }

    /// The hues round the middle, and the triangle's colours carried on past its edges: the panel
    /// cuts both out with a path, so their edges are smooth.
    public static func hues(size: Int, _ space: DocColorSpace) -> CGImage? {
        ColorArt.picture(size, size, space) { x, y in PSColorMath.rgb(h: min(hue(at: CGPoint(x: x * 2 - 1, y: y * 2 - 1)), 0.9999), s: 1, b: 1) }
    }
    public static func triangle(_ h: Double, size: Int, _ space: DocColorSpace) -> CGImage? {
        let c = PSColorMath.rgb(h: h, s: 1, b: 1)
        return ColorArt.picture(size, size, space) { x, y in
            let w = weights(CGPoint(x: x * 2 - 1, y: y * 2 - 1))
            return RGB(c.r * w.hue + w.white, c.g * w.hue + w.white, c.b * w.hue + w.white)
        }
    }
}
