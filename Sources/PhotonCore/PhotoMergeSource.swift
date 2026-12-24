import CoreImage
import Foundation
import ImageIO

/// One photo going into Photo Merge: its file, what its EXIF says about the exposure, and its
/// pixels as scene-referred linear light.
///
/// - A camera RAW is decoded by Core Image's RAW decoder with its tone curve off (boost 0) and the
///   camera's white balance: linear light, as the sensor saw it (Lightroom merges RAW data too).
///   The decoder's lens correction is on where it has one, so panoramas stitch straight.
/// - A JPEG/HEIC/TIFF/PNG is taken back through the inverse of the base curve (see `BaseCurve`),
///   an approximation of undoing the camera's own curve.
/// - A merged DNG (an HDR going into a panorama) is its linear data at its baseline exposure.
public struct MergeSource: @unchecked Sendable {
    public let url: URL
    public let isRAW: Bool
    public let properties: [CFString: Any]
    public let exif: LinearDNG.Exif
    /// Upright pixel size.
    public let size: CGSize
    /// The camera's as-shot white balance (RAW), else 6500 K / 0.
    public let asShot: (kelvin: Double, tint: Double)
    /// log2 of the light the exposure let in (shutter × ISO ÷ f-number²), nil without EXIF.
    public let exposureEV: Double?
    /// What the exposure can really have been. Cameras write a shutter time's name, and names are rounded:
    /// 1/15 stands for 1/16 s and 1/6 for 1/6.35 s, so a bracket's two stops read 1.91 or 2.06. As
    /// written, then as the ⅓- and the ½-stop time the name stands for (as written when it's neither).
    var exposureReadings: [Double]? {
        guard let ev = exposureEV, let t = exif.exposureTime, t > 0 else { return nil }
        let l = log2(t)
        return [ev] + [3.0, 2.0].map { n in
            let whole = (l * n).rounded() / n
            return abs(whole - l) < 0.1 ? ev + whole - l : ev
        }
    }
    /// The level a camera RAW's channels can burn out from, in `linear`'s units: the sensor's white.
    /// The decoder's highlight recovery reads anything from there up. nil: a merged file, which has no such level.
    public let white: Float?
    /// What the decoder takes off the blacks when the photo is developed, in `linear`'s units. It's a
    /// fixed amount whatever the exposure (Core Image's shadow bias: 0.001 × bias × 2^baseline exposure),
    /// so it stays out of the merge: left in, a −2 EV photo's shadows lost four times as much light as the
    /// middle one's, and the exposures no longer fitted together. The merged file's look has it again.
    public let blackOffset: Double
    /// 90° clockwise turns the photo has in Photon (Rotate Left / Right).
    public let turns: Int

    /// A photo as the library shows it: turned as it was there.
    public static func asShown(_ url: URL) throws -> MergeSource {
        try MergeSource(url: url, turns: Sidecar.peek(for: url)?.quarterTurns ?? 0)
    }

    public init(url: URL, turns: Int = 0) throws {
        self.url = url
        self.turns = turns
        func turned(_ s: CGSize) -> CGSize { turns % 2 == 0 ? s : CGSize(width: s.height, height: s.width) }
        let ext = url.pathExtension.lowercased()
        isRAW = PhotoScanner.rawExtensions.contains(ext)
        if PhotoScanner.isVideo(url) { throw SourceError.video(url) }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw SourceError.unreadable(url) }
        properties = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        if isRAW, let p = LinearDNG.merged(url) {
            let i = p.info ?? LinearDNG.Info()
            asShot = (i.asShotKelvin, i.asShotTint)
            size = turned(CGSize(width: p.width, height: p.height))
            var e = (try? LinearDNG.read(url, maxDimension: 64))?.exif ?? LinearDNG.Exif()
            e.owner = DNGOwner(photo: url, properties: properties)
            exif = e
            exposureEV = nil
            white = nil
            blackOffset = i.blackOffset
            return
        }
        var e = LinearDNG.Exif(properties: properties)
        e.owner = DNGOwner(photo: url, properties: properties)
        if isRAW, let f = CIRAWFilter(imageURL: url) {
            asShot = (Double(f.neutralTemperature), Double(f.neutralTint))
            size = turned(f.outputImage?.extent.size ?? .zero)
            let baseline = exp2(Double(f.baselineExposure))
            white = Float(min(1, baseline))
            // a DNG Enhance made says what its original's was
            let note = (properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFImageDescription] as? String
            blackOffset = min(0.1, max(0, 0.001 * (EnhanceDNGWriter.note(inDescription: note)?.shadowBias ?? Double(f.shadowBias)) * baseline))
            // RAW EXIF sometimes lacks what the decoder knows
            if e.cameraMake == nil { e.cameraMake = f.properties[kCGImagePropertyTIFFMake as String] as? String }
        } else {
            asShot = (6500, 0)
            white = 1
            blackOffset = 0
            size = turned(SourceImage.orientedSize(url) ?? .zero)
        }
        guard size.width > 0, size.height > 0 else { throw SourceError.unreadable(url) }
        exif = e
        if let t = e.exposureTime, t > 0, let n = e.fNumber, n > 0 {
            exposureEV = log2(t * Double(e.iso ?? 100) / (n * n))
        } else {
            exposureEV = nil
        }
    }

    /// Linear light at `maxDimension` (nil = full size), origin 0,0, in Core Image's working space.
    /// `whiteBalance`: the one to decode it with (the reference photo's), so a bracket or a panorama
    /// shot on Auto White Balance has one colour throughout; nil: its own as shot.
    public func linear(maxDimension: CGFloat?, lensCorrection: Bool = true, whiteBalance: (kelvin: Double, tint: Double)? = nil) -> CIImage {
        let wb = whiteBalance.flatMap { isRAW && differs(from: $0) ? $0 : nil }
        let scale: CGFloat = maxDimension.map { min(1, $0 / max(size.width, size.height)) } ?? 1
        var img: CIImage
        if isRAW, let p = LinearDNG.merged(url) {
            let h = HDRSource(url: url, probe: p)
            img = h.linear(maxDimension: maxDimension)
            let g = Float(exp2(h.baselineExposure))
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: CGFloat(g), y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: CGFloat(g), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(g), w: 0)])
            if let wb { img = HDRSource.balanced(img, from: asShot, to: wb) }
        } else if isRAW, let f = CIRAWFilter(imageURL: url) {
            f.scaleFactor = Float(scale)
            f.isDraftModeEnabled = scale <= 0.5
            f.boostAmount = 0
            f.exposure = 0
            f.shadowBias = 0                       // see `blackOffset`
            f.isGamutMappingEnabled = false        // it folds everything over about 0.9 down to white
            if f.isLocalToneMapSupported { f.localToneMapAmount = 0 }
            if f.isLensCorrectionSupported { f.isLensCorrectionEnabled = lensCorrection }
            if lensCorrection { f.linearSpaceFilter = LensShading(raw: url)?.filter(amount: 100) }
            if let wb { f.neutralTemperature = Float(wb.kelvin); f.neutralTint = Float(wb.tint) }
            img = f.outputImage ?? CIImage.empty()
        } else {
            var base: CIImage?
            if scale < 1, let maxDimension {
                base = SourceImage.thumbnail(url, maxPixel: maxDimension)
            } else {
                base = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
            }
            // a file's picture ends at white (YCbCr rounding can overshoot it a little): in its own
            // profile's numbers, where a Display P3 or ProPhoto file's saturated colours are inside
            let picture = base ?? CIImage.empty()
            let limits = ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0), "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)]
            let space = picture.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
            let clamped = picture.matchedFromWorkingSpace(to: space)?.applyingFilter("CIColorClamp", parameters: limits).matchedToWorkingSpace(from: space)
                ?? picture.applyingFilter("CIColorClamp", parameters: limits)
            img = BaseCurve.inverse(clamped)
        }
        return Pipeline.turn(img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY)), turns)
    }

    /// Whether its own white balance is another than `wb` by more than the camera's rounding.
    func differs(from wb: (kelvin: Double, tint: Double)) -> Bool {
        isRAW && (abs(asShot.kelvin - wb.kelvin) > 5 || abs(asShot.tint - wb.tint) > 0.3)
    }
}

