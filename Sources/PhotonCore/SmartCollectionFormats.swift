import Foundation

// Smart collection rules in and out: Photon's JSON (Codable), a compact one-line syntax for the
// command line, and Lightroom Classic's .lrsmcol (Export / Import Smart Collection Settings…),
// a Lua table.

public enum SmartFormatError: Error, LocalizedError, Equatable {
    case syntax(String)

    public var errorDescription: String? {
        switch self { case .syntax(let s): s }
    }
}

// MARK: - Compact syntax

/// One line of rules, `;` between them, nested groups as `any( … )`, `all( … )` or `none( … )`:
///
///     rating >= 4; label is red; keywords contains "beach sea"; capture inLast 2 weeks
///     flag is flagged; any(camera contains sony; lens contains 35mm); edited today
///
/// A rule is a field (its name: rating, pickFlag/flag, labelColor/label, keywords, captureDate/capture,
/// editDate/edited, folder, fileName…), an operator (is =, isNot !=, > < >= <=, range, contains,
/// containsAll, words, !contains, startsWith, endsWith, empty, notEmpty, true, false, after,
/// before, inLast, notInLast, today) and its values: two for `range` (or `a..b`), a number and a
/// unit (hours, days, weeks, months, years) for `inLast`. Values with spaces go in quotes.
public enum SmartRuleSyntax {
    public static func parse(_ text: String, match: SmartMatch = .all) throws -> SmartRuleGroup {
        var tokens = try tokenize(text)[...]
        let items = try list(&tokens)
        if let t = tokens.first { throw SmartFormatError.syntax("Unexpected “\(t)”.") }
        return SmartRuleGroup(match: match, items)
    }

    private static func tokenize(_ s: String) throws -> [String] {
        var out: [String] = [], cur = ""
        var quote: Character?
        func flush() { if !cur.isEmpty { out.append(cur); cur = "" } }
        for ch in s {
            if let q = quote {
                if ch == q { out.append("\u{1}" + cur); cur = ""; quote = nil } else { cur.append(ch) }
                continue
            }
            if ch == "\"" || ch == "'" || ch == "“" || ch == "”" { flush(); quote = ch == "“" ? "”" : ch; continue }
            if ch == ";" || ch == "(" || ch == ")" || ch == "\n" { flush(); out.append(ch == "\n" ? ";" : String(ch)); continue }
            if ch.isWhitespace { flush(); continue }
            cur.append(ch)
        }
        if quote != nil { throw SmartFormatError.syntax("A quote isn't closed.") }
        flush()
        return out
    }

    private static func list(_ t: inout ArraySlice<String>) throws -> [SmartRuleItem] {
        var items: [SmartRuleItem] = []
        while let first = t.first, first != ")" {
            if first == ";" { t.removeFirst(); continue }
            if let m = SmartMatch(rawValue: first.lowercased()), t.dropFirst().first == "(" {
                t.removeFirst(2)
                let inner = try list(&t)
                guard t.first == ")" else { throw SmartFormatError.syntax("A “\(m.rawValue)(” isn't closed.") }
                t.removeFirst()
                items.append(.group(SmartRuleGroup(match: m, inner)))
                continue
            }
            var words: [String] = []
            while let w = t.first, w != ";", w != ")", w != "(" { words.append(w); t.removeFirst() }
            items.append(.rule(try rule(words)))
        }
        return items
    }

    static let fieldAliases: [String: SmartField] = [
        "flag": .pickFlag, "pick": .pickFlag, "label": .labelColor, "color": .labelColor, "capture": .captureDate,
        "captured": .captureDate, "edited": .editDate, "edit": .editDate, "ext": .fileExtension, "extension": .fileExtension,
        "type": .fileType, "filetype": .fileType, "text": .anyText, "searchable": .anyText, "gps": .hasGPS, "adjusted": .hasAdjustments,
        "adjustments": .hasAdjustments, "keyword": .keywords, "name": .fileName, "filename": .fileName, "copy": .copyName,
        "isospeedrating": .iso, "shutter": .shutterSpeed, "fnumber": .aperture, "focal": .focalLength, "stacked": .stack,
    ]

    public static func field(_ s: String) -> SmartField? {
        let k = s.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
        return SmartField.allCases.first { $0.rawValue.lowercased() == k || $0.label.lowercased().replacingOccurrences(of: " ", with: "") == k }
            ?? fieldAliases[k]
    }

