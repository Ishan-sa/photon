import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures drawn in code to check cleanup with: rooms, a house front and a portrait, with the things that
/// must not be taken for dust (switches, sockets, ceiling lights, knobs, birds, moles, perforated tiles…),
/// and dust put on afterwards the way a sensor puts it, so what's there is known exactly.
public enum CleanupScenes {
    public enum Kind: String, CaseIterable, Sendable { case livingRoom, kitchen, bedroom, office, exterior, portrait }

    /// Something in a picture that isn't dust, and where (normalised, top-left origin).
    public struct Thing: Sendable { public var name: String, rect: CGRect }

    /// A speck: its place on the sensor (normalised), the shadow's half-depth radius in widths, how blurred its edge is
    /// (in widths) and how much light it takes.
    public struct Speck: Sendable {
        public var x: Double, y: Double, radius: Double, blur: Double, depth: Double, stretch: Double, angle: Double
        public init(x: Double, y: Double, radius: Double, blur: Double, depth: Double, stretch: Double = 1, angle: Double = 0) {
            self.x = x; self.y = y; self.radius = radius; self.blur = blur; self.depth = depth; self.stretch = stretch; self.angle = angle
        }
    }

    public struct Scene {
        public var kind: Kind
        public var width: Int, height: Int
        /// sRGB-encoded floats, RGBA, rows from the top.
        public var pixels: [Float]
        public var things: [Thing]
        /// The parts of the picture that are plain (walls, sky, backdrop), where dust shows.
        public var plain: [CGRect]

        /// Dust over the picture: each speck takes its share of the light.
        public mutating func add(_ specks: [Speck]) {
            for s in specks {
                let W = Double(width), H = Double(height), cx = s.x * W, cy = s.y * H, r = s.radius * W, b = max(1, s.blur * W)
                let reach = (r + b) * s.stretch + 2
                for y in max(0, Int(cy - reach))...max(0, min(height - 1, Int(cy + reach))) { for x in max(0, Int(cx - reach))...max(0, min(width - 1, Int(cx + reach))) {
                    let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                    let u = (dx * cos(s.angle) + dy * sin(s.angle)) / s.stretch, v = (-dx * sin(s.angle) + dy * cos(s.angle)) * s.stretch
                    let t = min(1, max(0, (r + b / 2 - (u * u + v * v).squareRoot()) / b))
                    let k = Float(1 - s.depth * t * t * (3 - 2 * t))
                    guard k < 1 else { continue }
                    let i = (y * width + x) * 4
                    for c in 0..<3 { pixels[i + c] = PreciseInpaint.encode(PreciseInpaint.decode(pixels[i + c]) * k) }
                } }
            }
        }

        public var image: CIImage {
            let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
            return CIImage(bitmapData: data, bytesPerRow: width * 16, size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }

        /// Writes it as a JPEG, turned the way a camera held on its side writes one when `orientation` isn't 1.
        public func write(to url: URL, orientation: Int = 1, fNumber: Double? = nil, quality: Double = 0.95) throws {
            let ctx = CIContext()
            guard let cg = ctx.createCGImage(image, from: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)),
                  let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
            var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyOrientation: orientation]
            if let f = fNumber { props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifFNumber: f] }
            CGImageDestinationAddImage(d, cg, props as CFDictionary)
            guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    struct Random: RandomNumberGenerator {
        var s: UInt64
        init(_ seed: UInt64) { s = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s &* 0x2545_F491_4F6C_DD1D }
        mutating func value(_ r: ClosedRange<Double>) -> Double { Double.random(in: r, using: &self) }
    }

    /// Dust as a camera at f/11 to f/16 shows it: `count` specks at random places, from faint to plain.
    public static func dust(_ count: Int, seed: UInt64, depth: ClosedRange<Double> = 0.05...0.25) -> [Speck] {
        var g = Random(seed &+ 77)
        var out: [Speck] = []
        while out.count < count {
            let r = 0.0014 * pow(4.5, g.value(0...1))
            let s = Speck(x: g.value(0.02...0.98), y: g.value(0.03...0.97), radius: r, blur: g.value(0.0018...0.0032) + r * 0.35, depth: g.value(depth),
                          stretch: g.value(1...1.12), angle: g.value(0...3))
            if !out.contains(where: { hypot($0.x - s.x, $0.y - s.y) < 0.03 }) { out.append(s) }
        }
        return out
    }

