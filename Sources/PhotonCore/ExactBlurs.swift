import CoreGraphics
import CoreImage
import Foundation

// Box Blur, Motion Blur and Mosaic as averages of exactly the pixels their settings name.
//
// The Core Image filters they were first built on measure differently:
//  - CIBoxBlur's inputRadius is the width of the box, rounded down to an odd number: Radius 4
//    averaged 3 × 3 pixels instead of 9 × 9, and a mosaic's cells were sampled from half a cell.
//  - CIMotionBlur is a Gaussian whose spread is its radius: Distance 20 smeared nearly 80 px,
//    most in the middle, instead of 20 evenly.
// A filter saved before this keeps that look (`SmartFilter.version` 1, `hasOldLook`).

enum ExactBlurs {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    // The mean over [p − w/2, p + w/2] along `d` (a unit vector), partly covered ends counted in part.
    [[stitchable]] float4 xbLine(coreimage::sampler src, float2 d, float w, coreimage::destination dest) {
        float2 p = dest.coord();
        float h = w * 0.5;
        int k = int(ceil(h - 0.5));
        float4 acc = float4(0.0);
        for (int i = -k; i <= k; i++) {
            float c = clamp(h + 0.5 - abs(float(i)), 0.0, 1.0);
            acc += src.sample(src.transform(p + d * float(i))) * c;
        }
        return acc / w;
    }

    // The mean of `n` samples `gap` px apart along `d`, centred: with xbLine over `gap` before it, one even streak.
    [[stitchable]] float4 xbComb(coreimage::sampler src, float2 d, float gap, float n, coreimage::destination dest) {
        float2 p = dest.coord();
        int N = int(n + 0.5);
        float4 acc = float4(0.0);
        for (int i = 0; i < N; i++) { acc += src.sample(src.transform(p + d * gap * (float(i) - 0.5 * float(N - 1)))); }
        return acc / float(N);
    }

    // A box between two odd widths: how much of the wider one.
    [[stitchable]] float4 xbMix(coreimage::sample_t a, coreimage::sample_t b, float t) { return mix(a, b, t); }

    // Mosaic, one pixel per cell: the mean of the columns (axis 0) or rows (axis 1) a cell covers.
    // `o` is where cell 0 starts, `cell` its size (rows run down from o), `lo`…`hi` the picture's own range.
    [[stitchable]] float4 xbCells(coreimage::sampler src, float axis, float o, float cell, float lo, float hi, coreimage::destination dest) {
        float2 p = dest.coord();
        bool across = axis < 0.5;
        float n = floor(across ? p.x : p.y);
        float a = across ? o + n * cell : o - (n + 1.0) * cell, b = a + cell;
        a = max(a, lo); b = min(b, hi);
        if (b <= a) { return float4(0.0); }
        float4 acc = float4(0.0);
        for (int i = int(floor(a)); float(i) < b; i++) {
            float c = min(b, float(i) + 1.0) - max(a, float(i));
            float2 q = across ? float2(float(i) + 0.5, p.y) : float2(p.x, float(i) + 0.5);
            acc += src.sample(src.transform(q)) * c;
        }
        return acc / (b - a);
    }

    // The cells laid out again.
    [[stitchable]] float4 xbTiles(coreimage::sampler cells, float2 o, float cell, coreimage::destination dest) {
        float2 p = dest.coord();
        return cells.sample(cells.transform(float2(floor((p.x - o.x) / cell) + 0.5, floor((o.y - p.y) / cell) + 0.5)));
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon exact blur kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch { fatalError("Exact blur kernels failed to compile: \(error)") }
    }

