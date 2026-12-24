import CoreGraphics
import CoreImage
import Foundation
import simd

// Vanishing Point's pixels: pictures as half floats in the document's own numbers, and laying one thing
// (a piece of the picture, a pasted one, a colour) on planes. For each pixel of the canvas: which plane it
// is on, where on the flat sheet, what's there.

/// How what is laid takes to what's around it (the Heal menu).
public enum PlaneHeal: String, CaseIterable, Codable, Sendable {
    /// As it is; the light around it, its own colour; or light, colour and shading, keeping only its texture.
    case off, luminance, on
    public var label: String { self == .off ? "Off" : self == .luminance ? "Luminance" : "On" }
}

typealias PlanePixel = SIMD4<Float16>

/// A block of premultiplied pixels, rows top first, whose first is at (x, y) of its picture.
struct PlanePatch {
    var x = 0, y = 0, width: Int, height: Int
    var px: [PlanePixel]
    /// Which pixels of the canvas had been changed (for what's put back under a floating piece).
    var touched: [UInt8] = []
    /// A CMYK or Lab document's numbers for the same pixels: its planes, laid along with the look.
    var inks: [PlanePatch] = []

    var box: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    /// `rect` of a picture in Core Image (y up, `height` tall), given y down.
    init(_ img: CIImage, rect: CGRect, height H: CGFloat, format: DocPixelFormat) {
        x = Int(rect.minX); y = Int(rect.minY); width = max(1, Int(rect.width)); height = max(1, Int(rect.height))
        px = [PlanePixel](repeating: .zero, count: width * height)
        let b = CGRect(x: rect.minX, y: H - rect.maxY, width: CGFloat(width), height: CGFloat(height)), row = width * 8
        px.withUnsafeMutableBytes {
            CAImage.context.render(img, toBitmap: $0.baseAddress!, rowBytes: row, bounds: b, format: .RGBAh, colorSpace: format.space.cgSpace)
        }
        if let profile = format.space.ink {
            let own = img.ink(as: profile)
            for plane in profile.isLab ? [own.cmy] : [own.cmy, own.k] {
                var p = PlanePatch(x: x, y: y, width: width, height: height, px: [PlanePixel](repeating: .zero, count: width * height))
                p.px.withUnsafeMutableBytes { CAImage.context.render(plane, toBitmap: $0.baseAddress!, rowBytes: row, bounds: b, format: .RGBAh, colorSpace: nil) }
                inks.append(p)
            }
        }
    }

    init(x: Int, y: Int, width: Int, height: Int, px: [PlanePixel], touched: [UInt8] = []) {
        self.x = x; self.y = y; self.width = width; self.height = height; self.px = px; self.touched = touched
    }

    func cropped(_ r: CGRect) -> PlanePatch {
        let x0 = Int(r.minX), y0 = Int(r.minY), w = Int(r.width), h = Int(r.height)
        var out = [PlanePixel](); out.reserveCapacity(w * h)
        var t = [UInt8](); if !touched.isEmpty { t.reserveCapacity(w * h) }
        for row in y0..<(y0 + h) {
            let i = (row - y) * width + x0 - x
            out.append(contentsOf: px[i..<(i + w)])
            if !touched.isEmpty { t.append(contentsOf: touched[i..<(i + w)]) }
        }
        var p = PlanePatch(x: x0, y: y0, width: w, height: h, px: out, touched: t)
        p.inks = inks.map { $0.cropped(r) }
        return p
    }

    mutating func paste(_ p: PlanePatch) {
        for row in 0..<p.height {
            let d = (p.y + row - y) * width + p.x - x, s = row * p.width
            px.replaceSubrange(d..<(d + p.width), with: p.px[s..<(s + p.width)])
            if !touched.isEmpty, !p.touched.isEmpty { touched.replaceSubrange(d..<(d + p.width), with: p.touched[s..<(s + p.width)]) }
        }
        for i in inks.indices where i < p.inks.count { inks[i].paste(p.inks[i]) }
    }
}

/// A picture read at places between its pixels.
struct PlaneSampler {
    let px: UnsafePointer<PlanePixel>, x: Int, y: Int, w: Int, h: Int
    /// Off the picture: its edge carried on, not clear.
    var carries = false

    @inline(__always) func off(_ fx: Double, _ fy: Double) -> Bool { !carries && !(fx > -0.5 && fy > -0.5 && fx < Double(w) + 0.5 && fy < Double(h) + 0.5) }

    @inline(__always) func get(_ i: Int, _ j: Int) -> SIMD4<Float> { SIMD4<Float>(px[min(max(j, 0), h - 1) * w + min(max(i, 0), w - 1)]) }

