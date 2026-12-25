import Compression
import Foundation

/// A Photoshop document's structure (Adobe's PSD format, and PSB, its Large Document Format), close to the bytes: the header,
/// image resources, layer records with their channels and additional-info blocks, and the merged
/// image. `PSDExport` fills one from a Photon document and writes it; `parse` reads one back and
/// `PSDImport` turns it into a document. Channel data stays compressed until asked for.
struct PSDFile {
    var width: Int
    var height: Int
    /// A PSB (version 2): up to 300,000 px a side and past 2 GB, with longer length fields.
    var large = false
    /// Bits per channel: 8 written; 1, 8, 16 and 32 read.
    var depth = 8
    /// 1 = greyscale, 3 = RGB (others are read only far enough to fall back on the composite).
    var colorMode = 3
    /// The colour mode data: an Indexed file's colours, a Duotone's inks.
    var modeData = Data()
    /// The colour channels each mode has: one, or R, G, B, or C, M, Y, K.
    var colorCount: Int { [0, 1, 2, 8].contains(colorMode) ? 1 : colorMode == 4 ? 4 : colorMode == 7 ? 0 : 3 }
    /// Channels in the merged image (3 for RGB, 4 with transparency).
    var channels = 3
    var resources: [(id: Int, data: Data)] = []
    /// Names of the resources that have one (saved paths).
    var resourceNames: [Int: String] = [:]
    /// Bottom to top.
    var layers: [PSDLayerRecord] = []
    /// The layer count is written negative: the merged image's first extra channel is its transparency.
    var mergedTransparency = false
    /// The image data section as written (compression code first); empty = none.
    var composite = Data()
    /// Global additional layer information after the layer records ('Patt' patterns…).
    var globalBlocks: [Block] = []

    static let maxSide = 30_000
    /// Photoshop's limit for a PSD: 2 GB.
    static let maxBytes = Int(Int32.max)

    struct Rect: Equatable {
        var top = 0, left = 0, bottom = 0, right = 0
        var width: Int { max(0, right - left) }
        var height: Int { max(0, bottom - top) }
        var isEmpty: Bool { width == 0 || height == 0 }
        /// A size a layer can have: 300,000 px a side (Photoshop's largest document), 2 gigapixels in all.
        var isPlausible: Bool { width <= 300_000 && height <= 300_000 && width * height <= 1 << 31 }
        init(top: Int = 0, left: Int = 0, bottom: Int = 0, right: Int = 0) {
            self.top = top; self.left = left; self.bottom = bottom; self.right = right
        }
    }

    struct Channel {
        /// 0, 1, 2 = red, green, blue; -1 transparency; -2 user mask; -3 real user mask.
        var id: Int
        /// Compression code (2 bytes) and the compressed rows.
        var data: Data
    }

    /// Layer mask / adjustment layer data.
    struct MaskData {
        var rect = Rect()
        var defaultColor: UInt8 = 0
        /// bit 0 position relative to layer, bit 1 disabled, bit 3 came from rendering, bit 4 has parameters.
        var flags: UInt8 = 0
        /// When both a user mask and a vector mask are present: the user mask's own (channel -3).
        var realFlags: UInt8?
        var realDefaultColor: UInt8?
        var realRect: Rect?
        var userDensity: Double?
        var userFeather: Double?
        var vectorDensity: Double?
        var vectorFeather: Double?
        var disabled: Bool { flags & 0x02 != 0 }
    }

    struct Block {
        var key: String
        var data: Data
    }

    func resource(_ id: Int) -> Data? { resources.first { $0.id == id }?.data }

    // MARK: Writing

    /// Additional-information blocks whose length takes 8 bytes in a PSB (Adobe's list, and the
    /// ones Photoshop has added since).
    static let bigKeys: Set<String> = ["LMsk", "Lr16", "Lr32", "Layr", "Mt16", "Mt32", "Mtrn", "Alph", "FMsk", "lnk2", "FEid", "FXid", "PxSD",
                                       "cinf", "lnk3", "lnkE", "pths", "extd", "extn", "FELS", "artd"]

