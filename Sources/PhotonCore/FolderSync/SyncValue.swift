import CryptoKit
import Foundation

/// A JSON value as folder sync keeps, compares and writes it. Read by its own small parser: the values come from
/// a folder other machines write to, so size, depth and numbers are checked here, and a number read back is
/// always exactly the one written (sync compares edits by value).
public indirect enum SyncValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([SyncValue])
    case object([String: SyncValue])

    public struct Unreadable: Error {}
    static let maxDepth = 96

    // MARK: Access

    public subscript(key: String) -> SyncValue? { if case .object(let o) = self { return o[key] }; return nil }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var array: [SyncValue]? { if case .array(let a) = self { return a }; return nil }
    public var object: [String: SyncValue]? { if case .object(let o) = self { return o }; return nil }
    public var isNull: Bool { if case .null = self { return true }; return false }
    public var int: Int64? { if case .int(let i) = self { return i }; return nil }
    public var number: Double? {
        switch self { case .int(let i): Double(i); case .double(let d): d; default: nil }
    }

    /// 1.0 and 1 are the same number.
    static func number(_ d: Double) -> SyncValue { d == d.rounded() && abs(d) < 9e15 ? .int(Int64(d)) : .double(d) }

    // MARK: Encodable values

    init<T: Encodable>(encoding v: T) throws { self = try SyncValue(data: JSONEncoder().encode(v), limit: .max) }
    func decode<T: Decodable>(_ type: T.Type) throws -> (value: T, whole: Bool) { try LibraryFile.decode(type, data) }

    // MARK: Writing

    /// Always the same bytes for the same value (keys sorted, nothing extra).
    public var data: Data { var out: [UInt8] = []; write(&out); return Data(out) }

    func write(_ out: inout [UInt8]) {
        switch self {
        case .null: out += "null".utf8
        case .bool(let b): out += (b ? "true" : "false").utf8
        case .int(let i): out += String(i).utf8
        case .double(let d): out += (d.isFinite ? "\(d)" : "0").utf8
        case .string(let s): Self.quote(s, &out)
        case .array(let a):
            out.append(0x5B)
            for (i, v) in a.enumerated() { if i > 0 { out.append(0x2C) }; v.write(&out) }
            out.append(0x5D)
        case .object(let o):
            out.append(0x7B)
            for (i, k) in o.keys.sorted().enumerated() {
                if i > 0 { out.append(0x2C) }
                Self.quote(k, &out); out.append(0x3A); o[k]!.write(&out)
            }
            out.append(0x7D)
        }
    }

    private static func quote(_ s: String, _ out: inout [UInt8]) {
        out.append(0x22)
        for b in s.utf8 {
            switch b {
            case 0x22: out += [0x5C, 0x22]
            case 0x5C: out += [0x5C, 0x5C]
            case 0..<0x20: out += String(format: "\\u%04x", b).utf8
            default: out.append(b)
            }
        }
        out.append(0x22)
    }

    /// A short fingerprint, for telling whether a value changed.
    var hash16: String { Self.hex(SHA256.hash(data: data).prefix(8)) }
    static func hex<S: Sequence>(_ b: S) -> String where S.Element == UInt8 {
        let d = Array("0123456789abcdef".utf8)
        return String(decoding: b.flatMap { [d[Int($0 >> 4)], d[Int($0 & 15)]] }, as: UTF8.self)
    }

    // MARK: Reading

    init(data: Data, limit: Int) throws {
        guard data.count <= limit else { throw Unreadable() }
        var bytes = [UInt8](data)
        bytes.append(0)                 // strtod stops there
        self = try bytes.withUnsafeBufferPointer { b in
            var p = Parser(b: b, end: b.count - 1)
            let v = try p.value(0)
            p.space()
            guard p.i == p.end else { throw Unreadable() }
            return v
        }
    }

    private struct Parser {
        let b: UnsafeBufferPointer<UInt8>, end: Int
        var i = 0

        mutating func space() { while i < end, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x09 { i += 1 } }

        mutating func word(_ w: StaticString, _ v: SyncValue) throws -> SyncValue {
            let n = w.utf8CodeUnitCount
            guard i + n <= end, memcmp(b.baseAddress! + i, w.utf8Start, n) == 0 else { throw Unreadable() }
            i += n
            return v
        }

        mutating func value(_ depth: Int) throws -> SyncValue {
            guard depth < maxDepth else { throw Unreadable() }
            space()
            guard i < end else { throw Unreadable() }
            switch b[i] {
            case 0x7B:
                i += 1; space()
                var o: [String: SyncValue] = [:]
                if i < end, b[i] == 0x7D { i += 1; return .object(o) }
                while true {
                    space()
                    let k = try text()
                    space()
                    guard i < end, b[i] == 0x3A else { throw Unreadable() }
                    i += 1
                    o[k] = try value(depth + 1)
                    space()
                    guard i < end else { throw Unreadable() }
                    if b[i] == 0x2C { i += 1; continue }
                    guard b[i] == 0x7D else { throw Unreadable() }
                    i += 1
                    return .object(o)
                }
            case 0x5B:
                i += 1; space()
                var a: [SyncValue] = []
                if i < end, b[i] == 0x5D { i += 1; return .array(a) }
                while true {
                    a.append(try value(depth + 1))
                    space()
                    guard i < end else { throw Unreadable() }
                    if b[i] == 0x2C { i += 1; continue }
                    guard b[i] == 0x5D else { throw Unreadable() }
                    i += 1
                    return .array(a)
                }
            case 0x22: return .string(try text())
            case 0x74: return try word("true", .bool(true))
            case 0x66: return try word("false", .bool(false))
            case 0x6E: return try word("null", .null)
            default: return try number()
            }
        }

        mutating func number() throws -> SyncValue {
            let start = i
            var whole = true
            while i < end {
                switch b[i] {
                case 0x30...0x39, 0x2D: i += 1
                case 0x2B, 0x2E, 0x45, 0x65: whole = false; i += 1
                default:
                    return try finish(start, whole)
                }
            }
            return try finish(start, whole)
        }

        private func finish(_ start: Int, _ whole: Bool) throws -> SyncValue {
            guard i > start, i - start < 400 else { throw Unreadable() }
            if whole, i - start < 18, let n = Int64(String(decoding: UnsafeBufferPointer(rebasing: b[start..<i]), as: UTF8.self)) { return .int(n) }
            let at = UnsafeRawPointer(b.baseAddress! + start).assumingMemoryBound(to: CChar.self)
            var stop: UnsafeMutablePointer<CChar>?
            let d = strtod(at, &stop)
            guard let stop, UnsafePointer(stop) - at == i - start, d.isFinite else { throw Unreadable() }
            return .number(d)
        }

        mutating func text() throws -> String {
            guard i < end, b[i] == 0x22 else { throw Unreadable() }
            i += 1
            let start = i
            while i < end, b[i] != 0x22, b[i] != 0x5C { i += 1 }
            guard i < end else { throw Unreadable() }
            if b[i] == 0x22 {
                defer { i += 1 }
                return String(decoding: UnsafeBufferPointer(rebasing: b[start..<i]), as: UTF8.self)
            }
            var out = Array(b[start..<i])
            while i < end, b[i] != 0x22 {
                guard b[i] == 0x5C else { out.append(b[i]); i += 1; continue }
                guard i + 1 < end else { throw Unreadable() }
                let c = b[i + 1]
                i += 2
                switch c {
                case 0x22, 0x5C, 0x2F: out.append(c)
                case 0x62: out.append(8)
                case 0x66: out.append(12)
                case 0x6E: out.append(10)
                case 0x72: out.append(13)
                case 0x74: out.append(9)
                case 0x75:
                    var u = UInt32(try hex4())
                    if (0xD800..<0xDC00).contains(u), i + 1 < end, b[i] == 0x5C, b[i + 1] == 0x75 {
                        i += 2
                        let low = UInt32(try hex4())
                        u = (0xDC00..<0xE000).contains(low) ? 0x10000 + (u - 0xD800) << 10 + (low - 0xDC00) : 0xFFFD
                    }
                    out += String(Character(Unicode.Scalar(u) ?? "\u{FFFD}")).utf8
                default: throw Unreadable()
                }
            }
            guard i < end else { throw Unreadable() }
            i += 1
            return String(decoding: out, as: UTF8.self)
        }

        private mutating func hex4() throws -> UInt16 {
            guard i + 4 <= end, let v = UInt16(String(decoding: UnsafeBufferPointer(rebasing: b[i..<(i + 4)]), as: UTF8.self), radix: 16) else { throw Unreadable() }
            i += 4
            return v
        }
    }

    // MARK: Values from elsewhere

    /// Whether a value from the sync folder can be handed to the decoders: no number so large that turning it into a
    /// whole number would stop the program, no file named by anything but a plain name.
    var isSafe: Bool {
        switch self {
        case .int(let i): return abs(Double(i)) <= 1e9
        case .double(let d): return abs(d) <= 1e9
        case .array(let a): return a.allSatisfy(\.isSafe)
        case .object(let o):
            return o.allSatisfy { k, v in
                if k == "file" || k == "path" || k == "linkedPath", let s = v.string, s.contains("/") || s.contains("\\") || s.hasPrefix(".") || s.contains("\0") { return false }
                return v.isSafe
            }
        default: return true
        }
    }

    /// The Remove pictures the settings in this value use (`FillPatch.file`).
    var fillNames: Set<String> {
        var out = Set<String>()
        func walk(_ v: SyncValue) {
            switch v {
            case .array(let a): a.forEach(walk)
            case .object(let o):
                for (k, x) in o {
                    if k == "fills", let l = x.array { for f in l { if let n = f["file"]?.string { out.insert(n) } } }
                    walk(x)
                }
            default: break
            }
        }
        walk(self)
        return out
    }
}
