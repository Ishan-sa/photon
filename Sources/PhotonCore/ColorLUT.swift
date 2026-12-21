import Foundation

// 3D lookup tables for the Color Lookup adjustment: `.cube` (Adobe / IRIDAS Cube LUT 1.0, with
// Resolve's input-range keywords and its 1D shaper + 3D cube files) and `.3dl` (Lustre / Flame and
// Kodak flavours: a line of input mesh points, then integer triples).
//
// A LUT file is untrusted input: the reader works on bytes, never trusts a declared size (the file
// has to be long enough to hold it before anything is allocated), refuses NaN, infinities and
// absurd numbers, wrong counts, reversed domains and files over the limits below, and says which
// line is wrong.

public enum ColorLUTFormat: String, Codable, CaseIterable, Sendable {
    case cube
    case threeDL = "3dl"

    public init?(pathExtension: String) {
        switch pathExtension.lowercased() {
        case "cube": self = .cube
        case "3dl": self = .threeDL
        default: return nil
        }
    }
}

/// Which way round a file keeps its colours: Photoshop's Data Order and Table Order buttons.
public enum ColorLUTOrder: String, Codable, CaseIterable, Sendable {
    /// Data Order: each line is red, green, blue. Table Order: red is the outer loop, so blue
    /// changes fastest (what `.3dl` files do).
    case rgb
    /// Data Order: each line is blue, green, red. Table Order: blue is the outer loop, so red
    /// changes fastest (what `.cube` files do).
    case bgr
    public var label: String { rawValue.uppercased() }
}

public enum ColorLUTError: Error, LocalizedError, Equatable {
    case unsupported(String)
    case tooLarge(Int)
    case malformed(line: Int, String)
    case wrongCount(expected: Int, found: Int)
    case badSize(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case .unsupported(let e): "“.\(e)” isn't a LUT Photon reads. Use a .cube or .3dl file."
        case .tooLarge(let n): "The LUT file is too large (\(n / 1_048_576) MB; the limit is \(ColorLUT.maxFileBytes / 1_048_576) MB)."
        case .malformed(let l, let why): "The LUT file can't be read: line \(l), \(why)."
        case .wrongCount(let e, let f): "The LUT file is incomplete or damaged: it should have \(e) colours and has \(f)."
        case .badSize(let why): "The LUT file can't be read: \(why)."
        case .empty: "The LUT file has no table in it."
        }
    }
}

/// A decoded lookup table: an optional 1D stage, then an optional 3D stage (at least one of them).
public struct ColorLUT: Equatable, Sendable {
    /// Per-channel table: `count` × 3 values (r g b), input from `lo` to `hi` per channel.
    public struct Table1D: Equatable, Sendable {
        public var count: Int
        public var values: [Float]
        public var lo: SIMD3<Float>
        public var hi: SIMD3<Float>
    }

    /// A cube of `size`³ × 3 values, red changing fastest, input from `lo` to `hi` per channel.
    public struct Table3D: Equatable, Sendable {
        public var size: Int
        public var values: [Float]
        public var lo: SIMD3<Float>
        public var hi: SIMD3<Float>
        /// Where the grid points sit when they aren't evenly spaced (a `.3dl`'s mesh line), 0…1,
        /// rising, `size` of them; nil = even.
        public var mesh: [Float]?

        @inline(__always) func at(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> {
            let i = (r + size * (g + size * b)) * 3
            return SIMD3(values[i], values[i + 1], values[i + 2])
        }
    }

    public var title: String?
    public var table1D: Table1D?
    public var table3D: Table3D?

    public init(title: String? = nil, table1D: Table1D? = nil, table3D: Table3D? = nil) {
        self.title = title; self.table1D = table1D; self.table3D = table3D
    }

    /// The Cube LUT specification's limits.
    public static let max3D = 256, max1D = 65_536
    public static let maxFileBytes = 768 * 1_048_576
    /// Values past this aren't colours (scene-linear tables stay far below it).
    static let maxValue: Float = 65_536

    /// "33³", "1D 1024", "1D 4096 + 65³".
    public var sizeLabel: String {
        [table1D.map { "1D \($0.count)" }, table3D.map { "\($0.size)³" }].compactMap { $0 }.joined(separator: " + ")
    }

    // MARK: Reading

