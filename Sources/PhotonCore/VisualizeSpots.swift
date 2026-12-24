import CoreImage
import Foundation

/// The Remove tool's Visualize Spots: the photo as white outlines on black, so that dust shows as small rings and
/// dots. The threshold says how faint a change in brightness still shows (more: fainter ones, with more of everything else).
public enum VisualizeSpots {
    public static let defaultThreshold = 50.0

    public static func apply(_ img: CIImage, threshold: Double) -> CIImage {
        let ext = img.extent
        guard !ext.isEmpty, !ext.isInfinite, let k = kernel("spotLight"), let v = kernel("spotView") else { return img }
        // how far across a spot's edge is, whatever size the picture is shown at
        let w = max(ext.width, ext.height), near = max(0.6, w * 0.0007), far = max(2.5, w * 0.005)
        guard let l = k.apply(extent: ext, arguments: [img])?.clampedToExtent() else { return img }
        let a = l.applyingGaussianBlur(sigma: near).cropped(to: ext), b = l.applyingGaussianBlur(sigma: far).cropped(to: ext)
        // 0 → 0.35 of a stop's log light, 50 → 0.035, 100 → 0.0035
        let t = 0.35 * pow(10, -min(100, max(0, threshold)) / 50)
        return v.apply(extent: ext, arguments: [a, b, t])?.cropped(to: ext) ?? img
    }

    /// Each kernel is compiled from its own tagged copy of the source (see `AdjustKernels`).
    private static func kernel(_ name: String) -> CIColorKernel? {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        let k = try? CIKernel.kernels(withMetalString: "// photon spots kernel: \(name)\n" + source).first { $0.name == name } as? CIColorKernel
        compiled[name] = k
        return k
    }
    nonisolated(unsafe) private static var compiled: [String: CIColorKernel] = [:]
    private static let lock = NSLock()
    private static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    [[stitchable]] float4 spotLight(coreimage::sample_t s) {
        float l = log(max(dot(s.rgb, float3(0.2126, 0.7152, 0.0722)), 0.0) + 0.004);
        return float4(l, l, l, 1.0);
    }
    [[stitchable]] float4 spotView(coreimage::sample_t a, coreimage::sample_t b, float t) {
        float v = smoothstep(t * 0.6, t * 1.4, abs(a.r - b.r));
        return float4(v, v, v, 1.0);
    }
    """
}
