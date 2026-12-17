import CoreGraphics
import CoreText
import Foundation
@testable import PhotonCore
import Testing

/// Per-paragraph type settings: the model, keeping them aligned through edits, old documents,
/// and layout per paragraph.
@Suite struct TypeParagraphTests {
    func run(_ s: String, size: Double = 30) -> TextRun {
        var r = TextRun(s); r.size = size; r.font = "HelveticaNeue"; return r
    }
    func text(_ s: String, _ aligns: [TextAlignment] = []) -> TextContent {
        var t = TextContent(runs: [run(s)], transform: LayerTransform(x: 100, y: 100))
        for (i, a) in aligns.enumerated() { t = t.paragraphsStyled(i...i) { $0.alignment = a } }
        return t
    }
    func aligns(_ t: TextContent) -> [TextAlignment] { t.paragraphStyles.map(\.alignment) }

    // MARK: Model

    @Test func paragraphsAreTextUpToAReturn() {
        let t = text("ab\ncd\n\nef")
        #expect(t.paragraphRanges == [NSRange(location: 0, length: 2), NSRange(location: 3, length: 2), NSRange(location: 6, length: 0), NSRange(location: 7, length: 2)])
        #expect(t.paragraphCount == 4 && t.paragraphStyles.count == 4)
        #expect(t.paragraphIndex(at: 0) == 0 && t.paragraphIndex(at: 2) == 0 && t.paragraphIndex(at: 3) == 1 && t.paragraphIndex(at: 9) == 3)
        // a selection ending just after a return stays in its paragraph; a caret touches one
        #expect(t.paragraphIndices(touching: NSRange(location: 0, length: 3)) == 0...0)
        #expect(t.paragraphIndices(touching: NSRange(location: 1, length: 3)) == 0...1)
        #expect(t.paragraphIndices(touching: NSRange(location: 4, length: 0)) == 1...1)
        #expect(text("").paragraphCount == 1)
    }

    @Test func layerWideSettingsReadTheFirstAndSetAll() {
        var t = text("a\nb\nc", [.left, .center, .right])
        #expect(t.alignment == .left)
        #expect(t.distinctParagraphStyles().count == 3)
        #expect(t.distinctParagraphStyles(1...1).map(\.alignment) == [.center])
        t.indentLeft = 12
        #expect(t.paragraphStyles.allSatisfy { $0.indentLeft == 12 })
        #expect(aligns(t) == [.left, .center, .right], "setting one setting keeps the others per paragraph")
        t.alignment = .justifyAll
        #expect(aligns(t) == [.justifyAll, .justifyAll, .justifyAll])
        // fewer stored settings than paragraphs: the last repeats
        var u = text("a\nb\nc")
        u.paragraphs = [ParagraphStyle()]
        u.paragraphs[0].alignment = .right
        #expect(aligns(u) == [.right, .right, .right])
    }

