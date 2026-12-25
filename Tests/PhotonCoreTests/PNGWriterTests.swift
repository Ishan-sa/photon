import CoreGraphics
import CoreImage
import Foundation
import ImageIO
@testable import PhotonCore
import Testing
import UniformTypeIdentifiers

/// `PNGWriter` must decode to exactly what ImageIO's PNG of the same bitmap decodes to: the same
/// numbers, the same layout and the same colour space.
@Suite struct PNGWriterTests {
    /// A test bitmap: noise and ramps, with an alpha ramp (zero to full) unless `opaque`.
    static func bitmap(_ w: Int, _ h: Int, bits: Int, space: CGColorSpace, alpha: CGImageAlphaInfo, little: Bool = true) -> CGImage {
        var rng = SystemRandomNumberGenerator()
        let bpr = w * 4 * bits / 8
        var bytes = [UInt8](repeating: 0, count: bpr * h)
        let maxV = bits == 16 ? 65535 : 255
        for y in 0..<h {
            for x in 0..<w {
                let a: Int = alpha == .noneSkipLast ? maxV : (x * maxV / max(1, w - 1))
                var px = [0, 0, 0, a]
                for c in 0..<3 {
                    let v = (c == 0 ? x * maxV / w : c == 1 ? y * maxV / h : Int.random(in: 0...maxV, using: &rng))
                    px[c] = alpha == .premultipliedLast ? v * a / maxV : v
                }
                for c in 0..<4 {
                    let o = y * bpr + (x * 4 + c) * bits / 8
                    if bits == 16 {
                        let v = UInt16(px[c])
                        bytes[o] = little ? UInt8(v & 0xff) : UInt8(v >> 8)
                        bytes[o + 1] = little ? UInt8(v >> 8) : UInt8(v & 0xff)
                    } else {
                        bytes[o] = UInt8(px[c])
                    }
                }
            }
        }
        var info = alpha.rawValue
        if bits == 16 { info |= (little ? CGBitmapInfo.byteOrder16Little : .byteOrder16Big).rawValue }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: bits, bitsPerPixel: bits * 4, bytesPerRow: bpr, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)!
    }

    static func imageIOPNG(_ image: CGImage) -> Data {
        let out = NSMutableData()
        let d = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, image, nil)
        #expect(CGImageDestinationFinalize(d))
        return out as Data
    }

    static func decode(_ d: Data) -> CGImage? {
        CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    static func check(_ image: CGImage) throws {
        let fast = try #require(PNGWriter.data(image))
        let a = try #require(decode(imageIOPNG(image)))
        let b = try #require(decode(fast))
        #expect(a.width == b.width && a.height == b.height)
        #expect(a.bitsPerComponent == b.bitsPerComponent && a.bitsPerPixel == b.bitsPerPixel)
        #expect(a.alphaInfo == b.alphaInfo && a.bitmapInfo == b.bitmapInfo)
        #expect(DocColorSpace.matching(a.colorSpace) == DocColorSpace.matching(b.colorSpace))
        if image.colorSpace?.name == CGColorSpace.adobeRGB1998 {
            // ImageIO embeds its own rewrite of Adobe RGB (544 bytes, read back unnamed); this
            // writer embeds the colour space's own profile, read back as Adobe RGB (1998) by name.
            #expect(b.colorSpace?.name == CGColorSpace.adobeRGB1998)
        } else {
            #expect(a.colorSpace?.name == b.colorSpace?.name)
            #expect(a.colorSpace?.copyICCData() as Data? == b.colorSpace?.copyICCData() as Data?)
        }
        #expect(a.dataProvider?.data as Data? == b.dataProvider?.data as Data?, "pixels differ")
    }

    /// Masks, channels and saved selections: 8-bit grey, with padded rows too.
    @Test func greyIsTheSameAsImageIO() throws {
        var rng = SystemRandomNumberGenerator()
        let spaces = [CGColorSpaceCreateDeviceGray()] + [CGColorSpace.linearGray, CGColorSpace.genericGrayGamma2_2, CGColorSpace.extendedLinearGray].compactMap { CGColorSpace(name: $0) }.filter { !CGColorSpaceUsesExtendedRange($0) }
        for space in spaces {
            for (w, h, pad) in [(1, 1, 0), (257, 91, 0), (640, 513, 32)] {
                let row = w + pad
                let bytes = (0..<row * h).map { i in i % 3 == 0 ? UInt8.random(in: 0...255, using: &rng) : UInt8((i % row) * 255 / row) }
                let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: row, space: space,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: CGDataProvider(data: Data(bytes) as CFData)!,
                                    decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
                try Self.check(image)
            }
        }
    }

    @Test(arguments: [8, 16])
    func sameAsImageIO(bits: Int) throws {
        let spaces = [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.rommrgb, CGColorSpace.adobeRGB1998]
        for name in spaces {
            let cs = CGColorSpace(name: name)!
            for alpha in [CGImageAlphaInfo.premultipliedLast, .last, .noneSkipLast] {
                try Self.check(Self.bitmap(301, 97, bits: bits, space: cs, alpha: alpha))
            }
        }
    }

    @Test func bigEndianSixteenBit() throws {
        try Self.check(Self.bitmap(130, 40, bits: 16, space: CGColorSpace(name: CGColorSpace.rommrgb)!, alpha: .premultipliedLast, little: false))
    }

    @Test func tinyAndTallImages() throws {
        let cs = CGColorSpace(name: CGColorSpace.displayP3)!
        for (w, h) in [(1, 1), (3, 1), (1, 500), (2000, 3)] {
            try Self.check(Self.bitmap(w, h, bits: 16, space: cs, alpha: .premultipliedLast))
        }
    }

    /// What Core Image hands `DocumentPixels.cgImage` for a 16-bit layer, through the package.
    @Test func renderedLayerThroughThePackage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pngw-\(UUID().uuidString).photon")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pkg = DocumentPackage(directory: dir)
        let f = DocPixelFormat(space: .proPhotoRGB, bits: 16)
        let ramp = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 400, y: 0),
            "inputColor0": CIColor(red: 0.1, green: 0.8, blue: 0.3, alpha: 0), "inputColor1": CIColor(red: 0.9, green: 0.2, blue: 0.7, alpha: 1),
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        let cg = try #require(DocumentPixels.cgImage(ramp, f))
        try Self.check(cg)
        let id = try pkg.addAsset(image: cg, format: f)
        let back = try #require(pkg.bitmap(id))
        let ref = try #require(Self.decode(Self.imageIOPNG(cg)))
        #expect(back.bitsPerComponent == 16)
        #expect(DocColorSpace.matching(back.colorSpace!) == .proPhotoRGB)
        #expect(back.dataProvider?.data as Data? == ref.dataProvider?.data as Data?)
    }

    /// `DocumentPixels.cgImage` renders into its own mapping: the same bitmap `createCGImage`
    /// makes (layout, alpha, numbers), opaque or not, 8 or 16 bits.
    @Test(arguments: [8, 16])
    func storedBitmapsAreWhatCreateCGImageMakes(bits: Int) throws {
        let ramp = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 300, y: 80),
            "inputColor0": CIColor(red: 0.1, green: 0.8, blue: 0.3, alpha: 0.2), "inputColor1": CIColor(red: 1.2, green: 0.2, blue: 0.7, alpha: 1),
        ])!.outputImage!.cropped(to: CGRect(x: 5, y: 7, width: 301, height: 97))
        let opaque = CIImage(cgImage: Self.bitmap(64, 40, bits: 8, space: CGColorSpace(name: CGColorSpace.sRGB)!, alpha: .noneSkipLast))
        for img in [ramp, opaque] {
            for space in [DocColorSpace.sRGB, .proPhotoRGB] {
                let f = DocPixelFormat(space: space, bits: bits)
                let mine = try #require(DocumentPixels.cgImage(img, f))
                let ci = try #require(DocumentRenderer.context.createCGImage(img, from: img.extent.integral, format: bits == 16 ? .RGBA16 : .RGBA8,
                                                                             colorSpace: space.cgSpace))
                #expect(mine.width == ci.width && mine.height == ci.height && mine.bitsPerPixel == ci.bitsPerPixel)
                #expect(mine.bitmapInfo == ci.bitmapInfo, "\(mine.bitmapInfo.rawValue) vs \(ci.bitmapInfo.rawValue)")
                #expect(mine.colorSpace?.name == ci.colorSpace?.name)
                // row by row (Core Image pads its rows)
                let a = try #require(mine.dataProvider?.data as Data?), b = try #require(ci.dataProvider?.data as Data?)
                let n = mine.width * mine.bitsPerPixel / 8
                let same = (0..<mine.height).allSatisfy { y in
                    a[(y * mine.bytesPerRow)..<(y * mine.bytesPerRow + n)] == b[(y * ci.bytesPerRow)..<(y * ci.bytesPerRow + n)]
                }
                if bits == 16 && img.isOpaque {
                    // createCGImage passes a 16-bit opaque image through half floats (steps of
                    // 32/65535 near white); these are the 16-bit numbers themselves
                    var exact = [Float](repeating: 0, count: mine.width * mine.height * 4)
                    DocumentRenderer.context.render(img, toBitmap: &exact, rowBytes: mine.width * 16, bounds: img.extent.integral, format: .RGBAf,
                                                    colorSpace: space.cgSpace)
                    var mineErr = 0, ciErr = 0
                    for y in 0..<mine.height { for x in 0..<(mine.width * 4) {
                        let o1 = y * mine.bytesPerRow + x * 2, o2 = y * ci.bytesPerRow + x * 2
                        let want = Int((min(max(exact[y * mine.width * 4 + x], 0), 1) * 65535).rounded())
                        mineErr = max(mineErr, abs((Int(a[o1]) | Int(a[o1 + 1]) << 8) - want))
                        ciErr = max(ciErr, abs((Int(b[o2]) | Int(b[o2 + 1]) << 8) - want))
                    } }
                    #expect(mineErr <= 1 && ciErr <= 32, "mine \(mineErr), createCGImage \(ciErr)")
                } else {
                    #expect(same, "pixels differ")
                }
            }
        }
    }

    /// A 16 bits/channel document's mask: every value comes back.
    @Test func sixteenBitGrey() throws {
        let v = SelectionBitmap(width: 256, height: 256, deep: (0..<65536).map { UInt16($0) }), cg = try #require(v.cgImage)
        let fast = try #require(PNGWriter.data(cg))
        let back = try #require(Self.decode(fast)), ref = try #require(Self.decode(Self.imageIOPNG(cg)))
        #expect(back.bitsPerComponent == 16 && back.colorSpace?.model == .monochrome)
        #expect(back.dataProvider?.data as Data? == ref.dataProvider?.data as Data?)
    }

    @Test func otherLayoutsAreLeftToImageIO() {
        let grey = CGContext(data: nil, width: 10, height: 10, bitsPerComponent: 16, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                             bitmapInfo: CGImageAlphaInfo.none.rawValue)!.makeImage()!
        #expect(PNGWriter.data(grey) == nil)
        let bgra = CGContext(data: nil, width: 10, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
        #expect(PNGWriter.data(bgra) == nil)
        let half = DocumentPixels.workingContext(10, 10, wide: true)!.makeImage()!
        #expect(PNGWriter.data(half) == nil)
    }
}