    /// The most px a side the format holds: 300,000 in a PSB.
    static func maxSide(large: Bool) -> Int { large ? 300_000 : maxSide }

    /// The file in the order it's written, each channel's pixels as they are. 8-bit layers are in the
    /// layer info; 16- and 32-bit ones in the 'Lr16' or 'Lr32' block after it, where Photoshop keeps them.
    private func pieces() -> [Data] {
        var head = PSDBytes()
        head.key("8BPS"); head.u16(large ? 2 : 1); head.zeros(6)
        head.u16(UInt16(channels)); head.u32(UInt32(height)); head.u32(UInt32(width)); head.u16(UInt16(depth)); head.u16(UInt16(colorMode))
        head.u32(UInt32(modeData.count)); head.bytes(modeData)
        head.section { r in
            for res in resources {
                r.key("8BIM"); r.u16(UInt16(res.id)); r.pascal(resourceNames[res.id] ?? "", pad: 2)
                r.u32(UInt32(res.data.count)); r.bytes(res.data); r.align(2)
            }
        }
        // the layer info: its records, then every channel's pixels, padded to 4
        var records = PSDBytes()
        var pixels: [Data] = []
        if !layers.isEmpty {
            records.i16(mergedTransparency ? -layers.count : layers.count)
            for l in layers { l.writeRecord(&records, large: large) }
            pixels = layers.flatMap { $0.channels.map(\.data) }.filter { !$0.isEmpty }
        }
        let raw = records.data.count + pixels.reduce(0) { $0 + $1.count }
        let pad = (4 - raw % 4) % 4
        let info = [records.data] + pixels + [Data(count: pad)]
        var tail = PSDBytes()
        for blk in globalBlocks {
            tail.key("8BIM"); tail.key(blk.key)
            var d = PSDBytes(); d.bytes(blk.data); d.align(4)
            tail.length(d.data.count, wide: large && Self.bigKeys.contains(blk.key)); tail.bytes(d.data)
        }
        let apart = depth >= 16 && !layers.isEmpty
        var before = PSDBytes(), after = PSDBytes()      // around the layer info
        before.length(apart ? 0 : raw + pad, wide: large)
        if apart {
            before.u32(0)                                // global layer mask info
            before.key(large ? "8B64" : "8BIM"); before.key(depth == 32 ? "Lr32" : "Lr16"); before.length(raw + pad, wide: large)
        } else {
            after.u32(0)
        }
        var section = PSDBytes()
        section.length(before.data.count + raw + pad + after.data.count + tail.data.count, wide: large)
        return [head.data, section.data, before.data] + info + [after.data, tail.data, composite]
    }

    func write() -> Data {
        let all = pieces()
        var out = Data(capacity: all.reduce(0) { $0 + $1.count })
        for p in all { out.append(p) }
        return out
    }

