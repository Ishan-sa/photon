import CoreGraphics
import Foundation

// Photoshop's swatch files, from their published descriptions.
//
// .aco (Color Swatch): big-endian 16-bit words. Version 1: the version, a count, then a colour
// space and four values per colour. Version 2 follows it with the same colours, each with a name:
// a 32-bit length in UTF-16 units, the closing zero counted.
// .ase (Swatch Exchange): "ASEF", version 1.0, a block count, then blocks: a group's start with its
// name, a colour (name, model, 32-bit floats, kind), a group's end.
//
// Both leave the profiles out; Photon reads and writes RGB as sRGB. CMYK and Lab colours stay what
// they are (`RGB.ink`): their inks go into a CMYK document untouched, and out to a file again.

public enum SwatchFile {
    public enum Format: String, CaseIterable, Sendable { case aco, ase }

    public enum Problem: LocalizedError, Equatable {
        case notSwatches, damaged, empty, tooMany
        public var errorDescription: String? {
            switch self {
            case .notSwatches: "This isn't a swatches file Photon can read (.aco or .ase)."
            case .damaged: "The swatches file is damaged: it ends early, or holds values that can't be colours."
            case .empty: "There are no swatches Photon can read in this file."
            case .tooMany: "An .aco file holds 65,535 swatches at most."
            }
        }
    }

    /// Reads either kind, told apart by what's in it rather than by its name.
    public static func read(_ url: URL) throws -> SwatchSheet { try read(try Data(contentsOf: url)) }

    public static func read(_ data: Data) throws -> SwatchSheet {
        let s = data.starts(with: Array("ASEF".utf8)) ? try readASE(data) : SwatchSheet(loose: try readACO(data))
        guard !s.all.isEmpty else { throw Problem.empty }
        return s
    }

    /// `.aco` has no groups: every swatch in order. `.ase` keeps them.
    public static func data(_ s: SwatchSheet, as f: Format) throws -> Data {
        guard !s.all.isEmpty else { throw Problem.empty }
        return f == .aco ? try aco(s.all) : ase(s)
    }

    public static func write(_ s: SwatchSheet, to url: URL, as f: Format) throws {
        let d = try data(s, as: f)
        try SafeFiles.replacing(url) { try d.write(to: $0) }
    }

    // MARK: .aco

    static func readACO(_ data: Data) throws -> [Swatch] {
        var r = Reader(data)
        guard let version = try? r.u16(), version == 1 || version == 2 else { throw Problem.notSwatches }
        var out = try section(version, &r)
        // the named copy after a version 1 list; anything else there is somebody's own data
        if version == 1, r.left >= 4, (try? r.peek16()) == 2 { _ = try r.u16(); out = try section(2, &r) }
        return out.enumerated().compactMap { i, e in e.color.map { Swatch(e.name.isEmpty ? "Swatch \(i + 1)" : e.name, $0) } }
    }

    private static func section(_ version: UInt16, _ r: inout Reader) throws -> [(name: String, color: RGB?)] {
        let n = Int(try r.u16())
        guard r.left >= n * (version == 2 ? 14 : 10) else { throw Problem.damaged }
        return try (0..<n).map { _ in
            let space = try r.u16(), v = [try r.u16(), try r.u16(), try r.u16(), try r.u16()]
            return (version == 2 ? try r.text(units: Int(try r.u32())) : "", acoColor(space, v))
        }
    }

    /// The same numbers in a gradients file (GradientFile.swift).
    static func color(space: UInt16, _ v: [UInt16]) -> RGB? { v.count == 4 ? acoColor(space, v) : nil }

    /// nil for the spaces of ink books, which only name a colour.
    private static func acoColor(_ space: UInt16, _ v: [UInt16]) -> RGB? {
        func part(_ i: Int) -> Double { Double(v[i]) / 65535 }
        switch space {
        case 0: return RGB(part(0), part(1), part(2))
        case 1: return PSColorMath.rgb(h: part(0), s: part(1), b: part(2))
        case 2: return cmyk(1 - part(0), 1 - part(1), 1 - part(2), 1 - part(3))       // 0 is full ink
        case 7: return lab(Double(v[0]) / 100, Double(Int16(bitPattern: v[1])) / 100, Double(Int16(bitPattern: v[2])) / 100)
        case 8: let g = 1 - min(Double(v[0]) / 10000, 1); return RGB(g, g, g)         // ink, 0…10000
        default: return nil
        }
    }

    static func aco(_ list: [Swatch]) throws -> Data {
        guard list.count <= 0xFFFF else { throw Problem.tooMany }
        var d = Data()
        for version in [UInt16(1), 2] {
            d.put(version); d.put(UInt16(list.count))
            for s in list {
                if let l = s.color.ink?.lab {
                    d.put(UInt16(7)); d.put(UInt16((clip(l.l / 100) * 10000).rounded()))
                    for v in [l.a, l.b] { d.put(UInt16(bitPattern: Int16((v.within(128) * 100).rounded()))) }
                    d.put(UInt16(0))
                } else {
                    let inks = s.color.ink?.values.map { 1 - $0 }
                    d.put(UInt16(inks == nil ? 0 : 2))
                    for v in inks ?? [s.color.r, s.color.g, s.color.b, 0] { d.put(UInt16((clip(v) * 65535).rounded())) }
                }
                if version == 2 {
                    let u = Array(s.name.utf16) + [0]
                    d.put(UInt32(u.count)); u.forEach { d.put($0) }
                }
            }
        }
        return d
    }

    // MARK: .ase

