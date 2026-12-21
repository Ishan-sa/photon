import CoreGraphics
import CoreImage
import Foundation

// Rendering Liquify: one Core Image kernel looks up each output pixel's offset in the mesh (a small
// float image, one pixel per node, sampled bilinearly) and samples the content there. The mesh
// spans the layer's bounds as they are now (the whole canvas for layers without bounds), so the
// distortion follows the layer when it moves or scales; offsets scale with it and with the render
// scale, so a preview at 25% looks like the export scaled down.

public enum LiquifyRender {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    // frame: the mesh's rectangle (x, y, w, h; working space, y up); grid: nodes across, down;
    // k: working px per mesh px (x, y). Mesh offsets are mesh px, y down.
    [[stitchable]] float4 lqWarp(coreimage::sampler src, coreimage::sampler mesh, float4 frame, float2 grid, float2 k,
                                 coreimage::destination dest) {
        float2 p = dest.coord();
        float2 uv = (p - frame.xy) / frame.zw;
        if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) { return src.sample(src.transform(p)); }
        float2 m = float2(uv.x * (grid.x - 1.0) + 0.5, uv.y * (grid.y - 1.0) + 0.5);
        float4 d = mesh.sample(mesh.transform(m));
        return src.sample(src.transform(p + float2(d.x * k.x, -d.y * k.y)));
    }
    """

    nonisolated(unsafe) private static var compiled: CIKernel?
    private static let lock = NSLock()

    static var kernel: CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon liquify kernel\n" + source)
            guard let k = ks.first(where: { $0.name == "lqWarp" }) else { fatalError("No liquify kernel") }
            compiled = k
            return k
        } catch {
            fatalError("Liquify kernel failed to compile: \(error)")
        }
    }

    /// The mesh as a float image (cols × rows; red = dx, green = dy), row 0 at the top.
    public static func meshImage(_ m: LiquifyMesh) -> CIImage {
        var px = [Float](repeating: 0, count: m.nodeCount * 4)
        let o = m.effectiveOffsets
        for n in 0..<m.nodeCount {
            px[n * 4] = o[n * 2]; px[n * 4 + 1] = o[n * 2 + 1]; px[n * 4 + 3] = 1
        }
        let data = px.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(bitmapData: data, bytesPerRow: m.cols * 16, size: CGSize(width: m.cols, height: m.rows), format: .RGBAf, colorSpace: nil)
    }

    /// `image` liquified by `mesh` laid over `frame` (working space, y up), over `extent`.
    /// Pixels the mesh pulls from beyond `image` repeat its edge.
    public static func apply(_ mesh: LiquifyMesh, to image: CIImage, frame: CGRect, extent: CGRect) -> CIImage {
        guard !mesh.isIdentity, frame.width >= 1, frame.height >= 1 else { return image }
        let kx = frame.width / mesh.width, ky = frame.height / mesh.height
        let reach = mesh.maxOffset * max(kx, ky) + 2
        let src = image.extent.isInfinite ? image : clampEdge(image)
        let meshImg = meshImage(mesh)
        let meshExtent = meshImg.extent
        let out = kernel.apply(extent: extent, roiCallback: { i, r in
            i == 0 ? r.insetBy(dx: -reach, dy: -reach) : meshExtent
        }, arguments: [src, meshImg, CIVector(cgRect: frame), CIVector(x: CGFloat(mesh.cols), y: CGFloat(mesh.rows)),
                       CIVector(x: kx, y: ky)])
        return out?.cropped(to: extent) ?? image
    }

    /// The image extended past its extent by repeating its border (one px in, so a partly covered
    /// edge row doesn't fade).
    static func clampEdge(_ img: CIImage) -> CIImage {
        let e = img.extent
        let r = e.width > 4 && e.height > 4 ? e.insetBy(dx: 1, dy: 1) : e
        return img.cropped(to: r).clampedToExtent()
    }

    // MARK: Where the mesh sits

    /// The rectangle the layer's mesh spans, document px (top-left origin): the layer's bounds,
    /// or the canvas for layers without bounds (pixel layers).
    public static func meshRect(of l: DocLayer, in doc: PhotonDocument) -> CGRect {
        let canvas = CGRect(x: 0, y: 0, width: doc.canvas.width, height: doc.canvas.height)
        guard let b = DocumentRenderer.bounds(of: l, in: doc), b.width >= 1, b.height >= 1, b.width.isFinite, b.height.isFinite else { return canvas }
        return b
    }

    /// `meshRect` in a render's working space at `scale` (y up).
    public static func frame(of l: DocLayer, in doc: PhotonDocument, scale: CGFloat) -> CGRect {
        let b = meshRect(of: l, in: doc), H = CGFloat(doc.canvas.height)
        return CGRect(x: b.minX * scale, y: (H - b.maxY) * scale, width: b.width * scale, height: b.height * scale)
    }

    /// A new identity mesh for the layer (its bounds now).
    public static func newMesh(for l: DocLayer, in doc: PhotonDocument) -> LiquifyMesh {
        let r = meshRect(of: l, in: doc)
        return LiquifyMesh(width: r.width, height: r.height)
    }

    /// Document px → mesh px for the layer (the mesh may have been made when the layer was
    /// another size).
    public static func toMesh(_ p: CGPoint, _ mesh: LiquifyMesh, rect: CGRect) -> CGPoint {
        CGPoint(x: (p.x - rect.minX) * mesh.width / rect.width, y: (p.y - rect.minY) * mesh.height / rect.height)
    }

    /// Mesh px per document px (x), to size the brush.
    public static func meshScale(_ mesh: LiquifyMesh, rect: CGRect) -> Double { mesh.width / max(rect.width, 1) }
}

extension SmartFilterEngine {
    /// The Liquify smart filter: `layerFrame` (the layer's unclipped bounds) when the compositor
    /// knows it, else the clipped bounds.
    static func liquify(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> CIImage {
        guard let m = f.liquify, !m.isIdentity else { return img }
        let frame = ctx.layerFrame ?? ctx.bounds
        return LiquifyRender.apply(m, to: img.cropped(to: ctx.extent), frame: frame, extent: ctx.extent)
    }
}