    /// `p`: pixels, their centres at .5. Clear off the picture.
    @inline(__always) func smooth(_ p: SIMD2<Double>) -> SIMD4<Float> {
        let fx = p.x - Double(x), fy = p.y - Double(y)
        if off(fx, fy) { return .zero }
        let gx = fx - 0.5, gy = fy - 0.5, ix = Int(gx.rounded(.down)), iy = Int(gy.rounded(.down))
        let tx = Float(gx - Double(ix)), ty = Float(gy - Double(iy))
        let a = get(ix, iy), b = get(ix + 1, iy), c = get(ix, iy + 1), d = get(ix + 1, iy + 1)
        return simd_mix(simd_mix(a, b, .init(repeating: tx)), simd_mix(c, d, .init(repeating: tx)), .init(repeating: ty))
    }

    /// The same, crisper (Catmull-Rom, kept within the four pixels around so nothing rings).
    @inline(__always) func crisp(_ p: SIMD2<Double>) -> SIMD4<Float> {
        let fx = p.x - Double(x), fy = p.y - Double(y)
        if off(fx, fy) { return .zero }
        let gx = fx - 0.5, gy = fy - 0.5, ix = Int(gx.rounded(.down)), iy = Int(gy.rounded(.down))
        let tx = Float(gx - Double(ix)), ty = Float(gy - Double(iy))
        if tx < 0.001, ty < 0.001 { return get(ix, iy) }
        @inline(__always) func k(_ t: Float) -> SIMD4<Float> {
            let t2 = t * t, t3 = t2 * t
            return SIMD4(-0.5 * t + t2 - 0.5 * t3, 1 - 2.5 * t2 + 1.5 * t3, 0.5 * t + 2 * t2 - 1.5 * t3, -0.5 * t2 + 0.5 * t3)
        }
        let kx = k(tx), ky = k(ty)
        var s = SIMD4<Float>.zero
        for j in 0..<4 {
            let r = get(ix - 1, iy + j - 1) * kx.x + get(ix, iy + j - 1) * kx.y + get(ix + 1, iy + j - 1) * kx.z + get(ix + 2, iy + j - 1) * kx.w
            s += r * ky[j]
        }
        let a = get(ix, iy), b = get(ix + 1, iy), c = get(ix, iy + 1), d = get(ix + 1, iy + 1)
        return simd_clamp(s, simd_min(simd_min(a, b), simd_min(c, d)), simd_max(simd_max(a, b), simd_max(c, d)))
    }
}

/// A set's planes with their matrices ready for a pixel loop.
struct PlaneFaces {
    struct K {
        var r0: SIMD3<Double>, r1: SIMD3<Double>, r2: SIMD3<Double>          // canvas → own
        var t0: SIMD3<Double>, t1: SIMD3<Double>, t2: SIMD3<Double>          // flat → canvas
        var p: SIMD2<Double>, u: SIMD2<Double>, v: SIMD2<Double>, w: Double, h: Double
    }
    var k: [K]

    init(_ set: PerspectiveSet) {
        k = set.faces.map { f in
            // signs so that what's in front of the camera has a positive third number
            var a = f.fromCanvas.m, b = (f.toCanvas * f.flatToLocal).m
            let mid = f.toCanvas.apply(f.width / 2, f.height / 2)
            if a[6] * mid.x + a[7] * mid.y + a[8] < 0 { a = a.map { -$0 } }
            let c = f.flat(SIMD2(f.width / 2, f.height / 2))
            if b[6] * c.x + b[7] * c.y + b[8] < 0 { b = b.map { -$0 } }
            return K(r0: SIMD3(a[0], a[1], a[2]), r1: SIMD3(a[3], a[4], a[5]), r2: SIMD3(a[6], a[7], a[8]),
                     t0: SIMD3(b[0], b[1], b[2]), t1: SIMD3(b[3], b[4], b[5]), t2: SIMD3(b[6], b[7], b[8]), p: f.p, u: f.u, v: f.v, w: f.width, h: f.height)
        }
    }

    /// Where a canvas point is on the flat sheet, and how the sheet runs there per canvas px.
    struct Spot { var w: SIMD2<Double>, dx: SIMD2<Double>, dy: SIMD2<Double>, px: Double, share: Float }

    @inline(__always) static func own(_ f: K, _ q: SIMD3<Double>) -> (l: SIMD2<Double>, z: Double) {
        let z = simd_dot(f.r2, q)
        return (SIMD2(simd_dot(f.r0, q), simd_dot(f.r1, q)) / z, z)
    }
    @inline(__always) static func inside(_ f: K, _ l: SIMD2<Double>) -> Double { min(min(l.x, f.w - l.x), min(l.y, f.h - l.y)) }

