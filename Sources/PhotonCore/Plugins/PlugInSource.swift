import Foundation

// The language of a Photon plug-in's filter, and the check it has to pass before anything compiles it.
//
// It's Metal with nearly everything left out. Metal compiled at run time takes `while (true)`, and a pointer
// made from a number (both tried on macOS 27.2): a plug-in could hang the graphics card or read another
// layer's memory. So a source may only use the names listed here and the ones it declares itself: numbers,
// colours, arithmetic, `if`, and `for` loops whose count is written down. There are no pointers, arrays,
// textures, includes, types of its own, or ways to call anything else. What's left always ends, its cost
// per pixel is known before it runs, and the only thing it can read is the layer it's given.
//
//     float grey(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }
//
//     float4 filter() {
//         float4 c = pixel(0, 0);                    // this pixel: red, green, blue 0–1, and its opacity
//         return float4(mix(c.rgb, float3(grey(c.rgb)), amount / 100), c.a);
//     }

public struct PlugInSourceError: Error, LocalizedError, Equatable {
    public var line: Int
    public var why: String
    public var errorDescription: String? { "Line \(line): \(why)" }
}

/// A checked source: what it costs, and the Metal made from it.
public struct PlugInSource: Sendable, Equatable {
    /// Pixels of the layer it reads for each pixel it makes, at most.
    public private(set) var samples = 0
    /// How much it works out for each pixel (names, numbers and signs it goes through), at most.
    public private(set) var work = 0
    let metal: String

    public static let maxBytes = 32_768
    public static let maxSamples = 1024
    public static let maxWork = 200_000

    static let types: Set<String> = ["float", "float2", "float3", "float4", "int", "int2", "int3", "int4", "uint", "uint2", "uint3", "uint4", "bool", "bool2", "bool3", "bool4",
                                     "float2x2", "float3x3", "float4x4"]
    static let functions: Set<String> = ["abs", "min", "max", "clamp", "saturate", "mix", "step", "smoothstep", "sign", "floor", "ceil", "round", "rint", "trunc", "fract", "fmod",
                                         "sin", "cos", "tan", "asin", "acos", "atan", "atan2", "sinh", "cosh", "tanh", "exp", "exp2", "log", "log2", "log10", "pow", "powr", "sqrt", "rsqrt",
                                         "dot", "cross", "length", "distance", "normalize", "reflect", "select", "any", "all"]
    /// Only in `filter()`.
    static let given: Set<String> = ["pixel", "position", "size"]
    static let words: Set<String> = ["const", "if", "else", "for", "return", "break", "continue", "true", "false", "filter", "noise"]
    /// A setting's or a variable's name that would clash with these.
    public static func isTaken(_ n: String) -> Bool { types.contains(n) || functions.contains(n) || given.contains(n) || words.contains(n) || n.hasPrefix("photon") || reserved.contains(n) }
    /// Words of Metal and C++ that mean something else (they'd be refused as unknown names anyway; as a declared name they'd confuse the compiler).
    static let reserved: Set<String> = ["alignas", "alignof", "and", "as_type", "asm", "auto", "case", "catch", "char", "class", "constant", "constexpr", "decltype", "default", "delete", "device", "do",
                                        "double", "enum", "explicit", "extern", "fragment", "friend", "goto", "half", "inline", "kernel", "long", "metal", "namespace", "new", "not", "nullptr", "object_data",
                                        "operator", "or", "private", "protected", "public", "ray_data", "register", "reinterpret_cast", "restrict", "sampler", "short", "signed", "sizeof", "static", "static_cast",
                                        "struct", "switch", "template", "this", "thread", "threadgroup", "throw", "try", "typedef", "typename", "union", "unsigned", "using", "vertex", "virtual", "visible",
                                        "void", "volatile", "while", "xor"]

    /// `settings`: the manifest's parameters, which `filter()` sees under their keys.
    public init(_ text: String, settings: [SmartFilterParam]) throws {
        guard text.utf8.count <= Self.maxBytes else { throw PlugInSourceError(line: 1, why: "the source is over \(Self.maxBytes / 1024) KB.") }
        var p = Parser(tokens: try Self.tokens(text), settings: Set(settings.map(\.key)))
        try p.run()
        samples = p.samples; work = p.work
        guard samples <= Self.maxSamples else { throw PlugInSourceError(line: p.filterLine, why: "filter() reads \(samples) pixels for each one it makes; the most is \(Self.maxSamples).") }
        guard work <= Self.maxWork else { throw PlugInSourceError(line: p.filterLine, why: "filter() is too much work for each pixel (\(work); the most is \(Self.maxWork)). Use fewer or shorter loops.") }
        metal = Self.metal(p.tokens, starts: p.starts, filterAt: p.filterAt, settings: settings)
    }