    static func op(_ s: String, field: SmartField) -> SmartOperator? {
        let date = field.kind == .date
        switch s.lowercased() {
        case "is", "=", "==": return .is
        case "isnot", "!=", "<>", "not": return .isNot
        case ">": return date ? .isAfter : .greaterThan
        case "<": return date ? .isBefore : .lessThan
        case ">=", "≥", "atleast": return .atLeast
        case "<=", "≤", "atmost": return .atMost
        case "range", "inrange", "between": return .inRange
        case "contains", "has": return .contains
        case "containsall", "all": return .containsAll
        case "words", "containswords": return .containsWords
        case "!contains", "doesnotcontain", "notcontains", "lacks": return .doesNotContain
        case "startswith", "starts": return .startsWith
        case "endswith", "ends": return .endsWith
        case "empty", "isempty", "areempty": return .isEmpty
        case "notempty", "isnotempty", "arenotempty": return .isNotEmpty
        case "true", "istrue", "yes": return .isTrue
        case "false", "isfalse", "no": return .isFalse
        case "after", "isafter": return .isAfter
        case "before", "isbefore": return .isBefore
        case "inlast", "last", "within": return .inLast
        case "notinlast", "notlast": return .notInLast
        case "today", "istoday": return .isToday
        case "greaterthan": return date ? .isAfter : .greaterThan
        case "lessthan": return date ? .isBefore : .lessThan
        default: return SmartOperator(rawValue: s)
        }
    }

