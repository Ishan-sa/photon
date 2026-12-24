import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import PhotonCore

private func text(_ s: String, font: String = "HelveticaNeue", size: Double = 40) -> TextContent {
    var r = TextRun(s)
    r.font = font; r.size = size
    return TextContent(runs: [r], transform: LayerTransform(x: 400, y: 200))
}

@Suite struct TypeMaskTests {
    private func package() -> DocumentPackage {
        DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("typemask-\(UUID().uuidString).photon"))
    }

    @Test func theLettersBecomeTheSelection() throws {
        let p = package()
        defer { try? FileManager.default.removeItem(at: p.directory) }
        let canvas = CGSize(width: 800, height: 400)
        var t = text("I", font: "Helvetica-Bold", size: 200)
        t.runs[0].color = .black                                     // whatever its colour
        let m = try #require(try TypeMask.selection(t, canvas: canvas, ppi: 72, into: p))
        let rasters = DocumentSelection.rasters(p)
        let lay = TypeLayout(t, ppi: 72)
        let ink = lay.glyphPaths().reduce(CGRect.null) { $0.union($1.boundingBox) }.applying(t.transform.affine(content: lay.size))
        let b = try #require(DocumentSelection.bounds(m, canvas: canvas, rasters: rasters))
        #expect(abs(b.minX - ink.minX) <= 1.5 && abs(b.maxX - ink.maxX) <= 1.5 && abs(b.minY - ink.minY) <= 1.5 && abs(b.maxY - ink.maxY) <= 1.5)
        #expect(DocumentSelection.value(m, at: CGPoint(x: ink.midX, y: ink.midY), canvas: canvas, rasters: rasters) > 0.95)
        #expect(DocumentSelection.value(m, at: CGPoint(x: ink.minX - 5, y: ink.midY), canvas: canvas, rasters: rasters) < 0.05)
    }

    @Test func nothingTypedOrOffTheCanvasSelectsNothing() throws {
        let p = package()
        defer { try? FileManager.default.removeItem(at: p.directory) }
        let canvas = CGSize(width: 800, height: 400)
        #expect(try TypeMask.selection(text(""), canvas: canvas, ppi: 72, into: p) == nil)
        var off = text("Hi")
        off.transform.x = 5000
        #expect(try TypeMask.selection(off, canvas: canvas, ppi: 72, into: p) == nil)
    }
}

