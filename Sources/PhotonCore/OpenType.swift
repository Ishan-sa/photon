import CoreGraphics
import CoreText
import Foundation

// OpenType features, alternate glyphs and variable font axes of type: what a `TextRun` keeps of
// them, how Core Text is asked for them, and what a font has to offer (its features, its axes, and
// from its GSUB table each glyph's alternates, for the Glyphs panel).

/// The Character panel's OpenType features. Each font has some of them; the ones it hasn't do nothing.
public enum TypeFeature: String, CaseIterable, Codable, Hashable, Sendable {
    case standardLigatures, contextualAlternates, discretionaryLigatures, swash, oldstyle
    case stylisticAlternates, titlingAlternates, ornaments, ordinals, fractions, smallCaps

    public var label: String {
        switch self {
        case .standardLigatures: "Standard Ligatures"
        case .contextualAlternates: "Contextual Alternates"
        case .discretionaryLigatures: "Discretionary Ligatures"
        case .swash: "Swash"
        case .oldstyle: "Oldstyle"
        case .stylisticAlternates: "Stylistic Alternates"
        case .titlingAlternates: "Titling Alternates"
        case .ornaments: "Ornaments"
        case .ordinals: "Ordinals"
        case .fractions: "Fractions"
        case .smallCaps: "Small Caps"
        }
    }

    /// The font's feature tags; the first one a font has is the one that counts.
    public var tags: [String] {
        switch self {
        case .standardLigatures: ["liga", "clig"]
        case .contextualAlternates: ["calt"]
        case .discretionaryLigatures: ["dlig"]
        case .swash: ["swsh", "cswh"]
        case .oldstyle: ["onum"]
        case .stylisticAlternates: ["salt"]
        case .titlingAlternates: ["titl"]
        case .ornaments: ["ornm"]
        case .ordinals: ["ordn"]
        case .fractions: ["frac"]
        case .smallCaps: ["smcp"]
        }
    }

    /// On for new type.
    public var isDefault: Bool { self == .standardLigatures || self == .contextualAlternates }

    /// The features of the OpenType menu and the panel's buttons (Small Caps is the Tt button's).
    public static let menu: [TypeFeature] = allCases.filter { $0 != .smallCaps }
}

/// The features of a run that aren't as a new run's: written only then.
public struct OpenTypeSettings: Codable, Equatable, Hashable, Sendable {
    public var on: Set<TypeFeature>
    /// Stylistic Set 1…20.
    public var sets: Set<Int>

    public init(on: Set<TypeFeature> = OpenTypeSettings.standard, sets: Set<Int> = []) {
        self.on = on; self.sets = sets.filter { (1...20).contains($0) }
    }
    public static let standard = Set(TypeFeature.allCases.filter(\.isDefault))

    enum CodingKeys: String, CodingKey { case on, sets }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let names = (try? c.decodeIfPresent([String].self, forKey: .on)) ?? nil
        self.init(on: names.map { Set($0.compactMap(TypeFeature.init)) } ?? Self.standard,
                  sets: Set(((try? c.decodeIfPresent([Int].self, forKey: .sets)) ?? nil) ?? []))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(on.map(\.rawValue).sorted(), forKey: .on)
        if !sets.isEmpty { try c.encode(sets.sorted(), forKey: .sets) }
    }

    /// Feature tags and values, only those that differ from what a font does by itself.
    var tags: [(String, Int)] {
        var o: [(String, Int)] = []
        for f in TypeFeature.allCases where on.contains(f) != f.isDefault {
            for t in f.tags { o.append((t, on.contains(f) ? 1 : 0)) }
        }
        return o + sets.sorted().map { (String(format: "ss%02d", $0), 1) }
    }
}

/// A glyph picked in the Glyphs panel that the character alone doesn't give: it shows while the run
/// is in the font it was picked from.
public struct AlternateGlyph: Codable, Equatable, Hashable, Sendable {
    /// The font's PostScript name.
    public var font: String
    public var glyph: Int
    /// The characters it stands for when they are more than one (a ligature).
    public var text: String?
    public init(font: String, glyph: Int, text: String? = nil) {
        self.font = font; self.glyph = glyph
        self.text = (text ?? "").count > 1 ? text : nil
    }

    /// A run's text in the pieces that each show the glyph (a piece that isn't its text doesn't).
    func pieces(of s: String) -> [String] {
        guard let text, s.count % text.count == 0 else { return s.map(String.init) }
        let c = Array(s)
        return stride(from: 0, to: c.count, by: text.count).map { String(c[$0..<$0 + text.count]) }
    }
}

