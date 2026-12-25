import CoreGraphics
import CoreText
import Foundation

/// Photoshop-style type layout with Core Text, shared by the renderer (drawing, measuring) and
/// the Type tool (caret, selection, hit testing). Everything is in the text's own content px with
/// a top-left origin; indices are UTF-16 offsets into `TextContent.plainText`.
///
/// Photoshop's rules, not Core Text's paragraph styles: leading is baseline-to-baseline (auto =
/// 120% of the largest size on the line), the first baseline sits one ascent below the top,
/// point text never wraps, paragraph text wraps inside its box (indents, space before/after,
/// optional hyphenation) and lines that don't fit the box are hidden, as in Photoshop. Every
/// paragraph has its own alignment, indents, spacing and hyphenation (`TextContent.paragraphs`);
/// point text lines up its paragraphs on one anchor (left ones start there, centred ones centre
/// on it, right ones end there).
public final class TypeLayout: @unchecked Sendable {
    /// A Core Text line drawn at a baseline origin. Horizontal type has one per line; vertical
    /// type one per character (stacked upright).
    public struct Piece {
        public let ct: CTLine
        /// Left end of the baseline, content px (top-left origin, y down).
        public let origin: CGPoint
        /// Source characters it shows.
        public let range: NSRange
        /// Source index of the CTLine's string index 0 (lines from the shared typesetter use 0).
        let shift: Int
    }

    public struct Line {
        /// Source characters on the line (the paragraph break excluded).
        public var range: NSRange
        /// The line's box: for horizontal type from ascent to descent; for vertical, the column.
        public var rect: CGRect
        public var baseline: CGFloat
        public var ascent: CGFloat
        public var descent: CGFloat
        /// Last line of its paragraph (the caret at its end stays on it).
        public var paragraphEnd: Bool
        /// False for paragraph text that overflows the box (hidden, like Photoshop).
        public var visible: Bool
        public var pieces: [Int]
        /// The paragraph it belongs to (index into `TextContent.paragraphStyles`).
        public var paragraph: Int = 0
    }

    public let content: TextContent
    public let ppi: Double
    public let vertical: Bool
    /// The display string (caps applied; same length as the source).
    public let string: NSAttributedString
    public internal(set) var lines: [Line] = []
    public internal(set) var pieces: [Piece] = []
    /// The content box: the paragraph box, or the measured lines for point text.
    public internal(set) var size: CGSize = CGSize(width: 1, height: 1)
    /// Room around the box that glyphs can reach (italics, accents, baseline shift), content px.
    public internal(set) var pad: CGFloat = 2
    /// Characters that don't fit a paragraph box (Photoshop's overflow).
    public internal(set) var overflows = false
    /// The paragraphs' settings, one per paragraph.
    public let styles: [ParagraphStyle]
    /// Type on a path: the letters' places along it (TypeLayoutPath.swift).
    var along: PathLine?
    /// Point text's anchor along the line direction (x for horizontal type, y for vertical).
    private var anchorAlong: CGFloat = 0

    public var length: Int { (content.plainText as NSString).length }
    /// The box plus room for overhanging glyphs: what the renderer rasterises.
    public var rasterRect: CGRect {
        let box = CGRect(origin: .zero, size: size).insetBy(dx: -pad, dy: -pad)
        return along.map { $0.reach.union(box) } ?? box
    }

    /// px per pt.
    var k: CGFloat { CGFloat(ppi / 72) }

    public init(_ t: TextContent, ppi: Double) {
        content = t
        self.ppi = ppi
        vertical = t.orientation == .vertical
        string = Self.attributed(t, ppi: ppi)
        styles = t.paragraphStyles
        if t.isOnPath { layoutOnPath() }
        else if t.isInShape { if vertical { layoutVerticalInShape() } else { layoutInShape() } }
        else if vertical { layoutVertical() } else { layoutHorizontal() }
    }

    // MARK: Cache

    private final class Entry: NSObject {
        let key: TextContent, ppi: Double, layout: TypeLayout
        init(key: TextContent, ppi: Double, layout: TypeLayout) { self.key = key; self.ppi = ppi; self.layout = layout }
    }
    nonisolated(unsafe) private static let cache: NSCache<NSNumber, Entry> = {
        let c = NSCache<NSNumber, Entry>()
        c.countLimit = 200
        return c
    }()

    /// A layout for `t`, reused while the text and its styles don't change (moving or
    /// transforming the layer keeps it).
    public static func cached(_ t: TextContent, ppi: Double) -> TypeLayout {
        var key = t
        key.transform = LayerTransform(x: 0, y: 0)
        var h = Hasher()
        h.combine(key); h.combine(ppi)
        let n = NSNumber(value: h.finalize())
        if let e = cache.object(forKey: n), e.ppi == ppi, e.key == key { return e.layout }
        let l = TypeLayout(t, ppi: ppi)
        cache.setObject(Entry(key: key, ppi: ppi, layout: l), forKey: n)
        return l
    }

    // MARK: Attributed string

