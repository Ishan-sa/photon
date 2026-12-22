import Compression
import ImageIO
import CoreGraphics
import CoreImage
import Foundation

/// Photo Merge's output file: a floating-point linear DNG, as Lightroom Classic writes its merged
/// HDRs and panoramas. The picture is demosaiced, white-balanced, scene-referred linear RGB in
/// 16-bit floating point (half), so it keeps the whole range of the merged exposures and develops
/// like a RAW. Layout (DNG 1.4):
///
/// - IFD0: an 8-bit RGB preview (NewSubFileType 1, up to 1024 px), Make/Model, DNG tags,
///   ColorMatrix1 (XYZ D65 → linear Rec. 2020, so the "camera" space is linear Rec. 2020),
///   AsShotNeutral 1,1,1, BaselineExposure, an EXIF IFD copied from the reference photo and an
///   XMP packet with what Photon needs to develop it (the source's as-shot white balance).
/// - SubIFD: the picture, PhotometricInterpretation LinearRaw, 3 samples × 16-bit float,
///   256 × 256 tiles, Deflate with the floating-point predictor (TIFF predictor 3), WhiteLevel 1.
/// - A second SubIFD when part of the picture is empty (a panorama's uncovered edges): DNG 1.4's
///   transparency mask (NewSubFileType 4, PhotometricInterpretation 32895), 8-bit, 0 = transparent,
///   as Lightroom embeds in panoramas it doesn't crop. Photon shows those parts white, as Lightroom.
///
/// Values are normalised so the brightest is 1.0 (the DNG white level for floating point);
/// `baselineExposure` (EV) brings the picture back to the reference exposure. Photon reads these
/// files itself (`LinearDNG.read`): Core Image's RAW decoder clips floating-point data at its
/// white level, so it couldn't develop the range the file holds.
public enum LinearDNG {
    /// Make written into merged files.
    public static let make = "Photon"
    public static let tile = 256
    /// UniqueCameraModel of a merged file.
    static let cameraModel = "Photon Photo Merge"

    /// What Photon stores about a merged file beyond the DNG tags (in the XMP packet).
    public struct Info: Equatable, Sendable {
        /// The reference photo's as-shot white balance (Kelvin, tint), shown as As Shot.
        public var asShotKelvin: Double = 6500
        public var asShotTint: Double = 0
        /// "hdr", "pano" or "hdr-pano".
        public var kind: String = "hdr"
        /// Exposure range of the sources in EV (for the report; 0 for a panorama).
        public var sourceEVRange: Double = 0
        /// What the camera's decoder takes off the blacks (`MergeSource.blackOffset`): not in the
        /// pixels, taken off when the file is developed. 0 for JPEG sources and for files merged
        /// before this was kept, whose pixels had it taken off already.
        public var blackOffset: Double = 0
        public init(asShotKelvin: Double = 6500, asShotTint: Double = 0, kind: String = "hdr", sourceEVRange: Double = 0, blackOffset: Double = 0) {
            self.asShotKelvin = asShotKelvin; self.asShotTint = asShotTint; self.kind = kind; self.sourceEVRange = sourceEVRange
            self.blackOffset = blackOffset
        }
    }

    /// EXIF fields copied from the reference photo.
    public struct Exif: Equatable, Sendable {
        public var cameraMake: String?
        public var cameraModel: String?
        public var dateTimeOriginal: String?        // "YYYY:MM:DD HH:MM:SS"
        public var exposureTime: Double?
        public var fNumber: Double?
        public var iso: Int?
        public var focalLength: Double?
        public var focalLength35mm: Int?
        public var lensModel: String?
        /// The photographer's name, copyright and position.
        public var owner = DNGOwner()
        public init() {}