/// Pixels of a picture on the CPU: `w` × `h` × 4 floats, top row first.
public struct MergePixels: Sendable {
    public let w: Int, h: Int
    public var px: [Float]

    public init(w: Int, h: Int, px: [Float]) { self.w = w; self.h = h; self.px = px }

    static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                                             .cacheIntermediates: false])
    static let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    /// Renders `img` (extent from 0,0) as linear floats.
    public init(_ img: CIImage) {
        let r = img.extent.integral
        let w = max(1, Int(r.width)), h = max(1, Int(r.height))
        self.w = w; self.h = h
        var buf = [Float](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { b in
            Self.context.render(img, toBitmap: b.baseAddress!, rowBytes: w * 16,
                                bounds: CGRect(x: r.minX, y: r.minY, width: CGFloat(w), height: CGFloat(h)),
                                format: .RGBAf, colorSpace: Self.linearSRGB)
        }
        px = buf
    }

    @inline(__always) public func lum(_ i: Int) -> Float { 0.2126 * px[i * 4] + 0.7152 * px[i * 4 + 1] + 0.0722 * px[i * 4 + 2] }
    @inline(__always) public func peak(_ i: Int) -> Float { max(px[i * 4], px[i * 4 + 1], px[i * 4 + 2]) }

    /// As a CIImage again (top row first, like `init(_:)` read it).
    public func ciImage() -> CIImage {
        let d = px.withUnsafeBytes { Data($0) }
        return CIImage(bitmapData: d, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: Self.linearSRGB)
    }

    /// Half the size (2 × 2 box averages).
    public func halved() -> MergePixels {
        let ow = max(1, w / 2), oh = max(1, h / 2)
        var out = [Float](repeating: 0, count: ow * oh * 4)
        px.withUnsafeBufferPointer { sb in
            let sp = sb.baseAddress!
            out.withUnsafeMutableBufferPointer { ob in
                let op = ob.baseAddress!
                for y in 0..<oh {
                    for x in 0..<ow {
                        let a = sp + ((2 * y) * w + 2 * x) * 4, b = a + w * 4
                        let o = op + (y * ow + x) * 4
                        for c in 0..<4 { o[c] = (a[c] + a[c + 4] + b[c] + b[c + 4]) * 0.25 }
                        // alpha: covered only where all four were
                        o[3] = min(min(a[3], a[7]), min(b[3], b[7]))
                    }
                }
            }
        }
        return MergePixels(w: ow, h: oh, px: out)
    }

    /// The share `q` (0…1) quantile of the brightest channel, over pixels whose alpha is set.
    public func peakQuantile(_ q: Double) -> Float {
        var v: [Float] = []
        v.reserveCapacity(w * h / 4 + 1)
        var i = 0
        while i < w * h { if px[i * 4 + 3] > 0.5 { v.append(peak(i)) }; i += 2 }
        guard !v.isEmpty else { return 1 }
        v.sort()
        return v[min(v.count - 1, Int(Double(v.count - 1) * q))]
    }
}
