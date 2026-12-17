import CoreGraphics
import CoreImage
import CoreText
import Foundation
@testable import PhotonCore
import Testing

@Suite struct TypeLayoutTests {
    func run(_ s: String, size: Double = 40, font: String = "HelveticaNeue") -> TextRun {
        var r = TextRun(s); r.size = size; r.font = font; return r
    }
    func point(_ runs: [TextRun]) -> TextContent { TextContent(runs: runs, transform: LayerTransform(x: 100, y: 100)) }

    // MARK: Measuring

    @Test func pointTextMeasuresLikeCoreText() {
        let t = point([run("Hello")])
        let lay = TypeLayout(t, ppi: 72)
        let f = CTFontCreateWithName("HelveticaNeue" as CFString, 40, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Hello", attributes: [.init(kCTFontAttributeName as String): f]))
        let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        #expect(abs(lay.size.width - w) < 0.5, "\(lay.size.width) vs \(w)")
        #expect(abs(lay.size.height - (CTFontGetAscent(f) + CTFontGetDescent(f))) < 0.5)
        #expect(lay.lines.count == 1 && abs(lay.lines[0].baseline - CTFontGetAscent(f)) < 0.01)
        // px = pt × ppi / 72: 300 ppi is 300/72 bigger
        let big = TypeLayout(t, ppi: 300)
        #expect(abs(big.size.width / lay.size.width - 300.0 / 72) < 0.02)
        // the renderer measures the same
        let d = PhotonDocument(canvas: DocCanvas(width: 200, height: 200, ppi: 72), layers: [DocLayer(.text(t))])
        #expect(DocumentRenderer.contentSize(of: d.layers[0], in: d) == lay.size)
    }

    @Test func leadingIsBaselineToBaseline() {
        var r = run("One\nTwo\nThree"); r.leading = 50
        let lay = TypeLayout(point([r]), ppi: 72)
        #expect(lay.lines.count == 3)
        #expect(abs(lay.lines[1].baseline - lay.lines[0].baseline - 50) < 0.01)
        #expect(abs(lay.lines[2].baseline - lay.lines[1].baseline - 50) < 0.01)
        // auto leading: 120% of the size
        let auto = TypeLayout(point([run("A\nB")]), ppi: 72)
        #expect(abs(auto.lines[1].baseline - auto.lines[0].baseline - 48) < 0.01)
        // point text never wraps; its box is the widest line
        #expect(lay.size.width >= lay.lines.map(\.rect.width).max()! - 0.01)
        // a trailing return adds an empty line the caret can sit on
        let trail = TypeLayout(point([run("A\n")]), ppi: 72)
        #expect(trail.lines.count == 2 && trail.lineIndex(for: 2) == 1)
    }

    @Test func paragraphBoxWrapsAndHidesOverflow() {
        var t = point([run("The quick brown fox jumps over the lazy dog and keeps on running", size: 24)])
        t.boxWidth = 200; t.boxHeight = 400
        let lay = TypeLayout(t, ppi: 72)
        #expect(lay.size == CGSize(width: 200, height: 400))
        #expect(lay.lines.count >= 3, "\(lay.lines.count) lines")
        for l in lay.lines { #expect(l.rect.maxX <= 200.5 + 10, "line within the box") }
        #expect(!lay.overflows)
        // every character is on exactly one line
        #expect(lay.lines.map(\.range.length).reduce(0, +) == t.length)
        // a short box hides the lines that don't fit
        t.boxHeight = 60
        let short = TypeLayout(t, ppi: 72)
        #expect(short.overflows && short.lines.filter(\.visible).count == 2)
    }

    @Test func alignmentOffsets() {
        var t = point([run("Hi", size: 30)])
        t.boxWidth = 300; t.boxHeight = 100
        let left = TypeLayout(t, ppi: 72).lines[0].rect
        t.alignment = .center
        let centre = TypeLayout(t, ppi: 72).lines[0].rect
        t.alignment = .right
        let right = TypeLayout(t, ppi: 72).lines[0].rect
        #expect(abs(left.minX) < 0.01)
        #expect(abs(centre.minX - (300 - left.width) / 2) < 0.5)
        #expect(abs(right.minX - (300 - left.width)) < 0.5)
        // justified lines fill the box; the last line sits left (or right with justifyRight)
        var j = point([run("aaa bbb ccc ddd eee fff ggg hhh iii jjj kkk", size: 20)])
        j.boxWidth = 150; j.boxHeight = 300; j.alignment = .justify
        let jl = TypeLayout(j, ppi: 72)
        #expect(jl.lines.count > 2)
        #expect(abs(jl.lines[0].rect.width - 150) < 1)
        #expect(abs(jl.lines.last!.rect.minX) < 0.01 && jl.lines.last!.rect.width < 150)
        j.alignment = .justifyRight
        let jr = TypeLayout(j, ppi: 72)
        #expect(jr.lines.last!.rect.minX > 10)
        // indents push lines in
        j.alignment = .left; j.indentLeft = 10; j.indentFirst = 20
        let ind = TypeLayout(j, ppi: 72)
        #expect(abs(ind.lines[0].rect.minX - 30) < 0.01 && abs(ind.lines[1].rect.minX - 10) < 0.01)
    }

    @Test func caretAndHitTestingRoundTrip() {
        var t = point([run("Hello world\nsecond line")])
        t.boxWidth = 500; t.boxHeight = 300
        let lay = TypeLayout(t, ppi: 72)
        for i in [0, 3, 5, 11, 12, 15, 23] {
            let c = lay.caret(at: i)
            let mid = CGPoint(x: c.0.x + 0.1, y: (c.0.y + c.1.y) / 2)
            #expect(lay.index(at: mid) == i, "caret \(i) → \(lay.index(at: mid))")
        }
        #expect(lay.caret(at: 12).0.y > lay.caret(at: 11).1.y - 1, "second paragraph lower")
        #expect(lay.index(from: 2, lines: 1) > 12 && lay.index(from: 14, lines: -1) < 12)
        #expect(lay.selectionRects(NSRange(location: 6, length: 10)).count == 2)
    }

    // MARK: Runs

    @Test func stylingARangeSplitsAndMergesRuns() {
        let t = point([run("Hello world")])
        let bold = t.styled(NSRange(location: 6, length: 5)) { $0.font = "HelveticaNeue-Bold" }
        #expect(bold.runs.map(\.text) == ["Hello ", "world"])
        #expect(bold.runs[1].font == "HelveticaNeue-Bold" && bold.runs[0].font == "HelveticaNeue")
        let mid = bold.styled(NSRange(location: 2, length: 2)) { $0.color = RGB(1, 0, 0) }
        #expect(mid.runs.map(\.text) == ["He", "ll", "o ", "world"])
        // undoing the styles merges the runs back into one
        let back = mid.styled(NSRange(location: 0, length: 11)) { $0.font = "HelveticaNeue"; $0.color = .black }
        #expect(back.runs.count == 1 && back.plainText == "Hello world")
        // whole-layer styling
        #expect(mid.styled { $0.size = 12 }.runs.allSatisfy { $0.size == 12 })
        #expect(mid.styles(in: NSRange(location: 0, length: 6)).count == 2)
        #expect(mid.style(at: 3).color == RGB(1, 0, 0) && mid.style(at: 0).color == .black)
    }

    @Test func replacingKeepsTheStylesAround() {
        let t = point([run("Hello "), { var r = run("world"); r.color = RGB(0, 0, 1); return r }()])
        let typed = t.replacing(NSRange(location: 11, length: 0), with: "!")
        #expect(typed.runs.count == 2 && typed.runs[1].text == "world!")
        let red = { var r = TextRun(""); r.color = RGB(1, 0, 0); return r }()
        let ins = t.replacing(NSRange(location: 5, length: 1), with: "_", style: red)
        #expect(ins.runs.map(\.text) == ["Hello", "_", "world"])
        let empty = t.replacing(NSRange(location: 0, length: 11), with: "")
        #expect(empty.runs.count == 1 && empty.plainText.isEmpty, "an empty layer keeps its style")
        // the empty layer still measures one line
        #expect(TypeLayout(empty, ppi: 72).size.height > 30)
    }

    @Test func pointTextKeepsItsAnchorWhileTyping() {
        var t = point([run("Hi")])
        t.transform = LayerTransform(x: 300, y: 200, scaleX: 2, scaleY: 2, rotation: 30)
        for align in [TextAlignment.left, .center, .right] {
            t.alignment = align
            let a = TypeLayout(t, ppi: 72)
            let anchor = a.anchor.applying(t.transform.affine(content: a.size))
            var u = t.replacing(NSRange(location: 2, length: 0), with: " there\nand more")
            let b = TypeLayout(u, ppi: 72)
            u.transform = TextContent.reanchored(t.transform, old: a, new: b)
            let after = b.anchor.applying(u.transform.affine(content: b.size))
            #expect(hypot(anchor.x - after.x, anchor.y - after.y) < 1e-6, "\(align)")
        }
    }

    @Test func convertsBetweenPointAndParagraph() {
        var t = point([run("one two three four five six seven", size: 20)])
        t.boxWidth = 120; t.boxHeight = 300
        let lines = TypeLayout(t, ppi: 72).lines.count
        let p = t.toPoint(ppi: 72)
        #expect(!p.isParagraph)
        #expect(p.plainText.components(separatedBy: "\n").count == lines)
        let back = p.toParagraph(ppi: 72)
        #expect(back.isParagraph && TypeLayout(back, ppi: 72).lines.count == lines)
    }

    // MARK: Outlines

    @Test func outlinesBecomeAPathWithCounters() {
        let lay = TypeLayout(point([run("O", size: 100)]), ppi: 72)
        let v = lay.outline()
        #expect(v.subpaths.count == 2)
        #expect(v.subpaths[0].operation == .combine && v.subpaths[1].operation == .subtract)
        #expect(v.subpaths.allSatisfy { $0.closed })
        // in the text's own space: inside the box (y down, the O sits on the baseline)
        let b = v.bounds
        #expect(b.minX >= -1 && b.maxX <= lay.size.width + 1 && b.maxY <= lay.lines[0].baseline + 2 && b.height > 60)
        // a selection mask from it has a hole in the middle
        let m = PathEditing.selectionMask(v.applying(CGAffineTransform(translationX: 20, y: 20)), canvas: CGSize(width: 200, height: 200))
        #expect(!m.items.isEmpty)
        // "i" has a dot: two outer contours, nothing subtracted
        let i = TypeLayout(point([run("i", size: 100)]), ppi: 72).outline()
        #expect(i.subpaths.count == 2 && i.subpaths.allSatisfy { $0.operation == .combine })
    }

    // MARK: Rendering and files

    @Test func colouredTextRendersAndScaledTextStaysSharp() {
        var r = run("HH", size: 30); r.color = RGB(1, 0, 0)
        let t = TextContent(runs: [r], transform: LayerTransform(x: 100, y: 50))
        let d = PhotonDocument(canvas: DocCanvas(width: 200, height: 100, ppi: 72), layers: [DocLayer(.text(t))])
        let out = DocumentRenderer(package: DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("type-\(UUID().uuidString).photon"))).render(d, scale: 1)
        var red = 0
        let ctx = CIContext()
        var px = [UInt8](repeating: 0, count: 200 * 4)
        ctx.render(out, toBitmap: &px, rowBytes: 200 * 4, bounds: CGRect(x: 0, y: 50, width: 200, height: 1), format: .RGBA8, colorSpace: nil)
        for x in 0..<200 where px[x * 4] > 200 && px[x * 4 + 1] < 40 && px[x * 4 + 3] > 200 { red += 1 }
        #expect(red > 6, "red glyph stems on the middle row")
        #expect(DocumentRenderer.textBucket(4, area: 100 * 100) == 4)
        #expect(DocumentRenderer.textBucket(4, area: 10_000 * 10_000) < 1)
        #expect(DocumentRenderer.textBucket(0.3, area: 100) < 0.36)
    }

    @Test func oldFilesDecodeAndNewAttributesRoundTrip() throws {
        let old = #"{"runs":[{"text":"Hi","font":"Georgia","size":12,"color":{"r":1,"g":0,"b":0},"tracking":0,"baselineShift":0,"allCaps":false,"underline":false}],"alignment":"center","transform":{"x":1,"y":2,"scaleX":1,"scaleY":1,"rotation":0}}"#
        let t = try JSONDecoder().decode(TextContent.self, from: Data(old.utf8))
        #expect(t.runs[0].font == "Georgia" && t.runs[0].horizontalScale == 100 && t.runs[0].kerning == .metrics)
        #expect(t.alignment == .center && t.orientation == .horizontal && !t.hyphenate)
        var u = t
        u.runs[0].fauxBold = true; u.runs[0].kerning = .none; u.orientation = .vertical; u.alignment = .justifyAll; u.spaceAfter = 6
        let back = try JSONDecoder().decode(TextContent.self, from: JSONEncoder().encode(u))
        #expect(back == u)
    }

    @Test func verticalTypeStacksCharacters() {
        var t = point([run("ABC\nDE", size: 30)])
        t.orientation = .vertical
        let lay = TypeLayout(t, ppi: 72)
        #expect(lay.lines.count == 2)
        #expect(lay.lines[0].rect.midX > lay.lines[1].rect.midX, "columns run right to left")
        #expect(lay.size.height > lay.size.width)
        #expect(lay.caret(at: 1).0.y > lay.caret(at: 0).0.y)
    }
}
