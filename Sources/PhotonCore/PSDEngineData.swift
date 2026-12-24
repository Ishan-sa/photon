import Foundation

// Photoshop's text engine data: the PostScript-like dictionary inside a type layer's 'TySh' block
// (EngineData) and the document's 'Txt2' block. Adobe doesn't document it; the syntax here is what
// Photoshop's own files hold.

indirect enum EngineValue: Equatable {
    case dict([(String, EngineValue)])
    case array([EngineValue])
    case int(Int)
    case real(Double)
    case bool(Bool)
    case string(String)
    /// `/Name` as a value, and anything else that isn't one of the above.
    case name(String)

    static func == (a: EngineValue, b: EngineValue) -> Bool {
        switch (a, b) {
        case (.dict(let x), .dict(let y)): x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        case (.array(let x), .array(let y)): x == y
        case (.string(let x), .string(let y)): x == y
        case (.bool(let x), .bool(let y)): x == y
        case (.name(let x), .name(let y)): x == y
        default: a.number != nil && a.number == b.number
        }
    }

    subscript(_ key: String) -> EngineValue? { if case .dict(let d) = self { return d.first { $0.0 == key }?.1 }; return nil }
    subscript(_ i: Int) -> EngineValue? { if case .array(let a) = self, a.indices.contains(i) { return a[i] }; return nil }
    /// `["EngineDict", "StyleRun", "RunArray"]`.
    func at(_ keys: String...) -> EngineValue? { keys.reduce(self) { $0?[$1] } }
    var items: [EngineValue] { if case .array(let a) = self { return a }; return [] }
    var number: Double? {
        switch self { case .int(let v): Double(v); case .real(let v): v; default: nil }
    }
    var flag: Bool? { if case .bool(let b) = self { return b }; return nil }
    var text: String? { if case .string(let s) = self { return s }; return nil }

    /// This dictionary with another's values where that has them.
    func merging(_ o: EngineValue?) -> EngineValue {
        guard case .dict(var a) = self, case .dict(let b)? = o else { return o ?? self }
        for (k, v) in b { if let i = a.firstIndex(where: { $0.0 == k }) { a[i].1 = v } else { a.append((k, v)) } }
        return .dict(a)
    }

    // MARK: Reading

    static func parse(_ data: Data) -> EngineValue? {
        var p = Parser(b: Array(data))
        p.space()
        guard p.i < p.b.count else { return nil }
        // a 'Txt2' block is the inside of a dictionary, without its << >>
        if p.b[p.i] == UInt8(ascii: "/") { return p.dictionary(open: true) }
        return p.value(0)
    }

    private struct Parser {
        let b: [UInt8]
        var i = 0

        static func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 10 || c == 13 || c == 9 || c == 0 }
        static func ends(_ c: UInt8) -> Bool { isSpace(c) || "<>[]()/".utf8.contains(c) }
        mutating func space() { while i < b.count, Self.isSpace(b[i]) { i += 1 } }
        func pair(_ c: Character) -> Bool { let a = c.asciiValue!; return i + 1 < b.count && b[i] == a && b[i + 1] == a }

        mutating func word() -> String {
            let s = i
            while i < b.count, !Self.ends(b[i]) { i += 1 }
            return String(decoding: b[s..<i], as: UTF8.self)
        }

        mutating func dictionary(open: Bool, depth: Int = 0) -> EngineValue {
            var d: [(String, EngineValue)] = []
            while true {
                space()
                if i >= b.count { return .dict(d) }
                if pair(">") { i += 2; return .dict(d) }
                guard b[i] == UInt8(ascii: "/") else { i += 1; continue }          // damaged: go on at the next key
                i += 1
                let k = word()
                guard let v = value(depth + 1) else { return .dict(d) }
                d.append((k, v))
            }
        }

        mutating func value(_ depth: Int) -> EngineValue? {
            space()
            guard i < b.count, depth < 100 else { return nil }
            if pair("<") { i += 2; return dictionary(open: false, depth: depth) }
            switch b[i] {
            case UInt8(ascii: "["):
                i += 1
                var a: [EngineValue] = []
                while true {
                    space()
                    guard i < b.count else { return .array(a) }
                    if b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                    let at = i
                    guard let v = value(depth + 1) else { return .array(a) }
                    a.append(v)
                    if i == at { i += 1 }
                }
            case UInt8(ascii: "("):
                i += 1
                var s: [UInt8] = []
                while i < b.count, b[i] != UInt8(ascii: ")") {
                    if b[i] == UInt8(ascii: "\\"), i + 1 < b.count { i += 1 }
                    s.append(b[i]); i += 1
                }
                i += 1
                if s.starts(with: [0xFE, 0xFF]) {
                    let u = stride(from: 2, to: s.count - 1, by: 2).map { UInt16(s[$0]) << 8 | UInt16(s[$0 + 1]) }
                    return .string(String(decoding: u, as: UTF16.self))
                }
                return .string(String(decoding: s, as: UTF8.self))
            case UInt8(ascii: "/"):
                i += 1
                return .name("/" + word())
            default:
                let w = word()
                if w.isEmpty { return .name("") }
                if w == "true" { return .bool(true) }
                if w == "false" { return .bool(false) }
                if let n = Int(w) { return .int(n) }
                if let x = Double(w.hasPrefix("-.") ? "-0" + w.dropFirst() : w.hasPrefix(".") ? "0" + w : w), x.isFinite { return .real(x) }
                return .name(w)
            }
        }
    }

    // MARK: Writing (as Photoshop lays it out: a tab per level, ".5" for a half, "1.0" for a whole real)

    var data: Data {
        var out = Data("\n\n".utf8)
        write(&out, 0)
        return out
    }

    private static func tabs(_ out: inout Data, _ n: Int) { out.append(contentsOf: [UInt8](repeating: 9, count: n)) }

    private var isPlain: Bool {
        switch self { case .dict, .array, .string: false; default: true }
    }

    static func number(_ v: Double) -> String {
        guard v.isFinite else { return "0.0" }
        var s = String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), v)
        while s.hasSuffix("0"), !s.hasSuffix(".0") { s.removeLast() }
        if s == "-0.0" { s = "0.0" }
        if s.hasPrefix("0."), s != "0.0" { s.removeFirst() }
        if s.hasPrefix("-0.") { s = "-" + s.dropFirst(2) }
        return s
    }

    private func write(_ out: inout Data, _ level: Int) {
        func put(_ s: String) { out.append(contentsOf: Array(s.utf8)) }
        switch self {
        case .int(let v): put(String(v))
        case .real(let v): put(Self.number(v))
        case .bool(let v): put(v ? "true" : "false")
        case .name(let v): put(v)
        case .string(let s):
            put("("); out.append(contentsOf: [0xFE, 0xFF])
            for u in s.utf16 {
                for c in [UInt8(u >> 8), UInt8(u & 0xFF)] {
                    if c == 0x28 || c == 0x29 || c == 0x5C { out.append(0x5C) }
                    out.append(c)
                }
            }
            put(")")
        case .array(let a):
            if a.allSatisfy(\.isPlain) {
                put("[")
                for v in a { put(" "); v.write(&out, level) }
                put(" ]")
            } else {
                put("[\n")
                for v in a { Self.tabs(&out, level); v.write(&out, level); put("\n") }
                Self.tabs(&out, level); put("]")
            }
        case .dict(let d):
            put("<<\n")
            for (k, v) in d {
                Self.tabs(&out, level + 1); put("/" + k)
                if case .dict = v { put("\n"); Self.tabs(&out, level + 1) } else { put(" ") }
                v.write(&out, level + 1)
                put("\n")
            }
            Self.tabs(&out, level); put(">>")
        }
    }
}
