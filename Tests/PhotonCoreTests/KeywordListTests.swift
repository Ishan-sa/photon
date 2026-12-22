import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

@Suite struct KeywordListTests {
    @Test func typingNestsKeywordsAsLightroomDoes() {
        var l = KeywordList()
        #expect(l.take("Places > Dubai > Marina, sunset; Pool < Places, sea|Beach") == ["Marina", "sunset", "Pool", "Beach"])
        #expect(l.path(of: "marina") == "Places|Dubai|Marina" && l.path(of: "Pool") == "Places|Pool" && l.path(of: "Beach") == "sea|Beach")
        #expect(l.take("MARINA, , sunset") == ["Marina", "sunset"])          // the list's spelling, and no second one
        #expect(Set(l.descendants(of: "Places")) == ["Dubai", "Marina", "Pool"])
        #expect(l.tags.count == 7)
        // a loop typed isn't made
        _ = l.take("Marina > Places")
        #expect(l["Places"]?.parent == nil && l.path(of: "Marina") == "Places|Dubai|Marina")
    }

    @Test func changesKeepTheListWhole() throws {
        var l = KeywordList()
        _ = l.take("Places > Dubai > Marina, sunset")
        #expect(throws: KeywordError.taken("sunset")) { try l.create(KeywordTag("Sunset")) }
        #expect(throws: KeywordError.taken("sunset")) { try l.edit("Marina", to: KeywordTag("SUNSET")) }
        #expect(throws: KeywordError.loop("Places")) { try l.move("Places", into: "Marina") }
        #expect(throws: KeywordError.badName("a,b")) { try l.create(KeywordTag("a,b")) }
        #expect(throws: KeywordError.badName("")) { try l.create(KeywordTag("  ")) }
        try l.edit("Dubai", to: KeywordTag("dubai", parent: "Places"))          // only its case
        try l.edit("dubai", to: KeywordTag("UAE", parent: "Places", synonyms: ["Emirates", "emirates", "uae"]))
        #expect(l.path(of: "Marina") == "Places|UAE|Marina" && l["UAE"]?.synonyms == ["Emirates"])
        #expect(l.purge(used: ["marina"]) == ["sunset"])
        #expect(Set(l.delete(["UAE"])) == ["UAE", "Marina"] && l.tags.map(\.name) == ["Places"])
        // a file with a loop, a double and a missing parent
        let odd = #"{"tags":[{"name":"a","parent":"b"},{"name":"b","parent":"a"},{"name":"A"},{"name":"c","parent":"gone"},{"bad":1}]}"#
        let r = try JSONDecoder().decode(KeywordList.self, from: Data(odd.utf8))
        #expect(r.tags.map(\.name) == ["a", "b", "c"] && r["c"]?.parent == nil)
        #expect(r.ancestors(of: "a").count + r.ancestors(of: "b").count == 1)
    }

    @Test func undoingAChangeKeepsWhatCameAfter() throws {
        var a = KeywordList()
        _ = a.take("Places > Dubai > Marina, sunset")
        var b = a
        try b.edit("Dubai", to: KeywordTag("UAE", parent: "Places"))
        var now = b
        _ = now.take("Beach, UAE > Pool")
        let undone = now.changed(from: b, to: a)
        #expect(undone.path(of: "Marina") == "Places|Dubai|Marina" && undone["UAE"] == nil && undone["Beach"] != nil && undone["Pool"] != nil)
        #expect(b.changed(from: b, to: a).tags.map(\.name).sorted() == a.tags.map(\.name).sorted())
        var c = a
        c.delete(["Places"])
        let back = c.changed(from: c, to: a)
        #expect(back.path(of: "Marina") == "Places|Dubai|Marina" && back.tags.count == a.tags.count)
    }

