import Compression
import Foundation

// The file writers Save for Web needs beyond ImageIO: GIF89a with a chosen colour table and
// transparent index (LZW, interlaced or not), PNG with a palette (PLTE/tRNS, 1/2/4/8 bits) or true
// colour, Adam7 interlacing, and a JPEG's ICC profile taken out (Embed Color Profile off).

enum WebEncoders {
    // MARK: GIF

    /// GIF89a: `indices` (one byte a pixel) into `palette`; `transparent` is the index shown as
    /// transparent. Interlaced writes rows 0, 8, 16…, then 4, 12…, 2, 6…, 1, 3….
    static func gif(width w: Int, height h: Int, indices: [UInt8], palette: [PaletteColor], transparent: Int?, interlaced: Bool) -> Data {
        var bits = 1
        while (1 << bits) < max(2, palette.count) { bits += 1 }
        var d = Data("GIF89a".utf8)
        func u16(_ v: Int) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        u16(w); u16(h)
        d.append(0x80 | UInt8((bits - 1) << 4) | UInt8(bits - 1))   // global table, colour resolution, size
        d.append(UInt8(transparent ?? 0)); d.append(0)               // background, aspect
        for i in 0..<(1 << bits) {
            let c = i < palette.count ? palette[i] : PaletteColor(0, 0, 0)
            d.append(c.r); d.append(c.g); d.append(c.b)
        }
        if let t = transparent {
            d.append(contentsOf: [0x21, 0xF9, 0x04, 0x01, 0, 0, UInt8(t), 0])   // graphic control: transparent index
        }
        image(&d, x: 0, y: 0, width: w, height: h, indices: indices, bits: bits, interlaced: interlaced)
        d.append(0x3B)
        return d
    }

