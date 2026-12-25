import CoreGraphics
import Foundation

// Text-layer editing as plain data: styling a range splits runs, equal neighbours merge,
// replacing text keeps the styles around it, and point text keeps its anchor in place.
// Indices and ranges are UTF-16, like NSString / NSTextView.

extension TextContent {
    /// Runs with equal styles merged and empty ones dropped. An empty text keeps one empty run,
    /// so the layer still carries its style.
    public static func merged(_ runs: [TextRun]) -> [TextRun] {
        var out: [TextRun] = []
        for r in runs where !r.text.isEmpty {
            if let last = out.last, last.sameStyle(r) { out[out.count - 1].text += r.text } else { out.append(r) }
        }
        if out.isEmpty, let first = runs.first { var e = first; e.text = ""; return [e] }
        return out
    }

    public var length: Int { (plainText as NSString).length }

    /// The runs split at the range's ends: (before, inside, after), as run pieces.
    func split(_ range: NSRange) -> (before: [TextRun], inside: [TextRun], after: [TextRun]) {
        let s = max(0, range.location), e = min(length, range.location + range.length)
        var before: [TextRun] = [], inside: [TextRun] = [], after: [TextRun] = []
        var pos = 0
        for r in runs {
            let ns = r.text as NSString, n = ns.length
            let a = pos, b = pos + n
            func piece(_ x: Int, _ y: Int) -> TextRun { var p = r; p.text = ns.substring(with: NSRange(location: x - a, length: y - x)); return p }
            if b <= s { before.append(r) }
            else if a >= e { after.append(r) }
            else {
                if a < s { before.append(piece(a, s)) }
                inside.append(piece(max(a, s), min(b, e)))
                if b > e { after.append(piece(e, b)) }
            }
            pos = b
        }
        return (before, inside, after)
    }

    /// Restyles `range` (all of it when nil); runs split and merge as needed.
    public func styled(_ range: NSRange? = nil, _ change: (inout TextRun) -> Void) -> TextContent {
        var t = self
        guard let range, range.length < length || range.location > 0 else {
            t.runs = Self.merged(runs.map { var r = $0; change(&r); return r })
            return t
        }
        let (b, i, a) = split(range)
        t.runs = Self.merged(b + i.map { var r = $0; change(&r); return r } + a)
        return t
    }

    /// The style typed text gets at `index`: the character before it (or the first).
    public func style(at index: Int) -> TextRun {
        var r = runStyle(at: index)
        r.alternate = nil                             // a picked glyph is that character's alone
        return r
    }

    private func runStyle(at index: Int) -> TextRun {
        var pos = 0
        var prev: TextRun?
        for r in runs {
            let n = (r.text as NSString).length
            if index > pos && index <= pos + n { return r.style }
            if index == 0, n > 0 { return r.style }
            pos += n
            prev = r
        }
        return (prev ?? runs.first ?? TextRun("")).style
    }

    /// The distinct styles over a range (one for a caret: the typing style).
    public func styles(in range: NSRange) -> [TextRun] {
        guard range.length > 0 else { return [style(at: range.location)] }
        var out: [TextRun] = []
        for r in split(range).inside where !out.contains(where: { $0.sameStyle(r) }) { out.append(r.style) }
        return out.isEmpty ? [style(at: range.location)] : out
    }

    /// The characters in `range` with their styles.
    public func part(_ range: NSRange) -> [TextRun] { split(range).inside.filter { !$0.text.isEmpty } }

    /// Replaces `range` with `text` in `style` (default: the style at the range start). The
    /// paragraph settings follow: a return splits a paragraph (both halves keep its settings),
    /// deleting one joins two (the first's settings stay).
    public func replacing(_ range: NSRange, with text: String, style: TextRun? = nil) -> TextContent {
        var t = self
        t.paragraphs = paragraphsReplacing(range, with: text)
        let st = style ?? self.style(at: range.location)
        let (b, _, a) = split(range)
        var ins = st; ins.text = text
        t.runs = Self.merged(b + [ins] + a)
        if t.runs.isEmpty { var e = st; e.text = ""; t.runs = [e] }
        return t
    }

    /// The transform that keeps `old`'s text anchor where it is on the canvas after the content
    /// changed to `new` (point text grows from its anchor, as in Photoshop).
    public static func reanchored(_ t: LayerTransform, old: TypeLayout, new: TypeLayout) -> LayerTransform {
        moving(t, contentPoint: old.anchor, size: old.size, to: new.anchor, size: new.size)
    }

    /// `t` moved so that content point `b` of a `sb`-sized box lands where content point `a`
    /// of an `sa`-sized box was.
    public static func moving(_ t: LayerTransform, contentPoint a: CGPoint, size sa: CGSize, to b: CGPoint, size sb: CGSize) -> LayerTransform {
        let target = a.applying(t.affine(content: sa))
        return placing(t, contentPoint: b, size: sb, at: target)
    }

    /// `t` moved so that content point `p` of a `size` box sits at canvas point `c`.
    public static func placing(_ t: LayerTransform, contentPoint p: CGPoint, size: CGSize, at c: CGPoint) -> LayerTransform {
        var o = t
        o.x = 0; o.y = 0
        let rel = p.applying(o.affine(content: size))
        o.x = Double(c.x - rel.x); o.y = Double(c.y - rel.y)
        return o
    }

    /// Paragraph → point text: hard returns where lines wrapped, overflow dropped (Photoshop).
    public func toPoint(ppi: Double) -> TextContent {
        guard isParagraph else { return self }
        let lay = TypeLayout(self, ppi: ppi)
        var t = self
        let visibleEnd = lay.lines.last(where: \.visible).map { $0.range.location + $0.range.length } ?? 0
        if visibleEnd < length { t = t.replacing(NSRange(location: visibleEnd, length: length - visibleEnd), with: "") }
        let ns = t.plainText as NSString
        // soft breaks, last first so indices stay valid
        for l in lay.lines.reversed() where l.visible && !l.paragraphEnd {
            let end = l.range.location + l.range.length
            guard end < ns.length, end > 0 else { continue }
            if ns.character(at: end - 1) == 32 {
                t = t.replacing(NSRange(location: end - 1, length: 1), with: "\n")
            } else {
                t = t.replacing(NSRange(location: end, length: 0), with: "\n", style: t.style(at: end))
            }
        }
        t.boxWidth = nil; t.boxHeight = nil
        t.path = nil                                  // out of the shape it filled
        t = t.paragraphsStyled { $0.alignment = $0.pointAlignment }
        let newLay = TypeLayout(t, ppi: ppi)
        // keep the first line where it was
        t.transform = Self.reanchored(transform, old: lay, new: newLay)
        return t
    }

    /// Point → paragraph text: a box around the measured text, same place on the canvas.
    /// Type on a path stays as it is (Photoshop dims the command).
    public func toParagraph(ppi: Double) -> TextContent {
        guard !isParagraph, !isOnPath else { return self }
        let lay = TypeLayout(self, ppi: ppi)
        var t = self
        let extra = ceil(CGFloat(TypeLayout.baseRun(self).size * ppi / 72) * 0.3)
        t.boxWidth = Double(ceil(lay.size.width) + extra)
        t.boxHeight = Double(ceil(lay.size.height) + extra)
        let newLay = TypeLayout(t, ppi: ppi)
        t.transform = Self.moving(transform, contentPoint: .zero, size: lay.size, to: .zero, size: newLay.size)
        return t
    }
}
