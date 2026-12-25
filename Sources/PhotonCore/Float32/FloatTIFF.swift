import CoreGraphics
import Foundation
import zlib

/// A fast writer for 32-bit float pictures: what a 32 Bits/Channel document stores, and the TIFFs it saves.
///
/// ImageIO writes these uncompressed (384 MB for a 24 MP layer) or on one thread. This one writes the same numbers,
/// bit for bit, in strips deflated in parallel with TIFF's floating-point predictor (compression 8, predictor 3),
/// which ImageIO, Photoshop and libtiff read. RGBA is premultiplied, as ExtraSamples says.
public enum FloatTIFF {
    /// zlib's level, as `PNGWriter.level`.
    static let level: Int32 = 2

    /// `pixels`: rows top first, `channels` floats a pixel (1 grey, 3 RGB or 4 premultiplied RGBA), `rowBytes` apart.
    public static func data(_ pixels: UnsafeRawPointer, rowBytes: Int, width w: Int, height h: Int, channels n: Int, icc: Data?, ppi: Double? = nil,
                            skipAlpha: Bool = false) -> Data? {
        guard w > 0, h > 0, n == 1 || n == 3 || n == 4 else { return nil }
        let out = skipAlpha && n == 4 ? 3 : n
        let rows = 32, strips = (h + rows - 1) / rows, tight = w * out * 4
        let pieces = (0..<strips).map { _ in MappedBytes() }
        let failed = Flag()
        struct Source: @unchecked Sendable { let p: UnsafeRawPointer }
        let source = Source(p: pixels)
        DispatchQueue.concurrentPerform(iterations: strips) { s in
            let y0 = s * rows, y1 = min(h, y0 + rows), count = tight * (y1 - y0)
            let raw = MappedBytes(); raw.resize(to: count)
            guard let base = raw.base else { failed.set(); return }
            var packed = [Float](repeating: 0, count: out == n ? 0 : w * out)
            for y in y0..<y1 {
                let src = source.p + y * rowBytes
                let to = base + (y - y0) * tight
                if out != n {
                    let f = src.assumingMemoryBound(to: Float.self)
                    for x in 0..<w { packed[x * 3] = f[x * 4]; packed[x * 3 + 1] = f[x * 4 + 1]; packed[x * 3 + 2] = f[x * 4 + 2] }
                    packed.withUnsafeBytes { predict($0.baseAddress!, samples: w * out, stride: out, into: to) }
                    continue
                }
                predict(src, samples: w * out, stride: out, into: to)
            }
            var size = compressBound(uLong(count))
            var ok: Int32 = Z_MEM_ERROR
            pieces[s].append(upTo: Int(size)) { p in
                ok = compress2(p, &size, base, uLong(count), level)
                return ok == Z_OK ? Int(size) : 0
            }
            if ok != Z_OK { failed.set() }
        }
        guard !failed.value else { return nil }
        // the file: header, strips, then the one directory
        let file = MappedBytes()
        let total = pieces.reduce(0) { $0 + $1.count }
        guard total < Int(UInt32.max) - 1_000_000 - (icc?.count ?? 0) else { return nil }
        file.reserve(total + strips * 8 + 4096 + (icc?.count ?? 0))
        file.append([0x49, 0x49, 42, 0, 0, 0, 0, 0])
        var offsets: [UInt32] = [], counts: [UInt32] = []
        for p in pieces { offsets.append(UInt32(file.count)); counts.append(UInt32(p.count)); file.append(p); if p.count % 2 == 1 { file.append([0]) } }
        func le(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(v >> (8 * UInt32($0)) & 255) } }
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255)] }
        var entries: [(tag: Int, type: Int, count: Int, bytes: [UInt8])] = []
        func short(_ t: Int, _ v: [Int]) { entries.append((t, 3, v.count, v.flatMap(le16))) }
        func long(_ t: Int, _ v: [UInt32]) { entries.append((t, 4, v.count, v.flatMap(le))) }
        long(256, [UInt32(w)]); long(257, [UInt32(h)]); short(258, Array(repeating: 32, count: out)); short(259, [8]); short(262, [out == 1 ? 1 : 2])
        long(273, offsets); short(277, [out]); long(278, [UInt32(rows)]); long(279, counts)
        if let ppi, ppi > 0 {
            for t in [282, 283] { entries.append((t, 5, 1, le(UInt32((ppi * 1000).rounded())) + le(1000))) }
            short(296, [2])
        }
        short(284, [1]); short(317, [3])
        if out == 4 { short(338, [1]) }                                 // the alpha is premultiplied
        short(339, Array(repeating: 3, count: out))                     // floating point
        if let icc { entries.append((34675, 7, icc.count, [UInt8](icc))) }
        entries.sort { $0.tag < $1.tag }
        var body: [(Int, Int, Int, [UInt8])] = []
        for e in entries {
            if e.bytes.count <= 4 { body.append((e.tag, e.type, e.count, e.bytes + Array(repeating: 0, count: 4 - e.bytes.count))); continue }
            let at = file.count
            file.append(e.bytes); if e.bytes.count % 2 == 1 { file.append([0]) }
            body.append((e.tag, e.type, e.count, le(UInt32(at))))
        }
        let ifd = file.count
        file.append(le16(body.count))
        for b in body { file.append(le16(b.0) + le16(b.1) + le(UInt32(b.2)) + b.3) }
        file.append([0, 0, 0, 0])
        for (i, b) in le(UInt32(ifd)).enumerated() { file.base![4 + i] = b }
        return file.data()
    }

    /// A 32-bit float picture (RGBA or RGBX in memory, native order) as a TIFF. nil for any other layout.
    public static func data(_ image: CGImage, ppi: Double? = nil) -> Data? {
        guard image.bitsPerComponent == 32, image.bitsPerPixel == 128, image.bitmapInfo.contains(.floatComponents),
              image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder32Little,
              image.alphaInfo == .premultipliedLast || image.alphaInfo == .noneSkipLast,
              let cf = image.dataProvider?.data, let p = CFDataGetBytePtr(cf), CFDataGetLength(cf) >= image.bytesPerRow * image.height else { return nil }
        return data(p, rowBytes: image.bytesPerRow, width: image.width, height: image.height, channels: 4, icc: image.colorSpace?.copyICCData() as Data?, ppi: ppi,
                    skipAlpha: image.alphaInfo == .noneSkipLast)
    }

    /// The floating-point predictor (Adobe Photoshop TIFF Technical Note 3), as PSD's 32-bit ZIP too: the row's bytes sorted
    /// into planes, most significant first, each then as its difference from the one `stride` bytes before.
    static func predict(_ src: UnsafeRawPointer, samples: Int, stride: Int, into out: UnsafeMutablePointer<UInt8>) {
        let v = src.assumingMemoryBound(to: UInt32.self)
        for i in 0..<samples {
            let b = v[i]
            out[i] = UInt8(truncatingIfNeeded: b >> 24); out[samples + i] = UInt8(truncatingIfNeeded: b >> 16)
            out[2 * samples + i] = UInt8(truncatingIfNeeded: b >> 8); out[3 * samples + i] = UInt8(truncatingIfNeeded: b)
        }
        var i = samples * 4 - 1
        while i >= stride { out[i] = out[i] &- out[i - stride]; i -= 1 }
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var v = false
        func set() { lock.lock(); v = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
    }
}