@Suite struct OpenTypeTests {
    private func glyphs(_ t: TextContent) -> [CGGlyph] {
        TypeLayout(t, ppi: 72).pieces.flatMap { p in
            (CTLineGetGlyphRuns(p.ct) as! [CTRun]).flatMap { r -> [CGGlyph] in
                var g = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(r))
                CTRunGetGlyphs(r, CFRange(location: 0, length: 0), &g)
                return g
            }
        }
    }

    @Test func aFontTellsItsFeatures() {
        let f = TypeFontInfo.of("AvenirNext-Regular")
        #expect(f.has(.standardLigatures) && f.has(.fractions) && f.has(.ordinals) && f.has(.smallCaps) && f.has(.oldstyle) && f.has(.discretionaryLigatures))
        #expect(!f.has(.swash) && f.sets.isEmpty && f.axes.isEmpty)
    }

    @Test func featuresChangeTheGlyphs() {
        for (s, f) in [("1/2", TypeFeature.fractions), ("1st 2a", .ordinals), ("1234567890", .oldstyle)] {
            var t = text(s, font: "AvenirNext-Regular")
            let plain = glyphs(t)
            t.runs[0].set(f, true)
            #expect(glyphs(t) != plain, "\(f)")
            t.runs[0].set(f, false)
            #expect(glyphs(t) == plain && t.runs[0].openType == nil)
        }
    }

    @Test func ligaturesCanBeOff() {
        var t = text("fi fl", font: "AvenirNext-Regular")
        let joined = glyphs(t).count
        t.runs[0].set(.standardLigatures, false)
        #expect(glyphs(t).count == joined + 2)
    }

    @Test func smallCapsAreTheFontsOwn() {
        var t = text("abc", font: "AvenirNext-Regular")
        t.runs[0].smallCaps = true                                  // as documents had it: scaled capitals
        let scaled = TypeLayout(t, ppi: 72).size.width
        #expect(glyphs(t) == glyphs(text("ABC", font: "AvenirNext-Regular")))
        t.runs[0].setSmallCaps(true)
        #expect(t.runs[0].has(.smallCaps) && glyphs(t) != glyphs(text("ABC", font: "AvenirNext-Regular")))
        #expect(TypeLayout(t, ppi: 72).size.width != scaled)
        var h = text("abc")
        h.runs[0].font = "Helvetica"
        h.runs[0].setSmallCaps(true)                                // a font without them
        #expect(h.runs[0].smallCaps && !h.runs[0].has(.smallCaps))
    }

    @Test func axesOfAVariableFont() throws {
        let f = TypeFontInfo.of("KefaIII-Regular")
        guard let w = f.axes.first(where: { $0.tag == "wght" }) else { return }          // not on this Mac
        func ink(_ v: Double) -> CGFloat {
            var t = text("HHH", font: "KefaIII-Regular")
            t.runs[0].axes = ["wght": v]
            let p = TypeLayout(t, ppi: 72).glyphPaths()
            return p.reduce(0) { $0 + $1.boundingBox.width }
        }
        #expect(ink(w.max) > ink(w.min) + 1)
        #expect(ink(w.max) == ink(w.max + 1000))                    // held to the font's range
    }

    @Test func alternatesComeFromTheFont() throws {
        let f = TypeFontInfo.of("AvenirNext-Regular")
        let a = f.alternates(for: "a")
        #expect(a.first?.isAlternate == false && a.contains { $0.tag == "smcp" })
        let pick = try #require(a.first { $0.tag == "smcp" })
        var t = text("bab", font: "AvenirNext-Regular")
        t = t.styled(NSRange(location: 1, length: 1)) { $0.alternate = AlternateGlyph(font: "AvenirNext-Regular", glyph: pick.id) }
        #expect(glyphs(t).contains(CGGlyph(pick.id)) && t.plainText == "bab")
        // only its own character, and only in its own font
        #expect(t.style(at: 2).alternate == nil)
        let other = t.styled { $0.font = "HelveticaNeue" }
        #expect(glyphs(other) == glyphs(text("bab")))
    }

    @Test func theGlyphListHasEverythingOnce() {
        let g = TypeFontInfo.of("AvenirNext-Regular").glyphs
        #expect(Set(g.map(\.id)).count == g.count && g.count > 400)
        #expect(g.contains { $0.text == "A" && !$0.isAlternate } && g.contains { $0.isAlternate })
        #expect(g.filter(GlyphCategory.currency.contains).contains { $0.text == "€" })
        #expect(g.filter(GlyphCategory.basicLatin.contains).allSatisfy { $0.text.unicodeScalars.first!.value < 0x7f })
    }

    @Test func aBrokenTableIsSafe() {
        var s = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            var b = [UInt8](repeating: 0, count: 300)
            for i in b.indices { b[i] = UInt8.random(in: 0...12, using: &s) }
            _ = GSUBTable(b, glyphs: 500)
        }
    }

    @Test func plainRunsAreWrittenAsBefore() throws {
        let plain = try JSONEncoder().encode(TextRun("a"))
        let s = String(decoding: plain, as: UTF8.self)
        #expect(!s.contains("openType") && !s.contains("axes") && !s.contains("alternate") && !s.contains("characterStyle"))
        var r = TextRun("a")
        r.set(.swash, true); r.stylisticSets = [3, 25]; r.axes = ["wght": 640]; r.alternate = AlternateGlyph(font: "X", glyph: 7); r.characterStyle = UUID()
        #expect(r.stylisticSets == [3])
        #expect(try JSONDecoder().decode(TextRun.self, from: JSONEncoder().encode(r)) == r)
    }
}

