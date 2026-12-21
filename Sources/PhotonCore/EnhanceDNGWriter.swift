import Accelerate
import Foundation
import ImageIO
import simd

/// Writes demosaiced, scene-referred linear RGB as a "LinearRaw" DNG (DNG 1.4, 16-bit floating
/// point samples), the kind of file Lightroom's Enhance makes: it opens as a RAW again, so white
/// balance, exposure and the rest of Develop still work on it.
///
/// The pixels are linear Rec. 2020 primaries, white balanced (as-shot white = 1, 1, 1). The file
/// describes them as a "camera" whose native space is exactly that, with the photo's as-shot white
/// as its neutral: ColorMatrix1 = (Bradford(D50 → white) · Rec2020→XYZ(D50))⁻¹ and
/// AsShotNeutral = 1, 1, 1. A DNG reader then works out the same as-shot white (so the original's
/// Temperature / Tint mean the same on the new file) and maps the pixels back to the same colours.
///
/// Kept in its own file: Enhance's writer. (Photo Merge's HDR writer may grow its own.)
public enum EnhanceDNGWriter {
    public struct Metadata: Sendable {
        public var make: String?
        public var model: String?
        /// The as-shot white's CIE xy chromaticity (D65 when unknown).
        public var whiteXY: SIMD2<Double>
        public var baselineExposure: Double
        /// EXIF to carry over.
        public var exif: EXIF
        public var software: String
        /// `UniqueCameraModel`; the make and model when not set.
        public var uniqueCameraModel: String?
        /// The original RAW decoder's shadow bias (Apple's decoder darkens the deepest shadows of a
        /// DNG more than of most cameras' own RAWs): kept in the file so Photon renders it the same.
        public var shadowBias: Double?
        /// The file it was made from, for the description.
        public var source: String?
        /// The photographer's name, copyright and position.
        public var owner = DNGOwner()

        public init(make: String? = nil, model: String? = nil, whiteXY: SIMD2<Double> = EnhanceDNGWriter.d65,
                    baselineExposure: Double = 0, exif: EXIF = EXIF(), software: String = "Photon Enhance",
                    uniqueCameraModel: String? = nil) {
            self.make = make; self.model = model; self.whiteXY = whiteXY; self.baselineExposure = baselineExposure
            self.exif = exif; self.software = software; self.uniqueCameraModel = uniqueCameraModel
        }
    }

    /// The capture details a new file keeps from the original.
    public struct EXIF: Equatable, Sendable {
        public var dateTimeOriginal: String?
        public var iso: Int?
        public var exposureTime: Double?
        public var fNumber: Double?
        public var focalLength: Double?
        public var exposureBias: Double?
        public var lensModel: String?

        public init(dateTimeOriginal: String? = nil, iso: Int? = nil, exposureTime: Double? = nil, fNumber: Double? = nil,
                    focalLength: Double? = nil, exposureBias: Double? = nil, lensModel: String? = nil) {
            self.dateTimeOriginal = dateTimeOriginal; self.iso = iso; self.exposureTime = exposureTime; self.fNumber = fNumber
            self.focalLength = focalLength; self.exposureBias = exposureBias; self.lensModel = lensModel
        }