    private static func rule(_ words: [String]) throws -> SmartRule {
        let w = words.map { $0.hasPrefix("\u{1}") ? String($0.dropFirst()) : $0 }
        guard let fname = w.first else { throw SmartFormatError.syntax("An empty rule.") }
        guard let f = field(fname) else {
            throw SmartFormatError.syntax("No field “\(fname)”. Fields: \(SmartField.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        guard w.count >= 2 else {
            // "edited today", a bare bool field ("cropped") means true
            if f.kind == .bool { return SmartRule(f, .isTrue) }
            throw SmartFormatError.syntax("“\(fname)” needs an operator.")
        }
        guard let o = op(w[1], field: f) else { throw SmartFormatError.syntax("No operator “\(w[1])” for \(f.label).") }
        guard f.operators.contains(o) else {
            throw SmartFormatError.syntax("\(f.label) takes \(f.operators.map { $0.label(for: f) }.joined(separator: ", ")), not “\(o.label(for: f))”.")
        }
        var vals = Array(w.dropFirst(2))
        var r = SmartRule(f, o)
        if o == .inRange, vals.count == 1, let dots = vals[0].range(of: "..") {
            vals = [String(vals[0][..<dots.lowerBound]), String(vals[0][dots.upperBound...])]
        }
        if o == .inLast || o == .notInLast {
            guard let n = vals.first else { throw SmartFormatError.syntax("“in the last” needs a number.") }
            var num = n, unitText = vals.dropFirst().first
            if unitText == nil, let i = n.firstIndex(where: { $0.isLetter }) { num = String(n[..<i]); unitText = String(n[i...]) }
            guard Int(num) != nil else { throw SmartFormatError.syntax("“\(num)” isn't a number of days, weeks…") }
            r.value = num
            if let u = unitText {
                let k = u.lowercased()
                guard let unit = SmartDateUnit.allCases.first(where: { $0.rawValue == k || $0.rawValue.dropLast() == k || String($0.rawValue.prefix(1)) == k }) else {
                    throw SmartFormatError.syntax("No unit “\(u)” (hours, days, weeks, months, years).")
                }
                r.unit = unit
            }
            return r
        }
        guard vals.count >= o.valueCount else { throw SmartFormatError.syntax("\(f.label) \(o.label(for: f)) needs \(o.valueCount == 2 ? "two values" : "a value").") }
        let joined = o.valueCount == 1 ? vals.joined(separator: " ") : vals.first ?? ""
        r.value = try value(joined, field: f)
        if o.valueCount == 2 { r.value2 = try value(vals[1], field: f) }
        return r
    }

    private static func value(_ v: String, field f: SmartField) throws -> String {
        guard f.kind == .choice else { return v }
        if let c = f.choices.first(where: { $0.value.lowercased() == v.lowercased() || $0.title.lowercased() == v.lowercased() }) { return c.value }
        switch (f, v.lowercased()) {
        case (.pickFlag, "pick"), (.pickFlag, "picked"): return "flagged"
        case (.pickFlag, "reject"): return "rejected"
        case (.treatment, "bw"), (.treatment, "b&w"), (.treatment, "monochrome"): return "blackAndWhite"
        default: break
        }
        throw SmartFormatError.syntax("\(f.label) is one of \(f.choices.map(\.value).joined(separator: ", ")), not “\(v)”.")
    }

    /// The rules in this syntax (`parse` reads it back the same).
    public static func format(_ g: SmartRuleGroup) -> String {
        g.items.map { item -> String in
            switch item {
            case .group(let inner): "\(inner.match.rawValue)(\(format(inner)))"
            case .rule(let r): format(r)
            }
        }.joined(separator: "; ")
    }

    static func format(_ r: SmartRule) -> String {
        func q(_ s: String) -> String { s.isEmpty || s.contains(where: { $0.isWhitespace || ";()\"'".contains($0) }) ? "\"\(s)\"" : s }
        var s = "\(r.field.rawValue) \(r.op.rawValue)"
        switch r.op {
        case .inLast, .notInLast: s += " \(q(r.value)) \(r.unit.rawValue)"
        case .inRange: s += " \(q(r.value)) \(q(r.value2))"
        default: if r.op.valueCount == 1 { s += " " + q(r.value) }
        }
        return s
    }
}

// MARK: - Lightroom's .lrsmcol

/// A Lua value as a .lrsmcol holds it.
public indirect enum LuaValue: Equatable, Sendable {
    case string(String), number(Double), bool(Bool), null
    case table(array: [LuaValue], fields: [String: LuaValue])

    var string: String? {
        switch self {
        case .string(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): b ? "true" : "false"
        default: nil
        }
    }
    subscript(_ k: String) -> LuaValue? { if case .table(_, let f) = self { return f[k] }; return nil }
    var array: [LuaValue] { if case .table(let a, _) = self { return a }; return [] }
}

/// Reads and writes the Lua table Lightroom Classic exports a smart collection's settings as.
/// Mapped from Lightroom's criteria names; criteria Photon has no data for are reported, not kept.
public enum LightroomSmartCollection {
    /// What an import read: the name, the rules, and the rules left out.
    public struct Imported: Sendable, Equatable {
        public var name: String
        public var rules: SmartRuleGroup
        public var skipped: [String]
        public init(name: String, rules: SmartRuleGroup, skipped: [String]) { self.name = name; self.rules = rules; self.skipped = skipped }
    }

    // Lightroom's criteria ↔ Photon's fields
    static let criteria: [String: SmartField] = [
        "rating": .rating, "pick": .pickFlag, "labelColor": .labelColor, "labelText": .labelText,
        "collection": .collection, "folder": .folder, "filename": .fileName, "copyname": .copyName,
        "extension": .fileExtension, "fileExtension": .fileExtension, "fileFormat": .fileType,
        "captureTime": .captureDate, "touchTime": .editDate, "camera": .camera, "lens": .lens,
        "focalLength": .focalLength, "shutterSpeed": .shutterSpeed, "aperture": .aperture,
        "isoSpeedRating": .iso, "flashFired": .flash, "hasGPSData": .hasGPS, "gps": .hasGPS, "keywords": .keywords,
        "all": .anyText, "allText": .anyText, "anySearchableText": .anyText,
        "hasAdjustments": .hasAdjustments, "treatment": .treatment, "cropped": .cropped, "aspectRatio": .aspectRatio,
        "width": .width, "height": .height, "longEdge": .longEdge, "shortEdge": .shortEdge, "photonStack": .stack,
    ]
    static let exportName: [SmartField: String] = [
        .rating: "rating", .pickFlag: "pick", .labelColor: "labelColor", .labelText: "labelText", .collection: "collection",
        .folder: "folder", .fileName: "filename", .copyName: "copyname", .fileExtension: "extension", .fileType: "fileFormat",
        .captureDate: "captureTime", .editDate: "touchTime", .camera: "camera", .lens: "lens", .focalLength: "focalLength",
        .shutterSpeed: "shutterSpeed", .aperture: "aperture", .iso: "isoSpeedRating", .flash: "flashFired", .hasGPS: "hasGPSData",
        .keywords: "keywords", .anyText: "all", .hasAdjustments: "hasAdjustments", .treatment: "treatment", .cropped: "cropped",
        .aspectRatio: "aspectRatio", .width: "width", .height: "height", .longEdge: "longEdge", .shortEdge: "shortEdge", .stack: "photonStack",
    ]
    static let combine: [String: SmartMatch] = ["intersect": .all, "union": .any, "exclude": .none]
    static let fileFormats: [String: String] = ["RAW": "raw", "DNG": "dng", "JPG": "jpeg", "JPEG": "jpeg", "TIFF": "tiff",
                                               "PSD": "psd", "PNG": "png", "HEIC": "heif", "HEIF": "heif"]