    /// `only`: that plane alone. `home`: the plane that carries on past the edges (nil: nothing past them).
    @inline(__always) func spot(_ x: Double, _ y: Double, only: Int, home: Int) -> Spot? {
        k.withUnsafeBufferPointer { k in
            let q = SIMD3(x, y, 1)
            var hit = -1, near = -1, l = SIMD2<Double>.zero, z = 0.0, edge = false
            for i in stride(from: k.count - 1, through: 0, by: -1) where only < 0 || only == i {
                let (a, b) = Self.own(k[i], q)
                guard b > 0 else { continue }
                let d = Self.inside(k[i], a)
                // about a canvas px, in the plane's own units
                let s = max(abs(k[i].r0.x - a.x * k[i].r2.x) + abs(k[i].r0.y - a.x * k[i].r2.y), abs(k[i].r1.x - a.y * k[i].r2.x) + abs(k[i].r1.y - a.y * k[i].r2.y)) / b
                if d >= 0 {
                    hit = i; l = a; z = b; edge = d < s
                    break
                }
                if near < 0, d > -s { near = i; l = a; z = b }
            }
            var share: Float = 1
            if home >= 0 {
                if hit < 0 {
                    hit = home
                    (l, z) = Self.own(k[home], q)
                    guard z > 1e-9 else { return nil }
                }
            } else if hit < 0 || edge {
                if hit < 0 { hit = near }
                guard hit >= 0 else { return nil }
                var n = 0
                for j in 0..<4 { for i in 0..<4 {
                    let c = SIMD3(x + (Double(i) - 1.5) / 4, y + (Double(j) - 1.5) / 4, 1)
                    for f in k.indices where only < 0 || only == f {
                        let (a, b) = Self.own(k[f], c)
                        if b > 0, Self.inside(k[f], a) >= 0 { n += 1; break }
                    }
                } }
                guard n > 0 else { return nil }
                share = Float(n) / 16
            }
            let f = k[hit]
            let ax = SIMD2(f.r0.x - l.x * f.r2.x, f.r1.x - l.y * f.r2.x) / z, ay = SIMD2(f.r0.y - l.x * f.r2.y, f.r1.y - l.y * f.r2.y) / z
            let dx = ax.x * f.u + ax.y * f.v, dy = ay.x * f.u + ay.y * f.v
            return Spot(w: f.p + l.x * f.u + l.y * f.v, dx: dx, dy: dy, px: max(simd_length(dx), simd_length(dy)), share: share)
        }
    }

    /// The plane a flat point is on, or the nearest.
    @inline(__always) func face(_ w: SIMD2<Double>) -> Int {
        k.withUnsafeBufferPointer { k in
            guard k.count > 1 else { return 0 }
            var best = 0, far = Double.infinity
            for i in stride(from: k.count - 1, through: 0, by: -1) {
                let d = w - k[i].p, l = SIMD2(simd_dot(d, k[i].u), simd_dot(d, k[i].v)), o = -Self.inside(k[i], l)
                if o <= 0 { return i }
                if o < far { far = o; best = i }
            }
            return best
        }
    }

    @inline(__always) func canvas(_ w: SIMD2<Double>, on i: Int) -> SIMD2<Double>? {
        k.withUnsafeBufferPointer { k in
            let q = SIMD3(w.x, w.y, 1), z = simd_dot(k[i].t2, q)
            return z > 1e-9 ? SIMD2(simd_dot(k[i].t0, q), simd_dot(k[i].t1, q)) / z : nil
        }
    }
}

/// What is laid: a picture seen through planes of its own, or a colour.
struct PlaneInk {
    var picture: PlaneSampler?
    var faces: PlaneFaces?
    /// Flat where it's laid → flat where it's from.
    var map = CGAffineTransform.identity
    var color = SIMD4<Float>.zero

