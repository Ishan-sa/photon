import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

@Suite struct WebGalleryTests {
    let dir: URL
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("web-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// A JPEG with a place, a camera and a copyright in it.
    func photo(_ name: String, _ w: Int, _ h: Int, in sub: String = "") throws -> SlidePhoto {
        let d = dir.appendingPathComponent(sub), u = d.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let cg = CIContext().createCGImage(CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)), from: CGRect(x: 0, y: 0, width: w, height: h))!
        let out = CGImageDestinationCreateWithURL(u as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(out, cg, [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 49.2, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 123.1, kCGImagePropertyGPSLongitudeRef: "W"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCopyright: "Someone", kCGImagePropertyTIFFModel: "Test Camera"],
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(out))
        return SlidePhoto(PhotoItem(master: u), EditSettings())
    }
    func maker(_ g: WebGallery = .init()) throws -> WebGalleryMaker { try WebGalleryMaker(g, keywords: KeywordList()) }
    func props(_ u: URL) -> [CFString: Any] { CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:] }

    @Test func aFolderThatWorksByItself() throws {
        var g = WebGallery()
        g.siteTitle = "12 Maple"; g.title = .filename; g.largeSize = 600; g.thumbnailSize = 100
        let list = [try photo("a.jpg", 900, 600), try photo("b.jpg", 200, 400)]
        let out = dir.appendingPathComponent("site"), made = try maker(g).export(list, to: out)
        #expect(made.url.path == out.path && made.photos == 2 && made.failed.isEmpty)
        let big = props(out.appendingPathComponent("images/large/a.jpg")), small = props(out.appendingPathComponent("images/thumbs/a.jpg"))
        #expect(big[kCGImagePropertyPixelWidth] as? Int == 600 && big[kCGImagePropertyPixelHeight] as? Int == 400)
        #expect(small[kCGImagePropertyPixelHeight] as? Int == 200 && small[kCGImagePropertyPixelWidth] as? Int == 300)
        // never made bigger
        #expect(props(out.appendingPathComponent("images/large/b.jpg"))[kCGImagePropertyPixelHeight] as? Int == 400)

        let html = try String(contentsOf: out.appendingPathComponent("index.html"), encoding: .utf8)
        #expect(html.contains("<h1>12 Maple</h1>") && html.contains("href=\"images/large/a.jpg\"") && html.contains("src=\"images/thumbs/b.jpg\"") && html.contains("width=\"600\" height=\"400\""))
        #expect(!html.contains("http"))                                                          // nothing from anywhere else
        // a second one doesn't go over it, and nothing's left behind
        #expect(try maker(g).export(list, to: out).url.lastPathComponent == "site 2")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".photon") }.isEmpty)
    }

    @Test(arguments: ExportMetadata.allCases) func wherePhotosWereTakenIsNeverWritten(_ m: ExportMetadata) throws {
        var g = WebGallery()
        g.metadata = m
        let p = try photo("a.jpg", 300, 200)
        #expect(props(p.item.master)[kCGImagePropertyGPSDictionary] != nil)
        let out = try maker(g).export([p], to: dir.appendingPathComponent("site")).url
        let big = props(out.appendingPathComponent("images/large/a.jpg")), tiff = big[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(big[kCGImagePropertyGPSDictionary] == nil && props(out.appendingPathComponent("images/thumbs/a.jpg"))[kCGImagePropertyGPSDictionary] == nil)
        #expect(tiff?[kCGImagePropertyTIFFCopyright] as? String == "Someone")
        #expect((tiff?[kCGImagePropertyTIFFModel] != nil) == (m == .all))
        // nor in the preview's
        let shown = CGImageSourceCreateWithData(try maker(g).picture(p, thumbnail: false) as CFData, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        #expect(shown != nil && shown?[kCGImagePropertyGPSDictionary] == nil)
    }

    @Test func namesAreSafeAndEachOnce() throws {
        let list = [try photo("a b#1.jpg", 9, 9), try photo("A.jpg", 9, 9), try photo("a.jpg", 9, 9, in: "two"), try photo("Übung.jpg", 9, 9)]
        #expect(WebGalleryMaker.names(list) == ["a-b-1.jpg", "A.jpg", "a-2.jpg", "Übung.jpg"])
        let html = WebGalleryPage.html(.init(), [WebPhoto(file: "Übung.jpg", width: 9, height: 9, title: "", caption: "")])
        #expect(html.contains("images/large/%C3%9Cbung.jpg") || html.contains("images/large/Übung.jpg"))
    }

    @Test func wordsAreNeverMarkup() {
        var g = WebGallery()
        let bad = "<script>alert('x')</script>\"&"
        g.siteTitle = bad; g.collectionTitle = bad; g.collectionDescription = bad; g.contactInfo = bad; g.link = "https://a.com/?a=1&b='"
        let html = WebGalleryPage.html(g, [WebPhoto(file: "a.jpg", width: 3, height: 2, title: bad, caption: bad)])
        #expect(!html.contains("<script>alert") && html.contains("&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;&quot;&amp;"))
        #expect(html.contains("href=\"https://a.com/?a=1&amp;b=&#39;\""))
    }

    @Test func links() {
        func address(_ s: String) -> String? { var g = WebGallery(); g.link = s; #expect((g.problem == nil) == (g.address != nil || s.isEmpty)); return g.address }
        #expect(address("studio.com") == "https://studio.com" && address("me@studio.com") == "mailto:me@studio.com" && address("http://a.b/c") == "http://a.b/c")
        for s in ["javascript:alert(1)", "data:text/html,x", "file:///etc/hosts", "two words.com", "/local.html", "plain", "https://"] { #expect(address(s) == nil, "\(s)") }
        #expect(address("") == nil)
    }

    @Test func photosThatCannotBeReadAreLeftOut() throws {
        let bad = dir.appendingPathComponent("bad.jpg")
        try Data("no".utf8).write(to: bad)
        let broken = SlidePhoto(PhotoItem(master: bad), EditSettings()), out = dir.appendingPathComponent("site")
        let made = try maker().export([broken, try photo("a.jpg", 90, 60)], to: out)
        #expect(made.photos == 1 && made.failed.map(\.photo.lastPathComponent) == ["bad.jpg"])
        #expect(!(try String(contentsOf: made.url.appendingPathComponent("index.html"), encoding: .utf8)).contains("bad.jpg"))
        let none = dir.appendingPathComponent("none")
        #expect(throws: ModuleProblem.self) { try maker().export([broken], to: none) }
        #expect(throws: CancellationError.self) { try maker().export([broken], to: none, cancelled: { true }) }
        #expect(!FileManager.default.fileExists(atPath: none.path))
    }

    @Test func settings() throws {
        let g = try WebGallery().merging(["style": "track", "largeSize": 1200, "background": ["r": 0, "g": 0, "b": 0]])
        #expect(g.style == .track && g.largeSize == 1200 && g.background.r == 0)
        for bad: [String: Any] in [["style": "round"], ["quality": 0], ["thumbnailSize": 5], ["link": "javascript:x"], ["nope": 1]] { #expect(throws: ModuleProblem.self) { try WebGallery().merging(bad) } }
        #expect(WebGallery.builtIns.map(\.name) == ["Classic Gallery", "Grid Gallery", "Square Gallery", "Track Gallery"] && WebGallery.builtIns.allSatisfy { $0.settings.problem == nil })
    }
}