extension TextRun {
    /// One OpenType feature, on or off.
    public func has(_ f: TypeFeature) -> Bool { openType?.on.contains(f) ?? f.isDefault }

    public mutating func set(_ f: TypeFeature, _ on: Bool) {
        var o = openType ?? OpenTypeSettings()
        if on { o.on.insert(f) } else { o.on.remove(f) }
        openType = o == OpenTypeSettings() ? nil : o
    }

    public var stylisticSets: Set<Int> {
        get { openType?.sets ?? [] }
        set {
            let o = OpenTypeSettings(on: openType?.on ?? OpenTypeSettings.standard, sets: newValue)
            openType = o == OpenTypeSettings() ? nil : o
        }
    }

    /// Small Caps: the font's own when it has them, else capitals drawn smaller.
    public mutating func setSmallCaps(_ on: Bool) {
        smallCaps = on
        set(.smallCaps, on && TypeFontInfo.of(font).has(.smallCaps))
    }

    /// The font's own small capitals show (rather than scaled capitals).
    var ownSmallCaps: Bool { smallCaps && !allCaps && has(.smallCaps) && TypeFontInfo.of(font).has(.smallCaps) }
}

// MARK: - Core Text

enum OpenTypeText {
    /// `f` with a run's features and axes; `f` itself when the run has none.
    static func font(_ f: CTFont, _ r: TextRun, matrix: CGAffineTransform) -> CTFont {
        var a: [CFString: Any] = [:]
        var tags = r.openType?.tags ?? []
        if !r.ownSmallCaps { tags.removeAll { $0.0 == "smcp" } }
        if !tags.isEmpty {
            a[kCTFontFeatureSettingsAttribute] = tags.map { [kCTFontOpenTypeFeatureTag: $0.0, kCTFontOpenTypeFeatureValue: $0.1] as [CFString: Any] }
        }
        if let axes = r.axes, !axes.isEmpty {
            var v: [NSNumber: NSNumber] = [:]
            for x in TypeFontInfo.of(r.font).axes { if let n = axes[x.tag] { v[NSNumber(value: x.id)] = NSNumber(value: min(max(n, x.min), x.max)) } }
            if !v.isEmpty { a[kCTFontVariationAttribute] = v }
        }
        guard !a.isEmpty else { return f }
        var m = matrix
        return CTFontCreateCopyWithAttributes(f, CTFontGetSize(f), &m, CTFontDescriptorCreateWithAttributes(a as CFDictionary))
    }

    static let glyphInfoKey = NSAttributedString.Key(kCTGlyphInfoAttributeName as String)

    /// The attribute that makes `text` show a run's alternate glyph.
    static func glyphInfo(_ r: TextRun, text: String, font: CTFont) -> CTGlyphInfo? {
        guard let g = r.alternate, g.font == r.font, g.glyph > 0, g.glyph < CTFontGetGlyphCount(font), !text.isEmpty else { return nil }
        return CTGlyphInfoCreateWithGlyph(CGGlyph(g.glyph), font, text as CFString)
    }
}

// MARK: - What a font has

/// A variable font's axis.
public struct FontAxis: Equatable, Hashable, Sendable {
    public let tag: String
    public let name: String
    public let min: Double, max: Double, value: Double
    let id: UInt32
}

/// What the panels need to know of a font: its features, axes, and glyphs with their alternates.
public final class TypeFontInfo: @unchecked Sendable {
    public let name: String
    public let axes: [FontAxis]
    /// The feature tags the font has ("liga", "ss01"…).
    public let tags: Set<String>
    public let glyphCount: Int
    /// Names of stylistic sets, where the font gives them.
    public let setNames: [Int: String]
    /// Glyph → the glyphs one of the font's features puts in its place, with the feature.
    let alternatesOf: [CGGlyph: [(glyph: CGGlyph, tag: String)]]
    /// Glyph → what makes it: the glyphs a ligature joins.
    let ligatures: [CGGlyph: [CGGlyph]]
    private let font: CTFont

    nonisolated(unsafe) private static let cache: NSCache<NSString, TypeFontInfo> = {
        let c = NSCache<NSString, TypeFontInfo>()
        c.countLimit = 64
        return c
    }()

    public static func of(_ name: String) -> TypeFontInfo {
        if let i = cache.object(forKey: name as NSString) { return i }
        let i = TypeFontInfo(name)
        cache.setObject(i, forKey: name as NSString)
        return i
    }