    /// The mean of the (2r + 1)² pixels round each one, for `r` document px at render scale `s`.
    /// `img` is unbounded (its edge pixels repeated).
    static func box(_ img: CIImage, radius r: CGFloat, scale s: CGFloat, extent: CGRect) -> CIImage {
        let w = (2 * r + 1) * s
        guard w > 1.01 else { return img.cropped(to: extent) }
        // CIBoxBlur is exact, and quick at any size, for odd widths; a reduced preview falls between two
        let odd = CGFloat(Int((w - 1) / 2 + 0.001)) * 2 + 1, t = (w - odd) / 2
        func blur(_ w: CGFloat) -> CIImage { w < 2 ? img.cropped(to: extent) : img.applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: w]).cropped(to: extent) }
        guard t > 0.01 else { return blur(odd) }
        return (kernel("xbMix") as? CIColorKernel)?.apply(extent: extent, arguments: [blur(odd), blur(odd + 2), t]) ?? blur(odd)
    }

    /// An even streak `d` px long at `angle` (radians, y up). `img` is unbounded.
    static func motion(_ img: CIImage, distance d: CGFloat, angle: CGFloat, extent: CGRect) -> CIImage {
        guard d > 1.01 else { return img.cropped(to: extent) }
        // long ones in two steps: short streaks, then a row of those end to end
        let n = d <= 24 ? 1 : d.squareRoot().rounded(), gap = d / n
        let dir = CIVector(x: cos(angle), y: sin(angle))
        func reach(_ r: CGRect, _ l: CGFloat) -> CGRect { r.insetBy(dx: -(l / 2 * abs(cos(angle)) + 2), dy: -(l / 2 * abs(sin(angle)) + 2)) }
        let e = n > 1 ? reach(extent, d) : extent
        guard let line = kernel("xbLine").apply(extent: e, roiCallback: { _, r in reach(r, gap) }, arguments: [img, dir, gap]) else { return img.cropped(to: extent) }
        guard n > 1 else { return line }
        return kernel("xbComb").apply(extent: extent, roiCallback: { _, r in reach(r, d) }, arguments: [line, dir, gap, n]) ?? line.cropped(to: extent)
    }

    /// Square cells of `cell` px from the top-left corner `o`, each its pixels' mean; a cell cut
    /// off by the edge of the picture is the mean of what's left of it.
    static func mosaic(_ img: CIImage, cell: CGFloat, corner o: CGPoint, extent: CGRect) -> CIImage {
        let src = img.cropped(to: extent)
        guard cell > 1.01, let b = cells(src, cell: cell, corner: o, extent: extent),
              let out = kernel("xbTiles").apply(extent: extent, roiCallback: { _, r in
                  CGRect(x: ((r.minX - o.x) / cell).rounded(.down), y: ((o.y - r.maxY) / cell).rounded(.down),
                         width: (r.width / cell).rounded(.up) + 1, height: (r.height / cell).rounded(.up) + 1)
              }, arguments: [b.samplingNearest(), CIVector(x: o.x, y: o.y), cell]) else { return src }
        return out
    }

    /// One px for each of those cells, its mean: cell (0, 0) at the corner, columns to the right, rows down (at y 0, 1, 2…).
    static func cells(_ src: CIImage, cell: CGFloat, corner o: CGPoint, extent: CGRect) -> CIImage? {
        let c0 = ((extent.minX - o.x) / cell).rounded(.down), c1 = ((extent.maxX - o.x) / cell).rounded(.up)
        let r0 = ((o.y - extent.maxY) / cell).rounded(.down), r1 = ((o.y - extent.minY) / cell).rounded(.up)
        let columns = CGRect(x: c0, y: extent.minY, width: max(c1 - c0, 1), height: extent.height)
        let cells = CGRect(x: c0, y: r0, width: max(c1 - c0, 1), height: max(r1 - r0, 1))
        guard let a = kernel("xbCells").apply(extent: columns, roiCallback: { _, r in
                  CGRect(x: o.x + r.minX.rounded(.down) * cell - 1, y: r.minY, width: (r.width.rounded(.up) + 1) * cell + 2, height: r.height)
              }, arguments: [src, 0.0, o.x, cell, extent.minX, extent.maxX]),
              let b = kernel("xbCells").apply(extent: cells, roiCallback: { _, r in
                  let top = o.y - r.minY.rounded(.down) * cell + 1, h = (r.height.rounded(.up) + 1) * cell + 2
                  return CGRect(x: r.minX, y: top - h, width: r.width, height: h)
              }, arguments: [a, 1.0, o.y, cell, extent.minY, extent.maxY]) else { return nil }
        return b
    }
}
