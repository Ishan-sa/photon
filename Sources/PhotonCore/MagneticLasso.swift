import Accelerate
import CoreGraphics
import Foundation

// Photoshop's Magnetic Lasso, the pixel side: an edge map of the picture, the strongest edge near
// the pointer (Width, Contrast), the path along the edges between two points (a live wire: the
// cheapest route where edges are cheap), and the trace being built (fastening points, Frequency).
// The tool itself is Photoshop/Selection/MagneticLasso.swift.

/// How strong an edge is at each pixel: the luminance step across it, 0…1 (a black/white step is 1).
public struct EdgeMap: Sendable {
    public let width: Int
    public let height: Int
    /// Map px per canvas px (the map may be smaller than the canvas).
    public let scale: Double
    public let magnitude: [Float]

    public init(width: Int, height: Int, scale: Double = 1, magnitude: [Float]) {
        precondition(magnitude.count == width * height)
        self.width = width; self.height = height; self.scale = scale; self.magnitude = magnitude
    }

    /// Sobel on the luminance of an RGBA picture, over mid grey: a cut-out's outline is an edge against
    /// white and black alike.
    public init(rgba b: RGBABitmap, scale: Double = 1) {
        let w = b.width, h = b.height, n = w * h
        var lum = [Float](repeating: 0, count: n)
        b.pixels.withUnsafeBufferPointer { px in
            lum.withUnsafeMutableBufferPointer { l in
                for i in 0..<n {
                    let a = Float(px[i * 4 + 3]) / 255
                    let y = (0.2126 * Float(px[i * 4]) + 0.7152 * Float(px[i * 4 + 1]) + 0.0722 * Float(px[i * 4 + 2])) / 255
                    l[i] = y * a + 0.5 * (1 - a)
                }
            }
        }
        self.init(width: w, height: h, scale: scale, magnitude: Self.sobel(lum, width: w, height: h))
    }