    private static let groupStart: UInt16 = 0xC001, groupEnd: UInt16 = 0xC002, entry: UInt16 = 1

    static func readASE(_ data: Data) throws -> SwatchSheet {
        var r = Reader(data)
        try r.skip(8)
        let n = try r.u32()
        guard r.left >= Int(n) * 6 else { throw Problem.damaged }
        var out = SwatchSheet(), open: SwatchGroup?
        for _ in 0..<n {
            let type = try r.u16()
            var b = try r.block(Int(try r.u32()))
            switch type {
            case groupStart:
                if let g = open { out.groups.append(g) }
                open = SwatchGroup(try b.text(units: Int(try b.u16())))
            case groupEnd:
                if let g = open { out.groups.append(g) }
                open = nil
            case entry:
                let name = try b.text(units: Int(try b.u16()))
                guard let c = try aseColor(&b) else { continue }
                let s = Swatch(name.isEmpty ? "Swatch \(out.all.count + (open?.swatches.count ?? 0) + 1)" : name, c)
                if open != nil { open?.swatches.append(s) } else { out.loose.append(s) }
            default: continue           // a kind of block added since
            }
        }
        if let g = open { out.groups.append(g) }
        return out
    }

    private static func aseColor(_ r: inout Reader) throws -> RGB? {
        let model = try r.ascii(4)
        switch model {
        case "RGB ": return RGB(clip(try r.float()), clip(try r.float()), clip(try r.float()))
        case "CMYK": return cmyk(clip(try r.float()), clip(try r.float()), clip(try r.float()), clip(try r.float()))
        case "LAB ":
            let l = clip(try r.float()) * 100, a = try r.float(), b = try r.float()
            return lab(l, a, b)
        case "Gray": let g = clip(try r.float()); return RGB(g, g, g)
        default: return nil
        }
    }

    static func ase(_ s: SwatchSheet) -> Data {
        var blocks: [(UInt16, Data)] = []
        func text(_ t: String) -> Data {
            var d = Data()
            let u = Array(t.utf16.prefix(0xFFFE)) + [0]
            d.put(UInt16(u.count)); u.forEach { d.put($0) }
            return d
        }
        func colour(_ s: Swatch) {
            var d = text(s.name)
            let model: String, values: [Double]
            if let l = s.color.ink?.lab { (model, values) = ("LAB ", [clip(l.l / 100), l.a.within(128), l.b.within(128)]) }
            else if let i = s.color.ink { (model, values) = ("CMYK", i.values.map(clip)) }
            else { (model, values) = ("RGB ", [s.color.r, s.color.g, s.color.b].map(clip)) }
            d.append(contentsOf: model.utf8)
            for v in values { d.put(Float(v).bitPattern) }
            d.put(UInt16(0))             // a global colour
            blocks.append((entry, d))
        }
        for g in s.groups {
            blocks.append((groupStart, text(g.name)))
            g.swatches.forEach(colour)
            blocks.append((groupEnd, Data()))
        }
        s.loose.forEach(colour)
        var d = Data("ASEF".utf8)
        d.put(UInt16(1)); d.put(UInt16(0)); d.put(UInt32(blocks.count))
        for (type, b) in blocks { d.put(type); d.put(UInt32(b.count)); d.append(b) }
        return d
    }

    // MARK: Parts

    private static func clip(_ v: Double) -> Double { min(max(v, 0), 1) }

    /// The inks, looking as the working CMYK profile prints them (the files don't say whose inks they are).
    static func cmyk(_ c: Double, _ m: Double, _ y: Double, _ k: Double) -> RGB { InkProfile.working.color(Ink(c, m, y, k)) }

    static func lab(_ l: Double, _ a: Double, _ b: Double) -> RGB { InkProfile.lab(LabColor(l: min(max(l, 0), 100), a: a.within(128), b: b.within(128))) }

    /// Big-endian values out of a file that may end anywhere.
    private struct Reader {
        private let bytes: [UInt8]
        private var at = 0
        init(_ d: Data) { bytes = Array(d) }
        private init(_ b: ArraySlice<UInt8>) { bytes = Array(b) }
        var left: Int { bytes.count - at }

        private mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
            guard n >= 0, n <= left else { throw Problem.damaged }
            defer { at += n }
            return bytes[at..<(at + n)]
        }
        mutating func skip(_ n: Int) throws { _ = try take(n) }
        mutating func u16() throws -> UInt16 { try take(2).reduce(0) { $0 << 8 | UInt16($1) } }
        mutating func u32() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
        func peek16() throws -> UInt16 { var r = self; return try r.u16() }
        mutating func float() throws -> Double {
            let v = Double(Float(bitPattern: try u32()))
            guard v.isFinite else { throw Problem.damaged }
            return v
        }
        mutating func ascii(_ n: Int) throws -> String { String(decoding: try take(n), as: UTF8.self) }
        /// `units` UTF-16 units, without the closing zero.
        mutating func text(units: Int) throws -> String {
            guard units <= left / 2 else { throw Problem.damaged }
            let u = try (0..<units).map { _ in try u16() }
            return String(decoding: u.prefix { $0 != 0 }, as: UTF16.self)
        }
        mutating func block(_ n: Int) throws -> Reader { Reader(try take(n)) }
    }
}

private extension Data {
    mutating func put(_ v: UInt16) { append(UInt8(v >> 8)); append(UInt8(v & 255)) }
    mutating func put(_ v: UInt32) { put(UInt16(v >> 16)); put(UInt16(v & 0xFFFF)) }
}