    /// One image block: where it goes, then its pixels.
    static func image(_ d: inout Data, x: Int, y: Int, width w: Int, height h: Int, indices: [UInt8], bits: Int, interlaced: Bool) {
        d.append(0x2C)
        for v in [x, y, w, h] { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        d.append(interlaced ? 0x40 : 0)
        var order = Array(0..<h)
        if interlaced { order = Array(stride(from: 0, to: h, by: 8)) + Array(stride(from: 4, to: h, by: 8)) + Array(stride(from: 2, to: h, by: 4)) + Array(stride(from: 1, to: h, by: 2)) }
        var pixels = [UInt8](); pixels.reserveCapacity(w * h)
        for y in order { pixels.append(contentsOf: indices[(y * w)..<(y * w + w)]) }
        let minCode = max(2, bits)
        d.append(UInt8(minCode))
        let lzw = lzwEncode(pixels, minCodeSize: minCode)
        var i = 0
        while i < lzw.count {
            let n = min(255, lzw.count - i)
            d.append(UInt8(n)); d.append(contentsOf: lzw[i..<(i + n)])
            i += n
        }
        d.append(0)
    }

    /// GIF's variable-width LZW (codes up to 12 bits, a clear code when the table fills).
    static func lzwEncode(_ data: [UInt8], minCodeSize: Int) -> [UInt8] {
        let clear = 1 << minCodeSize, end = clear + 1
        var out = [UInt8](); out.reserveCapacity(data.count / 2)
        var acc = 0, accBits = 0, codeSize = minCodeSize + 1
        func emit(_ code: Int) {
            acc |= code << accBits; accBits += codeSize
            while accBits >= 8 { out.append(UInt8(acc & 0xFF)); acc >>= 8; accBits -= 8 }
        }
        // the dictionary: (prefix code << 8 | byte) → code, valid in the current generation
        var codes = [UInt16](repeating: 0, count: 4096 * 256)
        var gens = [UInt16](repeating: 0, count: 4096 * 256)
        var gen: UInt16 = 1
        var next = end + 1
        emit(clear)
        guard var prefix = data.first.map(Int.init) else { emit(end); if accBits > 0 { out.append(UInt8(acc & 0xFF)) }; return out }
        for k in data.dropFirst() {
            let key = prefix << 8 | Int(k)
            if gens[key] == gen { prefix = Int(codes[key]); continue }
            emit(prefix)
            if next < 4096 {
                if next >= (1 << codeSize) && codeSize < 12 { codeSize += 1 }
                codes[key] = UInt16(next); gens[key] = gen
                next += 1
            } else {
                emit(clear)
                gen &+= 1
                if gen == 0 { gens = [UInt16](repeating: 0, count: gens.count); gen = 1 }
                next = end + 1; codeSize = minCodeSize + 1
            }
            prefix = Int(k)
        }
        emit(prefix)
        emit(end)
        if accBits > 0 { out.append(UInt8(acc & 0xFF)) }
        return out
    }

    // MARK: PNG

    enum PNGPixels {
        /// One table index a pixel; `alpha` per palette entry (tRNS) when some are transparent.
        case indexed([UInt8], palette: [PaletteColor], alpha: [UInt8]?)
        /// 3 bytes a pixel.
        case rgb([UInt8])
        /// 4 bytes a pixel, straight (not premultiplied).
        case rgba([UInt8])
        /// A Grayscale document's: 1 byte a pixel, or 2 with transparency.
        case gray([UInt8])
        case grayAlpha([UInt8])
    }

    static func png(width w: Int, height h: Int, _ px: PNGPixels, interlaced: Bool) -> Data {
        var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let colorType: UInt8, depth: Int, samples: Int
        switch px {
        case .indexed(_, let p, _):
            colorType = 3; samples = 1
            depth = p.count <= 2 ? 1 : p.count <= 4 ? 2 : p.count <= 16 ? 4 : 8
        case .rgb: colorType = 2; depth = 8; samples = 3
        case .rgba: colorType = 6; depth = 8; samples = 4
        case .gray: colorType = 0; depth = 8; samples = 1
        case .grayAlpha: colorType = 4; depth = 8; samples = 2
        }
        var ihdr = Data()
        ihdr.be32(w); ihdr.be32(h); ihdr.append(UInt8(depth)); ihdr.append(colorType); ihdr.append(0); ihdr.append(0); ihdr.append(interlaced ? 1 : 0)
        chunk(&d, "IHDR", ihdr)
        var raw: [UInt8]
        switch px {
        case .indexed(let idx, let p, let alpha):
            var plte = Data(); for c in p { plte.append(c.r); plte.append(c.g); plte.append(c.b) }
            chunk(&d, "PLTE", plte)
            if let alpha, let last = alpha.lastIndex(where: { $0 < 255 }) { chunk(&d, "tRNS", Data(alpha[0...last])) }
            raw = idx
        case .rgb(let b): raw = b
        case .rgba(let b): raw = b
        case .gray(let b), .grayAlpha(let b): raw = b
        }
        // the scanlines (each pass's, when interlaced), filtered
        var stream = [UInt8]()
        let passes: [(Int, Int, Int, Int)] = interlaced ? [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)]
                                                        : [(0, 0, 1, 1)]
        for (x0, y0, dx, dy) in passes {
            let pw = w > x0 ? (w - x0 + dx - 1) / dx : 0, ph = h > y0 ? (h - y0 + dy - 1) / dy : 0
            guard pw > 0, ph > 0 else { continue }
            let rowBytes = (pw * samples * depth + 7) / 8
            var prev = [UInt8](repeating: 0, count: rowBytes)
            for py in 0..<ph {
                let y = y0 + py * dy
                var row = [UInt8](repeating: 0, count: rowBytes)
                if depth == 8 {
                    var o = 0
                    for px in 0..<pw {
                        let s = (y * w + x0 + px * dx) * samples
                        for c in 0..<samples { row[o] = raw[s + c]; o += 1 }
                    }
                } else {
                    for px in 0..<pw {
                        let v = Int(raw[y * w + x0 + px * dx])
                        let bit = px * depth
                        row[bit / 8] |= UInt8(v << (8 - depth - bit % 8))
                    }
                }
                let bpp = max(1, samples * depth / 8)
                if colorType == 3 {
                    stream.append(0); stream += row          // palette rows: no filter, as the PNG spec advises
                } else {
                    let (f, filtered) = bestFilter(row, prev, bpp: bpp)
                    stream.append(f); stream += filtered
                }
                prev = row
            }
        }
        chunk(&d, "IDAT", zlib(stream))
        chunk(&d, "IEND", Data())
        return d
    }

    /// The filter (0…4) with the smallest sum of absolute (signed) bytes, and the filtered row.
    static func bestFilter(_ row: [UInt8], _ prev: [UInt8], bpp: Int) -> (UInt8, [UInt8]) {
        var best: (UInt8, [UInt8], Int) = (0, row, Int.max)
        for f in 0..<5 {
            var out = [UInt8](repeating: 0, count: row.count)
            var sum = 0
            for i in 0..<row.count {
                let a = i >= bpp ? Int(row[i - bpp]) : 0, b = Int(prev[i]), c = i >= bpp ? Int(prev[i - bpp]) : 0
                let pred: Int
                switch f {
                case 1: pred = a
                case 2: pred = b
                case 3: pred = (a + b) / 2
                case 4:
                    let p = a + b - c, pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
                    pred = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
                default: pred = 0
                }
                let v = UInt8(truncatingIfNeeded: Int(row[i]) - pred)
                out[i] = v
                sum += abs(Int(Int8(bitPattern: v)))
                if sum >= best.2 { break }
            }
            if sum < best.2 { best = (UInt8(f), out, sum) }
        }
        return (best.0, best.1)
    }

