import CoreGraphics
import Foundation
@testable import PhotonCore

/// A furnished room drawn as a camera held a known way would see it, to check Upright against the
/// truth: walls a few grey levels apart, doors, windows, pictures, skirting and floorboards; and what
/// Upright should ignore: furniture at odd angles, a leaning lamp, a staircase with its rail, a plant.
struct SyntheticRoom {
    /// Degrees: pitch (positive: the camera looks up), roll (positive: clockwise), yaw to the back wall.
    var pitch = 0.0, roll = 0.0, yaw = 0.0
    var focal35 = 20.0
    var width = 1400, height = 933
    var seed: UInt64 = 1
    var clutter = true
    /// Doors, windows, pictures and boards; without them only the corners of the walls are left.
    var details = true
    /// Grey levels between one wall and the next.
    var wallStep = 7.0
    var noise = 1.5
    /// How far off centre the camera stands, in metres.
    var standing = SIMD2(0.4, 1.8)

    var focal: Double { focal35 / 43.267 * hypot(Double(width), Double(height)) }

    /// World (x right, y down, z ahead, metres) → camera axes.
    var rotation: [SIMD3<Double>] {
        func mul(_ a: [SIMD3<Double>], _ b: [SIMD3<Double>]) -> [SIMD3<Double>] {
            a.map { r in SIMD3(r.x * b[0].x + r.y * b[1].x + r.z * b[2].x, r.x * b[0].y + r.y * b[1].y + r.z * b[2].y, r.x * b[0].z + r.y * b[1].z + r.z * b[2].z) }
        }
        let d = Double.pi / 180, p = pitch * d, r = roll * d, y = yaw * d
        let Ry = [SIMD3(cos(y), 0, -sin(y)), SIMD3(0.0, 1, 0), SIMD3(sin(y), 0, cos(y))]
        let Rx = [SIMD3(1.0, 0, 0), SIMD3(0, cos(p), sin(p)), SIMD3(0, -sin(p), cos(p))]
        let Rz = [SIMD3(cos(r), sin(r), 0), SIMD3(-sin(r), cos(r), 0), SIMD3(0.0, 0, 1)]
        return mul(Rz, mul(Rx, Ry))
    }

    /// Where plumb lines point, in the camera's axes.
    var down: SIMD3<Double> { let R = rotation; return SIMD3(R[0].y, R[1].y, R[2].y) }
    /// Along the back wall.
    var along: SIMD3<Double> { let R = rotation; return SIMD3(R[0].x, R[1].x, R[2].x) }

    /// Degrees plumb lines still lean after a correction, at the worst of nine places in the photo.
    func leaning(_ m: Matrix3, _ v: SIMD3<Double>? = nil, level: Bool = false) -> Double {
        let W = Double(width), H = Double(height), h = max(W, H) / 2, f = focal, d = v ?? down
        var worst = 0.0
        for i in -1...1 {
            for j in -1...1 {
                let x = Double(i) * W * 0.4, y = Double(j) * H * 0.4
                // a short step along the line through this point towards where such lines meet
                let dx = d.x - x / f * d.z, dy = d.y - y / f * d.z, l = hypot(dx, dy)
                let a = m.apply(x / h, y / h), b = m.apply((x + dx / l) / h, (y + dy / l) / h)
                var t = level ? atan2(b.y - a.y, b.x - a.x) : atan2(b.x - a.x, b.y - a.y)
                t = abs(t) * 180 / .pi
                worst = max(worst, min(t, 180 - t))
            }
        }
        return worst
    }

    struct RNG { var s: UInt64; mutating func next() -> Double { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Double(s % 1_000_003) / 1_000_003 } }