    /// Draws a picture. The same seed gives the same one.
    public static func make(_ kind: Kind, seed: UInt64 = 1, width: Int = 3600, noise: Double = 0.006) -> Scene {
        let height = width * 2 / 3
        var p = Painter(width: width, height: height, seed: seed)
        switch kind {
        case .livingRoom: p.livingRoom()
        case .kitchen: p.kitchen()
        case .bedroom: p.bedroom()
        case .office: p.office()
        case .exterior: p.exterior()
        case .portrait: p.portrait()
        }
        var scene = Scene(kind: kind, width: width, height: height, pixels: p.finished(), things: p.things, plain: p.plain)
        addNoise(&scene, noise, seed: seed)
        return scene
    }

    /// Photon and read noise, a little soft as a demosaiced picture's is.
    private static func addNoise(_ s: inout Scene, _ amount: Double, seed: UInt64) {
        guard amount > 0 else { return }
        var g = Random(seed &+ 5)
        let n = 1 << 18
        var tile = [Float](repeating: 0, count: n + 1)
        for i in stride(from: 0, to: n, by: 2) {
            let r = (-2 * log(g.value(1e-9...1))).squareRoot() * amount, a = g.value(0...(2 * .pi))
            tile[i] = Float(r * cos(a)); tile[i + 1] = Float(r * sin(a))
        }
        s.pixels.withUnsafeMutableBufferPointer { px in
            for y in 0..<s.height { for c in 0..<3 {
                let at = Int.random(in: 0..<(n - s.width), using: &g), p = px.baseAddress! + y * s.width * 4 + c
                tile.withUnsafeBufferPointer { t in vDSP_vadd(p, 4, t.baseAddress! + at, 1, p, 4, vDSP_Length(s.width)) }
            } }
        }
    }

    // MARK: Drawing

    /// Draws in a 1 × ⅔ space (widths), top-left origin.
    private struct Painter {
        let c: CGContext, W: CGFloat, H: CGFloat
        var g: Random
        var things: [Thing] = [], plain: [CGRect] = []

        init(width: Int, height: Int, seed: UInt64) {
            W = CGFloat(width); H = CGFloat(height)
            c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 32, bytesPerRow: width * 16, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            c.translateBy(x: 0, y: H); c.scaleBy(x: W, y: -W)
            g = Random(seed)
        }

        /// The picture through a lens: a little soft.
        func finished() -> [Float] {
            let ctx = CIContext(options: [.workingColorSpace: NSNull()])
            let r = CGRect(x: 0, y: 0, width: W, height: H)
            let img = CIImage(cgImage: c.makeImage()!).clampedToExtent().applyingGaussianBlur(sigma: Double(W) / 6000 * 0.9).cropped(to: r)
            var out = [Float](repeating: 0, count: Int(W * H) * 4)
            ctx.render(img, toBitmap: &out, rowBytes: Int(W) * 16, bounds: r, format: .RGBAf, colorSpace: nil)
            return out
        }