    static func chunk(_ d: inout Data, _ type: String, _ body: Data) {
        d.be32(body.count)
        var c = Data(type.utf8); c.append(body)
        d.append(c)
        d.be32(Int(crc32(c)))
    }

    static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    /// A zlib stream (header, raw deflate from Compression, Adler-32).
    static func zlib(_ bytes: [UInt8]) -> Data {
        var out = Data([0x78, 0x9C])
        let cap = bytes.count + bytes.count / 8 + 1024
        var buf = [UInt8](repeating: 0, count: cap)
        let n = bytes.isEmpty ? 0 : bytes.withUnsafeBufferPointer { src in
            buf.withUnsafeMutableBufferPointer { dst in
                compression_encode_buffer(dst.baseAddress!, cap, src.baseAddress!, bytes.count, nil, COMPRESSION_ZLIB)
            }
        }
        if n > 0 {
            out.append(contentsOf: buf[0..<n])
        } else {
            // stored blocks
            var i = 0
            repeat {
                let len = min(65535, bytes.count - i)
                out.append(i + len >= bytes.count ? 1 : 0)
                out.append(UInt8(len & 0xFF)); out.append(UInt8(len >> 8))
                out.append(UInt8(~len & 0xFF)); out.append(UInt8((~len >> 8) & 0xFF))
                out.append(contentsOf: bytes[i..<(i + len)])
                i += len
            } while i < bytes.count
        }
        var a: UInt32 = 1, b: UInt32 = 0
        for x in bytes { a = (a + UInt32(x)) % 65521; b = (b + a) % 65521 }
        out.be32(Int(b << 16 | a))
        return out
    }

    // MARK: JPEG

    /// The JPEG without its ICC profile (APP2 "ICC_PROFILE" segments).
    static func stripICC(_ jpeg: Data) -> Data {
        let b = [UInt8](jpeg)
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return jpeg }
        var out = Data([0xFF, 0xD8])
        var i = 2
        while i + 4 <= b.count, b[i] == 0xFF {
            let marker = b[i + 1]
            if marker == 0xDA || marker == 0xD9 { break }          // start of scan: the rest goes as is
            let len = Int(b[i + 2]) << 8 | Int(b[i + 3])
            guard i + 2 + len <= b.count else { break }
            let isICC = marker == 0xE2 && len >= 14 && String(bytes: b[(i + 4)..<(i + 15)], encoding: .ascii) == "ICC_PROFILE"
            if !isICC { out.append(contentsOf: b[i..<(i + 2 + len)]) }
            i += 2 + len
        }
        out.append(contentsOf: b[i...])
        return out
    }
}

extension WebEncoders {
    /// The JPEG with `icc` as its profile (APP2 "ICC_PROFILE" segments, after the JFIF header).
    static func embedICC(_ jpeg: Data, _ icc: Data) -> Data {
        let clean = [UInt8](stripICC(jpeg))
        guard clean.count > 4, !icc.isEmpty else { return jpeg }
        var at = 2
        if clean[2] == 0xFF, clean[3] == 0xE0 { at = 4 + (Int(clean[4]) << 8 | Int(clean[5])) }
        let chunk = 65519
        let parts = stride(from: 0, to: icc.count, by: chunk).map { icc.subdata(in: $0..<Swift.min(icc.count, $0 + chunk)) }
        guard parts.count < 256 else { return Data(clean) }
        var seg = Data()
        for (i, p) in parts.enumerated() {
            let len = 2 + 12 + 2 + p.count
            seg.append(contentsOf: [0xFF, 0xE2, UInt8(len >> 8), UInt8(len & 0xFF)])
            seg.append(Data("ICC_PROFILE".utf8)); seg.append(0)
            seg.append(UInt8(i + 1)); seg.append(UInt8(parts.count))
            seg.append(p)
        }
        var out = Data(clean[0..<at]); out.append(seg); out.append(contentsOf: clean[at...])
        return out
    }
}

extension Data {
    mutating func be32(_ v: Int) {
        append(UInt8((v >> 24) & 0xFF)); append(UInt8((v >> 16) & 0xFF)); append(UInt8((v >> 8) & 0xFF)); append(UInt8(v & 0xFF))
    }
}
