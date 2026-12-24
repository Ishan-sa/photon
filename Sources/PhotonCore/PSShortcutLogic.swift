import CoreGraphics
import Foundation

// The pure parts of Photoshop mode's shortcuts (tested in PSShortcutLogicTests): layer stepping
// (⌥] ⌥[ ⌥. ⌥,), blend-mode cycling (⇧+ ⇧−), snapping (View ▸ Snap), and Image ▸ Auto Tone /
// Auto Contrast / Auto Color as Levels values.

public enum PSLayerNavigation {
    /// The Layers panel's rows, top to bottom: each layer, then (unless its group is folded) its
    /// children.
    public static func rows(_ doc: PhotonDocument) -> [UUID] {
        func walk(_ layers: [DocLayer]) -> [UUID] {
            layers.reversed().flatMap { l -> [UUID] in
                if case .group(let g) = l.content, !g.collapsed { return [l.id] + walk(g.children) }
                return [l.id]
            }
        }
        return walk(doc.layers)
    }

    /// ⌥] (up) / ⌥[ (down): the row above/below `active`, wrapping round as Photoshop does.
    public static func step(from active: UUID?, up: Bool, in doc: PhotonDocument) -> UUID? {
        let r = rows(doc)
        guard !r.isEmpty else { return nil }
        guard let a = active, let i = r.firstIndex(of: a) else { return up ? r.first : r.last }
        return r[(i + (up ? -1 : 1) + r.count) % r.count]
    }

    /// ⇧⌥] / ⇧⌥[: the selection with the next row up/down added (no wrap); the new row becomes active.
    public static func extend(_ selection: [UUID], active: UUID?, up: Bool, in doc: PhotonDocument) -> (selection: [UUID], active: UUID?) {
        let r = rows(doc)
        guard let a = active, let i = r.firstIndex(of: a) else { return (selection, active) }
        let j = i + (up ? -1 : 1)
        guard j >= 0, j < r.count else { return (selection, active) }
        var s = selection.filter { $0 != r[j] }
        s.append(r[j])
        return (s, r[j])
    }
}

public enum PSBlendCycle {
    /// Photoshop's blend-mode menu order (all 27 layer modes); nil = Pass Through (groups only, first).
    public static let order: [BlendMode] = BlendMode.menuGroups.flatMap { $0 }

    /// ⇧+ (+1) / ⇧− (−1) from `current` (nil = Pass Through), wrapping round.
    public static func next(_ current: BlendMode?, by step: Int, group: Bool) -> BlendMode? {
        let list: [BlendMode?] = (group ? [nil] : []) + order.map { Optional($0) }
        let i = list.firstIndex { $0 == current } ?? (group ? 0 : 0)
        return list[((i + step) % list.count + list.count) % list.count]
    }
}

public enum PSSnapMath {
    /// `v` moved onto the nearest candidate within `threshold`, else unchanged.
    public static func snap(_ v: Double, to candidates: [Double], threshold: Double) -> Double {
        guard let best = candidates.min(by: { abs($0 - v) < abs($1 - v) }), abs(best - v) <= threshold else { return v }
        return best
    }

    /// A drag of a box by `d`, adjusted so its nearest edge or centre lands on a candidate.
    public static func snapDelta(_ d: CGPoint, box: CGRect, xs: [Double], ys: [Double], threshold: Double) -> CGPoint {
        func axis(_ delta: Double, _ points: [Double], _ cands: [Double]) -> Double {
            var best: (dist: Double, adj: Double)?
            for p in points {
                let moved = p + delta
                for c in cands where abs(c - moved) <= threshold && abs(c - moved) < (best?.dist ?? .infinity) {
                    best = (abs(c - moved), c - moved)
                }
            }
            return delta + (best?.adj ?? 0)
        }
        let b = box.standardized
        return CGPoint(x: axis(Double(d.x), [b.minX, b.midX, b.maxX].map(Double.init), xs),
                       y: axis(Double(d.y), [b.minY, b.midY, b.maxY].map(Double.init), ys))
    }
}

