import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Foundation
@testable import PhotonCore

enum TestImages {
    static let ctx = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, .cacheIntermediates: false])

    static func dir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("is-img-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Builds an 8-bit sRGB CGImage from a per-pixel closure (top-left origin, 0…255).
    static func cgImage(_ w: Int, _ h: Int, _ px: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
        var data = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let (r, g, b) = px(x, y); let i = (y * w + x) * 4
            data[i] = r; data[i + 1] = g; data[i + 2] = b
        } }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let provider = CGDataProvider(data: Data(data) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func write(_ cg: CGImage, to url: URL, type: UTType = .png, props: [CFString: Any] = [:]) {
        let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, cg, props as CFDictionary)
        precondition(CGImageDestinationFinalize(d))
    }

    /// Linear-light RGBA float pixels, top-left origin.
    static func pixels(_ img: CIImage) -> (w: Int, h: Int, p: [Float]) {
        let w = Int(img.extent.width), h = Int(img.extent.height)
        var buf = [Float](repeating: 0, count: w * h * 4)
        ctx.render(img, toBitmap: &buf, rowBytes: w * 16, bounds: img.extent, format: .RGBAf,
                   colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)
        // CI bitmaps come out bottom-up relative to CI's y-up extent: row 0 = top of image.
        return (w, h, buf)
    }

    /// 8-bit sRGB pixels (top-left origin).
    static func srgb8(_ img: CIImage) -> (w: Int, h: Int, p: [UInt8]) {
        let w = Int(img.extent.width), h = Int(img.extent.height)
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(img, toBitmap: &buf, rowBytes: w * 4, bounds: img.extent, format: .RGBA8,
                   colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return (w, h, buf)
    }
}