    @Test func countsTakeInWhatsInside() {
        var l = KeywordList()
        _ = l.take("Places > Dubai > Marina, Places > Pool")
        let t = KeywordTally([["Marina", "Pool"], ["marina"], ["Beach"], []], in: l)
        #expect(["Places", "Dubai", "Marina", "Pool", "beach", "x"].map(t.count) == [2, 2, 2, 1, 1, 0])
        #expect(t.rows(l).map { "\($0.depth)\($0.name)" } == ["0Beach", "0Places", "1Dubai", "2Marina", "1Pool"])
        #expect(t.rows(l, closed: ["places"]).map(\.name) == ["Beach", "Places"])
        #expect(t.rows(l, closed: ["places"], filter: "mari").map(\.name) == ["Places", "Dubai", "Marina"])
    }

    @Test func lightroomsTextFileGoesOutAndIn() throws {
        var l = KeywordList()
        _ = l.take("Places > Dubai > Marina")
        try l.edit("Marina", to: KeywordTag("Marina", parent: "Dubai", synonyms: ["harbour"]))
        try l.create(KeywordTag("private", export: false))
        let text = l.text(also: ["Zoo"])
        #expect(text == "Places\n\tDubai\n\t\tMarina\n\t\t\t{harbour}\n[private]\nZoo\n")
        var n = KeywordList()
        #expect(try n.read(text.replacingOccurrences(of: "\n", with: "\r\n")) == 5)
        #expect(n.path(of: "Marina") == "Places|Dubai|Marina" && n["Marina"]?.synonyms == ["harbour"] && n["private"]?.export == false)
        #expect(try n.read(text) == 0)                                          // again: nothing twice
    }

    @Test func exportOptionsSayWhatGoesAlong() throws {
        var l = KeywordList()
        _ = l.take("Places > Dubai > Marina, private")
        try l.edit("Marina", to: KeywordTag("Marina", parent: "Dubai", synonyms: ["harbour"]))
        #expect(l.exported(["Marina", "new"]).flat == ["Marina", "new", "harbour", "Dubai", "Places"])
        #expect(l.exported(["Marina", "new"]).hierarchy == ["Places|Dubai|Marina", "new"])
        try l.edit("Dubai", to: KeywordTag("Dubai", parent: "Places", export: false))
        #expect(l.exported(["Marina"]).hierarchy == ["Places|Marina"])
        try l.edit("Marina", to: KeywordTag("Marina", parent: "Dubai", synonyms: ["harbour"], exportContaining: false, exportSynonyms: false))
        #expect(l.exported(["Marina", "Dubai"]).flat == ["Marina"])
    }

    // MARK: Exported files

    private struct Marks: Equatable { var keywords: [String] = [], rating = "", label = "", hierarchy: [String] = [] }

    private func marks(_ u: URL) -> Marks {
        guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let m = CGImageSourceCopyMetadataAtIndex(s, 0, nil) else { return Marks() }
        func list(_ p: String) -> [String] {
            guard let t = CGImageMetadataCopyTagWithPath(m, nil, p as CFString) else { return [] }
            return (CGImageMetadataTagCopyValue(t) as? [CGImageMetadataTag] ?? []).compactMap { CGImageMetadataTagCopyValue($0) as? String }
        }
        func one(_ p: String) -> String { CGImageMetadataCopyStringValueWithPath(m, nil, p as CFString) as String? ?? "" }
        return Marks(keywords: list("dc:subject"), rating: one("xmp:Rating"), label: one("xmp:Label"), hierarchy: list("lr:hierarchicalSubject"))
    }

    /// A photo with "old" among its own keywords and two stars.
    private func photo(_ dir: URL, _ name: String) -> PhotoItem {
        let u = dir.appendingPathComponent(name)
        let c = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(red: 0.7, green: 0.4, blue: 0.2, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let d = ImageWriter.encode(c.makeImage()!, quality: 90, metadata: [kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCKeywords: ["old"], kCGImagePropertyIPTCStarRating: 2] as [CFString: Any]])
        try! d.write(to: u)
        return PhotoItem(master: u)
    }

