import CoreImage
import Foundation

// Rendering a warp (owner: warp agent). One Core Image kernel places a raster through the patch:
// each output pixel goes back through the placement to warped content px, then Newton's method on
// the exact patch finds its (u, v), seeded from a small lookup of the tessellated patch built on the
// CPU. So the result is exact at any zoom (no mesh facets), drag previews need no coarser mesh, and
// folds show one layer. A second kernel pulls the canvas into the content's own space (what linked
// masks that read the image look at).

enum DocPatchWarp {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static inline float4 bern(float t) { float s = 1.0 - t; return float4(s * s * s, 3.0 * t * s * s, 3.0 * t * t * s, t * t * t); }
    static inline float4 dbern(float t) { float s = 1.0 - t; return float4(-3.0 * s * s, 3.0 * s * s - 6.0 * t * s, 6.0 * t * s - 3.0 * t * t, 3.0 * t * t); }

    // the patch and its partial derivatives at uv (control point x / y per row in cx / cy)
    static inline void patchEval(float2 uv, float4 cx0, float4 cx1, float4 cx2, float4 cx3,
                                 float4 cy0, float4 cy1, float4 cy2, float4 cy3,
                                 thread float2 &p, thread float2 &pu, thread float2 &pv) {
        float4 bu = bern(uv.x), du = dbern(uv.x), bv = bern(uv.y), dv = dbern(uv.y);
        float4 rx = float4(dot(cx0, bu), dot(cx1, bu), dot(cx2, bu), dot(cx3, bu));
        float4 ry = float4(dot(cy0, bu), dot(cy1, bu), dot(cy2, bu), dot(cy3, bu));
        float4 rxu = float4(dot(cx0, du), dot(cx1, du), dot(cx2, du), dot(cx3, du));
        float4 ryu = float4(dot(cy0, du), dot(cy1, du), dot(cy2, du), dot(cy3, du));
        p = float2(dot(rx, bv), dot(ry, bv));
        pu = float2(dot(rxu, bv), dot(ryu, bv));
        pv = float2(dot(rx, dv), dot(ry, dv));
    }

    // Output px → (inverse placement r0..r2) warped content px → Newton from the seed → uv →
    // source px (sa, sb). 4 taps through the local Jacobian so squeezed areas don't shimmer.
    // dom: the uv range drawn (umin, vmin, umax, vmax); tol: content px; orient: the patch's
    // orientation (sign of its Jacobian in the middle).
    [[stitchable]] float4 docPatchWarp(coreimage::sampler src, coreimage::sampler seed,
                                       float3 r0, float3 r1, float3 r2,
                                       float4 cx0, float4 cx1, float4 cx2, float4 cx3,
                                       float4 cy0, float4 cy1, float4 cy2, float4 cy3,
                                       float3 sa, float3 sb, float4 sm, float4 dom, float tol, float orient,
                                       coreimage::destination dest) {
        float2 dc = dest.coord();
        float3 q = float3(dc, 1.0);
        float w = dot(r2, q);
        if (w <= 0.0) return float4(0.0);
        float2 c = float2(dot(r0, q), dot(r1, q)) / w;
        float4 s = seed.sample(seed.transform(float2((c.x - sm.x) * sm.z, (c.y - sm.y) * sm.w)));
        if (s.b < 0.5) return float4(0.0);
        float2 uv = s.rg;
        float2 p, pu, pv;
        for (int k = 0; k < 7; k++) {
            patchEval(uv, cx0, cx1, cx2, cx3, cy0, cy1, cy2, cy3, p, pu, pv);
            float2 r = c - p;
            float det = pu.x * pv.y - pv.x * pu.y;
            if (abs(det) < 1e-12) break;
            uv += float2(pv.y * r.x - pv.x * r.y, -pu.y * r.x + pu.x * r.y) / det;
        }
        patchEval(uv, cx0, cx1, cx2, cx3, cy0, cy1, cy2, cy3, p, pu, pv);
        if (length(c - p) > tol) return float4(0.0);
        float det = pu.x * pv.y - pv.x * pu.y;
        // where the extended polynomial folds back over itself (turned inside out): nothing
        if (abs(det) < 1e-12 || det * orient <= 0.0) return float4(0.0);
        float4 acc = float4(0.0);
        for (int j = 0; j < 2; j++) {
            for (int i = 0; i < 2; i++) {
                float3 qt = float3(dc + float2(float(i) - 0.5, float(j) - 0.5) * 0.5, 1.0);
                float wt = dot(r2, qt);
                if (wt <= 0.0) continue;
                float2 ct = float2(dot(r0, qt), dot(r1, qt)) / wt - c;
                float2 dt = float2(pv.y * ct.x - pv.x * ct.y, -pu.y * ct.x + pu.x * ct.y) / det;
                // near a crease the local inverse blows up: keep the taps close to the pixel
                if (length(dt) * sqrt(abs(det)) > 4.0 * length(ct) + 1e-3) dt = float2(0.0);
                float2 t = uv + dt;
                // half-open, so a tap on a split line between two patches counts once
                if (t.x < dom.x || t.y < dom.y || t.x >= dom.z || t.y >= dom.w) continue;
                float3 t3 = float3(t, 1.0);
                acc += src.sample(src.transform(float2(dot(sa, t3), dot(sb, t3))));
            }
        }
        return acc * 0.25;
    }

