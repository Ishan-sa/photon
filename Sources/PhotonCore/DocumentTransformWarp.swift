import CoreImage
import Foundation

/// Projective placement of a layer's raster (and its linked mask) on the canvas, for layers with
/// Skew / Distort / Perspective (owner: transform agent). Core Image px, y up.
enum DocWarp {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    // Output px → source px through the inverse homography (rows r0..r2), 4 taps per pixel so
    // squeezed areas don't shimmer. Outside the source (or behind the horizon): transparent.
    [[stitchable]] float4 docProjWarp(coreimage::sampler src, float3 r0, float3 r1, float3 r2, coreimage::destination dest) {
        float2 dc = dest.coord();
        float4 acc = float4(0.0);
        for (int j = 0; j < 2; j++) {
            for (int i = 0; i < 2; i++) {
                float3 q = float3(dc + float2(float(i) - 0.5, float(j) - 0.5) * 0.5, 1.0);
                float w = dot(r2, q);
                if (w > 0.0) {
                    float2 s = float2(dot(r0, q), dot(r1, q)) / w;
                    acc += src.sample(src.transform(s));
                }
            }
        }
        return acc * 0.25;
    }
    """

    nonisolated(unsafe) private static var compiled: CIKernel?
    private static let lock = NSLock()

    static var kernel: CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon document kernel: docProjWarp\n" + source)
            guard let k = ks.first(where: { $0.name == "docProjWarp" }) else { fatalError("No kernel docProjWarp") }
            compiled = k
            return k
        } catch {
            fatalError("Document warp kernel failed to compile: \(error)")
        }
    }

    /// `img` mapped by `P` (its CI px → output CI px), drawn over `extent`. `sourceRect` bounds
    /// what is read (defaults to the image's extent; give one for clamped, infinite images).
    static func apply(_ img: CIImage, _ P: Matrix3, extent: CGRect, sourceRect: CGRect? = nil) -> CIImage {
        let src = sourceRect ?? img.extent
        guard !extent.isEmpty, !extent.isNull, !src.isInfinite else { return CIImage.empty() }
        // only where the source lands
        let landed = [CGPoint(x: src.minX, y: src.minY), CGPoint(x: src.maxX, y: src.minY),
                      CGPoint(x: src.maxX, y: src.maxY), CGPoint(x: src.minX, y: src.maxY)].compactMap { P.map($0) }
        var out = extent
        if landed.count == 4 { out = Quad.bounds(landed).insetBy(dx: -2, dy: -2).integral.intersection(extent) }
        guard !out.isEmpty, !out.isNull else { return CIImage.empty() }
        let inv = P.inverse().normalized.m
        let roi = src.insetBy(dx: -2, dy: -2)
        return kernel.apply(extent: out, roiCallback: { _, _ in roi },
                            arguments: [img, CIVector(x: inv[0], y: inv[1], z: inv[2]), CIVector(x: inv[3], y: inv[4], z: inv[5]),
                                        CIVector(x: inv[6], y: inv[7], z: inv[8])])?.cropped(to: out) ?? CIImage.empty()
    }
}
