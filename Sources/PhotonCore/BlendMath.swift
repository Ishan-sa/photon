import CoreGraphics
import Foundation

/// The blend formulas on the CPU, the same as the compositor's kernel (`DocKernels.blendRGB`), for
/// brush strokes painted in a mode into a paint layer's bitmap (`PaintRaster`).
public enum BlendMath {
    /// One separable channel: backdrop `b`, source `s`, both 0…1.
    public static func channel(_ b: Double, _ s: Double, _ m: BlendMode) -> Double {
        let b = min(max(b, 0), 1), s = min(max(s, 0), 1)
        func burn(_ b: Double, _ s: Double) -> Double { b >= 1 ? 1 : (s <= 0 ? 0 : 1 - min(1, (1 - b) / s)) }
        func dodge(_ b: Double, _ s: Double) -> Double { b <= 0 ? 0 : (s >= 1 ? 1 : min(1, b / (1 - s))) }
        func hard(_ b: Double, _ s: Double) -> Double { s <= 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s) }
        switch m {
        case .multiply: return b * s
        case .screen: return b + s - b * s
        case .overlay: return hard(s, b)
        case .softLight: return s <= 0.5 ? b - (1 - 2 * s) * b * (1 - b) : b + (2 * s - 1) * (b.squareRoot() - b)
        case .hardLight: return hard(b, s)
        case .colorDodge: return dodge(b, s)
        case .colorBurn: return burn(b, s)
        case .darken: return min(b, s)
        case .lighten: return max(b, s)
        case .difference: return abs(b - s)
        case .exclusion: return b + s - 2 * b * s
        case .linearBurn: return max(b + s - 1, 0)
        case .linearDodge: return min(b + s, 1)
        case .vividLight: return s <= 0.5 ? burn(b, 2 * s) : dodge(b, 2 * s - 1)
        case .linearLight: return min(max(b + 2 * s - 1, 0), 1)
        case .pinLight: return s <= 0.5 ? min(b, 2 * s) : max(b, 2 * s - 1)
        case .hardMix: return b + s >= 1 ? 1 : 0
        case .subtract: return max(b - s, 0)
        case .divide: return s <= 0 ? (b <= 0 ? 0 : 1) : min(1, b / s)
        default: return s
        }
    }

    /// B(Cb, Cs) for the modes `channel` covers plus Darker / Lighter Color (whole colours).
    public static func rgb(_ b: (Double, Double, Double), _ s: (Double, Double, Double), _ m: BlendMode) -> (Double, Double, Double) {
        switch m {
        case .darkerColor: return s.0 + s.1 + s.2 < b.0 + b.1 + b.2 ? s : b
        case .lighterColor: return s.0 + s.1 + s.2 > b.0 + b.1 + b.2 ? s : b
        default: return (channel(b.0, s.0, m), channel(b.1, s.1, m), channel(b.2, s.2, m))
        }
    }

    /// Dissolve's threshold for pixel (x, y): the kernel's hash, in [0, 1).
    public static func noise(_ x: Int, _ y: Int, seed: UInt32) -> Double {
        var h = UInt32(truncatingIfNeeded: x) &* 0x8da6b343 ^ UInt32(truncatingIfNeeded: y) &* 0xd8163841 ^ seed &* 0xcb1ab31f
        h ^= h >> 16; h = h &* 0x7feb352d; h ^= h >> 15; h = h &* 0x846ca68b; h ^= h >> 16
        return Double(h >> 8) / 16777216
    }

    /// Composites `src` (premultiplied RGBA8, `w`×`h`, rows top first) onto `dst` (the same layout,
    /// `dstW` wide, the source's top-left at column `x0`, row `y0`) in mode `m`:
    /// co = cs(1−ab) + cb(1−as) + as·ab·B(Cb, Cs). Dissolve shows whole source pixels where the
    /// coverage beats the pixel's threshold (pixel coordinates are the destination's).
    /// `src` (w×h, rows top first) blended onto `dst` at (x0, y0) (rows top first), both
    /// premultiplied working rasters (8-bit or half-float, `WorkingPixels`).
    static func composite(_ src: WorkingPixels, w: Int, h: Int, onto dst: WorkingPixels, x0: Int, y0: Int,
                          mode m: BlendMode, seed: UInt32, lab: Bool = false) {
        let clamp = !dst.half
        // every row on its own: on all cores when there are many
        nonisolated(unsafe) let src = src, dst = dst
        func rows(_ body: @Sendable (Int) -> Void) {
            if w * h < 65_536 { for r in 0..<h { body(r) } } else { DispatchQueue.concurrentPerform(iterations: h, execute: body) }
        }
        rows { r in
            for c in 0..<w {
                let sa = src.get(c, r, 3)
                guard sa > 0 else { continue }
                let s = (src.get(c, r, 0) / sa, src.get(c, r, 1) / sa, src.get(c, r, 2) / sa)
                let dx = x0 + c, dy = y0 + r
                if m == .dissolve {
                    guard noise(dx, dy, seed: seed) < sa else { continue }
                    dst.set(dx, dy, 0, clamp ? min(max(s.0, 0), 1) : s.0); dst.set(dx, dy, 1, clamp ? min(max(s.1, 0), 1) : s.1)
                    dst.set(dx, dy, 2, clamp ? min(max(s.2, 0), 1) : s.2); dst.set(dx, dy, 3, 1)
                    continue
                }
                let ab = dst.get(dx, dy, 3)
                let b = ab > 0 ? (dst.get(dx, dy, 0) / ab, dst.get(dx, dy, 1) / ab, dst.get(dx, dy, 2) / ab) : (0, 0, 0)
                let B = lab ? self.lab(b, s, m) : rgb(b, s, m)
                func out(_ cs: Double, _ cb: Double, _ bl: Double) -> Double {
                    let v = sa * (1 - ab) * cs + ab * (1 - sa) * cb + sa * ab * bl
                    return clamp ? min(max(v, 0), 1) : v
                }
                let ao = min(max(sa + ab * (1 - sa), 0), 1)
                dst.set(dx, dy, 0, out(s.0, b.0, B.0)); dst.set(dx, dy, 1, out(s.1, b.1, B.1)); dst.set(dx, dy, 2, out(s.2, b.2, B.2))
                dst.set(dx, dy, 3, ao)
            }
        }
    }
}