    static let leadingKey = NSAttributedString.Key("PhotonLeading")         // px
    static let shiftKey = NSAttributedString.Key("PhotonBaselineShift")     // px, up
    static let underlineKey = NSAttributedString.Key("PhotonUnderline")
    static let strikeKey = NSAttributedString.Key("PhotonStrike")
    static let emKey = NSAttributedString.Key("PhotonEm")                   // the run's size, px
    static let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
    static let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)

    /// The runs with no text that still carry a style: the first run (or the default).
    public static func baseRun(_ t: TextContent) -> TextRun { t.runs.first { !$0.text.isEmpty } ?? t.runs.first ?? TextRun("") }

    static func font(_ r: TextRun, px: CGFloat) -> CTFont {
        var m = CGAffineTransform(a: CGFloat(r.horizontalScale / 100), b: 0,
                                  c: r.fauxItalic ? 0.21 * CGFloat(r.verticalScale / 100) : 0,
                                  d: CGFloat(r.verticalScale / 100), tx: 0, ty: 0)
        return OpenTypeText.font(CTFontCreateWithName(r.font as CFString, max(px, 0.5), &m), r, matrix: m)
    }

    static func attributes(_ r: TextRun, k: CGFloat, small: Bool = false) -> [NSAttributedString.Key: Any] {
        let em = max(CGFloat(r.size) * k, 0.5)
        let f = font(r, px: small ? em * 0.72 : em)
        let col = LayerRaster.color(r.color)
        var a: [NSAttributedString.Key: Any] = [
            fontKey: f,
            colorKey: col,
            leadingKey: CGFloat(r.leading ?? r.size * 1.2) * k,
            emKey: em,
            NSAttributedString.Key(kCTTrackingAttributeName as String): CGFloat(r.tracking / 1000) * em,
        ]
        if r.kerning == .none { a[NSAttributedString.Key(kCTKernAttributeName as String)] = 0.0 }
        if r.baselineShift != 0 { a[shiftKey] = CGFloat(r.baselineShift) * k }
        if r.underline { a[underlineKey] = true }
        if r.strikethrough { a[strikeKey] = true }
        if r.fauxBold {
            a[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = -3.0
            a[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = col
        }
        return a
    }

    /// The display string: one attribute set per run, All Caps / Small Caps applied per
    /// character where that keeps the UTF-16 length (so indices match the source).
    public static func attributed(_ t: TextContent, ppi: Double) -> NSAttributedString {
        let k = CGFloat(ppi / 72)
        let s = NSMutableAttributedString()
        for r in t.runs where !r.text.isEmpty {
            if let alternate = r.alternate {                // a glyph from the Glyphs panel: each character of its own
                for piece in alternate.pieces(of: r.text) {
                    var a = attributes(r, k: k)
                    if let g = OpenTypeText.glyphInfo(r, text: piece, font: a[fontKey] as! CTFont) { a[OpenTypeText.glyphInfoKey] = g }
                    s.append(NSAttributedString(string: piece, attributes: a))
                }
                continue
            }
            guard r.allCaps || (r.smallCaps && !r.ownSmallCaps) else { s.append(NSAttributedString(string: r.text, attributes: attributes(r, k: k))); continue }
            var seg = "", segSmall = false
            func flush() {
                if !seg.isEmpty { s.append(NSAttributedString(string: seg, attributes: attributes(r, k: k, small: segSmall))) }
                seg = ""
            }
            for ch in r.text {
                let o = String(ch), u = o.uppercased()
                let same = u.utf16.count == o.utf16.count
                let small = !r.allCaps && same && u != o
                if small != segSmall { flush(); segSmall = small }
                seg += same ? u : o
            }
            flush()
        }
        return s
    }

    // MARK: Horizontal

    private static func isBreak(_ c: unichar) -> Bool { c == 10 || c == 13 || c == 0x2029 }

    func paragraphs() -> [NSRange] {
        let ns = string.string as NSString, n = ns.length
        var out: [NSRange] = [], start = 0
        for i in 0..<n where Self.isBreak(ns.character(at: i)) {
            out.append(NSRange(location: start, length: i - start)); start = i + 1
        }
        out.append(NSRange(location: start, length: n - start))
        return out
    }

    /// Leading (px) for a line: the largest on it; for an empty line, the style at its place.
    func leading(_ r: NSRange) -> CGFloat {
        let n = string.length
        guard n > 0 else { return CGFloat(Self.baseRun(content).leading ?? Self.baseRun(content).size * 1.2) * k }
        var best: CGFloat = 0
        if r.length > 0 {
            string.enumerateAttribute(Self.leadingKey, in: r) { v, _, _ in best = max(best, (v as? CGFloat) ?? 0) }
        } else {
            let i = min(r.location, n - 1)
            best = (string.attribute(Self.leadingKey, at: i, effectiveRange: nil) as? CGFloat) ?? 0
        }
        return best > 0 ? best : CGFloat(Self.baseRun(content).size * 1.2) * k
    }

    /// Ascent/descent of the font at an empty line's place.
    func emptyMetrics(at i: Int) -> (CGFloat, CGFloat) {
        let n = string.length
        let f: CTFont = n > 0 ? (string.attribute(Self.fontKey, at: min(i, n - 1), effectiveRange: nil) as! CTFont)
            : Self.font(Self.baseRun(content), px: CGFloat(Self.baseRun(content).size) * k)
        return (CTFontGetAscent(f), CTFontGetDescent(f))
    }

    private struct RawLine {
        var ct: CTLine?
        var range: NSRange
        var shift: Int
        var paragraphEnd: Bool
        var firstOfParagraph: Bool
        var paragraph: Int
        var width: CGFloat = 0
        var trailing: CGFloat = 0
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
    }

    func style(_ paragraph: Int) -> ParagraphStyle { styles.isEmpty ? ParagraphStyle() : styles[min(max(paragraph, 0), styles.count - 1)] }

    private func layoutHorizontal() {
        let t = content
        let box = t.isParagraph ? CGSize(width: max(1, t.boxWidth!), height: max(1, t.boxHeight!)) : nil
        let ts = CTTypesetterCreateWithAttributedString(string as CFAttributedString)
        let ns = string.string as NSString
        var raw: [RawLine] = []
        for (pi, p) in paragraphs().enumerated() {
            let st = style(pi)
            let iL = CGFloat(st.indentLeft) * k, iR = CGFloat(st.indentRight) * k, iF = CGFloat(st.indentFirst) * k
            let end = p.location + p.length
            if p.length == 0 {
                raw.append(RawLine(ct: nil, range: p, shift: 0, paragraphEnd: true, firstOfParagraph: true, paragraph: pi))
                continue
            }
            var start = p.location, first = true
            while start < end {
                var count = end - start, ct: CTLine?, shift = 0
                if let box {
                    let avail = Double(max(1, box.width - iL - iR - (first ? iF : 0)))
                    count = max(1, min(CTTypesetterSuggestLineBreak(ts, start, avail), end - start))
                    if st.hyphenate, start + count < end, let h = hyphenated(ts, ns, start: start, count: count, end: end, width: avail) {
                        count = h.count; ct = h.line; shift = start
                    }
                }
                let line = ct ?? CTTypesetterCreateLine(ts, CFRange(location: start, length: count))
                raw.append(RawLine(ct: line, range: NSRange(location: start, length: count), shift: shift,
                                   paragraphEnd: start + count >= end, firstOfParagraph: first, paragraph: pi))
                start += count; first = false
            }
        }
        // metrics
        for i in raw.indices {
            if let ct = raw[i].ct {
                var a: CGFloat = 0, d: CGFloat = 0
                raw[i].width = CGFloat(CTLineGetTypographicBounds(ct, &a, &d, nil))
                raw[i].trailing = CGFloat(CTLineGetTrailingWhitespaceWidth(ct))
                raw[i].ascent = a; raw[i].descent = d
            } else {
                (raw[i].ascent, raw[i].descent) = emptyMetrics(at: raw[i].range.location)
            }
        }
        // vertical positions: leading between lines, space after + space before between paragraphs
        var y: CGFloat = 0, prevPara = -1
        var placed: [(RawLine, CGFloat)] = []
        for (i, r) in raw.enumerated() {
            if i == 0 {
                y = r.ascent
            } else {
                y += leading(r.range)
                if r.paragraph != prevPara { y += CGFloat(style(prevPara).spaceAfter + style(r.paragraph).spaceBefore) * k }
            }
            prevPara = r.paragraph
            placed.append((r, y))
        }
        let H: CGFloat = box?.height ?? max(1, (placed.last.map { $0.1 + $0.0.descent }) ?? 1)
        // horizontal positions and justification
        var maxShift: CGFloat = 0, maxEm: CGFloat = 0
        string.enumerateAttribute(Self.shiftKey, in: NSRange(location: 0, length: string.length)) { v, _, _ in maxShift = max(maxShift, abs((v as? CGFloat) ?? 0)) }
        string.enumerateAttribute(Self.emKey, in: NSRange(location: 0, length: string.length)) { v, _, _ in maxEm = max(maxEm, (v as? CGFloat) ?? 0) }
        if maxEm == 0 { maxEm = CGFloat(Self.baseRun(t).size) * k }
        struct Placed { var ct: CTLine?; var x: CGFloat; var w: CGFloat; var visible: Bool }
        var out: [Placed] = []
        var W: CGFloat
        if let box {
            W = box.width
            for (r, baseline) in placed {
                let st = style(r.paragraph)
                let iL = CGFloat(st.indentLeft) * k, iR = CGFloat(st.indentRight) * k, iF = CGFloat(st.indentFirst) * k
                let indent = iL + (r.firstOfParagraph ? iF : 0)
                let avail = max(1, W - indent - iR)
                var ct = r.ct, justify = false
                let f = CGFloat(st.alignment.lineFraction)
                switch st.alignment {
                case .justify, .justifyCenter, .justifyRight: justify = !r.paragraphEnd
                case .justifyAll: justify = true
                default: break
                }
                if justify, let c = ct, r.width - r.trailing > avail * 0.5, let j = CTLineCreateJustifiedLine(c, 1, Double(avail)) { ct = j } else { justify = false }
                let visW = justify ? avail : r.width - r.trailing
                let x = indent + (justify ? 0 : (avail - visW) * f)
                out.append(Placed(ct: ct, x: x, w: justify ? avail : r.width, visible: baseline + r.descent <= H + 0.5))
            }
        } else {
            // point text: each line's slot (indents + line) sits on the anchor by its paragraph's
            // alignment; the box is the slots' union and the anchor lands where it falls
            var lo = CGFloat.greatestFiniteMagnitude, hi = -CGFloat.greatestFiniteMagnitude
            for (r, _) in placed {
                let st = style(r.paragraph)
                let iL = CGFloat(st.indentLeft) * k, iR = CGFloat(st.indentRight) * k, iF = CGFloat(st.indentFirst) * k
                let indent = iL + (r.firstOfParagraph ? iF : 0)
                let slot = indent + r.width + iR
                let f = CGFloat(st.pointAlignment.lineFraction)
                let s0 = -slot * f
                let visW = r.width - r.trailing
                out.append(Placed(ct: r.ct, x: s0 + indent + (slot - indent - iR - visW) * f, w: r.width, visible: true))
                lo = min(lo, s0); hi = max(hi, s0 + slot)
            }
            if out.isEmpty { lo = 0; hi = 1 }
            if hi - lo < 1 { lo -= (1 - (hi - lo)) * CGFloat(style(0).pointAlignment.lineFraction); hi = lo + 1 }
            W = hi - lo
            for i in out.indices { out[i].x -= lo }
            anchorAlong = -lo
        }
        for ((r, baseline), p) in zip(placed, out) {
            if !p.visible { overflows = true }
            var pieceIDs: [Int] = []
            if let ct = p.ct, p.visible {
                pieces.append(Piece(ct: ct, origin: CGPoint(x: p.x, y: baseline), range: r.range, shift: r.shift))
                pieceIDs.append(pieces.count - 1)
            }
            lines.append(Line(range: r.range, rect: CGRect(x: p.x, y: baseline - r.ascent, width: p.w, height: r.ascent + r.descent),
                              baseline: baseline, ascent: r.ascent, descent: r.descent, paragraphEnd: r.paragraphEnd,
                              visible: p.visible, pieces: pieceIDs, paragraph: r.paragraph))
        }
        size = CGSize(width: W, height: H)
        pad = ceil(maxEm * 0.4 + maxShift + 2)
    }

    /// Breaks the next word with a hyphen when part of it still fits.
    func hyphenated(_ ts: CTTypesetter, _ ns: NSString, start: Int, count: Int, end: Int, width: Double) -> (count: Int, line: CTLine)? {
        let b = start + count
        var we = b
        while we < end, !CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(ns.character(at: we)) ?? " ") { we += 1 }
        guard we - b >= 5 else { return nil }
        let hy = NSAttributedString(string: "-", attributes: string.attributes(at: b, effectiveRange: nil))
        let hw = Double(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(hy), nil, nil, nil))
        let fit = start + CTTypesetterSuggestClusterBreak(ts, start, max(1, width - hw))
        guard fit > b + 1 else { return nil }
        let loc = CFStringGetHyphenationLocationBeforeIndex(ns as CFString, min(fit, we - 2), CFRange(location: b, length: we - b), 0,
                                                            CFLocaleCopyCurrent(), nil)
        guard loc != kCFNotFound, loc >= b + 2, loc <= we - 2 else { return nil }
        let s = NSMutableAttributedString(attributedString: string.attributedSubstring(from: NSRange(location: start, length: loc - start)))
        s.append(NSAttributedString(string: "-", attributes: string.attributes(at: loc - 1, effectiveRange: nil)))
        return (loc - start, CTLineCreateWithAttributedString(s))
    }

    // MARK: Vertical (basic: upright characters stacked in columns, right to left)

    private func layoutVertical() {
        let t = content
        let box = t.isParagraph ? CGSize(width: max(1, t.boxWidth!), height: max(1, t.boxHeight!)) : nil
        let ns = string.string as NSString
        struct Cell { var range: NSRange; var ct: CTLine?; var w: CGFloat; var h: CGFloat; var asc: CGFloat; var em: CGFloat }
        struct Column { var cells: [Cell]; var range: NSRange; var paragraphEnd: Bool; var lead: CGFloat; var em: CGFloat; var paragraph: Int; var first: Bool }
        var columns: [Column] = []
        // indents run along the column: left = top, right = bottom
        func indents(_ pi: Int, first: Bool) -> (CGFloat, CGFloat) {
            let st = style(pi)
            return (CGFloat(st.indentLeft + (first ? st.indentFirst : 0)) * k, CGFloat(st.indentRight) * k)
        }
        for (pi, p) in paragraphs().enumerated() {
            var cur = Column(cells: [], range: NSRange(location: p.location, length: 0), paragraphEnd: false, lead: leading(p), em: 0, paragraph: pi, first: true)
            var y: CGFloat = 0
            var i = p.location
            let end = p.location + p.length
            while i < end {
                let r = ns.rangeOfComposedCharacterSequence(at: i)
                let sub = string.attributedSubstring(from: r)
                let ct = CTLineCreateWithAttributedString(sub)
                let em = (string.attribute(Self.emKey, at: i, effectiveRange: nil) as? CGFloat) ?? CGFloat(Self.baseRun(t).size) * k
                let f = string.attribute(Self.fontKey, at: i, effectiveRange: nil) as! CTFont
                let a = CTFontGetAscent(f), d = CTFontGetDescent(f)
                let vs = em * CGFloat(CTFontGetMatrix(f).d)
                var track: CGFloat = 0
                if let tr = string.attribute(NSAttributedString.Key(kCTTrackingAttributeName as String), at: i, effectiveRange: nil) as? CGFloat { track = tr }
                let h = max(1, vs + track)
                let (top, bottom) = indents(pi, first: cur.first)
                if let box, y + h > max(1, box.height - top - bottom), !cur.cells.isEmpty {
                    columns.append(cur)
                    cur = Column(cells: [], range: NSRange(location: i, length: 0), paragraphEnd: false, lead: leading(r), em: 0, paragraph: pi, first: false)
                    y = 0
                }
                cur.cells.append(Cell(range: r, ct: ct, w: CGFloat(CTLineGetTypographicBounds(ct, nil, nil, nil)), h: h,
                                      asc: vs * a / max(a + d, 1), em: em))
                cur.range.length = r.location + r.length - cur.range.location
                cur.em = max(cur.em, em)
                y += h
                i = r.location + r.length
            }
            cur.paragraphEnd = true
            if cur.em == 0 { cur.em = CGFloat(Self.baseRun(t).size) * k }
            columns.append(cur)
        }
        // column advances: leading, plus space after + space before between paragraphs
        let advances = columns.indices.map { ci -> CGFloat in
            var a = max(columns[ci].lead, 1)
            if ci > 0, columns[ci].paragraph != columns[ci - 1].paragraph {
                a += CGFloat(style(columns[ci - 1].paragraph).spaceAfter + style(columns[ci].paragraph).spaceBefore) * k
            }
            return a
        }
        let totalW = columns.isEmpty ? 1 : columns.dropFirst().indices.reduce(columns[0].em) { $0 + advances[$1] }
        let W = box?.width ?? max(1, totalW)
        let colHeights = columns.map { $0.cells.reduce(0) { $0 + $1.h } }
        // where each column starts: in a box by its paragraph's alignment between the indents;
        // point text lines its columns up on one anchor, like horizontal point text
        var tops: [CGFloat] = []
        let H: CGFloat
        if let box {
            H = box.height
            for (ci, c) in columns.enumerated() {
                let (top, bottom) = indents(c.paragraph, first: c.first)
                let f = CGFloat(style(c.paragraph).alignment.lineFraction)
                tops.append(top + (max(1, H - top - bottom) - colHeights[ci]) * f)
            }
        } else {
            var lo = CGFloat.greatestFiniteMagnitude, hi = -CGFloat.greatestFiniteMagnitude
            for (ci, c) in columns.enumerated() {
                let (top, bottom) = indents(c.paragraph, first: c.first)
                let slot = top + colHeights[ci] + bottom
                let f = CGFloat(style(c.paragraph).pointAlignment.lineFraction)
                let s0 = -slot * f
                tops.append(s0 + top)
                lo = min(lo, s0); hi = max(hi, s0 + slot)
            }
            if tops.isEmpty { lo = 0; hi = 1 }
            if hi - lo < 1 { lo -= (1 - (hi - lo)) * CGFloat(style(0).pointAlignment.lineFraction); hi = lo + 1 }
            H = hi - lo
            for i in tops.indices { tops[i] -= lo }
            anchorAlong = -lo
        }
        var x = W - (columns.first?.em ?? 0) / 2
        var maxEm: CGFloat = 0
        for (ci, c) in columns.enumerated() {
            if ci > 0 { x -= advances[ci] }
            let visible = box == nil || x - c.em / 2 >= -0.5
            if !visible { overflows = true }
            var y = tops[ci]
            var ids: [Int] = []
            for cell in c.cells {
                if visible, let ct = cell.ct {
                    pieces.append(Piece(ct: ct, origin: CGPoint(x: x - cell.w / 2, y: y + cell.asc), range: cell.range, shift: cell.range.location))
                    ids.append(pieces.count - 1)
                }
                y += cell.h
            }
            maxEm = max(maxEm, c.em)
            lines.append(Line(range: c.range, rect: CGRect(x: x - c.em / 2, y: tops[ci], width: c.em, height: max(colHeights[ci], c.em)),
                              baseline: x, ascent: c.em / 2, descent: c.em / 2, paragraphEnd: c.paragraphEnd, visible: visible, pieces: ids,
                              paragraph: c.paragraph))
        }
        size = CGSize(width: W, height: H)
        pad = ceil(maxEm * 0.4 + 2)
    }

    // MARK: Anchor

    /// The point that stays put while point text is typed or restyled, content px: the first
    /// baseline at the alignment edge (Photoshop's text anchor). Vertical: top of the first column.
    /// Point text: where its paragraphs line up (they may align differently); paragraph text:
    /// the first paragraph's alignment edge.
    public var anchor: CGPoint {
        if content.path != nil { return .zero }          // the path or shape stays where it is
        let f = CGFloat(style(0).alignment.lineFraction)
        if vertical {
            let x = lines.first.map { $0.rect.midX } ?? size.width
            return CGPoint(x: x, y: content.isParagraph ? size.height * f : anchorAlong)
        }
        let y = lines.first?.baseline ?? 0
        return CGPoint(x: content.isParagraph ? size.width * f : anchorAlong, y: y)
    }

    // MARK: Caret, selection, hit testing

    /// The line the caret at `index` sits on.
    public func lineIndex(for index: Int) -> Int {
        for (i, l) in lines.enumerated() {
            let end = l.range.location + l.range.length
            if index >= l.range.location && index < end { return i }
            if index == end && (l.paragraphEnd || i == lines.count - 1) { return i }
        }
        return max(0, lines.count - 1)
    }

    private func pieceOffset(_ l: Line, _ index: Int) -> CGFloat? {
        guard let pid = l.pieces.first else { return nil }
        let p = pieces[pid]
        return p.origin.x + CTLineGetOffsetForStringIndex(p.ct, index - p.shift, nil)
    }

    /// The caret at `index` as a segment (content px): vertical bar for horizontal type,
    /// horizontal bar for vertical type.
    public func caret(at index: Int) -> (CGPoint, CGPoint) {
        guard !lines.isEmpty else { return (.zero, CGPoint(x: 0, y: 10)) }
        if let along { return along.caret(at: index) }
        let l = lines[lineIndex(for: index)]
        if vertical {
            var y = l.rect.minY
            for pid in l.pieces {
                let p = pieces[pid]
                if p.range.location >= index { y = p.origin.y - (p.origin.y - cellTop(pid)); break }
                y = cellBottom(pid)
            }
            return (CGPoint(x: l.rect.minX, y: y), CGPoint(x: l.rect.maxX, y: y))
        }
        let x = pieceOffset(l, index) ?? alignedEmptyX(l)
        return (CGPoint(x: x, y: l.baseline - l.ascent), CGPoint(x: x, y: l.baseline + l.descent))
    }

    private func alignedEmptyX(_ l: Line) -> CGFloat {
        l.rect.minX
    }

    private func cellTop(_ pid: Int) -> CGFloat {
        let p = pieces[pid]
        var a: CGFloat = 0
        _ = CTLineGetTypographicBounds(p.ct, &a, nil, nil)
        let em = (string.attribute(Self.emKey, at: p.range.location, effectiveRange: nil) as? CGFloat) ?? a
        let f = string.attribute(Self.fontKey, at: p.range.location, effectiveRange: nil) as! CTFont
        let asc = em * CGFloat(CTFontGetMatrix(f).d) * CTFontGetAscent(f) / max(CTFontGetAscent(f) + CTFontGetDescent(f), 1)
        return p.origin.y - asc
    }

    private func cellBottom(_ pid: Int) -> CGFloat {
        let next = pid + 1
        if next < pieces.count, let l = lines.first(where: { $0.pieces.contains(pid) }), l.pieces.contains(next) { return cellTop(next) }
        let p = pieces[pid]
        let em = (string.attribute(Self.emKey, at: p.range.location, effectiveRange: nil) as? CGFloat) ?? 10
        let f = string.attribute(Self.fontKey, at: p.range.location, effectiveRange: nil) as! CTFont
        return cellTop(pid) + em * CGFloat(CTFontGetMatrix(f).d)
    }

    /// Highlight rectangles for a selection, content px.
    public func selectionRects(_ r: NSRange) -> [CGRect] {
        guard r.length > 0 else { return [] }
        if along != nil { return selectionShapes(r).map { VectorPath.polygon($0).bounds } }
        let s = r.location, e = r.location + r.length
        var out: [CGRect] = []
        for l in lines where l.visible {
            let ls = l.range.location, le = ls + l.range.length
            let a = max(s, ls), b = min(e, le)
            let continues = e > le && s <= le
            guard a < b || (continues && a <= b) else { continue }
            if vertical {
                let ys = caret(at: a).0.y
                let ye = continues ? l.rect.maxY : caret(at: b).0.y
                out.append(CGRect(x: l.rect.minX, y: ys, width: l.rect.width, height: max(1, ye - ys)))
            } else {
                let xa = pieceOffset(l, a) ?? l.rect.minX
                var xb = pieceOffset(l, b) ?? l.rect.minX
                if continues { xb = max(xb, l.rect.maxX) + (l.range.length == 0 ? l.ascent * 0.3 : 0) }
                out.append(CGRect(x: xa, y: l.baseline - l.ascent, width: max(1, xb - xa), height: l.ascent + l.descent))
            }
        }
        return out
    }

    /// The caret index nearest a content point.
    public func index(at p: CGPoint) -> Int {
        if let along { return along.index(at: p) }
        let vis = lines.filter(\.visible)
        guard !vis.isEmpty else { return 0 }
        if vertical {
            let l = vis.min { abs($0.rect.midX - p.x) < abs($1.rect.midX - p.x) }!
            var best = l.range.location, bestD = CGFloat.greatestFiniteMagnitude
            for i in l.range.location...(l.range.location + l.range.length) {
                let y = caret(at: i).0.y
                if abs(y - p.y) < bestD { bestD = abs(y - p.y); best = i }
            }
            return best
        }
        // pieces of one line either side of a gap in a shape are as near up and down: the nearest across
        let l = vis.min { (dist($0, p.y), across($0, p.x)) < (dist($1, p.y), across($1, p.x)) }!
        return index(in: l, x: p.x)
    }

    private func dist(_ l: Line, _ y: CGFloat) -> CGFloat {
        let top = l.baseline - l.ascent, bottom = l.baseline + l.descent
        return y < top ? top - y : y > bottom ? y - bottom : 0
    }

    private func across(_ l: Line, _ x: CGFloat) -> CGFloat { max(l.rect.minX - x, x - l.rect.maxX, 0) }

    private func index(in l: Line, x: CGFloat) -> Int {
        guard let pid = l.pieces.first else { return l.range.location }
        let pc = pieces[pid]
        var i = CTLineGetStringIndexForPosition(pc.ct, CGPoint(x: x - pc.origin.x, y: 0)) + pc.shift
        let end = l.range.location + l.range.length
        i = min(max(i, l.range.location), end)
        if !l.paragraphEnd, i == end, l.range.length > 0 { i = end - 1 }
        return i
    }

    /// ↑ / ↓: the index on the line `delta` lines away, near `x` (content px; nil = the caret's).
    public func index(from index: Int, lines delta: Int, x: CGFloat? = nil) -> Int {
        guard !lines.isEmpty else { return index }
        let li = lineIndex(for: index), j = li + delta
        if j < 0 { return 0 }
        if j >= lines.count { return length }
        if vertical {
            let y = caret(at: index).0.y
            return self.index(at: CGPoint(x: lines[j].rect.midX, y: y))
        }
        return self.index(in: lines[j], x: x ?? caret(at: index).0.x)
    }

    /// Start and end of the line holding `index` (end stops before a soft break's space).
    public func lineBounds(_ index: Int) -> (Int, Int) {
        guard !lines.isEmpty else { return (0, 0) }
        let l = lines[lineIndex(for: index)]
        var end = l.range.location + l.range.length
        if !l.paragraphEnd, l.range.length > 0 { end -= 1 }
        return (l.range.location, end)
    }

    // MARK: Drawing

    /// Sharp and None stand each line on the nearest whole canvas pixel, as Photoshop does (measured on the
    /// pixels it keeps in its files: across, letters stay where they fall, and Smooth moves in neither
    /// direction). nil: the lines stay where the layout has them.
    func lineSnap(_ m: CGAffineTransform) -> ((CGFloat) -> CGFloat)? {
        guard content.antiAlias == .sharp || content.antiAlias == .none, !vertical, along == nil, content.warp == nil,
              let (k, t) = Self.down(m) else { return nil }
        // halfway goes the way the lines run, so a turned or flipped canvas has them in the same places
        return { y in let v = y * k + t; return ((k > 0 ? (v + 0.5).rounded(.down) : (v - 0.5).rounded(.up)) - t) / k }
    }

    /// Where a height in the content falls along the canvas axis the lines are stacked on: y × scale +
    /// offset. nil: turned by other than quarter turns, or skewed.
    static func down(_ m: CGAffineTransform) -> (scale: CGFloat, offset: CGFloat)? {
        if abs(m.b) < 1e-9, abs(m.c) < 1e-9, abs(m.a) > 1e-6, abs(m.d) > 1e-6 { return (m.d, m.ty) }
        if abs(m.a) < 1e-9, abs(m.d) < 1e-9, abs(m.b) > 1e-6, abs(m.c) > 1e-6 { return (m.c, m.tx) }
        return nil
    }

    /// Draws the visible lines into a y-up context whose user space is content px with
    /// y flipped: a content point (x, y) lands at (x, flipHeight − y). `placed`: content px to canvas px
    /// where the letters will stand, for the anti-alias modes that keep their lines on whole pixels.
    public func draw(in ctx: CGContext, flipHeight H: CGFloat, placed: CGAffineTransform? = nil) {
        ctx.saveGState()
        ctx.setShouldAntialias(content.antiAlias != .none)
        ctx.setAllowsFontSmoothing(false)
        let hard = content.antiAlias == .none, snap = placed.flatMap(lineSnap)
        ctx.setShouldSubpixelPositionFonts(!hard)
        // left on, letters stand on whole pixels: up to a pixel below where the layout (and Convert to Shape) has them
        ctx.setShouldSubpixelQuantizeFonts(hard)
        ctx.textMatrix = .identity
        if let along { along.draw(in: ctx, flipHeight: H) }
        for p in pieces {
            for run in CTLineGetGlyphRuns(p.ct) as! [CTRun] {
                let attrs = CTRunGetAttributes(run) as NSDictionary
                let shift = (attrs[Self.shiftKey.rawValue] as? CGFloat) ?? 0
                let base = p.origin.y - shift, y = H - (snap?(base) ?? base)
                ctx.textMatrix = CTRunGetTextMatrix(run)                 // its Horizontal and Vertical Scale and Faux Italic
                ctx.textPosition = CGPoint(x: p.origin.x, y: y)
                CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
                let under = attrs[Self.underlineKey.rawValue] != nil, strike = attrs[Self.strikeKey.rawValue] != nil
                guard under || strike, let font = attrs[kCTFontAttributeName as String] else { continue }
                let f = font as! CTFont
                let n = CTRunGetGlyphCount(run)
                guard n > 0 else { continue }
                let first = Self.positions(run, CFRange(location: 0, length: 1))[0]
                let w = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
                let th = max(CTFontGetUnderlineThickness(f), CTFontGetSize(f) / 18)
                if let c = attrs[kCTForegroundColorAttributeName as String] { ctx.setFillColor(c as! CGColor) }
                if under {
                    ctx.fill(CGRect(x: p.origin.x + first.x, y: y + CTFontGetUnderlinePosition(f) - th / 2, width: w, height: th))
                }
                if strike {
                    ctx.fill(CGRect(x: p.origin.x + first.x, y: y + CTFontGetXHeight(f) / 2 - th / 2, width: w, height: th))
                }
            }
        }
        ctx.restoreGState()
    }

    /// Where a run's glyphs stand on its line. Core Text gives the positions before the run's own
    /// matrix (Horizontal and Vertical Scale, Faux Italic); the advances have it already.
    static func positions(_ run: CTRun, _ range: CFRange) -> [CGPoint] {
        let n = range.length
        guard n > 0 else { return [] }
        var p = [CGPoint](repeating: .zero, count: n)
        CTRunGetPositions(run, range, &p)
        var m = CTRunGetTextMatrix(run)
        m.tx = 0; m.ty = 0
        return m.isIdentity ? p : p.map { $0.applying(m) }
    }

    // MARK: Outlines

    /// Glyph outlines in content px (top-left origin, y down), one path per glyph, plus
    /// underline/strikethrough bars. For Create Work Path and Convert to Shape.
    public func glyphPaths() -> [CGPath] {
        if let along { return along.glyphPaths() }
        var out: [CGPath] = []
        for p in pieces {
            for run in CTLineGetGlyphRuns(p.ct) as! [CTRun] {
                let attrs = CTRunGetAttributes(run) as NSDictionary
                guard let fo = attrs[kCTFontAttributeName as String] else { continue }
                let f = fo as! CTFont
                let shift = (attrs[Self.shiftKey.rawValue] as? CGFloat) ?? 0
                let n = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: n)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                let pos = Self.positions(run, CFRange(location: 0, length: n))
                for i in 0..<n {
                    var m = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: p.origin.x + pos[i].x, ty: p.origin.y - shift - pos[i].y)
                    if let gp = CTFontCreatePathForGlyph(f, glyphs[i], &m), !gp.isEmpty { out.append(gp) }
                }
                let under = attrs[Self.underlineKey.rawValue] != nil, strike = attrs[Self.strikeKey.rawValue] != nil
                if (under || strike), n > 0 {
                    let w = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
                    let th = max(CTFontGetUnderlineThickness(f), CTFontGetSize(f) / 18)
                    let base = p.origin.y - shift
                    if under { out.append(CGPath(rect: CGRect(x: p.origin.x + pos[0].x, y: base - CTFontGetUnderlinePosition(f) - th / 2, width: w, height: th), transform: nil)) }
                    if strike { out.append(CGPath(rect: CGRect(x: p.origin.x + pos[0].x, y: base - CTFontGetXHeight(f) / 2 - th / 2, width: w, height: th), transform: nil)) }
                }
            }
        }
        return out
    }

    /// The outlines as an editable path: each glyph's contours with its counters subtracted.
    public func outline() -> VectorPath { Self.vectorPath(glyphs: glyphPaths()) }

    /// Glyph paths → `VectorPath`. Every contour becomes a subpath; within a glyph the largest
    /// contour combines and contours wound the other way (counters, like the hole in “o”)
    /// subtract, ordered outside-in so islands inside counters come back.
    public static func vectorPath(glyphs: [CGPath]) -> VectorPath {
        var out = VectorPath()
        for g in glyphs {
            let subs = subpaths(of: g)
            guard !subs.isEmpty else { continue }
            let areas = subs.map(signedArea)
            let order = subs.indices.sorted { abs(areas[$0]) > abs(areas[$1]) }
            let outer = areas[order[0]] >= 0
            for i in order {
                var s = subs[i]
                s.operation = (areas[i] >= 0) == outer ? .combine : .subtract
                out.subpaths.append(s)
            }
        }
        return out
    }

    /// A CGPath's contours as closed subpaths (quadratics raised to cubics).
    public static func subpaths(of path: CGPath) -> [VectorPath.Subpath] {
        var subs: [VectorPath.Subpath] = []
        var nodes: [PathNode] = []
        var start = CGPoint.zero, cur = CGPoint.zero
        func finish(closed: Bool) {
            if nodes.count > 1, closed, let f = nodes.first, let l = nodes.last, hypot(f.anchor.x - l.anchor.x, f.anchor.y - l.anchor.y) < 1e-6 {
                nodes[0].inHandle = l.inHandle
                nodes.removeLast()
            }
            if nodes.count > 1 { subs.append(VectorPath.Subpath(nodes: nodes, closed: closed)) }
            nodes = []
        }
        path.applyWithBlock { el in
            let e = el.pointee, p = e.points
            switch e.type {
            case .moveToPoint:
                finish(closed: true)
                start = p[0]; cur = p[0]
                nodes = [PathNode(p[0])]
            case .addLineToPoint:
                nodes.append(PathNode(p[0])); cur = p[0]
            case .addQuadCurveToPoint:
                let c1 = CGPoint(x: cur.x + 2 / 3 * (p[0].x - cur.x), y: cur.y + 2 / 3 * (p[0].y - cur.y))
                let c2 = CGPoint(x: p[1].x + 2 / 3 * (p[0].x - p[1].x), y: p[1].y + 2 / 3 * (p[0].y - p[1].y))
                if !nodes.isEmpty { nodes[nodes.count - 1].outHandle = c1 }
                nodes.append(PathNode(p[1], in: c2)); cur = p[1]
            case .addCurveToPoint:
                if !nodes.isEmpty { nodes[nodes.count - 1].outHandle = p[0] }
                nodes.append(PathNode(p[2], in: p[1])); cur = p[2]
            case .closeSubpath:
                finish(closed: true); cur = start
            @unknown default: break
            }
        }
        finish(closed: true)
        return subs
    }

    /// Shoelace area over anchors and handles (sign = winding direction).
    static func signedArea(_ s: VectorPath.Subpath) -> CGFloat {
        var pts: [CGPoint] = []
        for (i, n) in s.nodes.enumerated() {
            if i > 0 { pts.append(s.nodes[i - 1].outHandle); pts.append(n.inHandle) }
            pts.append(n.anchor)
        }
        if let l = s.nodes.last, let f = s.nodes.first { pts.append(l.outHandle); pts.append(f.inHandle) }
        var a: CGFloat = 0
        for i in pts.indices { let p = pts[i], q = pts[(i + 1) % pts.count]; a += p.x * q.y - q.x * p.y }
        return a / 2
    }
}
