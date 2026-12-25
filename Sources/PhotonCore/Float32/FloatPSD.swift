import CoreGraphics
import CoreImage
import Foundation
import zlib

// 32 Bits/Channel in Photoshop's files. Channels are big-endian floats of linear light in the profile's colours (1 is
// white), layers in the 'Lr32' block and packed as Photoshop packs them (ZIP with prediction), the merged image plain;
// transparency, masks and alpha channels are plain fractions.

extension PSDFile {
    /// A layer channel's pixels as floats (a 32-bit file's).
    func decodeFloat(_ ch: Channel, width w: Int, height h: Int) throws -> [Float] {
        guard w > 0, h > 0 else { return [] }
        var cur = PSDCursor(ch.data)
        let comp = Int(try cur.u16())
        return Self.floats(try Self.rawPlanes(&cur, compression: comp, width: w, height: h, planes: 1, depth: 32, wide: large)[0], w * h)
    }

    /// The merged image's channels as floats; nil when there is none.
    func decodeCompositeFloat() throws -> [[Float]]? {
        guard composite.count >= 2 else { return nil }
        var cur = PSDCursor(composite)
        let comp = Int(try cur.u16())
        return try Self.rawPlanes(&cur, compression: comp, width: width, height: height, planes: channels, depth: 32, wide: large).map { Self.floats($0, width * height) }
    }

