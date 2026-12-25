import Foundation

// Low-level pieces of Adobe's Photoshop file format (PSD, version 1): big-endian byte writing and
// reading, PackBits (RLE) rows, blend-mode keys, and action descriptors (the 'Objc' structures
// newer blocks such as SoCo, vibA and blwh hold). The document-level writer and reader are in
// PSDExport.swift and PSDImport.swift; adjustment blocks in PSDAdjustments.swift.

public enum PSDError: Error, LocalizedError, Equatable {
    case notAPSD
    case truncated
    case unsupported(String)
    case tooLarge(Int, Int)
    case tooManyBytes(Int)
    public var errorDescription: String? {
        switch self {
        case .notAPSD: "The file isn't a Photoshop document."
        case .truncated: "The Photoshop document is damaged (it ends too early)."
        case .unsupported(let why): "Photon can't read this Photoshop document: \(why)."
        case .tooManyBytes(let n): "It would be \(String(format: "%.1f", Double(n) / 1_073_741_824)) GB; a PSD holds at most 2 GB. Save it as a PSB (Large Document Format), merge layers or make the image smaller."
        case .tooLarge(let w, let h): max(w, h) > 300_000 ? "\(w) × \(h) px is larger than a Photoshop file can hold (300,000 px a side)."
            : "\(w) × \(h) px is larger than a PSD can hold (30,000 px a side); a PSB (Large Document Format) can."
        }
    }
}

// MARK: - Writing