    // MARK: Tokens

    struct Token: Equatable { var text: String; var line: Int; var kind: Kind; enum Kind { case name, number, sign, end } }

    static func tokens(_ text: String) throws -> [Token] {
        var out: [Token] = [], line = 1
        let c = Array(text.utf8)
        var i = 0
        func at(_ k: Int) -> UInt8 { k < c.count ? c[k] : 0 }
        func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
        func isLetter(_ b: UInt8) -> Bool { b >= 65 && b <= 90 || b >= 97 && b <= 122 || b == 95 }
        let signs = ["<<", ">>", "<=", ">=", "==", "!=", "&&", "||", "++", "--", "+=", "-=", "*=", "/=", "%="]
        while i < c.count {
            let b = c[i]
            if b == 10 { line += 1; i += 1; continue }
            if b == 32 || b == 9 || b == 13 { i += 1; continue }
            if b == 47, at(i + 1) == 47 { while i < c.count, c[i] != 10 { i += 1 }; continue }
            if b == 47, at(i + 1) == 42 {
                let from = line
                i += 2
                while i < c.count, !(c[i] == 42 && at(i + 1) == 47) { if c[i] == 10 { line += 1 }; i += 1 }
                guard i < c.count else { throw PlugInSourceError(line: from, why: "the comment that starts here never ends.") }
                i += 2; continue
            }
            if isLetter(b) {
                var j = i
                while j < c.count, isLetter(c[j]) || isDigit(c[j]) { j += 1 }
                let w = String(decoding: c[i..<j], as: UTF8.self)
                guard w.count <= 40 else { throw PlugInSourceError(line: line, why: "a name is over 40 letters.") }
                out.append(.init(text: w, line: line, kind: .name)); i = j; continue
            }
            if isDigit(b) || b == 46 && isDigit(at(i + 1)) {
                var j = i
                while j < c.count, isDigit(c[j]) { j += 1 }
                if at(j) == 46 { j += 1; while j < c.count, isDigit(c[j]) { j += 1 } }
                if at(j) == 101 || at(j) == 69 {
                    var k = j + 1
                    if at(k) == 43 || at(k) == 45 { k += 1 }
                    if isDigit(at(k)) { while isDigit(at(k)) { k += 1 }; j = k }
                }
                var n = String(decoding: c[i..<j], as: UTF8.self)
                if at(j) == 102 || at(j) == 117 { n += at(j) == 102 && !n.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }) ? ".0f" : String(UnicodeScalar(at(j))); j += 1 }
                guard !isLetter(at(j)), !isDigit(at(j)), at(j) != 46, n.count <= 24 else { throw PlugInSourceError(line: line, why: "“\(String(decoding: c[i..<min(j + 1, c.count)], as: UTF8.self))” isn't a number.") }
                out.append(.init(text: n, line: line, kind: .number)); i = j; continue
            }
            if let s = signs.first(where: { $0.utf8.elementsEqual(c[i..<min(i + 2, c.count)]) }) { out.append(.init(text: s, line: line, kind: .sign)); i += 2; continue }
            guard "+-*/%<>=!?:;,.(){}|^~".utf8.contains(b) else {
                let what: String = switch b {
                case 35: "“#” (includes and macros) can't be used in a plug-in."
                case 91, 93: "arrays and “[ ]” can't be used in a plug-in; use .x, .y, .z and .w."
                case 38: "“&” can't be used in a plug-in (there are no pointers or references); “&&” is and."
                case 34, 39: "text can't be used in a plug-in."
                default: b < 128 ? "“\(String(UnicodeScalar(b)))” can't be used in a plug-in." : "only plain letters can be used outside comments."
                }
                throw PlugInSourceError(line: line, why: what)
            }
            out.append(.init(text: String(UnicodeScalar(b)), line: line, kind: .sign)); i += 1
        }
        out.append(.init(text: "", line: line, kind: .end))
        return out
    }

    // MARK: The check

    private struct Parser {
        let tokens: [Token]
        let settings: Set<String>
        var i = 0, samples = 0, work = 0, filterAt = 0, filterLine = 1, starts: Set<Int> = []
        /// What each function made so far costs, and how many values it takes.
        var made: [String: (samples: Int, work: Int, takes: Int)] = [:]
        // the function being read
        var names: Set<String> = [], loops: [String] = [], inFilter = false, depth = 0

        init(tokens: [Token], settings: Set<String>) { self.tokens = tokens; self.settings = settings }

        var t: Token { tokens[min(i, tokens.count - 1)] }
        func ahead(_ n: Int) -> Token { tokens[min(i + n, tokens.count - 1)] }
        func fail(_ why: String, _ k: Token? = nil) -> PlugInSourceError { .init(line: (k ?? t).line, why: why) }
        mutating func take(_ s: String) throws { guard t.text == s, t.kind != .end else { throw fail("“\(s)” was expected\(t.kind == .end ? ", but the source ends here" : ", not “\(t.text)”").") }; i += 1 }

        /// Counts up without overflowing: the limits are far below.
        static func add(_ a: Int, _ b: Int, _ times: Int) -> Int { let (p, o) = b.multipliedReportingOverflow(by: times); return o ? Int.max / 4 : Swift.min(a + p, Int.max / 4) }

        mutating func declare(_ k: Token) throws {
            guard k.kind == .name else { throw fail("a name was expected, not “\(k.text)”.", k) }
            if PlugInSource.isTaken(k.text) || k.text.contains("__") { throw fail("“\(k.text)” can't be used as a name.", k) }
            if made[k.text] != nil { throw fail("“\(k.text)” is a function's name already.", k) }
            if inFilter, settings.contains(k.text) { throw fail("“\(k.text)” is the name of a setting.", k) }
            names.insert(k.text)
        }

        mutating func run() throws {
            while t.kind != .end {
                guard PlugInSource.types.contains(t.text) else { throw fail("only functions can stand here, and “\(t.text)” isn't a type.") }
                let returns = t; starts.insert(i); i += 1
                let name = t
                guard name.kind == .name else { throw fail("a function's name was expected, not “\(t.text)”.") }
                i += 1
                names = []; loops = []; samples = 0; work = 0; depth = 0
                inFilter = name.text == "filter"
                if inFilter {
                    guard returns.text == "float4", ahead(0).text == "(", ahead(1).text == ")" else { throw fail("filter is written “float4 filter()”; its settings come by their names.", name) }
                    guard made["filter"] == nil else { throw fail("there are two filter() functions.", name) }
                    filterAt = i - 2; filterLine = name.line
                } else if PlugInSource.isTaken(name.text) || name.text.contains("__") || settings.contains(name.text) || made[name.text] != nil {
                    throw fail("“\(name.text)” can't be used as a function's name.", name)
                }
                guard t.text == "(" else { throw fail("only functions can stand here; put “\(name.text)” inside one.", name) }
                i += 1
                var takes = 0
                while t.text != ")" {
                    if takes > 0 { try take(",") }
                    if t.text == "const" { i += 1 }
                    guard PlugInSource.types.contains(t.text) else { throw fail("“\(t.text)” isn't a type a function can take.") }
                    i += 1
                    try declare(t); i += 1; takes += 1
                    guard takes <= 16 else { throw fail("a function takes at most 16 values.") }
                }
                i += 1
                guard t.text == "{" else { throw fail("“{” was expected after \(name.text)(…).") }
                try statement(1)
                made[name.text] = (samples, work, takes)
            }
            guard made["filter"] != nil else { throw PlugInSourceError(line: 1, why: "there's no “float4 filter()”.") }
        }

        /// One statement, run `times` times for each pixel.
        mutating func statement(_ times: Int) throws {
            depth += 1; defer { depth -= 1 }
            guard depth <= 40 else { throw fail("the statements are nested too deep.") }
            work = Self.add(work, 1, times)
            switch t.text {
            case "{":
                i += 1
                while t.text != "}" { if t.kind == .end { throw fail("a “}” is missing.") }; try statement(times) }
                i += 1
            case ";": i += 1
            case "if":
                i += 1
                try take("("); try expression(times, until: ")"); try take(")")
                try statement(times)
                if t.text == "else" { i += 1; try statement(times) }
            case "for": try loop(times)
            case "else": throw fail("this “else” has no “if”.")
            case "break", "continue":
                if loops.isEmpty { throw fail("“\(t.text)” is only for loops.") }
                i += 1; try take(";")
            case "return": i += 1; try expression(times, until: ";"); try take(";")
            default:
                var j = 0
                if t.text == "const" { j = 1 }
                if PlugInSource.types.contains(ahead(j).text), ahead(j + 1).kind == .name {
                    i += j + 1
                    while true {
                        let k = t
                        i += 1
                        guard t.text == "=" else { throw fail("“\(k.text)” needs a value where it's made (“= …”).", k) }
                        i += 1
                        try expression(times, until: ",", or: ";")           // (its own name isn't known in its value yet)
                        try declare(k)
                        if t.text == "," { i += 1; continue }
                        break
                    }
                    try take(";")
                } else { try expression(times, until: ";"); try take(";") }
            }
        }

        /// `for (int i = 0; i < 9; i++)`: written-down numbers only, and the body leaves `i` alone.
        mutating func loop(_ times: Int) throws {
            let start = t
            let shape = "a loop is written “for (int i = 0; i < 9; i++)”, with whole numbers for where it starts, stops and steps."
            func whole(_ p: inout Parser) throws -> Int {
                var s = 1
                if p.t.text == "-" { s = -1; p.i += 1 }
                guard p.t.kind == .number, let n = Int(p.t.text), n <= 100_000 else { throw PlugInSourceError(line: p.t.line, why: shape) }
                p.i += 1
                return s * n
            }
            i += 1
            try take("(")
            guard t.text == "int" else { throw fail(shape) }
            i += 1
            let v = t
            try declare(v); i += 1
            if loops.contains(v.text) { throw fail("the loop inside another needs a name of its own, not “\(v.text)”.", v) }
            try take("=")
            let a = try whole(&self)
            try take(";")
            guard t.text == v.text else { throw fail(shape) }
            i += 1
            let test = t.text
            guard ["<", "<=", ">", ">="].contains(test) else { throw fail(shape) }
            i += 1
            let b = try whole(&self)
            try take(";")
            var by = 0
            if t.text == "++" || t.text == "--" { by = t.text == "++" ? 1 : -1; i += 1; guard t.text == v.text else { throw fail(shape) }; i += 1 }
            else {
                guard t.text == v.text else { throw fail(shape) }
                i += 1
                switch t.text {
                case "++": by = 1; i += 1
                case "--": by = -1; i += 1
                case "+=": i += 1; by = try whole(&self)
                case "-=": i += 1; by = -(try whole(&self))
                default: throw fail(shape)
                }
            }
            try take(")")
            let up = test == "<" || test == "<="
            let span = up ? b - a + (test == "<=" ? 1 : 0) : a - b + (test == ">=" ? 1 : 0)
            guard span <= 0 || by != 0 && (by > 0) == up else { throw fail("this loop never ends.", start) }
            let n = span <= 0 ? 0 : (span + abs(by) - 1) / abs(by)
            guard n <= 1024 else { throw fail("this loop goes round \(n) times; the most is 1024.", start) }
            loops.append(v.text)
            let from = i
            try statement(PlugInSource.Parser.add(0, n, times))
            for k in from..<i where tokens[k].text == v.text && tokens[k].kind == .name {
                let next = tokens[k + 1].text, before = tokens[k - 1].text
                if ["=", "+=", "-=", "*=", "/=", "%=", "++", "--"].contains(next) || ["++", "--"].contains(before) { throw fail("a loop's “\(v.text)” can't be changed inside it.", tokens[k]) }
            }
            loops.removeLast()
        }

        /// Everything up to a “,” or “;” or “)” of its own, each name known.
        mutating func expression(_ times: Int, until end: String, or other: String? = nil) throws {
            var open = 0
            let from = i
            while true {
                let k = t
                if k.kind == .end { throw fail("the source ends in the middle of a statement.") }
                if open == 0, k.text == end || k.text == other { break }
                work = Self.add(work, 1, times)
                switch k.kind {
                case .number, .end: i += 1
                case .sign:
                    if k.text == "(" { open += 1 } else if k.text == ")" { open -= 1; if open < 0 { throw fail("there's a “)” too many.") } }
                    if ["{", "}", ";"].contains(k.text) { throw fail("“\(k.text)” can't stand here.") }
                    guard open <= 64 else { throw fail("the brackets are nested too deep.") }
                    i += 1
                    if k.text == "." {
                        guard t.kind == .name, t.text.count <= 4, t.text.allSatisfy({ "xyzwrgba".contains($0) }) else { throw fail("after “.” come a colour's or a place's parts: .r .g .b .a or .x .y .z .w.") }
                        i += 1
                    }
                case .name: try name(k, times)
                }
            }
            if i == from, end != ";" { throw fail("something is missing before “\(t.text)”.") }
        }

        mutating func name(_ k: Token, _ times: Int) throws {
            i += 1
            let called = t.text == "("
            if names.contains(k.text) { return }
            if called {
                if PlugInSource.types.contains(k.text) || PlugInSource.functions.contains(k.text) || k.text == "noise" { return }
                if k.text == "pixel" {
                    guard inFilter else { throw fail("pixel() is only for filter(); give the function the colour.", k) }
                    samples = Self.add(samples, 1, times); return
                }
                if let f = made[k.text], k.text != "filter" {
                    samples = Self.add(samples, f.samples, times); work = Self.add(work, f.work, times); return
                }
            } else {
                if k.text == "true" || k.text == "false" { return }
                if k.text == "position" || k.text == "size" { if inFilter { return }; throw fail("“\(k.text)” is only for filter(); give the function its value.", k) }
                if settings.contains(k.text) { if inFilter { return }; throw fail("the setting “\(k.text)” is only for filter(); give the function its value.", k) }
            }
            if k.text == "while" || k.text == "do" { throw fail("“\(k.text)” isn't part of this language: a loop is a “for” with a fixed number of rounds.", k) }
            throw fail(called ? "there's no function “\(k.text)” (one of your own has to stand above where it's used)." : "“\(k.text)” isn't known here.", k)
        }
    }

    // MARK: Metal

    private static func type(_ p: SmartFilterParam) -> String { p.isToggle ? "bool" : p.choices.isEmpty ? "float" : "int" }

    /// The source between Photon's own code: the reading of pixels, and the result kept a colour.
    private static func metal(_ tokens: [Token], starts: Set<Int>, filterAt: Int, settings: [SmartFilterParam]) -> String {
        var body = "", line = 1, i = 0
        while i < tokens.count, tokens[i].kind != .end {
            while line < tokens[i].line { body += "\n"; line += 1 }
            if i == filterAt {
                body += "static float4 photonFilter(coreimage::sampler photonSource, float2 photonHere, float photonScale, float photonReach, float2 position, float2 size"
                    + settings.map { ", \(type($0)) \($0.key)" }.joined() + ")"
                i += 4; continue
            }
            // a function of its own is `static`, so it can't be mistaken for one of Metal's
            body += (starts.contains(i) ? "static " : "") + tokens[i].text + " "
            i += 1
        }
        let took = settings.indices.map { ", float photonS\($0)" }.joined()
        let given = settings.enumerated().map { $1.isToggle ? ", photonS\($0) > 0.5" : $1.choices.isEmpty ? ", photonS\($0)" : ", int(photonS\($0) + 0.5)" }.joined()
        return """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        static float4 photonPixel(coreimage::sampler s, float2 here, float scale, float reach, float2 d) {
            d = clamp(select(d, float2(0.0), isnan(d)), -reach, reach);
            float4 c = s.sample(s.transform(here + float2(d.x, -d.y) * scale));
            return c.a > 0.0 ? float4(c.rgb / c.a, c.a) : float4(0.0);
        }
        static float photonNoise(float2 p) {
            uint2 q = uint2(int2(clamp(floor(p), -1e6, 1e6)) + 1048576);
            uint h = q.x * 1597334677u ^ q.y * 3812015801u;
            h ^= h >> 15; h *= 2246822519u; h ^= h >> 13; h *= 3266489917u; h ^= h >> 16;
            return float(h >> 8) / 16777216.0;
        }
        #define pixel(...) photonPixel(photonSource, photonHere, photonScale, photonReach, float2(__VA_ARGS__))
        #define noise(...) photonNoise(float2(__VA_ARGS__))
        #line 1 "filter"
        \(body)
        #line 1 "photon"
        #undef pixel
        #undef noise
        [[stitchable]] float4 photonPlugIn(coreimage::sampler source, float scale, float reach, float4 box\(took), coreimage::destination dest) {
            float2 here = dest.coord();
            float4 c = photonFilter(source, here, scale, reach, float2(here.x - box.x, box.y + box.w - here.y) / scale, box.zw / scale\(given));
            c = clamp(select(c, float4(0.0), isnan(c)), 0.0, 1.0);
            return float4(c.rgb * c.a, c.a);
        }
        """
    }
}