    public static func read(_ url: URL, dataOrder: ColorLUTOrder = .rgb, tableOrder: ColorLUTOrder? = nil) throws -> ColorLUT {
        guard let f = ColorLUTFormat(pathExtension: url.pathExtension) else { throw ColorLUTError.unsupported(url.pathExtension) }
        let size = (try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]))
        guard size.isRegularFile == true else { throw ColorLUTError.empty }
        if let n = size.fileSize, n > maxFileBytes { throw ColorLUTError.tooLarge(n) }
        return try read(Data(contentsOf: url, options: .mappedIfSafe), format: f, dataOrder: dataOrder, tableOrder: tableOrder)
    }

    /// `tableOrder` nil = the format's own (red fastest in `.cube`, blue fastest in `.3dl`).
    public static func read(_ data: Data, format: ColorLUTFormat, dataOrder: ColorLUTOrder = .rgb,
                            tableOrder: ColorLUTOrder? = nil) throws -> ColorLUT {
        guard data.count <= maxFileBytes else { throw ColorLUTError.tooLarge(data.count) }
        guard !data.isEmpty else { throw ColorLUTError.empty }
        var lut = try data.withUnsafeBytes { raw -> ColorLUT in
            var r = Lines(raw.bindMemory(to: UInt8.self))
            return switch format {
            case .cube: try cube(&r)
            case .threeDL: try threeDL(&r)
            }
        }
        let native: ColorLUTOrder = format == .cube ? .bgr : .rgb
        if dataOrder == .bgr {
            func swap(_ v: inout [Float]) { for i in stride(from: 0, to: v.count, by: 3) { v.swapAt(i, i + 2) } }
            if lut.table3D != nil { swap(&lut.table3D!.values) }
            if lut.table1D != nil { swap(&lut.table1D!.values) }
        }
        // `.3dl` tables come out of the reader as written (blue fastest); bring them to red fastest.
        // Asking for the other order than the file's own flips it.
        let blueFastest = (tableOrder ?? native) == .rgb
        if blueFastest, let t = lut.table3D { lut.table3D = t.reversedAxes() }
        return lut
    }

    /// One text line's words, straight from the bytes.
    struct Lines {
        let p: UnsafeBufferPointer<UInt8>
        var pos = 0
        var line = 0
        /// The current line's words, as byte ranges.
        var words: [Range<Int>] = []

        init(_ p: UnsafeBufferPointer<UInt8>) {
            self.p = p
            if p.count >= 3, p[0] == 0xEF, p[1] == 0xBB, p[2] == 0xBF { pos = 3 }     // UTF-8 byte order mark
        }

        /// The next line that isn't blank or a comment; false at the end. LF, CR LF and CR endings.
        mutating func next() throws -> Bool {
            while pos < p.count {
                line += 1
                words.removeAll(keepingCapacity: true)
                var start = -1
                var comment = false
                let lineStart = pos
                while pos < p.count, p[pos] != 10, p[pos] != 13 {
                    let c = p[pos]
                    if c == 0 { throw ColorLUTError.malformed(line: line, "it isn't text") }
                    if pos - lineStart > 1_048_576 { throw ColorLUTError.malformed(line: line, "it is too long") }
                    if !comment {
                        if c == 35 /* # */ {
                            if start >= 0 { words.append(start..<pos); start = -1 }
                            comment = true
                        } else if c == 32 || c == 9 || c == 44 {                       // space, tab, comma
                            if start >= 0 { words.append(start..<pos); start = -1 }
                        } else if start < 0 { start = pos }
                    }
                    pos += 1
                }
                if start >= 0 { words.append(start..<pos) }
                if pos < p.count { pos += p[pos] == 13 && pos + 1 < p.count && p[pos + 1] == 10 ? 2 : 1 }
                if !words.isEmpty { return true }
            }
            return false
        }

        func text(_ i: Int) -> String { String(decoding: p[words[i]], as: UTF8.self) }

        /// The rest of the line from word `i` on, with quotes off.
        func rest(from i: Int) -> String {
            guard i < words.count else { return "" }
            let s = String(decoding: p[words[i].lowerBound..<words.last!.upperBound], as: UTF8.self)
            return String(s.trimmingCharacters(in: CharacterSet(charactersIn: "\" \t")).prefix(200))
        }

        var startsWithNumber: Bool {
            guard let w = words.first else { return false }
            let c = p[w.lowerBound]
            guard (c >= 48 && c <= 57) || c == 45 || c == 43 || c == 46 else { return false }
            // "3DMESH" is a word
            return !p[w].contains { ($0 >= 65 && $0 <= 90 && $0 != 69) || ($0 >= 97 && $0 <= 122 && $0 != 101) }
        }

        /// A plain decimal number ("0.25", "-1e-3", ".5"); anything else (nan, inf, 0x…) is an error.
        func number(_ i: Int) throws -> Float {
            guard i < words.count else { throw ColorLUTError.malformed(line: line, "a number is missing") }
            var k = words[i].lowerBound
            let end = words[i].upperBound
            func bad() -> ColorLUTError { .malformed(line: line, "“\(String(decoding: p[words[i]].prefix(24), as: UTF8.self))” isn't a number") }
            guard end - k <= 64 else { throw bad() }
            var neg = false
            if p[k] == 45 || p[k] == 43 { neg = p[k] == 45; k += 1 }
            var m = 0.0, digits = 0, scale = 0
            while k < end, p[k] >= 48, p[k] <= 57 { m = m * 10 + Double(p[k] - 48); digits += 1; k += 1 }
            if k < end, p[k] == 46 {
                k += 1
                while k < end, p[k] >= 48, p[k] <= 57 { m = m * 10 + Double(p[k] - 48); digits += 1; scale -= 1; k += 1 }
            }
            guard digits > 0 else { throw bad() }
            if k < end, p[k] == 101 || p[k] == 69 {
                k += 1
                var en = false, e = 0, ed = 0
                if k < end, p[k] == 45 || p[k] == 43 { en = p[k] == 45; k += 1 }
                while k < end, p[k] >= 48, p[k] <= 57 { e = min(e * 10 + Int(p[k] - 48), 10_000); ed += 1; k += 1 }
                guard ed > 0 else { throw bad() }
                scale += en ? -e : e
            }
            guard k == end else { throw bad() }
            let v = Float((neg ? -m : m) * pow(10, Double(scale)))
            guard v.isFinite, abs(v) <= ColorLUT.maxValue else { throw ColorLUTError.malformed(line: line, "the number is out of range") }
            return v
        }

        func integer(_ i: Int) throws -> Int {
            let v = try number(i)
            guard v == v.rounded() else { throw ColorLUTError.malformed(line: line, "a whole number is expected") }
            return Int(v)
        }

        func triple(_ i: Int) throws -> SIMD3<Float> {
            guard words.count == i + 3 else { throw ColorLUTError.malformed(line: line, "three numbers are expected") }
            return SIMD3(try number(i), try number(i + 1), try number(i + 2))
        }

        /// Bytes not read yet (a table of n colours needs at least 6 n: "0 0 0" and a line end).
        var left: Int { p.count - pos }
    }

    // MARK: .cube

    static func cube(_ r: inout Lines) throws -> ColorLUT {
        var title: String?
        var n1 = 0, n3 = 0
        var lo = SIMD3<Float>(repeating: 0), hi = SIMD3<Float>(repeating: 1)
        var range1: (Float, Float)?, range3: (Float, Float)?
        var values: [Float] = []
        var total = 0, inTable = false

        while try r.next() {
            if r.startsWithNumber {
                if !inTable {
                    guard n1 > 0 || n3 > 0 else { throw ColorLUTError.badSize("it doesn't say how big its table is") }
                    total = n1 + n3 * n3 * n3
                    // the declared size has to fit in what's left of the file before it is believed
                    guard total <= (r.left + 64) / 5 + 2 else { throw ColorLUTError.wrongCount(expected: total, found: r.left / 6) }
                    values.reserveCapacity(total * 3)
                    inTable = true
                }
                let v = try r.triple(0)
                guard values.count < total * 3 else { throw ColorLUTError.malformed(line: r.line, "the file has more colours than its size says (\(total))") }
                values.append(v.x); values.append(v.y); values.append(v.z)
                continue
            }
            let key = r.text(0).uppercased()
            if inTable { throw ColorLUTError.malformed(line: r.line, "“\(key.prefix(24))” is in the middle of the table") }
            switch key {
            case "TITLE": title = r.rest(from: 1)
            case "LUT_1D_SIZE":
                n1 = try r.integer(1)
                guard (2...max1D).contains(n1) else { throw ColorLUTError.badSize("a 1D table has 2 to \(max1D) entries, not \(n1)") }
            case "LUT_3D_SIZE":
                n3 = try r.integer(1)
                guard (2...max3D).contains(n3) else { throw ColorLUTError.badSize("a 3D table has 2 to \(max3D) points a side, not \(n3)") }
            case "DOMAIN_MIN": lo = try r.triple(1)
            case "DOMAIN_MAX": hi = try r.triple(1)
            case "LUT_1D_INPUT_RANGE": range1 = (try r.number(1), try r.number(2))
            case "LUT_3D_INPUT_RANGE": range3 = (try r.number(1), try r.number(2))
            default: break                      // keywords from other programs are passed over, as the spec asks
            }
        }
        guard inTable else { throw ColorLUTError.empty }
        guard values.count == total * 3 else { throw ColorLUTError.wrongCount(expected: total, found: values.count / 3) }
        func domain(_ r: (Float, Float)?) throws -> (SIMD3<Float>, SIMD3<Float>) {
            let d = r.map { (SIMD3<Float>(repeating: $0.0), SIMD3<Float>(repeating: $0.1)) } ?? (lo, hi)
            guard d.0.x < d.1.x, d.0.y < d.1.y, d.0.z < d.1.z else { throw ColorLUTError.badSize("its domain's minimum isn't below its maximum") }
            return d
        }
        var out = ColorLUT(title: title.flatMap { $0.isEmpty ? nil : $0 })
        if n1 > 0 {
            let d = try domain(range1)
            out.table1D = Table1D(count: n1, values: Array(values[0..<(n1 * 3)]), lo: d.0, hi: d.1)
        }
        if n3 > 0 {
            let d = try domain(range3 ?? (n1 > 0 ? (0, 1) : nil))
            out.table3D = Table3D(size: n3, values: n1 > 0 ? Array(values[(n1 * 3)...]) : values, lo: d.0, hi: d.1, mesh: nil)
        }
        return out
    }

    // MARK: .3dl

    static func threeDL(_ r: inout Lines) throws -> ColorLUT {
        var mesh: [Int] = []
        var outBits: Int?
        var values: [Float] = []
        var top: Float = 0
        while try r.next() {
            guard r.startsWithNumber else {
                // "3DMESH", "Mesh 4 12" (2^4 + 1 points, 12-bit output), "LUT8", "gamma 1.0"…
                if r.text(0).lowercased() == "mesh", r.words.count >= 3 {
                    let b = try r.integer(2)
                    guard (8...16).contains(b) else { throw ColorLUTError.badSize("its output depth is \(b) bits; 8 to 16 are expected") }
                    outBits = b
                }
                continue
            }
            if mesh.isEmpty, values.isEmpty, r.words.count > 3 {
                guard r.words.count <= max3D else { throw ColorLUTError.badSize("it has more than \(max3D) points a side") }
                mesh = try r.words.indices.map { try r.integer($0) }
                guard zip(mesh, mesh.dropFirst()).allSatisfy({ $0 < $1 }), mesh[0] >= 0 else {
                    throw ColorLUTError.malformed(line: r.line, "the mesh points don't rise")
                }
                let total = mesh.count * mesh.count * mesh.count
                guard total <= (r.left + 64) / 5 + 2 else { throw ColorLUTError.wrongCount(expected: total, found: r.left / 6) }
                values.reserveCapacity(total * 3)
                continue
            }
            let v = try r.triple(0)
            guard v.x >= 0, v.y >= 0, v.z >= 0 else { throw ColorLUTError.malformed(line: r.line, "a colour is negative") }
            guard values.count < max3D * max3D * max3D * 3 else { throw ColorLUTError.badSize("it has more than \(max3D) points a side") }
            top = max(top, v.x, v.y, v.z)
            values.append(v.x); values.append(v.y); values.append(v.z)
        }
        guard !values.isEmpty else { throw ColorLUTError.empty }
        // a mesh of three points looks like a colour: 27 colours after a rising line are its table
        if mesh.isEmpty, values.count / 3 == 28, values[0] < values[1], values[1] < values[2] {
            mesh = values[0..<3].map { Int($0) }
            values.removeFirst(3)
            top = values.max() ?? 0
        }
        let count = values.count / 3
        let n = mesh.isEmpty ? Int(cbrt(Double(count)).rounded()) : mesh.count
        guard n >= 2, n * n * n == count else { throw ColorLUTError.wrongCount(expected: n * n * n, found: count) }
        // integers at the depth the header names, else the smallest usual depth that holds them
        let scale = Float((1 << (outBits ?? depth(holding: top))) - 1)
        for i in values.indices { values[i] /= scale }
        var t = Table3D(size: n, values: values, lo: SIMD3(repeating: 0), hi: SIMD3(repeating: 1), mesh: nil)
        if let first = mesh.first, let last = mesh.last {
            let inTop = Float((1 << depth(holding: Float(last))) - 1)
            let m = mesh.map { Float($0) / inTop }
            // "0 64 128 … 1023" is an even mesh written in whole numbers
            let even = first == 0 && m.indices.allSatisfy { abs(m[$0] - Float($0) / Float(n - 1)) <= 1.5 / inTop }
            if !even { t.mesh = m }
        }
        return ColorLUT(table3D: t)
    }

    /// 10, 12 or 16 bits (8 when it all fits there): the depths `.3dl` files are written at. A
    /// table whose top value is a little over a depth's maximum (4096 for 4095) still counts.
    static func depth(holding v: Float) -> Int {
        for b in [8, 10, 12, 14] where v <= Float(1 << b) { return b }
        return 16
    }

    // MARK: Evaluating

    /// The colour the LUT gives for `c` (tetrahedral interpolation, linear along the 1D stage).
    /// The Metal kernel (ColorLookup.swift) does the same; this one is the reference in tests and
    /// colours single swatches.
    public func apply(_ c: SIMD3<Float>) -> SIMD3<Float> {
        var v = c
        if let t = table1D { v = t.apply(v) }
        if let t = table3D { v = t.apply(v) }
        return v
    }
}