    static func floats(_ p: [UInt8], _ n: Int) -> [Float] {
        [Float](unsafeUninitializedCapacity: n) { out, count in
            p.withUnsafeBytes { b in
                let have = min(n, b.count / 4)
                for i in 0..<have {
                    let v = Float(bitPattern: UInt32(bigEndian: b.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
                    out[i] = v.isFinite ? v : 0
                }
                for i in have..<max(n, have) { out[i] = 0 }
            }
            count = n
        }
    }
}

enum FloatPSD {
    /// Photon's own resource: the document's 32-bit Preview Options (what Photoshop keeps of its own isn't documented).
    static let previewResource = 4712, previewName = "Photon 32-bit Preview"

    static func preview(_ doc: PhotonDocument) -> Data? { doc.canvas.isFloat ? doc.canvas.floatPreview.flatMap { try? JSONEncoder().encode($0) } : nil }
    static func preview(_ f: PSDFile) -> FloatPreview? {
        guard f.depth == 32, f.resourceNames[previewResource] == previewName, let d = f.resource(previewResource) else { return nil }
        return try? JSONDecoder().decode(FloatPreview.self, from: d)
    }

    /// The light an RGB file's numbers are in.
    static func space(icc: Data?, canvas: DocColorSpace) -> CGColorSpace {
        guard let icc, DocColorSpace.matching(icc: icc) != canvas, let cs = CGColorSpace(iccData: icc as CFData), cs.model == .rgb else { return canvas.lightSpace }
        return CGColorSpaceCreateExtendedLinearized(cs) ?? canvas.lightSpace
    }

    /// Planes (alpha apart) as a picture.
    static func image(_ w: Int, _ h: Int, _ r: [Float], _ g: [Float], _ b: [Float], _ a: [Float]?, space: CGColorSpace) -> CGImage? {
        let n = w * h
        guard n > 0, r.count >= n, g.count >= n, b.count >= n else { return nil }
        let alpha = a.flatMap { $0.count >= n ? $0 : nil }, buf = MappedBytes()
        buf.resize(to: n * 16)
        guard let base = buf.base else { return nil }
        base.withMemoryRebound(to: Float.self, capacity: n * 4) { o in
            for i in 0..<n {
                let t = alpha.map { min(max($0[i], 0), 1) } ?? 1
                o[i * 4] = r[i] * t; o[i * 4 + 1] = g[i] * t; o[i * 4 + 2] = b[i] * t; o[i * 4 + 3] = t
            }
        }
        return picture(buf, w, h, opaque: alpha == nil, space: space)
    }

    /// Premultiplied RGBA floats in memory as a picture.
    static func picture(_ buf: MappedBytes, _ w: Int, _ h: Int, opaque: Bool, space: CGColorSpace) -> CGImage? {
        let info = (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let p = CGDataProvider(data: buf.data() as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: w * 16, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
                       provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Writing

    /// Adds a row of samples: ready for `zipped`, or (`plain`) as the file has them.
    static func append(_ row: UnsafePointer<Float>, _ n: Int, plain: Bool, _ scratch: UnsafeMutablePointer<UInt8>, to b: inout PSDChannelBuilder) {
        if plain {
            row.withMemoryRebound(to: UInt32.self, capacity: n) { v in
                for i in 0..<n { UnsafeMutableRawPointer(scratch).storeBytes(of: v[i].bigEndian, toByteOffset: i * 4, as: UInt32.self) }
            }
        } else {
            FloatTIFF.predict(row, samples: n, stride: 1, into: scratch)
        }
        b.append(scratch, n * 4)
    }

    /// A layer channel's data: compression 3 (ZIP with prediction).
    static func zipped(_ b: PSDChannelBuilder) -> Data {
        guard b.packed.count > 0, let base = b.packed.base else { return Data([0, 0]) }
        let out = MappedBytes()
        out.append([0, 3])
        var size = compressBound(uLong(b.packed.count))
        out.append(upTo: Int(size)) { p in compress2(p, &size, base, uLong(b.packed.count), FloatTIFF.level) == Z_OK ? Int(size) : 0 }
        return out.data()
    }

    static func constant(_ v: Float, w: Int, h: Int) -> Data {
        var b = PSDChannelBuilder(rows: h, plain: true)
        let row = [Float](repeating: v, count: w)
        var scratch = [UInt8](repeating: 0, count: w * 4)
        for _ in 0..<h { append(row, w, plain: false, &scratch, to: &b) }
        return zipped(b)
    }

    /// The box holding every pixel that isn't fully transparent.
    static func alphaBox(_ p: UnsafePointer<Float>, w: Int, h: Int) -> PSDFile.Rect? {
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h {
            let row = p + y &* w &* 4
            var first = -1, last = -1
            for x in 0..<w where row[x &* 4 &+ 3] > 0 { if first < 0 { first = x }; last = x }
            if first >= 0 { minX = min(minX, first); maxX = max(maxX, last); minY = min(minY, y); maxY = y }
        }
        return maxX < 0 ? nil : PSDFile.Rect(top: minY, left: minX, bottom: maxY + 1, right: maxX + 1)
    }

    /// Premultiplied RGBA rows → alpha, red, green, blue rows. `matte`: the merged image, on white.
    static func split(_ p: UnsafePointer<Float>, rowElements: Int, w: Int, rows n: Int, matte: Bool, into b: inout [PSDChannelBuilder], opaque: inout Bool) {
        var planes = [Float](repeating: 0, count: w * 4), scratch = [UInt8](repeating: 0, count: w * 4)
        for y in 0..<n {
            let row = p + y &* rowElements
            planes.withUnsafeMutableBufferPointer { o in
                for x in 0..<w {
                    let px = row + x &* 4, a = min(max(px[3], 0), 1)
                    o[x] = a
                    if a < 1 { opaque = false }
                    for c in 0..<3 { o[(c &+ 1) &* w &+ x] = matte ? px[c] + (1 - a) : a > 0 ? px[c] / a : 0 }
                }
            }
            planes.withUnsafeBufferPointer { o in for c in 0..<4 { append(o.baseAddress! + c * w, w, plain: matte, &scratch, to: &b[c]) } }
        }
    }
}

extension PSDExport.Builder {
    /// Renders `region` as 32-bit float RGBA, premultiplied, rows top first.
    func renderRowsFloat(_ img: CIImage, _ rect: PSDFile.Rect) -> MappedRows<Float> {
        let buf = MappedRows<Float>(count: rect.width * rect.height * 4), space = doc.canvas.colorSpace
        let n = space.isGray ? GrayProfile.linear.encode(img) : img
        DocumentPixels.floatContext.render(n, toBitmap: buf.raw, rowBytes: rect.width * 16, bounds: inWindow(rect), format: .RGBAf, colorSpace: space.isGray ? nil : space.lightSpace)
        return buf
    }

    func encodePixelsFloat(_ img: CIImage, region: PSDFile.Rect, trim: Bool, alpha: Bool) -> (rect: PSDFile.Rect, channels: [PSDFile.Channel]) {
        var builders = (0..<4).map { _ in PSDChannelBuilder(rows: region.height, plain: true) }
        var rect = region, opaque = true
        if trim, region.width * region.height <= Self.trimLimit {
            let buf = renderRowsFloat(img, region)
            guard let box = buf.withUnsafeBufferPointer({ FloatPSD.alphaBox($0.baseAddress!, w: region.width, h: region.height) }) else {
                return (PSDFile.Rect(), emptyChannels(alpha: alpha))
            }
            rect = PSDFile.Rect(top: region.top + box.top, left: region.left + box.left, bottom: region.top + box.bottom, right: region.left + box.right)
            buf.withUnsafeBufferPointer { p in
                FloatPSD.split(p.baseAddress! + (box.top * region.width + box.left) * 4, rowElements: region.width * 4, w: rect.width, rows: rect.height,
                               matte: false, into: &builders, opaque: &opaque)
            }
        } else {
            var y = rect.top
            while y < rect.bottom {
                let n = min(Self.bandRows, rect.bottom - y)
                renderRowsFloat(img, PSDFile.Rect(top: y, left: rect.left, bottom: y + n, right: rect.right)).withUnsafeBufferPointer { p in
                    FloatPSD.split(p.baseAddress!, rowElements: rect.width * 4, w: rect.width, rows: n, matte: false, into: &builders, opaque: &opaque)
                }
                y += n
            }
        }
        let ids = (alpha ? [-1] : []) + colors
        struct Out: @unchecked Sendable { let p: UnsafeMutablePointer<Data> }
        var data = [Data](repeating: Data(), count: ids.count)
        let done = builders
        data.withUnsafeMutableBufferPointer { d in
            let out = Out(p: d.baseAddress!)
            nonisolated(unsafe) let b = done
            DispatchQueue.concurrentPerform(iterations: ids.count) { i in out.p[i] = FloatPSD.zipped(b[ids[i] + 1]) }
        }
        return (rect, ids.indices.map { PSDFile.Channel(id: ids[$0], data: data[$0]) })
    }

    /// The merged image's channels (alpha, colours) on white.
    func compositeFloat(_ img: CIImage) -> (parts: [PSDChannelBuilder], opaque: Bool) {
        var b = (0..<4).map { _ in PSDChannelBuilder(rows: H, plain: true) }
        var y = 0, opaque = true
        while y < H {
            let n = min(Self.bandRows, H - y)
            renderRowsFloat(img, PSDFile.Rect(top: y, left: 0, bottom: y + n, right: W)).withUnsafeBufferPointer { p in
                FloatPSD.split(p.baseAddress!, rowElements: W * 4, w: W, rows: n, matte: true, into: &b, opaque: &opaque)
            }
            y += n
        }
        return (b, opaque)
    }
}
