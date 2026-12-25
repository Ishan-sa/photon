import Accelerate
import CoreGraphics
import Foundation
import zlib

/// A fast PNG encoder for the bitmaps a document stores (`DocumentPackage.writePNG`): merge and
/// stamp results, pastes, strokes.
///
/// ImageIO's PNG writer filters every row adaptively and deflates the whole image on one thread:
/// about 1.5–3.5 s for a 24 MP 16-bit layer. This one writes the same pixels (it decodes to the
/// very same numbers, un-premultiplied the way ImageIO does, with the same ICC profile) with the
/// Up filter and a fast zlib level, the rows split into bands deflated in parallel (pigz-style:
/// each band ends on a byte boundary, so the pieces join into one zlib stream). 6–15× faster,
/// files about the same size.
///
/// 8- and 16-bit RGBA/RGBX integer images and 8- and 16-bit grey ones (masks, channels, selections) are
/// handled; anything else returns nil and goes to ImageIO as before.
public enum PNGWriter {
    /// zlib level 2: close to ImageIO's sizes on photos, a quarter of level 6's time.
    static let level: Int32 = 2

    public static func data(_ image: CGImage) -> Data? {
        guard let layout = Layout(image),
              let cf = image.dataProvider?.data, let base = CFDataGetBytePtr(cf) else { return nil }
        let w = image.width, h = image.height, srcRow = image.bytesPerRow
        guard w > 0, h > 0, CFDataGetLength(cf) >= srcRow * (h - 1) + w * layout.bytesPerSourcePixel else { return nil }
        let rowBytes = w * layout.bytesPerPixel

        let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
        let bandRows = max(16, (h + cores * 4 - 1) / (cores * 4))
        let bands = (h + bandRows - 1) / bandRows
        // every big buffer in its own mapping (MappedBytes.swift): freed, it leaves the footprint
        let pieces = (0..<bands).map { _ in MappedBytes() }
        var adlers = [uLong](repeating: 0, count: bands)
        var lengths = [Int](repeating: 0, count: bands)
        var failed = false
        let lock = NSLock()

        DispatchQueue.concurrentPerform(iterations: bands) { i in
            let y0 = i * bandRows, y1 = min(h, y0 + bandRows)
            let filteredCount = (rowBytes + 1) * (y1 - y0)
            let filteredBuffer = MappedBytes()
            filteredBuffer.resize(to: filteredCount)
            let filtered = filteredBuffer.base!
            let work = UnsafeMutableRawPointer.allocate(byteCount: w * layout.bytesPerSourcePixel, alignment: 16)
            let prev = UnsafeMutablePointer<UInt8>.allocate(capacity: rowBytes)
            let cur = UnsafeMutablePointer<UInt8>.allocate(capacity: rowBytes)
            defer { work.deallocate(); prev.deallocate(); cur.deallocate() }

            var pv = prev, cv = cur
            if y0 > 0 { layout.pngRow(base + (y0 - 1) * srcRow, width: w, work: work, into: pv) }
            for y in y0..<y1 {
                layout.pngRow(base + y * srcRow, width: w, work: work, into: cv)
                let o = filtered + (y - y0) * (rowBytes + 1)
                if y == 0 {
                    o[0] = 0                                            // None
                    (o + 1).update(from: cv, count: rowBytes)
                } else {
                    o[0] = 2                                            // Up
                    for k in 0..<rowBytes { o[1 + k] = cv[k] &- pv[k] }
                }
                swap(&pv, &cv)
            }

            // a raw deflate of this band: ends on a byte boundary (sync flush), the last one finishes
            var strm = z_stream()
            guard deflateInit2_(&strm, level, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                lock.lock(); failed = true; lock.unlock(); return
            }
            let bound = Int(deflateBound(&strm, uLong(filteredCount))) + 64
            var result: Int32 = Z_OK
            pieces[i].append(upTo: bound) { ob in
                strm.next_in = filtered
                strm.avail_in = uInt(filteredCount)
                strm.next_out = ob
                strm.avail_out = uInt(bound)
                result = deflate(&strm, i == bands - 1 ? Z_FINISH : Z_SYNC_FLUSH)
                return Int(strm.total_out)
            }
            let ok = (i == bands - 1 ? result == Z_STREAM_END : result == Z_OK) && strm.avail_in == 0
            deflateEnd(&strm)
            let adler = adler32(adler32(0, nil, 0), filtered, uInt(filteredCount))
            lock.lock()
            if ok { adlers[i] = adler; lengths[i] = filteredCount } else { failed = true }
            lock.unlock()
        }
        guard !failed else { return nil }
        var adler = adlers[0]
        for i in 1..<bands { adler = adler32_combine(adler, adlers[i], lengths[i]) }

        let png = MappedBytes()
        png.reserve(pieces.reduce(0) { $0 + $1.count + 12 } + 8192)
        png.append([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var ihdr = Data(be32(w)); ihdr.append(contentsOf: be32(h))
        ihdr.append(contentsOf: [UInt8(layout.bits), layout.grey ? 0 : layout.opaque ? 2 : 6, 0, 0, 0])   // grey / RGB / RGBA, deflate, no interlace
        chunk("IHDR", ihdr, into: png)
        if let cs = image.colorSpace, let icc = cs.copyICCData() as Data?, let z = zlibCompress(icc) {
            // named as ImageIO names it (the colour space's name), else a generic name
            var name = (cs.name as String?).map { String($0.unicodeScalars.filter { $0.value >= 32 && $0.value < 127 }) } ?? ""
            if name.isEmpty || name.count > 79 { name = "ICC Profile" }
            var body = Data(name.utf8)
            body.append(contentsOf: [0, 0])                                                // terminator, method 0
            body.append(z)
            chunk("iCCP", body, into: png)
        }
        for i in 0..<bands {
            // one IDAT per band: the zlib header before the first, the checksum after the last
            let head: [UInt8] = i == 0 ? [0x78, 0x5E] : []                                // 32K window, fast
            let tail: [UInt8] = i == bands - 1 ? be32(Int(adler)) : []
            png.append(be32(head.count + pieces[i].count + tail.count))
            let start = png.count
            png.append(Array("IDAT".utf8)); png.append(head); png.append(pieces[i]); png.append(tail)
            png.append(be32(Int(crc32(0, png.base! + start, uInt(png.count - start)))))
        }
        chunk("IEND", Data(), into: png)
        return png.data()
    }

    /// The source pixel layout and how to turn a row into PNG's (big-endian, straight alpha).
    struct Layout {
        let bits: Int            // 8 or 16
        let grey: Bool           // one sample a pixel, no alpha
        let premultiplied: Bool
        let opaque: Bool         // RGBX: written as RGB
        let littleEndian: Bool   // 16-bit source byte order

        init?(_ image: CGImage) {
            let bpc = image.bitsPerComponent
            if bpc == 8, image.bitsPerPixel == 8, image.alphaInfo == .none, image.colorSpace?.model == .monochrome, image.decode == nil {
                bits = 8; grey = true; premultiplied = false; opaque = true; littleEndian = false
                return
            }
            if bpc == 16, image.bitsPerPixel == 16, image.alphaInfo == .none, image.colorSpace?.model == .monochrome, image.decode == nil,
               !image.bitmapInfo.contains(.floatComponents), image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Little {
                bits = 16; grey = true; premultiplied = false; opaque = true; littleEndian = true
                return
            }
            grey = false
            guard bpc == 8 || bpc == 16, image.bitsPerPixel == bpc * 4, !image.bitmapInfo.contains(.floatComponents),
                  image.colorSpace?.model == .rgb else { return nil }
            switch image.alphaInfo {
            case .premultipliedLast: premultiplied = true; opaque = false
            case .last: premultiplied = false; opaque = false
            case .noneSkipLast: premultiplied = false; opaque = true
            default: return nil
            }
            let order = image.bitmapInfo.intersection(.byteOrderMask)
            if bpc == 16 {
                switch order {
                case .byteOrder16Little: littleEndian = true
                case .byteOrder16Big: littleEndian = false
                default: return nil
                }
            } else {
                guard order == [] || order == .byteOrder32Big else { return nil }   // R G B A in memory
                littleEndian = false
            }
            bits = bpc
        }

        var bytesPerSourcePixel: Int { (grey ? 1 : 4) * bits / 8 }
        var bytesPerPixel: Int { (grey ? 1 : opaque ? 3 : 4) * bits / 8 }

        /// One row of `width` source pixels as PNG bytes. `work` holds a source row.
        func pngRow(_ src: UnsafePointer<UInt8>, width w: Int, work: UnsafeMutableRawPointer, into out: UnsafeMutablePointer<UInt8>) {
            if grey, bits == 8 { out.update(from: src, count: w); return }
            if grey {                                                                                          // to big-endian
                for x in 0..<w { out[x * 2] = src[x * 2 + 1]; out[x * 2 + 1] = src[x * 2] }
                return
            }
            work.copyMemory(from: src, byteCount: w * bytesPerSourcePixel)
            var row = vImage_Buffer(data: work, height: 1, width: vImagePixelCount(w), rowBytes: w * bytesPerSourcePixel)
            var dst = vImage_Buffer(data: out, height: 1, width: vImagePixelCount(w), rowBytes: w * bytesPerPixel)
            if bits == 16 {
                var samples = vImage_Buffer(data: work, height: 1, width: vImagePixelCount(w * 4), rowBytes: w * 8)
                if !littleEndian { vImageByteSwap_Planar16U(&samples, &samples, vImage_Flags(kvImageNoFlags)) }   // to native
                if premultiplied { vImageUnpremultiplyData_RGBA16U(&row, &row, vImage_Flags(kvImageNoFlags)) }
                if opaque {
                    vImageConvert_RGBA16UtoRGB16U(&row, &dst, vImage_Flags(kvImageNoFlags))
                    var s = vImage_Buffer(data: out, height: 1, width: vImagePixelCount(w * 3), rowBytes: w * 6)
                    vImageByteSwap_Planar16U(&s, &s, vImage_Flags(kvImageNoFlags))                              // to big-endian
                } else {
                    var s = vImage_Buffer(data: out, height: 1, width: vImagePixelCount(w * 4), rowBytes: w * 8)
                    vImageByteSwap_Planar16U(&samples, &s, vImage_Flags(kvImageNoFlags))
                }
            } else {
                if premultiplied { vImageUnpremultiplyData_RGBA8888(&row, &row, vImage_Flags(kvImageNoFlags)) }
                if opaque { vImageConvert_RGBA8888toRGB888(&row, &dst, vImage_Flags(kvImageNoFlags)) }
                else { out.update(from: work.assumingMemoryBound(to: UInt8.self), count: w * 4) }
            }
        }
    }

    private static func be32(_ v: Int) -> [UInt8] {
        let v = UInt32(truncatingIfNeeded: v)
        return [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
    }

    private static func chunk(_ type: String, _ body: Data, into png: MappedBytes) {
        png.append(be32(body.count))
        let start = png.count
        png.append(Array(type.utf8))
        png.append(Array(body))
        png.append(be32(Int(crc32(0, png.base! + start, uInt(png.count - start)))))
    }

    private static func zlibCompress(_ d: Data) -> Data? {
        var n = compressBound(uLong(d.count))
        var out = Data(count: Int(n))
        let r = out.withUnsafeMutableBytes { ob in
            d.withUnsafeBytes { ib in
                compress2(ob.baseAddress!.assumingMemoryBound(to: Bytef.self), &n, ib.baseAddress!.assumingMemoryBound(to: Bytef.self), uLong(d.count), 9)
            }
        }
        guard r == Z_OK else { return nil }
        out.count = Int(n)
        return out
    }
}