    private init(_ name: String) {
        self.name = name
        font = CTFontCreateWithName(name as CFString, 24, nil)
        glyphCount = CTFontGetGlyphCount(font)
        let current = CTFontCopyVariation(font) as? [NSNumber: NSNumber] ?? [:]
        axes = ((CTFontCopyVariationAxes(font) as? [[CFString: Any]]) ?? []).compactMap { a in
            guard let id = (a[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.uint32Value,
                  let lo = (a[kCTFontVariationAxisMinimumValueKey] as? NSNumber)?.doubleValue,
                  let hi = (a[kCTFontVariationAxisMaximumValueKey] as? NSNumber)?.doubleValue, hi > lo,
                  let d = (a[kCTFontVariationAxisDefaultValueKey] as? NSNumber)?.doubleValue,
                  (a[kCTFontVariationAxisHiddenKey] as? NSNumber)?.boolValue != true else { return nil }
            let tag = String(String.UnicodeScalarView([24, 16, 8, 0].compactMap { Unicode.Scalar(UInt8((id >> UInt32($0)) & 255)) }))
            return FontAxis(tag: tag, name: a[kCTFontVariationAxisNameKey] as? String ?? tag, min: lo, max: hi,
                            value: current[NSNumber(value: id)]?.doubleValue ?? d, id: id)
        }
        var t = Set<String>(), names: [Int: String] = [:]
        for type in (CTFontCopyFeatures(font) as? [[String: Any]]) ?? [] {
            for s in type[kCTFontFeatureTypeSelectorsKey as String] as? [[String: Any]] ?? [] {
                guard let tag = s[kCTFontOpenTypeFeatureTag as String] as? String else { continue }
                t.insert(tag)
                if tag.hasPrefix("ss"), let n = Int(tag.dropFirst(2)), let name = s[kCTFontFeatureSelectorNameKey as String] as? String, !name.isEmpty { names[n] = name }
            }
        }
        let g = (CTFontCopyTable(font, CTFontTableTag(kCTFontTableGSUB), []) as Data?).map { GSUBTable([UInt8]($0), glyphs: CTFontGetGlyphCount(CTFontCreateWithName(name as CFString, 24, nil))) }
        tags = t.union(g?.tags ?? [])
        setNames = names
        alternatesOf = g?.alternates ?? [:]
        ligatures = g?.ligatures ?? [:]
    }

    public func has(_ f: TypeFeature) -> Bool { f.tags.contains { tags.contains($0) } }
    /// The stylistic sets the font has.
    public var sets: [Int] { (1...20).filter { tags.contains(String(format: "ss%02d", $0)) } }

    // MARK: Glyphs

    /// A cell of the Glyphs panel: the glyph and the text it stands for.
    public struct Glyph: Identifiable, Equatable, Hashable, Sendable {
        public let id: Int
        /// What inserting it types.
        public let text: String
        /// Not what the text gives by itself: inserted as an alternate.
        public let isAlternate: Bool
        /// The feature that gives it ("smcp"), for an alternate.
        public let tag: String?
        /// The glyph it is an alternate of.
        public let base: Int?
        public var unicode: String { text.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " ") }
        public init(id: Int, text: String, isAlternate: Bool, tag: String? = nil, base: Int? = nil) {
            self.id = id; self.text = text; self.isAlternate = isAlternate; self.tag = tag; self.base = base
        }
    }

    /// Every glyph that a character, an alternate or a ligature reaches, characters first.
    public var glyphs: [Glyph] {
        lock.lock(); defer { lock.unlock() }
        if let made { return made }
        let g = makeGlyphs()
        made = g
        return g
    }
    private var made: [Glyph]?
    private let lock = NSLock()

    private func makeGlyphs() -> [Glyph] {
        var out: [Glyph] = [], textOf: [CGGlyph: String] = [:]
        let set = CTFontCopyCharacterSet(font) as CharacterSet
        for plane: UInt32 in 0...3 {
            guard plane == 0 || set.hasMember(inPlane: UInt8(plane)) else { continue }
            for v in (plane << 16)..<((plane + 1) << 16) {
                guard let u = Unicode.Scalar(v), v >= 0x20, set.contains(u), !(0x7f..<0xa0).contains(v) else { continue }
                let s = String(Character(u)), g = glyph(for: s)
                guard g != 0, textOf[g] == nil else { continue }
                textOf[g] = s
                out.append(Glyph(id: Int(g), text: s, isAlternate: false))
            }
        }
        for b in out {
            for a in alternatesOf[CGGlyph(b.id)] ?? [] where textOf[a.glyph] == nil {
                textOf[a.glyph] = b.text
                out.append(Glyph(id: Int(a.glyph), text: b.text, isAlternate: true, tag: a.tag, base: b.id))
            }
        }
        for (g, parts) in ligatures.sorted(by: { $0.key < $1.key }) where textOf[g] == nil {
            let t = parts.compactMap { textOf[$0] }
            guard t.count == parts.count else { continue }
            textOf[g] = t.joined()
            out.append(Glyph(id: Int(g), text: t.joined(), isAlternate: true, tag: "liga"))
        }
        return out
    }

    /// The glyph a character shows with (0 = none).
    public func glyph(for s: String) -> CGGlyph {
        let u = Array(s.utf16)
        guard (1...2).contains(u.count) else { return 0 }
        var g = [CGGlyph](repeating: 0, count: u.count)
        return CTFontGetGlyphsForCharacters(font, u, &g, u.count) ? g[0] : 0
    }

    /// The other shapes the font has for a character, itself first (Alternates for Selection).
    public func alternates(for s: String) -> [Glyph] {
        let g = glyph(for: s)
        guard g != 0 else { return [] }
        var seen: Set<CGGlyph> = [g], out = [Glyph(id: Int(g), text: s, isAlternate: false)]
        for a in alternatesOf[g] ?? [] where seen.insert(a.glyph).inserted {
            out.append(Glyph(id: Int(a.glyph), text: s, isAlternate: true, tag: a.tag, base: Int(g)))
        }
        return out
    }

    /// A glyph's outline at `size` px, y up from its baseline, and its advance.
    public func outline(_ glyph: Int, size: CGFloat) -> (path: CGPath?, advance: CGFloat) {
        let f = CTFontCreateCopyWithAttributes(font, size, nil, nil)
        var g = CGGlyph(clamping: glyph), adv = CGSize.zero
        CTFontGetAdvancesForGlyphs(f, .horizontal, &g, &adv, 1)
        return (CTFontCreatePathForGlyph(f, g, nil), adv.width)
    }
    public var ascent: CGFloat { CTFontGetAscent(font) / 24 }
    public var descent: CGFloat { CTFontGetDescent(font) / 24 }
}

/// The Glyphs panel's Show menu.
public enum GlyphCategory: String, CaseIterable, Sendable {
    case alternates, all, basicLatin, latin, greek, cyrillic, punctuation, numbers, currency, symbols, ligatures, smallCaps, otherAlternates

