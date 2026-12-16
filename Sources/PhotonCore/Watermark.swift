import CoreImage
import ImageIO

public enum WatermarkError: Error, LocalizedError {
    case unreadable(URL)
    public var errorDescription: String? {
        if case .unreadable(let u) = self { return "Can't read the watermark image at \(u.path)." }
        return nil
    }
}

/// A watermark image placed on exports. Transparent padding around the artwork is trimmed so
/// the size and margins apply to what you actually see.
public struct Watermark: @unchecked Sendable {
    let image: CIImage   // trimmed to visible pixels, origin (0,0)
    public let style: WatermarkStyle

    public init(_ style: WatermarkStyle) throws {
        let url = URL(fileURLWithPath: style.imagePath)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw WatermarkError.unreadable(url) }
        let bbox = Self.alphaBounds(cg)                                   // top-left space
        let ci = CIImage(cgImage: cg)
        let r = CGRect(x: bbox.minX, y: CGFloat(cg.height) - bbox.maxY, width: bbox.width, height: bbox.height)
        image = ci.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        self.style = style
    }

    public var aspect: Double { Double(image.extent.width / image.extent.height) }

    /// Where the watermark goes, in top-left pixel coordinates of a W×H photo.
    public func rect(width W: Double, height H: Double) -> CGRect {
        let tw = max(1, (W * style.size).rounded())
        let th = max(1, (tw / aspect).rounded())
        let m = (W * style.margin).rounded()
        let x: Double, y: Double
        switch style.corner {
        case .bottomRight: x = W - m - tw; y = H - m - th
        case .bottomLeft: x = m; y = H - m - th
        case .topRight: x = W - m - tw; y = m
        case .topLeft: x = m; y = m
        case .center: x = ((W - tw) / 2).rounded(); y = ((H - th) / 2).rounded()
        }
        return CGRect(x: x, y: y, width: tw, height: th)
    }

    public func place(on photo: CIImage) -> CIImage {
        let W = Double(photo.extent.width), H = Double(photo.extent.height)
        let r = rect(width: W, height: H)
        let f = CIFilter(name: "CILanczosScaleTransform")!
        f.setValue(image, forKey: kCIInputImageKey)
        let sx = r.width / image.extent.width, sy = r.height / image.extent.height
        // CILanczosScaleTransform: y scale = scale, x scale = scale × aspectRatio
        f.setValue(sy, forKey: kCIInputScaleKey)
        f.setValue(sx / sy, forKey: kCIInputAspectRatioKey)
        var mark = f.outputImage!
        mark = mark.transformed(by: CGAffineTransform(translationX: -mark.extent.minX, y: -mark.extent.minY))
        if style.opacity < 1 {
            mark = mark.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(style.opacity))])
        }
        // Core Image is y-up: bottom gap = H - (top + height)
        mark = mark.transformed(by: CGAffineTransform(translationX: r.minX, y: CGFloat(H) - r.maxY))
        return mark.composited(over: photo).cropped(to: photo.extent)
    }

    static func alphaBounds(_ cg: CGImage) -> CGRect {
        let w = cg.width, h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where buf[(y * w + x) * 4 + 3] > 0 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        if maxX < 0 { return CGRect(x: 0, y: 0, width: w, height: h) }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}
