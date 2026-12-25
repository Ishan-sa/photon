import AppKit
import CoreText
import Foundation
import Testing
@testable import PhotonCore

/// Find and Replace Text, Check Spelling, missing fonts, Match Font and Search.
@Suite struct TextSearchTests {
    private func layer(_ s: String, _ name: String? = nil, font: String = "HelveticaNeue", box: Double? = nil) -> DocLayer {
        var r = TextRun(s); r.font = font
        var t = TextContent(runs: [r], transform: LayerTransform(x: 200, y: 100))
        if let box { t.boxWidth = box; t.boxHeight = box }
        var l = DocLayer(.text(t)); l.name = name ?? l.content.defaultName
        return l
    }
    private func doc(_ ls: [DocLayer]) -> PhotonDocument {
        var d = PhotonDocument(canvas: DocCanvas(width: 400, height: 200))
        d.layers = ls
        return d
    }
    private func text(_ d: PhotonDocument, _ i: Int) -> TextContent { if case .text(let t) = d.allLayers[i].content { t } else { TextContent(runs: [], transform: LayerTransform(x: 0, y: 0)) } }

    @Test func rangesFollowTheOptions() {
        let s = "Cat cats concat café CAT"
        func n(_ q: TextSearch) -> [Int] { q.ranges(in: s).map(\.location) }
        #expect(n(TextSearch("cat")) == [0, 4, 12, 21])
        #expect(n(TextSearch("cat", caseSensitive: true)) == [4, 12])
        #expect(n(TextSearch("cat", wholeWord: true)) == [0, 21])
        #expect(n(TextSearch("cafe")).isEmpty && n(TextSearch("cafe", ignoreAccents: true)) == [16])
        #expect(n(TextSearch("")).isEmpty)
        #expect(TextSearch("aa").ranges(in: "aaaa").count == 2)
        // characters outside the first plane count as Foundation counts them
        #expect(TextSearch("x").ranges(in: "🙂x") == [NSRange(location: 2, length: 1)])
    }

    @Test func replacingKeepsStylesAnchorsAndNames() {
        var two = layer("one two one")
        if case .text(let t) = two.content { two.content = .text(t.styled(NSRange(location: 8, length: 3)) { $0.size = 60 }) }
        var hidden = layer("one"); hidden.visible = false
        var locked = layer("one"); locked.locks.all = true
        var d = doc([two, layer("ones", "Named"), hidden, locked])
        let q = TextSearch("one"), ps = q.places(in: d)
        #expect(ps.count == 3 && ps[0].layer == d.layers[1].id)               // from the top of the panel, the hidden and locked ones left out
        let before = text(d, 0)
        TextSearch.replace(ps, with: "three", in: &d)
        let t = text(d, 0)
        #expect(t.plainText == "three two three" && text(d, 1).plainText == "threes")
        #expect(t.runs.map(\.size) == [36, 60] && t.runs[1].text == "three")
        #expect(text(d, 2).plainText == "one" && text(d, 3).plainText == "one")
        #expect(d.layers[0].name == d.layers[0].content.defaultName && d.layers[1].name == "Named")
        func anchor(_ t: TextContent) -> CGPoint { let l = TypeLayout(t, ppi: d.canvas.ppi); return l.anchor.applying(t.transform.affine(content: l.size)) }
        #expect(abs(anchor(before).x - anchor(t).x) < 0.01 && abs(anchor(before).y - anchor(t).y) < 0.01)
        TextSearch.replace(TextSearch("threes").places(in: d), with: "", in: &d)
        #expect(text(d, 1).plainText.isEmpty)
    }

    @MainActor @Test func spellingFindsWhatIsWrong() {
        let d = doc([layer("The hosue is lovely"), layer("Recieve the keys")])
        let m = SpellingCheck.mistakes(in: d, language: "en")
        #expect(m.map(\.word) == ["Recieve", "hosue"])
        #expect(m.last?.suggestions.contains("house") == true && m.last?.place.range == NSRange(location: 4, length: 5))
        #expect(SpellingCheck.mistakes(in: d, language: "en", ignoring: ["Recieve"]).count == 1)
        #expect(SpellingCheck.mistakes(in: d, only: [d.layers[0].id], language: "en").map(\.word) == ["hosue"])
    }

    @Test func missingFontsAreFoundAndReplaced() {
        var d = doc([layer("a", font: "NoSuchFont-Bold"), layer("b", font: "Georgia"), layer("c", font: "NoSuchFont-Bold")])
        let used = DocumentFonts.used(in: d)
        #expect(used.map(\.font) == ["NoSuchFont-Bold", "Georgia"] && used[0].layers.count == 2 && !used[0].isHere && used[1].isHere)
        #expect(DocumentFonts.replace(["NoSuchFont-Bold": "Georgia-Bold"], in: &d) == 2)
        #expect(DocumentFonts.missing(in: d).isEmpty && text(d, 0).runs[0].font == "Georgia-Bold" && text(d, 1).runs[0].font == "Georgia")
        #expect(DocumentFonts.replace(["Georgia": "Georgia"], in: &d) == 0)
    }

    /// A line set in a font, dark on light or light on dark, is that font again.
    @Test(arguments: [("Georgia-Bold", false), ("Didot", true), ("Futura-Medium", false), ("CourierNewPSMT", true)])
    func matchFontNamesTheFont(font: String, inverse: Bool) async throws {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Harbour View", attributes: [
            kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName(font as CFString, 64, nil),
            kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(gray: inverse ? 0.95 : 0.1, alpha: 1)]))
        let c = try #require(CGContext(data: nil, width: 640, height: 160, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(gray: inverse ? 0.15 : 0.9, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 640, height: 160))
        c.textPosition = CGPoint(x: 40, y: 60)
        CTLineDraw(line, c)
        let m = try await FontMatcher.match(try #require(c.makeImage()))
        #expect(m.text == "Harbour View")
        // a family's twin (Courier New and Courier New PS) may tie with it
        let first = m.matches.prefix(3).map { CTFontCopyFamilyName(CTFontCreateWithName($0.font as CFString, 12, nil)) as String }
        #expect(first.first == CTFontCopyFamilyName(CTFontCreateWithName(font as CFString, 12, nil)) as String, "\(m.matches.prefix(4))")
        // and stands out from other families' (thin strokes lose more to their edges, so the numbers differ)
        let family = first.first ?? "", other = m.matches.first { CTFontCopyFamilyName(CTFontCreateWithName($0.font as CFString, 12, nil)) as String != family }
        #expect((m.matches.first?.score ?? 0) > (other?.score ?? 0) + 0.02 && (m.matches.first?.score ?? 0) > 0.6, "\(m.matches.prefix(6))")
    }

    @Test func matchFontNeedsType() async throws {
        let c = try #require(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let blank = try #require(c.makeImage())
        await #expect(throws: FontMatchError.noText) { try await FontMatcher.match(blank) }
    }

    @Test func searchRanksTitles() {
        #expect(CommandSearch.find("levels").first?.id == "image.levels")
        #expect(CommandSearch.find("feather").first?.id == "select.feather")
        #expect(CommandSearch.find("flip horiz").contains { $0.path == ["Edit", "Transform"] })
        #expect(CommandSearch.find("guide layout").first?.title == "New Guide Layout…")
        #expect(CommandSearch.find("lasso").contains { $0.area == .tools })
        #expect(CommandSearch.find("Fill").filter { $0.place == "Edit ▸ Fill" }.count == 1)
        #expect(CommandSearch.find("  ").isEmpty && CommandSearch.find("qqzz").isEmpty)
    }
}
