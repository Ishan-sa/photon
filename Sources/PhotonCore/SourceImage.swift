import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

/// Defaults that make an unedited RAW look like the camera's own JPEG (tuned in Task 6).
public enum RAWDefaults {
    public static var boostAmount: Float = 1.0
    public static var localToneMapAmount: Float = 0.0
    public static var exposureOffset: Float = 0.0
}

public enum SourceError: Error, LocalizedError {
    case unreadable(URL)
    /// Something only photos can do was asked of a clip.
    case video(URL)
    public var errorDescription: String? {
        switch self {
        case .unreadable(let u): "Can't read \(u.lastPathComponent)."
        case .video(let u): "\(u.lastPathComponent) is a video, and this is for photos."
        }
    }
}

/// One photo, decoded with orientation applied. Not thread-safe: use from one queue at a time.
public final class SourceImage: @unchecked Sendable {
    public let url: URL
    public let isRAW: Bool
    /// Oriented full-resolution pixel size.
    public let size: CGSize
    /// Colour space exports should be tagged with.
    public let colorSpace: CGColorSpace
    /// Metadata from the file (EXIF, TIFF, GPS…).
    public let properties: [CFString: Any]
    /// True when this is a RAW whose decoder has a lens correction for the camera/lens
    /// (Enable Profile Corrections). False for JPEG/PNG/HEIC and for RAWs it has no data for.
    public let lensCorrectionSupported: Bool
    /// The lens's vignetting table, when the RAW carries one (the profile's Vignetting amount works on it).
    public let lensShading: LensShading?

    /// A merged HDR or panorama (floating-point linear DNG), developed by Photon itself.
    public let hdr: HDRSource?
    /// True for a merged HDR / panorama: the Exposure slider runs ±10 EV, as Lightroom's.
    public var isHDR: Bool { hdr != nil }
    /// A merged panorama with empty edges: where the picture is (white = there), at the size
    /// `image(light:maxDimension:)` gives; nil for every other photo.
    public func transparencyMask(maxDimension: CGFloat?) -> CIImage? { hdr?.transparency(maxDimension: maxDimension) }
    private var raw: CIRAWFilter?
    private var asShotTemp: Float = 6500
    private var asShotTint: Float = 0
    /// The vignetting amount the decoder's filter was last made for.
    private var shadingAmount = 0.0
    /// Downsized pixels by long edge: the preview's proxy and the Navigator's little one (each
    /// asking for its own size used to throw the other's away, and decode it again on the main
    /// thread at the next frame).
    private var proxyCache: [(CGFloat, CIImage)] = []
    private static let proxyCacheLimit = 2
    private var fullCache: CIImage?
    /// The same with the picture's light above SDR white (`image(hdr:)`), never mixed with the others.
    private var hdrCache: [(CGFloat?, CIImage)] = []
    /// The RAW decoder's own amount of range above white.
    private var plainRange: Float = 0
    /// What a JPEG, HEIC, AVIF, PNG or TIFF has above SDR white; nil for SDR ones and RAWs.
    public private(set) lazy var hdrKind: HDRFiles.Kind? = isRAW || isVideo ? nil : HDRFiles.kind(url)
    /// Whether HDR editing has more to show of this photo than SDR: RAWs, merges and HDR files.
    public var hasHDR: Bool { isRAW || hdrKind != nil }

    /// A clip's frame, upright (nil for a photo): a clip is developed as a photo of one of its frames.
    let frame: CIImage?
    public var isVideo: Bool { frame != nil }

