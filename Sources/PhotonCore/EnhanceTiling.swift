import Accelerate
import Foundation

/// How Enhance cuts a big picture into the fixed-size tiles its models take, and stitches their
/// answers back: tiles overlap, and in the overlap each tile's weight ramps linearly from 0 to 1,
/// so neighbouring answers fade into each other instead of meeting at a seam. Weights always add
/// up to 1, so a model that returns its input gives back the picture exactly.
public struct EnhanceTilePlan: Equatable, Sendable {
    public let width: Int, height: Int
    /// The model's input size (square).
    public let tile: Int
    /// Pixels shared by neighbouring tiles.
    public let overlap: Int
    /// Tiles' top-left corners in the source (each tile covers tile × tile from there; tiles past
    /// the edge are filled by repeating the edge pixels).
    public let origins: [(x: Int, y: Int)]

    public static func == (a: Self, b: Self) -> Bool {
        a.width == b.width && a.height == b.height && a.tile == b.tile && a.overlap == b.overlap
            && a.origins.elementsEqual(b.origins) { $0.x == $1.x && $0.y == $1.y }
    }

    public init(width: Int, height: Int, tile: Int, overlap: Int) {
        precondition(tile > 0 && overlap >= 0 && overlap * 2 < tile, "overlap must be under half a tile")
        self.width = width; self.height = height; self.tile = tile; self.overlap = overlap
        let xs = Self.starts(width, tile, overlap), ys = Self.starts(height, tile, overlap)
        origins = ys.flatMap { y in xs.map { x in (x, y) } }
    }

    /// Tile starts along one side: steps of tile − overlap, the last tile flush with the far edge
    /// (when the side is longer than one tile) so no tile sticks out more than it must.
    static func starts(_ n: Int, _ tile: Int, _ overlap: Int) -> [Int] {
        guard n > tile else { return [0] }
        let step = tile - overlap
        var s = [Int]()
        var x = 0
        while x + tile < n { s.append(x); x += step }
        s.append(n - tile)
        return s
    }

    /// The weight of a tile's pixel along one side: ramps over the overlap with the neighbour on
    /// that side. `prevEnd`/`nextStart`: where the previous tile ends and the next begins (in tile
    /// coordinates), nil at the picture's edges.
    static func ramp(_ i: Int, tile: Int, prevEnd: Int?, nextStart: Int?) -> Float {
        var w: Float = 1
        if let e = prevEnd, i < e { w = min(w, (Float(i) + 0.5) / Float(e)) }
        if let s = nextStart, i >= s { w = min(w, (Float(tile - i) - 0.5) / Float(tile - s)) }
        return w
    }

    /// The tile's per-pixel weights along x and y (multiply them for a pixel's weight).
    public func weights(forTileAt index: Int) -> (x: [Float], y: [Float]) {
        let o = origins[index]
        let xs = Self.starts(width, tile, overlap), ys = Self.starts(height, tile, overlap)
        func axis(_ starts: [Int], _ at: Int) -> [Float] {
            guard let k = starts.firstIndex(of: at) else { return [Float](repeating: 1, count: tile) }
            let prevEnd = k > 0 ? starts[k - 1] + tile - at : nil
            let nextStart = k + 1 < starts.count ? starts[k + 1] - at : nil
            return (0..<tile).map { Self.ramp($0, tile: tile, prevEnd: prevEnd, nextStart: nextStart) }
        }
        return (axis(xs, o.x), axis(ys, o.y))
    }
}

/// A planar float picture (channels × height × width) to cut tiles from and stitch them into.
public struct PlanarImage: Sendable {
    public var width: Int, height: Int, channels: Int
    public var data: [Float]

    public init(width: Int, height: Int, channels: Int = 3, data: [Float]? = nil) {
        self.width = width; self.height = height; self.channels = channels
        self.data = data ?? [Float](repeating: 0, count: width * height * channels)
        precondition(self.data.count == width * height * channels)
    }

    /// From interleaved pixels (RGB or RGBA, top row first).
    public init(interleaved p: UnsafeBufferPointer<Float>, width: Int, height: Int, stride: Int, channels: Int = 3) {
        self.init(width: width, height: height, channels: channels)
        let n = width * height
        data.withUnsafeMutableBufferPointer { d in
            for c in 0..<channels { stridedCopy(n, p.baseAddress! + c, stride, d.baseAddress! + c * n, 1) }
        }
    }

