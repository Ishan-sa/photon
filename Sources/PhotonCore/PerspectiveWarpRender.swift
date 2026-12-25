import CoreGraphics
import CoreImage
import Foundation
import simd

// Drawing a Perspective Warp. The planes are worked out in the kernel itself, at every pixel, so their straight lines
// are straight at any size; the picture round them comes from a small map of the mesh (what each place shows). The
// map goes on a little past the planes' sides, so the two meet without a seam.

public enum PerspectiveWarpRender {
    static let source = """

    static float pwCross(float2 a, float2 b) { return a.x * b.y - a.y * b.x; }

    // Where (1 - x)^2 c + x (1 - x) b + x^2 a is 0, c above 0 and a below: PerspectiveWarpFace.root.
    static float pwRoot(float c, float b, float a) {
        c = max(c, 0.0); a = min(a, 0.0);
        float d = sqrt(b * b - 4.0 * a * c);
        if (b > 0.0) { return (b + d) / (b + d - 2.0 * a); }
        float e = 2.0 * c - b + d;
        return e > 0.0 ? 2.0 * c / e : 0.0;
    }

    static float4 pwAt(coreimage::sampler s, float x, float y, float rows) { return s.sample(s.transform(float2(x + 0.5, rows - 0.5 - y))); }

    // What the result shows at m (the layer's px, y down); z: 1 where there is something.
    // map: its corner, its px per layer px. size: the map's, then how many planes there are.
    static float3 pwPlace(coreimage::sampler net, coreimage::sampler planes, float2 m, float3 map, float3 size) {
        for (int i = 0; i < int(size.z); i++) {
            float4 e = pwAt(planes, 0.0, float(i), size.z), f = pwAt(planes, 1.0, float(i), size.z);
            float2 a = e.xy - m, b = e.zw - m, c = f.xy - m, d = f.zw - m;
            float ab = pwCross(a, b), bc = pwCross(b, c), cd = pwCross(c, d), da = pwCross(d, a);
            if (ab < 0.0 || bc < 0.0 || cd < 0.0 || da < 0.0) { continue; }
            float ac = pwCross(a, c), bd = pwCross(b, d);
            float4 lr = pwAt(planes, 2.0, float(i), size.z), tb = pwAt(planes, 3.0, float(i), size.z);
            float v = pwRoot(lr.x * lr.z * ab, lr.x * lr.w * ac - lr.y * lr.z * bd, -lr.y * lr.w * cd);
            float u = pwRoot(tb.x * tb.z * da, -tb.x * tb.w * ac - tb.y * tb.z * bd, -tb.y * tb.w * bc);
            float4 x = pwAt(planes, 4.0, float(i), size.z), y = pwAt(planes, 5.0, float(i), size.z), w = pwAt(planes, 6.0, float(i), size.z);
            float3 q = float3(u, v, 1.0);
            return float3(float2(dot(x.xyz, q), dot(y.xyz, q)) / dot(w.xyz, q), 1.0);
        }
        float2 g = (m - map.xy) * map.z - 0.5, b = floor(g), f = g - b;
        float3 sum = float3(0.0);
        for (int j = 0; j < 2; j++) {
            for (int i = 0; i < 2; i++) {
                float2 n = b + float2(float(i), float(j));
                if (n.x < 0.0 || n.y < 0.0 || n.x >= size.x || n.y >= size.y) { continue; }
                float4 c = pwAt(net, n.x, n.y, size.y);
                sum += float3(c.xy, 1.0) * c.z * (i == 0 ? 1.0 - f.x : f.x) * (j == 0 ? 1.0 - f.y : f.y);
            }
        }
        return sum.z > 0.5 ? float3(sum.xy / sum.z, 1.0) : float3(0.0);
    }

    // frame: the layer's bounds in working space (y up); k: working px per layer px. Where the picture is
    // squeezed, its pixels are averaged.
    [[stitchable]] float4 pwDraw(coreimage::sampler src, coreimage::sampler net, coreimage::sampler planes, float4 frame, float2 k,
                                 float3 map, float3 size, float4 box, coreimage::destination dest) {
        float2 m = float2(dest.coord().x - frame.x, frame.y + frame.w - dest.coord().y) / k;
        float3 p = pwPlace(net, planes, m, map, size);
        if (p.z < 0.5) { return float4(0.0); }
        float3 px = pwPlace(net, planes, m + float2(1.0 / k.x, 0.0), map, size), py = pwPlace(net, planes, m + float2(0.0, 1.0 / k.y), map, size);
        float2 a = px.z < 0.5 ? float2(1.0, 0.0) : float2(px.x - p.x, p.y - px.y) * k, b = py.z < 0.5 ? float2(0.0, -1.0) : float2(py.x - p.x, p.y - py.y) * k;
        float2 q = float2(frame.x + p.x * k.x, frame.y + frame.w - p.y * k.y);
        float long_ = max(length(a), length(b));
        if (long_ < 1.35) { return waTap(src, q, box); }
        int n = int(clamp(ceil(long_ * 1.25), 2.0, 8.0));
        float4 acc = float4(0.0);
        for (int j = 0; j < n; j++) {
            for (int i = 0; i < n; i++) {
                float2 o = (float2(float(i), float(j)) + 0.5) / float(n) - 0.5;
                acc += src.sample(src.transform(q + a * o.x + b * o.y));
            }
        }
        return acc / float(n * n);
    }
    """