        /// From ImageIO's EXIF dictionary.
        public init(imageIO e: [CFString: Any]) {
            self.init(dateTimeOriginal: e[kCGImagePropertyExifDateTimeOriginal] as? String,
                      iso: (e[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first,
                      exposureTime: e[kCGImagePropertyExifExposureTime] as? Double,
                      fNumber: e[kCGImagePropertyExifFNumber] as? Double,
                      focalLength: e[kCGImagePropertyExifFocalLength] as? Double,
                      exposureBias: e[kCGImagePropertyExifExposureBiasValue] as? Double,
                      lensModel: e[kCGImagePropertyExifLensModel] as? String)
        }
    }

    /// What Photon reads back from an enhanced DNG's ImageDescription.
    public struct Note: Codable, Equatable, Sendable {
        public var source: String?
        public var shadowBias: Double?
    }

    /// The note in a file's ImageDescription, when Photon's Enhance wrote it.
    public static func note(inDescription d: String?) -> Note? {
        guard let d, let data = d.data(using: .utf8),
              let wrapper = try? JSONDecoder().decode([String: Note].self, from: data) else { return nil }
        return wrapper["photonEnhance"]
    }

    public static let d65 = SIMD2<Double>(0.31271, 0.32902)
    public static let d50 = SIMD2<Double>(0.34567, 0.35850)

    /// Linear Rec. 2020 (D65) to XYZ.
    static let rec2020ToXYZ = simd_double3x3(rows: [
        SIMD3(0.636958048301291, 0.144616903586208, 0.168880975164172),
        SIMD3(0.262700212011267, 0.677998071518871, 0.059301716469862),
        SIMD3(0.000000000000000, 0.028072693049087, 1.060985057710791),
    ])

    static func xyz(_ xy: SIMD2<Double>) -> SIMD3<Double> { SIMD3(xy.x / xy.y, 1, (1 - xy.x - xy.y) / xy.y) }

    /// Bradford chromatic adaptation from white `a` to white `b` (XYZ to XYZ).
    static func bradford(from a: SIMD2<Double>, to b: SIMD2<Double>) -> simd_double3x3 {
        let m = simd_double3x3(rows: [SIMD3(0.8951, 0.2664, -0.1614), SIMD3(-0.7502, 1.7135, 0.0367), SIMD3(0.0389, -0.0685, 1.0296)])
        let sa = m * xyz(a), sb = m * xyz(b)
        return m.inverse * simd_double3x3(diagonal: sb / sa) * m
    }

    /// The DNG ColorMatrix1 (XYZ → "camera") for pixels in linear Rec. 2020 balanced to `white`.
    public static func colorMatrix(white: SIMD2<Double>) -> simd_double3x3 {
        let p = bradford(from: d65, to: d50) * rec2020ToXYZ          // pixels → XYZ (D50), 1,1,1 → D50
        return (bradford(from: d50, to: white) * p).inverse
    }

    /// Writes `img` (linear Rec. 2020, white balanced, 3 channels) to `url`, strip by strip.
    public static func write(_ img: PlanarImage, metadata: Metadata, to url: URL) throws {
        let (head, rowsPerStrip) = header(width: img.width, height: img.height, metadata: metadata)
        guard FileManager.default.createFile(atPath: url.path, contents: head) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        try fh.seekToEnd()
        var y = 0
        while y < img.height {
            let rows = min(rowsPerStrip, img.height - y)
            try fh.write(contentsOf: strip(img, y: y, rows: rows))
            y += rows
        }
    }

    /// The whole file in memory.
    public static func data(_ img: PlanarImage, metadata: Metadata) -> Data {
        var (d, rowsPerStrip) = header(width: img.width, height: img.height, metadata: metadata)
        var y = 0
        while y < img.height {
            let rows = min(rowsPerStrip, img.height - y)
            d.append(strip(img, y: y, rows: rows))
            y += rows
        }
        return d
    }

    /// Rows y..<y+rows as little-endian half floats, RGB interleaved (negatives become 0).
    static func strip(_ img: PlanarImage, y: Int, rows: Int) -> Data {
        let w = img.width, n = w * img.height, m = rows * w
        var f = [Float](repeating: 0, count: m * 3)
        var h = [UInt16](repeating: 0, count: m * 3)
        img.data.withUnsafeBufferPointer { d in
            f.withUnsafeMutableBufferPointer { fp in
                for c in 0..<3 { stridedCopy(m, d.baseAddress! + c * n + y * w, 1, fp.baseAddress! + c, 3) }
                var lo: Float = 0, hi: Float = 65000
                vDSP_vclip(fp.baseAddress!, 1, &lo, &hi, fp.baseAddress!, 1, vDSP_Length(m * 3))
                h.withUnsafeMutableBufferPointer { hp in
                    var src = vImage_Buffer(data: fp.baseAddress!, height: 1, width: vImagePixelCount(m * 3), rowBytes: m * 12)
                    var dst = vImage_Buffer(data: hp.baseAddress!, height: 1, width: vImagePixelCount(m * 3), rowBytes: m * 6)
                    vImageConvert_PlanarFtoPlanar16F(&src, &dst, vImage_Flags(kvImageNoFlags))
                }
            }
        }
        return h.withUnsafeBytes { Data($0) }
    }

    /// The TIFF header and IFDs, the strips' offsets already pointing just past them.
    static func header(width: Int, height: Int, metadata: Metadata) -> (Data, rowsPerStrip: Int) {
        var t = TIFFBuilder()
        let rowBytes = width * 6
        let rowsPerStrip = max(1, min(height, (1 << 22) / max(1, rowBytes)))
        let strips = (height + rowsPerStrip - 1) / rowsPerStrip
        let cm = colorMatrix(white: metadata.whiteXY)
        let cmRows: [Double] = (0..<3).flatMap { r in (0..<3).map { c in cm[c][r] } }
        let camera = metadata.uniqueCameraModel ?? [metadata.make, metadata.model].compactMap { $0 }.joined(separator: " ").nonEmpty ?? "Photon Enhanced"

        var entries: [(UInt16, TIFFBuilder.Value)] = [
            (254, .long([0])),                                            // NewSubFileType: main image
            (256, .long([UInt32(width)])), (257, .long([UInt32(height)])),
            (258, .short([16, 16, 16])),                                  // BitsPerSample
            (259, .short([1])),                                           // Compression: none
            (262, .short([34892])),                                       // PhotometricInterpretation: LinearRaw
            (274, .short([1])),                                           // Orientation (already upright)
            (277, .short([3])),                                           // SamplesPerPixel
            (278, .long([UInt32(rowsPerStrip)])),
            (284, .short([1])),                                           // PlanarConfiguration: chunky
            (270, .ascii(metadata.description)),                         // ImageDescription
            (305, .ascii(metadata.software)),
            (339, .short([3, 3, 3])),                                     // SampleFormat: IEEE float
            (50706, .byte([1, 4, 0, 0])),                                 // DNGVersion
            (50707, .byte([1, 4, 0, 0])),                                 // DNGBackwardVersion
            (50708, .ascii(camera)),                                      // UniqueCameraModel
            (50721, .srational(cmRows.map(rational))),                    // ColorMatrix1
            (50728, .rational([(1, 1), (1, 1), (1, 1)])),                 // AsShotNeutral
            (50730, .srational([rational(metadata.baselineExposure)])),   // BaselineExposure
            (50778, .short([23])),                                        // CalibrationIlluminant1: D50
            (50717, .long([1])),                                          // WhiteLevel: 1.0 (readers assume 65535 without it)
        ]
        if let m = metadata.make { entries.append((271, .ascii(m))) }
        if let m = metadata.model { entries.append((272, .ascii(m))) }
        if let d = metadata.exif.dateTimeOriginal { entries.append((306, .ascii(d))) }
        entries.append((273, .long([UInt32](repeating: 0, count: strips))))           // StripOffsets, patched below
        entries.append((279, .long((0..<strips).map { s in UInt32(min(rowsPerStrip, height - s * rowsPerStrip) * rowBytes) })))
        let exif = exifEntries(metadata.exif)
        if !exif.isEmpty { entries.append((34665, .long([0]))) }
        entries += metadata.owner.ifd0
        let gps = metadata.owner.gps
        if !gps.isEmpty { entries.append((34853, .long([0]))) }

        t.header()
        let ifd = t.appendIFD(entries)
        if !exif.isEmpty {
            let e = t.appendIFD(exif)
            t.put32(at: ifd.valueOffset[34665]!, UInt32(e.start))
        }
        if !gps.isEmpty { t.put32(at: ifd.valueOffset[34853]!, UInt32(t.appendIFD(gps).start)) }
        t.align()
        let start = t.data.count
        let at = ifd.valueOffset[273]!
        let list = strips == 1 ? at : Int(t.read32(at: at))
        for s in 0..<strips { t.put32(at: list + s * 4, UInt32(start + s * rowsPerStrip * rowBytes)) }
        return (t.data, rowsPerStrip)
    }

    static func rational(_ v: Double) -> (Int32, Int32) {
        let d: Int32 = 1_000_000
        return (Int32((v * Double(d)).rounded()), d)
    }

    static func urational(_ v: Double) -> (UInt32, UInt32) {
        guard v > 0 else { return (0, 1) }
        var d: UInt32 = 1
        while Double(d) * v < 1_000_000, d < 100_000_000 { d *= 10 }
        return (UInt32((v * Double(d)).rounded()), d)
    }

    static func exifEntries(_ e: EXIF) -> [(UInt16, TIFFBuilder.Value)] {
        var out: [(UInt16, TIFFBuilder.Value)] = []
        if let v = e.exposureTime { out.append((33434, .rational([urational(v)]))) }
        if let v = e.fNumber { out.append((33437, .rational([urational(v)]))) }
        if let v = e.iso { out.append((34855, .short([UInt16(clamping: v)]))) }
        if let d = e.dateTimeOriginal { out.append((36867, .ascii(d))) }
        if let v = e.exposureBias { out.append((37380, .srational([rational(v)]))) }
        if let v = e.focalLength { out.append((37386, .rational([urational(v)]))) }
        if let v = e.lensModel { out.append((42036, .ascii(v))) }
        if !out.isEmpty { out.append((36864, .undefined(Array("0232".utf8)))) }       // ExifVersion
        return out
    }
}

extension EnhanceDNGWriter.Metadata {
    var description: String {
        let note = EnhanceDNGWriter.Note(source: source, shadowBias: shadowBias)
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return (try? e.encode(["photonEnhance": note])).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// A little-endian TIFF being built: IFDs with their out-of-line values, then data.
struct TIFFBuilder {
    enum Value {
        case byte([UInt8]), ascii(String), short([UInt16]), long([UInt32]), rational([(UInt32, UInt32)]),
             srational([(Int32, Int32)]), undefined([UInt8])

        var encoded: (type: UInt16, count: UInt32, bytes: [UInt8]) {
            var b: [UInt8] = []
            func u16(_ v: UInt16) { b += [UInt8(v & 0xff), UInt8(v >> 8)] }
            func u32(_ v: UInt32) { b += [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8(v >> 24)] }
            switch self {
            case .byte(let a): return (1, UInt32(a.count), a)
            case .ascii(let s): let a = Array(s.utf8) + [0]; return (2, UInt32(a.count), a)
            case .short(let a): a.forEach(u16); return (3, UInt32(a.count), b)
            case .long(let a): a.forEach(u32); return (4, UInt32(a.count), b)
            case .rational(let a): a.forEach { u32($0.0); u32($0.1) }; return (5, UInt32(a.count), b)
            case .undefined(let a): return (7, UInt32(a.count), a)
            case .srational(let a): a.forEach { u32(UInt32(bitPattern: $0.0)); u32(UInt32(bitPattern: $0.1)) }; return (10, UInt32(a.count), b)
            }
        }
    }

    var data = Data()

    mutating func header() { data.append(contentsOf: [0x49, 0x49, 42, 0, 8, 0, 0, 0]) }
    mutating func align() { if data.count & 1 == 1 { data.append(0) } }

    /// Appends an IFD (entries sorted by tag) and its out-of-line values. The first IFD is the one
    /// the header points at (offset 8). Returns where it starts and where each tag's value (or its
    /// pointer, for out-of-line values) is.
    @discardableResult
    mutating func appendIFD(_ entries: [(UInt16, Value)]) -> (start: Int, valueOffset: [UInt16: Int]) {
        align()
        let es = entries.sorted { $0.0 < $1.0 }
        let start = data.count
        var extra = [UInt8]()
        let extraStart = start + 2 + es.count * 12 + 4
        var ifd = [UInt8]()
        var where_: [UInt16: Int] = [:]
        func u16(_ v: UInt16) { ifd += [UInt8(v & 0xff), UInt8(v >> 8)] }
        func u32(_ v: UInt32) { ifd += [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8(v >> 24)] }
        u16(UInt16(es.count))
        for (tag, v) in es {
            let (type, count, bytes) = v.encoded
            u16(tag); u16(type); u32(count)
            if bytes.count <= 4 {
                where_[tag] = start + ifd.count
                ifd += bytes + [UInt8](repeating: 0, count: 4 - bytes.count)
            } else {
                let off = extraStart + extra.count
                where_[tag] = start + ifd.count
                u32(UInt32(off))
                extra += bytes
                if extra.count & 1 == 1 { extra.append(0) }
            }
        }
        u32(0)
        data.append(contentsOf: ifd)
        data.append(contentsOf: extra)
        return (start, where_)
    }

    mutating func put32(at i: Int, _ v: UInt32) {
        data[i] = UInt8(v & 0xff); data[i + 1] = UInt8((v >> 8) & 0xff); data[i + 2] = UInt8((v >> 16) & 0xff); data[i + 3] = UInt8(v >> 24)
    }

    func read32(at i: Int) -> UInt32 {
        UInt32(data[i]) | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2]) << 16 | UInt32(data[i + 3]) << 24
    }
}
