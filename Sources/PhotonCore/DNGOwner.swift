import Foundation
import ImageIO

/// Who took a photo and where: the camera's Artist and Copyright, and its GPS position. The DNGs
/// Photo Merge and Enhance make carry them on from the original, as Lightroom's do, so the
/// photographer's name and copyright are still in what's exported from them.
public struct DNGOwner: Equatable, Sendable {
    public var artist: String?
    public var copyright: String?
    /// Signed degrees (north and east positive).
    public var latitude: Double?
    public var longitude: Double?
    /// Metres above sea level.
    public var altitude: Double?
    public init() {}

    /// From a photo's properties as ImageIO reads them.
    public init(properties p: [CFString: Any]) {
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        func text(_ v: Any?) -> String? {
            let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return s?.isEmpty == false ? s : nil
        }
        artist = text(tiff[kCGImagePropertyTIFFArtist])
        copyright = text(tiff[kCGImagePropertyTIFFCopyright])
        func degrees(_ k: CFString, _ ref: CFString, negative: String) -> Double? {
            guard let d = (gps[k] as? NSNumber)?.doubleValue, d.isFinite else { return nil }
            return (gps[ref] as? String)?.uppercased().hasPrefix(negative) == true ? -abs(d) : d
        }
        latitude = degrees(kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLatitudeRef, negative: "S")
        longitude = degrees(kCGImagePropertyGPSLongitude, kCGImagePropertyGPSLongitudeRef, negative: "W")
        if let a = (gps[kCGImagePropertyGPSAltitude] as? NSNumber)?.doubleValue, a.isFinite {
            altitude = (gps[kCGImagePropertyGPSAltitudeRef] as? NSNumber)?.intValue == 1 ? -a : a
        }
    }

    /// The same with the location the library shows for the photo: one set or taken away in Photon
    /// goes into the files made from it.
    init(photo url: URL, properties p: [CFString: Any]) { self.init(properties: PhotoLocation.applied(photo: url, to: p)) }

    /// Artist and Copyright for the main IFD.
    var ifd0: [(UInt16, TIFFBuilder.Value)] {
        [(315, artist), (33432, copyright)].compactMap { t, s in s.map { (UInt16(t), .ascii($0)) } }
    }

    /// The GPS IFD's entries (empty without a position).
    var gps: [(UInt16, TIFFBuilder.Value)] {
        guard let latitude, let longitude, abs(latitude) <= 90, abs(longitude) <= 180 else { return [] }
        func dms(_ v: Double) -> [(UInt32, UInt32)] {
            let ten = (abs(v) * 3600 * 10_000).rounded()                       // ten-thousandths of a second
            let d = (ten / 36_000_000).rounded(.down), m = ((ten - d * 36_000_000) / 600_000).rounded(.down)
            return [(UInt32(d), 1), (UInt32(m), 1), (UInt32(ten - d * 36_000_000 - m * 600_000), 10_000)]
        }
        var out: [(UInt16, TIFFBuilder.Value)] = [
            (0, .byte([2, 3, 0, 0])), (1, .ascii(latitude < 0 ? "S" : "N")), (2, .rational(dms(latitude))),
            (3, .ascii(longitude < 0 ? "W" : "E")), (4, .rational(dms(longitude))),
        ]
        if let altitude, abs(altitude) < 100_000 {
            out += [(5, .byte([altitude < 0 ? 1 : 0])), (6, .rational([(UInt32((abs(altitude) * 100).rounded()), 100)]))]
        }
        return out
    }
}

extension LinearDNG.TIFFValue {
    /// The same value for the other DNG writer.
    init(_ v: TIFFBuilder.Value) {
        self = switch v {
        case .byte(let a): .byte(a)
        case .ascii(let s): .ascii(s)
        case .short(let a): .short(a)
        case .long(let a): .long(a)
        case .rational(let a): .rational(a)
        case .srational(let a): .srational(a)
        case .undefined(let a): .undefined(a)
        }
    }
}