    @inline(__always) func at(_ s: PlaneFaces.Spot) -> SIMD4<Float> {
        guard let picture, let faces else { return color }
        let c = SIMD2(Double(map.a), Double(map.b)), d = SIMD2(Double(map.c), Double(map.d)), t = SIMD2(Double(map.tx), Double(map.ty))
        @inline(__always) func from(_ w: SIMD2<Double>) -> SIMD2<Double> { w.x * c + w.y * d + t }
        let w = from(s.w), i = faces.face(w)
        guard let p = faces.canvas(w, on: i) else { return .zero }
        let dx = s.dx.x * c + s.dx.y * d, dy = s.dy.x * c + s.dy.y * d
        guard let px = faces.canvas(w + dx, on: i), let py = faces.canvas(w + dy, on: i) else { return .zero }
        let nx = min(max(Int((simd_length(px - p) - 0.25).rounded(.up)), 1), 8), ny = min(max(Int((simd_length(py - p) - 0.25).rounded(.up)), 1), 8)
        if nx == 1, ny == 1 { return picture.crisp(p) }
        // seen smaller than it is there: the mean of what falls in the pixel
        var sum = SIMD4<Float>.zero
        for j in 0..<ny { for k in 0..<nx {
            let ox = (Double(k) + 0.5) / Double(nx) - 0.5, oy = (Double(j) + 0.5) / Double(ny) - 0.5
            let q: SIMD2<Double> = w + dx * ox + dy * oy
            if let r = faces.canvas(q, on: faces.face(q)) { sum += picture.smooth(r) }
        } }
        return sum / Float(nx * ny)
    }
}

/// The colour change that makes what's laid run into what is round it.
enum PlaneBlend {
    /// `patch` over `base` (premultiplied, `w`×`h`) where `inside`; `known`: where the patch reaches past it. Per pixel, what to add.
    static func correction(patch: [SIMD4<Float>], base: [SIMD4<Float>], inside: [Bool], known: [Bool], w: Int, h: Int, luminance: Bool) -> [SIMD4<Float>]? {
        let s = max(1, Int((Double(max(w, h)) / 320).rounded(.up))), cw = (w + s - 1) / s, ch = (h + s - 1) / s
        var diff = [Float](repeating: 0, count: cw * ch * 3), n = [Float](repeating: 0, count: cw * ch), unknown = [Bool](repeating: false, count: cw * ch)
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x, c = (y / s) * cw + x / s
            if inside[i] { unknown[c] = true; continue }
            guard known[i], base[i].w > 0.5, patch[i].w > 0.5,
                  (x > 0 && inside[i - 1]) || (x < w - 1 && inside[i + 1]) || (y > 0 && inside[i - w]) || (y < h - 1 && inside[i + w]) else { continue }
            var d = base[i] / base[i].w - patch[i] / patch[i].w
            if luminance { d = SIMD4(repeating: d.x * 0.299 + d.y * 0.587 + d.z * 0.114) }
            diff[c * 3] += d.x; diff[c * 3 + 1] += d.y; diff[c * 3 + 2] += d.z; n[c] += 1
        } }
        guard n.contains(where: { $0 > 0 }) else { return nil }
        for c in n.indices where n[c] > 0 { for k in 0..<3 { diff[c * 3 + k] /= n[c] }; unknown[c] = false }
        let f = CABlend.harmonic(diff, unknown: unknown, known: n.map { $0 > 0 }, width: cw, height: ch)
        var out = [SIMD4<Float>](repeating: .zero, count: w * h)
        out.withUnsafeMutableBufferPointer { out in
            let o = SendablePointer(out.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let gy = (Float(y) + 0.5) / Float(s) - 0.5, y0 = Int(gy.rounded(.down)), ty = gy - Float(y0)
                for x in 0..<w where inside[y * w + x] {
                    let gx = (Float(x) + 0.5) / Float(s) - 0.5, x0 = Int(gx.rounded(.down)), tx = gx - Float(x0)
                    var sum = SIMD4<Float>.zero, total: Float = 0
                    for (cx, cy, k) in [(x0, y0, (1 - tx) * (1 - ty)), (x0 + 1, y0, tx * (1 - ty)), (x0, y0 + 1, (1 - tx) * ty), (x0 + 1, y0 + 1, tx * ty)] {
                        guard cx >= 0, cy >= 0, cx < cw, cy < ch else { continue }
                        let c = cy * cw + cx
                        guard unknown[c] || n[c] > 0 else { continue }
                        sum += SIMD4(f[c * 3], f[c * 3 + 1], f[c * 3 + 2], 0) * k; total += k
                    }
                    if total > 0 { o.p[y * w + x] = sum / total }
                }
            }
        }
        return out
    }
}

extension SIMD2 where Scalar == Double {
    init(_ p: CGPoint) { self.init(Double(p.x), Double(p.y)) }
}

/// A pointer handed to a parallel loop whose turns write different rows.
struct SendablePointer<T>: @unchecked Sendable {
    let p: UnsafeMutablePointer<T>
    init(_ p: UnsafeMutablePointer<T>) { self.p = p }
}
