import CoreGraphics
import CoreText
import Foundation

// The two layouts that follow a path: letters standing along it, and lines wrapped inside a
// closed shape.

/// One line of type along a path: every letter with its own place and turn.
struct PathLine {
    /// A letter (with the marks on it): a stretch of one Core Text run.
    struct Letter {
        let run: CTRun
        let glyphs: CFRange
        /// Its place in the text.
        let range: NSRange
        /// From the start of the text, along the line, px.
        let from: CGFloat
        let to: CGFloat
        /// Where the run's zero goes, from the letter's middle on the path (y down).
        let origin: CGPoint
        /// Added to the path's direction (vertical type is turned against it).
        let turn: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let visible: Bool
    }

    let ruler: PathRuler
    let flipped: Bool
    /// Arc length of the first mark, and between the marks.
    let start: CGFloat
    let room: CGFloat
    /// Where the text starts after the first mark (its alignment).
    let offset: CGFloat
    let letters: [Letter]
    let length: Int
    let ascent: CGFloat
    let descent: CGFloat
    /// Everything it draws, content px.
    private(set) var reach: CGRect = .null

    init(ruler: PathRuler, flipped: Bool, start: CGFloat, room: CGFloat, offset: CGFloat, letters: [Letter], length: Int, ascent: CGFloat, descent: CGFloat) {
        self.ruler = ruler; self.flipped = flipped; self.start = start; self.room = room; self.offset = offset
        self.letters = letters; self.length = length; self.ascent = ascent; self.descent = descent
        for l in letters where l.visible {
            let grow = (l.ascent + l.descent) * 0.4 + 2 + abs(Self.shift(l.run))
            for q in quad(l.from, l.to, up: l.ascent + grow, down: l.descent + grow) { reach = reach.union(CGRect(x: q.x - grow, y: q.y - grow, width: grow * 2, height: grow * 2)) }
        }
    }

    static func attributes(_ run: CTRun) -> NSDictionary { CTRunGetAttributes(run) as NSDictionary }
    static func shift(_ run: CTRun) -> CGFloat { (attributes(run)[TypeLayout.shiftKey.rawValue] as? CGFloat) ?? 0 }

    /// The place `d` px after the text's start: a point on the path and the way the text runs.
    func place(_ d: CGFloat) -> (point: CGPoint, angle: CGFloat) {
        guard flipped else { return ruler.point(at: start + offset + d) }
        let q = ruler.point(at: start + room - offset - d)
        return (q.point, q.angle + .pi)
    }

    /// A point off the path there: `up` px to the letters' side.
    private func off(_ d: CGFloat, up: CGFloat) -> CGPoint {
        let q = place(d)
        return CGPoint(x: q.point.x + sin(q.angle) * up, y: q.point.y - cos(q.angle) * up)
    }

    private func quad(_ a: CGFloat, _ b: CGFloat, up: CGFloat, down: CGFloat) -> [CGPoint] {
        [off(a, up: up), off(b, up: up), off(b, up: -down), off(a, up: -down)]
    }

    /// Distance along the text to the caret at `index`.
    func distance(to index: Int) -> CGFloat {
        var last: CGFloat = 0
        for l in letters where l.visible {
            if index <= l.range.location { return l.from }
            let end = l.range.location + l.range.length
            if index < end { return l.from + (l.to - l.from) * CGFloat(index - l.range.location) / CGFloat(l.range.length) }
            last = l.to
        }
        return last
    }

    func caret(at index: Int) -> (CGPoint, CGPoint) {
        let d = distance(to: index)
        return (off(d, up: ascent), off(d, up: -descent))
    }

    func shapes(_ r: NSRange) -> [[CGPoint]] {
        letters.filter { $0.visible && NSIntersectionRange($0.range, r).length > 0 }.map { l in
            let a = distance(to: max(r.location, l.range.location)), b = distance(to: min(r.location + r.length, l.range.location + l.range.length))
            return quad(a, max(b, l.to < b ? l.to : b), up: ascent, down: descent)
        }
    }