    /// Sobel magnitude / 4 (a step of `d` reads `d`), clamped to 1.
    public static func sobel(_ lum: [Float], width w: Int, height h: Int) -> [Float] {
        guard w > 0, h > 0 else { return [] }
        var src = lum, gx = [Float](repeating: 0, count: w * h), gy = gx
        let kx: [Float] = [-1, 0, 1, -2, 0, 2, -1, 0, 1], ky: [Float] = [-1, -2, -1, 0, 0, 0, 1, 2, 1]
        src.withUnsafeMutableBufferPointer { s in
            var inBuf = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            gx.withUnsafeMutableBufferPointer { g in
                var out = vImage_Buffer(data: g.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                _ = vImageConvolve_PlanarF(&inBuf, &out, nil, 0, 0, kx, 3, 3, 0, vImage_Flags(kvImageEdgeExtend))
            }
            gy.withUnsafeMutableBufferPointer { g in
                var out = vImage_Buffer(data: g.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                _ = vImageConvolve_PlanarF(&inBuf, &out, nil, 0, 0, ky, 3, 3, 0, vImage_Flags(kvImageEdgeExtend))
            }
        }
        var m = [Float](repeating: 0, count: w * h)
        vDSP_vdist(gx, 1, gy, 1, &m, 1, vDSP_Length(w * h))
        var k: Float = 0.25, lo: Float = 0, hi: Float = 1
        vDSP_vsmul(m, 1, &k, &m, 1, vDSP_Length(w * h))
        vDSP_vclip(m, 1, &lo, &hi, &m, 1, vDSP_Length(w * h))
        return m
    }

    @inline(__always) public func value(_ x: Int, _ y: Int) -> Float {
        guard x >= 0, y >= 0, x < width, y < height else { return 0 }
        return magnitude[y * width + x]
    }

    func toMap(_ p: CGPoint) -> (Int, Int) {
        (min(max(Int((p.x * scale).rounded(.down)), 0), max(width - 1, 0)), min(max(Int((p.y * scale).rounded(.down)), 0), max(height - 1, 0)))
    }

    func toCanvas(_ x: Int, _ y: Int) -> CGPoint { CGPoint(x: (Double(x) + 0.5) / scale, y: (Double(y) + 0.5) / scale) }
}

/// The Magnetic Lasso's options-bar settings (Photoshop's defaults).
public struct MagneticLassoOptions: Equatable, Sendable {
    /// px: edges are looked for only this far from the pointer (1…256).
    public var width: Double = 10
    /// %: how strong an edge has to be to count (1…100).
    public var contrast: Double = 10
    /// 0…100: how soon fastening points are laid down (higher = more often).
    public var frequency: Double = 57
    /// A pen's pressure narrows the width (more pressure, narrower).
    public var tabletPressure = false
    public init() {}

    /// The width for a pen pressure (1 = a mouse, no change).
    public func width(pressure: Double) -> Double {
        guard tabletPressure, pressure < 0.999 else { return width }
        return max(1, width * (1 - 0.9 * min(max(pressure, 0), 1)))
    }

    /// View px between automatic fastening points for `frequency`.
    public var fastenSpacing: Double { 8 + (100 - min(max(frequency, 0), 100)) * 1.0 }
}

public enum MagneticLasso {
    /// The strongest edge (at least `contrast` %) within `width` canvas px of `p`, nearer ones
    /// winning near-ties; nil when there's none (the outline then follows the pointer).
    public static func snap(_ p: CGPoint, map: EdgeMap, width: Double, contrast: Double) -> CGPoint? {
        let (cx, cy) = map.toMap(p)
        let r = max(1, Int((width * map.scale).rounded()))
        let threshold = Float(min(max(contrast, 1), 100) / 100)
        var best: (Float, Int, Int)?
        for y in max(0, cy - r)...min(map.height - 1, cy + r) {
            for x in max(0, cx - r)...min(map.width - 1, cx + r) {
                let dx = x - cx, dy = y - cy, d2 = dx * dx + dy * dy
                guard d2 <= r * r else { continue }
                let v = map.magnitude[y * map.width + x]
                guard v >= threshold else { continue }
                let score = v - 0.15 * Float(d2).squareRoot() / Float(r) * v
                if best == nil || score > best!.0 { best = (score, x, y) }
            }
        }
        return best.map { map.toCanvas($0.1, $0.2) }
    }

    /// The cheapest 8-connected route from `a` to `b` (canvas px) through edges at least `contrast` %
    /// strong, searched in their bounding box padded by `margin` canvas px; canvas px points from a
    /// to b. Falls back to the straight line when the box would be too big to search.
    public static func path(from a: CGPoint, to b: CGPoint, map: EdgeMap, contrast: Double, margin: Double,
                            maxNodes: Int = 1_500_000) -> [CGPoint] {
        let (ax, ay) = map.toMap(a), (bx, by) = map.toMap(b)
        if ax == bx && ay == by { return [a, b] }
        let m = max(2, Int((margin * map.scale).rounded()))
        let x0 = max(0, min(ax, bx) - m), x1 = min(map.width - 1, max(ax, bx) + m)
        let y0 = max(0, min(ay, by) - m), y1 = min(map.height - 1, max(ay, by) + m)
        let bw = x1 - x0 + 1, bh = y1 - y0 + 1, n = bw * bh
        guard n <= maxNodes else { return [a, b] }
        let threshold = Float(min(max(contrast, 1), 100) / 100)
        // cost to step onto a pixel: cheap on strong edges, dear off them
        var cost = [Float](repeating: 1, count: n)
        for y in 0..<bh {
            let row = (y + y0) * map.width + x0
            for x in 0..<bw {
                let v = map.magnitude[row + x]
                cost[y * bw + x] = v >= threshold ? 0.02 + 0.98 * (1 - v) * (1 - v) : 1
            }
        }
        var dist = [Float](repeating: .infinity, count: n)
        var from = [Int32](repeating: -1, count: n)
        var done = [Bool](repeating: false, count: n)
        let start = (ay - y0) * bw + (ax - x0), goal = (by - y0) * bw + (bx - x0)
        var heap = MinHeap()
        dist[start] = 0
        heap.push(0, Int32(start))
        let steps: [(Int, Int, Float)] = [(1, 0, 1), (-1, 0, 1), (0, 1, 1), (0, -1, 1),
                                          (1, 1, 1.4142), (1, -1, 1.4142), (-1, 1, 1.4142), (-1, -1, 1.4142)]
        while let (d, i32) = heap.pop() {
            let i = Int(i32)
            if done[i] { continue }
            done[i] = true
            if i == goal { break }
            let x = i % bw, y = i / bw
            for (dx, dy, len) in steps {
                let nx = x + dx, ny = y + dy
                guard nx >= 0, ny >= 0, nx < bw, ny < bh else { continue }
                let j = ny * bw + nx
                if done[j] { continue }
                let nd = d + cost[j] * len
                if nd < dist[j] { dist[j] = nd; from[j] = Int32(i); heap.push(nd, Int32(j)) }
            }
        }
        guard from[goal] >= 0 || goal == start else { return [a, b] }
        var route: [CGPoint] = []
        var i = goal
        while i != start {
            route.append(map.toCanvas(i % bw + x0, i / bw + y0))
            let f = Int(from[i]); if f < 0 { break }; i = f
        }
        route.reverse()
        // the ends are exactly where they were asked to be
        if !route.isEmpty { route.removeLast() }
        return [a] + route + [b]
    }

    /// Drops points that lie within `tolerance` px of the line through their neighbours
    /// (Douglas–Peucker), keeping the ends.
    public static func simplify(_ pts: [CGPoint], tolerance: Double) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true; keep[pts.count - 1] = true
        var stack = [(0, pts.count - 1)]
        while let (s, e) = stack.popLast() {
            guard e > s + 1 else { continue }
            let a = pts[s], b = pts[e]
            let dx = b.x - a.x, dy = b.y - a.y, len = hypot(dx, dy)
            var far = 0.0, at = s
            for k in (s + 1)..<e {
                // a closed run (the ends together): distance from the end point itself
                let d = len < 1e-9 ? hypot(pts[k].x - a.x, pts[k].y - a.y) : abs((pts[k].x - a.x) * dy - (pts[k].y - a.y) * dx) / len
                if d > far { far = d; at = k }
            }
            if far > tolerance { keep[at] = true; stack.append((s, at)); stack.append((at, e)) }
        }
        return pts.indices.filter { keep[$0] }.map { pts[$0] }
    }

    public static func length(_ pts: [CGPoint]) -> Double {
        zip(pts, pts.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }
}

/// A Magnetic Lasso outline being traced: the fixed part (from the first fastening point to the
/// last), the fastening points along it, and the live part from the last one to the pointer.
public struct MagneticLassoTrace: Equatable, Sendable {
    /// The fixed outline, canvas px, starting at the first fastening point.
    public private(set) var points: [CGPoint]
    /// Indices into `points` of the fastening points (the first is 0).
    public private(set) var anchors: [Int]
    /// From the last fastening point to the pointer (its first point is that fastening point).
    public var live: [CGPoint] = []

    public init(start: CGPoint) { points = [start]; anchors = [0] }

    public var lastAnchor: CGPoint { points[anchors.last ?? 0] }
    public var start: CGPoint { points[0] }
    public var anchorPoints: [CGPoint] { anchors.map { points[$0] } }

    /// Everything traced so far, live part included.
    public var outline: [CGPoint] { live.count > 1 ? points + live.dropFirst() : points }

    /// Fixes `segment` (from the last fastening point on) and puts a fastening point at its end.
    public mutating func fasten(_ segment: [CGPoint]) {
        let seg = segment.first == lastAnchor ? Array(segment.dropFirst()) : segment
        guard let end = seg.last, end != lastAnchor else { return }
        points += seg
        anchors.append(points.count - 1)
        live = [end]
    }

    /// Fixes the live part up to the point `spacing` px along it (`k` px per canvas px), when it's
    /// that long: Frequency's automatic fastening points. True if one was laid down.
    @discardableResult
    public mutating func autoFasten(spacing: Double, k: Double = 1) -> Bool {
        guard live.count > 1 else { return false }
        var run = 0.0
        for i in 1..<live.count {
            run += hypot(live[i].x - live[i - 1].x, live[i].y - live[i - 1].y) * k
            if run >= spacing, i < live.count - 1 {
                let rest = Array(live[i...])
                fasten(Array(live[0...i]))
                live = rest
                return true
            }
        }
        return false
    }

    /// Delete: removes the last fastening point and the segment to it. False when only the first
    /// point is left (Photoshop then drops the whole outline).
    public mutating func removeLastAnchor() -> Bool {
        guard anchors.count > 1 else { return false }
        anchors.removeLast()
        points.removeSubrange((anchors.last! + 1)...)
        live = [lastAnchor]
        return true
    }
}

/// A binary min-heap of (distance, node) for the live wire.
struct MinHeap {
    private var keys: [Float] = []
    private var vals: [Int32] = []

    mutating func push(_ k: Float, _ v: Int32) {
        keys.append(k); vals.append(v)
        var i = keys.count - 1
        while i > 0 {
            let p = (i - 1) / 2
            guard keys[p] > keys[i] else { break }
            keys.swapAt(p, i); vals.swapAt(p, i); i = p
        }
    }

    mutating func pop() -> (Float, Int32)? {
        guard let k = keys.first, let v = vals.first else { return nil }
        let lk = keys.removeLast(), lv = vals.removeLast()
        if !keys.isEmpty {
            keys[0] = lk; vals[0] = lv
            var i = 0
            let n = keys.count
            while true {
                let l = 2 * i + 1, r = l + 1
                var m = i
                if l < n, keys[l] < keys[m] { m = l }
                if r < n, keys[r] < keys[m] { m = r }
                if m == i { break }
                keys.swapAt(m, i); vals.swapAt(m, i); i = m
            }
        }
        return (k, v)
    }
}