@Suite struct TypeStylesTests {
    private func document(_ t: TextContent) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: 800, height: 400, ppi: 72), layers: [DocLayer(.text(t))])
    }
    private func content(_ d: PhotonDocument) -> TextContent {
        if case .text(let t) = d.layers[0].content { return t }
        return text("?")
    }
    private var heading: ParagraphTypeStyle {
        var r = TextRun(""), p = ParagraphStyle()
        r.font = "Georgia"; r.size = 60; r.tracking = 20
        p.alignment = .center; p.spaceAfter = 12
        return .from(r, p, name: "Heading")
    }
    private var strong: CharacterTypeStyle {
        var r = TextRun("")
        r.fauxBold = true; r.color = RGB(1, 0, 0)
        return CharacterTypeStyle(name: "Strong", fields: [.fauxBold, .color], character: r)
    }

    @Test func aParagraphStyleFormatsItsParagraph() {
        let h = heading, st = TypeStyles(paragraph: [h])
        let t = text("Title\nBody").applying(paragraph: h.id, to: 0...0, styles: st)
        #expect(t.runs.count == 2 && t.runs[0].text == "Title\n" && t.runs[0].font == "Georgia" && t.runs[0].size == 60)
        #expect(t.runs[1].font == "HelveticaNeue" && t.runs[1].size == 40)
        #expect(t.paragraphStyle(0).alignment == .center && t.paragraphStyle(0).style == h.id && t.paragraphStyle(1).style == nil)
        #expect(t.plainText == "Title\nBody")
    }

    @Test func aCharacterStyleSetsOnlyItsOwn() {
        let h = heading, s = strong, st = TypeStyles(paragraph: [h], character: [s])
        var t = text("one two").applying(paragraph: h.id, to: nil, styles: st)
        t = t.applying(character: s.id, to: NSRange(location: 4, length: 3), styles: st)
        #expect(t.runs.map(\.text) == ["one ", "two"])
        #expect(t.runs[1].fauxBold && t.runs[1].color == RGB(1, 0, 0) && t.runs[1].font == "Georgia" && t.runs[1].characterStyle == s.id)
        // None: the paragraph's own again
        t = t.applying(character: nil, to: NSRange(location: 4, length: 3), styles: st)
        #expect(t.runs.count == 1 && !t.runs[0].fauxBold && t.runs[0].characterStyle == nil)
    }

    @Test func overridesShowAndClear() {
        let h = heading, s = strong, st = TypeStyles(paragraph: [h], character: [s])
        var t = text("one two").applying(paragraph: h.id, to: nil, styles: st)
        #expect(t.overrides(paragraph: 0, styles: st).characters.isEmpty && t.overrides(paragraph: 0, styles: st).paragraph.isEmpty)
        t = t.applying(character: s.id, to: NSRange(location: 0, length: 3), styles: st)
        #expect(t.overrides(paragraph: 0, styles: st).characters.isEmpty)               // a character style isn't an override
        t = t.styled(NSRange(location: 4, length: 3)) { $0.size = 80 }.paragraphsStyled { $0.alignment = .right }
        #expect(t.overrides(paragraph: 0, styles: st) == ([.size], [.alignment]))
        let c = t.clearingOverrides(paragraphs: nil, styles: st)
        #expect(c.overrides(paragraph: 0, styles: st) == ([], []) && c.runs.allSatisfy { $0.size == 60 } && c.runs[0].fauxBold)
        var r = c.runs[0]
        r.fauxBold = false
        #expect(TextContent.overrides(r, character: s) == [.fauxBold])
        var u = c
        u.runs[0] = r
        #expect(u.clearingOverrides(characters: NSRange(location: 0, length: 3), styles: st).runs[0].fauxBold)
    }

    @Test func changingAStyleChangesItsTypeButNotOverrides() {
        let h = heading
        var d = document(text("Title\nBody"))
        d.setParagraphStyle(h)
        let st = d.styles
        d.editTexts { $0.applying(paragraph: h.id, to: nil, styles: st).styled(NSRange(location: 0, length: 5)) { $0.size = 90 } }
        var k = h
        k.character.size = 30; k.character.font = "Courier"; k.paragraph.alignment = .right
        d.setParagraphStyle(k)
        let t = content(d)
        #expect(t.runs.allSatisfy { $0.font == "Courier" })
        #expect(t.style(at: 2).size == 90 && t.style(at: 8).size == 30)                    // the override stays
        #expect(t.paragraphStyles.allSatisfy { $0.alignment == .right })
    }

    @Test func redefiningTakesTheTypesLook() {
        let h = heading
        var t = text("Title")
        t = t.applying(paragraph: h.id, to: nil, styles: TypeStyles(paragraph: [h])).styled { $0.size = 77; $0.underline = true }
        let n = h.redefined(by: t.runs[0], t.paragraphStyle(0))
        #expect(n.id == h.id && n.name == "Heading" && n.character.size == 77 && n.character.underline)
        #expect(t.overrides(paragraph: 0, styles: TypeStyles(paragraph: [n])) == ([], []))
        let c = strong.redefined(by: t.runs[0])
        #expect(c.fields.isSuperset(of: [.fauxBold, .color, .size, .underline]) && !c.character.fauxBold)
    }

    @Test func aDeletedStyleLeavesTheLook() {
        let h = heading, s = strong
        var d = document(text("Title"))
        d.setParagraphStyle(h); d.setCharacterStyle(s)
        let st = d.styles
        d.editTexts { $0.applying(paragraph: h.id, to: nil, styles: st).applying(character: s.id, to: nil, styles: st) }
        let before = content(d)
        d.deleteStyles([h.id, s.id])
        let t = content(d)
        #expect(d.typeStyles == nil && t.paragraphStyle(0).style == nil && t.runs[0].characterStyle == nil)
        #expect(t.runs[0].look == before.runs[0].look && t.paragraphStyle(0).look == before.paragraphStyle(0).look)
    }

    @Test func loadingAddsOnlyNewNames() {
        var a = TypeStyles(paragraph: [heading], character: [strong])
        var other = heading
        other.name = "Caption"
        #expect(a.load(TypeStyles(paragraph: [heading, other], character: [strong])) == 1)
        #expect(a.paragraph.map(\.name) == ["Heading", "Caption"] && Set(a.paragraph.map(\.id)).count == 2)
        #expect(a.freeName("Paragraph Style", character: false) == "Paragraph Style 1")
    }

    @Test func savedWithTheDocument() throws {
        var d = document(text("Title"))
        #expect(!String(decoding: try JSONEncoder().encode(d), as: UTF8.self).contains("typeStyles"))
        d.setParagraphStyle(heading); d.setCharacterStyle(strong)
        let st = d.styles
        d.editTexts { $0.applying(paragraph: st.paragraph[0].id, to: nil, styles: st) }
        #expect(try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d)) == d)
    }

    @Test func pointTextStaysOnItsAnchor() {
        var d = document(text("Title"))
        let old = content(d), a = TypeLayout(old, ppi: 72)
        let at = a.anchor.applying(old.transform.affine(content: a.size))
        d.setParagraphStyle(heading)
        let st = d.styles
        var h = st.paragraph[0]
        h.paragraph.alignment = .left
        d.setParagraphStyle(h)
        let now = d.styles
        d.editTexts { $0.applying(paragraph: h.id, to: nil, styles: now) }
        let new = content(d), b = TypeLayout(new, ppi: 72)
        let to = b.anchor.applying(new.transform.affine(content: b.size))
        #expect(abs(to.x - at.x) < 0.5 && abs(to.y - at.y) < 0.5 && b.size.height > a.size.height)
    }
}
