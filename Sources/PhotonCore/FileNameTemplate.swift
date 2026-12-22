import CoreGraphics
import Foundation

/// How exported files are named: Lightroom's File Naming templates, written as text with tokens in
/// braces ("{date:yyyy-MM-dd}-{text}-{seq:3}").
public struct FileNameTemplate: Codable, Equatable, Sendable {
    public var pattern: String
    /// Custom Text, for {text}.
    public var text: String
    /// Start Number, for {seq}.
    public var start: Int

    public init(_ pattern: String = "{name}", text: String = "", start: Int = 1) { self.pattern = pattern; self.text = text; self.start = start }

    /// What a name is made from.
    public struct Facts: Sendable, Equatable {
        /// The original's name without its extension.
        public var name: String
        /// "Copy 1" for a virtual copy.
        public var copy = ""
        public var date: Date?
        public var rating = 0
        public var folder = ""
        /// The exported file's size in pixels.
        public var size: CGSize = .zero
        /// Which photo of the export it is (0, 1…), and how many there are.
        public var index = 0, total = 1
        public init(name: String, copy: String = "", date: Date? = nil, rating: Int = 0, folder: String = "", size: CGSize = .zero, index: Int = 0, total: Int = 1) {
            self.name = name; self.copy = copy; self.date = date; self.rating = rating; self.folder = folder; self.size = size; self.index = index; self.total = total
        }
    }

    public enum Token: String, CaseIterable, Sendable {
        case name, number, seq, total, date, text, copy, width, height, size, rating, folder
        public var label: String {
            switch self {
            case .name: "Original Name"
            case .number: "Original File Number"
            case .seq: "Sequence #"
            case .total: "Total #"
            case .date: "Capture Date"
            case .text: "Custom Text"
            case .copy: "Copy Name"
            case .width: "Width"
            case .height: "Height"
            case .size: "Dimensions"
            case .rating: "Rating"
            case .folder: "Folder Name"
            }
        }
    }

    enum Piece: Equatable { case literal(String), token(Token, String?) }

    public struct BadPattern: LocalizedError, Equatable { public let errorDescription: String? }

    static func pieces(_ pattern: String) throws -> [Piece] {
        var out: [Piece] = [], literal = "", rest = Substring(pattern)
        while let c = rest.first {
            guard c == "{" else {
                if c == "}" { throw BadPattern(errorDescription: "“\(pattern)” has a } without a {.") }
                literal.append(c); rest = rest.dropFirst(); continue
            }
            guard let end = rest.firstIndex(of: "}") else { throw BadPattern(errorDescription: "“\(pattern)” has a { without a }.") }
            let inside = rest[rest.index(after: rest.startIndex)..<end].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let t = Token(rawValue: inside.first?.lowercased() ?? "") else {
                throw BadPattern(errorDescription: "There's no {\(inside.first ?? "")}. The tokens are \(Token.allCases.map { "{\($0.rawValue)}" }.joined(separator: ", ")).")
            }
            let option = inside.count > 1 ? inside[1] : nil
            if t == .seq, let o = option, !(Int(o).map((1...6).contains) ?? false) { throw BadPattern(errorDescription: "{seq:\(o)}: the digits are 1 to 6, as {seq:3} for 001.") }
            if t != .seq, t != .date, option != nil { throw BadPattern(errorDescription: "{\(t.rawValue)} takes nothing after a colon.") }
            if !literal.isEmpty { out.append(.literal(literal)); literal = "" }
            out.append(.token(t, option))
            rest = rest[rest.index(after: end)...]
        }
        if !literal.isEmpty { out.append(.literal(literal)) }
        return out
    }

    /// Why it can't be used, if it can't.
    public var problem: String? {
        do {
            let p = try Self.pieces(pattern)
            if p.isEmpty { return "The template is empty." }
            if case .literal = p[0], p.count == 1 { return "Every photo would get the same name. Add a token." }
            return nil
        } catch { return error.localizedDescription }
    }

    private var tokens: Set<Token> { Set(((try? Self.pieces(pattern)) ?? []).compactMap { if case .token(let t, _) = $0 { t } else { nil } }) }
    /// The size of the finished file is in the name, so it's known only once that's made.
    public var needsSize: Bool { !tokens.isDisjoint(with: [.width, .height, .size]) }
    public var needsDate: Bool { tokens.contains(.date) }
    public var needsRating: Bool { tokens.contains(.rating) }
    public var usesText: Bool { tokens.contains(.text) }
    public var usesSequence: Bool { tokens.contains(.seq) }
    /// A virtual copy's name says so by itself unless {copy} does.
    var saysCopy: Bool { tokens.contains(.copy) }

    /// The file's name without its extension. A token with nothing to say takes the dash or space before it along.
    public func render(_ f: Facts) -> String {
        guard let p = try? Self.pieces(pattern) else { return Self.clean(f.name) }
        var out = "", skipLead = false
        let separators = CharacterSet(charactersIn: " -_.,")
        for piece in p {
            switch piece {
            case .literal(let s):
                out += skipLead ? String(s.drop { $0.unicodeScalars.allSatisfy(separators.contains) }) : s
                skipLead = false
            case .token(let t, let option):
                let v = value(t, option, f)
                if v.isEmpty {
                    if out.isEmpty { skipLead = true }
                    while let l = out.unicodeScalars.last, separators.contains(l) { out.unicodeScalars.removeLast() }
                } else { out += v; skipLead = false }
            }
        }
        let c = Self.clean(out)
        return c.isEmpty ? Self.clean(f.name) : c
    }

    private func value(_ t: Token, _ option: String?, _ f: Facts) -> String {
        switch t {
        case .name: return f.name
        case .number: return String(f.name.reversed().prefix { $0.isASCII && $0.isNumber }.reversed())
        case .seq:
            let n = String(start + f.index)
            return String(repeating: "0", count: max(0, (option.flatMap(Int.init) ?? 1) - n.count)) + n
        case .total: return String(f.total)
        case .date:
            guard let d = f.date else { return "" }
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = option ?? "yyyyMMdd"
            return df.string(from: d)
        case .text: return text
        case .copy: return f.copy
        case .width: return String(Int(f.size.width))
        case .height: return String(Int(f.size.height))
        case .size: return "\(Int(f.size.width))x\(Int(f.size.height))"
        case .rating: return String(f.rating)
        case .folder: return f.folder
        }
    }

    /// A name a file can have: no / or :, no dot in front, short enough to number and add an extension.
    static func clean(_ s: String) -> String {
        var t = String(String.UnicodeScalarView(s.unicodeScalars.map { "/:\\".unicodeScalars.contains($0) || CharacterSet.controlCharacters.contains($0) ? "-" : $0 }))
            .trimmingCharacters(in: .whitespaces)
        while t.hasPrefix(".") { t.removeFirst() }
        while t.utf8.count > 230 { t.removeLast() }
        return t
    }

    /// The templates in the File Naming menu.
    public static let builtIns: [(name: String, pattern: String)] = [
        ("Filename", "{name}"),
        ("Filename - Sequence", "{name}-{seq}"),
        ("Custom Name - Sequence", "{text}-{seq}"),
        ("Custom Name (x of y)", "{text} ({seq} of {total})"),
        ("Custom Name - Original File Number", "{text}-{number}"),
        ("Date - Filename", "{date}-{name}"),
        ("Filename - Dimensions", "{name}-{size}"),
    ]
}
