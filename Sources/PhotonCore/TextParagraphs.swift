import Foundation

// Per-paragraph type settings, Photoshop's way: every paragraph (the text up to a return) has its
// own Paragraph panel settings. `TextContent.paragraphs` holds them in order; it's lenient, so a
// layer with fewer entries than paragraphs repeats the last one (older documents had one set for
// the whole layer). Editing keeps them aligned with the text: splitting a paragraph copies its
// settings to both halves, joining keeps the first's.

/// One paragraph's Paragraph panel settings. Indents and spacing in points.
public struct ParagraphStyle: Codable, Equatable, Hashable, Sendable {
    public var alignment: TextAlignment = .left
    public var indentLeft: Double = 0
    public var indentRight: Double = 0
    public var indentFirst: Double = 0
    public var spaceBefore: Double = 0
    public var spaceAfter: Double = 0
    public var hyphenate = false
    /// The paragraph style it has (TypeStyles.swift). nil = none, and not written.
    public var style: UUID?
    public init() {}

    enum CodingKeys: String, CodingKey { case alignment, indentLeft, indentRight, indentFirst, spaceBefore, spaceAfter, hyphenate, style }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        alignment = v(.alignment, alignment)
        indentLeft = v(.indentLeft, indentLeft); indentRight = v(.indentRight, indentRight); indentFirst = v(.indentFirst, indentFirst)
        spaceBefore = v(.spaceBefore, spaceBefore); spaceAfter = v(.spaceAfter, spaceAfter); hyphenate = v(.hyphenate, hyphenate)
        style = (try? c.decodeIfPresent(UUID.self, forKey: .style)) ?? nil
    }

    /// Point text can't justify: the justify modes fall back to their last line's alignment.
    public var pointAlignment: TextAlignment {
        switch alignment {
        case .justify, .justifyAll: .left
        case .justifyCenter: .center
        case .justifyRight: .right
        default: alignment
        }
    }
}

extension TextAlignment {
    /// Where unjustified lines sit: 0 left (top), 0.5 centre, 1 right (bottom).
    public var lineFraction: Double {
        switch self {
        case .center, .justifyCenter: 0.5
        case .right, .justifyRight: 1
        default: 0
        }
    }
}

extension TextContent {
    static func isBreak(_ c: unichar) -> Bool { c == 10 || c == 13 || c == 0x2029 }

    /// The paragraphs of `s` as UTF-16 ranges, the return excluded. Always at least one.
    public static func paragraphRanges(_ s: String) -> [NSRange] {
        let ns = s as NSString, n = ns.length
        var out: [NSRange] = [], start = 0
        for i in 0..<n where isBreak(ns.character(at: i)) {
            out.append(NSRange(location: start, length: i - start)); start = i + 1
        }
        out.append(NSRange(location: start, length: n - start))
        return out
    }

    public var paragraphRanges: [NSRange] { Self.paragraphRanges(plainText) }
    public var paragraphCount: Int { paragraphRanges.count }

    /// The paragraph holding UTF-16 `index` (a return belongs to the paragraph it ends).
    public static func paragraphIndex(_ s: String, at index: Int) -> Int {
        let ns = s as NSString
        var n = 0
        for i in 0..<min(max(index, 0), ns.length) where isBreak(ns.character(at: i)) { n += 1 }
        return n
    }

    public func paragraphIndex(at index: Int) -> Int { Self.paragraphIndex(plainText, at: index) }

    /// The paragraphs a caret or selection touches (Photoshop: the Paragraph panel acts on these).
    /// A selection ending just after a return doesn't reach into the next paragraph.
    public func paragraphIndices(touching r: NSRange) -> ClosedRange<Int> {
        let a = paragraphIndex(at: r.location)
        let b = r.length > 0 ? paragraphIndex(at: r.location + r.length - 1) : a
        return a...max(a, b)
    }

    /// One paragraph's settings (past the stored ones: the last stored).
    public func paragraphStyle(_ i: Int) -> ParagraphStyle {
        guard !paragraphs.isEmpty else { return ParagraphStyle() }
        return paragraphs[min(max(i, 0), paragraphs.count - 1)]
    }

    /// Every paragraph's settings, exactly one per paragraph.
    public var paragraphStyles: [ParagraphStyle] { (0..<paragraphCount).map(paragraphStyle) }

    /// The paragraph settings with exactly one entry per paragraph.
    public mutating func normalizeParagraphs() { paragraphs = paragraphStyles }

    /// The distinct settings of some paragraphs (all of them when nil), first-seen order.
    public func distinctParagraphStyles(_ indices: ClosedRange<Int>? = nil) -> [ParagraphStyle] {
        let all = paragraphStyles
        let r = indices.map { max(0, $0.lowerBound)...min(all.count - 1, $0.upperBound) } ?? 0...(all.count - 1)
        var out: [ParagraphStyle] = []
        for i in r where !out.contains(all[i]) { out.append(all[i]) }
        return out
    }

    /// Changes some paragraphs' settings (all of them when nil).
    public func paragraphsStyled(_ indices: ClosedRange<Int>? = nil, _ change: (inout ParagraphStyle) -> Void) -> TextContent {
        var t = self
        var ps = paragraphStyles
        for i in ps.indices where indices?.contains(i) ?? true { change(&ps[i]) }
        t.paragraphs = ps
        return t
    }

    /// The paragraph settings after replacing `range` with `text`: the paragraphs the range
    /// spans join into one with the first's settings (the next one's when whole paragraphs were
    /// deleted from a paragraph start), and each return in `text` splits it, copying them.
    func paragraphsReplacing(_ range: NSRange, with text: String) -> [ParagraphStyle] {
        let ps = paragraphStyles, ranges = paragraphRanges
        let s = range.location, e = range.location + range.length
        let a = paragraphIndex(at: s), b = paragraphIndex(at: e)
        var keep = ps[a]
        if text.isEmpty, b > a, s == ranges[a].location {
            // what's left of paragraph b (with its return) starts the joined paragraph
            let bEnd = ranges[b].location + ranges[b].length + (b < ranges.count - 1 ? 1 : 0)
            if e < bEnd { keep = ps[b] }
        }
        let splits = Self.paragraphRanges(text).count
        return Array(ps[..<a]) + Array(repeating: keep, count: splits) + Array(ps[(b + 1)...])
    }

    // MARK: Layer-wide settings (all paragraphs)

    /// The first paragraph's alignment; setting it sets every paragraph's.
    public var alignment: TextAlignment {
        get { paragraphStyle(0).alignment }
        set { setAll { $0.alignment = newValue } }
    }
    public var indentLeft: Double {
        get { paragraphStyle(0).indentLeft }
        set { setAll { $0.indentLeft = newValue } }
    }
    public var indentRight: Double {
        get { paragraphStyle(0).indentRight }
        set { setAll { $0.indentRight = newValue } }
    }
    public var indentFirst: Double {
        get { paragraphStyle(0).indentFirst }
        set { setAll { $0.indentFirst = newValue } }
    }
    public var spaceBefore: Double {
        get { paragraphStyle(0).spaceBefore }
        set { setAll { $0.spaceBefore = newValue } }
    }
    public var spaceAfter: Double {
        get { paragraphStyle(0).spaceAfter }
        set { setAll { $0.spaceAfter = newValue } }
    }
    public var hyphenate: Bool {
        get { paragraphStyle(0).hyphenate }
        set { setAll { $0.hyphenate = newValue } }
    }

    private mutating func setAll(_ change: (inout ParagraphStyle) -> Void) {
        var ps = paragraphStyles
        for i in ps.indices { change(&ps[i]) }
        paragraphs = ps
    }
}