    /// `time`: for a clip, which frame, in seconds; nil: its poster frame, as saved.
    public init(url: URL, isRAW: Bool, time: Double? = nil) throws {
        self.url = url
        self.isRAW = isRAW
        if PhotoScanner.isVideo(url) {
            let f = try VideoFrames.frame(url, at: time ?? VideoFrames.savedPoster(url) ?? 0)
            frame = f; hdr = nil; lensCorrectionSupported = false; lensShading = nil; properties = [:]
            size = f.extent.size
            colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            return
        }
        frame = nil
        FillStore.register(url)          // Remove fills for this photo live beside it
        guard let isrc = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw SourceError.unreadable(url) }
        properties = (CGImageSourceCopyPropertiesAtIndex(isrc, 0, nil) as? [CFString: Any]) ?? [:]
        if isRAW, let probe = LinearDNG.merged(url) {
            hdr = HDRSource(url: url, probe: probe)
            lensCorrectionSupported = false
            lensShading = nil
            size = CGSize(width: probe.width, height: probe.height)
            colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        } else if isRAW {
            hdr = nil
            guard let f = CIRAWFilter(imageURL: url), let out = f.outputImage else { throw SourceError.unreadable(url) }
            raw = f
            lensCorrectionSupported = f.isLensCorrectionSupported
            lensShading = LensShading(raw: url)
            asShotTemp = f.neutralTemperature
            asShotTint = f.neutralTint
            plainRange = f.extendedDynamicRangeAmount
            // a DNG Enhance made keeps the original's shadow bias, so it renders like the original
            let desc = (properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFImageDescription] as? String
            if let b = EnhanceDNGWriter.note(inDescription: desc)?.shadowBias { f.shadowBias = Float(b) }
            size = out.extent.size
            colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        } else {
            hdr = nil
            let w = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
            let h = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
            let o = properties[kCGImagePropertyOrientation] as? Int ?? 1
            guard w > 0, h > 0 else { throw SourceError.unreadable(url) }
            lensCorrectionSupported = false
            lensShading = nil
            size = o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
            let cg = CGImageSourceCreateImageAtIndex(isrc, 0, nil)
            colorSpace = cg?.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        }
    }

    /// One frame of a clip that's playing or being exported. Costs nothing: no file is opened.
    public init(frame: CIImage, of url: URL) {
        self.url = url
        isRAW = false; hdr = nil; lensCorrectionSupported = false; lensShading = nil; properties = [:]
        self.frame = frame
        size = frame.extent.size
        colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// The camera's white balance (RAW only): colour temperature in Kelvin and tint on the
    /// decoder's −150…150 scale. nil for JPEG/PNG/HEIC, whose white balance is baked in.
    public var asShotWhiteBalance: (kelvin: Double, tint: Double)? {
        if let hdr { return (hdr.info.asShotKelvin, hdr.info.asShotTint) }
        return raw == nil ? nil : (Double(asShotTemp), Double(asShotTint))
    }

    /// The Kelvin and tint `light` renders this RAW with (nil for raster images).
    public func whiteBalance(_ light: LightParams) -> (kelvin: Double, tint: Double)? {
        asShotWhiteBalance.map { light.effectiveWhiteBalance(asShotKelvin: $0.kelvin, asShotTint: $0.tint) }
    }

    /// The decoded image (origin 0,0), with RAW exposure/white balance or raster white balance applied.
    /// `maxDimension` = long edge of a preview proxy; nil = full resolution.
    /// `lensProfile`: RAW only, let the decoder apply its lens correction where supported.
    /// CIRAWFilter switches its lens correction ON by default for files that carry correction
    /// data (e.g. Sony ARW); we set it on every call (the filter is reused across renders), so
    /// unticked means really off. The output size is the same either way.
    /// `shading`: the profile's Vignetting amount (`LensParams.shading`), where the RAW has a table for it.
    /// `hdr`: with the light above SDR white the file has (values above 1), for HDR editing.
    public func image(light: LightParams, maxDimension: CGFloat?, lensProfile: Bool = false, shading: Double = 0, hdr wide: Bool = false) -> CIImage {
        if let hdr { return hdr.image(light: light, maxDimension: maxDimension, hdr: wide) }
        let scale: CGFloat = maxDimension.map { min(1, $0 / max(size.width, size.height)) } ?? 1
        if let f = raw {
            f.scaleFactor = Float(scale)
            // Draft mode demosaics at half size: only when the output is half size or smaller, or a
            // zoomed-out view (e.g. Compose at 71%) comes out softer than the photo really is.
            f.isDraftModeEnabled = maxDimension != nil && scale <= 0.5
            f.boostAmount = RAWDefaults.boostAmount
            if f.isLocalToneMapSupported { f.localToneMapAmount = RAWDefaults.localToneMapAmount }
            if f.isLensCorrectionSupported { f.isLensCorrectionEnabled = lensProfile }
            if let s = lensShading, shading != shadingAmount { f.linearSpaceFilter = s.filter(amount: shading); shadingAmount = shading }
            let range = wide ? 2 : plainRange
            if f.extendedDynamicRangeAmount != range { f.extendedDynamicRangeAmount = range }
            f.exposure = RAWDefaults.exposureOffset + Float(light.exposure)
            // absolute Kelvin/tint when set (nil = as shot), relative sliders on top; a sidecar with
            // only relative values renders exactly as it always did
            let wb = light.effectiveWhiteBalance(asShotKelvin: Double(asShotTemp), asShotTint: Double(asShotTint))
            f.neutralTemperature = light.whiteBalance.kelvin == nil ? asShotTemp * Float(pow(2, light.temperature / 100)) : Float(wb.kelvin)
            f.neutralTint = light.whiteBalance.tint == nil ? asShotTint + Float(light.tint * 1.5) : Float(wb.tint)
            guard let out = f.outputImage else { return CIImage.empty() }
            return out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
        }
        var img: CIImage
        if let frame {
            // to the exact size, and full to its edges
            let to = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
            img = scale < 1 ? frame.clampedToExtent().transformed(by: CGAffineTransform(scaleX: to.width / size.width, y: to.height / size.height), highQualityDownsample: true)
                .cropped(to: CGRect(origin: .zero, size: to)) : frame
        } else if wide, hdrKind != nil {
            img = hdrPixels(scale < 1 ? maxDimension : nil)
        } else if let maxDimension, scale < 1 {
            img = proxy(maxDimension)
        } else {
            if fullCache == nil { fullCache = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) }
            img = fullCache ?? CIImage.empty()
        }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        if light.temperature != 0 || light.tint != 0 {
            let f = CIFilter.temperatureAndTint()
            f.inputImage = img
            f.neutral = CIVector(x: 6500, y: 0)
            f.targetNeutral = CIVector(x: 6500 * pow(2, -light.temperature / 100), y: -light.tint)
            img = f.outputImage!.cropped(to: img.extent)
        }
        return img
    }

    /// An HDR file's picture for this long edge (nil: full size), decoded the first time.
    private func hdrPixels(_ maxDimension: CGFloat?) -> CIImage {
        if let hit = hdrCache.first(where: { $0.0 == maxDimension }) { return hit.1 }
        guard var img = HDRFiles.read(url) else { return CIImage.empty() }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        // Kept as numbers, at full size too (8 bytes a pixel): drawn from the file, Core Image folds an HDR
        // picture into SDR by a curve of its own whenever it draws to an SDR screen or file, whatever
        // was done to it in between.
        if let maxDimension {
            let k = min(1, maxDimension / max(img.extent.width, img.extent.height))
            if k < 1 { img = HDR.scaled(img, to: CGRect(x: 0, y: 0, width: (img.extent.width * k).rounded(), height: (img.extent.height * k).rounded())) }
        }
        img = HDRSource.kept(img)
        hdrCache.append((maxDimension, img))
        if hdrCache.count > Self.proxyCacheLimit + 1 { hdrCache.removeFirst() }
        return img
    }

    /// A raster photo's downsized pixels for this long edge, decoded the first time.
    private func proxy(_ maxDimension: CGFloat) -> CIImage {
        if let i = proxyCache.firstIndex(where: { $0.0 == maxDimension }) {
            let hit = proxyCache.remove(at: i)
            proxyCache.append(hit)                      // the most recently used last
            return hit.1
        }
        let img = Self.thumbnail(url, maxPixel: maxDimension) ?? CIImage.empty()
        proxyCache.append((maxDimension, img))
        if proxyCache.count > Self.proxyCacheLimit { proxyCache.removeFirst() }
        return img
    }

    /// Decodes a raster photo's proxy for this long edge now, on the calling thread (before the
    /// photo is handed to the main thread), so drawing it at that size there doesn't decode.
    /// Nothing for a RAW (its decoder scales) or when the photo is no bigger than that.
    public func prepareProxy(maxDimension: CGFloat, hdr wide: Bool = false) {
        guard raw == nil, frame == nil, min(1, maxDimension / max(size.width, size.height)) < 1 else { return }
        if wide, hdrKind != nil { _ = hdrPixels(maxDimension); return }
        _ = proxy(maxDimension)
    }

    /// A RAW's embedded camera preview (the camera's own JPEG of it), turned upright: what shows
    /// while the RAW decodes, as Lightroom shows its embedded preview first. Fast (it isn't
    /// decoded from the RAW data); nil when the file carries no preview of a useful size.
    public static func embeddedPreview(_ url: URL, maxPixel: CGFloat) -> CIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceCreateThumbnailFromImageAlways: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), max(cg.width, cg.height) >= 320 else { return nil }
        return CIImage(cgImage: cg)
    }

    /// The embedded preview scaled down for a thumbnail (the RAW data isn't decoded); nil without one.
    public static func embeddedThumbnail(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: false, kCGImageSourceCreateThumbnailFromImageAlways: false,
                                     kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), max(cg.width, cg.height) >= maxPixel / 2 else { return nil }
        return cg
    }

    /// The photo's upright pixel size from its file's properties, without decoding it.
    public static func orientedSize(_ url: URL) -> CGSize? {
        if PhotoScanner.isVideo(url) { let i = VideoInfo.read(url); return i.isPlayable ? i.size : nil }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        return (p[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// Makes the proxy now, on the calling thread, as the first frame drawn from it would: a raster
    /// photo's downsized pixels; for a RAW, a small render through `context`, which makes Core
    /// Image decode the RAW at proxy size and keep it in the context's caches, so the first frame
    /// drawn on the main thread (in the same context) doesn't decode it. Core Image fills one
    /// context's caches one picture at a time, and a draw in that context waits for a fill going
    /// on: give each RAW its own context, and draw nothing else in it meanwhile.
    public func warm(light: LightParams, lens: LensParams, hdr wide: Bool = false, maxDimension: CGFloat, context: CIContext) {
        let img = image(light: light, maxDimension: maxDimension, lensProfile: lens.profile, shading: lens.shading, hdr: wide)
        guard isRAW, img.extent.width >= 1, img.extent.height >= 1 else { return }
        // a little picture of the whole of it: every tile of the decoded RAW is read for it
        let k = min(1, 64 / max(img.extent.width, img.extent.height))
        let small = img.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let r = small.extent.integral
        guard r.width >= 1, r.height >= 1 else { return }
        var px = [UInt8](repeating: 0, count: 4 * Int(r.width) * Int(r.height))
        context.render(small, toBitmap: &px, rowBytes: 4 * Int(r.width), bounds: r, format: .RGBA8, colorSpace: nil)
    }

    static func thumbnail(_ url: URL, maxPixel: CGFloat) -> CIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return CIImage(cgImage: cg)
    }
}
