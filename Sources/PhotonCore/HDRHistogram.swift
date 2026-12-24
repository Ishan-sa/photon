import CoreImage
import Foundation

/// The histogram of a photo edited in HDR, in Lightroom's two halves: the left one is SDR, black to SDR
/// white; the right one has a part for each of the four stops above it.
public struct HDRHistogram: Equatable, Sendable {
    public static let sdrBins = 96, stopBins = 24, stops = 4
    public static var bins: Int { sdrBins + stopBins * stops }
    /// Counts per bin: display values up to SDR white, then log2 steps above it.
    public var red = [Float](repeating: 0, count: HDRHistogram.bins)
    public var green = [Float](repeating: 0, count: HDRHistogram.bins)
    public var blue = [Float](repeating: 0, count: HDRHistogram.bins)
    /// Share of the pixels brighter than SDR white, and of those cut by the HDR Limit.
    public var aboveSDR: Float = 0
    public var clipped: Float = 0
    /// Share of the pixels black in every channel, as `Histogram.crushedShadows`.
    public var crushedShadows: Float = 0
    /// How far above SDR white the brightest pixel is, in stops (0: nothing is).
    public var topStops: Float = 0
    public init() {}

    /// The bin for a linear value, 1 being SDR white.
    static func bin(_ v: Float) -> Int {
        if v > 1 { return min(bins - 1, sdrBins + Int(log2(v) * Float(stopBins))) }
        let c = max(v, 0), d = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
        return min(sdrBins - 1, Int(d * Float(sdrBins)))
    }

    /// Counts `img`, the photo's HDR look (`HDROutput.hdr`), with `limit` stops as its HDR Limit.
    public static func compute(_ img: CIImage, limit: Double, context: CIContext) -> HDRHistogram {
        var h = HDRHistogram()
        let ext = img.extent
        guard !ext.isEmpty, !ext.isInfinite else { return h }
        let k = min(1, Histogram.maxEdge / max(ext.width, ext.height))
        let w = max(1, Int((ext.width * k).rounded(.down))), ht = max(1, Int((ext.height * k).rounded(.down)))
        let small = img.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY).concatenating(CGAffineTransform(scaleX: k, y: k)))
        var px = [Float](repeating: 0, count: w * ht * 4)
        // Rec. 2020: a strong colour outside sRGB isn't above white
        context.render(small, toBitmap: &px, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: ht), format: .RGBAf,
                       colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!)
        let cut = Float(pow(2, limit)) * 0.998
        var n = 0, above = 0, over = 0, black = 0, top: Float = 0
        for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 0 {
            let a = px[i + 3], r = px[i] / a, g = px[i + 1] / a, b = px[i + 2] / a, m = max(r, g, b)
            guard m.isFinite else { continue }
            h.red[bin(r)] += 1; h.green[bin(g)] += 1; h.blue[bin(b)] += 1
            n += 1
            if m > 1.001 { above += 1 }
            if m >= cut { over += 1 }
            if m <= 0.002 { black += 1 }
            top = max(top, m)
        }
        guard n > 0 else { return h }
        h.aboveSDR = Float(above) / Float(n); h.clipped = Float(over) / Float(n); h.crushedShadows = Float(black) / Float(n)
        h.topStops = top > 1 ? log2(top) : 0
        return h
    }
}