    @Test func exportsCarryKeywordsStarsAndLabel() async throws {
        let d = TestImages.dir(), a = photo(d, "a.jpg"), untouched = photo(d, "b.jpg"), cleared = photo(d, "c.jpg")
        var l = KeywordList()
        _ = l.take("Places > Dubai")
        try Sidecar.saveMetadata(LibraryMetadata(rating: 4, label: .red, keywords: ["Dubai", "plage été"]), for: a.id)
        try Sidecar.saveMetadata(LibraryMetadata(flag: .pick), for: cleared.id)
        for f in ExportOptions.Format.allCases {
            var o = ExportOptions()
            o.format = f
            let out = d.appendingPathComponent("out-\(f)")
            let r = await (try Exporter(options: o, keywords: l)).run([a, untouched, cleared].map { ExportJob(item: $0, settings: EditSettings()) }, to: out)
            #expect(r.allSatisfy { $0.error == nil })
            let m = r.map { marks(out.appendingPathComponent($0.name)) }
            #expect(m[0] == Marks(keywords: ["Dubai", "plage été", "Places"], rating: "4", label: "Red", hierarchy: ["Places|Dubai", "plage été"]), "\(f)")
            #expect(m[1].keywords == ["old"] && m[1].rating == "2", "\(f)")          // nothing changed in the library: as it came
            #expect(m[2].keywords.isEmpty && m[2].rating != "2", "\(f)")             // cleared there: gone from the export
        }
        // under a size cap they're counted in, and Copyright Only leaves them out
        var o = ExportOptions()
        o.maxKB = 60
        let capped = d.appendingPathComponent("capped"), r = await (try Exporter(options: o, keywords: l)).run([ExportJob(item: a, settings: EditSettings())], to: capped)
        #expect(r[0].error == nil && r[0].bytes <= 60_000 && marks(capped.appendingPathComponent(r[0].name)).label == "Red")
        o.maxKB = nil; o.metadata = .copyrightOnly
        let bare = d.appendingPathComponent("bare"), q = await (try Exporter(options: o, keywords: l)).run([ExportJob(item: a, settings: EditSettings())], to: bare)
        #expect(marks(bare.appendingPathComponent(q[0].name)) == Marks())
    }

    @Test func aVirtualCopyWithNoKeywordsKeepsTheOriginals() async throws {
        let d = TestImages.dir(), c = photo(d, "a.jpg").virtualCopy(1)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 5), for: c.id)
        let out = d.appendingPathComponent("out"), r = await (try Exporter(options: ExportOptions(), keywords: KeywordList())).run([ExportJob(item: c, settings: EditSettings())], to: out)
        let m = marks(out.appendingPathComponent(r[0].name))
        #expect(m.keywords == ["old"] && m.rating == "5")
    }
}

@Suite struct KeywordListSpeedTests {
    /// A list as big as working photographers keep: selecting a photo mustn't wait for it.
    @Test func aBigListStaysQuick() {
        let t0 = Date()
        var l = KeywordList()
        for a in 0..<30 { for b in 0..<100 { _ = l.take("group \(a) > keyword \(a)-\(b)") } }
        let t1 = Date()
        let photos = (0..<20_000).map { i in ["keyword \(i % 30)-\(i % 100)", "only on photos \(i % 1500)"] }
        let tally = KeywordTally(photos, in: l), t2 = Date()
        let rows = tally.rows(l), t3 = Date()
        #expect(rows.count == 30 + 3000 + 1500 && rows.first { $0.name == "group 0" }!.count > 600)
        print(String(format: "keyword list: build %.0f ms, count %.0f ms, rows %.0f ms", t1.timeIntervalSince(t0) * 1000, t2.timeIntervalSince(t1) * 1000, t3.timeIntervalSince(t2) * 1000))
        #expect(t3.timeIntervalSince(t0) < 20)
    }
}