    nonisolated(unsafe) private static var compiled: CIKernel?
    private static let lock = NSLock()
    static var kernel: CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled { return k }
        do {
            // Adaptive Wide Angle's cubic tap is in its source
            guard let k = try CIKernel.kernels(withMetalString: "// photon perspective warp kernel\n" + WideAngleRender.source + source).first(where: { $0.name == "pwDraw" }) else { fatalError("No Perspective Warp kernel") }
            compiled = k
            return k
        } catch { fatalError("Perspective Warp kernel failed to compile: \(error)") }
    }

    /// `image` (working space) through `w`, whose layer bounds are at `frame` (working space, y up), over `extent`.
    public static func apply(_ w: PerspectiveWarp, to image: CIImage, frame: CGRect, extent: CGRect) -> CIImage {
        guard !w.isIdentity, frame.width >= 1, frame.height >= 1 else { return image }
        let s = PerspectiveWarpSolution.of(w), map = s.map, planes = s.planeImage, src = image.extent.isInfinite ? image.cropped(to: extent) : image
        let kx = Double(frame.width) / w.width, ky = Double(frame.height) / w.height, box = src.extent
        let roi: CIKernelROICallback = { i, t in
            if i == 1 { return map.image.extent }
            if i == 2 { return planes.extent }
            guard let b = map.source(of: CGRect(x: Double(t.minX - frame.minX) / kx, y: Double(frame.maxY - t.maxY) / ky, width: Double(t.width) / kx, height: Double(t.height) / ky)) else {
                return CGRect(x: box.minX, y: box.minY, width: 1, height: 1)
            }
            let r = CGRect(x: Double(frame.minX) + Double(b.minX) * kx, y: Double(frame.maxY) - Double(b.maxY) * ky, width: Double(b.width) * kx, height: Double(b.height) * ky)
            let q = r.insetBy(dx: -8, dy: -8).intersection(box.insetBy(dx: -4, dy: -4))
            return q.isNull ? CGRect(x: box.minX, y: box.minY, width: 1, height: 1) : q
        }
        let out = kernel.apply(extent: extent, roiCallback: roi, arguments: [
            src, map.image, planes, CIVector(cgRect: frame), CIVector(x: kx, y: ky), CIVector(x: map.origin.x, y: map.origin.y, z: map.scale),
            CIVector(x: CGFloat(map.width), y: CGFloat(map.height), z: CGFloat(s.faces.count)), CIVector(cgRect: box)])
        return out?.cropped(to: extent) ?? image
    }

    // MARK: On a layer

    /// A new warp for a layer, with no planes yet.
    public static func new(for l: DocLayer, in doc: PhotonDocument) -> PerspectiveWarp {
        let r = LiquifyRender.meshRect(of: l, in: doc)
        return PerspectiveWarp(width: r.width, height: r.height)
    }

    /// Document px to the warp's own, for a layer whose bounds are now `rect`, and back.
    public static func toWarp(_ p: CGPoint, _ w: PerspectiveWarp, rect: CGRect) -> CGPoint {
        CGPoint(x: (p.x - rect.minX) * w.width / max(rect.width, 1e-9), y: (p.y - rect.minY) * w.height / max(rect.height, 1e-9))
    }
    public static func toDocument(_ p: CGPoint, _ w: PerspectiveWarp, rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + p.x * rect.width / w.width, y: rect.minY + p.y * rect.height / w.height)
    }

    /// A pixel layer: its pixels warped for good, what goes past the canvas kept. Its masks, styles and filters'
    /// result stay as with Puppet Warp.
    public static func applyDestructively(_ w: PerspectiveWarp, to id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id), !w.isIdentity else { return }
        var solo = l.ownPixels(filters: true)
        let rect = LiquifyRender.meshRect(of: l, in: doc), b = PerspectiveWarpSolution.of(w).picture
        let a = toDocument(b.origin, w, rect: rect), c = toDocument(CGPoint(x: b.maxX, y: b.maxY), w, rect: rect)
        let all = LayerBaking.frame(of: [l.ownPixels(filters: false)], in: doc).union(CGRect(x: a.x, y: a.y, width: c.x - a.x, height: c.y - a.y)).integral
        let frame = LayerBaking.fits(all, doc.canvasRect) ? all : doc.canvasRect
        var f = SmartFilter(.perspectiveWarp)
        f.perspectiveWarp = w
        solo.filters.append(f)
        let asset = try LayerBaking.asset(doc.holding([solo]), frame: frame, renderer: renderer)
        var out = l
        out.content = LayerBaking.content(asset, frame)
        out.filters = []; out.filterMask = nil
        ShapeGeometry.keepMasks(from: l, to: &out, in: doc, package: renderer.package)
        doc.update(id) { $0 = out }
    }
}