    func index(at p: CGPoint) -> Int {
        guard let last = letters.last(where: \.visible) else { return 0 }
        let near = ruler.nearest(to: p).distance
        var d = flipped ? start + room - offset - near : near - start - offset
        if ruler.closed, ruler.length > 0 {
            // the turn that lands nearest the text
            let mid = last.to / 2
            d -= ((d - mid) / ruler.length).rounded() * ruler.length
        }
        for l in letters where l.visible {
            if d < (l.from + l.to) / 2 { return l.range.location }
            if d < l.to { return l.range.location + l.range.length }
        }
        return last.range.location + last.range.length
    }

    /// On the letters (or, with none yet, by the caret).
    func hit(_ p: CGPoint, slack: CGFloat) -> Bool {
        if !letters.contains(where: \.visible) {
            let c = caret(at: 0)
            return p.distance(to: CGPoint(x: (c.0.x + c.1.x) / 2, y: (c.0.y + c.1.y) / 2)) < (ascent + descent) / 2 + slack
        }
        return letters.contains { l in
            l.visible && VectorPath.polygon(quad(l.from - slack, l.to + slack, up: ascent + slack, down: descent + slack)).cgPath.contains(p)
        }
    }

    func draw(in ctx: CGContext, flipHeight H: CGFloat) {
        for l in letters where l.visible {
            let q = place((l.from + l.to) / 2)
            ctx.saveGState()
            ctx.translateBy(x: q.point.x, y: H - q.point.y)
            ctx.rotate(by: -(q.angle + l.turn))
            let up = Self.shift(l.run) - l.origin.y
            ctx.textMatrix = CTRunGetTextMatrix(l.run)
            ctx.textPosition = CGPoint(x: l.origin.x, y: up)
            CTRunDraw(l.run, ctx, l.glyphs)
            let bars = Self.bars(l)
            if !bars.isEmpty {
                if let c = Self.attributes(l.run)[kCTForegroundColorAttributeName as String] { ctx.setFillColor(c as! CGColor) }
                for b in bars { ctx.fill(CGRect(x: b.minX, y: up + b.minY, width: b.width, height: b.height)) }
            }
            ctx.restoreGState()
        }
    }

    /// Underline and strikethrough under one letter, y up from its baseline.
    private static func bars(_ l: Letter) -> [CGRect] {
        let a = attributes(l.run)
        let under = a[TypeLayout.underlineKey.rawValue] != nil, strike = a[TypeLayout.strikeKey.rawValue] != nil
        guard under || strike, l.turn == 0, let fo = a[kCTFontAttributeName as String] else { return [] }
        let f = fo as! CTFont
        let th = max(CTFontGetUnderlineThickness(f), CTFontGetSize(f) / 18), w = l.to - l.from
        var out: [CGRect] = []
        if under { out.append(CGRect(x: -w / 2, y: CTFontGetUnderlinePosition(f) - th / 2, width: w, height: th)) }
        if strike { out.append(CGRect(x: -w / 2, y: CTFontGetXHeight(f) / 2 - th / 2, width: w, height: th)) }
        return out
    }

    func glyphPaths() -> [CGPath] {
        var out: [CGPath] = []
        for l in letters where l.visible {
            guard let fo = Self.attributes(l.run)[kCTFontAttributeName as String] else { continue }
            let f = fo as! CTFont, n = l.glyphs.length
            let q = place((l.from + l.to) / 2), up = Self.shift(l.run) - l.origin.y
            // letter space (y up from the baseline) to content px
            let toContent = CGAffineTransform(translationX: q.point.x, y: q.point.y).rotated(by: q.angle + l.turn).scaledBy(x: 1, y: -1)
            var g = [CGGlyph](repeating: 0, count: n)
            CTRunGetGlyphs(l.run, l.glyphs, &g)
            let pos = TypeLayout.positions(l.run, l.glyphs)
            for i in 0..<n {
                var m = CGAffineTransform(translationX: l.origin.x + pos[i].x, y: up + pos[i].y).concatenating(toContent)
                if let p = CTFontCreatePathForGlyph(f, g[i], &m), !p.isEmpty { out.append(p) }
            }
            for b in Self.bars(l) {
                var m = toContent
                out.append(CGPath(rect: CGRect(x: b.minX, y: up + b.minY, width: b.width, height: b.height), transform: &m))
            }
        }
        return out
    }
}

extension TypeLayout {
    /// The point is on the text: in its box, or on the letters along a path.
    public func hit(_ p: CGPoint, slack: CGFloat) -> Bool {
        along?.hit(p, slack: slack) ?? CGRect(origin: .zero, size: size).insetBy(dx: -slack, dy: -slack).contains(p)
    }

