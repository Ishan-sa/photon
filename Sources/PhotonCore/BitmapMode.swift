import CoreGraphics
import Foundation

// Image ▸ Mode ▸ Bitmap: a Grayscale picture as black and white only, at the resolution of the plate it
// is made for: a 50% threshold, a pattern or diffusion dither, a halftone screen, or a pattern of one's own.

public struct BitmapOptions: Equatable, Sendable {
    public enum Shape: String, CaseIterable, Sendable {
        case round, diamond, ellipse, line, square, cross
        public var label: String { rawValue.capitalized }
    }
    public enum Method: Equatable, Sendable {
        case threshold, pattern, diffusion
        /// Lines per inch, degrees, and the dot.
        case halftone(frequency: Double, angle: Double, shape: Shape)
        case custom(PatternFill)
    }
    /// Pixels per inch; nil keeps the document's.
    public var output: Double?
    public var method = Method.diffusion
    public init(output: Double? = nil, method: Method = .diffusion) { self.output = output; self.method = method }
}

public enum BitmapMode {
    public static func convert(_ doc: inout PhotonDocument, _ o: BitmapOptions = BitmapOptions(), renderer: DocumentRenderer) throws {
        guard SpecialModes.available(.bitmap, for: doc.canvas) else { throw SpecialModeError.from(.bitmap, "a Grayscale document") }
        var d = doc
        d.canvas.special = nil; d.canvas.bitDepth = 8
        if let out = o.output, out > 0, abs(out - d.canvas.ppi) > 0.001 {
            let k = out / d.canvas.ppi, w = (Double(d.canvas.width) * k).rounded(), h = (Double(d.canvas.height) * k).rounded()
            guard w >= 1, h >= 1, max(w, h) <= 300_000, w * h <= 1_000_000_000 else { throw SpecialModeError.option("That resolution makes the picture too large or too small.") }
            d = DocumentOps.resizeImage(d, width: Int(w), height: Int(h))
            d.canvas.ppi = out
        }
        var px = try FlatPixels(d, renderer)
        let on = try black(px, o.method, ppi: d.canvas.ppi, assets: renderer.package.assetsDirectory)
        for i in 0..<px.count { let v: UInt8 = on[i] ? 0 : 255; px.set(i, v, v, v) }
        d.canvas.special = .bitmap
        try SpecialModes.put(px, in: &d, renderer: renderer)
        doc = d
    }

    /// Image ▸ Mode ▸ Grayscale from a Bitmap: `ratio` × `ratio` pixels become one grey (Size Ratio).
    public static func toGray(_ doc: inout PhotonDocument, ratio: Int = 1, renderer: DocumentRenderer) throws {
        guard doc.canvas.isBitmap else { return }
        guard (1...16).contains(ratio) else { throw SpecialModeError.option("Size Ratio is 1 to 16.") }
        var d = doc
        if ratio > 1 {
            let px = try FlatPixels(d, renderer), w = max(1, px.width / ratio), h = max(1, px.height / ratio)
            var out = FlatPixels(width: w, height: h, rgba: [UInt8](repeating: 255, count: w * h * 4))
            for y in 0..<h { for x in 0..<w {
                var sum = 0, n = 0
                for v in (y * ratio)..<min((y + 1) * ratio, px.height) { for u in (x * ratio)..<min((x + 1) * ratio, px.width) { sum += Int(px.rgba[(v * px.width + u) * 4]); n += 1 } }
                let g = UInt8((sum + n / 2) / max(n, 1))
                out.set(y * w + x, g, g, g)
            } }
            d = DocumentOps.resizeImage(d, width: w, height: h)
            d.canvas.ppi = doc.canvas.ppi / Double(ratio)
            try SpecialModes.put(out, in: &d, renderer: renderer)
        }
        try SpecialModes.leave(&d, renderer: renderer)
        doc = d
    }

    /// Which pixels get ink.
    static func black(_ px: FlatPixels, _ m: BitmapOptions.Method, ppi: Double, assets: URL?) throws -> [Bool] {
        let w = px.width, h = px.height
        func grey(_ i: Int) -> Int { Int(px.rgba[i * 4]) }
        switch m {
        case .threshold: return (0..<px.count).map { grey($0) < 128 }
        case .pattern, .diffusion:
            let t = ColorTable([PaletteColor(0, 0, 0), PaletteColor(255, 255, 255)])
            if m == .diffusion { return t.map(px, dither: .diffusion, amount: 100).map { $0 == 0 } }
            // a grey of k/64 turns on k of the 64 places
            return (0..<px.count).map { i in Double(255 - grey(i)) / 255 * 64 > Double(63 - WebPalette.bayer[((i / w) & 7) * 8 + ((i % w) & 7)]) + 0.5 }
        case .halftone(let frequency, let angle, let shape):
            guard (1...999.999).contains(frequency) else { throw SpecialModeError.option("Frequency is 1 to 999.999 lines an inch.") }
            guard (-180...180).contains(angle) else { throw SpecialModeError.option("Angle is −180 to 180 degrees.") }
            let cell = max(ppi / frequency, 1), a = angle * .pi / 180, ca = cos(a) / cell, sa = sin(a) / cell
            // how early each part of the cell gets ink, spread evenly, so x% grey covers x% of it
            let n = 64
            let sorted = (0..<(n * n)).map { spot(shape, (Double($0 % n) + 0.5) / Double(n) - 0.5, (Double($0 / n) + 0.5) / Double(n) - 0.5) }.sorted()
            func rank(_ v: Double) -> Double {
                var lo = 0, hi = sorted.count
                while lo < hi { let mid = (lo + hi) / 2; if sorted[mid] < v { lo = mid + 1 } else { hi = mid } }
                return (Double(lo) + 0.5) / Double(sorted.count)
            }
            return (0..<px.count).map { i in
                let ink = Double(255 - grey(i)) / 255
                if ink <= 0 { return false }; if ink >= 1 { return true }
                let x = Double(i % w) + 0.5, y = Double(h - i / w) - 0.5
                let u = x * ca + y * sa, v = -x * sa + y * ca
                return rank(spot(shape, u - u.rounded(.down) - 0.5, v - v.rounded(.down) - 0.5)) < ink
            }
        case .custom(let p):
            guard let tile = PatternTiles.tile(p, assets: assets) else { throw SpecialModeError.option("The pattern couldn't be read.") }
            let g = GrayProfile.gamma22, tw = tile.width, th = tile.height
            var t = [UInt8](repeating: 0, count: tw * th * 4)
            guard let ctx = CGContext(data: &t, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw * 4, space: g.rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw SpecialModeError.pixels }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: tw, height: th))
            ctx.draw(tile, in: CGRect(x: 0, y: 0, width: tw, height: th))
            let level = stride(from: 0, to: t.count, by: 4).map { (Double(t[$0]) * 0.3 + Double(t[$0 + 1]) * 0.59 + Double(t[$0 + 2]) * 0.11) }
            // the darker the pattern, the earlier it prints
            return (0..<px.count).map { i in
                let v = grey(i)
                return v == 0 ? true : v == 255 ? false : Double(v) + level[(i / w % th) * tw + i % w % tw] < 255
            }
        }
    }

    /// The cell from its middle (−0.5…0.5): what is lowest gets ink first.
    private static func spot(_ s: BitmapOptions.Shape, _ x: Double, _ y: Double) -> Double {
        switch s {
        case .round: x * x + y * y
        case .diamond: abs(x) + abs(y)
        case .ellipse: x * x + y * y * 2.25
        case .line: abs(y)
        case .square: max(abs(x), abs(y))
        case .cross: min(abs(x), abs(y))
        }
    }
}