    /// Reads a .lrsmcol (or a bare Lua table).
    public static func read(_ text: String) throws -> Imported {
        try StackRoom.with(StackRoom.document) { try parsed(text) }           // tables in tables, 100 deep
    }

    private static func parsed(_ text: String) throws -> Imported {
        var p = LuaParser(text)
        let root = try p.document()
        let value = root["value"] ?? root
        let name = root["title"]?.string ?? root["internalName"]?.string ?? "Imported Smart Collection"
        var skipped: [String] = []
        let g = group(value, skipped: &skipped)
        return Imported(name: name, rules: g, skipped: skipped)
    }

    private static func group(_ t: LuaValue, skipped: inout [String]) -> SmartRuleGroup {
        let match = t["combine"]?.string.flatMap { combine[$0] } ?? .all
        var items: [SmartRuleItem] = []
        for e in t.array {
            if e["combine"] != nil || (e["criteria"] == nil && !e.array.isEmpty) {
                items.append(.group(group(e, skipped: &skipped)))
            } else if let r = rule(e) {
                items.append(.rule(r))
            } else {
                skipped.append([e["criteria"]?.string, e["operation"]?.string, e["value"]?.string].compactMap { $0 }.joined(separator: " "))
            }
        }
        return SmartRuleGroup(match: match, items)
    }

    private static func rule(_ e: LuaValue) -> SmartRule? {
        guard let c = e["criteria"]?.string, let f = criteria[c], let opText = e["operation"]?.string else { return nil }
        let v = e["value"]?.string ?? "", v2 = e["value2"]?.string ?? ""
        let date = f.kind == .date
        var r = SmartRule(f, .is, v, v2)
        switch opText {
        case "==": r.op = .is
        case "!=": r.op = .isNot
        case ">": r.op = date ? .isAfter : .greaterThan
        case "<": r.op = date ? .isBefore : .lessThan
        case ">=": r.op = .atLeast
        case "<=": r.op = .atMost
        case "in": r.op = .inRange
        case "any": r.op = .contains
        case "all": r.op = .containsAll
        case "words": r.op = .containsWords
        case "noneOf": r.op = .doesNotContain
        case "beginsWith": r.op = .startsWith
        case "endsWith": r.op = .endsWith
        case "empty": r.op = .isEmpty
        case "notEmpty": r.op = .isNotEmpty
        case "inLast", "notInLast":
            r.op = opText == "inLast" ? .inLast : .notInLast
            r.unit = (e["_units"]?.string ?? e["value_units"]?.string ?? e["units"]?.string).flatMap { SmartDateUnit(rawValue: $0) } ?? .days
        case "today": r.op = .isToday
        case "isTrue": r.op = .isTrue
        case "isFalse": r.op = .isFalse
        default: return nil
        }
        // values in Lightroom's spelling
        switch f {
        case .pickFlag:
            r.value = ["1": "flagged", "0": "unflagged", "-1": "rejected"][v] ?? v
        case .fileType:
            r.value = fileFormats[v.uppercased()] ?? v.lowercased()
        case .treatment:
            r.value = v == "grayscale" ? "blackAndWhite" : "color"
        case .labelColor:
            // a catalog has the label's number
            r.value = v.lowercased() == "custom" ? "none" : ["0": "none", "1": "red", "2": "yellow", "3": "green", "4": "blue", "5": "purple"][v] ?? v.lowercased()
        case .flash:
            r.op = opText == "!=" ? .isNot : .is
            r.value = v == "true" || v == "1" ? "fired" : "notFired"
        default: break
        }
        if f.kind == .bool, r.op == .is || r.op == .isNot {
            let yes = v == "true" || v == "1"
            r.op = yes == (r.op == .is) ? .isTrue : .isFalse
            r.value = ""
        }
        guard f.operators.contains(r.op) else { return nil }
        return r
    }

