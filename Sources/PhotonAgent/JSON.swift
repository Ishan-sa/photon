import Foundation

/// A JSON value: tool arguments, results and settings patches all pass through it.
public enum JSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n == n.rounded(), abs(n) < 1e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    // MARK: Conversions

    /// Any Encodable value as JSON.
    public init<T: Encodable>(encoding value: T) throws {
        self = try JSONDecoder().decode(JSON.self, from: try JSONEncoder().encode(value))
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: try JSONEncoder().encode(self))
    }

    public static func parse(_ text: String) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: Data(text.utf8))
    }

    public func serialized(pretty: Bool = false) -> String {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? e.encode(self)) ?? Data("null".utf8), as: UTF8.self)
    }

    // MARK: Access

    public subscript(key: String) -> JSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var number: Double? { if case .number(let n) = self { return n }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var array: [JSON]? { if case .array(let a) = self { return a }; return nil }
    public var object: [String: JSON]? { if case .object(let o) = self { return o }; return nil }
    public var isNull: Bool { self == .null }

    // MARK: Patching

    /// Deep merge: objects merge key by key, everything else (arrays included) is replaced.
    public func merging(_ patch: JSON) -> JSON {
        guard case .object(var base) = self, case .object(let p) = patch else { return patch }
        for (k, v) in p { base[k] = base[k].map { $0.merging(v) } ?? v }
        return .object(base)
    }

    /// Throws if `patch` names a key `reference` doesn't have (checked through nested objects,
    /// not inside arrays, which are replaced whole).
    public func checkKeys(of patch: JSON, at path: String = "") throws {
        guard case .object(let ref) = self, case .object(let p) = patch else { return }
        for (k, v) in p {
            let here = path.isEmpty ? k : path + "." + k
            guard let r = ref[k] else {
                throw AgentError.badArgument("Unknown setting “\(here)”. Known here: \(ref.keys.sorted().joined(separator: ", ")).")
            }
            try r.checkKeys(of: v, at: here)
        }
    }

    /// Sets the value at a dotted path whose keys must already exist (numbers index arrays).
    public func setting(_ path: [String], to value: JSON, shown: String? = nil) throws -> JSON {
        let full = shown ?? path.joined(separator: ".")
        guard let head = path.first else { return value }
        let rest = Array(path.dropFirst())
        switch self {
        case .object(var o):
            guard let child = o[head] else {
                throw AgentError.badArgument("Unknown setting “\(full)” (no “\(head)” here; known: \(o.keys.sorted().joined(separator: ", "))).")
            }
            o[head] = try child.setting(rest, to: value, shown: full)
            return .object(o)
        case .array(var a):
            guard let i = Int(head), a.indices.contains(i) else { throw AgentError.badArgument("“\(full)”: no item \(head) (there are \(a.count)).") }
            a[i] = try a[i].setting(rest, to: value, shown: full)
            return .array(a)
        default:
            throw AgentError.badArgument("“\(full)”: “\(head)” is inside a plain value.")
        }
    }

    /// A command-line value: JSON when it parses (numbers, true/false, objects), else a string.
    public static func loose(_ text: String) -> JSON {
        (try? parse(text)) ?? .string(text)
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral v: String) { self = .string(v) }
    public init(floatLiteral v: Double) { self = .number(v) }
    public init(integerLiteral v: Int) { self = .number(Double(v)) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(arrayLiteral v: JSON...) { self = .array(v) }
    public init(dictionaryLiteral v: (String, JSON)...) { self = .object(Dictionary(v, uniquingKeysWith: { $1 })) }
    public init(nilLiteral: ()) { self = .null }
}

public enum AgentError: Error, LocalizedError, Equatable {
    case badArgument(String)
    case notFound(String)
    public var errorDescription: String? {
        switch self {
        case .badArgument(let m), .notFound(let m): m
        }
    }
}

/// Typed reading of a tool's arguments object. It remembers which arguments were looked at, so a
/// call can say which ones did nothing (`Tool.call`).
public struct Arguments: Sendable {
    public struct Raw: Sendable {
        fileprivate let values: [String: JSON]
        fileprivate final class Reads: @unchecked Sendable {
            private let lock = NSLock()
            private var keys: Set<String> = []
            func note(_ k: some Sequence<String>) { lock.withLock { keys.formUnion(k) } }
            var all: Set<String> { lock.withLock { keys } }
        }
        fileprivate let reads = Reads()

        public subscript(_ k: String) -> JSON? { reads.note([k]); return values[k] }
        /// The argument names given (looking at them isn't reading the arguments).
        public var keys: [String] { Array(values.keys) }
        /// Every argument, for a tool that hands them on.
        public var all: [String: JSON] { reads.note(values.keys); return values }
    }

    public let raw: Raw
    /// Arguments given that nothing has read.
    var unread: [String] { raw.values.filter { !$0.value.isNull && !raw.reads.all.contains($0.key) }.keys.sorted() }

    public init(_ json: JSON) throws {
        switch json {
        case .object(let o): raw = Raw(values: o)
        case .null: raw = Raw(values: [:])
        default: throw AgentError.badArgument("Arguments must be a JSON object.")
        }
    }

    public func has(_ k: String) -> Bool { raw[k].map { !$0.isNull } ?? false }

    public func string(_ k: String) throws -> String {
        guard let v = try optString(k) else { throw AgentError.badArgument("Missing “\(k)”.") }
        return v
    }
    public func optString(_ k: String) throws -> String? {
        guard let v = raw[k], !v.isNull else { return nil }
        if let s = v.string { return s }
        if let n = v.number { return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n) }
        // [200, 200, 260, 200] where “200,200,260,200” is expected
        if let a = v.array, !a.isEmpty, a.allSatisfy({ $0.number != nil }) { return a.compactMap(\.number).map { $0 == $0.rounded() && abs($0) < 1e15 ? String(Int($0)) : String($0) }.joined(separator: ",") }
        throw AgentError.badArgument("“\(k)” must be a string.")
    }
    public func optDouble(_ k: String) throws -> Double? {
        guard let v = raw[k], !v.isNull else { return nil }
        if let n = v.number ?? v.string.flatMap(Double.init) { return try Self.usable(n, k) }
        throw AgentError.badArgument("“\(k)” must be a number.")
    }
    /// Not nan, not infinite, not so large that turning it into pixels would overflow.
    static func usable(_ n: Double, _ k: String) throws -> Double {
        guard n.isFinite, abs(n) <= 1e9 else { throw AgentError.badArgument("“\(k)”: \(n) is out of range.") }
        return n
    }
    public func optInt(_ k: String) throws -> Int? {
        guard let d = try optDouble(k) else { return nil }
        guard d == d.rounded() else { throw AgentError.badArgument("“\(k)” must be a whole number.") }
        return Int(d)
    }
    public func bool(_ k: String) throws -> Bool {
        guard let v = raw[k], !v.isNull else { return false }
        if let b = v.bool { return b }
        if let s = v.string, let b = Bool(s) { return b }
        throw AgentError.badArgument("“\(k)” must be true or false.")
    }
    /// A list of numbers, given as an array or as a comma-separated string.
    public func numbers(_ v: JSON, _ k: String) throws -> [Double] {
        if let a = v.array {
            return try a.flatMap { j -> [Double] in
                if let n = j.number { return [try Self.usable(n, k)] }
                if j.string != nil { return try numbers(j, k) }   // ["0.5,0.5"] from the command line
                throw AgentError.badArgument("“\(k)” must hold numbers.")
            }
        }
        if let s = v.string {
            let parts = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            return try parts.map { p in
                guard let n = Double(p) else { throw AgentError.badArgument("“\(k)”: “\(p)” is not a number.") }
                return try Self.usable(n, k)
            }
        }
        throw AgentError.badArgument("“\(k)” must be a list of numbers.")
    }
    /// A list of number lists (e.g. several rectangles).
    public func numberLists(_ k: String, each count: Int) throws -> [[Double]] {
        guard let v = raw[k], !v.isNull else { return [] }
        let items: [JSON]
        if let a = v.array, a.first.map({ $0.array != nil || $0.string != nil }) ?? true { items = a } else { items = [v] }
        return try items.map { j in
            let n = try numbers(j, k)
            guard n.count == count else { throw AgentError.badArgument("Each “\(k)” needs \(count) numbers, got \(n.count).") }
            return n
        }
    }
    public func strings(_ k: String) throws -> [String] {
        guard let v = raw[k], !v.isNull else { return [] }
        if let s = v.string { return [s] }
        guard let a = v.array else { throw AgentError.badArgument("“\(k)” must be a string or a list of strings.") }
        return try a.map { j in
            guard let s = j.string else { throw AgentError.badArgument("“\(k)” must hold strings.") }
            return s
        }
    }
}