    public var label: String {
        switch self {
        case .alternates: "Alternates for Selection"
        case .all: "Entire Font"
        case .basicLatin: "Basic Latin"
        case .latin: "Extended Latin"
        case .greek: "Greek"
        case .cyrillic: "Cyrillic"
        case .punctuation: "Punctuation"
        case .numbers: "Numbers"
        case .currency: "Currency"
        case .symbols: "Symbols"
        case .ligatures: "Ligatures"
        case .smallCaps: "Small Capitals"
        case .otherAlternates: "All Alternates"
        }
    }

    public func contains(_ g: TypeFontInfo.Glyph) -> Bool {
        guard let u = g.text.unicodeScalars.first else { return false }
        let c = u.properties.generalCategory
        switch self {
        case .alternates, .all: return true
        case .basicLatin: return !g.isAlternate && u.value < 0x7f
        case .latin: return !g.isAlternate && u.properties.isAlphabetic && ((0xa0...0x24f).contains(u.value) || (0x1e00...0x1eff).contains(u.value))
        case .greek: return !g.isAlternate && ((0x370...0x3ff).contains(u.value) || (0x1f00...0x1fff).contains(u.value))
        case .cyrillic: return !g.isAlternate && (0x400...0x52f).contains(u.value)
        case .punctuation: return !g.isAlternate && [.connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation].contains(c)
        case .numbers: return [.decimalNumber, .letterNumber, .otherNumber].contains(c)
        case .currency: return !g.isAlternate && c == .currencySymbol
        case .symbols: return !g.isAlternate && [.mathSymbol, .modifierSymbol, .otherSymbol].contains(c)
        case .ligatures: return g.tag == "liga" || (0xfb00...0xfb06).contains(u.value)
        case .smallCaps: return g.tag == "smcp" || g.tag == "c2sc"
        case .otherAlternates: return g.isAlternate
        }
    }
}

// MARK: - GSUB

/// Reads a font's glyph substitution table: which features there are, single and alternate
/// substitutions, and ligatures. Every offset is checked: a broken table gives less, never a crash.
struct GSUBTable {
    private(set) var tags: Set<String> = []
    private(set) var alternates: [CGGlyph: [(glyph: CGGlyph, tag: String)]] = [:]
    private(set) var ligatures: [CGGlyph: [CGGlyph]] = [:]
    private let b: [UInt8]
    private let glyphs: Int