        /// The EXIF/TIFF properties of a photo as ImageIO reads them.
        public init(properties p: [CFString: Any]) {
            let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            let aux = p[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
            cameraMake = tiff[kCGImagePropertyTIFFMake] as? String
            cameraModel = tiff[kCGImagePropertyTIFFModel] as? String
            dateTimeOriginal = exif[kCGImagePropertyExifDateTimeOriginal] as? String
            exposureTime = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
            fNumber = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
            iso = ((exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first)?.intValue
            focalLength = (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
            focalLength35mm = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.intValue
            lensModel = (exif[kCGImagePropertyExifLensModel] as? String) ?? (aux[kCGImagePropertyExifAuxLensModel] as? String)
            owner = DNGOwner(properties: p)
        }
    }

    /// A decoded file: `rgba` is width × height × 4 halves, linear Rec. 2020, upright; alpha is the
    /// transparency mask (1 where the file has none).
    public struct Image: @unchecked Sendable {
        public let width: Int, height: Int
        public let rgba: Data
        public var baselineExposure: Double
        public var info: Info?
        public var exif: Exif
    }

    // MARK: Probe

    /// Header facts of a DNG: enough to tell a floating-point linear one, without reading pixels.
    public struct Probe: Equatable, Sendable {
        public var width = 0, height = 0
        public var isFloatLinear = false
        public var baselineExposure = 0.0
        /// The file has a transparency mask (parts of the picture are empty).
        public var hasTransparency = false
        public var info: Info?
        /// Photo Merge wrote it (its XMP says so, or its camera model does).
        public var isPhotoMerge = false
        /// Its pixels are stored in a way `read` understands.
        public var isReadable = false
    }

    /// Reads the IFDs of a DNG (the first 256 KB); nil when it isn't one Photon can read itself.
    public static func probe(_ url: URL) -> Probe? {
        guard url.pathExtension.lowercased() == "dng", let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 256 * 1024), let t = TIFF(head) else { return nil }
        return t.probe()
    }

    /// The header facts of a DNG Photon reads and develops itself (`HDRSource`): Photo Merge's, whose
    /// range Core Image's RAW decoder clips. nil for any other photo. Enhance's DNGs are
    /// floating-point linear too, but they're RAWs for the decoder like the photo they were made
    /// from (their white balance, shadow bias and colours are described for it), and so is another
    /// program's float DNG, unless the decoder can't open it.
    public static func merged(_ url: URL) -> Probe? {
        guard let p = probe(url), p.isFloatLinear, p.width > 0, p.height > 0, p.isReadable else { return nil }
        if p.isPhotoMerge { return p }
        return CIRAWFilter(imageURL: url)?.outputImage == nil ? p : nil
    }

    /// Whether `url` develops as a merged HDR or panorama (Exposure ±10 EV).
    public static func isMerged(_ url: URL) -> Bool { merged(url) != nil }

    // MARK: Read

    public enum ReadError: Error, LocalizedError {
        case unsupported(String)
        public var errorDescription: String? { if case .unsupported(let s) = self { return "Can't read this DNG: \(s)." }; return nil }
    }

    /// Decodes the picture; with `maxDimension`, straight to a smaller size (whole-pixel box
    /// averaging while the tiles decode, so a 100 MP panorama's preview never holds it all).
    public static func read(_ url: URL, maxDimension: Int? = nil) throws -> Image {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let t = TIFF(data), let raw = t.rawIFD() else { throw ReadError.unsupported("no linear raw image") }
        let w = Int(t.value(raw, 256) ?? 0), hgt = Int(t.value(raw, 257) ?? 0)
        let bps = Int(t.value(raw, 258) ?? 16)
        let comp = Int(t.value(raw, 259) ?? 1)
        let pred = Int(t.value(raw, 317) ?? 1)
        let spp = Int(t.value(raw, 277) ?? 3)
        guard w > 0, hgt > 0, spp == 3, bps == 16 || bps == 32, comp == 1 || comp == 8 else {
            throw ReadError.unsupported("\(bps)-bit, \(spp) samples, compression \(comp)")
        }
        // Deflate packs at most 1,032:1, so a small file saying it's huge is damaged
        guard w <= 300_000, hgt <= 300_000, w * hgt <= 1 << 22 || w * hgt * 6 / 1100 <= data.count else { throw ReadError.unsupported("a damaged size") }
        let bytes = bps / 8
        // tiles or strips, as rectangles, grouped in bands of rows
        typealias Rect = (x: Int, y: Int, w: Int, h: Int, off: Int, len: Int)
        var bands: [[Rect]] = []
        if let tw = t.value(raw, 322), let tl = t.value(raw, 323), (1...65_536).contains(tw), (1...65_536).contains(tl) {
            let offs = t.values(raw, 324), lens = t.values(raw, 325)
            let across = (w + Int(tw) - 1) / Int(tw)
            for i in offs.indices where i < lens.count {
                let r: Rect = ((i % across) * Int(tw), (i / across) * Int(tl), Int(tw), Int(tl), Int(offs[i]), Int(lens[i]))
                if i % across == 0 { bands.append([]) }
                bands[bands.count - 1].append(r)
            }
        } else {
            let rps = min(Int(t.value(raw, 278) ?? UInt64(hgt)), hgt)
            let offs = t.values(raw, 273), lens = t.values(raw, 279)
            for i in offs.indices where i < lens.count { bands.append([(0, i * rps, w, rps, Int(offs[i]), Int(lens[i]))]) }
        }
        let k = maxDimension.map { max(1, max(w, hgt) / max(1, $0)) } ?? 1
        let ow = (w + k - 1) / k, oh = (hgt + k - 1) / k
        var sums = [Float](repeating: 0, count: k > 1 ? ow * oh * 3 : 0)
        var out = Data(count: k > 1 ? ow * oh * 8 : w * hgt * 8)
        var failed = false
        let lock = NSLock()
        for band in bands {
            guard let y0 = band.first?.y, let bh = band.first?.h else { continue }
            let rows = min(bh, hgt - y0)
            guard rows > 0 else { continue }
            // the band's rows as floats (RGB), decoded tile by tile in parallel
            var strip = [Float](repeating: 0, count: rows * w * 3)
            strip.withUnsafeMutableBufferPointer { sp in
                let base = sp.baseAddress!
                DispatchQueue.concurrentPerform(iterations: band.count) { q in
                    let r = band[q]
                    let rowBytes = r.w * spp * bytes
                    guard r.off >= 0, r.off + r.len <= data.count else { lock.lock(); failed = true; lock.unlock(); return }
                    let src = data.subdata(in: r.off..<(r.off + r.len))
                    guard var buf = comp == 8 ? inflate(src, expected: rowBytes * r.h) : [UInt8](src), buf.count >= rowBytes * rows else {
                        lock.lock(); failed = true; lock.unlock(); return
                    }
                    buf.withUnsafeMutableBufferPointer { b in
                        for y in 0..<rows {
                            let row = UnsafeMutableBufferPointer(rebasing: b[(y * rowBytes)..<((y + 1) * rowBytes)])
                            if pred == 3 { undoFloatPredictor(row, samples: r.w * spp, bytes: bytes, stride: spp) }
                            else if pred == 2 && bytes == 2 { undoIntPredictor16(row, stride: spp) }
                            let cols = min(r.w, w - r.x)
                            let o = (y * w + r.x) * 3
                            for x in 0..<cols {
                                for c in 0..<3 {
                                    let i = (x * spp + c) * bytes
                                    let v: Float
                                    if bytes == 2 { v = Float(Float16(bitPattern: UInt16(row[i]) | UInt16(row[i + 1]) << 8)) }
                                    else { v = Float(bitPattern: UInt32(row[i]) | UInt32(row[i + 1]) << 8 | UInt32(row[i + 2]) << 16 | UInt32(row[i + 3]) << 24) }
                                    base[o + x * 3 + c] = v
                                }
                            }
                        }
                    }
                }
            }
            if failed { break }
            if k == 1 {
                out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
                    let d = o.bindMemory(to: Float16.self)
                    for y in 0..<rows {
                        let dst = (y0 + y) * w * 4, src = y * w * 3
                        for x in 0..<w {
                            d[dst + x * 4] = Float16(strip[src + x * 3]); d[dst + x * 4 + 1] = Float16(strip[src + x * 3 + 1])
                            d[dst + x * 4 + 2] = Float16(strip[src + x * 3 + 2]); d[dst + x * 4 + 3] = 1
                        }
                    }
                }
            } else {
                for y in 0..<rows {
                    let oy = (y0 + y) / k
                    for x in 0..<w {
                        let o = (oy * ow + x / k) * 3, s = (y * w + x) * 3
                        sums[o] += strip[s]; sums[o + 1] += strip[s + 1]; sums[o + 2] += strip[s + 2]
                    }
                }
            }
        }
        if failed { throw ReadError.unsupported("a damaged tile") }
        let mask = t.maskIFD().flatMap { readMask(t, $0, width: w, height: hgt) }
        if k > 1 {
            out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
                let d = o.bindMemory(to: Float16.self)
                for oy in 0..<oh {
                    let ch = min(k, hgt - oy * k)
                    for ox in 0..<ow {
                        let n = Float(ch * min(k, w - ox * k))
                        let i = oy * ow + ox
                        d[i * 4] = Float16(sums[i * 3] / n); d[i * 4 + 1] = Float16(sums[i * 3 + 1] / n)
                        d[i * 4 + 2] = Float16(sums[i * 3 + 2] / n); d[i * 4 + 3] = 1
                    }
                }
            }
        }
        if let mask {
            // alpha from the mask (averaged over the same blocks)
            out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
                let d = o.bindMemory(to: Float16.self)
                if k == 1 {
                    for i in 0..<(w * hgt) { d[i * 4 + 3] = Float16(Float(mask[i]) / 255) }
                } else {
                    for oy in 0..<oh { for ox in 0..<ow {
                        var a = 0, n = 0
                        for y in (oy * k)..<min(hgt, oy * k + k) { for x in (ox * k)..<min(w, ox * k + k) { a += Int(mask[y * w + x]); n += 1 } }
                        d[(oy * ow + ox) * 4 + 3] = Float16(Float(a) / Float(max(n, 1) * 255))
                    } }
                }
            }
        }
        let p = t.probe()
        return Image(width: k > 1 ? ow : w, height: k > 1 ? oh : hgt, rgba: out, baselineExposure: p.baselineExposure, info: p.info, exif: t.exif())
    }

    /// The transparency mask's 8-bit values (width × height), from its tiles or strips.
    static func readMask(_ t: TIFF, _ m: TIFF.IFD, width w: Int, height h: Int) -> [UInt8]? {
        guard Int(t.value(m, 256) ?? 0) == w, Int(t.value(m, 257) ?? 0) == h, (t.value(m, 258) ?? 8) == 8 else { return nil }
        let comp = Int(t.value(m, 259) ?? 1)
        guard comp == 1 || comp == 8 else { return nil }
        var rects: [(x: Int, y: Int, w: Int, h: Int, off: Int, len: Int)] = []
        if let tw = t.value(m, 322), let tl = t.value(m, 323), (1...65_536).contains(tw), (1...65_536).contains(tl) {
            let offs = t.values(m, 324), lens = t.values(m, 325)
            let across = (w + Int(tw) - 1) / Int(tw)
            for i in offs.indices where i < lens.count {
                rects.append(((i % across) * Int(tw), (i / across) * Int(tl), Int(tw), Int(tl), Int(offs[i]), Int(lens[i])))
            }
        } else {
            let rps = min(Int(t.value(m, 278) ?? UInt64(h)), h)
            let offs = t.values(m, 273), lens = t.values(m, 279)
            for i in offs.indices where i < lens.count { rects.append((0, i * rps, w, rps, Int(offs[i]), Int(lens[i]))) }
        }
        var out = [UInt8](repeating: 255, count: w * h)
        for r in rects {
            guard r.off >= 0, r.off + r.len <= t.d.count else { return nil }
            let src = t.d.subdata(in: (t.d.startIndex + r.off)..<(t.d.startIndex + r.off + r.len))
            guard let buf = comp == 8 ? inflate(src, expected: r.w * r.h) : [UInt8](src) else { return nil }
            for y in 0..<max(0, min(r.h, h - r.y)) {
                let cols = min(r.w, w - r.x)
                guard (y + 1) * r.w <= buf.count else { break }
                for x in 0..<cols { out[(r.y + y) * w + r.x + x] = buf[y * r.w + x] }
            }
        }
        return out
    }

    // MARK: Write

    /// Writes `rgba` (width × height × 4 halves, linear Rec. 2020, scene-referred, any scale) as a
    /// floating-point DNG. The values are scaled so the brightest is 1 and the scale is recorded as
    /// BaselineExposure (plus `extraBaselineEV`). `preview` is an 8-bit sRGB picture of the result.
    public static func write(rgba: Data, width: Int, height: Int, to url: URL, info: Info, exif: Exif,
                             preview: CGImage?, extraBaselineEV: Double = 0) throws {
        // normalise: brightest (99.999th percentile, to ignore a hot pixel) → 1
        let peak = brightest(rgba, count: width * height)
        let scale = peak > 0 ? 1 / peak : 1
        let baseline = Double(log2(1 / scale)) + extraBaselineEV
        let tiles = encodeTiles(rgba, width: width, height: height, scale: scale)
        let maskTiles = encodeMaskTiles(rgba, width: width, height: height)

        var file = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0])
        // preview (IFD0's own image)
        let pv = previewPixels(preview)
        var ifd0: [(UInt16, TIFFValue)] = [
            (254, .long([1])), (256, .long([UInt32(pv.w)])), (257, .long([UInt32(pv.h)])),
            (258, .short([8, 8, 8])), (259, .short([1])), (262, .short([2])),
            (271, .ascii(exif.cameraMake ?? make)), (272, .ascii(exif.cameraModel ?? (info.kind == "pano" ? "Panorama" : info.kind == "hdr-pano" ? "HDR Panorama" : "HDR"))),
            (273, .long([0])), (274, .short([1])), (277, .short([3])), (278, .long([UInt32(pv.h)])),
            (279, .long([UInt32(pv.data.count)])), (284, .short([1])), (305, .ascii("Photon Photo Merge")),
            (330, .long([0])),
            (700, .undefined([UInt8](xmp(info).utf8))),
            (34665, .long([0])),
            (50706, .byte([1, 4, 0, 0])), (50707, .byte([1, 4, 0, 0])),
            (50708, .ascii(cameraModel)),
            (50721, .srational(xyzToRec2020.map(rational))), (50728, .rational([(1, 1), (1, 1), (1, 1)])),
            (50730, .srational([rational(baseline)])), (50778, .short([21])),
        ]
        if let d = exif.dateTimeOriginal { ifd0.append((306, .ascii(d))) }
        ifd0 += exif.owner.ifd0.map { ($0.0, TIFFValue($0.1)) }
        let gps = exif.owner.gps.map { ($0.0, TIFFValue($0.1)) }
        if !gps.isEmpty { ifd0.append((34853, .long([0]))) }
        let (_, p0) = appendIFD(&file, ifd0)

        // EXIF IFD
        var ex: [(UInt16, TIFFValue)] = []
        if let v = exif.exposureTime { ex.append((33434, .rational([urational(v)]))) }
        if let v = exif.fNumber { ex.append((33437, .rational([urational(v)]))) }
        if let v = exif.iso { ex.append((34855, .short([UInt16(clamping: v)]))) }
        if let v = exif.dateTimeOriginal { ex.append((36867, .ascii(v))) }
        if let v = exif.focalLength { ex.append((37386, .rational([urational(v)]))) }
        if let v = exif.focalLength35mm { ex.append((41989, .short([UInt16(clamping: v)]))) }
        if let v = exif.lensModel { ex.append((42036, .ascii(v))) }
        if ex.isEmpty { ex.append((36864, .undefined(Array("0231".utf8)))) }
        let (exifIFD, _) = appendIFD(&file, ex)
        put32(&file, p0[34665]!, UInt32(exifIFD))
        if !gps.isEmpty { put32(&file, p0[34853]!, UInt32(appendIFD(&file, gps).0)) }

        // the raw image's IFD
        let raw: [(UInt16, TIFFValue)] = [
            (254, .long([0])), (256, .long([UInt32(width)])), (257, .long([UInt32(height)])),
            (258, .short([16, 16, 16])), (259, .short([8])), (262, .short([34892])), (277, .short([3])),
            (284, .short([1])), (317, .short([3])), (339, .short([3, 3, 3])),
            (322, .long([UInt32(tile)])), (323, .long([UInt32(tile)])),
            (324, .long(Array(repeating: 0, count: tiles.count))), (325, .long(tiles.map { UInt32($0.count) })),
            (50713, .short([1, 1])), (50714, .long([0, 0, 0])), (50717, .long([1, 1, 1])),
            (50719, .long([0, 0])), (50720, .long([UInt32(width), UInt32(height)])),
        ]
        let (rawIFD, pr) = appendIFD(&file, raw)
        // the transparency mask
        var maskAt: (ifd: Int, offsets: Int)?
        if let maskTiles {
            let mask: [(UInt16, TIFFValue)] = [
                (254, .long([4])), (256, .long([UInt32(width)])), (257, .long([UInt32(height)])),
                (258, .short([8])), (259, .short([8])), (262, .short([32895])), (277, .short([1])), (284, .short([1])),
                (322, .long([UInt32(tile)])), (323, .long([UInt32(tile)])),
                (324, .long(Array(repeating: 0, count: maskTiles.count))), (325, .long(maskTiles.map { UInt32($0.count) })),
            ]
            let (at, pm) = appendIFD(&file, mask)
            maskAt = (at, pm[324]!)
        }
        if let maskAt {
            // two SubIFDs: an array elsewhere in the file
            pad(&file)
            let list = file.count
            for v in [UInt32(rawIFD), UInt32(maskAt.ifd)] { var x = v.littleEndian; file.append(Data(bytes: &x, count: 4)) }
            put32(&file, p0[330]! - 4, 2)        // the entry's count
            put32(&file, p0[330]!, UInt32(list))
        } else {
            put32(&file, p0[330]!, UInt32(rawIFD))
        }
        // preview pixels
        pad(&file)
        put32(&file, p0[273]!, UInt32(file.count)); file.append(pv.data)
        // tiles
        var offsets: [UInt32] = []
        for t in tiles { pad(&file); offsets.append(UInt32(file.count)); file.append(t) }
        let at = pr[324]!
        if tiles.count == 1 { put32(&file, at, offsets[0]) } else { for (k, o) in offsets.enumerated() { put32(&file, at + 4 * k, o) } }
        if let maskTiles, let maskAt {
            var mo: [UInt32] = []
            for t in maskTiles { pad(&file); mo.append(UInt32(file.count)); file.append(t) }
            if mo.count == 1 { put32(&file, maskAt.offsets, mo[0]) } else { for (k, o) in mo.enumerated() { put32(&file, maskAt.offsets + 4 * k, o) } }
        }
        try SafeFiles.replacing(url) { try file.write(to: $0) }
    }

    /// XYZ (D65) → linear Rec. 2020: the DNG ColorMatrix1 of a file whose "camera" is linear Rec. 2020.
    public static let xyzToRec2020: [Double] = [1.7166512, -0.3556708, -0.2533663,
                                                -0.6666844, 1.6164812, 0.0157685,
                                                0.0176399, -0.0427706, 0.9421031]

    static func xmp(_ info: Info) -> String {
        """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:photon="http://ns.photon.app/merge/1.0/" photon:MergeKind="\(info.kind)" \
        photon:AsShotTemperature="\(Int(info.asShotKelvin.rounded()))" photon:AsShotTint="\(Int(info.asShotTint.rounded()))" \
        photon:SourceEVRange="\(String(format: "%.2f", info.sourceEVRange))" photon:BlackOffset="\(String(format: "%.6f", info.blackOffset))"/>
        </rdf:RDF></x:xmpmeta>
        <?xpacket end="w"?>
        """
    }

    static func parseXMP(_ s: String) -> Info? {
        func attr(_ name: String) -> String? {
            guard let r = s.range(of: "photon:\(name)=\"") else { return nil }
            let rest = s[r.upperBound...]
            guard let e = rest.firstIndex(of: "\"") else { return nil }
            return String(rest[..<e])
        }
        guard let kind = attr("MergeKind") else { return nil }
        func number(_ name: String, _ range: ClosedRange<Double>, _ def: Double) -> Double {
            attr(name).flatMap(Double.init).flatMap { $0.isFinite ? min(max($0, range.lowerBound), range.upperBound) : nil } ?? def
        }
        return Info(asShotKelvin: number("AsShotTemperature", 1000...100_000, 6500), asShotTint: number("AsShotTint", -500...500, 0),
                    kind: kind, sourceEVRange: number("SourceEVRange", 0...100, 0), blackOffset: number("BlackOffset", 0...0.1, 0))
    }

    static func brightest(_ rgba: Data, count: Int) -> Float {
        // a histogram of log2 values over a sample of pixels: the 99.999th percentile, then the
        // true maximum below 2× that (so a stray hot pixel doesn't darken everything)
        rgba.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Float in
            let p = b.bindMemory(to: Float16.self)
            var mx: Float = 0
            let bins = 4096
            var hist = [Int](repeating: 0, count: bins)
            var n = 0
            for i in 0..<count {
                let v = max(Float(p[i * 4]), Float(p[i * 4 + 1]), Float(p[i * 4 + 2]))
                guard v.isFinite, v > 0 else { continue }
                mx = max(mx, v)
                let k = Int(((log2(v) + 32) / 64 * Float(bins)).rounded(.down))
                hist[min(max(k, 0), bins - 1)] += 1
                n += 1
            }
            guard n > 0 else { return 1 }
            let want = Int(Double(n) * 0.99999)
            var acc = 0, k = 0
            while k < bins - 1 && acc + hist[k] < want { acc += hist[k]; k += 1 }
            let p999 = exp2(Float(k + 1) / Float(bins) * 64 - 32)
            return min(mx, p999 * 2)
        }
    }

    static func encodeTiles(_ rgba: Data, width w: Int, height h: Int, scale: Float) -> [Data] {
        let across = (w + tile - 1) / tile, down = (h + tile - 1) / tile
        var out = [Data](repeating: Data(), count: across * down)
        let lock = NSLock()
        rgba.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            let p = b.bindMemory(to: Float16.self)
            DispatchQueue.concurrentPerform(iterations: across * down) { k in
                let tx = k % across, ty = k / across
                let rowBytes = tile * 3 * 2
                var buf = [UInt8](repeating: 0, count: rowBytes * tile)
                buf.withUnsafeMutableBufferPointer { bb in
                    var row = [UInt8](repeating: 0, count: rowBytes)
                    for y in 0..<tile {
                        let Y = min(h - 1, ty * tile + y)
                        for x in 0..<tile {
                            let X = min(w - 1, tx * tile + x)
                            for c in 0..<3 {
                                var v = Float(p[(Y * w + X) * 4 + c]) * scale
                                if !v.isFinite || v < 0 { v = 0 }
                                let bits = Float16(min(v, 1)).bitPattern
                                let i = (x * 3 + c) * 2
                                row[i] = UInt8(bits & 0xFF); row[i + 1] = UInt8(bits >> 8)
                            }
                        }
                        row.withUnsafeMutableBufferPointer { r in applyFloatPredictor(r, samples: tile * 3, bytes: 2, stride: 3) }
                        for i in 0..<rowBytes { bb[y * rowBytes + i] = row[i] }
                    }
                }
                let z = deflate(buf)
                lock.lock(); out[k] = z; lock.unlock()
            }
        }
        return out
    }

    /// The transparency mask's tiles (8-bit alpha, Deflate), or nil when every pixel is opaque.
    static func encodeMaskTiles(_ rgba: Data, width w: Int, height h: Int) -> [Data]? {
        let opaque = rgba.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Bool in
            let p = b.bindMemory(to: Float16.self)
            for i in 0..<(w * h) where Float(p[i * 4 + 3]) < 0.998 { return false }
            return true
        }
        if opaque { return nil }
        let across = (w + tile - 1) / tile, down = (h + tile - 1) / tile
        var out = [Data](repeating: Data(), count: across * down)
        let lock = NSLock()
        rgba.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            let p = b.bindMemory(to: Float16.self)
            DispatchQueue.concurrentPerform(iterations: across * down) { k in
                let tx = k % across, ty = k / across
                var buf = [UInt8](repeating: 0, count: tile * tile)
                for y in 0..<tile {
                    let Y = min(h - 1, ty * tile + y)
                    for x in 0..<tile {
                        let X = min(w - 1, tx * tile + x)
                        let a = Float(p[(Y * w + X) * 4 + 3])
                        buf[y * tile + x] = UInt8(min(max(a.isFinite ? a : 0, 0), 1) * 255 + 0.5)
                    }
                }
                let z = deflate(buf)
                lock.lock(); out[k] = z; lock.unlock()
            }
        }
        return out
    }

    static func previewPixels(_ cg: CGImage?) -> (w: Int, h: Int, data: Data) {
        guard let cg else { return (16, 16, Data(repeating: 128, count: 16 * 16 * 3)) }
        let k = min(1, 1024 / Double(max(cg.width, cg.height)))
        let w = max(1, Int((Double(cg.width) * k).rounded())), h = max(1, Int((Double(cg.height) * k).rounded()))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        rgba.withUnsafeMutableBytes { b in
            if let ctx = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        var d = Data(count: w * h * 3)
        d.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
            for i in 0..<(w * h) { o[i * 3] = rgba[i * 4]; o[i * 3 + 1] = rgba[i * 4 + 1]; o[i * 3 + 2] = rgba[i * 4 + 2] }
        }
        return (w, h, d)
    }

    // MARK: Predictor (TIFF Technical Note 3, as libtiff: byte planes MSB first, then byte differences)

    static func applyFloatPredictor(_ row: UnsafeMutableBufferPointer<UInt8>, samples: Int, bytes: Int, stride: Int) {
        let n = samples * bytes
        var tmp = [UInt8](repeating: 0, count: n)
        for i in 0..<samples { for b in 0..<bytes { tmp[(bytes - b - 1) * samples + i] = row[i * bytes + b] } }
        var j = n - 1
        while j >= stride { tmp[j] = tmp[j] &- tmp[j - stride]; j -= 1 }
        for i in 0..<n { row[i] = tmp[i] }
    }

    static func undoFloatPredictor(_ row: UnsafeMutableBufferPointer<UInt8>, samples: Int, bytes: Int, stride: Int) {
        let n = samples * bytes
        guard n > stride else { return }
        for j in stride..<n { row[j] = row[j] &+ row[j - stride] }
        let tmp = Array(row[0..<n])
        for i in 0..<samples { for b in 0..<bytes { row[i * bytes + b] = tmp[(bytes - b - 1) * samples + i] } }
    }

    static func undoIntPredictor16(_ row: UnsafeMutableBufferPointer<UInt8>, stride: Int) {
        let n = row.count / 2
        guard n > stride else { return }
        for j in stride..<n {
            let a = UInt16(row[2 * j]) | UInt16(row[2 * j + 1]) << 8
            let b = UInt16(row[2 * (j - stride)]) | UInt16(row[2 * (j - stride) + 1]) << 8
            let v = a &+ b
            row[2 * j] = UInt8(v & 0xFF); row[2 * j + 1] = UInt8(v >> 8)
        }
    }

    // MARK: zlib (TIFF Deflate is a zlib stream; Compression's ZLIB is raw deflate)

    static func deflate(_ bytes: [UInt8]) -> Data {
        let cap = bytes.count + bytes.count / 8 + 1024
        var out = [UInt8](repeating: 0, count: cap)
        let n = bytes.withUnsafeBufferPointer { i in
            compression_encode_buffer(&out, cap, i.baseAddress!, bytes.count, nil, COMPRESSION_ZLIB)
        }
        var d = Data([0x78, 0x5E])
        d.append(contentsOf: out[0..<n])
        var a = adler32(bytes).bigEndian
        d.append(Data(bytes: &a, count: 4))
        return d
    }

    static func inflate(_ data: Data, expected: Int) -> [UInt8]? {
        guard data.count > 6, expected > 0, expected / 1100 <= data.count else { return nil }
        var out = [UInt8](repeating: 0, count: expected)
        let n = data.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Int in
            let p = b.bindMemory(to: UInt8.self).baseAddress! + 2
            return compression_decode_buffer(&out, expected, p, data.count - 2, nil, COMPRESSION_ZLIB)
        }
        return n == expected ? out : nil
    }

    static func adler32(_ d: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        var i = 0
        while i < d.count {
            let end = min(d.count, i + 5552)
            while i < end { a &+= UInt32(d[i]); b &+= a; i += 1 }
            a %= 65521; b %= 65521
        }
        return (b << 16) | a
    }

    // MARK: TIFF writing

    enum TIFFValue {
        case byte([UInt8]), ascii(String), short([UInt16]), long([UInt32])
        case rational([(UInt32, UInt32)]), srational([(Int32, Int32)]), undefined([UInt8])
    }

    static func rational(_ v: Double) -> (Int32, Int32) {
        let d: Int32 = abs(v) < 1000 ? 1_000_000 : 1000
        return (Int32((v * Double(d)).rounded()), d)
    }

    static func urational(_ v: Double) -> (UInt32, UInt32) {
        if v < 1, v > 0 { let d = (1 / v).rounded(); if abs(1 / d - v) < v * 0.01 { return (1, UInt32(d)) } }
        return (UInt32(max(0, (v * 1000).rounded())), 1000)
    }

    static func encode(_ v: TIFFValue) -> (type: UInt16, count: UInt32, bytes: Data) {
        var d = Data()
        func u16(_ x: UInt16) { var y = x.littleEndian; d.append(Data(bytes: &y, count: 2)) }
        func u32(_ x: UInt32) { var y = x.littleEndian; d.append(Data(bytes: &y, count: 4)) }
        switch v {
        case .byte(let a): return (1, UInt32(a.count), Data(a))
        case .ascii(let s): var b = Array(s.utf8); b.append(0); return (2, UInt32(b.count), Data(b))
        case .short(let a): a.forEach(u16); return (3, UInt32(a.count), d)
        case .long(let a): a.forEach(u32); return (4, UInt32(a.count), d)
        case .rational(let a): a.forEach { u32($0.0); u32($0.1) }; return (5, UInt32(a.count), d)
        case .srational(let a): a.forEach { u32(UInt32(bitPattern: $0.0)); u32(UInt32(bitPattern: $0.1)) }; return (10, UInt32(a.count), d)
        case .undefined(let a): return (7, UInt32(a.count), Data(a))
        }
    }

    /// Appends an IFD (entries sorted, out-of-line values after it) to `file`; returns its offset and
    /// where each tag's value (or its out-of-line values) lives, to patch offsets in later.
    static func appendIFD(_ file: inout Data, _ entries: [(UInt16, TIFFValue)]) -> (Int, [UInt16: Int]) {
        pad(&file)
        let es = entries.sorted { $0.0 < $1.0 }
        let start = file.count
        let extraStart = start + 2 + es.count * 12 + 4
        var ifd = Data(), extra = Data()
        var at: [UInt16: Int] = [:]
        func u16(_ x: UInt16) { var y = x.littleEndian; ifd.append(Data(bytes: &y, count: 2)) }
        func u32(_ x: UInt32) { var y = x.littleEndian; ifd.append(Data(bytes: &y, count: 4)) }
        u16(UInt16(es.count))
        for (tag, v) in es {
            let (type, count, bytes) = encode(v)
            u16(tag); u16(type); u32(count)
            if bytes.count <= 4 {
                at[tag] = start + ifd.count
                var b = bytes; while b.count < 4 { b.append(0) }
                ifd.append(b)
            } else {
                at[tag] = extraStart + extra.count
                u32(UInt32(extraStart + extra.count))
                extra.append(bytes)
                if extra.count & 1 == 1 { extra.append(0) }
            }
        }
        u32(0)
        file.append(ifd); file.append(extra)
        return (start, at)
    }

    static func put32(_ file: inout Data, _ at: Int, _ v: UInt32) {
        var x = v.littleEndian
        file.replaceSubrange(at..<(at + 4), with: Data(bytes: &x, count: 4))
    }

    static func pad(_ file: inout Data) { while file.count % 4 != 0 { file.append(0) } }

    // MARK: TIFF reading

    struct TIFF {
        let d: Data
        let little: Bool
        struct Entry { let type: UInt16; let count: Int; let valueAt: Int }
        typealias IFD = [UInt16: Entry]
        var ifd0: IFD = [:]

        init?(_ data: Data) {
            d = data
            guard d.count >= 8 else { return nil }
            if d[d.startIndex] == 0x49 && d[d.startIndex + 1] == 0x49 { little = true }
            else if d[d.startIndex] == 0x4D && d[d.startIndex + 1] == 0x4D { little = false }
            else { return nil }
            guard u16(2) == 42 else { return nil }
            guard let i = ifd(at: Int(u32(4))) else { return nil }
            ifd0 = i
        }

        func byte(_ o: Int) -> UInt8 { o < d.count ? d[d.startIndex + o] : 0 }
        func u16(_ o: Int) -> UInt16 {
            let a = UInt16(byte(o)), b = UInt16(byte(o + 1))
            return little ? a | b << 8 : a << 8 | b
        }
        func u32(_ o: Int) -> UInt32 {
            let a = UInt32(u16(o)), b = UInt32(u16(o + 2))
            return little ? a | b << 16 : a << 16 | b
        }

        func ifd(at o: Int) -> IFD? {
            guard o > 0, o + 2 <= d.count else { return nil }
            let n = Int(u16(o))
            guard n > 0, n < 1000, o + 2 + n * 12 <= d.count else { return nil }
            var out: IFD = [:]
            for i in 0..<n {
                let e = o + 2 + i * 12
                let type = u16(e + 2), count = Int(u32(e + 4))
                let size = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8][Int(min(type, 12))] * count
                out[u16(e)] = Entry(type: type, count: count, valueAt: size <= 4 ? e + 8 : Int(u32(e + 8)))
            }
            return out
        }

        func values(_ i: IFD, _ tag: UInt16) -> [UInt64] {
            guard let e = i[tag] else { return [] }
            // no more of them than the file has room for
            let size = [1: 1, 3: 2, 4: 4, 7: 1][Int(e.type)] ?? 4
            return (0..<min(e.count, max(4, d.count) / size)).map { k in
                switch e.type {
                case 1, 7: UInt64(byte(e.valueAt + k))
                case 3: UInt64(u16(e.valueAt + 2 * k))
                case 4: UInt64(u32(e.valueAt + 4 * k))
                default: 0
                }
            }
        }
        func value(_ i: IFD, _ tag: UInt16) -> UInt64? { values(i, tag).first }

        func double(_ i: IFD, _ tag: UInt16) -> Double? {
            guard let e = i[tag] else { return nil }
            switch e.type {
            case 5: let den = u32(e.valueAt + 4); return den == 0 ? nil : Double(u32(e.valueAt)) / Double(den)
            case 10: let den = Int32(bitPattern: u32(e.valueAt + 4)); return den == 0 ? nil : Double(Int32(bitPattern: u32(e.valueAt))) / Double(den)
            case 3, 4: return value(i, tag).map(Double.init)
            default: return nil
            }
        }

        func string(_ i: IFD, _ tag: UInt16) -> String? {
            guard let e = i[tag], e.valueAt + e.count <= d.count else { return nil }
            let bytes = d.subdata(in: (d.startIndex + e.valueAt)..<(d.startIndex + e.valueAt + e.count))
            return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }

        /// The full-resolution LinearRaw / CFA image IFD (NewSubFileType 0).
        func rawIFD() -> IFD? {
            var candidates = [ifd0]
            for o in values(ifd0, 330) { if let s = ifd(at: Int(o)) { candidates.append(s) } }
            return candidates.first { (value($0, 254) ?? 0) == 0 && value($0, 262) == 34892 }
        }

        /// The transparency mask's IFD (NewSubFileType 4, PhotometricInterpretation 32895).
        func maskIFD() -> IFD? {
            for o in values(ifd0, 330) {
                if let s = ifd(at: Int(o)), (value(s, 254) ?? 0) & 4 != 0, value(s, 262) == 32895 { return s }
            }
            return nil
        }

        func probe() -> Probe {
            var p = Probe()
            p.baselineExposure = double(ifd0, 50730) ?? 0
            if let x = string(ifd0, 700) { p.info = LinearDNG.parseXMP(x) }
            if let r = rawIFD() {
                p.width = Int(value(r, 256) ?? 0); p.height = Int(value(r, 257) ?? 0)
                p.isFloatLinear = value(r, 339) == 3 && value(r, 277) == 3
                let bits = value(r, 258) ?? 16
                p.isReadable = (bits == 16 || bits == 32) && [1, 8].contains(value(r, 259) ?? 1) && [1, 2, 3].contains(value(r, 317) ?? 1)
            }
            p.isPhotoMerge = p.info != nil || string(ifd0, 50708) == LinearDNG.cameraModel
            p.hasTransparency = maskIFD() != nil
            return p
        }

        func exif() -> Exif {
            var e = Exif()
            if let m = string(ifd0, 271), m != LinearDNG.make { e.cameraMake = m; e.cameraModel = string(ifd0, 272) }
            guard let o = value(ifd0, 34665), let x = ifd(at: Int(o)) else { return e }
            e.exposureTime = double(x, 33434); e.fNumber = double(x, 33437)
            e.iso = value(x, 34855).map(Int.init); e.dateTimeOriginal = string(x, 36867)
            e.focalLength = double(x, 37386); e.focalLength35mm = value(x, 41989).map(Int.init)
            e.lensModel = string(x, 42036)
            return e
        }
    }
}
