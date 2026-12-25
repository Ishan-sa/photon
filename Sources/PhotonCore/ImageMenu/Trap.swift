import CoreGraphics
import Foundation

/// Image ▸ Trap (CMYK documents): where two colours meet, the lighter one goes on under the darker by the
/// width, so a plate that shifts on the press leaves no white line. Every colour goes under black, a lighter
/// one under a darker, yellow under cyan, magenta and black, and pure cyan and pure magenta equally under
/// each other. White paper goes under nothing, and no ink is ever taken away.
public struct Trap: Codable, Equatable, Sendable {
    public enum Units: String, Codable, CaseIterable, Sendable {
        case pixels, points, millimeters
        public var label: String { self == .millimeters ? "mm" : rawValue }
    }

    public var width: Double
    public var units: Units
    public init(width: Double = 1, units: Units = .pixels) { self.width = width; self.units = units }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), w = (try? c.decodeIfPresent(Double.self, forKey: .width)) ?? 1
        width = w.isFinite && w > 0 ? w : 1; units = (try? c.decodeIfPresent(Units.self, forKey: .units)) ?? .pixels
    }

    /// The widest, in the picture's pixels.
    public static let widest = 10

    /// Whole pixels at `ppi`, one at least; nil when the width isn't one or is over the widest.
    public func pixels(ppi: Double) -> Int? {
        guard width.isFinite, width > 0, width < 1e6 else { return nil }
        let w = units == .pixels ? width : units == .points ? width / 72 * ppi : width / 25.4 * ppi
        let n = max(1, Int(w.rounded()))
        return n <= Self.widest ? n : nil
    }

    public func problem(ppi: Double) -> String? {
        if pixels(ppi: ppi) != nil { return nil }
        let most = units == .pixels ? "\(Self.widest)" : String(format: "%.2f", Double(Self.widest) / ppi * (units == .points ? 72 : 25.4))
        return "The width is over 0 and at most \(most) \(units.label) in this document (\(Self.widest) pixels)."
    }

    public static let notCMYK = "Trap is for CMYK documents: convert this one first (Image ▸ Mode ▸ CMYK Color)."

    /// How dark an ink is on paper, C, M, Y, K. Cyan and magenta are equals, so neither goes under the other alone.
    static let dark: [Float] = [0.68, 0.68, 0.16, 1.7]

    /// Straight inks, C, M, Y, K interleaved (0 = none, 65535 = full), rows top first: the same, trapped by `n` px.
    static func spread(_ ink: [UInt16], _ w: Int, _ h: Int, by n: Int) -> [UInt16] {
        guard w > 0, h > 0, n > 0, ink.count == w * h * 4 else { return ink }
        var out = ink
        // the round neighbourhood, nearest first
        var ring: [(Int, Int)] = []
        for y in -n...n { for x in -n...n where (x, y) != (0, 0) && x * x + y * y <= n * n + n / 2 { ring.append((x, y)) } }
        ring.sort { $0.0 * $0.0 + $0.1 * $0.1 < $1.0 * $1.0 + $1.1 * $1.1 }
        var weight = [Float](repeating: 0, count: w * h)
        ink.withUnsafeBufferPointer { ink in weight.withUnsafeMutableBufferPointer { weight in out.withUnsafeMutableBufferPointer { out in
            let i = ink.baseAddress!, d = weight.baseAddress!, o = out.baseAddress!
            DocumentPixels.rows(h, width: w) { y in
                for p in (y * w)..<((y + 1) * w) {
                    d[p] = (Float(i[p * 4]) * dark[0] + Float(i[p * 4 + 1]) * dark[1] + Float(i[p * 4 + 2]) * dark[2] + Float(i[p * 4 + 3]) * dark[3]) / 65535
                }
            }
            DocumentPixels.rows(h, width: w) { y in
                for x in 0..<w {
                    let p = y * w + x, mine = d[p] + 0.004            // a rounding step apart is the same darkness
                    for (dx, dy) in ring {
                        let a = x + dx, b = y + dy
                        guard a >= 0, b >= 0, a < w, b < h else { continue }
                        let q = b * w + a
                        guard d[q] > 0, d[q] <= mine else { continue }
                        for c in 0..<4 where i[q * 4 + c] > o[p * 4 + c] { o[p * 4 + c] = i[q * 4 + c] }
                    }
                }
            }
        } } }
        return out
    }

    /// The document trapped: flattened onto white first, as the inks that print are the finished picture's.
    /// Gives back how many pixels got more ink.
    @discardableResult
    public func apply(to doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> Int {
        guard doc.canvas.colorSpace.isCMYK, !doc.canvas.isFlat else { throw DocExporter.Failure(Self.notCMYK) }
        guard let n = pixels(ppi: doc.canvas.ppi) else { throw DocExporter.Failure(problem(ppi: doc.canvas.ppi)!) }
        let w = doc.canvas.width, h = doc.canvas.height
        guard let ink = renderer.ink(doc).bitmap(bits: 16)?.cmyk(bits: 16, alpha: false, onWhite: true), ink.count == w * h * 4 else {
            throw DocExporter.Failure("The picture couldn't be read.")
        }
        let made = Self.spread(ink, w, h, by: n)
        var changed = 0
        for p in 0..<(w * h) where (0..<4).contains(where: { made[p * 4 + $0] != ink[p * 4 + $0] }) { changed += 1 }
        guard let b = InkBitmap.make(w, h, bits: doc.canvas.bitDepth == 16 ? 16 : 8, ink: { Int(made[$0 * 4 + $1]) }) else { throw DocExporter.Failure("The picture couldn't be made.") }
        var bg = DocumentLayerOps.bitmapLayer(asset: try renderer.package.addAsset(ink: b), name: DocumentFactory.backgroundName, canvas: doc.canvas)
        bg.isBackground = true
        doc.layers = [bg]; doc.dropStates()
        renderer.invalidate()
        return changed
    }
}