extension ColorLUT.Table1D {
    func apply(_ c: SIMD3<Float>) -> SIMD3<Float> {
        var out = SIMD3<Float>()
        for k in 0..<3 {
            let x = min(max((c[k] - lo[k]) / (hi[k] - lo[k]), 0), 1) * Float(count - 1)
            let i = min(Int(x), count - 2), f = x - Float(i)
            let a = values[i * 3 + k], b = values[(i + 1) * 3 + k]
            out[k] = a + (b - a) * f
        }
        return out
    }
}

extension ColorLUT.Table3D {
    /// The same table with its red and blue axes swapped.
    func reversedAxes() -> ColorLUT.Table3D {
        var t = self
        let n = size
        t.values.withUnsafeMutableBufferPointer { o in
            values.withUnsafeBufferPointer { s in
                for b in 0..<n { for g in 0..<n { for r in 0..<n {
                    let d = (r + n * (g + n * b)) * 3, k = (b + n * (g + n * r)) * 3
                    o[d] = s[k]; o[d + 1] = s[k + 1]; o[d + 2] = s[k + 2]
                } } }
            }
        }
        return t
    }

    /// Input 0…1 → the grid position 0…size − 1.
    func grid(_ x: Float) -> Float {
        let x = min(max(x, 0), 1)
        guard let m = mesh else { return x * Float(size - 1) }
        if x <= m[0] { return 0 }
        if x >= m[size - 1] { return Float(size - 1) }
        var a = 0, b = size - 1
        while b - a > 1 { let k = (a + b) / 2; if m[k] <= x { a = k } else { b = k } }
        return Float(a) + (x - m[a]) / (m[b] - m[a])
    }