    /// Interleaved RGB (top row first).
    public func interleaved() -> [Float] {
        let n = width * height
        var out = [Float](repeating: 0, count: n * channels)
        data.withUnsafeBufferPointer { d in
            out.withUnsafeMutableBufferPointer { o in
                for c in 0..<channels { stridedCopy(n, d.baseAddress! + c * n, 1, o.baseAddress! + c, channels) }
            }
        }
        return out
    }

    /// The tile × tile square at (x, y), planar, edge pixels repeated past the picture's edges.
    public func tile(x: Int, y: Int, size: Int, into out: UnsafeMutablePointer<Float>) {
        let n = width * height, t = size * size
        // the part inside the picture is copied row by row; columns past the edges repeat
        let x0 = max(0, x), x1 = min(width, x + size)
        data.withUnsafeBufferPointer { d in
            let base = d.baseAddress!
            for c in 0..<channels {
                for ty in 0..<size {
                    let sy = min(max(y + ty, 0), height - 1)
                    let row = base + c * n + sy * width
                    let o = out + c * t + ty * size
                    if x1 > x0 { (o + (x0 - x)).update(from: row + x0, count: x1 - x0) }
                    if x < 0 { for tx in 0..<min(size, -x) { o[tx] = row[0] } }
                    if x + size > width { for tx in max(0, width - x)..<size { o[tx] = row[width - 1] } }
                }
            }
        }
    }
}

/// Stitches tiles' answers into a picture `scale` times the source's size.
public struct TileStitcher {
    public let plan: EnhanceTilePlan
    public let scale: Int
    public private(set) var image: PlanarImage
    private var weightSum: [Float]

    public init(plan: EnhanceTilePlan, scale: Int = 1, channels: Int = 3) {
        self.plan = plan; self.scale = scale
        image = PlanarImage(width: plan.width * scale, height: plan.height * scale, channels: channels)
        weightSum = [Float](repeating: 0, count: plan.width * scale * plan.height * scale)
    }

    /// Adds tile `index`'s answer (planar, channels × (tile·scale)²).
    public mutating func add(_ index: Int, _ out: UnsafePointer<Float>) {
        let (wx, wy) = plan.weights(forTileAt: index)
        let o = plan.origins[index]
        let s = scale, ts = plan.tile * s
        let W = image.width, H = image.height, n = W * H
        let cs = image.channels
        // the tile's x weights at the output scale, and how much of each row lands in the picture
        let wxs: [Float] = (0..<ts).map { wx[$0 / s] }
        let x0 = o.x * s, cols = min(ts, W - x0)
        guard cols > 0 else { return }
        var roww = [Float](repeating: 0, count: cols)
        image.data.withUnsafeMutableBufferPointer { d in
            weightSum.withUnsafeMutableBufferPointer { ws in
                for ty in 0..<ts {
                    let y = o.y * s + ty
                    guard y < H else { break }
                    var fy = wy[ty / s]
                    vDSP_vsmul(wxs, 1, &fy, &roww, 1, vDSP_Length(cols))
                    let p = y * W + x0
                    vDSP_vadd(ws.baseAddress! + p, 1, roww, 1, ws.baseAddress! + p, 1, vDSP_Length(cols))
                    for c in 0..<cs {
                        let dst = d.baseAddress! + c * n + p
                        vDSP_vma(out + c * ts * ts + ty * ts, 1, roww, 1, dst, 1, dst, 1, vDSP_Length(cols))
                    }
                }
            }
        }
    }

    /// The stitched picture (each pixel divided by its weights' sum).
    public func finished() -> PlanarImage {
        var img = image
        let n = img.width * img.height
        img.data.withUnsafeMutableBufferPointer { d in
            weightSum.withUnsafeBufferPointer { ws in
                for c in 0..<img.channels {
                    vDSP_vdiv(ws.baseAddress!, 1, d.baseAddress! + c * n, 1, d.baseAddress! + c * n, 1, vDSP_Length(n))
                }
            }
        }
        return img
    }
}

/// dst[i·dstStride] = src[i·srcStride] for i in 0..<n.
@inline(__always)
func stridedCopy(_ n: Int, _ src: UnsafePointer<Float>, _ srcStride: Int, _ dst: UnsafeMutablePointer<Float>, _ dstStride: Int) {
    var zero: Float = 0
    vDSP_vsadd(src, srcStride, &zero, dst, dstStride, vDSP_Length(n))
}
