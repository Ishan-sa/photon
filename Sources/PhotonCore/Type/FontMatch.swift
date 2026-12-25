import Accelerate
import CoreGraphics
import CoreImage
import CoreText
import Foundation
import Vision

// Type ▸ Match Font…: which of this Mac's fonts a picture of a line of type looks like. Vision reads
// the words; each font sets the same words, and the two pictures are laid over each other.

public struct FontMatch: Equatable, Sendable {
    /// PostScript name.
    public var font: String
    /// 0…1: how much of the ink lies on the same places.
    public var score: Double
}

public enum FontMatchError: LocalizedError, Equatable {
    case noText
    public var errorDescription: String? { "No line of type to read there. Put the box round one line of level, Latin type." }
}

public enum FontMatcher {
    /// Ink from 0 to 1, `w` × `h`, top row first.
    struct Ink { var w: Int, h: Int, v: [Float], aspect: Double }
    static let height = 48

    /// The most likely line in a picture (nil: none).
    public static func read(_ cg: CGImage) -> (text: String, box: CGRect)? {
        StackRoom.offWorkers {
            let r = VNRecognizeTextRequest()
            r.recognitionLevel = .accurate
            r.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: cg).perform([r])
            let best = (r.results ?? []).max { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }
            guard let b = best, let t = b.topCandidates(1).first?.string, !t.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let q = b.boundingBox, w = CGFloat(cg.width), h = CGFloat(cg.height)
            return (t, CGRect(x: q.minX * w, y: (1 - q.maxY) * h, width: q.width * w, height: q.height * h))
        }
    }

    /// The best fonts first. `text`: what it says, when that's known.
    public static func match(_ cg: CGImage, text: String? = nil, limit: Int = 12, fonts: [String]? = nil) throws -> (text: String, matches: [FontMatch]) {
        let read = Self.read(cg)
        guard let words = text ?? read?.text, !words.isEmpty else { throw FontMatchError.noText }
        // a little round the line, for tails and accents the box leaves out
        let all = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        let box = read.map { $0.box.insetBy(dx: -$0.box.height * 0.15, dy: -$0.box.height * 0.15).intersection(all).integral } ?? all
        guard let part = cg.cropping(to: box), let seen = ink(of: part) else { throw FontMatchError.noText }
        let names = fonts ?? installed
        var out = [FontMatch?](repeating: nil, count: names.count)
        out.withUnsafeMutableBufferPointer { p in
            nonisolated(unsafe) let p = p
            DispatchQueue.concurrentPerform(iterations: names.count) { i in
                guard let set = Self.set(words, in: names[i], over: seen) else { return }
                p[i] = FontMatch(font: names[i], score: Self.likeness(seen, set))
            }
        }
        let best = out.compactMap { $0 }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.font < $1.font }
        return (words, Array(best.prefix(max(1, limit))))
    }

    /// Every font but the system's hidden ones.
    public static var installed: [String] {
        (CTFontManagerCopyAvailablePostScriptNames() as? [String] ?? []).filter { !$0.hasPrefix(".") }
    }

    /// The picture's type as ink cut to its edges: what differs from the ground, dark or light.
    static func ink(of cg: CGImage) -> Ink? {
        let k = min(1, 1600 / Double(max(cg.width, 1))), w = max(1, Int(Double(cg.width) * k)), h = max(1, Int(Double(cg.height) * k))
        var g = [UInt8](repeating: 255, count: w * h)
        guard let c = CGContext(data: &g, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.interpolationQuality = .high
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // the ground is what the border mostly is; the ink the values farthest from it
        var edge: [UInt8] = []
        for x in 0..<w { edge.append(g[x]); edge.append(g[(h - 1) * w + x]) }
        for y in 0..<h { edge.append(g[y * w]); edge.append(g[y * w + w - 1]) }
        edge.sort()
        let ground = Double(edge[edge.count / 2])
        let far = g.map { abs(Double($0) - ground) }.sorted()
        let full = far[min(far.count - 1, Int(Double(far.count) * 0.98))]
        guard full > 20 else { return nil }
        return cut(g.map { Float(min(1, abs(Double($0) - ground) / full)) }, w, h)
    }

    /// The words in a font, stretched over the cells of the line seen. nil: the font lacks a letter, or
    /// its proportions are far off.
    static func set(_ words: String, in font: String, over seen: Ink) -> Ink? {
        let f = CTFontCreateWithName(font as CFString, 48, nil)
        var chars = Array(words.utf16), glyphs = [CGGlyph](repeating: 0, count: chars.count)
        guard CTFontGetGlyphsForCharacters(f, &chars, &glyphs, chars.count), !CTFontGetSymbolicTraits(f).contains(.traitColorGlyphs) else { return nil }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: [
            kCTFontAttributeName as NSAttributedString.Key: f, kCTForegroundColorFromContextAttributeName as NSAttributedString.Key: true]))
        let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard b.width >= 1, b.height >= 1, b.width.isFinite, b.height.isFinite else { return nil }
        let aspect = Double(b.width / b.height)
        guard abs(log(aspect / seen.aspect)) < 0.5 else { return nil }
        var g = [UInt8](repeating: 0, count: seen.w * seen.h)
        guard let c = CGContext(data: &g, width: seen.w, height: seen.h, bitsPerComponent: 8, bytesPerRow: seen.w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        c.setFillColor(gray: 1, alpha: 1)
        c.scaleBy(x: CGFloat(seen.w) / b.width, y: CGFloat(seen.h) / b.height)
        c.textPosition = CGPoint(x: -b.minX, y: -b.minY)
        CTLineDraw(line, c)
        var v = [Float](repeating: 0, count: g.count), k: Float = 1 / 255
        vDSP_vfltu8(g, 1, &v, 1, vDSP_Length(g.count))
        vDSP_vsmul(v, 1, &k, &v, 1, vDSP_Length(v.count))
        return Ink(w: seen.w, h: seen.h, v: v, aspect: aspect)
    }

    /// The part with ink in it, `height` rows high.
    private static func cut(_ v: [Float], _ w: Int, _ h: Int) -> Ink? {
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h { for x in 0..<w where v[y * w + x] > 0.4 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= x0, y1 >= y0 else { return nil }
        let cw = x1 - x0 + 1, ch = y1 - y0 + 1, n = height, m = max(4, min(4000, Int((Double(cw) / Double(ch) * Double(n)).rounded())))
        // each cell is the mean of what it covers
        func spans(_ from: Int, _ count: Int, _ cells: Int) -> [(Int, Int)] {
            (0..<cells).map { i in let a = from + i * count / cells; return (a, max(a + 1, from + (i + 1) * count / cells)) }
        }
        let xs = spans(x0, cw, m), ys = spans(y0, ch, n)
        var out = [Float](repeating: 0, count: m * n)
        for (j, ry) in ys.enumerated() { for (i, rx) in xs.enumerated() {
            var s: Float = 0
            for y in ry.0..<ry.1 { for x in rx.0..<rx.1 { s += v[y * w + x] } }
            out[j * m + i] = s / Float((ry.1 - ry.0) * (rx.1 - rx.0))
        } }
        return Ink(w: m, h: n, v: out, aspect: Double(cw) / Double(ch))
    }

    /// How alike two lines on the same cells are: the ink they have in common, and their proportions.
    static func likeness(_ a: Ink, _ b: Ink) -> Double {
        let n = vDSP_Length(a.v.count)
        var t = [Float](repeating: 0, count: a.v.count), common: Float = 0, either: Float = 0
        vDSP_vmin(a.v, 1, b.v, 1, &t, 1, n); vDSP_sve(t, 1, &common, n)
        vDSP_vmax(a.v, 1, b.v, 1, &t, 1, n); vDSP_sve(t, 1, &either, n)
        return either > 0 ? Double(common / either) * exp(-abs(log(a.aspect / b.aspect)) * 2) : 0
    }
}