    /// The settings as Lightroom exports them.
    public static func write(name: String, rules: SmartRuleGroup, id: UUID = UUID()) -> String {
        func str(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n") + "\""
        }
        func val(_ f: SmartField, _ v: String) -> String {
            switch f {
            case .rating, .focalLength, .aperture, .iso, .width, .height, .longEdge, .shortEdge:
                return SmartRule.parseNumber(v).map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? str(v)
            case .shutterSpeed: return SmartRule.parseNumber(v).map { String($0) } ?? str(v)
            case .pickFlag: return ["flagged": "1", "unflagged": "0", "rejected": "-1"][v] ?? "0"
            case .fileType: return str(fileFormats.first { $0.value == v && $0.key != "JPEG" && $0.key != "HEIF" }?.key ?? v.uppercased())
            case .treatment: return str(v == "blackAndWhite" ? "grayscale" : "color")
            default: return str(v)
            }
        }
        func rule(_ r: SmartRule, _ ind: String) -> String {
            var op: String, value = val(r.field, r.value), extra = ""
            switch r.op {
            case .is: op = "=="
            case .isNot: op = "!="
            case .greaterThan, .isAfter: op = ">"
            case .lessThan, .isBefore: op = "<"
            case .atLeast: op = ">="
            case .atMost: op = "<="
            case .inRange: op = "in"; extra = "\(ind)\tvalue2 = \(val(r.field, r.value2)),\n"
            case .contains: op = "any"
            case .containsAll: op = "all"
            case .containsWords: op = "words"
            case .doesNotContain: op = "noneOf"
            case .startsWith: op = "beginsWith"
            case .endsWith: op = "endsWith"
            case .isEmpty: op = "empty"; value = "\"\""
            case .isNotEmpty: op = "notEmpty"; value = "\"\""
            case .isTrue: op = "=="; value = "true"
            case .isFalse: op = "=="; value = "false"
            case .inLast, .notInLast:
                op = r.op == .inLast ? "inLast" : "notInLast"
                value = Int(r.value).map(String.init) ?? "1"
                extra = "\(ind)\t_units = \(str(r.unit.rawValue)),\n"
            case .isToday: op = "today"; value = "\"\""
            }
            if r.field == .flash { op = r.op == .isNot ? "!=" : "=="; value = r.value == "fired" ? "true" : "false" }
            if extra.isEmpty, r.op != .inRange { extra = "\(ind)\tvalue2 = \"\",\n" }
            return "\(ind){\n\(ind)\tcriteria = \(str(exportName[r.field] ?? r.field.rawValue)),\n\(ind)\toperation = \(str(op)),\n\(ind)\tvalue = \(value),\n\(extra)\(ind)},\n"
        }
        func group(_ g: SmartRuleGroup, _ ind: String) -> String {
            var s = ""
            for item in g.items {
                switch item {
                case .rule(let r): s += rule(r, ind)
                case .group(let inner): s += "\(ind){\n" + group(inner, ind + "\t") + "\(ind)},\n"
                }
            }
            let c = combine.first { $0.value == g.match }?.key ?? "intersect"
            return s + "\(ind)combine = \(str(c)),\n"
        }
        return """
        s = {
        \tid = \(str(id.uuidString)),
        \tinternalName = \(str(name)),
        \ttitle = \(str(name)),
        \ttype = "LibrarySmartCollection",
        \tvalue = {
        \(group(rules, "\t\t"))\t},
        \tversion = 0,
        }

        """
    }
}

/// A small Lua table reader: tables, strings (quoted and [[long]]), numbers, booleans, nil, comments.
struct LuaParser {
    private let s: [Character]
    private var i = 0
    init(_ text: String) { s = Array(text) }