/// Big-endian bytes.
struct PSDBytes {
    var data = Data()

    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u16(_ v: UInt16) { data.append(UInt8(v >> 8)); data.append(UInt8(v & 0xFF)) }
    mutating func i16(_ v: Int) { u16(UInt16(bitPattern: Int16(clamping: v))) }
    mutating func u32(_ v: UInt32) { for s in stride(from: 24, through: 0, by: -8) { data.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
    mutating func i32(_ v: Int) { u32(UInt32(bitPattern: Int32(clamping: v))) }
    mutating func f32(_ v: Double) { u32(Float(v).bitPattern) }
    mutating func f64(_ v: Double) { let b = v.bitPattern; u32(UInt32(b >> 32)); u32(UInt32(b & 0xFFFF_FFFF)) }
    mutating func bytes(_ d: Data) { data.append(d) }
    mutating func bytes(_ d: [UInt8]) { data.append(contentsOf: d) }
    mutating func zeros(_ n: Int) { if n > 0 { data.append(contentsOf: [UInt8](repeating: 0, count: n)) } }
    /// A four-character code ('8BIM', 'norm', 'hue '…).
    mutating func key(_ k: String) {
        let b = Array(k.utf8.prefix(4))
        bytes(b + [UInt8](repeating: 0x20, count: 4 - b.count))
    }
    /// Pascal string (MacRoman, as it's read; what that hasn't got becomes "?"), padded so the whole is a multiple of `pad`.
    mutating func pascal(_ s: String, pad: Int) {
        let b = Array(s.flatMap { String($0).data(using: .macOSRoman) ?? Data("?".utf8) }.prefix(255))
        u8(UInt8(b.count)); bytes(b)
        let total = 1 + b.count
        zeros((pad - total % pad) % pad)
    }
    /// Photoshop's Unicode string: a 4-byte count of UTF-16 units, then the units (big-endian).
    mutating func unicode(_ s: String, nullTerminated: Bool = false) {
        var units = Array(s.utf16)
        if nullTerminated { units.append(0) }
        u32(UInt32(units.count))
        for u in units { u16(u) }
    }
    /// Pads to a multiple of `n`.
    mutating func align(_ n: Int) { zeros((n - data.count % n) % n) }

    /// A length: 4 bytes, or the 8 a PSB has in some places.
    mutating func length(_ n: Int, wide: Bool) {
        if wide { u32(UInt32(truncatingIfNeeded: n >> 32)) }
        u32(UInt32(truncatingIfNeeded: n))
    }

    /// A length-prefixed section: 4-byte length, then whatever `body` writes, padded to `pad`.
    mutating func section(pad: Int = 1, _ body: (inout PSDBytes) -> Void) {
        var inner = PSDBytes()
        body(&inner)
        inner.align(pad)
        u32(UInt32(inner.data.count))
        bytes(inner.data)
    }
}

// MARK: - Reading

/// A cursor over big-endian bytes; every read throws `.truncated` past the end.
struct PSDCursor {
    let data: Data
    var pos: Int
    let end: Int

    init(_ data: Data, from: Int = 0, to: Int? = nil) {
        self.data = data
        pos = data.startIndex + from
        end = min(to.map { data.startIndex + $0 } ?? data.endIndex, data.endIndex)      // a section never reaches past the file
    }

    var remaining: Int { end - pos }
    var isAtEnd: Bool { pos >= end }

    mutating func need(_ n: Int) throws { if n < 0 || n > end - pos { throw PSDError.truncated } }
    mutating func u8() throws -> UInt8 { try need(1); defer { pos += 1 }; return data[pos] }
    mutating func u16() throws -> UInt16 { try need(2); defer { pos += 2 }; return UInt16(data[pos]) << 8 | UInt16(data[pos + 1]) }
    mutating func i16() throws -> Int { Int(Int16(bitPattern: try u16())) }
    mutating func u32() throws -> UInt32 {
        try need(4); defer { pos += 4 }
        return UInt32(data[pos]) << 24 | UInt32(data[pos + 1]) << 16 | UInt32(data[pos + 2]) << 8 | UInt32(data[pos + 3])
    }
    mutating func i32() throws -> Int { Int(Int32(bitPattern: try u32())) }
    mutating func u64() throws -> UInt64 { UInt64(try u32()) << 32 | UInt64(try u32()) }
    // "not a number" and infinity come back as 0: a document holding one could never be saved (JSON has neither)
    mutating func f32() throws -> Double { Double(Float(bitPattern: try u32())).within(1e9) }
    mutating func f64() throws -> Double { Double(bitPattern: UInt64(try u32()) << 32 | UInt64(try u32())).within(1e9) }
    mutating func bytes(_ n: Int) throws -> Data { try need(n); defer { pos += n }; return data.subdata(in: pos..<(pos + n)) }
    mutating func skip(_ n: Int) throws { try need(n); pos += n }
    mutating func key() throws -> String {
        let d = try bytes(4)
        return String(decoding: d, as: UTF8.self)
    }
    mutating func pascal(pad: Int) throws -> String {
        let n = Int(try u8())
        let d = try bytes(n)
        let total = 1 + n
        try skip((pad - total % pad) % pad)
        return String(data: d, encoding: .macOSRoman) ?? String(decoding: d, as: UTF8.self)
    }
    mutating func unicode() throws -> String {
        let n = Int(try u32())
        guard n <= remaining / 2 else { throw PSDError.truncated }
        var units: [UInt16] = []
        units.reserveCapacity(n)
        for _ in 0..<n { units.append(try u16()) }
        while units.last == 0 { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }
    /// A length: 4 bytes, or the 8 a PSB has in some places.
    mutating func length(wide: Bool) throws -> Int { wide ? Int(clamping: try u64()) : Int(try u32()) }

    /// The next additional-information block: its key and where its data is, from the start of `data`.
    /// Writers pad blocks to 2 or 4 bytes without saying so: up to 3 zeros before one are passed over.
    mutating func nextBlock(large: Bool) -> (key: String, from: Int, to: Int)? {
        for _ in 0..<4 {
            guard remaining >= 12 else { return nil }
            if data[pos] != 0 { break }
            pos += 1
        }
        guard remaining >= 12, let sig = try? key(), sig == "8BIM" || sig == "8B64", let k = try? key(),
              let n = try? length(wide: large && (sig == "8B64" || PSDFile.bigKeys.contains(k))), n <= remaining else { return nil }
        defer { pos += n }
        return (k, offset, offset + n)
    }

    /// The offset from the start of `data` (for slicing).
    var offset: Int { pos - data.startIndex }
}

// MARK: - PackBits

/// PackBits run-length coding, as PSD channel rows use it.
public enum PackBits {
    /// One row, compressed.
    public static func encode(_ row: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(row.count / 2 + 2)
        encode(row, into: &out)
        return out
    }

    public static func encode(_ row: [UInt8]) -> [UInt8] { row.withUnsafeBufferPointer { encode($0) } }

    static func encode(_ row: UnsafeBufferPointer<UInt8>, into out: inout [UInt8]) {
        guard let src = row.baseAddress, row.count > 0 else { return }
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: maxEncoded(row.count))
        defer { scratch.deallocate() }
        let k = encode(src, row.count, into: scratch)
        out.append(contentsOf: UnsafeBufferPointer(start: scratch, count: k))
    }

    /// The most bytes `n` bytes can take compressed.
    static func maxEncoded(_ n: Int) -> Int { n + (n + 127) / 128 + 1 }

    /// Compresses `n` bytes at `s` into `d` (room for `maxEncoded(n)`); returns the bytes written.
    /// While loops over raw pointers, so it is quick in debug builds too.
    static func encode(_ s: UnsafePointer<UInt8>, _ n: Int, into d: UnsafeMutablePointer<UInt8>) -> Int {
        var i = 0, o = 0
        while i < n {
            // a run of at least 2 equal bytes
            let v = s[i]
            var run = 1
            while i &+ run < n, run < 128, s[i &+ run] == v { run &+= 1 }
            if run >= 2 {
                d[o] = UInt8(bitPattern: Int8(1 - run)); d[o &+ 1] = v
                o &+= 2; i &+= run
                continue
            }
            // literals until a run of 3 starts (or 128 bytes)
            let start = i
            while i < n, i &- start < 128 {
                if i &+ 2 < n, s[i] == s[i &+ 1], s[i] == s[i &+ 2] { break }
                i &+= 1
            }
            let count = i &- start
            d[o] = UInt8(count - 1)
            (d + o + 1).update(from: s + start, count: count)
            o &+= 1 &+ count
        }
        return o
    }

    /// Decompresses into exactly `count` bytes (short input is zero-filled; extra is ignored).
    public static func decode(_ src: Data, count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        out.withUnsafeMutableBufferPointer { o in
            src.withUnsafeBytes { s in decode(s.bindMemory(to: UInt8.self), into: o) }
        }
        return out
    }

    /// Decompresses `s` into `out` (all of it; short input leaves zeros).
    static func decode(_ s: UnsafeBufferPointer<UInt8>, into out: UnsafeMutableBufferPointer<UInt8>) {
        let n = s.count, count = out.count
        var i = 0, o = 0
        while i < n, o < count {
            let h = Int(Int8(bitPattern: s[i])); i += 1
            if h >= 0 {
                let k = min(h + 1, n - i, count - o)
                if k > 0 { (out.baseAddress! + o).update(from: s.baseAddress! + i, count: k) }
                o += k; i += h + 1
            } else if h != -128 {
                guard i < n else { break }
                let k = min(1 - h, count - o)
                let v = s[i]; i += 1
                if k > 0 { (out.baseAddress! + o).update(repeating: v, count: k) }
                o += k
            }
        }
    }
}

/// Builds one channel's RLE-compressed data row by row (rows are appended top to bottom).
struct PSDChannelBuilder {
    var counts: [UInt32] = []
    /// The packed rows, in their own mapped memory (`MappedBytes`).
    var packed: MappedBytes
    /// True while every byte seen so far was `probe` (used to tell an opaque composite).
    var allEqual = true
    let probe: UInt8

    /// The rows as they are, not packed.
    private let plain: Bool

    init(rows: Int = 0, probe: UInt8 = 255, plain: Bool = false) {
        self.plain = plain
        counts.reserveCapacity(rows)
        self.rows = rows
        self.probe = probe
        packed = MappedBytes()
    }

    /// Rows expected: the packed bytes are reserved for them at the first row (the most they can
    /// take; untouched pages cost nothing) instead of growing by doubling, which for a 100 MP
    /// layer left a trail of freed copies hundreds of megabytes each.
    private let rows: Int

    private var scratch: [UInt8] = []

    mutating func append(_ row: UnsafeBufferPointer<UInt8>) {
        guard let p = row.baseAddress else { counts.append(0); return }
        append(p, row.count)
    }

    /// Appends one row of `n` bytes.
    mutating func append(_ p: UnsafePointer<UInt8>, _ n: Int) {
        let need = plain ? n : PackBits.maxEncoded(n)
        if packed.capacity == 0, rows > 1 { packed.reserve(need * rows) }
        if plain {
            packed.append(p, n)
            counts.append(UInt32(n))
        } else {
            if scratch.count < need { scratch = [UInt8](repeating: 0, count: need) }
            let k = scratch.withUnsafeMutableBufferPointer { PackBits.encode(p, n, into: $0.baseAddress!) }
            scratch.withUnsafeBufferPointer { packed.append($0.baseAddress!, k) }
            counts.append(UInt32(k))
        }
        if allEqual {
            var i = 0
            while i < n { if p[i] != probe { allEqual = false; break }; i &+= 1 }
        }
    }

    mutating func append(_ row: [UInt8]) { row.withUnsafeBufferPointer { append($0) } }

    /// The layer channel's data: compression 1 (RLE), row byte counts, rows. In mapped memory,
    /// so the gigabyte a 100 MP export holds goes back to the system when the file is written.
    /// `wide`: a PSB's row byte counts, 4 bytes each.
    func layerChannelData(wide: Bool) -> Data {
        if counts.isEmpty { var b = PSDBytes(); b.u16(0); return b.data }   // no rows: raw, nothing
        let out = MappedBytes()
        out.reserve(2 + counts.count * (wide ? 4 : 2) + packed.count)
        out.u16(1)
        out.counts(counts, wide: wide)
        out.append(packed)
        return out.data()
    }

    /// The merged picture of these channels: packed (RLE) at 8 bits a channel, as it is at 16. macOS 26 reads a
    /// packed 16-bit one as black, so Quick Look, Finder and Preview showed nothing of the file; packing hardly
    /// makes 16-bit pixels smaller anyway.
    static func merged(_ channels: [PSDChannelBuilder], wide: Bool) -> Data {
        let plain = channels.first?.plain ?? false, out = MappedBytes()      // in its own mapping: see MappedBytes
        assert(channels.allSatisfy { $0.plain == plain })
        out.reserve(2 + channels.reduce(0) { $0 + $1.counts.count * (wide ? 4 : 2) + $1.packed.count })
        out.u16(plain ? 0 : 1)
        if !plain { for c in channels { out.counts(c.counts, wide: wide) } }
        for c in channels { out.append(c.packed) }
        return out.data()
    }
}

// MARK: - Blend modes

public enum PSDBlend {
    /// Photoshop's blend-mode key for a Photon blend mode.
    public static func key(_ m: BlendMode) -> String {
        switch m {
        case .normal: "norm"
        case .multiply: "mul "
        case .screen: "scrn"
        case .overlay: "over"
        case .softLight: "sLit"
        case .hardLight: "hLit"
        case .colorDodge: "div "
        case .colorBurn: "idiv"
        case .darken: "dark"
        case .lighten: "lite"
        case .difference: "diff"
        case .exclusion: "smud"
        case .hue: "hue "
        case .saturation: "sat "
        case .color: "colr"
        case .luminosity: "lum "
        case .dissolve: "diss"
        case .darkerColor: "dkCl"
        case .linearBurn: "lbrn"
        case .lighterColor: "lgCl"
        case .linearDodge: "lddg"
        case .vividLight: "vLit"
        case .linearLight: "lLit"
        case .pinLight: "pLit"
        case .hardMix: "hMix"
        case .subtract: "fsub"
        case .divide: "fdiv"
        }
    }

    /// The Photon blend mode for a key, and whether it is exact (Photon has all 27 of Photoshop's
    /// layer modes; `pass` is a group's Pass Through). nil for unknown keys.
    public static func mode(_ key: String) -> (BlendMode, exact: Bool)? {
        for m in BlendMode.allCases where Self.key(m) == key { return (m, true) }
        return key == "pass" ? (.normal, true) : nil
    }
}

// MARK: - Descriptors

/// A value in a Photoshop action descriptor.
indirect enum PSDValue: Equatable, Sendable {
    case long(Int)
    case double(Double)
    case bool(Bool)
    case text(String)
    case object(PSDDescriptor)
    case enumerated(type: String, value: String)
    case unitFloat(unit: String, value: Double)
    case list([PSDValue])
    case raw(Data)

    var number: Double? {
        switch self {
        case .long(let v): Double(v)
        case .double(let v): v
        case .unitFloat(_, let v): v
        default: nil
        }
    }
}

/// Photoshop's action descriptor ('Objc'): a class id and keyed values, written after a 4-byte
/// version (16) where blocks hold one.
struct PSDDescriptor: Equatable, Sendable {
    var classID: String = "null"
    var items: [(String, PSDValue)] = []

    init(_ classID: String = "null", _ items: [(String, PSDValue)] = []) { self.classID = classID; self.items = items }

    static func == (a: PSDDescriptor, b: PSDDescriptor) -> Bool {
        a.classID == b.classID && a.items.count == b.items.count && zip(a.items, b.items).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }

    subscript(_ key: String) -> PSDValue? { items.first { $0.0 == key }?.1 }
    var keys: [String] { items.map(\.0) }
    func number(_ key: String) -> Double? { self[key]?.number }
    func bool(_ key: String) -> Bool? { if case .bool(let b)? = self[key] { return b }; return nil }
    func object(_ key: String) -> PSDDescriptor? { if case .object(let o)? = self[key] { return o }; return nil }

    // MARK: Writing

    /// The block form: version 16, then the descriptor.
    var blockData: Data {
        var b = PSDBytes()
        b.u32(16)
        write(&b)
        return b.data
    }

    func write(_ b: inout PSDBytes) {
        b.unicode("", nullTerminated: true)
        Self.writeID(classID, &b)
        b.u32(UInt32(items.count))
        for (k, v) in items {
            Self.writeID(k, &b)
            Self.write(v, &b)
        }
    }

    /// Keys and class ids: four-character codes as (0, code), longer ones as (length, string).
    static func writeID(_ s: String, _ b: inout PSDBytes) {
        let u = Array(s.utf8)
        if u.count == 4 { b.u32(0); b.bytes(u) } else { b.u32(UInt32(u.count)); b.bytes(u) }
    }

    static func write(_ v: PSDValue, _ b: inout PSDBytes) {
        switch v {
        case .long(let n): b.key("long"); b.i32(n)
        case .double(let d): b.key("doub"); b.f64(d)
        case .bool(let x): b.key("bool"); b.u8(x ? 1 : 0)
        case .text(let s): b.key("TEXT"); b.unicode(s, nullTerminated: true)
        case .object(let o): b.key("Objc"); o.write(&b)
        case .enumerated(let t, let e): b.key("enum"); writeID(t, &b); writeID(e, &b)
        case .unitFloat(let u, let d): b.key("UntF"); b.key(u); b.f64(d)
        case .list(let l): b.key("VlLs"); b.u32(UInt32(l.count)); for x in l { write(x, &b) }
        case .raw(let d): b.key("tdta"); b.u32(UInt32(d.count)); b.bytes(d)
        }
    }

    // MARK: Reading

    /// Reads the block form (version 16 first).
    static func read(block: Data) throws -> PSDDescriptor {
        var c = PSDCursor(block)
        guard try c.u32() == 16 else { throw PSDError.unsupported("an unknown descriptor version") }
        return try read(&c)
    }

    /// Descriptors inside descriptors: far more than Photoshop nests them (each level takes stack).
    static let maxDepth = 64

    static func read(_ c: inout PSDCursor, depth: Int = 0) throws -> PSDDescriptor {
        guard depth < maxDepth else { throw PSDError.unsupported("a descriptor nested too deep") }
        _ = try c.unicode()
        let cls = try readID(&c)
        let n = Int(try c.u32())
        guard n < 10_000 else { throw PSDError.truncated }
        var d = PSDDescriptor(cls)
        for _ in 0..<n {
            let k = try readID(&c)
            d.items.append((k, try readValue(&c, depth: depth)))
        }
        return d
    }

    static func readID(_ c: inout PSDCursor) throws -> String {
        let n = Int(try c.u32())
        let d = try c.bytes(n == 0 ? 4 : n)
        return String(decoding: d, as: UTF8.self)
    }

    static func readValue(_ c: inout PSDCursor, depth: Int = 0) throws -> PSDValue {
        guard depth < maxDepth else { throw PSDError.unsupported("a descriptor nested too deep") }
        let type = try c.key()
        switch type {
        case "long": return .long(try c.i32())
        case "doub": return .double(try c.f64())
        case "bool": return .bool(try c.u8() != 0)
        case "TEXT": return .text(try c.unicode())
        case "Objc", "GlbO": return .object(try read(&c, depth: depth + 1))
        case "enum": return .enumerated(type: try readID(&c), value: try readID(&c))
        case "UntF": let u = try c.key(); return .unitFloat(unit: u, value: try c.f64())
        case "UnFl":
            let u = try c.key(); let n = Int(try c.u32())
            var vals: [PSDValue] = []
            for _ in 0..<n { vals.append(.unitFloat(unit: u, value: try c.f64())) }
            return .list(vals)
        case "VlLs":
            let n = Int(try c.u32())
            guard n < 100_000 else { throw PSDError.truncated }
            var l: [PSDValue] = []
            for _ in 0..<n { l.append(try readValue(&c, depth: depth + 1)) }
            return .list(l)
        case "tdta": return .raw(try c.bytes(Int(try c.u32())))
        case "comp": return .long(Int(truncatingIfNeeded: try c.u64()))
        case "type", "GlbC": _ = try c.unicode(); return .text(try readID(&c))
        case "alis": return .raw(try c.bytes(Int(try c.u32())))
        default: throw PSDError.unsupported("a descriptor value of type \(type)")
        }
    }
}
