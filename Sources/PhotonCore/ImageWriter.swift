import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Encodes exports (JPEG, HEIC, PNG, TIFF) with the photo's metadata and colour profile.
public enum ImageWriter {
    /// Lowest quality a size cap may drop to before the photo is made smaller instead.
    public static let capQualityFloor = 60

    /// Source metadata to carry into an export: EXIF/TIFF/GPS/IPTC, orientation 1, and the resolution.
    public static func exportMetadata(from props: [CFString: Any], size: CGSize, stripLocation: Bool = false, resolution: Double = 300) -> [CFString: Any] {
        var out: [CFString: Any] = [:]
        if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = Int(size.width)
            exif[kCGImagePropertyExifPixelYDimension] = Int(size.height)
            out[kCGImagePropertyExifDictionary] = exif
        }
        var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        // Enhance's note to Photon in its DNGs isn't a caption
        let noted = EnhanceDNGWriter.note(inDescription: tiff[kCGImagePropertyTIFFImageDescription] as? String) != nil
        if noted { tiff[kCGImagePropertyTIFFImageDescription] = nil }
        // how the source's own pixels were stored
        for k in [kCGImagePropertyTIFFPhotometricInterpretation, kCGImagePropertyTIFFCompression, kCGImagePropertyTIFFTileWidth, kCGImagePropertyTIFFTileLength] { tiff[k] = nil }
        tiff[kCGImagePropertyTIFFOrientation] = 1
        tiff[kCGImagePropertyTIFFXResolution] = resolution
        tiff[kCGImagePropertyTIFFYResolution] = resolution
        tiff[kCGImagePropertyTIFFResolutionUnit] = 2
        out[kCGImagePropertyTIFFDictionary] = tiff
        if var iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] {
            if noted { iptc[kCGImagePropertyIPTCCaptionAbstract] = nil }
            if !iptc.isEmpty { out[kCGImagePropertyIPTCDictionary] = iptc }
        }
        if !stripLocation, let v = props[kCGImagePropertyGPSDictionary] { out[kCGImagePropertyGPSDictionary] = v }
        out[kCGImagePropertyOrientation] = 1
        out[kCGImagePropertyDPIWidth] = resolution
        out[kCGImagePropertyDPIHeight] = resolution
        return out
    }

    /// Apple's encoder quality that matches libjpeg/Lightroom quality `q` (same PSNR on a
    /// 6000×4000 photo, measured 2026-12-16: 80→0.52, 85→0.58, 90→0.68, 95→0.82).
    public static func appleQuality(forLibjpeg q: Int) -> Double {
        let pts: [(Double, Double)] = [(50, 0.30), (80, 0.52), (85, 0.58), (90, 0.68), (95, 0.82), (100, 0.95)]
        let x = Double(min(max(q, 50), 100))
        for i in 1..<pts.count where x <= pts[i].0 {
            let (x0, y0) = pts[i - 1], (x1, y1) = pts[i]
            return y0 + (y1 - y0) * (x - x0) / (x1 - x0)
        }
        return 0.95
    }

    /// In an export's metadata: the colour label ("Red"), and the keywords with what they're inside
    /// ("Places|Dubai"). XMP only, which ImageIO's own properties have no place for.
    static let labelKey = "PhotonLabel" as CFString, hierarchyKey = "PhotonHierarchy" as CFString
    /// The faces in the picture ([FaceRegionsXMP.Region]), and every name on it that's somebody's.
    static let facesKey = "PhotonFaces" as CFString, peopleKey = "PhotonPeople" as CFString
    /// A document's File Info as an XMP packet.
    static let infoKey = "PhotonInfo" as CFString

    /// Adds the library's marks to an export's metadata, as Lightroom does: stars, colour label and
    /// keywords (with the ones they're inside and their synonyms) in place of the original's.
    /// `keepsKeywords`: a photo with no keywords here keeps the ones in the original.
    static func mark(_ props: [CFString: Any], _ m: LibraryMetadata, keywords list: KeywordList, keepsKeywords: Bool) -> [CFString: Any] {
        var out = props
        var iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        iptc[kCGImagePropertyIPTCStarRating] = m.rating > 0 ? m.rating : nil
        if !(keepsKeywords && m.keywords.isEmpty) {
            let k = list.exported(m.keywords)
            iptc[kCGImagePropertyIPTCKeywords] = k.flat.isEmpty ? nil : k.flat
            out[hierarchyKey] = k.hierarchy.isEmpty ? nil : k.hierarchy
        }
        out[kCGImagePropertyIPTCDictionary] = iptc.isEmpty ? nil : iptc
        out[labelKey] = m.label.xmpValue
        let people = m.people + m.keywords.filter { list[$0]?.person == true }
        out[peopleKey] = people.isEmpty ? nil : LibraryMetadata.cleanKeywords(people + people.flatMap { list[$0]?.synonyms ?? [] })
        m.texts.write(into: &out)
        return out
    }

    /// The file with the colour label and keyword hierarchy in its XMP; its pixels aren't touched.
    private static func addingXMP(_ data: Data, format: ExportOptions.Format, label: String?, hierarchy: [String], faces: [FaceRegionsXMP.Region], info: Data?, size: CGSize) -> Data {
        let xmp = xmp(label: label, hierarchy: hierarchy, faces: faces, info: info, size: size)
        let out = NSMutableData()
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let dest = CGImageDestinationCreateWithData(out, format.utType.identifier as CFString, 1, nil),
              CGImageDestinationCopyImageSource(dest, src, [kCGImageDestinationMetadata: xmp, kCGImageDestinationMergeMetadata: true] as CFDictionary, nil),
              out.length > 0 else { return data }
        return out as Data
    }

    /// The label, the keywords with what they're inside and the faces; with `props`, what those say as well.
    private static func xmp(label: String?, hierarchy: [String], faces: [FaceRegionsXMP.Region], info: Data? = nil, size: CGSize, props: [CFString: Any]? = nil) -> CGImageMetadata {
        let xmp = faces.isEmpty ? CGImageMetadataCreateMutable()
            : CGImageMetadataCreateFromXMPData(FaceRegionsXMP.packet(faces, size: size) as CFData).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        for m in [props.map { asMetadata($0) as CGImageMetadata }, info.flatMap { CGImageMetadataCreateFromXMPData($0 as CFData) }] {
            guard let m else { continue }
            CGImageMetadataEnumerateTagsUsingBlock(m, nil, nil) { path, tag in
                if let ns = CGImageMetadataTagCopyNamespace(tag), let p = CGImageMetadataTagCopyPrefix(tag) { CGImageMetadataRegisterNamespaceForPrefix(xmp, ns, p, nil) }
                CGImageMetadataSetTagWithPath(xmp, nil, path, tag)
                return true
            }
        }
        let lr = "http://ns.adobe.com/lightroom/1.0/" as CFString
        if let label { CGImageMetadataSetValueWithPath(xmp, nil, "xmp:Label" as CFString, label as CFString) }
        if !hierarchy.isEmpty, CGImageMetadataRegisterNamespaceForPrefix(xmp, lr, "lr" as CFString, nil),
           let tag = CGImageMetadataTagCreate(lr, "lr" as CFString, "hierarchicalSubject" as CFString, .arrayUnordered, hierarchy as CFArray) {
            CGImageMetadataSetTagWithPath(xmp, nil, "lr:hierarchicalSubject" as CFString, tag)
        }
        return xmp
    }

    /// `props` as metadata. A picture written with metadata of its own loses what `props` says (its EXIF, IPTC
    /// and GPS), so the system turns that into metadata first, in a small JPEG.
    private static func asMetadata(_ props: [CFString: Any]) -> CGMutableImageMetadata {
        let d = NSMutableData()
        guard let dot = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage(),
              let dest = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return CGImageMetadataCreateMutable() }
        CGImageDestinationAddImage(dest, dot, props as CFDictionary)
        guard CGImageDestinationFinalize(dest), let src = CGImageSourceCreateWithData(d, nil), let m = CGImageSourceCopyMetadataAtIndex(src, 0, nil),
              let copy = CGImageMetadataCreateMutableCopy(m) else { return CGImageMetadataCreateMutable() }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        for k in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension] {         // not the small one's
            CGImageMetadataRemoveTagWithPath(copy, nil, "exif:\(k)" as CFString)
            if let n = exif?[k] { CGImageMetadataSetValueMatchingImageProperty(copy, kCGImagePropertyExifDictionary, k, n as CFTypeRef) }
        }
        return copy
    }

    /// The metadata as an XMP packet (a PSD keeps one).
    static func xmpPacket(_ props: [CFString: Any], size: CGSize) -> Data? {
        var p = props
        let label = p.removeValue(forKey: labelKey) as? String, hierarchy = p.removeValue(forKey: hierarchyKey) as? [String] ?? []
        let faces = p.removeValue(forKey: facesKey) as? [FaceRegionsXMP.Region] ?? [], info = p.removeValue(forKey: infoKey) as? Data
        p[peopleKey] = nil
        return CGImageMetadataCreateXMPData(xmp(label: label, hierarchy: hierarchy, faces: faces, info: info, size: size, props: p), nil) as Data?
    }

    /// The metadata's EXIF, as a JPEG has it (a TIFF header and its directories).
    static func exifBlock(_ props: [CFString: Any]) -> Data? {
        var p = props
        for k in [labelKey, hierarchyKey, facesKey, peopleKey, infoKey] { p[k] = nil }
        let d = NSMutableData()
        guard let dot = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage(),
              let dest = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, dot, p as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let b = [UInt8](d as Data)
        var i = 2
        while i + 10 < b.count, b[i] == 0xFF, b[i + 1] != 0xDA {
            let n = Int(b[i + 2]) << 8 | Int(b[i + 3])
            if b[i + 1] == 0xE1, Array(b[(i + 4)..<(i + 10)]) == Array("Exif\0\0".utf8), i + 2 + n <= b.count { return Data(b[(i + 10)..<(i + 2 + n)]) }
            i += 2 + n
        }
        return nil
    }

    /// `quality` is on the familiar libjpeg/Lightroom scale (0–100); PNG/TIFF ignore it.
    /// `gainMap`: what makes the picture an HDR one on screens that can (`HDRFiles.gainMap`).
    public static func encode(_ cg: CGImage, format: ExportOptions.Format = .jpeg, quality: Int, metadata: [CFString: Any], gainMap: CFDictionary? = nil,
                              tiffCompression: Int = 5) -> Data {
        if format == .pdf { return InkFiles.pdf(DocumentPixels.forFile(cg), ppi: (metadata[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 300) }
        let cg = DocumentPixels.forFile(cg)                 // a Grayscale document's picture: one channel
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, format.utType.identifier as CFString, 1, nil)!
        var props = metadata
        let label = props.removeValue(forKey: labelKey) as? String, hierarchy = props.removeValue(forKey: hierarchyKey) as? [String] ?? []
        let faces = props.removeValue(forKey: facesKey) as? [FaceRegionsXMP.Region] ?? [], info = props.removeValue(forKey: infoKey) as? Data
        let hasXMP = label != nil || !hierarchy.isEmpty || !faces.isEmpty || info != nil
        props[peopleKey] = nil
        if format.isLossy { props[kCGImageDestinationLossyCompressionQuality] = appleQuality(forLibjpeg: quality) }
        if format == .tiff { props[kCGImagePropertyTIFFDictionary] = (props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]).merging([kCGImagePropertyTIFFCompression: tiffCompression]) { $1 } }
        // the system can't add XMP to an AVIF that's written: it goes in with the picture
        if format == .avif, hasXMP {
            CGImageDestinationAddImageAndMetadata(dest, cg, xmp(label: label, hierarchy: hierarchy, faces: faces, info: info, size: CGSize(width: cg.width, height: cg.height), props: props), props as CFDictionary)
        } else {
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        }
        if let gainMap { CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeISOGainMap, gainMap) }
        if format == .avif || format == .heic { _ = StackRoom.offWorkers { CGImageDestinationFinalize(dest) } } else { CGImageDestinationFinalize(dest) }
        var out = data as Data
        if format != .avif, hasXMP { out = addingXMP(out, format: format, label: label, hierarchy: hierarchy, faces: faces, info: info, size: CGSize(width: cg.width, height: cg.height)) }
        if format == .jpeg, let icc = cg.colorSpace?.copyICCData() as Data?, !hasICC(out) { out = insertICC(icc, into: out) }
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

    /// Highest quality from `capQualityFloor` up to `quality` whose file fits in `maxBytes`;
    /// if none fits, the width steps down by 10% at a time (to 25% of the start).
    /// `render(width)` returns the finished image (already watermarked) at that width.
    public static func fitUnderCap(fullWidth: Int, maxBytes: Int, format: ExportOptions.Format = .jpeg, quality: Int,
                                   metadata: (CGSize) -> [CFString: Any],
                                   render: (Int) -> CGImage?, gainMap: (Int) -> CFDictionary? = { _ in nil }) -> (data: Data, quality: Int, size: CGSize)? {
        var widths = [fullWidth]
        var w = Double(fullWidth)
        while w * 0.9 >= Double(fullWidth) * 0.25 { w *= 0.9; widths.append(Int(w.rounded())) }
        for w in widths {
            guard let cg = render(w) else { return nil }
            let size = CGSize(width: cg.width, height: cg.height)
            let meta = metadata(size), gain = gainMap(w)
            var lo = min(capQualityFloor, quality), hi = quality
            var best: (Data, Int)?
            while lo <= hi {
                let mid = (lo + hi) / 2
                let d = encode(cg, format: format, quality: mid, metadata: meta, gainMap: gain)
                if d.count <= maxBytes { best = (d, mid); lo = mid + 1 } else { hi = mid - 1 }
            }
            if let best { return (best.0, best.1, size) }
        }
        return nil
    }
}