    /// Writes the same bytes as `write()` straight into a file, one piece at a time: a 100 MP
    /// 16-bit document's PSD is over a gigabyte, and building it as one `Data` (each section
    /// copied into the one around it) took four times that in memory. Atomic, as
    /// `Data.write(to:options: .atomic)` is: a temporary file beside `url`, then renamed.
    func write(to url: URL) throws {
        let all = pieces()
        let total = all.reduce(0) { $0 + $1.count }
        guard large || total < Self.maxBytes else { throw PSDError.tooManyBytes(total) }     // before anything is written over

        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tmp.path, contents: nil) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: tmp.path]) }
        do {
            let h = try FileHandle(forWritingTo: tmp)
            defer { try? h.close() }
            for p in all where !p.isEmpty { try h.write(contentsOf: p) }
            try h.synchronize()
            guard rename(tmp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    // MARK: Reading

    static func parse(_ data: Data) throws -> PSDFile {
        var c = PSDCursor(data)
        guard try c.key() == "8BPS" else { throw PSDError.notAPSD }
        let version = Int(try c.u16())
        guard version == 1 || version == 2 else { throw PSDError.notAPSD }
        let large = version == 2
        try c.skip(6)
        let channels = Int(try c.u16())
        let h = Int(try c.u32()), w = Int(try c.u32())
        let depth = Int(try c.u16()), mode = Int(try c.u16())
        guard w > 0, h > 0, w <= maxSide(large: large), h <= maxSide(large: large) else { throw PSDError.tooLarge(w, h) }
        var f = PSDFile(width: w, height: h, depth: depth, colorMode: mode, channels: channels)
        f.large = large
        f.modeData = try c.bytes(Int(try c.u32()))
        let resLen = Int(try c.u32())
        let resEnd = c.offset + resLen
        try c.need(resLen)
        var rc = PSDCursor(data, from: c.offset, to: resEnd)
        while rc.remaining >= 12 {
            guard try rc.key() == "8BIM" else { break }
            let id = Int(try rc.u16())
            let name = try rc.pascal(pad: 2)
            if !name.isEmpty { f.resourceNames[id] = name }
            let n = Int(try rc.u32())
            let d = try rc.bytes(n)
            if n % 2 == 1 { try? rc.skip(1) }
            f.resources.append((id, d))
        }
        c.pos = data.startIndex + resEnd
        let lmLen = try c.length(wide: large)
        try c.need(lmLen)
        let lmEnd = c.offset + lmLen
        if lmLen >= (large ? 8 : 4) {
            let liLen = try c.length(wide: large)
            if liLen <= lmEnd - c.offset {
                let liEnd = c.offset + liLen
                try f.readLayers(data, from: c.offset, to: liEnd)
                // global layer mask info, then global additional layer information (16-bit layers, patterns…)
                var g = PSDCursor(data, from: liEnd, to: lmEnd)
                if let gm = try? g.u32(), Int(gm) <= g.remaining {
                    try? g.skip(Int(gm))
                    while let b = g.nextBlock(large: large) {
                        if ["Lr16", "Lr32", "Layr"].contains(b.key) {
                            if f.layers.isEmpty { try f.readLayers(data, from: b.from, to: b.to) }
                        } else {
                            f.globalBlocks.append(Block(key: b.key, data: data.subdata(in: (data.startIndex + b.from)..<(data.startIndex + b.to))))
                        }
                    }
                }
            }
        }
        c.pos = data.startIndex + lmEnd
        f.composite = c.isAtEnd ? Data() : data[c.pos..<c.end]
        return f
    }

    /// The layer info between two offsets: a count, the records, then their channels.
    private mutating func readLayers(_ data: Data, from: Int, to: Int) throws {
        guard to - from >= 2 else { return }
        var lc = PSDCursor(data, from: from, to: to)
        let n = try lc.i16()
        mergedTransparency = n < 0
        var recs: [(PSDLayerRecord, [(Int, Int)])] = []
        for _ in 0..<abs(n) { recs.append(try PSDLayerRecord.read(&lc, large: large)) }
        for (rec, chans) in recs {
            var r = rec
            for (id, len) in chans {
                try lc.need(len)
                r.channels.append(Channel(id: id, data: data[lc.pos..<(lc.pos + len)]))
                lc.pos += len
            }
            layers.append(r)
        }
    }

    // MARK: Channel data

    /// A layer channel's pixels as 8-bit values, `width`×`height`, top-left first.
    func decode(_ ch: Channel, width w: Int, height h: Int) throws -> [UInt8] {
        guard w > 0, h > 0 else { return [] }
        var cur = PSDCursor(ch.data)
        let comp = Int(try cur.u16())
        return try Self.decodePlanes(&cur, compression: comp, width: w, height: h, planes: 1, depth: depth, wide: large)[0]
    }

    /// The merged image's channels (8-bit, top-left first); nil when there is none.
    func decodeComposite() throws -> [[UInt8]]? {
        guard composite.count >= 2 else { return nil }
        var cur = PSDCursor(composite)
        let comp = Int(try cur.u16())
        return try Self.decodePlanes(&cur, compression: comp, width: width, height: height, planes: channels, depth: depth, wide: large)
    }

    /// A layer channel's pixels as 16-bit values (16-bit files keep theirs; 8-bit ones × 257).
    func decode16(_ ch: Channel, width w: Int, height h: Int) throws -> [UInt16] {
        guard w > 0, h > 0 else { return [] }
        var cur = PSDCursor(ch.data)
        let comp = Int(try cur.u16())
        return try Self.rawPlanes(&cur, compression: comp, width: w, height: h, planes: 1, depth: depth, wide: large).map { try Self.to16($0, w: w, h: h, depth: depth) }[0]
    }

    /// The merged image's channels as 16-bit values; nil when there is none.
    func decodeComposite16() throws -> [[UInt16]]? {
        guard composite.count >= 2 else { return nil }
        var cur = PSDCursor(composite)
        let comp = Int(try cur.u16())
        return try Self.rawPlanes(&cur, compression: comp, width: width, height: height, planes: channels, depth: depth, wide: large)
            .map { try Self.to16($0, w: width, h: height, depth: depth) }
    }

    /// Raw planes (prediction undone) as 16-bit values.
    static func to16(_ p: [UInt8], w: Int, h: Int, depth: Int) throws -> [UInt16] {
        if depth == 32 { return floats(p, w * h).map { UInt16((min(max($0, 0), 1) * 65535).rounded()) } }      // masks and alpha channels: plain fractions
        guard depth == 16 else { return try to8(p, w: w, h: h, depth: depth).map { UInt16($0) &* 257 } }
        var out = [UInt16](repeating: 0, count: w * h)
        for i in 0..<min(w * h, p.count / 2) { out[i] = UInt16(p[i * 2]) << 8 | UInt16(p[i * 2 + 1]) }
        return out
    }

    /// `planes` consecutive planes of channel data after the compression code.
    static func decodePlanes(_ c: inout PSDCursor, compression: Int, width w: Int, height h: Int, planes: Int, depth: Int, wide: Bool = false) throws -> [[UInt8]] {
        try rawPlanes(&c, compression: compression, width: w, height: h, planes: planes, depth: depth, wide: wide).map { try to8($0, w: w, h: h, depth: depth) }
    }

    /// `planes` consecutive planes after the compression code, decompressed and unpredicted, at
    /// the file's depth (big-endian samples). `wide`: a PSB's row byte counts, 4 bytes each.
    static func rawPlanes(_ c: inout PSDCursor, compression: Int, width w: Int, height h: Int, planes: Int, depth: Int, wide: Bool = false) throws -> [[UInt8]] {
        let rowBytes = depth == 1 ? (w + 7) / 8 : w * max(depth / 8, 1)
        // what a few bytes can't unpack to isn't there: neither PackBits (64:1) nor Deflate (1,032:1) does better
        let (total, over) = (rowBytes * h).multipliedReportingOverflow(by: planes)
        guard !over, total <= 1 << 26 || total / 1100 <= c.remaining else { throw PSDError.truncated }
        var raw: [[UInt8]] = []
        switch compression {
        case 0:
            for _ in 0..<planes {
                let d = try c.bytes(rowBytes * h)
                raw.append([UInt8](d))
            }
        case 1:
            var counts: [Int] = []
            try c.need(planes * h * (wide ? 4 : 2))
            counts.reserveCapacity(planes * h)
            for _ in 0..<(planes * h) { counts.append(wide ? Int(try c.u32()) : Int(try c.u16())) }
            for p in 0..<planes {
                var plane = [UInt8](repeating: 0, count: rowBytes * h)
                let total = counts[(p * h)..<((p + 1) * h)].reduce(0, +)
                try c.need(total)
                let start = c.pos
                c.data.withUnsafeBytes { (all: UnsafeRawBufferPointer) in
                    let src = all.bindMemory(to: UInt8.self)
                    plane.withUnsafeMutableBufferPointer { dst in
                        var at = start - c.data.startIndex
                        for y in 0..<h {
                            let n = counts[p * h + y]
                            PackBits.decode(UnsafeBufferPointer(rebasing: src[at..<(at + n)]),
                                            into: UnsafeMutableBufferPointer(rebasing: dst[(y * rowBytes)..<((y + 1) * rowBytes)]))
                            at += n
                        }
                    }
                }
                c.pos = start + total
                raw.append(plane)
            }
        case 2, 3:
            // ZIP (zlib), one stream per channel; 3 adds per-row prediction
            guard planes == 1 else {
                let all = try inflate(try c.bytes(c.remaining), count: rowBytes * h * planes)
                return (0..<planes).map { p in
                    let slice = Array(all[(p * rowBytes * h)..<((p + 1) * rowBytes * h)])
                    return compression == 3 ? unpredict(slice, w: w, h: h, depth: depth) : slice
                }
            }
            var plane = try inflate(try c.bytes(c.remaining), count: rowBytes * h)
            if compression == 3 { plane = unpredict(plane, w: w, h: h, depth: depth) }
            raw.append(plane)
        default:
            throw PSDError.unsupported("compression \(compression)")
        }
        return raw
    }

    /// 1-, 16- and 32-bit planes as 8-bit (32-bit is linear light: encoded with the sRGB curve).
    static func to8(_ p: [UInt8], w: Int, h: Int, depth: Int) throws -> [UInt8] {
        switch depth {
        case 8: return p
        case 16:
            var out = [UInt8](repeating: 0, count: w * h)
            for i in 0..<min(w * h, p.count / 2) {
                let v = Int(p[i * 2]) << 8 | Int(p[i * 2 + 1])
                out[i] = UInt8((v * 255 + 32767) / 65535)
            }
            return out
        case 32:
            var out = [UInt8](repeating: 0, count: w * h)
            for i in 0..<min(w * h, p.count / 4) {
                let bits = UInt32(p[i * 4]) << 24 | UInt32(p[i * 4 + 1]) << 16 | UInt32(p[i * 4 + 2]) << 8 | UInt32(p[i * 4 + 3])
                let lin = Double(min(max(Float(bitPattern: bits), 0), 1))
                let s = lin <= 0.0031308 ? lin * 12.92 : 1.055 * pow(lin, 1 / 2.4) - 0.055
                out[i] = UInt8((s * 255).rounded())
            }
            return out
        case 1:
            let rb = (w + 7) / 8
            var out = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h { for x in 0..<w where y * rb + x / 8 < p.count {
                out[y * w + x] = (p[y * rb + x / 8] >> (7 - UInt8(x % 8))) & 1 == 1 ? 0 : 255   // 1 = black
            } }
            return out
        default:
            throw PSDError.unsupported("\(depth)-bit channels")
        }
    }

    /// Undoes ZIP-with-prediction: per-row deltas (on 16-bit values for 16-bit; byte planes for 32).
    static func unpredict(_ d: [UInt8], w: Int, h: Int, depth: Int) -> [UInt8] {
        var p = d
        switch depth {
        case 16:
            for y in 0..<h {
                var prev = 0
                for x in 0..<w {
                    let i = (y * w + x) * 2
                    guard i + 1 < p.count else { break }
                    let v = ((Int(p[i]) << 8 | Int(p[i + 1])) &+ prev) & 0xFFFF
                    p[i] = UInt8(v >> 8); p[i + 1] = UInt8(v & 0xFF); prev = v
                }
            }
        case 32:
            let rb = w * 4
            for y in 0..<h {
                let o = y * rb
                guard o + rb <= p.count else { break }
                for x in 1..<max(rb, 1) { p[o + x] = p[o + x] &+ p[o + x - 1] }
                var row = [UInt8](repeating: 0, count: rb)
                for x in 0..<w { for k in 0..<4 { row[x * 4 + k] = p[o + k * w + x] } }
                p.replaceSubrange(o..<(o + rb), with: row)
            }
        default:
            for y in 0..<h {
                let o = y * w
                guard o + w <= p.count, w > 1 else { continue }
                for x in 1..<w { p[o + x] = p[o + x] &+ p[o + x - 1] }
            }
        }
        return p
    }

    /// zlib stream → `count` bytes (Compression's ZLIB is raw deflate: the 2-byte header is skipped).
    static func inflate(_ d: Data, count: Int) throws -> [UInt8] {
        guard d.count > 2 else { return [UInt8](repeating: 0, count: count) }
        let body = d.dropFirst(2)
        var out = [UInt8](repeating: 0, count: max(count, 1))
        let n = body.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
            out.withUnsafeMutableBytes { dst in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, count,
                                          src.bindMemory(to: UInt8.self).baseAddress!, body.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0 || count == 0 else { throw PSDError.unsupported("damaged ZIP channel data") }
        return Array(out.prefix(count))
    }
}

/// One layer record: what Photoshop lists per layer before the channel data.
struct PSDLayerRecord {
    var rect = PSDFile.Rect()
    var channels: [PSDFile.Channel] = []
    var blendKey = "norm"
    var opacity: UInt8 = 255
    /// 0 = base, 1 = clipped to the layer below.
    var clipping: UInt8 = 0
    /// bit 0 transparency protected, bit 1 hidden, bit 3 (bit 4 is useful), bit 4 pixel data irrelevant.
    var flags: UInt8 = 0x08
    var mask: PSDFile.MaskData?
    /// Blend If's blending ranges (PSDBlending.swift); nil = everything blends.
    var blendingRanges: Data?
    var name = ""
    var blocks: [PSDFile.Block] = []

    var hidden: Bool { flags & 0x02 != 0 }
    func block(_ key: String) -> Data? { blocks.first { $0.key == key }?.data }
    func channel(_ id: Int) -> PSDFile.Channel? { channels.first { $0.id == id } }

    /// The layer's Unicode name ('luni') or its Pascal name.
    var displayName: String {
        if let d = block("luni") {
            var c = PSDCursor(d)
            if let s = try? c.unicode(), !s.isEmpty { return s }
        }
        return name
    }

    /// The section divider type ('lsct'/'lsdk'): 0 other, 1 open folder, 2 closed folder, 3 bounding divider.
    var sectionType: Int? {
        guard let d = block("lsct") ?? block("lsdk") else { return nil }
        var c = PSDCursor(d)
        return (try? c.u32()).map(Int.init)
    }

    /// The blend key a group's section divider records ('pass' for Pass Through).
    var sectionBlendKey: String? {
        guard let d = block("lsct") ?? block("lsdk"), d.count >= 12 else { return nil }
        var c = PSDCursor(d)
        _ = try? c.u32()
        guard (try? c.key()) == "8BIM" else { return nil }
        return try? c.key()
    }

    func writeRecord(_ b: inout PSDBytes, large: Bool = false) {
        b.i32(rect.top); b.i32(rect.left); b.i32(rect.bottom); b.i32(rect.right)
        b.u16(UInt16(channels.count))
        for c in channels { b.i16(c.id); b.length(c.data.count, wide: large) }
        b.key("8BIM"); b.key(blendKey)
        b.u8(opacity); b.u8(clipping); b.u8(flags); b.u8(0)
        b.section { e in
            if let m = mask {
                e.section { md in
                    md.i32(m.rect.top); md.i32(m.rect.left); md.i32(m.rect.bottom); md.i32(m.rect.right)
                    md.u8(m.defaultColor)
                    if m.vectorDensity != nil || m.vectorFeather != nil {
                        // mask parameters: the vector mask's density and feather
                        md.u8(m.flags | 0x10)
                        md.u8((m.vectorDensity != nil ? 4 : 0) | (m.vectorFeather != nil ? 8 : 0))
                        if let v = m.vectorDensity { md.u8(UInt8((min(max(v, 0), 1) * 255).rounded())) }
                        if let v = m.vectorFeather { md.f64(v) }
                    } else {
                        md.u8(m.flags)
                    }
                    md.zeros(2)
                }
            } else {
                e.u32(0)
            }
            e.section { br in                               // blending ranges (Blend If; default: everything blends)
                if let r = blendingRanges { br.bytes(r) } else {
                    for _ in 0..<4 { br.bytes([0, 0, 255, 255]); br.bytes([0, 0, 255, 255]) }
                }
            }
            e.pascal(name, pad: 4)
            for blk in blocks {
                e.key("8BIM"); e.key(blk.key)
                var d = PSDBytes(); d.bytes(blk.data); d.align(4)
                e.length(d.data.count, wide: large && PSDFile.bigKeys.contains(blk.key)); e.bytes(d.data)
            }
        }
    }

    /// Reads a record; returns it (without channel data) and its channels' ids and lengths.
    static func read(_ c: inout PSDCursor, large: Bool = false) throws -> (PSDLayerRecord, [(Int, Int)]) {
        var r = PSDLayerRecord()
        r.rect = PSDFile.Rect(top: try c.i32(), left: try c.i32(), bottom: try c.i32(), right: try c.i32())
        guard r.rect.isPlausible else { throw PSDError.unsupported("a damaged layer record") }
        let n = Int(try c.u16())
        guard n <= 64 else { throw PSDError.truncated }
        var chans: [(Int, Int)] = []
        for _ in 0..<n { chans.append((try c.i16(), try c.length(wide: large))) }
        guard try c.key() == "8BIM" else { throw PSDError.unsupported("a damaged layer record") }
        r.blendKey = try c.key()
        r.opacity = try c.u8(); r.clipping = try c.u8(); r.flags = try c.u8(); _ = try c.u8()
        let extra = Int(try c.u32())
        try c.need(extra)
        let end = c.offset + extra
        var e = PSDCursor(c.data, from: c.offset, to: end)
        let ml = Int(try e.u32())
        if ml > 0 {
            var m = PSDCursor(e.data, from: e.offset, to: e.offset + ml)
            r.mask = try readMask(&m, length: ml)
            try e.skip(ml)
        }
        let brl = Int(try e.u32())                       // blending ranges (Blend If)
        if brl > 0 { r.blendingRanges = try e.bytes(brl) }
        r.name = try e.pascal(pad: 4)
        while let b = e.nextBlock(large: large) {
            r.blocks.append(PSDFile.Block(key: b.key, data: e.data.subdata(in: (e.data.startIndex + b.from)..<(e.data.startIndex + b.to))))
        }
        c.pos = c.data.startIndex + end
        return (r, chans)
    }

    static func readMask(_ c: inout PSDCursor, length: Int) throws -> PSDFile.MaskData {
        var m = PSDFile.MaskData()
        guard length >= 18 else { return m }
        m.rect = PSDFile.Rect(top: try c.i32(), left: try c.i32(), bottom: try c.i32(), right: try c.i32())
        if !m.rect.isPlausible { m.rect = PSDFile.Rect() }
        m.defaultColor = try c.u8()
        m.flags = try c.u8()
        if length == 20 { return m }
        if m.flags & 0x10 != 0, c.remaining >= 1 {
            let p = try c.u8()
            if p & 1 != 0 { m.userDensity = Double(try c.u8()) / 255 }
            func feather() throws -> Double { min(max(try c.f64(), 0), 1000) }
            if p & 2 != 0 { m.userFeather = try feather() }
            if p & 4 != 0 { m.vectorDensity = Double(try c.u8()) / 255 }
            if p & 8 != 0 { m.vectorFeather = try feather() }
        }
        if c.remaining >= 18 {
            m.realFlags = try c.u8()
            m.realDefaultColor = try c.u8()
            let r = PSDFile.Rect(top: try c.i32(), left: try c.i32(), bottom: try c.i32(), right: try c.i32())
            m.realRect = r.isPlausible ? r : PSDFile.Rect()
        }
        return m
    }
}
