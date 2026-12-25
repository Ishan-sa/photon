import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Save for Web's optimizer: an image and a WebSettings in, the file's bytes out (with what the
// annotations need: the colours used, the table). Used by the dialog's previews (which show the
// decoded result, artefacts and all), its Save, and photon-cli's doc save-for-web.

public struct WebOutput: Sendable {
    public var data: Data
    public var settings: WebSettings
    public var width: Int
    public var height: Int
    /// GIF / PNG-8: the colour table written (the transparent entry not counted).
    public var palette: [PaletteColor] = []
    /// GIF / PNG-8: the table holds a transparent entry.
    public var hasTransparentIndex = false
    /// How many frames are in it (WebAnimation.swift).
    public var frames = 1
    public var bytes: Int { data.count }
    /// The colour count the annotation shows (transparency counts as one, as in Photoshop).
    public var colorsUsed: Int? { settings.format.isIndexed ? palette.count + (hasTransparentIndex ? 1 : 0) : nil }
}

public enum WebOptimize {
    /// Straight (unpremultiplied) RGBA bytes of `image` drawn in `space`.
    public static func rgba(_ image: CGImage, space: CGColorSpace) -> (width: Int, height: Int, bytes: [UInt8]) {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { p in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        for i in stride(from: 0, to: buf.count, by: 4) {
            let a = Int(buf[i + 3])
            guard a > 0, a < 255 else { continue }
            for c in 0..<3 { buf[i + c] = UInt8(min(255, (Int(buf[i + c]) * 255 + a / 2) / a)) }
        }
        return (w, h, buf)
    }

    /// Image Size: `image` at `percent` %, resampled as `resample` says.
    public static func scaled(_ image: CGImage, percent: Double, resample: WebResample = .bicubic) -> CGImage {
        guard abs(percent - 100) > 0.001, percent > 0 else { return image }
        let w = max(1, Int((Double(image.width) * percent / 100).rounded())), h = max(1, Int((Double(image.height) * percent / 100).rounded()))
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        if resample == .bicubicSharper {
            let ci = CIImage(cgImage: image)
            let f = CIFilter(name: "CILanczosScaleTransform")!
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(Double(h) / Double(image.height), forKey: kCIInputScaleKey)
            f.setValue(Double(w) / Double(image.width) / (Double(h) / Double(image.height)), forKey: kCIInputAspectRatioKey)
            if let out = f.outputImage, let cg = CIContext().createCGImage(out, from: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: space) {
                return cg
            }
        }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = switch resample {
        case .nearestNeighbor: .none
        case .bilinear: .low
        default: .high
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    /// Optimizes `image` (already in the colour space the file is for; `space` is written into
    /// a JPEG with Embed Color Profile). `gray`: a Grayscale document's; JPEG and PNG-24 get one channel.
    public static func encode(_ image: CGImage, _ settings: WebSettings, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!,
                              gray: Bool = false) throws -> WebOutput {
        let s = settings.normalized
        var img = image
        if s.format == .jpeg, s.blur > 0 { img = blurred(img, s.blur, space: space) }
        let (w, h, px) = rgba(img, space: space)
        let matteColor: RGB? = gray ? s.matte.map { GrayProfile.gamma22.color(GrayProfile.gamma22.numbers($0)) } : s.matte
        let matte = matteColor.map { (Int(($0.r * 255).rounded()), Int(($0.g * 255).rounded()), Int(($0.b * 255).rounded())) }
        let fill = matte ?? (255, 255, 255)

        func flattened(onto m: (Int, Int, Int)) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: w * h * 3)
            for i in 0..<(w * h) {
                let a = Int(px[i * 4 + 3])
                out[i * 3] = UInt8((Int(px[i * 4]) * a + m.0 * (255 - a) + 127) / 255)
                out[i * 3 + 1] = UInt8((Int(px[i * 4 + 1]) * a + m.1 * (255 - a) + 127) / 255)
                out[i * 3 + 2] = UInt8((Int(px[i * 4 + 2]) * a + m.2 * (255 - a) + 127) / 255)
            }
            return out
        }

        switch s.format {
        case .jpeg:
            let rgb = flattened(onto: fill)
            guard var cg = cgImage(rgb: rgb, w, h, space: space) else { throw WebError.encode("JPEG") }
            if gray { cg = DocumentPixels.forFile(cg, gray: true) }
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw WebError.encode("JPEG") }
            var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: Double(s.quality) / 100]
            if s.progressive { props[kCGImagePropertyJFIFDictionary] = [kCGImagePropertyJFIFIsProgressive: true] }
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw WebError.encode("JPEG") }
            let bytes = s.embedProfile ? WebEncoders.embedICC(data as Data, (cg.colorSpace?.copyICCData() as Data?) ?? Data())
                                        : WebEncoders.stripICC(data as Data)
            return WebOutput(data: bytes, settings: s, width: w, height: h)
        case .png24:
            if s.transparency, hasAlpha(px) {
                let pixels = gray ? .grayAlpha((0..<(w * h)).flatMap { [px[$0 * 4], px[$0 * 4 + 3]] }) : WebEncoders.PNGPixels.rgba(px)
                return WebOutput(data: WebEncoders.png(width: w, height: h, pixels, interlaced: s.interlaced), settings: s, width: w, height: h)
            }
            let rgb = flattened(onto: s.transparency ? (255, 255, 255) : fill)
            let pixels = gray ? .gray((0..<(w * h)).map { rgb[$0 * 3] }) : WebEncoders.PNGPixels.rgb(rgb)
            return WebOutput(data: WebEncoders.png(width: w, height: h, pixels, interlaced: s.interlaced), settings: s, width: w, height: h)
        case .gif, .png8:
            return indexed(px, w, h, s, matte: matte)
        }
    }

    static func hasAlpha(_ px: [UInt8]) -> Bool {
        var i = 3
        while i < px.count { if px[i] < 255 { return true }; i += 4 }
        return false
    }

    /// The picture a colour table is made for: transparency decided, partly transparent pixels blended.
    static func indexedPixels(_ px: [UInt8], _ w: Int, _ h: Int, _ s: WebSettings, matte: (Int, Int, Int)?) -> WebPixels {
        let n = w * h
        var alpha = [UInt8](repeating: 255, count: n)
        for i in 0..<n { alpha[i] = px[i * 4 + 3] }
        let opaque: [Bool] = s.transparency
            ? WebPalette.opaque(alpha: alpha, width: w, height: h, dither: s.transparencyDither, amount: s.transparencyDitherAmount)
            : [Bool](repeating: true, count: n)
        // colours: partly transparent pixels blend into the matte (white with Transparency off and
        // no matte; with Transparency on and no matte they keep their colour)
        var rgb = [UInt8](repeating: 0, count: n * 3)
        let blendTo = s.transparency ? matte : (matte ?? (255, 255, 255))
        for i in 0..<n {
            let a = Int(alpha[i])
            for c in 0..<3 {
                let v = Int(px[i * 4 + c])
                if let m = blendTo {
                    let mc = c == 0 ? m.0 : c == 1 ? m.1 : m.2
                    rgb[i * 3 + c] = UInt8((v * a + mc * (255 - a) + 127) / 255)
                } else {
                    rgb[i * 3 + c] = UInt8(v)
                }
            }
        }
        return WebPixels(width: w, height: h, rgb: rgb, opaque: opaque)
    }

    /// Lossy (GIF): a pixel close to the one before takes its index, so LZW finds longer runs.
    static func lossy(_ indices: [UInt8], _ p: WebPixels, _ table: [PaletteColor], _ s: WebSettings) -> [UInt8] {
        guard s.format == .gif, s.lossy > 0 else { return indices }
        var idx = indices
        let tol = Double(s.lossy) / 100 * 48, w = p.width
        for y in 0..<p.height {
            for x in 1..<max(1, w) {
                let i = y * w + x
                guard p.opaque[i], p.opaque[i - 1] else { continue }
                let a = table[Int(idx[i])], b = table[Int(idx[i - 1])]
                if max(abs(Double(a.r) - Double(b.r)), abs(Double(a.g) - Double(b.g)), abs(Double(a.b) - Double(b.b))) <= tol { idx[i] = idx[i - 1] }
            }
        }
        return idx
    }

    /// GIF and PNG-8: transparency, the colour table, the dither, Lossy, then the file.
    static func indexed(_ px: [UInt8], _ w: Int, _ h: Int, _ s: WebSettings, matte: (Int, Int, Int)?) -> WebOutput {
        let pixels = indexedPixels(px, w, h, s, matte: matte), n = w * h, opaque = pixels.opaque
        let anyTransparent = opaque.contains(false)
        let room = max(1, min(256, s.colors) - (anyTransparent ? 1 : 0))
        var table = WebPalette.build(pixels, reduction: s.reduction, count: s.reduction == .grayscale ? s.colors : room)
        table = WebPalette.webSnap(table, percent: s.webSnap)
        if anyTransparent && table.count > 255 { table = Array(table.prefix(255)) }
        var idx = lossy(WebPalette.map(pixels, table: table, dither: s.dither, amount: s.ditherAmount), pixels, table, s)
        // keep only the entries used (fixed palettes especially), most used first
        var used = [Int](repeating: 0, count: table.count)
        for i in 0..<n where opaque[i] { used[Int(idx[i])] += 1 }
        let keep = table.indices.filter { used[$0] > 0 }.sorted { used[$0] > used[$1] }
        var remap = [UInt8](repeating: 0, count: max(1, table.count))
        for (new, old) in keep.enumerated() { remap[old] = UInt8(new) }
        var final = keep.map { table[$0] }
        if final.isEmpty { final = [PaletteColor(255, 255, 255)] }
        let tIndex = anyTransparent ? final.count : nil
        for i in 0..<n { idx[i] = opaque[i] ? remap[Int(idx[i])] : UInt8(tIndex ?? 0) }
        var tablePlus = final
        if anyTransparent { tablePlus.append(matte.map { PaletteColor(UInt8($0.0), UInt8($0.1), UInt8($0.2)) } ?? PaletteColor(255, 255, 255)) }
        let data: Data
        if s.format == .gif {
            data = WebEncoders.gif(width: w, height: h, indices: idx, palette: tablePlus, transparent: tIndex, interlaced: s.interlaced)
        } else {
            let alphaTable: [UInt8]? = tIndex.map { t in (0..<tablePlus.count).map { $0 == t ? 0 : 255 } }
            data = WebEncoders.png(width: w, height: h, .indexed(idx, palette: tablePlus, alpha: alphaTable), interlaced: s.interlaced)
        }
        return WebOutput(data: data, settings: s, width: w, height: h, palette: final, hasTransparentIndex: anyTransparent)
    }

    static func cgImage(rgb: [UInt8], _ w: Int, _ h: Int, space: CGColorSpace) -> CGImage? {
        var rgbx = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) { rgbx[i * 4] = rgb[i * 3]; rgbx[i * 4 + 1] = rgb[i * 3 + 1]; rgbx[i * 4 + 2] = rgb[i * 3 + 2] }
        guard let provider = CGDataProvider(data: Data(rgbx) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }

    static func blurred(_ image: CGImage, _ radius: Double, space: CGColorSpace) -> CGImage {
        let ci = CIImage(cgImage: image)
        let out = ci.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: ci.extent)
        return CIContext().createCGImage(out, from: ci.extent, format: .RGBA8, colorSpace: space) ?? image
    }

    /// The optimized file decoded, for the previews.
    public static func preview(_ out: WebOutput) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(out.data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

public enum WebError: Error, LocalizedError, Equatable {
    case encode(String)
    /// An animation of so many frames that they don't fit in memory together.
    case tooLarge(Int)
    public var errorDescription: String? {
        switch self {
        case .encode(let f): "The \(f) file couldn't be written."
        case .tooLarge(let n): "The animation is too large to save this way: \(n) frames at this size. Make it smaller with Image Size, or render it as a video."
        }
    }
}

// MARK: - Slices

public enum WebExport {
    /// One slice's optimized file.
    public struct SliceFile: Sendable {
        public var slice: NumberedSlice
        public var name: String
        public var output: WebOutput
        /// Where it sits in the (Image Size-scaled) image, px, top-left origin.
        public var rect: CGRect = .zero
        public var fileName: String { name + "." + output.settings.format.fileExtension }
    }

    /// The settings a slice is optimized with: its own (a user slice's), or `base`.
    public static func settings(for s: NumberedSlice, in doc: PhotonDocument, base: WebSettings) -> WebSettings {
        s.userID.flatMap { id in doc.slices.first { $0.id == id }?.web } ?? base
    }

    /// Optimizes each slice of `composite` (the canvas at 100 %, top-left origin) with its
    /// settings, after Image Size's `percent`. No Image slices are left out.
    public static func optimize(_ slices: [NumberedSlice], of composite: CGImage, doc: PhotonDocument, documentName: String,
                                base: WebSettings, percent: Double = 100, resample: WebResample = .bicubic,
                                space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!, animation: WebAnimation? = nil) throws -> [SliceFile] {
        let scaled = WebOptimize.scaled(composite, percent: percent, resample: resample)
        let k = Double(scaled.width) / Double(max(1, composite.width))
        var out: [SliceFile] = []
        var names = Set<String>()
        for s in slices {
            if let id = s.userID, doc.slices.first(where: { $0.id == id })?.kind == .noImage { continue }
            let r = CGRect(x: (s.rect.minX * k).rounded(), y: (s.rect.minY * k).rounded(),
                           width: (s.rect.maxX * k).rounded() - (s.rect.minX * k).rounded(), height: (s.rect.maxY * k).rounded() - (s.rect.minY * k).rounded())
                .intersection(CGRect(x: 0, y: 0, width: scaled.width, height: scaled.height))
            guard !r.isEmpty, let piece = scaled.cropping(to: r) else { continue }
            let set = settings(for: s, in: doc, base: base)
            let name = SafeFiles.uniqueName(ArtboardOps.fileName(SliceOps.name(of: s, in: doc, documentName: documentName)), ext: set.format.fileExtension, taken: &names)
            // (the animation's frames are already at `percent`)
            let made = try WebOptimize.animates(set) ? animation?.cropped(to: r).map { try WebOptimize.encode($0, set, space: space, gray: doc.canvas.isGray) } : nil
            out.append(SliceFile(slice: s, name: name, output: try made ?? WebOptimize.encode(piece, set, space: space, gray: doc.canvas.isGray), rect: r))
        }
        return out
    }

    /// The optimized slices put back together (decoded), `size` px: what the dialog's panes show.
    /// `frame`: which frame of the animated ones (the last for a file with fewer).
    public static func assemble(_ files: [SliceFile], size: CGSize, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!, frame: Int = 0) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        for f in files {
            guard let img = frame > 0 && f.output.frames > 1 ? WebOptimize.frame(f.output.data, frame) : WebOptimize.preview(f.output) else { continue }
            ctx.draw(img, in: CGRect(x: f.rect.minX, y: CGFloat(h) - f.rect.maxY, width: f.rect.width, height: f.rect.height))
        }
        return ctx.makeImage()
    }

    /// Writes the files into `folder` (Save Optimized As with Images Only: the dialog passes an
    /// "images" folder when there are user slices). Returns their URLs.
    @discardableResult
    public static func write(_ files: [SliceFile], to folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try files.map { f in
            let url = folder.appendingPathComponent(f.fileName)
            try SafeFiles.checkOutput(url)
            try f.output.data.write(to: url, options: .atomic)
            return url
        }
    }
}
