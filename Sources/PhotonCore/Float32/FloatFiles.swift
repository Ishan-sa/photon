import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import zlib

/// Pictures of light: OpenEXR, Radiance, Portable Bit Map (PFM) and 32-bit TIFF files, opened as and saved from
/// 32 Bits/Channel documents. The system reads them all; it writes EXR with small errors and Radiance not at all, so
/// those are written here.
public enum FloatFiles {
    /// File types only a 32 Bits/Channel document has.
    public static let extensions: Set<String> = ["exr", "hdr", "rgbe", "xyze", "pfm"]
    public static func opens(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    /// The largest number kept: a half float's, so nothing further on is infinite.
    static let top: Float = 65504

    // MARK: Opening

    /// The file as a 32 Bits/Channel document, one locked Background; nil when it isn't a floating-point picture.
    public static func document(_ url: URL, into package: DocumentPackage) throws -> PhotonDocument? {
        guard opens(url) || ["tif", "tiff"].contains(url.pathExtension.lowercased()) else { return nil }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            if opens(url) { throw DocumentError.unreadable(url, "it isn't a picture Photon can read") }
            return nil
        }
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        guard opens(url) || p[kCGImagePropertyIsFloat] as? Bool == true else { return nil }
        guard let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw DocumentError.unreadable(url, "it's damaged") }
        let grey = cg.colorSpace?.model == .monochrome
        let ppi = (p[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
        let space: DocColorSpace = grey ? .workingGray : cg.colorSpace.flatMap { $0.copyICCData() as Data? }.flatMap(DocColorSpace.matching(icc:)).flatMap { $0.isGray || $0.hasPlanes ? nil : $0 } ?? .sRGB
        let turn = CGImagePropertyOrientation(rawValue: (p[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1) ?? .up
        var light = CIImage(cgImage: cg).oriented(turn)
        // OpenEXR's colours are already multiplied by their alpha (its specification says so, and other programs write it);
        // macOS takes them for ones that aren't, and multiplies them again
        if url.pathExtension.lowercased() == "exr", cg.alphaInfo == .last || cg.alphaInfo == .first { light = light.unpremultiplyingAlpha() }
        guard let made = try document(of: light, space: space, ppi: ppi, into: package) else { throw DocumentError.unreadable(url, "it's damaged") }
        var d = made
        d.source = url.path
        return d
    }

    /// `light` (1 = white) as a 32 Bits/Channel document, one locked Background; nil when there's no picture there.
    static func document(of light: CIImage, space: DocColorSpace, ppi: Double?, into package: DocumentPackage) throws -> PhotonDocument? {
        guard let p = try pixels(of: light) else { return nil }
        let canvas = DocCanvas(width: p.image.width, height: p.image.height, ppi: ppi.flatMap { $0 >= 1 && $0 <= 10_000 ? $0 : nil } ?? 72, colorSpace: space, bitDepth: 32)
        let id = try package.addAsset(image: p.image, format: canvas.pixelFormat)
        var l = DocumentLayerOps.bitmapLayer(asset: id, name: p.opaque ? DocumentFactory.backgroundName : "Layer 0", canvas: canvas)
        if p.opaque { DocumentFactory.lockAsBackground(&l) }
        return PhotonDocument(canvas: canvas, layers: [l])
    }

    /// `light` worked out once into memory, with what isn't a number (some renderers leave them) taken out.
    static func pixels(of light: CIImage) throws -> (image: CGImage, opaque: Bool)? {
        let e = light.extent.integral
        guard !e.isInfinite, e.width >= 1, e.height >= 1, e.width <= 300_000, e.height <= 300_000 else { return nil }
        let w = Int(e.width), h = Int(e.height), buf = MappedBytes()
        buf.resize(to: w * h * 16)
        guard let base = buf.base else { throw PixelAdjustError.failed("There isn't enough memory for the picture.") }
        DocumentPixels.floatContext.render(light, toBitmap: base, rowBytes: w * 16, bounds: e, format: .RGBAf, colorSpace: DocumentPixels.linearSRGB)
        let opaque = clean(base, w * h)
        return FloatPSD.picture(buf, w, h, opaque: opaque, space: DocumentPixels.linearSRGB).map { ($0, opaque) }
    }

    /// Takes out infinities and what isn't a number. True when every pixel is opaque.
    private static func clean(_ p: UnsafeMutablePointer<UInt8>, _ n: Int) -> Bool {
        p.withMemoryRebound(to: Float.self, capacity: n * 4) { f in
            var opaque = true
            for i in 0..<(n * 4) {
                let v = f[i]
                if v.isNaN { f[i] = 0 } else if v > top { f[i] = top } else if v < -top { f[i] = -top }
                if i & 3 == 3, f[i] < 1 { opaque = false }
            }
            return opaque
        }
    }

    // MARK: Saving

    /// The flattened document's light in `format`, at `scale`. Radiance and PFM have no transparency: on white.
    static func encoded(_ doc: PhotonDocument, renderer: DocumentRenderer, format: ExportOptions.Format, scale: CGFloat, profile: ExportOptions.ColorProfile) throws -> (data: Data, size: CGSize) {
        var img = DocumentRenderer.wholePixels(renderer.render(doc, scale: scale), doc.size, scale)
        let e = img.extent.integral, w = Int(e.width), h = Int(e.height), grey = doc.canvas.isGray
        if format == .hdr || format == .pfm { img = img.composited(over: CIImage(color: .white).cropped(to: e)) }
        if grey { img = GrayProfile.linear.decode(GrayProfile.linear.encode(img)) }
        let space = format == .tiff && !grey ? profile.space.lightSpace : DocumentPixels.linearSRGB
        let buf = MappedBytes()
        buf.resize(to: w * h * 16)
        guard w > 0, h > 0, let base = buf.base else { throw DocExporter.Failure("The document couldn't be rendered.") }
        DocumentPixels.floatContext.render(img, toBitmap: base, rowBytes: w * 16, bounds: e, format: .RGBAf, colorSpace: space)
        let opaque = clean(base, w * h)
        let data: Data? = base.withMemoryRebound(to: Float.self, capacity: w * h * 4) { p in
            switch format {
            case .exr: return exr(p, w, h, alpha: !opaque, grey: grey, ppi: doc.canvas.ppi)
            case .hdr: return radiance(p, w, h)
            case .pfm: return pfm(p, w, h, grey: grey)
            default:
                guard grey, opaque else {
                    return FloatTIFF.data(p, rowBytes: w * 16, width: w, height: h, channels: 4, icc: space.copyICCData() as Data?, ppi: doc.canvas.ppi, skipAlpha: opaque)
                }
                let one = [Float](unsafeUninitializedCapacity: w * h) { o, n in for i in 0..<(w * h) { o[i] = p[i * 4] }; n = w * h }
                return one.withUnsafeBytes { FloatTIFF.data($0.baseAddress!, rowBytes: w * 4, width: w, height: h, channels: 1,
                                                            icc: CGColorSpace(name: CGColorSpace.linearGray)?.copyICCData() as Data?, ppi: doc.canvas.ppi) }
            }
        }
        guard let data else { throw DocExporter.Failure("The file couldn't be made.") }
        return (data, CGSize(width: w, height: h))
    }

    /// OpenEXR: scan lines, 32-bit float channels, ZIP in blocks of 16 lines, made in parallel.
    static func exr(_ p: UnsafePointer<Float>, _ w: Int, _ h: Int, alpha: Bool, grey: Bool, ppi: Double) -> Data {
        let names = (alpha ? ["A"] : []) + (grey ? ["Y"] : ["B", "G", "R"]), from = (alpha ? [3] : []) + (grey ? [0] : [2, 1, 0])
        func i32(_ v: Int) -> [UInt8] { let u = UInt32(bitPattern: Int32(v)); return (0..<4).map { UInt8(u >> (8 * UInt32($0)) & 255) } }
        func f32(_ v: Float) -> [UInt8] { i32(Int(Int32(bitPattern: v.bitPattern))) }
        var head: [UInt8] = [0x76, 0x2f, 0x31, 0x01, 2, 0, 0, 0]
        func attribute(_ name: String, _ type: String, _ v: [UInt8]) {
            head.append(contentsOf: name.utf8); head.append(0)
            head.append(contentsOf: type.utf8); head.append(0)
            head.append(contentsOf: i32(v.count)); head.append(contentsOf: v)
        }
        var list: [UInt8] = []
        for n in names {                                                // 32-bit float, every pixel
            list.append(contentsOf: n.utf8); list.append(0)
            for v in [2, 0, 1, 1] { list.append(contentsOf: i32(v)) }
        }
        list.append(0)
        attribute("channels", "chlist", list)
        attribute("compression", "compression", [3])
        let box = i32(0) + i32(0) + i32(w - 1) + i32(h - 1)
        attribute("dataWindow", "box2i", box); attribute("displayWindow", "box2i", box)
        attribute("lineOrder", "lineOrder", [0]); attribute("pixelAspectRatio", "float", f32(1))
        attribute("screenWindowCenter", "v2f", f32(0) + f32(0)); attribute("screenWindowWidth", "float", f32(1))
        attribute("xDensity", "float", f32(Float(ppi)))
        head.append(0)

        let lines = 16, blocks = (h + lines - 1) / lines, row = w * 4 * names.count
        let pieces = (0..<blocks).map { _ in MappedBytes() }
        struct Source: @unchecked Sendable { let p: UnsafePointer<Float> }
        let source = Source(p: p)
        DispatchQueue.concurrentPerform(iterations: blocks) { b in
            let y0 = b * lines, y1 = min(h, y0 + lines), n = row * (y1 - y0)
            // the bytes in two halves, even ones first, each then as its difference from the one before
            var raw = [UInt8](repeating: 0, count: n), half = [UInt8](repeating: 0, count: n)
            raw.withUnsafeMutableBytes { r in
                var at = 0
                for y in y0..<y1 { for c in from { for x in 0..<w { r.storeBytes(of: source.p[(y * w + x) * 4 + c].bitPattern.littleEndian, toByteOffset: at, as: UInt32.self); at += 4 } } }
            }
            let mid = (n + 1) / 2
            for i in 0..<n { half[i & 1 == 0 ? i / 2 : mid + i / 2] = raw[i] }
            var last = half[0]
            for i in stride(from: 1, to: n, by: 1) { let v = half[i]; half[i] = v &- last &+ 128; last = v }
            var size = compressBound(uLong(n)), packed = [UInt8](repeating: 0, count: Int(size))
            let ok = compress2(&packed, &size, half, uLong(n), 4) == Z_OK && Int(size) < n
            pieces[b].append(i32(y0) + i32(ok ? Int(size) : n))
            if ok { packed.withUnsafeBufferPointer { pieces[b].append($0.baseAddress!, Int(size)) } } else { pieces[b].append(raw) }      // it wouldn't shrink: as it is
        }
        let out = MappedBytes()
        out.reserve(head.count + blocks * 8 + pieces.reduce(0) { $0 + $1.count })
        out.append(head)
        var at = UInt64(head.count + blocks * 8)
        for piece in pieces { out.append((0..<8).map { UInt8(at >> (8 * UInt64($0)) & 255) }); at += UInt64(piece.count) }
        for piece in pieces { out.append(piece) }
        return out.data()
    }

    /// Radiance's RGBE: a shared exponent, run-length packed.
    static func radiance(_ p: UnsafePointer<Float>, _ w: Int, _ h: Int) -> Data {
        var out = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y \(h) +X \(w)\n".utf8)
        var rgbe = [UInt8](repeating: 0, count: w * 4)
        for y in 0..<h {
            for x in 0..<w {
                let q = p + (y * w + x) * 4, r = max(q[0], 0), g = max(q[1], 0), b = max(q[2], 0), m = max(r, g, b)
                var v: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
                if m > 1e-32 {
                    var e = Int(m.exponent) + 1, k = Float(sign: .plus, exponent: 8 - e, significand: 1)
                    if (m * k).rounded() > 255 { e += 1; k /= 2 }
                    func byte(_ c: Float) -> UInt8 { UInt8(min((c * k).rounded(), 255)) }
                    v = (byte(r), byte(g), byte(b), UInt8(min(max(e + 128, 0), 255)))
                }
                rgbe[x] = v.0; rgbe[w + x] = v.1; rgbe[2 * w + x] = v.2; rgbe[3 * w + x] = v.3
            }
            guard w >= 8, w < 32768 else { for x in 0..<w { out.append(contentsOf: [rgbe[x], rgbe[w + x], rgbe[2 * w + x], rgbe[3 * w + x]]) }; continue }
            out.append(contentsOf: [2, 2, UInt8(w >> 8), UInt8(w & 255)])
            for c in 0..<4 {
                let o = c * w
                func run(_ i: Int) -> Int { var n = 1; while i + n < w, n < 127, rgbe[o + i + n] == rgbe[o + i] { n += 1 }; return n }
                var i = 0
                while i < w {
                    let n = run(i)
                    if n >= 4 { out.append(UInt8(128 + n)); out.append(rgbe[o + i]); i += n; continue }
                    var j = i
                    while j < w, j - i < 128, run(j) < 4 { j += 1 }
                    out.append(UInt8(j - i)); out.append(contentsOf: rgbe[(o + i)..<(o + j)]); i = j
                }
            }
        }
        return out
    }

    /// Portable float map: rows from the bottom up, little-endian.
    static func pfm(_ p: UnsafePointer<Float>, _ w: Int, _ h: Int, grey: Bool) -> Data {
        let out = MappedBytes(), n = grey ? 1 : 3
        out.append(Array("\(grey ? "Pf" : "PF")\n\(w) \(h)\n-1.0\n".utf8))
        out.reserve(out.count + w * h * n * 4)
        var row = [Float](repeating: 0, count: w * n)
        for y in stride(from: h - 1, through: 0, by: -1) {
            for x in 0..<w { for c in 0..<n { row[x * n + c] = p[(y * w + x) * 4 + c] } }
            row.withUnsafeBytes { out.append($0.bindMemory(to: UInt8.self).baseAddress!, w * n * 4) }
        }
        return out.data()
    }
}

extension ExportOptions.Format {
    /// What only a 32 Bits/Channel document is saved as.
    public static let floatCases: [Self] = [.exr, .hdr, .pfm]
    public var isFloat: Bool { Self.floatCases.contains(self) }
    /// What a document can be exported as.
    public static func cases(for c: DocCanvas) -> [Self] { c.isFloat ? documentCases + floatCases : documentCases }
}