/// Image ▸ Auto Tone / Auto Contrast / Auto Color, as a Levels adjustment computed from 256-bin
/// histograms of the composite.
public enum PSAutoLevels {
    public enum Kind: String, Sendable { case tone, contrast, color }

    public struct Histograms: Sendable {
        public var red: [Int], green: [Int], blue: [Int]
        /// A CMYK document's fourth channel (red, green and blue are Cyan, Magenta and Yellow).
        public var black: [Int]?
        public init(red: [Int], green: [Int], blue: [Int]) { self.red = red; self.green = green; self.blue = blue }

        /// From RGBA8 pixels.
        public init(rgba: [UInt8]) {
            var r = [Int](repeating: 0, count: 256), g = r, b = r
            var i = 0
            while i + 3 < rgba.count {
                if rgba[i + 3] > 0 { r[Int(rgba[i])] += 1; g[Int(rgba[i + 1])] += 1; b[Int(rgba[i + 2])] += 1 }
                i += 4
            }
            red = r; green = g; blue = b
        }
    }

    /// Photoshop's default clipping for the auto commands: 0.1% at each end.
    public static let clip = 0.001

    /// The darkest/brightest levels left after clipping `clip` of the pixels at each end.
    public static func range(_ h: [Int], clip: Double = clip) -> (low: Int, high: Int) {
        let total = h.reduce(0, +)
        guard total > 0 else { return (0, 255) }
        let cut = Double(total) * clip
        var acc = 0, low = 0, high = 255
        for i in 0..<256 { acc += h[i]; if Double(acc) > cut { low = i; break } }
        acc = 0
        for i in stride(from: 255, through: 0, by: -1) { acc += h[i]; if Double(acc) > cut { high = i; break } }
        if high <= low { return (0, 255) }
        return (low, high)
    }

    /// `gray`: a Grayscale document's one channel, whose Auto Tone and Auto Contrast are the same.
    public static func levels(_ kind: Kind, _ h: Histograms, gray: Bool = false) -> Levels {
        var l = Levels()
        let kind = gray ? .contrast : kind
        switch kind {
        case .contrast:
            // one black and one white point for all channels: hue stays put
            let rs = [range(h.red), range(h.green), range(h.blue)] + (h.black.map { [range($0)] } ?? [])
            l.rgb.inBlack = Double(rs.map(\.low).min()!)
            l.rgb.inWhite = Double(rs.map(\.high).max()!)
        case .tone, .color:
            func stretch(_ c: [Int]) -> LevelsChannel {
                var ch = LevelsChannel()
                let r = range(c)
                ch.inBlack = Double(r.low); ch.inWhite = Double(r.high)
                return ch
            }
            l.red = stretch(h.red); l.green = stretch(h.green); l.blue = stretch(h.blue)
            l.black = h.black.map(stretch)
            if kind == .color {
                // snap neutral midtones: each channel's stretched mean moves to the three channels' average
                let means = [(h.red, l.red), (h.green, l.green), (h.blue, l.blue)].map { stretchedMean($0.0, $0.1) }
                let target = means.reduce(0, +) / 3
                func gamma(_ m: Double) -> Double {
                    guard m > 0.02, m < 0.98, target > 0.02, target < 0.98 else { return 1 }
                    return min(max(log(m) / log(target), 0.5), 2)   // out = in^(1/γ): γ = log(m)/log(t)
                }
                l.red.gamma = gamma(means[0]); l.green.gamma = gamma(means[1]); l.blue.gamma = gamma(means[2])
            }
        }
        return l
    }

    /// Mean of a channel after its black/white points, 0…1.
    static func stretchedMean(_ h: [Int], _ ch: LevelsChannel) -> Double {
        let total = h.reduce(0, +)
        guard total > 0, ch.inWhite > ch.inBlack else { return 0.5 }
        var sum = 0.0
        for i in 0..<256 where h[i] > 0 {
            let v = min(max((Double(i) - ch.inBlack) / (ch.inWhite - ch.inBlack), 0), 1)
            sum += v * Double(h[i])
        }
        return sum / Double(total)
    }
}