    /// Features whose results aren't a choice of shape for a letter.
    private static let skip: Set<String> = ["ccmp", "locl", "init", "medi", "fina", "isol", "rlig", "vert", "vrt2", "rvrn", "rclt"]

    init(_ bytes: [UInt8], glyphs: Int) {
        b = bytes; self.glyphs = glyphs
        let features = u16(6), lookups = u16(8)
        guard features > 0, lookups > 0 else { return }
        var work = 0
        for i in 0..<u16(features) {
            let p = features + 2 + i * 6
            guard p + 6 <= b.count, let tag = String(bytes: b[p..<p + 4], encoding: .ascii) else { break }
            tags.insert(tag)
            guard !Self.skip.contains(tag) else { continue }
            let f = features + u16(p + 4)
            for j in 0..<u16(f + 2) {
                let n = u16(f + 4 + j * 2)
                guard n < u16(lookups) else { continue }
                lookup(lookups + u16(lookups + 2 + n * 2), tag, &work)
            }
        }
    }

    private func u16(_ i: Int) -> Int { i >= 0 && i + 1 < b.count ? Int(b[i]) << 8 | Int(b[i + 1]) : 0 }

    private mutating func lookup(_ p: Int, _ tag: String, _ work: inout Int) {
        let type = u16(p)
        for i in 0..<u16(p + 4) {
            var s = p + u16(p + 6 + i * 2), t = type
            if t == 7 { t = u16(s + 2); s += u16(s + 4) << 16 | u16(s + 6) }
            work += 1
            guard work < 20_000 else { return }
            switch t {
            case 1:
                let cover = coverage(s + u16(s + 2))
                for (k, g) in cover.enumerated() {
                    let to = u16(s) == 1 ? (g + u16(s + 4)) & 0xffff : k < u16(s + 4) ? u16(s + 6 + k * 2) : 0
                    add(g, to, tag)
                }
            case 3:
                for (k, g) in coverage(s + u16(s + 2)).enumerated() where k < u16(s + 4) {
                    let set = s + u16(s + 6 + k * 2)
                    for a in 0..<min(u16(set), 512) { add(g, u16(set + 2 + a * 2), tag) }
                }
            case 4:
                for (k, g) in coverage(s + u16(s + 2)).enumerated() where k < u16(s + 4) {
                    let set = s + u16(s + 6 + k * 2)
                    for a in 0..<min(u16(set), 512) {
                        let l = set + u16(set + 2 + a * 2), n = u16(l + 2), to = u16(l)
                        guard (2...8).contains(n), to > 0, to < glyphs, ligatures[CGGlyph(to)] == nil else { continue }
                        ligatures[CGGlyph(to)] = [CGGlyph(g)] + (0..<n - 1).map { CGGlyph(u16(l + 4 + $0 * 2)) }
                    }
                }
            default: break
            }
        }
    }

    private mutating func add(_ from: Int, _ to: Int, _ tag: String) {
        guard to > 0, to < glyphs, from < glyphs, from != to else { return }
        var l = alternates[CGGlyph(from)] ?? []
        if let i = l.firstIndex(where: { $0.glyph == CGGlyph(to) }) {
            if l[i].tag == "aalt" { l[i].tag = tag }               // aalt repeats the others: name the feature itself
        } else { l.append((CGGlyph(to), tag)) }
        alternates[CGGlyph(from)] = l
    }

    private func coverage(_ p: Int) -> [Int] {
        let n = u16(p + 2)
        if u16(p) == 1 { return (0..<n).prefix { p + 4 + $0 * 2 < b.count }.map { u16(p + 4 + $0 * 2) } }
        guard u16(p) == 2 else { return [] }
        var o: [Int] = []
        for i in 0..<n {
            let r = p + 4 + i * 6, a = u16(r), z = u16(r + 2)
            guard r + 6 <= b.count, a <= z, o.count < 65_536 else { break }
            o.append(contentsOf: a...z)
        }
        return o
    }
}