        static func grey(_ v: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: v, green: v, blue: v, alpha: a) }
        static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
        func fill(_ r: CGRect, _ k: CGColor) { c.setFillColor(k); c.fill(r) }
        func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ k: CGColor) { c.setFillColor(k); c.fillEllipse(in: rect(x - r, y - r, 2 * r, 2 * r)) }
        func shade(_ r: CGRect, _ a: CGColor, _ b: CGColor, across: Bool = false) {
            c.saveGState(); c.clip(to: r)
            let gr = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [a, b] as CFArray, locations: [0, 1])!
            c.drawLinearGradient(gr, start: r.origin, end: across ? CGPoint(x: r.maxX, y: r.minY) : CGPoint(x: r.minX, y: r.maxY), options: [])
            c.restoreGState()
        }
        func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ k: CGColor) {
            let gr = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [k, k.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
            c.drawRadialGradient(gr, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
        }
        /// Draws with a soft shadow under it, as things on a wall have.
        func raised(_ depth: CGFloat, _ body: () -> Void) {
            c.saveGState(); c.setShadow(offset: CGSize(width: depth * 0.6 * W, height: -depth * W), blur: depth * 2.5 * W, color: Self.grey(0, 0.35)); body(); c.restoreGState()
        }
        mutating func note(_ name: String, _ r: CGRect) { things.append(Thing(name: name, rect: CGRect(x: r.minX, y: r.minY * W / H, width: r.width, height: r.height * W / H))) }
        mutating func open(_ r: CGRect) { plain.append(CGRect(x: r.minX, y: r.minY * W / H, width: r.width, height: r.height * W / H)) }
        mutating func some(_ r: ClosedRange<Double>) -> CGFloat { CGFloat(g.value(r)) }

        // MARK: Things

        mutating func lightSwitch(_ x: CGFloat, _ y: CGFloat, dark: Bool = false) {
            let w: CGFloat = 0.012, h: CGFloat = 0.019, v: CGFloat = dark ? 0.25 : 0.93
            raised(0.0007) { fill(rect(x, y, w, h), Self.grey(v)) }
            fill(rect(x + w * 0.3, y + h * 0.22, w * 0.4, h * 0.56), Self.grey(v - 0.09))
            shade(rect(x + w * 0.32, y + h * 0.24, w * 0.36, h * 0.52), Self.grey(v), Self.grey(v - 0.05))
            disc(x + w / 2, y + h * 0.1, 0.0005, Self.grey(v - 0.25)); disc(x + w / 2, y + h * 0.9, 0.0005, Self.grey(v - 0.25))
            note("light switch", rect(x, y, w, h))
        }
        mutating func socket(_ x: CGFloat, _ y: CGFloat) {
            let w: CGFloat = 0.012, h: CGFloat = 0.019
            raised(0.0007) { fill(rect(x, y, w, h), Self.grey(0.93)) }
            for k in 0..<2 {
                let cy = y + h * (k == 0 ? 0.28 : 0.72)
                disc(x + w / 2, cy, w * 0.26, Self.grey(0.88))
                fill(rect(x + w * 0.38, cy - h * 0.07, w * 0.05, h * 0.09), Self.grey(0.15)); fill(rect(x + w * 0.57, cy - h * 0.07, w * 0.05, h * 0.09), Self.grey(0.15))
                disc(x + w / 2, cy + h * 0.09, w * 0.05, Self.grey(0.15))
            }
            note("socket", rect(x, y, w, h))
        }
        /// A European socket: a round well with two round holes.
        mutating func roundSocket(_ x: CGFloat, _ y: CGFloat) {
            raised(0.0007) { fill(rect(x, y, 0.017, 0.017), Self.grey(0.94)) }
            disc(x + 0.0085, y + 0.0085, 0.0058, Self.grey(0.84)); disc(x + 0.006, y + 0.0085, 0.0009, Self.grey(0.2)); disc(x + 0.011, y + 0.0085, 0.0009, Self.grey(0.2))
            note("round socket", rect(x, y, 0.017, 0.017))
        }
        mutating func downlight(_ x: CGFloat, _ y: CGFloat, on: Bool, squash: CGFloat = 0.5) {
            let r = some(0.006...0.011)
            c.saveGState(); c.translateBy(x: x, y: y); c.scaleBy(x: 1, y: squash)
            disc(0, 0, r, Self.grey(0.8)); disc(0, 0, r * 0.82, Self.grey(on ? 0.99 : 0.55))
            if on { disc(0, 0, r * 0.7, Self.grey(1)) } else { disc(0, r * 0.1, r * 0.4, Self.grey(0.4)) }
            c.restoreGState()
            if on { glow(x, y, r * 4, Self.grey(1, 0.35)) }
            note(on ? "ceiling light" : "ceiling light, off", rect(x - r, y - r * squash, 2 * r, 2 * r * squash))
        }
        mutating func smokeAlarm(_ x: CGFloat, _ y: CGFloat) {
            raised(0.0012) { disc(x, y, 0.009, Self.grey(0.9)) }
            disc(x, y, 0.0062, Self.grey(0.83)); disc(x, y, 0.0055, Self.grey(0.88)); disc(x + 0.003, y + 0.002, 0.0006, Self.rgb(0.8, 0.1, 0.1))
            note("smoke alarm", rect(x - 0.009, y - 0.009, 0.018, 0.018))
        }
        mutating func sprinkler(_ x: CGFloat, _ y: CGFloat) {
            disc(x, y, 0.004, Self.grey(0.82)); disc(x, y, 0.0017, Self.grey(0.45)); note("sprinkler", rect(x - 0.004, y - 0.004, 0.008, 0.008))
        }
        mutating func knob(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, brass: Bool = false, name: String = "door knob") {
            let k = brass ? Self.rgb(0.62, 0.47, 0.22) : Self.grey(0.33)
            raised(r * 0.25) { disc(x, y, r, k) }
            glow(x - r * 0.3, y - r * 0.35, r * 0.5, Self.grey(1, 0.6))
            note(name, rect(x - r, y - r, 2 * r, 2 * r))
        }
        mutating func handle(_ x: CGFloat, _ y: CGFloat) {
            raised(0.001) { disc(x, y, 0.004, Self.grey(0.4)); fill(rect(x, y - 0.0013, 0.02, 0.0026), Self.grey(0.42)) }
            note("door handle", rect(x - 0.004, y - 0.004, 0.024, 0.008))
        }
        mutating func nailHole(_ x: CGFloat, _ y: CGFloat) { disc(x, y, 0.0005, Self.grey(0.3)); note("nail hole", rect(x - 0.001, y - 0.001, 0.002, 0.002)) }
        mutating func thermostat(_ x: CGFloat, _ y: CGFloat) {
            raised(0.001) { disc(x, y, 0.011, Self.grey(0.75)) }
            disc(x, y, 0.0095, Self.grey(0.08)); fill(rect(x - 0.003, y - 0.002, 0.006, 0.004), Self.rgb(0.9, 0.5, 0.2)); note("thermostat", rect(x - 0.011, y - 0.011, 0.022, 0.022))
        }
        mutating func picture(_ r: CGRect) {
            raised(0.002) { fill(r, Self.grey(0.12)) }
            let i = r.insetBy(dx: 0.004, dy: 0.004)
            fill(i, Self.grey(0.95))
            let a = i.insetBy(dx: r.width * 0.12, dy: r.height * 0.12)
            shade(a, Self.rgb(0.6, 0.7, 0.8), Self.rgb(0.5, 0.45, 0.35))
            for _ in 0..<14 { disc(a.minX + some(0.05...0.95) * a.width, a.minY + some(0.4...0.9) * a.height, some(0.001...0.006), Self.rgb(some(0.2...0.7), some(0.2...0.6), some(0.2...0.5))) }
            note("picture", r)
        }
        mutating func vent(_ r: CGRect) {
            fill(r, Self.grey(0.9))
            for k in 0..<8 { fill(rect(r.minX + 0.002, r.minY + r.height * (CGFloat(k) + 0.3) / 8, r.width - 0.004, r.height / 20), Self.grey(0.35)) }
            note("vent", r)
        }
        mutating func speckled(_ r: CGRect, _ base: (CGFloat, CGFloat, CGFloat), spread: Double, size: ClosedRange<Double>, count: Int, name: String) {
            fill(r, Self.rgb(base.0, base.1, base.2))
            c.saveGState(); c.clip(to: r)
            for _ in 0..<count {
                let d = some(-spread...spread)
                disc(r.minX + some(0...1) * r.width, r.minY + some(0...1) * r.height, some(size), Self.rgb(base.0 + d, base.1 + d, base.2 + d, 0.6))
            }
            c.restoreGState(); note(name, r)
        }
        mutating func woodFloor(_ r: CGRect) {
            fill(r, Self.rgb(0.55, 0.4, 0.27))
            c.saveGState(); c.clip(to: r)
            var y = r.minY
            while y < r.maxY {
                let d = some(-0.06...0.06), h = 0.012 + (y - r.minY) * 0.06
                fill(rect(r.minX, y, r.width, h), Self.rgb(0.55 + d, 0.4 + d, 0.27 + d))
                for _ in 0..<60 { fill(rect(r.minX + some(0...1) * r.width, y + some(0...1) * h, some(0.02...0.12), 0.0004), Self.rgb(0.4 + d, 0.27 + d, 0.17 + d, 0.35)) }
                // knots
                for _ in 0..<2 {
                    let x = r.minX + some(0...1) * r.width, k = y + h * some(0.3...0.7), s = some(0.0012...0.003)
                    glow(x, k, s * 1.8, Self.rgb(0.28, 0.16, 0.08, 0.8)); disc(x, k, s * 0.6, Self.rgb(0.22, 0.12, 0.06, 0.8))
                }
                fill(rect(r.minX, y + h - 0.0005, r.width, 0.0005), Self.rgb(0.25, 0.17, 0.1)); y += h
            }
            c.restoreGState(); note("wood floor", r)
        }
        mutating func window(_ r: CGRect) {
            fill(r, Self.grey(0.97))
            for k in 0..<2 {
                let p = rect(r.minX + 0.004 + CGFloat(k) * r.width / 2, r.minY + 0.004, r.width / 2 - 0.008, r.height - 0.008)
                shade(p, Self.rgb(0.75, 0.86, 0.97), Self.rgb(0.93, 0.96, 0.98))
                c.saveGState(); c.clip(to: p)
                for _ in 0..<160 { disc(p.minX + some(0...1) * p.width, p.maxY - some(0...0.3) * p.height, some(0.001...0.007), Self.rgb(some(0.2...0.4), some(0.35...0.55), some(0.15...0.3))) }
                c.restoreGState()
            }
            note("window", r)
        }
        mutating func birds(_ n: Int, in r: CGRect) {
            for _ in 0..<n {
                let x = r.minX + some(0...1) * r.width, y = r.minY + some(0...1) * r.height, s = some(0.0012...0.005)
                c.setStrokeColor(Self.grey(0.16)); c.setLineWidth(s * 0.32); c.setLineCap(.round)
                c.move(to: CGPoint(x: x - s, y: y - s * 0.35)); c.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x - s * 0.4, y: y - s * 0.5))
                c.addQuadCurve(to: CGPoint(x: x + s, y: y - s * 0.4), control: CGPoint(x: x + s * 0.4, y: y - s * 0.55)); c.strokePath()
                c.setFillColor(Self.grey(0.15)); c.fillEllipse(in: rect(x - s * 0.2, y - s * 0.22, s * 0.5, s * 0.36))
                note("bird", rect(x - s, y - s * 0.6, 2 * s, s))
            }
        }

        // MARK: Pictures

        /// Ceiling, back wall and floor.
        mutating func room(wall: (CGFloat, CGFloat, CGFloat), ceiling: CGFloat = 0.9, floorAt: CGFloat = 0.5) {
            shade(rect(0, 0, 1, 0.14), Self.grey(ceiling), Self.grey(ceiling - 0.05)); open(rect(0.02, 0.015, 0.96, 0.11))
            shade(rect(0, 0.14, 1, floorAt - 0.14), Self.rgb(wall.0, wall.1, wall.2), Self.rgb(wall.0 - 0.07, wall.1 - 0.07, wall.2 - 0.06))
            shade(rect(0, 0.14, 1, floorAt - 0.14), Self.grey(0, 0.0), Self.grey(0, 0.10), across: true)
            fill(rect(0, 0.139, 1, 0.0012), Self.grey(0.7))
            fill(rect(0, floorAt - 0.016, 1, 0.016), Self.grey(0.95)); fill(rect(0, floorAt - 0.017, 1, 0.0008), Self.grey(0.6))
        }

        mutating func livingRoom() {
            room(wall: (0.84, 0.82, 0.78)); woodFloor(rect(0, 0.5, 1, 0.17))
            open(rect(0.40, 0.16, 0.33, 0.14)); open(rect(0.02, 0.36, 0.3, 0.1))
            window(rect(0.05, 0.17, 0.24, 0.2)); picture(rect(0.42, 0.31, 0.09, 0.1)); picture(rect(0.55, 0.32, 0.07, 0.09))
            for k in 0..<4 { downlight(0.14 + 0.24 * CGFloat(k), some(0.05...0.09), on: k != 2) }
            smokeAlarm(some(0.44...0.5), 0.04); vent(rect(0.75, 0.03, 0.06, 0.02))
            fill(rect(0.78, 0.18, 0.13, 0.305), Self.grey(0.92)); handle(0.888, 0.35)
            lightSwitch(0.745, 0.33); lightSwitch(0.728, 0.33, dark: true); socket(0.68, 0.445); socket(0.34, 0.445); thermostat(0.755, 0.29); nailHole(0.66, 0.28); nailHole(0.52, 0.25)
            speckled(rect(0.3, 0.54, 0.4, 0.12), (0.7, 0.68, 0.64), spread: 0.12, size: 0.0004...0.0015, count: 16000, name: "carpet")
            // a sofa with buttons
            let s = rect(0.1, 0.41, 0.26, 0.12); shade(s, Self.rgb(0.45, 0.48, 0.52), Self.rgb(0.34, 0.37, 0.41)); note("sofa", s)
            for k in 0..<9 { let x = 0.125 + 0.026 * CGFloat(k); glow(x, 0.445, 0.004, Self.grey(0.1, 0.5)); disc(x, 0.445, 0.0013, Self.rgb(0.3, 0.33, 0.37)); note("sofa button", rect(x - 0.004, 0.441, 0.008, 0.008)) }
        }

        mutating func kitchen() {
            room(wall: (0.88, 0.88, 0.87)); speckled(rect(0, 0.5, 1, 0.17), (0.62, 0.61, 0.6), spread: 0.15, size: 0.0005...0.002, count: 22000, name: "stone floor")
            open(rect(0.02, 0.36, 0.55, 0.04)); open(rect(0.72, 0.17, 0.25, 0.14))
            for k in 0..<6 {
                let r = rect(0.03 + 0.1 * CGFloat(k), 0.16, 0.098, 0.17)
                raised(0.001) { fill(r, Self.grey(0.93)) }
                c.setStrokeColor(Self.grey(0.8)); c.setLineWidth(0.0008); c.stroke(r.insetBy(dx: 0.012, dy: 0.012)); open(r.insetBy(dx: 0.016, dy: 0.018))
                knob(k % 2 == 0 ? r.maxX - 0.007 : r.minX + 0.007, r.maxY - 0.02, 0.0022, brass: k > 2, name: "cabinet knob"); note("cabinet", r)
            }
            // tiles with grout behind the counter
            for i in 0..<24 { for j in 0..<3 { shade(rect(0.0255 * CGFloat(i), 0.34 + 0.02 * CGFloat(j) + 0.0004, 0.0247, 0.0192), Self.grey(0.92), Self.grey(0.89)) } }
            fill(rect(0, 0.405, 0.66, 0.012), Self.grey(0.25)); fill(rect(0, 0.417, 0.66, 0.083), Self.rgb(0.2, 0.27, 0.35))
            for k in 0..<7 { knob(0.05 + 0.09 * CGFloat(k), 0.44, 0.0024, brass: true, name: "drawer knob") }
            for k in 0..<4 { let x = 0.3 + 0.02 * CGFloat(k); knob(x, 0.4115, 0.003, name: "cooker knob") }
            socket(0.12, 0.37); socket(0.46, 0.37); lightSwitch(0.69, 0.33); roundSocket(0.74, 0.44); smokeAlarm(0.8, 0.05); sprinkler(0.5, 0.06); sprinkler(0.25, 0.05)
            for k in 0..<5 { downlight(0.1 + 0.2 * CGFloat(k), 0.09, on: true) }
            for k in 0..<3 { let x = 0.3 + 0.12 * CGFloat(k); fill(rect(x - 0.0004, 0, 0.0008, 0.2), Self.grey(0.15)); glow(x, 0.215, 0.05, Self.rgb(1, 0.95, 0.8, 0.5)); disc(x, 0.21, 0.013, Self.grey(0.97)); note("pendant", rect(x - 0.013, 0.19, 0.026, 0.04)) }
        }

        mutating func bedroom() {
            room(wall: (0.72, 0.77, 0.80)); speckled(rect(0, 0.5, 1, 0.17), (0.78, 0.75, 0.7), spread: 0.09, size: 0.0004...0.0013, count: 26000, name: "carpet")
            open(rect(0.03, 0.16, 0.6, 0.13)); window(rect(0.7, 0.17, 0.2, 0.22)); picture(rect(0.33, 0.21, 0.12, 0.08))
            let h = rect(0.22, 0.3, 0.34, 0.12); shade(h, Self.rgb(0.52, 0.47, 0.43), Self.rgb(0.45, 0.4, 0.36))
            // a tufted headboard: soft dark dimples, all alike
            for i in 0..<12 { for j in 0..<3 { let x = h.minX + 0.015 + 0.028 * CGFloat(i), y = h.minY + 0.02 + 0.03 * CGFloat(j); glow(x, y, 0.0055, Self.grey(0.08, 0.55)); note("tufting", rect(x - 0.006, y - 0.006, 0.012, 0.012)) } }
            shade(rect(0.2, 0.4, 0.38, 0.12), Self.grey(0.95), Self.grey(0.82)); open(rect(0.24, 0.42, 0.3, 0.08))
            // folds in the bed linen
            for _ in 0..<9 { let x = some(0.22...0.55), y = some(0.42...0.5); c.saveGState(); c.translateBy(x: x, y: y); c.rotate(by: some(-0.5...0.5)); c.scaleBy(x: 1, y: 0.12); glow(0, 0, some(0.015...0.05), Self.grey(0.45, 0.4)); c.restoreGState(); note("fold", rect(x - 0.05, y - 0.02, 0.1, 0.04)) }
            for x in [CGFloat(0.17), 0.6] { fill(rect(x - 0.025, 0.42, 0.05, 0.08), Self.rgb(0.4, 0.3, 0.22)); knob(x, 0.45, 0.0025, brass: true, name: "drawer knob"); knob(x, 0.48, 0.0025, brass: true, name: "drawer knob"); glow(x, 0.36, 0.07, Self.rgb(1, 0.93, 0.78, 0.5)); fill(rect(x - 0.015, 0.345, 0.03, 0.03), Self.rgb(1, 0.96, 0.88)); note("lamp", rect(x - 0.03, 0.34, 0.06, 0.08)) }
            lightSwitch(0.655, 0.33); socket(0.08, 0.45); roundSocket(0.93, 0.45); nailHole(0.5, 0.2); smokeAlarm(0.5, 0.05); downlight(0.2, 0.08, on: false); downlight(0.8, 0.08, on: false)
        }

        mutating func office() {
            room(wall: (0.9, 0.9, 0.88), ceiling: 0.88); speckled(rect(0, 0.5, 1, 0.17), (0.3, 0.32, 0.36), spread: 0.1, size: 0.0005...0.0015, count: 22000, name: "carpet tiles")
            // a perforated ceiling: rows of small holes, some out of focus
            for i in 0..<64 { for j in 0..<6 { let x = 0.012 + 0.0154 * CGFloat(i), y = 0.012 + 0.018 * CGFloat(j); j % 2 == 0 ? disc(x, y, 0.0014, Self.grey(0.6)) : glow(x, y, 0.0032, Self.grey(0.35, 0.6)) } }
            note("perforated ceiling", rect(0, 0, 1, 0.13)); plain.removeAll()
            open(rect(0.05, 0.17, 0.5, 0.16)); open(rect(0.66, 0.3, 0.3, 0.15))
            fill(rect(0.6, 0.15, 0.36, 0.13), Self.grey(0.08)); note("screen", rect(0.6, 0.15, 0.36, 0.13))
            // coat pegs out of focus near the camera: round and soft, but plainly darker than any dust
            for k in 0..<3 { let x = 0.12 + 0.05 * CGFloat(k); glow(x, 0.4, 0.009, Self.grey(0.05, 0.95)); note("coat peg", rect(x - 0.009, 0.391, 0.018, 0.018)) }
            for k in 0..<3 { socket(0.6 + 0.05 * CGFloat(k), 0.45) }
            lightSwitch(0.57, 0.33); thermostat(0.575, 0.28); sprinkler(0.4, 0.05); picture(rect(0.3, 0.34, 0.1, 0.09)); vent(rect(0.45, 0.35, 0.08, 0.05))
            let k = rect(0.0, 0.12, 0.03, 0.4); fill(k, Self.grey(0.8)); handle(0.006, 0.34); knob(0.62, 0.36, 0.006, brass: true)
        }

        mutating func exterior() {
            shade(rect(0, 0, 1, 0.34), Self.rgb(0.42, 0.62, 0.86), Self.rgb(0.8, 0.88, 0.95)); open(rect(0.02, 0.02, 0.96, 0.17))
            for _ in 0..<5 { let x = some(0.05...0.95), y = some(0.05...0.15); for _ in 0..<12 { glow(x + some(-0.07...0.07), y + some(-0.01...0.015), some(0.015...0.04), Self.grey(1, 0.28)) } }
            birds(12, in: rect(0.05, 0.02, 0.9, 0.17))
            // roof and brick
            c.setFillColor(Self.rgb(0.3, 0.28, 0.28)); c.move(to: CGPoint(x: 0.14, y: 0.3)); c.addLine(to: CGPoint(x: 0.5, y: 0.2)); c.addLine(to: CGPoint(x: 0.86, y: 0.3)); c.fillPath(); note("roof", rect(0.14, 0.2, 0.72, 0.1))
            for i in 0..<52 { for j in 0..<28 {
                let d = some(-0.07...0.07); fill(rect(0.18 + 0.0125 * CGFloat(i) - (j % 2 == 0 ? 0.006 : 0), 0.3 + 0.0075 * CGFloat(j), 0.0117, 0.0066), Self.rgb(0.6 + d, 0.36 + d, 0.28 + d))
            } }
            note("brick", rect(0.17, 0.3, 0.66, 0.21))
            for k in 0..<3 { window(rect(0.24 + 0.2 * CGFloat(k), 0.34, 0.09, 0.09)) }
            fill(rect(0.7, 0.38, 0.06, 0.13), Self.rgb(0.15, 0.2, 0.28)); knob(0.752, 0.45, 0.0022, brass: true); knob(0.775, 0.44, 0.0025, name: "doorbell")
            speckled(rect(0, 0.51, 1, 0.16), (0.32, 0.48, 0.2), spread: 0.16, size: 0.0005...0.002, count: 40000, name: "grass")
            for k in 0..<2 { let x = 0.08 + 0.84 * CGFloat(k); for _ in 0..<900 { let a = some(0...6.28), q = some(0...0.09); let d = some(-0.12...0.12); disc(x + cos(a) * q, 0.33 + sin(a) * q, some(0.001...0.004), Self.rgb(0.25 + d, 0.42 + d, 0.17 + d)) }; note("tree", rect(x - 0.1, 0.23, 0.2, 0.2)) }
        }

        mutating func portrait() {
            shade(rect(0, 0, 1, 0.67), Self.grey(0.62), Self.grey(0.48)); glow(0.5, 0.25, 0.5, Self.grey(0.85, 0.5)); open(rect(0.02, 0.02, 0.28, 0.6)); open(rect(0.7, 0.02, 0.28, 0.6))
            let skin = Self.rgb(0.87, 0.68, 0.57)
            c.setFillColor(Self.rgb(0.2, 0.26, 0.36)); c.fillEllipse(in: rect(0.27, 0.44, 0.46, 0.5)); fill(rect(0.455, 0.36, 0.09, 0.12), Self.rgb(0.8, 0.6, 0.5))
            c.setFillColor(Self.rgb(0.23, 0.15, 0.1)); c.fillEllipse(in: rect(0.395, 0.08, 0.21, 0.3)); c.setFillColor(skin); c.fillEllipse(in: rect(0.415, 0.13, 0.17, 0.26))
            glow(0.47, 0.22, 0.09, Self.rgb(1, 0.85, 0.75, 0.35))
            for s in [CGFloat(-1), 1] {
                let x = 0.5 + s * 0.036
                c.setFillColor(Self.grey(0.96)); c.fillEllipse(in: rect(x - 0.014, 0.236, 0.028, 0.013)); disc(x, 0.2425, 0.006, Self.rgb(0.25, 0.35, 0.4)); disc(x, 0.2425, 0.0028, Self.grey(0.04))
                c.setStrokeColor(Self.rgb(0.25, 0.16, 0.1)); c.setLineWidth(0.004); c.move(to: CGPoint(x: x - 0.018, y: 0.222)); c.addQuadCurve(to: CGPoint(x: x + 0.018, y: 0.222), control: CGPoint(x: x, y: 0.212)); c.strokePath()
            }
            c.setFillColor(Self.rgb(0.75, 0.38, 0.36)); c.fillEllipse(in: rect(0.472, 0.323, 0.056, 0.018)); glow(0.5, 0.295, 0.016, Self.rgb(0.6, 0.4, 0.3, 0.4))
            // moles and freckles: soft, round, on smooth skin, but brown
            for _ in 0..<14 { let x = some(0.44...0.56), y = some(0.17...0.35), r = some(0.0014...0.003); glow(x, y, r * 1.7, Self.rgb(0.42, 0.24, 0.15, 0.75)); note("mole", rect(x - r, y - r, 2 * r, 2 * r)) }
            for k in 0..<4 { let y = 0.5 + 0.04 * CGFloat(k); disc(0.5, y, 0.004, Self.grey(0.85)); disc(0.499, y, 0.0006, Self.grey(0.3)); disc(0.501, y, 0.0006, Self.grey(0.3)); note("shirt button", rect(0.496, y - 0.004, 0.008, 0.008)) }
        }
    }
}
