import CoreImage
import ImageIO

public enum WatermarkError: Error, LocalizedError {
    case unreadable(URL)
    public var errorDescription: String? {
        if case .unreadable(let u) = self { return "Can't read the watermark logo at \(u.path)." }
        return nil
    }
}

/// A logo watermark, bottom-right (sized to match the old Lightroom MLS preset).
public struct Watermark: @unchecked Sendable {
    public static let widthFrac = 558.0 / 6000
    public static let rightFrac = 44.0 / 6000
    public static let bottomFrac = 55.0 / 6000

    let logo: CIImage   // trimmed to visible pixels, origin (0,0)

    public init(logoURL: URL) throws {
        guard let src = CGImageSourceCreateWithURL(logoURL as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw WatermarkError.unreadable(logoURL) }
        let bbox = Self.alphaBounds(cg)                                   // top-left space
        let ci = CIImage(cgImage: cg)
        let r = CGRect(x: bbox.minX, y: CGFloat(cg.height) - bbox.maxY, width: bbox.width, height: bbox.height)
        logo = ci.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
    }

    public var logoAspect: Double { Double(logo.extent.width / logo.extent.height) }

    /// Logo rectangle in top-left pixel space (same rounding as watermark.py).
    public static func rect(forImageWidth W: Double, imageHeight H: Double, logoAspect: Double) -> CGRect {
        let tw = (W * widthFrac).rounded()
        let th = (tw / logoAspect).rounded()
        let x = W - (W * rightFrac).rounded() - tw
        let y = H - (W * bottomFrac).rounded() - th
        return CGRect(x: x, y: y, width: tw, height: th)
    }

    public func place(on image: CIImage) -> CIImage {
        let W = Double(image.extent.width), H = Double(image.extent.height)
        let r = Self.rect(forImageWidth: W, imageHeight: H, logoAspect: logoAspect)
        let f = CIFilter(name: "CILanczosScaleTransform")!
        f.setValue(logo, forKey: kCIInputImageKey)
        let sx = r.width / logo.extent.width, sy = r.height / logo.extent.height
        // CILanczosScaleTransform: y scale = scale, x scale = scale × aspectRatio
        f.setValue(sy, forKey: kCIInputScaleKey)
        f.setValue(sx / sy, forKey: kCIInputAspectRatioKey)
        var mark = f.outputImage!
        mark = mark.transformed(by: CGAffineTransform(translationX: -mark.extent.minX, y: -mark.extent.minY))
        // Core Image is y-up: bottom gap = H - (top + height)
        mark = mark.transformed(by: CGAffineTransform(translationX: r.minX, y: CGFloat(H) - r.maxY))
        return mark.composited(over: image).cropped(to: image.extent)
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

/// Where the app keeps its own copy of the logo (the T7 isn't always plugged in).
public enum LogoStore {
    public static var supportFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Photon", isDirectory: true)
    }
    public static var installedLogo: URL { supportFolder.appendingPathComponent("logo.png") }
    public static let candidates = [
        NSString(string: "~/Library/Application Support/Infocus Studio/logo.png").expandingTildeInPath,
        "/Volumes/4TB T7/Line logo infocus@4x.png",
        NSString(string: "~/Desktop/Infocus Creations/Logos/Line logo infocus@4x.png").expandingTildeInPath,
    ]

    /// Copies the default logo in on first use. Returns the logo to use, if any.
    @discardableResult
    public static func ensureInstalled() -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: installedLogo.path) { return installedLogo }
        for c in candidates where fm.fileExists(atPath: c) {
            try? fm.createDirectory(at: supportFolder, withIntermediateDirectories: true)
            if (try? fm.copyItem(atPath: c, toPath: installedLogo.path)) != nil { return installedLogo }
        }
        return nil
    }

    public static func install(from url: URL) throws {
        let fm = FileManager.default
        _ = try Watermark(logoURL: url)       // validate it's an image
        try fm.createDirectory(at: supportFolder, withIntermediateDirectories: true)
        if fm.fileExists(atPath: installedLogo.path) { try fm.removeItem(at: installedLogo) }
        try fm.copyItem(at: url, to: installedLogo)
    }
}