    mutating func document() throws -> LuaValue {
        skip()
        // `s = { … }` or `return { … }`
        if let j = s[i...].firstIndex(of: "{") {
            let head = String(s[i..<j]).trimmingCharacters(in: .whitespacesAndNewlines)
            if head.isEmpty || head.hasSuffix("=") || head == "return" { i = j }
        }
        let v = try value()
        return v
    }

    private func err(_ m: String) -> SmartFormatError { .syntax("Not a Lightroom smart collection file: \(m).") }

    private mutating func skip() {
        while i < s.count {
            if s[i].isWhitespace { i += 1; continue }
            if s[i] == "-", i + 1 < s.count, s[i + 1] == "-" {
                if i + 3 < s.count, s[i + 2] == "[", s[i + 3] == "[" {
                    i += 4
                    while i + 1 < s.count, !(s[i] == "]" && s[i + 1] == "]") { i += 1 }
                    i = min(i + 2, s.count)
                } else {
                    while i < s.count, s[i] != "\n" { i += 1 }
                }
                continue
            }
            break
        }
    }

    private mutating func value() throws -> LuaValue {
        skip()
        guard i < s.count else { throw err("it ends early") }
        let c = s[i]
        if c == "{" { return try table() }
        if c == "\"" || c == "'" { return .string(try quoted()) }
        if c == "[", i + 1 < s.count, s[i + 1] == "[" { return .string(longString()) }
        if c == "-" || c == "." || c.isNumber {
            let start = i
            i += 1
            while i < s.count, s[i].isNumber || ".eExX+-abcdefABCDEF".contains(s[i]) { i += 1 }
            let t = String(s[start..<i])
            if let n = Double(t) { return .number(n) }
            if t.lowercased().hasPrefix("0x"), let n = Int(t.dropFirst(2), radix: 16) { return .number(Double(n)) }
            throw err("“\(t)” isn't a number")
        }
        let w = word()
        switch w {
        case "true": return .bool(true)
        case "false": return .bool(false)
        case "nil": return .null
        default: throw err("unexpected “\(w.isEmpty ? String(c) : w)”")
        }
    }

    private mutating func word() -> String {
        let start = i
        while i < s.count, s[i].isLetter || s[i].isNumber || s[i] == "_" { i += 1 }
        return String(s[start..<i])
    }

    private mutating func quoted() throws -> String {
        let q = s[i]; i += 1
        var out = ""
        while i < s.count, s[i] != q {
            if s[i] == "\\", i + 1 < s.count {
                i += 1
                switch s[i] {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                default: out.append(s[i])
                }
            } else { out.append(s[i]) }
            i += 1
        }
        guard i < s.count else { throw err("a string isn't closed") }
        i += 1
        return out
    }

    private mutating func longString() -> String {
        i += 2
        let start = i
        while i + 1 < s.count, !(s[i] == "]" && s[i + 1] == "]") { i += 1 }
        let out = String(s[start..<min(i, s.count)])
        i += 2
        return out
    }

    /// Tables inside tables (each takes stack; Lightroom nests a few).
    private var depth = 0

    private mutating func table() throws -> LuaValue {
        depth += 1
        defer { depth -= 1 }
        guard depth <= 100 else { throw err("its tables are nested too deep") }
        i += 1
        var arr: [LuaValue] = [], fields: [String: LuaValue] = [:]
        while true {
            skip()
            guard i < s.count else { throw err("a table isn't closed") }
            if s[i] == "}" { i += 1; break }
            if s[i] == "[", i + 1 < s.count, s[i + 1] != "[" {
                i += 1
                let k = try value()
                skip()
                guard i < s.count, s[i] == "]" else { throw err("a [key] isn't closed") }
                i += 1; skip()
                guard i < s.count, s[i] == "=" else { throw err("“=” missing") }
                i += 1
                fields[k.string ?? ""] = try value()
            } else if s[i].isLetter || s[i] == "_" {
                let save = i
                let w = word()
                skip()
                if i < s.count, s[i] == "=", !(i + 1 < s.count && s[i + 1] == "=") {
                    i += 1
                    fields[w] = try value()
                } else {
                    i = save
                    arr.append(try value())
                }
            } else {
                arr.append(try value())
            }
            skip()
            if i < s.count, s[i] == "," || s[i] == ";" { i += 1 }
        }
        return .table(array: arr, fields: fields)
    }
}
