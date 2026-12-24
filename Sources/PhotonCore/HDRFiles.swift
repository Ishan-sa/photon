import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// HDR in files: which photos carry it, and writing it.
public enum HDRFiles {
    /// What an image file has above SDR white.
    public enum Kind: String, Sendable {
        /// An SDR picture with a gain map (ISO 21496-1, or Apple's own): SDR apps show the one, HDR ones both.
        case gainMap
        /// PQ or HLG.
        case hdrSpace
        /// Floating point, 1 = SDR white.
        case floatingPoint
    }

    public static func kind(_ src: CGImageSource) -> Kind? {
        for t in [kCGImageAuxiliaryDataTypeISOGainMap, kCGImageAuxiliaryDataTypeHDRGainMap] where CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, t) != nil { return .gainMap }
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        if p[kCGImagePropertyIsFloat] as? Bool == true { return .floatingPoint }
        guard (p[kCGImagePropertyDepth] as? Int ?? 8) > 8, let cs = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary)?.colorSpace else { return nil }
        return CGColorSpaceUsesITUR_2100TF(cs) ? .hdrSpace : nil
    }
    public static func kind(_ url: URL) -> Kind? { CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(kind) }

    /// The photo's HDR picture, upright: 1 is SDR white.
    static func read(_ url: URL) -> CIImage? {
        CIImage(contentsOf: url, options: [.applyOrientationProperty: true, .expandToHDR: true])
    }

    /// The brightest value in `img` (Rec. 2020, 1 = SDR white), at least 1.
    static func peak(_ img: CIImage, context: CIContext) -> Double {
        let e = img.extent
        guard !e.isEmpty, !e.isInfinite, let m = CIFilter(name: "CIAreaMaximum", parameters: [kCIInputImageKey: img, kCIInputExtentKey: CIVector(cgRect: e)])?.outputImage else { return 1 }
        var px = [Float](repeating: 0, count: 4)
        context.render(m, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!)
        let v = Double(max(px[0], px[1], px[2]))
        return v.isFinite ? max(1, v) : 1
    }

    /// The gain map that turns `sdr` into `hdr`, as ImageIO writes it beside a picture; nil when there's
    /// nothing above SDR white or the system can't make one.
    static func gainMap(sdr: CIImage, hdr: CIImage, colorSpace: CGColorSpace, context: CIContext) -> CFDictionary? {
        let top = peak(hdr, context: context)
        guard top > 1.001 else { return nil }
        var s = sdr, h = hdr
        if #available(macOS 26, *) { s = sdr.settingContentHeadroom(1); h = hdr.settingContentHeadroom(Float(top)) }
        let o: [CIImageRepresentationOption: Any] = [.hdrImage: h, CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.95]
        guard let d = context.jpegRepresentation(of: s, colorSpace: colorSpace, options: o), let i = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCopyAuxiliaryDataInfoAtIndex(i, 0, kCGImageAuxiliaryDataTypeISOGainMap)
    }

    /// The PQ space with a profile's primaries.
    static func pq(_ p: ExportOptions.ColorProfile) -> CGColorSpace {
        switch p {
        case .sRGB: CGColorSpace(name: CGColorSpace.itur_709_PQ)!
        case .displayP3: CGColorSpace(name: CGColorSpace.displayP3_PQ)!
        case .adobeRGB, .proPhotoRGB: CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
        }
    }

    /// The linear float space a TIFF gets.
    static func linear(_ p: ExportOptions.ColorProfile) -> CGColorSpace {
        switch p {
        case .sRGB: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        case .displayP3: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        case .adobeRGB, .proPhotoRGB: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
        }
    }
}