/// What each place of the result shows, for the picture round the planes.
struct PerspectiveWarpMap {
    let origin: CGPoint, scale: Double, width: Int, height: Int
    let data: [Float]
    let image: CIImage

    static let longSide = 768.0

    init(_ s: PerspectiveWarpSolution) {
        let w = s.warp, b = s.bounds.insetBy(dx: -s.mesh.spacing, dy: -s.mesh.spacing)
            .intersection(CGRect(x: -2 * w.width, y: -2 * w.height, width: 5 * w.width, height: 5 * w.height))
        let k = Self.longSide / max(Double(b.width), Double(b.height), 1), W = max(4, Int((Double(b.width) * k).rounded(.up))), H = max(4, Int((Double(b.height) * k).rounded(.up)))
        origin = b.origin; scale = k; width = W; height = H
        let o = SIMD2(Double(b.minX), Double(b.minY)), from = s.placed, to = s.mesh.vertices
        // how far each pixel is outside the triangle it goes by, px of the map: the triangles run on a little past
        // the planes' sides and the picture's edge
        let reach = 2.5
        var off = [Float](repeating: .infinity, count: W * H), px = [Float](repeating: 0, count: W * H * 4)
        off.withUnsafeMutableBufferPointer { off in px.withUnsafeMutableBufferPointer { px in
            for t in s.mesh.triangles {
                let (i, j, l) = (Int(t.x), Int(t.y), Int(t.z)), a = (from[i] - o) * k, b = (from[j] - o) * k, c = (from[l] - o) * k
                let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
                guard area > 1e-9 else { continue }
                let lo = simd_min(a, simd_min(b, c)) - reach, hi = simd_max(a, simd_max(b, c)) + reach
                let x0 = max(0, Int(lo.x)), x1 = min(W - 1, Int(hi.x)), y0 = max(0, Int(lo.y)), y1 = min(H - 1, Int(hi.y))
                guard x0 <= x1, y0 <= y1, hi.x >= 0, hi.y >= 0 else { continue }
                let la = simd_length(c - b), lb = simd_length(a - c), lc = simd_length(b - a)
                for y in y0...y1 { for x in x0...x1 {
                    let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                    let ea = (c.x - b.x) * (p.y - b.y) - (c.y - b.y) * (p.x - b.x), eb = (a.x - c.x) * (p.y - c.y) - (a.y - c.y) * (p.x - c.x), ec = area - ea - eb
                    let d = Float(max(-ea / la, -eb / lb, -ec / lc, 0))
                    guard d <= Float(reach), d < off[y * W + x] else { continue }
                    off[y * W + x] = d
                    let q = (to[i] * ea + to[j] * eb + to[l] * ec) / area, n = (y * W + x) * 4
                    px[n] = Float(q.x); px[n + 1] = Float(q.y); px[n + 2] = 1; px[n + 3] = 1
                } }
            }
            // inside the planes: only to know what a tile needs
            for f in s.faces {
                let t = f.t.map { ($0 - o) * k }, lo = t.reduce(t[0]) { simd_min($0, $1) }, hi = t.reduce(t[0]) { simd_max($0, $1) }
                let x0 = max(0, Int(lo.x)), x1 = min(W - 1, Int(hi.x)), y0 = max(0, Int(lo.y)), y1 = min(H - 1, Int(hi.y))
                guard x0 <= x1, y0 <= y1, hi.x >= 0, hi.y >= 0 else { continue }
                for y in y0...y1 { for x in x0...x1 where off[y * W + x] == .infinity {
                    let p = o + SIMD2(Double(x) + 0.5, Double(y) + 0.5) / k
                    guard f.contains(p) else { continue }
                    let q = f.back(p), n = (y * W + x) * 4
                    px[n] = Float(q.x); px[n + 1] = Float(q.y); px[n + 2] = 1; px[n + 3] = 1
                } }
            }
        } }
        data = px
        image = CIImage(bitmapData: px.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: W * 16, size: CGSize(width: W, height: H), format: .RGBAf, colorSpace: nil).samplingNearest()
    }

