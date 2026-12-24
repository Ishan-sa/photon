import CoreImage
import Foundation

/// The lens profile's vignetting: how much light the lens loses towards the corners, from the table
/// the camera wrote in the RAW, given back before the tone curve (as an exposure change that grows
/// from the centre). Apple's RAW decoder corrects a lens's geometry only.
///
/// Sony's ARW files carry the table (SubIFD tag 0x7032: 16 steps from the centre to the corner, for the
/// lens, zoom and aperture the picture was taken with). Its values mean 2^(v / 8192) − 1 stops.
/// Lightroom's own profiles give back a little less: over six pictures from 14 to 24 mm, compared with
/// the JPEGs Lightroom made of them, 0.63 to 0.87 of the table's amount; `strength` is the closest single number.
public struct LensShading: Equatable, Sendable {
    /// The table: 16 values, centre to corner, evenly spaced.
    public let steps: [Double]

    public static let strength = 0.78
    /// The Vignetting amount's range, as in Lightroom: 0 is off, 100 the profile's own.
    public static let amountRange: ClosedRange<Double> = 0...200

    public init?(steps: [Double]) {
        guard steps.count == 16, steps.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 16384 }), steps.contains(where: { $0 > 0 }) else { return nil }
        self.steps = steps
    }

    /// The table in a RAW file, or nil when it has none.
    public init?(raw url: URL) {
        guard url.pathExtension.lowercased() == "arw", let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 1 << 19), let s = Self.sonySteps(d) else { return nil }
        self.init(steps: s)
    }

    /// Stops given back at `radius` (0 = centre, 1 = corner) for a Vignetting amount.
    public func stops(at radius: Double, amount: Double = 100) -> Double {
        let p = min(max(radius, 0), 1) * 15, i = min(14, Int(p)), v = steps[i] + (steps[i + 1] - steps[i]) * (p - Double(i))
        return (exp2(v / 8192) - 1) * Self.strength * amount / 100
    }

    // MARK: Reading the file

    /// Tag 0x7032 of the first IFD (or the IFDs under it) of a TIFF-shaped file. Bounds are checked
    /// everywhere: a damaged file gives nil.
    static func sonySteps(_ d: Data) -> [Double]? {
        let b = [UInt8](d), little: Bool
        guard b.count > 8 else { return nil }
        if b[0] == 0x49, b[1] == 0x49 { little = true } else if b[0] == 0x4D, b[1] == 0x4D { little = false } else { return nil }
        func u16(_ o: Int) -> Int? {
            guard o >= 0, o + 2 <= b.count else { return nil }
            return little ? Int(b[o]) | Int(b[o + 1]) << 8 : Int(b[o]) << 8 | Int(b[o + 1])
        }
        func u32(_ o: Int) -> Int? {
            guard let x = u16(o), let y = u16(o + 2) else { return nil }
            return little ? x | y << 16 : x << 16 | y
        }
        func steps(_ ifd: Int, _ depth: Int) -> [Double]? {
            guard ifd > 0, let n = u16(ifd) else { return nil }
            var under: [Int] = []
            for i in 0..<min(n, 512) {
                let e = ifd + 2 + 12 * i
                guard let tag = u16(e), let type = u16(e + 2), let count = u32(e + 4), let value = u32(e + 8) else { return nil }
                if tag == 0x7032, type == 8, count == 17, u16(value) == 16 {
                    let s = (1...16).compactMap { u16(value + 2 * $0).map { Double(Int16(truncatingIfNeeded: $0)) } }
                    return s.count == 16 ? s : nil
                }
                if tag == 0x014A, depth == 0 {
                    if count == 1 { under.append(value) } else { under += (0..<min(count, 8)).compactMap { u32(value + 4 * $0) } }
                }
            }
            for o in under { if let s = steps(o, depth + 1) { return s } }
            return nil
        }
        return u32(4).flatMap { steps($0, 0) }
    }

    // MARK: Rendering

    /// The filter for `CIRAWFilter.linearSpaceFilter`: it gets the whole picture as it sits on the
    /// sensor (not turned upright), in linear light, whatever size it's decoded at.
    public func filter(amount: Double) -> CIFilter? {
        let a = min(max(amount, Self.amountRange.lowerBound), Self.amountRange.upperBound)
        guard a > 0 else { return nil }
        let f = Gain()
        f.shading = self; f.amount = a
        return f
    }

    final class Gain: CIFilter {
        @objc dynamic var inputImage: CIImage?
        var shading: LensShading?
        var amount = 100.0

        override var outputImage: CIImage? {
            guard let img = inputImage, let s = shading else { return inputImage }
            let r = img.extent
            guard !r.isInfinite, r.width >= 1, r.height >= 1 else { return img }
            let v = s.steps
            func four(_ i: Int) -> CIVector { CIVector(x: v[i], y: v[i + 1], z: v[i + 2], w: v[i + 3]) }
            return LensShading.kernel.apply(extent: r, arguments: [
                img, CIVector(x: r.midX, y: r.midY), hypot(r.width, r.height) / 2, LensShading.strength * amount / 100,
                four(0), four(4), four(8), four(12)])
        }
    }

    private static let kernel: CIColorKernel = {
        let src = """
        // photon lens shading kernel
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[stitchable]] float4 lensShading(coreimage::sample_t s, float2 centre, float corner, float strength,
                                          float4 a, float4 b, float4 c, float4 d, coreimage::destination dest) {
            float v[16] = { a.x, a.y, a.z, a.w, b.x, b.y, b.z, b.w, c.x, c.y, c.z, c.w, d.x, d.y, d.z, d.w };
            float p = clamp(length(dest.coord() - centre) / corner, 0.0, 1.0) * 15.0;
            int i = min(14, int(p));
            float stops = (exp2(mix(v[i], v[i + 1], p - float(i)) / 8192.0) - 1.0) * strength;
            return float4(s.rgb * exp2(stops), s.a);
        }
        """
        return try! CIKernel.kernels(withMetalString: src).first as! CIColorKernel
    }()
}
