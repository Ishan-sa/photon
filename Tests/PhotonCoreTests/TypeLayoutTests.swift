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

    // MARK: Horizontal and Vertical Scale, Faux Italic

    /// The box of what's drawn, px (top-left origin), and the box of the outlines.
    func ink(_ t: TextContent) throws -> (drawn: CGRect, outlines: CGRect) {
        let lay = TypeLayout(t, ppi: 72)
        let c = try #require(CGContext(data: nil, width: 500, height: 400, bitsPerComponent: 8, bytesPerRow: 2000, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.translateBy(x: 100, y: 0)
        lay.draw(in: c, flipHeight: 300)
        let image = try #require(c.makeImage())
        let drawn = try #require(LayerRaster.visibleRect(image)).offsetBy(dx: -100, dy: -100)
        return (drawn, lay.glyphPaths().reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) })
    }
    func near(_ a: CGRect, _ b: CGRect, _ by: CGFloat = 1.5) -> Bool {
        abs(a.minX - b.minX) <= by && abs(a.maxX - b.maxX) <= by && abs(a.minY - b.minY) <= by && abs(a.maxY - b.maxY) <= by
    }

    @Test func scaledLettersAreDrawnScaled() throws {
        let plain = try ink(point([run("Hill")]))
        #expect(near(plain.drawn, plain.outlines))
        var r = run("Hill"); r.horizontalScale = 150
        let wide = try ink(point([r]))
        #expect(near(wide.drawn, wide.outlines) && abs(wide.drawn.width - plain.drawn.width * 1.5) < 2 && abs(wide.drawn.height - plain.drawn.height) < 1.5, "\(wide)")
        r.horizontalScale = 100; r.verticalScale = 50
        let low = try ink(point([r]))
        #expect(near(low.drawn, low.outlines) && abs(low.drawn.height - plain.drawn.height / 2) < 1.5 && abs(low.drawn.width - plain.drawn.width) < 1.5, "\(low)")
        r.verticalScale = 100; r.fauxItalic = true
        let slanted = try ink(point([r]))
        #expect(near(slanted.drawn, slanted.outlines) && slanted.drawn.maxX - plain.drawn.maxX > 4, "\(slanted)")
    }

    @Test func mixedScalesKeepTheirPlaces() throws {
        var a = run("Wide"), c = run("Mill"); a.horizontalScale = 140; c.horizontalScale = 60; c.underline = true
        let t = point([a, run("open"), c]), lay = TypeLayout(t, ppi: 72), i = try ink(t)
        #expect(near(i.drawn, i.outlines) && abs(i.drawn.maxX - lay.size.width) < 2)
        // each letter starts between its caret and the next one's
        let glyphs = lay.glyphPaths().filter { $0.boundingBoxOfPath.height > 6 }
        #expect(glyphs.count == 12)
        for (n, g) in glyphs.enumerated() {
            let b = g.boundingBoxOfPath
            #expect(b.midX > lay.caret(at: n).0.x && b.midX < lay.caret(at: n + 1).0.x, "letter \(n)")
        }
    }

    @Test func scaledTypeOnAPath() throws {
        func along(_ h: Double) throws -> (drawn: CGRect, outlines: CGRect) {
            var r = run("Hill"); r.horizontalScale = h
            var t = point([r])
            t.path = TextPath(path: .polygon([CGPoint(x: 0, y: 0), CGPoint(x: 390, y: 0)], closed: false), kind: .onPath, start: 0, end: 1)
            return try ink(t)
        }
        let plain = try along(100), wide = try along(150)
        #expect(near(plain.drawn, plain.outlines) && near(wide.drawn, wide.outlines), "\(plain) \(wide)")
        #expect(abs(wide.drawn.width - plain.drawn.width * 1.5) < 2, "\(plain.drawn) \(wide.drawn)")
    }

    /// Smooth type stands where its outlines do, wherever its baseline falls between pixels.
    @Test func typeStandsOnItsOutlines() throws {
        func middle(_ d: (CGContext) -> Void) throws -> CGPoint {
            let c = try #require(CGContext(data: nil, width: 300, height: 120, bitsPerComponent: 8, bytesPerRow: 1200, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            d(c)
            let p = try #require(c.data).assumingMemoryBound(to: UInt8.self)
            var x = 0.0, y = 0.0, n = 0.0
            for j in 0..<120 { for i in 0..<300 { let a = Double(p[(j * 300 + i) * 4 + 3]); x += a * Double(i); y += a * Double(j); n += a } }
            return CGPoint(x: x / n, y: y / n)
        }
        for (font, size) in [("Helvetica", 24.0), ("Georgia", 40), ("HelveticaNeue", 31)] {
            for f in [0.0, 0.3, 0.5, 0.8] {
                var t = point([run("Sold on", size: size, font: font)])
                t.antiAlias = .smooth
                let lay = TypeLayout(t, ppi: 72)
                let drawn = try middle { c in c.translateBy(x: f, y: 0); lay.draw(in: c, flipHeight: 100 + f) }
                let outlines = try middle { c in
                    c.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: f, ty: 100 + f))
                    for g in lay.glyphPaths() { c.addPath(g) }
                    c.fillPath()
                }
                #expect(drawn.distance(to: outlines) < 0.15, "\(font) \(size) at \(f): \(drawn) \(outlines)")
            }
        }
    }

    /// Sharp: the baseline on the nearest whole pixel of the canvas, the letters across where they fall.
    /// Smooth: just where the layer is. Both at the layer's own place, whatever the zoom.
    @Test func renderedTypeStandsWherePhotoshopPutsIt() throws {
        let kit = try PixelAdjustTests()
        let size = CGSize(width: 260, height: 120)
        func middle(_ t: TextContent, scale: Double) throws -> CGPoint {
            let l = DocLayer(.text(t)), d = PhotonDocument(canvas: DocCanvas(width: 260, height: 120, ppi: 72), layers: [l])
            let w = Int(size.width * scale), h = Int(size.height * scale), box = CGRect(x: 0, y: 0, width: w, height: h)
            let cg = try #require(kit.renderer.cgImage(kit.renderer.render(d, layers: [l.id], scale: scale).composited(over: CIImage(color: .clear)).cropped(to: box), colorSpace: .sRGB))
            let c = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(cg, in: box)
            let p = try #require(c.data).assumingMemoryBound(to: UInt8.self)
            var x = 0.0, y = 0.0, n = 0.0
            for j in 0..<h { for i in 0..<w { let a = Double(p[(j * w + i) * 4 + 3]); x += a * (Double(i) + 0.5); y += a * (Double(j) + 0.5); n += a } }
            return CGPoint(x: x / n / scale, y: y / n / scale)
        }
        func outlines(_ t: TextContent) throws -> (CGPoint, CGFloat) {
            let lay = TypeLayout(t, ppi: 72), A = t.transform.affine(content: lay.size)
            let c = try #require(CGContext(data: nil, width: 2080, height: 960, bitsPerComponent: 8, bytesPerRow: 2080, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            c.setFillColor(gray: 1, alpha: 1)
            c.concatenate(A.concatenating(CGAffineTransform(a: 8, b: 0, c: 0, d: -8, tx: 0, ty: 960)))
            for g in lay.glyphPaths() { c.addPath(g) }
            c.fillPath()
            let p = try #require(c.data).assumingMemoryBound(to: UInt8.self)
            var x = 0.0, y = 0.0, n = 0.0
            for j in 0..<960 { for i in 0..<2080 { let a = Double(p[j * 2080 + i]); x += a * (Double(i) + 0.5); y += a * (Double(j) + 0.5); n += a } }
            return (CGPoint(x: x / n / 8, y: y / n / 8), CGPoint(x: 0, y: lay.lines[0].baseline).applying(A).y)
        }
        for (mode, at, by) in [(TextAntiAlias.smooth, CGPoint(x: 130.3, y: 60.4), 1.0), (.smooth, CGPoint(x: 129.6, y: 59.85), 1.37),
                               (.sharp, CGPoint(x: 130.3, y: 60.4), 1), (.sharp, CGPoint(x: 129.6, y: 59.85), 1.37), (.sharp, CGPoint(x: 130, y: 60.1), 0.8)] {
            var t = TextContent(runs: [run("Sold on", size: 31, font: "Helvetica")], transform: LayerTransform(x: at.x, y: at.y))
            t.transform.scaleX = by; t.transform.scaleY = by; t.antiAlias = mode
            let (o, base) = try outlines(t), down = mode == .sharp ? base.rounded() - base : 0
            for scale in [1.0, 2, 0.5] {
                let m = try middle(t, scale: scale)
                #expect(abs(m.x - o.x) < 0.2 && abs(m.y - (o.y + down)) < 0.2, "\(mode) at \(at) × \(by), shown at \(scale): \(m), outlines \(o) + \(down)")
            }
        }
    }

    /// Between two pixels, type is as crisp as on one: drawn there, not drawn and then moved.
    @Test func typeIsNotSoftenedBetweenPixels() throws {
        let kit = try PixelAdjustTests()
        func ink(_ x: Double) throws -> Double {
            var r = run("llllllll", size: 40, font: "Helvetica-Bold"); r.color = .black
            let l = DocLayer(.text(TextContent(runs: [r], transform: LayerTransform(x: x, y: 60.5))))
            let d = PhotonDocument(canvas: DocCanvas(width: 260, height: 120, ppi: 72), layers: [l])
            let cg = try #require(kit.renderer.cgImage(kit.renderer.render(d, layers: [l.id], scale: 1).composited(over: CIImage(color: .clear)).cropped(to: d.canvasRect), colorSpace: .sRGB))
            let c = try #require(CGContext(data: nil, width: 260, height: 120, bitsPerComponent: 8, bytesPerRow: 1040, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(cg, in: CGRect(x: 0, y: 0, width: 260, height: 120))
            let p = try #require(c.data).assumingMemoryBound(to: UInt8.self)
            // how much of the ink is in the soft edges
            var soft = 0.0, all = 0.0
            for i in 0..<260 * 120 { let a = Double(p[i * 4 + 3]) / 255; all += a; soft += a * (1 - a) }
            return soft / all
        }
        let on = try ink(130), between = try ink(130.5)
        #expect(abs(between - on) < 0.05, "\(on) \(between)")
    }
}
