import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// Title, caption, creator and copyright: kept with the photo's marks, written into exports.
@Suite struct PhotoTextsTests {
    @Test func oldMarksStayAsTheyWere() throws {
        let old = Data(#"{"rating":3,"flag":"pick","label":"none"}"#.utf8)
        let m = try JSONDecoder().decode(LibraryMetadata.self, from: old)
        #expect(m.texts.isEmpty && m.rating == 3)
        #expect(!String(decoding: try JSONEncoder().encode(m), as: UTF8.self).contains("texts"))
        var n = m
        n.texts.title = "A day out"
        #expect(try JSONDecoder().decode(LibraryMetadata.self, from: JSONEncoder().encode(n)) == n)
        #expect(!LibraryMetadata(texts: PhotoTexts(caption: "x")).isEmpty)
    }

    @Test func undoingOneKeepsTheOthers() {
        let a = LibraryMetadata(), b = LibraryMetadata(texts: PhotoTexts(title: "T"))
        let now = LibraryMetadata(texts: PhotoTexts(title: "T", caption: "C"))
        #expect(now.changed(from: b, to: a).texts == PhotoTexts(caption: "C"))
    }

    @Test func overAndDifferent() {
        let file = PhotoTexts(title: "File", creator: "Sam")
        #expect(PhotoTexts(title: "").over(file) == PhotoTexts(title: "", creator: "Sam"))
        #expect(PhotoTexts(title: "File", caption: "New", creator: "Alex").different(from: file) == PhotoTexts(caption: "New", creator: "Alex"))
    }

    @Test func anExportCarriesThemAndTheyReadBack() throws {
        let ctx = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let own: [CFString: Any] = [kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCObjectName: "Old title", kCGImagePropertyIPTCByline: ["Sam"]]]
        let m = LibraryMetadata(texts: PhotoTexts(title: "Büro at dusk", caption: "Two people\nby a window", copyright: "© 2026 Someone"))
        for f in [ExportOptions.Format.jpeg, .tiff] {
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("texts-\(UUID().uuidString).\(f == .jpeg ? "jpg" : "tif")")
            defer { try? FileManager.default.removeItem(at: u) }
            try ImageWriter.encode(ctx.makeImage()!, format: f, quality: 80, metadata: ImageWriter.mark(own, m, keywords: KeywordList(), keepsKeywords: false)).write(to: u)
            #expect(PhotoTexts.inFiles(u) == PhotoTexts(title: "Büro at dusk", caption: "Two people\nby a window", creator: "Sam", copyright: "© 2026 Someone"))
        }
        // an emptied one is gone, and Copyright Only leaves the title out
        let gone = ImageWriter.mark(own, LibraryMetadata(texts: PhotoTexts(title: "", copyright: "©")), keywords: KeywordList(), keepsKeywords: false)
        let iptc = gone[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        #expect(iptc?[kCGImagePropertyIPTCObjectName] == nil && iptc?[kCGImagePropertyIPTCByline] != nil)
        let only = ExportMetadata.copyrightOnly.filtered(ImageWriter.mark(own, m, keywords: KeywordList(), keepsKeywords: false), removePeople: false, removeLocation: false)
        let left = only[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        #expect(left?.count == 1 && left?[kCGImagePropertyIPTCCopyrightNotice] as? String == "© 2026 Someone")
    }

    @Test func theFilterFindsThem() {
        let item = PhotoItem(master: URL(fileURLWithPath: "/p/a.jpg"), companion: nil)
        let f = LibraryFilter(text: "dusk")
        #expect(f.matches(item, LibraryMetadata(texts: PhotoTexts(title: "Office at Dusk"))))
        #expect(!f.matches(item, LibraryMetadata()))
    }
}
