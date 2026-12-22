import CoreGraphics
import CoreImage

/// A turned, skewed or enlarged picture placed by an affine transform, bilinear, as Core Image's own.
///
/// Core Image works out which part of a picture a render needs, and for a turned one leaves out
/// the neighbours that bilinear sampling reads at the region's edge. Nothing shows while it has
/// the whole picture on the GPU. When it uploads only that part (a large picture, or after some
/// hundred uploads, when its pool of surfaces is used up) the edge repeats instead, and the
/// canvas's outermost pixels came out up to 59 levels off, on one run and not on the next. This
/// kernel samples the four neighbours itself and asks for them.
///
/// An upright picture made larger changed at the same moment: its samples fell on slightly different
/// steps of the GPU's own filter, and all over it pixels moved by up to 2 levels under an Overlay.
enum TurnedPicture {
    static func place(_ img: CIImage, _ m: CGAffineTransform, extent: CGRect) -> CIImage {
        let plain = img.transformed(by: m)
        let e = img.extent, det = m.a * m.d - m.b * m.c
        guard m.b != 0 || m.c != 0 || abs(m.a) > 1.0001 || abs(m.d) > 1.0001, abs(det) > 1e-9, !e.isInfinite, !e.isEmpty else { return plain.cropped(to: extent) }
        // With a pixel of nothing round it: read again past its extent, Core Image repeats a kernel's outermost pixels.
        let n = m.inverted(), out = plain.extent.insetBy(dx: -1, dy: -1).integral.intersection(extent)
        guard !out.isEmpty else { return plain.cropped(to: extent) }
        return kernel.apply(extent: out, roiCallback: { _, r in
                                let q = r.applying(n).insetBy(dx: -1.5, dy: -1.5).intersection(e)
                                return q.isNull ? CGRect(origin: e.origin, size: CGSize(width: 1, height: 1)) : q
                            },
                            arguments: [img, CIVector(x: n.a, y: n.c, z: n.tx), CIVector(x: n.b, y: n.d, z: n.ty),
                                        CIVector(x: e.minX, y: e.minY, z: e.maxX, w: e.maxY)]) ?? plain.cropped(to: extent)
    }

    nonisolated(unsafe) private static let kernel: CIKernel = {
        let source = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[stitchable]] float4 turnedPicture(coreimage::sampler src, float3 rx, float3 ry, float4 box, coreimage::destination dest) {
            float3 d = float3(dest.coord(), 1.0);
            float2 p = float2(dot(rx, d), dot(ry, d)) - 0.5, i = floor(p), f = p - i;
            float4 o = float4(0.0);
            for (int y = 0; y < 2; y++) {
                for (int x = 0; x < 2; x++) {
                    float2 c = i + float2(x, y) + 0.5;
                    if (c.x < box.x || c.y < box.y || c.x > box.z || c.y > box.w) continue;      // nothing past the picture
                    o += src.sample(src.transform(c)) * (x == 0 ? 1.0 - f.x : f.x) * (y == 0 ? 1.0 - f.y : f.y);
                }
            }
            return o;
        }
        """
        do { return try CIKernel.kernels(withMetalString: source)[0] } catch { fatalError("Turned picture kernel failed to compile: \(error)") }
    }()
}
