import Foundation

// Layer ▸ Matting: cleaning the edge of a cut-out, whose half-transparent pixels still hold some of
// the old background. Transparency never changes, only colours.

public enum Matting: Equatable, Sendable {
    /// Edge pixels fade to the nearest solid colour, by `amount` (0…1).
    case decontaminate(Double)
    /// Half-transparent pixels, and solid ones within `width` px of them, take the colour further in.
    case defringe(Double)
    /// The pixels were smoothed against black, or white: that colour is taken back out.
    case removeBlackMatte, removeWhiteMatte

    public static let widths: ClosedRange<Double> = 1...200

    public var label: String {
        switch self {
        case .decontaminate: "Color Decontaminate"
        case .defringe: "Defringe"
        case .removeBlackMatte: "Remove Black Matte"
        case .removeWhiteMatte: "Remove White Matte"
        }
    }

    /// How much counts as solid: 254.5 of 255.
    private static let solid: Float = 0.998

    func apply(to p: PixelAdjust.Pixels) -> PixelAdjust.Pixels {
        var out = p
        switch self {
        case .removeBlackMatte, .removeWhiteMatte:
            // what's there = colour × alpha + matte × (1 − alpha), in the numbers it was mixed in
            let matte: Float = self == .removeWhiteMatte ? 1 : 0
            for i in 0..<p.count {
                let a = p.px[i * 4 + 3]
                guard a > 0, a < 1 else { continue }
                for c in 0..<3 {
                    let v = (PixelAdjust.encode(p.px[i * 4 + c]) - matte * (1 - a)) / a
                    out.px[i * 4 + c] = PixelAdjust.decode(min(max(v, 0), 1))
                }
            }
        case .decontaminate(let amount):
            let k = Float(min(max(amount, 0), 1))
            guard k > 0 else { return p }
            let from = Self.nearest(p.width, p.height) { p.px[$0 * 4 + 3] >= Self.solid }.site
            Self.recolour(&out, from: from, by: k) { p.px[$0 * 4 + 3] < Self.solid }
        case .defringe(let width):
            let r = Float(min(max(width, Self.widths.lowerBound), Self.widths.upperBound))
            let edge = Self.nearest(p.width, p.height) { p.px[$0 * 4 + 3] < Self.solid }.distance
            var inner = Self.nearest(p.width, p.height) { edge[$0] > r }.site
            // nothing is that far in: the solid pixels there are
            if inner.allSatisfy({ $0 < 0 }) { inner = Self.nearest(p.width, p.height) { p.px[$0 * 4 + 3] >= Self.solid }.site }
            Self.recolour(&out, from: inner, by: 1) { edge[$0] <= r }
        }
        return out
    }

    /// The visible pixels `which` names take the colour of their nearest site, by `k`.
    private static func recolour(_ p: inout PixelAdjust.Pixels, from site: [Int32], by k: Float, _ which: (Int) -> Bool) {
        let was = p.px
        for i in 0..<p.count where was[i * 4 + 3] > 0 && site[i] >= 0 && which(i) {
            let s = Int(site[i])
            for c in 0..<3 {
                let v = was[i * 4 + c], to = was[s * 4 + c]
                p.px[i * 4 + c] = k >= 1 ? to : PixelAdjust.decode(PixelAdjust.encode(v) + (PixelAdjust.encode(to) - PixelAdjust.encode(v)) * k)
            }
        }
    }

    /// For every pixel, the nearest one that `isSite` (−1: there is none) and how far away it is, px.
    static func nearest(_ w: Int, _ h: Int, _ isSite: (Int) -> Bool) -> (site: [Int32], distance: [Float]) {
        var site = [Int32](repeating: -1, count: w * h), dist = [Float](repeating: .infinity, count: w * h)
        // each column: the nearest site above or below
        for i in 0..<(w * h) { site[i] = isSite(i) ? Int32(i) : i >= w ? site[i - w] : -1 }
        for i in stride(from: w * (h - 1) - 1, through: 0, by: -1) {
            let below = site[i + w]
            guard below >= 0 else { continue }
            let y = i / w
            if site[i] < 0 || Int(below) / w - y < y - Int(site[i]) / w { site[i] = below }
        }
        // then along each row, the lowest of the parabolas over its columns
        site.withUnsafeMutableBufferPointer { site in
            dist.withUnsafeMutableBufferPointer { dist in
                nonisolated(unsafe) let site = site, dist = dist
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    let row = y * w
                    var cols: [Int] = [], sites: [Int32] = [], starts: [Float] = []
                    func height(_ s: Int32) -> Float { let d = Float(Int(s) / w - y); return d * d }
                    for x in 0..<w where site[row + x] >= 0 {
                        let s = site[row + x], f = height(s)
                        var from = -Float.infinity
                        while let q = cols.last {
                            let g = height(sites[sites.count - 1])
                            from = ((f + Float(x * x)) - (g + Float(q * q))) / Float(2 * (x - q))
                            if from > starts[starts.count - 1] { break }
                            cols.removeLast(); sites.removeLast(); starts.removeLast()
                            from = -.infinity
                        }
                        cols.append(x); sites.append(s); starts.append(from)
                    }
                    guard !cols.isEmpty else { return }
                    var k = 0
                    for x in 0..<w {
                        while k + 1 < cols.count, starts[k + 1] < Float(x) { k += 1 }
                        let dx = Float(x - cols[k])
                        dist[row + x] = (dx * dx + height(sites[k])).squareRoot()
                        site[row + x] = sites[k]
                    }
                }
            }
        }
        return (site, dist)
    }
}
