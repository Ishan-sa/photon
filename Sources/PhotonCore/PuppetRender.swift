import CoreGraphics
import CoreImage
import Foundation

// Rendering Puppet Warp (owner: track 3). The deformed mesh is rasterised on the CPU into a small
// float map over where it lands: each map pixel holds the mesh px it shows (barycentric through
// its triangle) and whether the mesh covers it. Triangles are drawn lowest Pin Depth first, so
// where the mesh folds over itself the deeper pin's part is on top. One kernel then samples the
// content through the map (bilinear: exact inside each triangle, which is affine). Like Liquify,
// the mesh spans the layer's bounds as they are now, so the warp follows the layer.

public enum PuppetRender {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    // frame: the mesh rect in working space (x, y, w, h; y up); k: working px per mesh px;
    // mr: the map's origin (mesh px), map px per mesh px, and its row count.
    [[stitchable]] float4 ppWarp(coreimage::sampler src, coreimage::sampler map, float4 frame, float2 k, float4 mr,
                                 coreimage::destination dest) {
        float2 p = dest.coord();
        float2 m = float2((p.x - frame.x) / k.x, (frame.y + frame.w - p.y) / k.y);
        float2 c = (m - mr.xy) * mr.z;
        float2 ms = map.size();
        if (c.x < 0.0 || c.y < 0.0 || c.x > ms.x || c.y > ms.y) return float4(0.0);
        float4 v = map.sample(map.transform(float2(c.x, mr.w - c.y)));
        if (v.b <= 0.001) return float4(0.0);
        float2 s = float2(frame.x + v.r * k.x, frame.y + frame.w - v.g * k.y);
        return src.sample(src.transform(s)) * min(v.b, 1.0);
    }
    """

    nonisolated(unsafe) private static var compiled: CIKernel?
    private static let lock = NSLock()

    static var kernel: CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon puppet warp kernel\n" + source)
            guard let k = ks.first(where: { $0.name == "ppWarp" }) else { fatalError("No puppet kernel") }
            compiled = k
            return k
        } catch {
            fatalError("Puppet Warp kernel failed to compile: \(error)")
        }
    }

    /// The backward map: (mesh px x, y, coverage) per map pixel over `origin` + size / `scale`.
    public struct Map: Sendable {
        public var origin: CGPoint
        /// Map px per mesh px.
        public var scale: Double
        public var width: Int, height: Int
        public var data: [Float]

        /// The mesh px shown at mesh point `q` (nil where the mesh doesn't reach).
        public func source(at q: CGPoint) -> CGPoint? {
            let x = Int((Double(q.x - origin.x) * scale).rounded(.down)), y = Int((Double(q.y - origin.y) * scale).rounded(.down))
            guard x >= 0, y >= 0, x < width, y < height else { return nil }
            let o = (y * width + x) * 4
            return data[o + 2] > 0.5 ? CGPoint(x: Double(data[o]), y: Double(data[o + 1])) : nil
        }
    }

    /// The map for a puppet (cached with the solve).
    public static func map(_ w: PuppetWarp, longSide: Int = 1536) -> Map {
        PuppetMapCache.shared.map(w, longSide: longSide)
    }

    static func build(_ w: PuppetWarp, longSide: Int) -> Map {
        let m = w.mesh
        let x = w.solved()
        var b = CGRect.null
        for p in x { b = b.union(CGRect(origin: p, size: .zero)) }
        if b.isNull { b = CGRect(x: 0, y: 0, width: w.width, height: w.height) }
        b = b.insetBy(dx: -m.spacing, dy: -m.spacing)
        let scale = min(Double(longSide) / max(Double(b.width), Double(b.height), 1), 2)
        let W = max(2, Int((Double(b.width) * scale).rounded(.up))), H = max(2, Int((Double(b.height) * scale).rounded(.up)))
        var data = [Float](repeating: 0, count: W * H * 4)
        // triangles by depth: each takes the depth of the pin nearest it (rest positions)
        let r = m.vertices
        var depth = [Int](repeating: 0, count: m.triangles.count)
        if w.pins.contains(where: { $0.depth != 0 }) {
            for (k, t) in m.triangles.enumerated() {
                let c = CGPoint(x: (r[t.0].x + r[t.1].x + r[t.2].x) / 3, y: (r[t.0].y + r[t.1].y + r[t.2].y) / 3)
                depth[k] = w.pins.min { hypot($0.rest.x - c.x, $0.rest.y - c.y) < hypot($1.rest.x - c.x, $1.rest.y - c.y) }?.depth ?? 0
            }
        }
        let order = m.triangles.indices.sorted { depth[$0] != depth[$1] ? depth[$0] < depth[$1] : $0 < $1 }
        func mp(_ p: CGPoint) -> CGPoint { CGPoint(x: (Double(p.x - b.minX)) * scale, y: (Double(p.y - b.minY)) * scale) }
        for k in order {
            let t = m.triangles[k]
            let A = mp(x[t.0]), B = mp(x[t.1]), C = mp(x[t.2])
            let den = Double((B.y - C.y) * (A.x - C.x) + (C.x - B.x) * (A.y - C.y))
            guard abs(den) > 1e-12 else { continue }
            let x0 = max(0, Int(floor(min(A.x, B.x, C.x)))), x1 = min(W - 1, Int(ceil(max(A.x, B.x, C.x))))
            let y0 = max(0, Int(floor(min(A.y, B.y, C.y)))), y1 = min(H - 1, Int(ceil(max(A.y, B.y, C.y))))
            guard x0 <= x1, y0 <= y1 else { continue }
            let ra = r[t.0], rb = r[t.1], rc = r[t.2]
            for j in y0...y1 {
                for i in x0...x1 {
                    let px = Double(i) + 0.5, py = Double(j) + 0.5
                    let l1 = (Double(B.y - C.y) * (px - Double(C.x)) + Double(C.x - B.x) * (py - Double(C.y))) / den
                    let l2 = (Double(C.y - A.y) * (px - Double(C.x)) + Double(A.x - C.x) * (py - Double(C.y))) / den
                    let l3 = 1 - l1 - l2
                    guard l1 >= -1e-6, l2 >= -1e-6, l3 >= -1e-6 else { continue }
                    let o = (j * W + i) * 4
                    data[o] = Float(Double(ra.x) * l1 + Double(rb.x) * l2 + Double(rc.x) * l3)
                    data[o + 1] = Float(Double(ra.y) * l1 + Double(rb.y) * l2 + Double(rc.y) * l3)
                    data[o + 2] = 1; data[o + 3] = 1
                }
            }
        }
        // grow the coordinates two px past the mesh (coverage stays 0 there) so the bilinear
        // lookup at the mesh's edge doesn't mix in (0, 0)
        for _ in 0..<2 {
            let prev = data
            for j in 0..<H {
                for i in 0..<W {
                    let o = (j * W + i) * 4
                    guard prev[o + 3] < 0.5 else { continue }
                    var sx: Float = 0, sy: Float = 0, n: Float = 0
                    for (di, dj) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        let ii = i + di, jj = j + dj
                        guard ii >= 0, jj >= 0, ii < W, jj < H else { continue }
                        let q = (jj * W + ii) * 4
                        if prev[q + 3] > 0.5 { sx += prev[q]; sy += prev[q + 1]; n += 1 }
                    }
                    if n > 0 { data[o] = sx / n; data[o + 1] = sy / n; data[o + 3] = 1 }
                }
            }
        }
        return Map(origin: b.origin, scale: scale, width: W, height: H, data: data)
    }

    /// `image` (working space) warped by `w`, whose mesh lies over `frame` (working space, y up).
    public static func apply(_ w: PuppetWarp, to image: CIImage, frame: CGRect, extent: CGRect) -> CIImage {
        guard !w.isIdentity, frame.width >= 1, frame.height >= 1 else { return image }
        let mp = map(w)
        let k = CGPoint(x: frame.width / w.width, y: frame.height / w.height)
        let mapImg = mp.data.withUnsafeBufferPointer { buf in
            CIImage(bitmapData: Data(buffer: buf), bytesPerRow: mp.width * 16, size: CGSize(width: mp.width, height: mp.height), format: .RGBAf, colorSpace: nil)
        }
        let src = image.extent.isInfinite ? image : image.clampedToExtent()
        let srcExtent = image.extent.isInfinite ? extent : image.extent
        let out = kernel.apply(extent: extent, roiCallback: { i, _ in i == 0 ? srcExtent : mapImg.extent },
                               arguments: [src, mapImg, CIVector(cgRect: frame), CIVector(x: k.x, y: k.y),
                                           CIVector(x: mp.origin.x, y: mp.origin.y, z: mp.scale, w: CGFloat(mp.height))])
        return out?.cropped(to: extent) ?? image
    }

    // MARK: Starting a puppet on a layer

    /// The layer's coverage over its mesh rect, at most `longSide` samples a side: its content
    /// as rendered with `filters` (the smart filters below the puppet), alpha > 5 %.
    public static func shape(of layerID: UUID, in doc: PhotonDocument, renderer: DocumentRenderer, filters: [SmartFilter],
                             longSide: Int = 160) -> PuppetShape? {
        guard let l = doc.layer(layerID) else { return nil }
        let rect = LiquifyRender.meshRect(of: l, in: doc)
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        let scale = min(CGFloat(longSide) / max(rect.width, rect.height), 1)
        guard let img = renderer.filterPreview(layerID, in: doc, filters: filters, scale: scale, rect: rect) else { return nil }
        let cols = max(1, Int((rect.width * scale).rounded())), rows = max(1, Int((rect.height * scale).rounded()))
        var px = [UInt8](repeating: 0, count: cols * rows * 4)
        let H = CGFloat(doc.canvas.height)
        let r = CGRect(x: rect.minX * scale, y: (H - rect.maxY) * scale, width: CGFloat(cols), height: CGFloat(rows))
        DocumentRenderer.context.render(img, toBitmap: &px, rowBytes: cols * 4, bounds: r, format: .RGBA8, colorSpace: nil)
        var bits = [UInt8](repeating: 0, count: cols * rows)
        for j in 0..<rows { for i in 0..<cols { bits[j * cols + i] = px[(j * cols + i) * 4 + 3] > 12 ? 1 : 0 } }
        return PuppetShape(cols: cols, rows: rows, bits: bits)
    }

    /// A new puppet for layer `id` (no pins yet).
    public static func newPuppet(for id: UUID, in doc: PhotonDocument, renderer: DocumentRenderer, filters: [SmartFilter]? = nil) -> PuppetWarp? {
        guard let l = doc.layer(id) else { return nil }
        let rect = LiquifyRender.meshRect(of: l, in: doc)
        let shape = Self.shape(of: id, in: doc, renderer: renderer, filters: filters ?? l.filters.filter { $0.kind != .puppetWarp }) ?? .full()
        return PuppetWarp(width: rect.width, height: rect.height, shape: shape)
    }

    /// Document px → mesh px for a puppet on a layer whose mesh rect is now `rect`.
    public static func toMesh(_ p: CGPoint, _ w: PuppetWarp, rect: CGRect) -> CGPoint {
        CGPoint(x: (p.x - rect.minX) * w.width / max(rect.width, 1e-9), y: (p.y - rect.minY) * w.height / max(rect.height, 1e-9))
    }

    public static func toDocument(_ p: CGPoint, _ w: PuppetWarp, rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + p.x * rect.width / w.width, y: rect.minY + p.y * rect.height / w.height)
    }

    // MARK: Pixel layers (destructive, as in Photoshop)

    /// Puppet Warp on a pixel layer: its pixels warped in place (a canvas-sized bitmap), as
    /// Photoshop does; masks, styles and the rest of the layer stay.
    public static func applyDestructively(_ w: PuppetWarp, to id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id) else { return }
        var solo = l
        solo.mask = nil; solo.vectorMask = nil; solo.styles = []; solo.blendIf = nil; solo.advancedBlending = nil
        solo.opacity = 1; solo.fill = 1; solo.blend = .normal; solo.visible = true; solo.clipped = false; solo.link = nil
        var f = SmartFilter(.puppetWarp)
        f.puppet = w
        solo.filters.append(f)
        let asset = try DocumentLayerOps.renderAsset(PhotonDocument(canvas: doc.canvas, layers: [solo]), ids: nil, renderer: renderer)
        var out = l
        out.content = DocumentLayerOps.bitmapLayer(asset: asset, name: l.name, canvas: doc.canvas).content
        out.filters = []; out.filterMask = nil
        ShapeGeometry.keepMasks(from: l, to: &out, in: doc, package: renderer.package)
        doc.update(id) { $0 = out }
    }
}

final class PuppetMapCache: @unchecked Sendable {
    static let shared = PuppetMapCache()
    private let lock = NSLock()
    private var cache: [Int: PuppetRender.Map] = [:]
    private var order: [Int] = []

    func map(_ w: PuppetWarp, longSide: Int) -> PuppetRender.Map {
        var h = Hasher(); h.combine(w); h.combine(longSide)
        let key = h.finalize()
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        let m = PuppetRender.build(w, longSide: longSide)
        lock.lock()
        cache[key] = m; order.append(key)
        if order.count > 12 { cache[order.removeFirst()] = nil }
        lock.unlock()
        return m
    }
}

extension SmartFilterEngine {
    /// The Puppet Warp smart filter, over the layer's bounds like Liquify.
    static func puppet(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> CIImage {
        guard let w = f.puppet, !w.isIdentity else { return img }
        let frame = ctx.layerFrame ?? ctx.bounds
        return PuppetRender.apply(w, to: img.cropped(to: ctx.extent), frame: frame, extent: ctx.extent)
    }
}
