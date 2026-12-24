import CoreImage
import Foundation
import ImageIO

// The last steps of an export: Output Sharpening and what metadata goes along.

/// Lightroom's Output Sharpening: Sharpen For Screen, Matte Paper or Glossy Paper; Amount Low,
/// Standard or High. It's worked out at the size exported, on top of Develop's sharpening. Adobe
/// says only that it depends on the medium and the resolution; the strengths here are Photon's own.
public struct OutputSharpening: Codable, Equatable, Sendable {
    public enum Medium: String, Codable, CaseIterable, Sendable {
        case screen, matte, glossy
        public var label: String { ["screen": "Screen", "matte": "Matte Paper", "glossy": "Glossy Paper"][rawValue]! }
    }
    public enum Amount: String, Codable, CaseIterable, Sendable {
        case low, standard, high
        public var label: String { rawValue.capitalized }
    }
    public var medium: Medium
    public var amount: Amount
    public init(_ medium: Medium = .screen, _ amount: Amount = .standard) { self.medium = medium; self.amount = amount }

    /// Blur radius in pixels, and how much of the difference is added. On paper the radius is a
    /// distance on the sheet (0.06 mm), so it grows with the resolution; ink spreads more on matte.
    func strength(resolution: Double) -> (radius: Double, amount: Double) {
        let k = [Amount.low: 0.55, .standard: 1, .high: 1.7][amount]!
        switch medium {
        case .screen: return (0.6, 0.55 * k)
        case .glossy: return (min(2.5, max(0.6, 0.06 / 25.4 * resolution)), 0.8 * k)
        case .matte: return (min(3, max(0.7, 0.075 / 25.4 * resolution)), 1.1 * k)
        }
    }

    /// Sharpens brightness only (no colour fringes), in the tones the eye sees, with halos held back.
    func apply(_ img: CIImage, resolution: Double) -> CIImage {
        let (r, a) = strength(resolution: resolution), ext = img.extent
        let blurred = img.clampedToExtent().applyingGaussianBlur(sigma: r).cropped(to: ext)
        return Self.kernel.apply(extent: ext, arguments: [img, blurred, Float(a)]) ?? img
    }

    static let kernel: CIColorKernel = {
        let src = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[stitchable]] float4 outputSharpen(coreimage::sample_t s, coreimage::sample_t b, float amount) {
            float3 w = float3(0.2126, 0.7152, 0.0722);
            float Y = max(dot(s.rgb, w), 1e-5), B = max(dot(b.rgb, w), 1e-5);
            float y = pow(Y, 1.0 / 2.2), d = (y - pow(B, 1.0 / 2.2)) * amount;
            // noise and gradients stay; halos never get wider than a tenth of the range
            d *= smoothstep(0.001, 0.006, abs(d));
            d = 0.1 * tanh(d / 0.1);
            float t = pow(clamp(y + d, 0.0, max(1.0, y)), 2.2);
            return float4(s.rgb * (t / Y), s.a);
        }
        """
        return try! CIKernel.kernels(withMetalString: src).first as! CIColorKernel
    }()
}

/// Lightroom's Metadata ▸ Include.
public enum ExportMetadata: String, Codable, CaseIterable, Sendable {
    case copyrightOnly, copyrightAndContact, allExceptCamera, all
    public var label: String {
        switch self {
        case .copyrightOnly: "Copyright Only"
        case .copyrightAndContact: "Copyright & Contact Info Only"
        case .allExceptCamera: "All Except Camera Info"
        case .all: "All Metadata"
        }
    }

    /// `props` (an export's, see `ImageWriter.exportMetadata`) with only what's to go along. Size,
    /// orientation and resolution always do.
    func filtered(_ props: [CFString: Any], removePeople: Bool, removeLocation: Bool) -> [CFString: Any] {
        var out = props
        if self == .copyrightOnly || self == .copyrightAndContact { out[ImageWriter.labelKey] = nil; out[ImageWriter.hierarchyKey] = nil; out[ImageWriter.facesKey] = nil }
        var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        var iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        let layout: Set<CFString> = [kCGImagePropertyTIFFOrientation, kCGImagePropertyTIFFXResolution, kCGImagePropertyTIFFYResolution, kCGImagePropertyTIFFResolutionUnit]
        let sizes: Set<CFString> = [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension]
        switch self {
        case .all: break
        case .allExceptCamera:
            let dates: Set<CFString> = [kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized, kCGImagePropertyExifSubsecTimeOriginal,
                                        kCGImagePropertyExifOffsetTimeOriginal, kCGImagePropertyExifUserComment]
            exif = exif.filter { sizes.contains($0.key) || dates.contains($0.key) }
            for k in [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFSoftware, kCGImagePropertyTIFFHostComputer] { tiff[k] = nil }
        case .copyrightOnly, .copyrightAndContact:
            let contact = self == .copyrightAndContact
            exif = exif.filter { sizes.contains($0.key) }
            tiff = tiff.filter { layout.contains($0.key) || $0.key == kCGImagePropertyTIFFCopyright || (contact && $0.key == kCGImagePropertyTIFFArtist) }
            let rights: Set<CFString> = [kCGImagePropertyIPTCCopyrightNotice, kCGImagePropertyIPTCRightsUsageTerms]
            let who: Set<CFString> = [kCGImagePropertyIPTCByline, kCGImagePropertyIPTCBylineTitle, kCGImagePropertyIPTCCredit, kCGImagePropertyIPTCContact,
                                      kCGImagePropertyIPTCCreatorContactInfo]
            iptc = iptc.filter { rights.contains($0.key) || (contact && who.contains($0.key)) }
            out[kCGImagePropertyGPSDictionary] = nil
        }
        if removePeople {
            let names = ((iptc[kCGImagePropertyIPTCExtPersonInImage] as? [String] ?? []) + (props[ImageWriter.peopleKey] as? [String] ?? [])).map { $0.lowercased() }
            out[ImageWriter.facesKey] = nil
            for k in [kCGImagePropertyIPTCExtPersonInImage, kCGImagePropertyIPTCExtPersonInImageWDetails] { iptc[k] = nil }
            // their names among the keywords
            if let k = iptc[kCGImagePropertyIPTCKeywords] as? [String], !names.isEmpty {
                let left = k.filter { !names.contains($0.lowercased()) }
                iptc[kCGImagePropertyIPTCKeywords] = left.isEmpty ? nil : left
            }
            if let h = out[ImageWriter.hierarchyKey] as? [String], !names.isEmpty {
                let left = h.filter { path in !path.split(separator: "|").contains { names.contains($0.lowercased()) } }
                out[ImageWriter.hierarchyKey] = left.isEmpty ? nil : left
            }
        }
        if removeLocation {
            out[kCGImagePropertyGPSDictionary] = nil
            for k in [kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCProvinceState, kCGImagePropertyIPTCCountryPrimaryLocationCode,
                      kCGImagePropertyIPTCCountryPrimaryLocationName, kCGImagePropertyIPTCContentLocationCode, kCGImagePropertyIPTCContentLocationName,
                      kCGImagePropertyIPTCExtLocationCreated, kCGImagePropertyIPTCExtLocationShown] { iptc[k] = nil }
        }
        out[kCGImagePropertyExifDictionary] = exif.isEmpty ? nil : exif
        out[kCGImagePropertyTIFFDictionary] = tiff
        out[kCGImagePropertyIPTCDictionary] = iptc.isEmpty ? nil : iptc
        return out
    }
}