    func grey() -> [Float] {
        let img = draw()
        var px = [UInt8](repeating: 0, count: width * height)
        let ctx = CGContext(data: &px, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
        return px.map(Float.init)
    }

    /// Without a photo: what `Upright.scene` finds in the picture.
    func scene(knownFocal: Bool = true) -> Upright.Scene {
        Upright.Scene(segments: LineDetector.edges(grey: grey(), width: width, height: height), width: Double(width), height: Double(height), focal: knownFocal ? focal : nil)
    }

    func draw() -> CGImage {
        var r = RNG(s: seed &* 0x9E37_79B9_7F4A_7C15 | 1)
        for _ in 0..<8 { _ = r.next() }
        let R = rotation, f = focal, W = Double(width), H = Double(height)
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        // the room: 6 m wide, 2.7 m high, the back wall 5 m from the far end; the camera at 1.4 m
        let left = -3.0, right = 3.0, top = -1.3, floor = 1.4, back = 5 - standing.y, front = -3.0
        let cx = standing.x
        func cam(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let q = SIMD3(p.x - cx, p.y, p.z)
            return SIMD3(R[0].x * q.x + R[0].y * q.y + R[0].z * q.z, R[1].x * q.x + R[1].y * q.y + R[1].z * q.z, R[2].x * q.x + R[2].y * q.y + R[2].z * q.z)
        }
        func fill(_ pts: [SIMD3<Double>], _ g: Double, tint: Double = 0) {
            var poly = pts.map(cam)
            // the part behind the camera is cut off
            var kept: [SIMD3<Double>] = []
            for i in poly.indices {
                let a = poly[i], b = poly[(i + 1) % poly.count]
                if a.z > 0.05 { kept.append(a) }
                if (a.z > 0.05) != (b.z > 0.05) { kept.append(a + (b - a) * ((0.05 - a.z) / (b.z - a.z))) }
            }
            poly = kept
            guard poly.count > 2 else { return }
            ctx.setFillColor(CGColor(red: min(1, (g + tint) / 255), green: g / 255, blue: max(0, (g - tint) / 255), alpha: 1))
            ctx.beginPath()
            ctx.addLines(between: poly.map { CGPoint(x: W / 2 + $0.x / $0.z * f, y: H / 2 + $0.y / $0.z * f) })
            ctx.closePath(); ctx.fillPath()
        }
        let base = 205 + r.next() * 25
        // ceiling, floor, walls
        fill([.init(left, top, front), .init(right, top, front), .init(right, top, back), .init(left, top, back)], base + wallStep * 1.6)
        fill([.init(left, floor, front), .init(right, floor, front), .init(right, floor, back), .init(left, floor, back)], 130, tint: 25)
        if details {
            var x = left
            while x < right { fill([.init(x, floor, front), .init(x + 0.012, floor, front), .init(x + 0.012, floor, back), .init(x, floor, back)], 105, tint: 20); x += 0.18 + r.next() * 0.04 }
        }
        func wall(_ side: Int, _ a: Double, _ b: Double, _ t: Double, _ u: Double, _ g: Double, tint: Double = 0) {
            // side 0: the back wall (a…b along x), −1 / 1: left / right (a…b along z)
            if side == 0 { fill([.init(a, t, back), .init(b, t, back), .init(b, u, back), .init(a, u, back)], g, tint: tint) }
            else { let x = side < 0 ? left : right; fill([.init(x, t, a), .init(x, t, b), .init(x, u, b), .init(x, u, a)], g, tint: tint) }
        }
        wall(-1, front, back, top, floor, base - wallStep)
        wall(1, front, back, top, floor, base + wallStep * 0.5)
        wall(0, left, right, top, floor, base - wallStep * 0.4)
        if details {
            for (s, a, b) in [(0, left, right), (-1, front, back), (1, front, back)] { wall(s, a, b, floor - 0.1, floor, base + 18) }
            // a door in the back wall, a window in each side wall, pictures
            func framed(_ s: Int, _ a: Double, _ b: Double, _ t: Double, _ u: Double, _ inside: Double) {
                wall(s, a - 0.07, b + 0.07, t - 0.07, u, base + 20); wall(s, a, b, t, u, inside)
            }
            let d = left + 0.6 + r.next() * 2.5
            framed(0, d, d + 0.85, -0.65, floor, base - 30)
            wall(0, d + 0.75, d + 0.78, 0.3, 0.42, 60)
            for s in [-1, 1] {
                let z = 0.8 + r.next() * 0.9
                framed(s, z, z + 1.2, -0.8, 0.5, 250)
                wall(s, z + 0.58, z + 0.62, -0.8, 0.5, base + 10)
            }
            let p = 0.4 + r.next() * 1.2
            wall(0, p, p + 0.7, -0.6, 0.1, 40); wall(0, p + 0.05, p + 0.65, -0.55, 0.05, 150, tint: 30)
        }
        if clutter {
            /// A box standing on the floor, turned by `turn`, leaning by `lean`.
            func box(_ x: Double, _ z: Double, _ w: Double, _ d: Double, _ hgt: Double, turn: Double, lean: Double, _ g: Double) {
                func at(_ u: Double, _ v: Double, _ y: Double) -> SIMD3<Double> {
                    let c = cos(turn), s = sin(turn)
                    return SIMD3(x + u * c - v * s + y * lean, floor - y, z + u * s + v * c)
                }
                let q = [(-w / 2, -d / 2), (w / 2, -d / 2), (w / 2, d / 2), (-w / 2, d / 2)]
                for i in [2, 3, 1, 0] {
                    let a = q[i], b = q[(i + 1) % 4]
                    fill([at(a.0, a.1, 0), at(b.0, b.1, 0), at(b.0, b.1, hgt), at(a.0, a.1, hgt)], g - Double(i) * 14, tint: 12)
                }
                fill(q.map { at($0.0, $0.1, hgt) }, g + 18, tint: 12)
            }
            for _ in 0..<5 {
                box(left + 0.7 + r.next() * 4.6, 1.6 + r.next() * (back - 2.1), 0.4 + r.next() * 1.3, 0.4 + r.next() * 0.7, 0.35 + r.next() * 0.5,
                    turn: r.next() * 3, lean: (r.next() - 0.5) * 0.3, 60 + r.next() * 130)
            }
            // a lamp that leans, a stair rail with its posts, a plant
            box(left + 1 + r.next() * 3, back - 0.8, 0.05, 0.05, 1.5, turn: 0.3, lean: 0.22, 50)
            let s0 = 1.2 + r.next()
            for i in 0..<9 {
                let z = s0 + Double(i) * 0.25, y = floor - 0.2 * Double(i)
                fill([.init(right - 0.9, y - 0.05, z), .init(right - 0.9, y, z), .init(right - 0.9, y, z + 0.3), .init(right - 0.9, y - 0.05, z + 0.3)], 90, tint: 20)
            }
            fill([.init(right - 0.9, floor - 0.9, s0), .init(right - 0.9, floor - 0.83, s0), .init(right - 0.9, floor - 2.63, s0 + 2.25), .init(right - 0.9, floor - 2.7, s0 + 2.25)], 70, tint: 20)
            let px = W * (0.1 + r.next() * 0.2), py = H * (0.75 + r.next() * 0.1)
            for _ in 0..<60 {
                let a = -Double.pi / 2 + (r.next() - 0.5) * 2.4, l = H * (0.08 + r.next() * 0.2)
                ctx.setStrokeColor(CGColor(red: 0.2, green: 0.3 + r.next() * 0.3, blue: 0.2, alpha: 1)); ctx.setLineWidth(CGFloat(2 + r.next() * 5))
                ctx.move(to: CGPoint(x: px, y: py))
                ctx.addQuadCurve(to: CGPoint(x: px + cos(a) * l, y: py + sin(a) * l), control: CGPoint(x: px + cos(a + 0.5) * l * 0.6, y: py + sin(a + 0.5) * l * 0.6))
                ctx.strokePath()
            }
        }
        // sensor noise
        if noise > 0, let d = ctx.data {
            let p = d.assumingMemoryBound(to: UInt8.self), row = ctx.bytesPerRow
            for y in 0..<height { for x in 0..<width {
                let n = (r.next() + r.next() + r.next() - 1.5) * 2 * noise
                for c in 0..<3 { let i = y * row + x * 4 + c; p[i] = UInt8(max(0, min(255, Double(p[i]) + n))) }
            } }
        }
        return ctx.makeImage()!
    }
}