    /// The part of the picture a part of the result comes from.
    func source(of r: CGRect) -> CGRect? {
        func c(_ v: Double, _ n: Int) -> Int { min(max(Int(max(min(v, 1e6), -1e6).rounded(.down)), 0), n - 1) }
        let x0 = c(Double(r.minX - origin.x) * scale - 2, width), x1 = c(Double(r.maxX - origin.x) * scale + 2, width)
        let y0 = c(Double(r.minY - origin.y) * scale - 2, height), y1 = c(Double(r.maxY - origin.y) * scale + 2, height)
        var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
        for y in y0...y1 { for x in x0...x1 { let n = (y * width + x) * 4; if data[n + 2] > 0.5 { let p = SIMD2(data[n], data[n + 1]); lo = simd_min(lo, p); hi = simd_max(hi, p) } } }
        guard lo.x <= hi.x else { return nil }
        // a place between two of the map's pixels may show a little more than either
        let m = Double(max(hi.x - lo.x, hi.y - lo.y)) / Double(max(x1 - x0, y1 - y0, 1)) + 1
        return CGRect(x: Double(lo.x), y: Double(lo.y), width: Double(hi.x - lo.x), height: Double(hi.y - lo.y)).insetBy(dx: -m, dy: -m)
    }
}

extension PerspectiveWarpSolution {
    /// The planes for the kernel, a row each.
    static func image(of faces: [PerspectiveWarpFace]) -> CIImage {
        var px: [Float] = []
        for f in faces {
            let c = f.t.flatMap { [$0.x, $0.y] }, h = f.H.m
            px += (c + [f.left.x, f.left.y, f.right.x, f.right.y, f.top.x, f.top.y, f.bottom.x, f.bottom.y]
                   + [h[0], h[1], h[2], 0, h[3], h[4], h[5], 0, h[6], h[7], h[8], 1]).map { Float($0) }
        }
        return CIImage(bitmapData: px.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: 7 * 16, size: CGSize(width: 7, height: faces.count), format: .RGBAf, colorSpace: nil).samplingNearest()
    }

    /// What the layer covers in the result.
    public var picture: CGRect {
        var r = CGRect.null
        for i in 0...64 {
            let t = CGFloat(i) / 64, x = warp.width * t, y = warp.height * t
            for p in [CGPoint(x: x, y: 0), CGPoint(x: x, y: warp.height), CGPoint(x: 0, y: y), CGPoint(x: warp.width, y: y)] { r = r.union(CGRect(origin: forward(p), size: .zero)) }
        }
        return r.insetBy(dx: -2, dy: -2)
    }

    /// The mesh with it: a little more all round.
    var bounds: CGRect {
        var lo = SIMD2<Double>(repeating: .infinity), hi = SIMD2<Double>(repeating: -.infinity)
        for f in faces { for p in f.t { lo = simd_min(lo, p); hi = simd_max(hi, p) } }
        for t in mesh.triangles { for i in 0..<3 { let p = placed[Int(t[i])]; lo = simd_min(lo, p); hi = simd_max(hi, p) } }
        return lo.x <= hi.x ? CGRect(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y) : CGRect(x: 0, y: 0, width: warp.width, height: warp.height)
    }
}

extension SmartFilterEngine {
    /// The Perspective Warp smart filter, over the layer's bounds like Liquify.
    static func perspectiveWarp(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> CIImage {
        guard let w = f.perspectiveWarp else { return img }
        return PerspectiveWarpRender.apply(w, to: img.cropped(to: ctx.extent), frame: ctx.layerFrame ?? ctx.bounds, extent: ctx.extent)
    }
}
