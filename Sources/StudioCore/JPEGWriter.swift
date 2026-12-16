import CoreImage
import ImageIO
import UniformTypeIdentifiers

public enum JPEGWriter {
    public static let mlsQualityRange = 80...95
    public static let mlsWidthSteps: [Int] = [5400, 4800, 4200, 3600, 3000, 2400]

    /// Source metadata to carry into an export: EXIF/TIFF/GPS/IPTC, orientation 1, 300 dpi.
    public static func exportMetadata(from props: [CFString: Any], size: CGSize) -> [CFString: Any] {
        var out: [CFString: Any] = [:]
        if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = Int(size.width)
            exif[kCGImagePropertyExifPixelYDimension] = Int(size.height)
            out[kCGImagePropertyExifDictionary] = exif
        }
        var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        tiff[kCGImagePropertyTIFFXResolution] = 300
        tiff[kCGImagePropertyTIFFYResolution] = 300
        tiff[kCGImagePropertyTIFFResolutionUnit] = 2
        out[kCGImagePropertyTIFFDictionary] = tiff
        for k in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] { if let v = props[k] { out[k] = v } }
        out[kCGImagePropertyOrientation] = 1
        out[kCGImagePropertyDPIWidth] = 300
        out[kCGImagePropertyDPIHeight] = 300
        return out
    }

    /// Apple's encoder quality that matches libjpeg/Lightroom quality `q` (same PSNR on a
    /// 6000×4000 listing photo, measured 2026-12-16: 80→0.52, 85→0.58, 90→0.68, 95→0.82).
    public static func appleQuality(forLibjpeg q: Int) -> Double {
        let pts: [(Double, Double)] = [(50, 0.30), (80, 0.52), (85, 0.58), (90, 0.68), (95, 0.82), (100, 0.95)]
        let x = Double(min(max(q, 50), 100))
        for i in 1..<pts.count where x <= pts[i].0 {
            let (x0, y0) = pts[i - 1], (x1, y1) = pts[i]
            return y0 + (y1 - y0) * (x - x0) / (x1 - x0)
        }
        return 0.95
    }

    /// `quality` is on the familiar libjpeg/Lightroom scale (0–100).
    public static func encode(_ cg: CGImage, quality: Int, metadata: [CFString: Any]) -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        var props = metadata
        props[kCGImageDestinationLossyCompressionQuality] = appleQuality(forLibjpeg: quality)
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        var out = data as Data
        if let icc = cg.colorSpace?.copyICCData() as Data?, !hasICC(out) { out = insertICC(icc, into: out) }
        return out
    }

    /// True if the JPEG already carries an APP2 ICC_PROFILE segment.
    static func hasICC(_ jpeg: Data) -> Bool {
        jpeg.range(of: Data("ICC_PROFILE\0".utf8), in: 0..<min(jpeg.count, 65536)) != nil
    }

    /// Apple's encoder leaves out the sRGB profile; add it back as APP2 segments after the
    /// SOI/APP0/APP1 headers so every app reads the colours the same way.
    static func insertICC(_ icc: Data, into jpeg: Data) -> Data {
        let bytes = [UInt8](jpeg)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return jpeg }
        var pos = 2
        while pos + 4 <= bytes.count, bytes[pos] == 0xFF, (0xE0...0xE1).contains(bytes[pos + 1]) {
            pos += 2 + (Int(bytes[pos + 2]) << 8 | Int(bytes[pos + 3]))
        }
        let chunkMax = 65519
        let chunks = stride(from: 0, to: icc.count, by: chunkMax).map { icc.subdata(in: $0..<min($0 + chunkMax, icc.count)) }
        var seg = [UInt8]()
        for (i, c) in chunks.enumerated() {
            let len = 2 + 12 + 2 + c.count
            seg += [0xFF, 0xE2, UInt8(len >> 8), UInt8(len & 0xFF)]
            seg += Array("ICC_PROFILE".utf8) + [0, UInt8(i + 1), UInt8(chunks.count)]
            seg += [UInt8](c)
        }
        return Data(bytes[0..<pos] + seg + bytes[pos...])
    }

    /// Highest quality in 80…95 whose file fits in `maxBytes`, trying smaller widths if needed.
    /// `render(width)` returns the finished image (already watermarked) at that width.
    public static func fitUnderCap(fullWidth: Int, maxBytes: Int, metadata: (CGSize) -> [CFString: Any],
                                   render: (Int) -> CGImage?) -> (data: Data, quality: Int, size: CGSize)? {
        let widths = [fullWidth] + mlsWidthSteps.filter { $0 < fullWidth }
        for w in widths {
            guard let cg = render(w) else { return nil }
            let size = CGSize(width: cg.width, height: cg.height)
            let meta = metadata(size)
            var lo = mlsQualityRange.lowerBound, hi = mlsQualityRange.upperBound
            var best: (Data, Int)?
            while lo <= hi {
                let mid = (lo + hi) / 2
                let d = encode(cg, quality: mid, metadata: meta)
                if d.count <= maxBytes { best = (d, mid); lo = mid + 1 } else { hi = mid - 1 }
            }
            if let best { return (best.0, best.1, size) }
        }
        return nil
    }
}