    @Test func oldDocumentsApplyTheLayerWideValuesToEveryParagraph() throws {
        let old = #"{"runs":[{"text":"one\ntwo\nthree"}],"alignment":"right","indentLeft":5,"spaceAfter":3,"hyphenate":true,"transform":{"x":1,"y":2,"scaleX":1,"scaleY":1,"rotation":0}}"#
        let t = try JSONDecoder().decode(TextContent.self, from: Data(old.utf8))
        #expect(t.paragraphStyles.count == 3)
        for p in t.paragraphStyles { #expect(p.alignment == .right && p.indentLeft == 5 && p.spaceAfter == 3 && p.hyphenate) }
        // new files: one entry per paragraph, plus the first's values layer-wide for older builds
        let u = t.paragraphsStyled(1...1) { $0.alignment = .center }
        let data = try JSONEncoder().encode(u)
        let o = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((o["paragraphs"] as? [Any])?.count == 3 && o["alignment"] as? String == "right")
        let back = try JSONDecoder().decode(TextContent.self, from: data)
        #expect(aligns(back) == [.right, .center, .right])
        // a paragraph entry with missing or bad values decodes leniently
        let partial = #"{"runs":[{"text":"x"}],"paragraphs":[{"alignment":"center","indentLeft":"bad"}],"transform":{"x":0,"y":0,"scaleX":1,"scaleY":1,"rotation":0}}"#
        let p = try JSONDecoder().decode(TextContent.self, from: Data(partial.utf8))
        #expect(p.alignment == .center && p.indentLeft == 0)
    }

    // MARK: Editing keeps the settings with their text

    @Test func splittingCopiesAndJoiningKeepsTheFirst() {
        let t = text("aaa\nbbb\nccc", [.left, .center, .right])
        // a return in the middle of "bbb": both halves centred
        let split = t.replacing(NSRange(location: 5, length: 0), with: "\n")
        #expect(split.plainText == "aaa\nb\nbb\nccc" && aligns(split) == [.left, .center, .center, .right])
        // a return at the very end: the new paragraph copies the last
        let end = t.replacing(NSRange(location: t.length, length: 0), with: "\n")
        #expect(aligns(end) == [.left, .center, .right, .right])
        // deleting the return after "aaa" joins it with "bbb": the first's settings stay
        let joined = t.replacing(NSRange(location: 3, length: 1), with: "")
        #expect(joined.plainText == "aaabbb\nccc" && aligns(joined) == [.left, .right])
        // a selection across three paragraphs, replaced: one paragraph, the first's
        let across = t.replacing(NSRange(location: 1, length: 8), with: "X")
        #expect(across.plainText == "aXcc" && aligns(across) == [.left])
        // pasting lines into a paragraph: each pasted line copies it
        let pasted = t.replacing(NSRange(location: 5, length: 0), with: "1\n2\n3")
        #expect(aligns(pasted) == [.left, .center, .center, .center, .right])
        // deleting a whole paragraph with its return: the next keeps its own
        let gone = t.replacing(NSRange(location: 4, length: 4), with: "")
        #expect(gone.plainText == "aaa\nccc" && aligns(gone) == [.left, .right])
        // typing keeps the count
        let typed = t.replacing(NSRange(location: 8, length: 0), with: "zz")
        #expect(aligns(typed) == [.left, .center, .right])
        // emptying everything leaves one paragraph
        #expect(t.replacing(NSRange(location: 0, length: t.length), with: "").paragraphStyles.count == 1)
    }

    @Test func restylingCharactersLeavesParagraphsAlone() {
        let t = text("aaa\nbbb", [.right, .center])
        let s = t.styled(NSRange(location: 1, length: 4)) { $0.size = 50 }
        #expect(aligns(s) == [.right, .center])
    }

    @Test func pointConversionKeepsEachParagraphsSettings() {
        var t = text("one two three four five six\nseven", [.justify, .justifyRight])
        t = t.paragraphsStyled(1...1) { $0.indentLeft = 4 }
        t.boxWidth = 120; t.boxHeight = 400
        let p = t.toPoint(ppi: 72)
        // soft breaks became returns: the first paragraph's lines copy its settings; justify → its last line's alignment
        #expect(p.paragraphCount > 2)
        let ps = p.paragraphStyles
        #expect(ps.dropLast().allSatisfy { $0.alignment == .left && $0.indentLeft == 0 })
        #expect(ps.last?.alignment == .right && ps.last?.indentLeft == 4)
    }

    // MARK: Layout per paragraph

    @Test func boxTextAlignsEachParagraph() {
        var t = text("Left\nMid\nRight", [.left, .center, .right])
        t.boxWidth = 300; t.boxHeight = 300
        let lay = TypeLayout(t, ppi: 72)
        #expect(lay.lines.map(\.paragraph) == [0, 1, 2])
        let l = lay.lines.map(\.rect)
        #expect(abs(l[0].minX) < 0.01)
        #expect(abs(l[1].midX - 150) < 1)
        #expect(abs(l[2].maxX - 300) < 1)
        // paragraph text keeps its box; the anchor is the first paragraph's edge
        #expect(lay.size == CGSize(width: 300, height: 300) && lay.anchor.x == 0)
    }

    @Test func pointTextLinesUpItsParagraphsOnTheAnchor() {
        let t = text("Left aligned\nMid\nRight side", [.left, .center, .right])
        let lay = TypeLayout(t, ppi: 72)
        let a = lay.anchor.x
        let l = lay.lines.map(\.rect)
        #expect(abs(l[0].minX - a) < 0.01, "left paragraph starts at the anchor")
        #expect(abs(l[1].midX - a) < 1, "centred paragraph centres on it")
        #expect(abs(l[2].maxX - a) < 1, "right paragraph ends at it")
        #expect(abs(lay.size.width - (l.map(\.maxX).max()! - l.map(\.minX).min()!)) < 1, "the box is the lines' union")
        #expect(l.map(\.minX).min()! > -0.01)
        // uniform alignments keep the old anchors: left edge, centre, right edge
        for (al, f) in [(TextAlignment.left, 0.0), (.center, 0.5), (.right, 1.0)] {
            var u = text("Hello\nWorld!!")
            u.alignment = al
            let ul = TypeLayout(u, ppi: 72)
            #expect(abs(ul.anchor.x - ul.size.width * f) < 0.01, "\(al)")
        }
    }

    @Test func indentsAndSpacingPerParagraph() {
        var t = text("aaa\nbbb\nccc")
        t.boxWidth = 300; t.boxHeight = 300
        let plain = TypeLayout(t, ppi: 72)
        t = t.paragraphsStyled(1...1) { $0.indentLeft = 20; $0.spaceBefore = 10 }
        t = t.paragraphsStyled(2...2) { $0.indentFirst = 15; $0.alignment = .right; $0.indentRight = 8 }
        let lay = TypeLayout(t, ppi: 72)
        #expect(abs(lay.lines[0].rect.minX) < 0.01)
        #expect(abs(lay.lines[1].rect.minX - 20) < 0.01)
        #expect(abs(lay.lines[2].rect.maxX - 292) < 1)
        // space before paragraph 2 moves it and what follows down by 10 pt
        #expect(abs((lay.lines[1].baseline - lay.lines[0].baseline) - (plain.lines[1].baseline - plain.lines[0].baseline) - 10) < 0.01)
        #expect(abs((lay.lines[2].baseline - lay.lines[1].baseline) - (plain.lines[2].baseline - plain.lines[1].baseline)) < 0.01)
        // space after on paragraph 1 adds to the gap before paragraph 2
        let after = TypeLayout(t.paragraphsStyled(0...0) { $0.spaceAfter = 6 }, ppi: 72)
        #expect(abs((after.lines[1].baseline - after.lines[0].baseline) - (lay.lines[1].baseline - lay.lines[0].baseline) - 6) < 0.01)
    }

    @Test func justificationAndHyphenationArePerParagraph() {
        let words = "aaa bbb ccc ddd eee fff ggg hhh iii jjj kkk lll"
        var t = text(words + "\n" + words, [.justify, .left])
        t.boxWidth = 150; t.boxHeight = 600
        let lay = TypeLayout(t, ppi: 72)
        let first = lay.lines.filter { $0.paragraph == 0 }, second = lay.lines.filter { $0.paragraph == 1 }
        #expect(first.count > 2 && second.count == first.count)
        #expect(abs(first[0].rect.width - 150) < 1, "justified")
        // the justified glyphs reach the box's right edge, not past it (the trailing space isn't stretched out)
        let pc = lay.pieces[first[0].pieces[0]]
        let ink = CTLineGetImageBounds(pc.ct, nil)
        #expect(pc.origin.x + ink.maxX <= 150.5 && pc.origin.x + ink.maxX > 145, "\(pc.origin.x + ink.maxX)")
        #expect(second[0].rect.width < 149, "left aligned, not justified")
        // hyphenate only the second paragraph
        let sentence = "The extraordinarily wonderful"
        var h = text(sentence + "\n" + sentence, [.left, .left])
        h = h.paragraphsStyled(1...1) { $0.hyphenate = true }
        h.boxWidth = 170; h.boxHeight = 600
        let hl = TypeLayout(h, ppi: 72)
        // a hyphenated line is its own Core Text line (shifted); unhyphenated ones come from the shared typesetter
        let hyphenated = { (p: Int) in hl.lines.filter { $0.paragraph == p }.flatMap(\.pieces).contains { hl.pieces[$0].shift != 0 } }
        #expect(!hyphenated(0) && hyphenated(1))
    }

    @Test func verticalTypeAlignsEachColumnsParagraph() {
        var t = text("AB\nCD\nEF", [.left, .center, .right])
        t.orientation = .vertical
        t.boxWidth = 200; t.boxHeight = 300
        let lay = TypeLayout(t, ppi: 72)
        let r = lay.lines.map(\.rect)
        #expect(abs(r[0].minY) < 0.01, "top")
        #expect(abs(r[1].midY - 150) < 1, "middle")
        #expect(abs(r[2].maxY - 300) < 1, "bottom")
        // point vertical text: top-aligned columns start at the anchor, bottom ones end there
        var p = text("AB\nCDE", [.left, .right])
        p.orientation = .vertical
        let pl = TypeLayout(p, ppi: 72)
        #expect(abs(pl.lines[0].rect.minY - pl.anchor.y) < 0.01 && abs(pl.lines[1].rect.maxY - pl.anchor.y) < 1)
    }
}