    func apply(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let u = (c - lo) / (hi - lo)
        let p = SIMD3(grid(u.x), grid(u.y), grid(u.z))
        let i = SIMD3(min(Int(p.x), size - 2), min(Int(p.y), size - 2), min(Int(p.z), size - 2))
        let f = SIMD3(p.x - Float(i.x), p.y - Float(i.y), p.z - Float(i.z))
        func v(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> { at(i.x + r, i.y + g, i.z + b) }
        let c000 = v(0, 0, 0), c111 = v(1, 1, 1)
        // the tetrahedron the point is in: walk from the black corner along the largest fraction first
        let a: SIMD3<Float>, b: SIMD3<Float>, hi: Float, mid: Float, low: Float
        if f.x >= f.y {
            if f.y >= f.z { a = v(1, 0, 0); b = v(1, 1, 0); (hi, mid, low) = (f.x, f.y, f.z) }
            else if f.x >= f.z { a = v(1, 0, 0); b = v(1, 0, 1); (hi, mid, low) = (f.x, f.z, f.y) }
            else { a = v(0, 0, 1); b = v(1, 0, 1); (hi, mid, low) = (f.z, f.x, f.y) }
        } else {
            if f.z >= f.y { a = v(0, 0, 1); b = v(0, 1, 1); (hi, mid, low) = (f.z, f.y, f.x) }
            else if f.z >= f.x { a = v(0, 1, 0); b = v(0, 1, 1); (hi, mid, low) = (f.y, f.z, f.x) }
            else { a = v(0, 1, 0); b = v(1, 1, 0); (hi, mid, low) = (f.y, f.x, f.z) }
        }
        return c000 * (1 - hi) + a * (hi - mid) + b * (mid - low) + c111 * low
    }
}