    // A split warp's patches added up: where two patches' extended polynomials both claim a tap
    // next to a bent split line, scale back to full coverage.
    [[stitchable]] float4 docClampAlpha(coreimage::sampler s, coreimage::destination dest) {
        float4 c = s.sample(s.coord());
        return c.a > 1.0 ? c / c.a : c;
    }

    // The other way: output px → uv (a0, a1) → content px through the patch → source px through
    // the projective placement (p0..p2). What a linked mask's image-reading items look at.
    [[stitchable]] float4 docPatchPull(coreimage::sampler src, float3 a0, float3 a1,
                                       float4 cx0, float4 cx1, float4 cx2, float4 cx3,
                                       float4 cy0, float4 cy1, float4 cy2, float4 cy3,
                                       float3 p0, float3 p1, float3 p2, coreimage::destination dest) {
        float3 q = float3(dest.coord(), 1.0);
        float2 uv = float2(dot(a0, q), dot(a1, q));
        float2 p, pu, pv;
        patchEval(uv, cx0, cx1, cx2, cx3, cy0, cy1, cy2, cy3, p, pu, pv);
        float3 c = float3(p, 1.0);
        float w = dot(p2, c);
        if (w <= 0.0) return float4(0.0);
        return src.sample(src.transform(float2(dot(p0, c), dot(p1, c)) / w));
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon document kernel: docPatchWarp\n" + source)
            for k in ks { compiled[k.name] = k }
        } catch {
            fatalError("Warp kernels failed to compile: \(error)")
        }
        guard let k = compiled[name] else { fatalError("No kernel \(name)") }
        return k
    }

    /// The control points as kernel arguments: x per row (4), then y per row (4).
    static func controlArgs(_ W: WarpPatch) -> [CIVector] {
        let xs = (0..<4).map { j in CIVector(x: W.p[j * 4].x, y: W.p[j * 4 + 1].x, z: W.p[j * 4 + 2].x, w: W.p[j * 4 + 3].x) }
        let ys = (0..<4).map { j in CIVector(x: W.p[j * 4].y, y: W.p[j * 4 + 1].y, z: W.p[j * 4 + 2].y, w: W.p[j * 4 + 3].y) }
        return xs + ys
    }

    static func rows(_ M: Matrix3) -> [CIVector] {
        let n = M.normalized.m
        return [CIVector(x: n[0], y: n[1], z: n[2]), CIVector(x: n[3], y: n[4], z: n[5]), CIVector(x: n[6], y: n[7], z: n[8])]
    }

    /// Places `img` through a warp:
    /// - `W`: the patch in content px (uv → warped content px);
    /// - `uvToSource`: uv → `img`'s CI px;
    /// - `P`: warped content px → output CI px (the placement at the render scale, projective);
    /// - `domain`: the uv range drawn (the content box, or more for a raster that overhangs it).
    /// Drawn over `extent` where the patch lands. `sourceRect` bounds what is read.
    static func apply(_ img: CIImage, patch W: WarpPatch, uvToSource: CGAffineTransform, contentToOutput P: Matrix3,
                      domain: CGRect, extent: CGRect, sourceRect: CGRect? = nil) -> CIImage {
        let src = sourceRect ?? img.extent
        guard !extent.isEmpty, !extent.isNull, !src.isInfinite, !src.isEmpty else { return CIImage.empty() }
        let seed = Seed(patch: W, domain: domain)
        // where it lands
        let landed = seed.outline.compactMap { P.map($0) }
        guard landed.count > 2 else { return CIImage.empty() }
        let out = Quad.bounds(landed).insetBy(dx: -3, dy: -3).integral.intersection(extent)
        guard !out.isEmpty, !out.isNull else { return CIImage.empty() }
        let inv = rows(P.inverse())
        let roi = src.insetBy(dx: -2, dy: -2)
        let seedImg = seed.image
        let seedRect = seedImg.extent
        let a = uvToSource
        // Newton's tolerance: half an output px, in content px (at least 0.05)
        let tol = Float(max(0.05, 0.5 / max(scaleOf(P, at: seed.centre), 1e-6)))
        let mid = W.eval(0.5, 0.5)
        let orient: Float = mid.du.x * mid.dv.y - mid.dv.x * mid.du.y >= 0 ? 1 : -1
        var args: [Any] = [img, seedImg]
        args += inv
        args += controlArgs(W)
        args += [CIVector(x: a.a, y: a.c, z: a.tx), CIVector(x: a.b, y: a.d, z: a.ty),
                 CIVector(x: seed.origin.x, y: seed.origin.y, z: seed.scale.x, w: seed.scale.y),
                 CIVector(x: domain.minX, y: domain.minY, z: domain.maxX, w: domain.maxY), tol, orient]
        return kernel("docPatchWarp").apply(extent: out, roiCallback: { i, _ in i == 0 ? roi : seedRect }, arguments: args)?
            .cropped(to: out) ?? CIImage.empty()
    }

    /// A split warp (WarpMesh): each patch placed on its own over its part of the uv domain, the
    /// results added (each output tap lands in exactly one patch's part, so the seams don't show).
    /// `domain` is the global uv range drawn; the outer patches reach to its edges.
    static func apply(_ img: CIImage, mesh M: WarpMesh, uvToSource: CGAffineTransform, contentToOutput P: Matrix3,
                      domain: CGRect, extent: CGRect, sourceRect: CGRect? = nil) -> CIImage {
        if let W = M.single { return apply(img, patch: W, uvToSource: uvToSource, contentToOutput: P, domain: domain, extent: extent, sourceRect: sourceRect) }
        var out: CIImage?
        for r in 0..<M.rows {
            for c in 0..<M.columns {
                let u0 = M.us[c], u1 = M.us[c + 1], v0 = M.vs[r], v1 = M.vs[r + 1]
                // local uv → global uv
                let toGlobal = CGAffineTransform(a: u1 - u0, b: 0, c: 0, d: v1 - v0, tx: u0, ty: v0)
                let gx0 = c == 0 ? Double(domain.minX) : u0, gx1 = c == M.columns - 1 ? Double(domain.maxX) : u1
                let gy0 = r == 0 ? Double(domain.minY) : v0, gy1 = r == M.rows - 1 ? Double(domain.maxY) : v1
                let dom = CGRect(x: (gx0 - u0) / (u1 - u0), y: (gy0 - v0) / (v1 - v0),
                                 width: (gx1 - gx0) / (u1 - u0), height: (gy1 - gy0) / (v1 - v0))
                let part = apply(img, patch: M.patch(c, r), uvToSource: toGlobal.concatenating(uvToSource), contentToOutput: P,
                                 domain: dom, extent: extent, sourceRect: sourceRect)
                out = out.map { part.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? part
            }
        }
        guard let sum = out else { return CIImage.empty() }
        let e = sum.extent.intersection(extent)
        guard !e.isNull, !e.isEmpty else { return CIImage.empty() }
        return kernel("docClampAlpha").apply(extent: e, roiCallback: { _, r in r }, arguments: [sum])?.cropped(to: e) ?? sum.cropped(to: extent)
    }

    /// `pull` through a split warp: each patch over the part of `extent` its uv range covers.
    static func pull(_ img: CIImage, mesh M: WarpMesh, destToUV: CGAffineTransform, contentToSource P: Matrix3, extent: CGRect) -> CIImage {
        if let W = M.single { return pull(img, patch: W, destToUV: destToUV, contentToSource: P, extent: extent) }
        let toDest = destToUV.inverted()
        var out = CIImage.empty()
        for r in 0..<M.rows {
            for c in 0..<M.columns {
                let u0 = M.us[c], u1 = M.us[c + 1], v0 = M.vs[r], v1 = M.vs[r + 1]
                // the part of the destination this patch covers (outer patches to the extent's edges), on whole px
                let q = [CGPoint(x: u0, y: v0), CGPoint(x: u1, y: v0), CGPoint(x: u1, y: v1), CGPoint(x: u0, y: v1)].map { $0.applying(toDest) }
                var x0 = q.map(\.x).min()!.rounded(), x1 = q.map(\.x).max()!.rounded()
                var y0 = q.map(\.y).min()!.rounded(), y1 = q.map(\.y).max()!.rounded()
                // which dest edges are the box's outer ones (destToUV may flip an axis)
                let flipX = toDest.a < 0, flipY = toDest.d < 0
                if (c == 0 && !flipX) || (c == M.columns - 1 && flipX) { x0 = extent.minX }
                if (c == M.columns - 1 && !flipX) || (c == 0 && flipX) { x1 = extent.maxX }
                if (r == 0 && !flipY) || (r == M.rows - 1 && flipY) { y0 = extent.minY }
                if (r == M.rows - 1 && !flipY) || (r == 0 && flipY) { y1 = extent.maxY }
                let sub = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).intersection(extent)
                guard !sub.isNull, !sub.isEmpty else { continue }
                let toLocal = CGAffineTransform(a: 1 / (u1 - u0), b: 0, c: 0, d: 1 / (v1 - v0), tx: -u0 / (u1 - u0), ty: -v0 / (v1 - v0))
                let part = pull(img, patch: M.patch(c, r), destToUV: destToUV.concatenating(toLocal), contentToSource: P, extent: sub)
                out = part.composited(over: out)
            }
        }
        return out.cropped(to: extent)
    }

    /// The other way: an image of the output space (`img`, e.g. the canvas at scale) seen in the
    /// content's own space: each px of `extent` → uv (`destToUV`) → warped content px (`W`) →
    /// `img`'s CI px (`P`).
    static func pull(_ img: CIImage, patch W: WarpPatch, destToUV: CGAffineTransform, contentToSource P: Matrix3, extent: CGRect) -> CIImage {
        guard !extent.isEmpty, !extent.isNull else { return CIImage.empty() }
        let a = destToUV
        var args: [Any] = [img, CIVector(x: a.a, y: a.c, z: a.tx), CIVector(x: a.b, y: a.d, z: a.ty)]
        args += controlArgs(W)
        args += rows(P)
        let roi = img.extent.isInfinite ? extent.insetBy(dx: -1e5, dy: -1e5) : img.extent
        // a pixel over, so that the crop is a real one: a kernel's own extent alone lets its edge run on over what is beside it
        return kernel("docPatchPull").apply(extent: extent.insetBy(dx: -1, dy: -1), roiCallback: { _, _ in roi }, arguments: args)?.cropped(to: extent) ?? CIImage.empty()
    }

    /// Output px per content px of `P` near `p` (geometric mean).
    static func scaleOf(_ P: Matrix3, at p: CGPoint) -> Double {
        let t = P.tangent(at: p)
        return Double(abs(t.a * t.d - t.b * t.c)).squareRoot()
    }

    /// The seed lookup: the tessellated patch rasterised into a small grid over its bounds (in
    /// content px), holding the (u, v) under each cell; cells next to the patch are filled from their
    /// neighbours so pixels at the very edge still find their way.
    struct Seed {
        var image: CIImage
        /// Content px → seed px: (c − origin) × scale.
        var origin: CGPoint
        var scale: CGPoint
        /// The domain's outline and a few inner points, in content px.
        var outline: [CGPoint]
        var centre: CGPoint

        init(patch W: WarpPatch, domain: CGRect, grid: Int = 32, size n: Int = 96) {
            let g = grid
            var pts = [CGPoint](repeating: .zero, count: (g + 1) * (g + 1))
            var uvs = [CGPoint](repeating: .zero, count: (g + 1) * (g + 1))
            var b = CGRect.null
            for j in 0...g {
                for i in 0...g {
                    let uv = CGPoint(x: domain.minX + domain.width * CGFloat(i) / CGFloat(g), y: domain.minY + domain.height * CGFloat(j) / CGFloat(g))
                    let p = W.point(Double(uv.x), Double(uv.y))
                    pts[j * (g + 1) + i] = p; uvs[j * (g + 1) + i] = uv
                    b = b.union(CGRect(origin: p, size: .zero))
                }
            }
            var ol: [CGPoint] = []
            for i in 0...g { ol.append(pts[i]); ol.append(pts[g * (g + 1) + i]); ol.append(pts[i * (g + 1)]); ol.append(pts[i * (g + 1) + g]) }
            // inner points too (a twist or fisheye can push the inside past the outline)
            for j in stride(from: 0, through: g, by: 4) { for i in stride(from: 0, through: g, by: 4) { ol.append(pts[j * (g + 1) + i]) } }
            outline = ol
            centre = W.point(Double(domain.midX), Double(domain.midY))
            let pad = max(b.width, b.height) * 0.02 + 1
            b = b.insetBy(dx: -pad, dy: -pad)
            let sc = CGPoint(x: CGFloat(n) / max(b.width, 1e-6), y: CGFloat(n) / max(b.height, 1e-6))
            origin = b.origin
            scale = sc
            // rasterise the triangles: cell (i, j) of the seed is CI px (i, j); memory row n−1−j
            var buf = [Float](repeating: 0, count: n * n * 4)
            func put(_ i: Int, _ j: Int, _ uv: CGPoint) {
                let o = ((n - 1 - j) * n + i) * 4
                buf[o] = Float(uv.x); buf[o + 1] = Float(uv.y); buf[o + 2] = 1; buf[o + 3] = 1
            }
            let bmin = b.origin
            func seedPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - bmin.x) * sc.x, y: (p.y - bmin.y) * sc.y) }
            func tri(_ a: Int, _ bb: Int, _ c: Int) {
                let A = seedPoint(pts[a]), B = seedPoint(pts[bb]), C = seedPoint(pts[c])
                let den = Double((B.y - C.y) * (A.x - C.x) + (C.x - B.x) * (A.y - C.y))
                guard abs(den) > 1e-12 else { return }
                let x0 = max(0, Int(floor(min(A.x, B.x, C.x)))), x1 = min(n - 1, Int(ceil(max(A.x, B.x, C.x))))
                let y0 = max(0, Int(floor(min(A.y, B.y, C.y)))), y1 = min(n - 1, Int(ceil(max(A.y, B.y, C.y))))
                guard x0 <= x1, y0 <= y1 else { return }
                let ua = uvs[a], ub = uvs[bb], uc = uvs[c]
                for j in y0...y1 {
                    for i in x0...x1 {
                        let px = Double(i) + 0.5, py = Double(j) + 0.5
                        let l1 = (Double(B.y - C.y) * (px - Double(C.x)) + Double(C.x - B.x) * (py - Double(C.y))) / den
                        let l2 = (Double(C.y - A.y) * (px - Double(C.x)) + Double(A.x - C.x) * (py - Double(C.y))) / den
                        let l3 = 1 - l1 - l2
                        guard l1 >= -1e-6, l2 >= -1e-6, l3 >= -1e-6 else { continue }
                        put(i, j, CGPoint(x: Double(ua.x) * l1 + Double(ub.x) * l2 + Double(uc.x) * l3,
                                          y: Double(ua.y) * l1 + Double(ub.y) * l2 + Double(uc.y) * l3))
                    }
                }
            }
            // cells outside the content box first: where the extended polynomial folds back over the
            // box, the box's own (u, v) wins
            var cells: [(o: Double, a: Int)] = []
            for j in 0..<g {
                for i in 0..<g {
                    let a = j * (g + 1) + i
                    let c = CGPoint(x: (uvs[a].x + uvs[a + g + 2].x) / 2, y: (uvs[a].y + uvs[a + g + 2].y) / 2)
                    let o = max(0, -Double(c.x), Double(c.x) - 1) + max(0, -Double(c.y), Double(c.y) - 1)
                    cells.append((o, a))
                }
            }
            for c in cells.sorted(by: { $0.o > $1.o }) {
                tri(c.a, c.a + 1, c.a + g + 2)
                tri(c.a, c.a + g + 2, c.a + g + 1)
            }
            // grow by two cells: pixels at the edge (centre just outside a triangle) get a seed
            for _ in 0..<2 {
                let prev = buf
                for j in 0..<n {
                    for i in 0..<n {
                        let o = (j * n + i) * 4
                        guard prev[o + 2] < 0.5 else { continue }
                        search: for dj in -1...1 {
                            for di in -1...1 {
                                let ii = i + di, jj = j + dj
                                guard ii >= 0, jj >= 0, ii < n, jj < n else { continue }
                                let q = (jj * n + ii) * 4
                                if prev[q + 2] > 0.5 {
                                    buf[o] = prev[q]; buf[o + 1] = prev[q + 1]; buf[o + 2] = 1; buf[o + 3] = 1
                                    break search
                                }
                            }
                        }
                    }
                }
            }
            let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
            image = CIImage(bitmapData: data, bytesPerRow: n * 16, size: CGSize(width: n, height: n), format: .RGBAf, colorSpace: nil)
                .samplingNearest()
        }
    }
}