    /// The highlight for a selection as outlines (upright boxes, or turned with the letters on a path).
    public func selectionShapes(_ r: NSRange) -> [[CGPoint]] {
        if let along { return r.length > 0 ? along.shapes(r) : [] }
        return selectionRects(r).map { [CGPoint(x: $0.minX, y: $0.minY), CGPoint(x: $0.maxX, y: $0.minY), CGPoint(x: $0.maxX, y: $0.maxY), CGPoint(x: $0.minX, y: $0.maxY)] }
    }

    /// Path Selection's marks on a type path, content px: the start, the middle and the end of
    /// the stretch the text may use, in the direction the text runs, with that direction (radians).
    public var pathMarks: (start: (CGPoint, CGFloat), middle: (CGPoint, CGFloat), end: (CGPoint, CGFloat))? {
        guard let a = along else { return nil }
        let s = a.place(-a.offset), e = a.place(a.room - a.offset)
        // the middle mark sits in the middle of the text's stretch
        let m = a.place(a.room / 2 - a.offset)
        return ((s.point, s.angle), (m.point, m.angle), (e.point, e.angle))
    }

    // MARK: On a path

    func layoutOnPath() {
        guard let tp = content.path, let sub = tp.line else { return }
        let ruler = PathRuler(sub)
        size = TextContent.pathBox(tp.path)
        let a = ruler.distance(at: tp.start), b = ruler.distance(at: tp.end)
        let room = max(0, sub.closed ? min(b - a, ruler.length) : b - a)
        let paras = paragraphs(), p = paras[0]
        var letters: [PathLine.Letter] = [], width: CGFloat = 0, ink: CGFloat = 0, asc: CGFloat = 0, desc: CGFloat = 0
        let st = style(0)
        struct Loose { var run: CTRun; var glyphs: CFRange; var range: NSRange; var from: CGFloat; var to: CGFloat; var origin: CGPoint; var turn: CGFloat; var asc: CGFloat; var desc: CGFloat }
        var loose: [Loose] = []
        let ns = string.string as NSString
        if p.length > 0, vertical {
            // vertical type: letters turned a quarter back, following one another down the path
            var i = p.location
            while i < p.location + p.length {
                let r = ns.rangeOfComposedCharacterSequence(at: i)
                let ct = CTLineCreateWithAttributedString(string.attributedSubstring(from: r))
                let f = string.attribute(Self.fontKey, at: i, effectiveRange: nil) as! CTFont
                let em = ((string.attribute(Self.emKey, at: i, effectiveRange: nil) as? CGFloat) ?? 10) * CGFloat(CTFontGetMatrix(f).d)
                let track = (string.attribute(NSAttributedString.Key(kCTTrackingAttributeName as String), at: i, effectiveRange: nil) as? CGFloat) ?? 0
                let h = max(1, em + track), w = CGFloat(CTLineGetTypographicBounds(ct, nil, nil, nil)) - track
                let fa = CTFontGetAscent(f), fd = CTFontGetDescent(f)
                for run in CTLineGetGlyphRuns(ct) as! [CTRun] {
                    loose.append(Loose(run: run, glyphs: CFRange(location: 0, length: CTRunGetGlyphCount(run)), range: r, from: width, to: width + h,
                                       origin: CGPoint(x: -w / 2, y: em * fa / max(fa + fd, 1) - h / 2), turn: -.pi / 2, asc: em / 2, desc: em / 2))
                }
                asc = max(asc, em / 2); desc = max(desc, em / 2)
                width += h
                if ns.character(at: r.location) != 32 { ink = width }
                i = r.location + r.length
            }
        } else if p.length > 0 {
            var line = CTLineCreateWithAttributedString(string.attributedSubstring(from: p))
            let natural = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            if st.alignment == .justifyAll, natural < room, let j = CTLineCreateJustifiedLine(line, 1, Double(room)) { line = j }
            width = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, nil))
            ink = width - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let n = CTRunGetGlyphCount(run)
                guard n > 0 else { continue }
                var adv = [CGSize](repeating: .zero, count: n), idx = [CFIndex](repeating: 0, count: n)
                let all = CFRange(location: 0, length: 0)
                let pos = Self.positions(run, CFRange(location: 0, length: n))
                CTRunGetAdvances(run, all, &adv); CTRunGetStringIndices(run, all, &idx)
                let rr = CTRunGetStringRange(run), runEnd = rr.location + rr.length
                var ra: CGFloat = 0, rd: CGFloat = 0
                _ = CTRunGetTypographicBounds(run, all, &ra, &rd, nil)
                var i = 0
                while i < n {
                    var j = i + 1
                    // marks (no width of their own) and the other glyphs of a character go with it
                    while j < n, adv[j].width == 0 || idx[j] == idx[i] { j += 1 }
                    let from = pos[i].x, to = from + adv[i..<j].reduce(0) { $0 + $1.width }
                    let later = idx.filter { $0 > idx[i] }.min() ?? runEnd
                    let mid = (from + to) / 2
                    loose.append(Loose(run: run, glyphs: CFRange(location: i, length: j - i), range: NSRange(location: p.location + idx[i], length: max(1, later - idx[i])),
                                       from: from, to: to, origin: CGPoint(x: -mid, y: 0), turn: 0, asc: ra, desc: rd))
                    i = j
                }
            }
        } else {
            (asc, desc) = emptyMetrics(at: 0)
            if vertical { let h = (asc + desc) / 2; asc = h; desc = h }
        }
        // like a line in a box: between the marks by its alignment, and from the first mark when it doesn't fit
        let f = CGFloat(st.alignment.lineFraction)
        let lead = CGFloat(st.indentLeft + st.indentFirst) * k, tail = CGFloat(st.indentRight) * k
        let offset = lead + max(0, room - lead - tail - ink) * f
        var fits = true
        for l in loose {
            let space = ns.length > l.range.location && ns.character(at: l.range.location) == 32
            if fits, l.to + offset > room - tail + 0.5, !space { fits = false }
            letters.append(PathLine.Letter(run: l.run, glyphs: l.glyphs, range: l.range, from: l.from, to: l.to, origin: l.origin, turn: l.turn, ascent: l.asc, descent: l.desc, visible: fits))
        }
        // a path holds one line: what comes after a return doesn't show
        overflows = !fits || paras.count > 1
        let line = PathLine(ruler: ruler, flipped: tp.flipped, start: a, room: room, offset: offset, letters: letters, length: p.length, ascent: asc, descent: desc)
        along = line
        for (i, r) in paras.enumerated() {
            lines.append(Line(range: r, rect: CGRect(origin: .zero, size: size), baseline: 0, ascent: asc, descent: desc, paragraphEnd: true, visible: i == 0, pieces: [], paragraph: i))
        }
        pad = 2
    }

    // MARK: Inside a shape

    /// A paragraph's indents, px.
    private func indents(_ p: Int, first: Bool) -> (CGFloat, CGFloat) {
        let st = style(p)
        return (CGFloat(st.indentLeft + (first ? st.indentFirst : 0)) * k, CGFloat(st.indentRight) * k)
    }

    private func reach() -> CGFloat {
        var em: CGFloat = 0, up: CGFloat = 0
        let all = NSRange(location: 0, length: string.length)
        string.enumerateAttribute(Self.emKey, in: all) { v, _, _ in em = max(em, (v as? CGFloat) ?? 0) }
        string.enumerateAttribute(Self.shiftKey, in: all) { v, _, _ in up = max(up, abs((v as? CGFloat) ?? 0)) }
        if em == 0 { em = CGFloat(Self.baseRun(content).size) * k }
        return ceil(em * 0.4 + up + 2)
    }

    func layoutInShape() {
        guard let shape = content.contentPath else { return }
        let W = CGFloat(max(1, content.boxWidth!)), H = CGFloat(max(1, content.boxHeight!))
        size = CGSize(width: W, height: H)
        pad = reach()
        let room = ShapeRoom(shape)
        let ts = CTTypesetterCreateWithAttributedString(string as CFAttributedString), ns = string.string as NSString
        var y: CGFloat?                 // the last baseline
        var full = false                // no room left: the rest doesn't show
        func hide(_ r: NSRange, _ p: Int) {
            overflows = overflows || r.length > 0
            lines.append(Line(range: r, rect: CGRect(x: 0, y: H, width: 0, height: 0), baseline: H, ascent: 0, descent: 0, paragraphEnd: true, visible: false, pieces: [], paragraph: p))
        }
        for (pi, p) in paragraphs().enumerated() {
            let st = style(pi), end = p.location + p.length
            if full { hide(p, pi); continue }
            var start = p.location, first = true
            var gap: CGFloat = pi > 0 ? CGFloat(style(pi - 1).spaceAfter + st.spaceBefore) * k : 0
            repeat {
                // how tall the next line is
                var a: CGFloat = 0, d: CGFloat = 0
                if p.length == 0 { (a, d) = emptyMetrics(at: p.location) } else {
                    let trial = max(1, min(CTTypesetterSuggestLineBreak(ts, start, Double(W)), end - start))
                    _ = CTLineGetTypographicBounds(CTTypesetterCreateLine(ts, CFRange(location: start, length: trial)), &a, &d, nil)
                }
                let step: CGFloat
                var base: CGFloat
                if let y { step = max(1, leading(NSRange(location: start, length: p.length == 0 ? 0 : 1))); base = y + step + gap } else { step = max(1, (a + d) / 16); base = a }
                gap = 0
                var set = false
                // a word wider than the shape anywhere below is broken; one that fits further down waits for it
                let word = p.length == 0 ? 0 : wordWidth(ts, ns, start, end)
                while !set, base + d <= H + 0.5 {
                    let (iL, iR) = indents(pi, first: first)
                    for span in room.spans(base - a, base + d) {
                        let x0 = span.lowerBound + iL, avail = span.upperBound - iR - x0
                        guard avail > (a + d) * 0.25 else { continue }
                        if p.length == 0 {
                            let x = x0 + avail * CGFloat(st.alignment.lineFraction)
                            lines.append(Line(range: p, rect: CGRect(x: x, y: base - a, width: 0, height: a + d), baseline: base, ascent: a, descent: d, paragraphEnd: true, visible: true, pieces: [], paragraph: pi))
                            set = true
                            break
                        }
                        let w = start == p.location || !set ? word : wordWidth(ts, ns, start, end)
                        if w > avail, w <= widest(room, below: base, a + d, H) - iL - iR { continue }
                        var count = max(1, min(CTTypesetterSuggestLineBreak(ts, start, Double(avail)), end - start)), ct: CTLine?, shift = 0
                        if st.hyphenate, start + count < end, let h = hyphenated(ts, ns, start: start, count: count, end: end, width: Double(avail)) { count = h.count; ct = h.line; shift = start }
                        var line = ct ?? CTTypesetterCreateLine(ts, CFRange(location: start, length: count))
                        let last = start + count >= end
                        var w0 = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                        let trail = CGFloat(CTLineGetTrailingWhitespaceWidth(line))
                        var x = x0 + (avail - (w0 - trail)) * CGFloat(st.alignment.lineFraction)
                        let justify = switch st.alignment {
                        case .justify, .justifyCenter, .justifyRight: !last
                        case .justifyAll: true
                        default: false
                        }
                        if justify, w0 - trail > avail * 0.5, let j = CTLineCreateJustifiedLine(line, 1, Double(avail)) { line = j; w0 = avail; x = x0 }
                        let r = NSRange(location: start, length: count)
                        pieces.append(Piece(ct: line, origin: CGPoint(x: x, y: base), range: r, shift: shift))
                        lines.append(Line(range: r, rect: CGRect(x: x, y: base - a, width: w0, height: a + d), baseline: base, ascent: a, descent: d,
                                          paragraphEnd: last, visible: true, pieces: [pieces.count - 1], paragraph: pi))
                        start += count; first = false; set = true
                        if start >= end { break }
                    }
                    if !set { base += step }
                }
                guard set else { full = true; break }
                y = base
            } while start < end
            if full { hide(NSRange(location: start, length: end - start), pi) }
        }
    }

    /// The width of the word at `start`.
    private func wordWidth(_ ts: CTTypesetter, _ ns: NSString, _ start: Int, _ end: Int) -> CGFloat {
        var e = start
        while e < end, ns.character(at: e) != 32, ns.character(at: e) != 45 { e += 1 }
        guard e > start else { return 0 }
        return CGFloat(CTLineGetTypographicBounds(CTTypesetterCreateLine(ts, CFRange(location: start, length: e - start)), nil, nil, nil))
    }

    /// The widest span any line of this height can have from `y` down.
    private func widest(_ room: ShapeRoom, below y: CGFloat, _ h: CGFloat, _ H: CGFloat, vertical: Bool = false) -> CGFloat {
        var best: CGFloat = 0
        var top = max(0, y - h)
        while top + h <= H + 0.5 {
            for s in room.spans(top, top + h, vertical: vertical) { best = max(best, s.upperBound - s.lowerBound) }
            top += max(2, h / 4)
        }
        return best
    }

    func layoutVerticalInShape() {
        guard let shape = content.contentPath else { return }
        let W = CGFloat(max(1, content.boxWidth!)), H = CGFloat(max(1, content.boxHeight!))
        size = CGSize(width: W, height: H)
        pad = reach()
        let room = ShapeRoom(shape), ns = string.string as NSString
        var x: CGFloat?, full = false                         // the last column's middle
        for (pi, p) in paragraphs().enumerated() {
            let st = style(pi), end = p.location + p.length
            var i = p.location, first = true
            var gap: CGFloat = pi > 0 ? CGFloat(style(pi - 1).spaceAfter + st.spaceBefore) * k : 0
            repeat {
                let em = p.length > 0 ? ((string.attribute(Self.emKey, at: i, effectiveRange: nil) as? CGFloat) ?? 10) : CGFloat(Self.baseRun(content).size) * k
                let step = x == nil ? max(1, em / 16) : max(1, leading(NSRange(location: i, length: p.length == 0 ? 0 : 1)))
                var mid = x.map { $0 - step - gap } ?? W - em / 2
                gap = 0
                var set = false
                while !full, !set, mid - em / 2 >= -0.5 {
                    let (top, bottom) = indents(pi, first: first)
                    for span in room.spans(mid - em / 2, mid + em / 2, vertical: true) {
                        let y0 = span.lowerBound + top, avail = span.upperBound - bottom - y0
                        guard avail >= em else { continue }
                        // letters down this stretch until it is full
                        var cells: [(NSRange, CTLine, CGFloat, CGFloat)] = [], used: CGFloat = 0
                        let from = i
                        while i < end {
                            let r = ns.rangeOfComposedCharacterSequence(at: i)
                            let f = string.attribute(Self.fontKey, at: i, effectiveRange: nil) as! CTFont
                            let vs = ((string.attribute(Self.emKey, at: i, effectiveRange: nil) as? CGFloat) ?? em) * CGFloat(CTFontGetMatrix(f).d)
                            let track = (string.attribute(NSAttributedString.Key(kCTTrackingAttributeName as String), at: i, effectiveRange: nil) as? CGFloat) ?? 0
                            let h = max(1, vs + track)
                            if used + h > avail + 0.5, !cells.isEmpty { break }
                            cells.append((r, CTLineCreateWithAttributedString(string.attributedSubstring(from: r)), h, vs * CTFontGetAscent(f) / max(CTFontGetAscent(f) + CTFontGetDescent(f), 1)))
                            used += h
                            i = r.location + r.length
                        }
                        var y = y0 + (avail - used) * CGFloat(st.alignment.lineFraction)
                        let y1 = y
                        var ids: [Int] = []
                        for (r, ct, h, asc) in cells {
                            pieces.append(Piece(ct: ct, origin: CGPoint(x: mid - CGFloat(CTLineGetTypographicBounds(ct, nil, nil, nil)) / 2, y: y + asc), range: r, shift: r.location))
                            ids.append(pieces.count - 1)
                            y += h
                        }
                        lines.append(Line(range: NSRange(location: from, length: i - from), rect: CGRect(x: mid - em / 2, y: y1, width: em, height: max(used, em)), baseline: mid,
                                          ascent: em / 2, descent: em / 2, paragraphEnd: i >= end, visible: true, pieces: ids, paragraph: pi))
                        set = true; first = false
                        if i >= end { break }
                    }
                    if !set { mid -= step }
                }
                guard set else {
                    full = true
                    overflows = overflows || end > i
                    lines.append(Line(range: NSRange(location: i, length: end - i), rect: CGRect(x: 0, y: 0, width: 0, height: 0), baseline: 0, ascent: 0, descent: 0,
                                      paragraphEnd: true, visible: false, pieces: [], paragraph: pi))
                    break
                }
                x = mid
            } while i < end
        }
    }
}
