import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

@Suite struct ContactSheetTests {
    static func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("contact-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    @discardableResult
    static func photo(_ name: String, _ w: Int, _ h: Int, _ c: (Double, Double, Double), in d: URL) throws -> URL {
        let img = CIImage(color: CIColor(red: c.0, green: c.1, blue: c.2)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        let cg = try #require(CIContext().createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
        let u = d.appendingPathComponent(name)
        try ImageWriter.encode(cg, format: .png, quality: 100, metadata: [:]).write(to: u)
        return u
    }
    static func small() -> ContactSheet {
        var s = ContactSheet()
        s.width = 400; s.height = 300; s.ppi = 72; s.columns = 2; s.rows = 2; s.fontSize = 10
        return s
    }
    static func packages(_ d: URL) -> (Int) throws -> DocumentPackage {
        { n in let p = DocumentPackage(directory: d.appendingPathComponent("\(ContactSheet.pageName(n)).photon")); try p.ensureFolders(); return p }
    }
    /// A pixel of the page, 0…255, from the top left.
    static func pixel(_ p: ContactSheet.Page, _ x: Int, _ y: Int) throws -> [Int] {
        let r = DocumentRenderer(package: p.package)
        let cg = try #require(r.cgImage(r.render(p.document, scale: 1), colorSpace: .sRGB))
        var b = [UInt8](repeating: 0, count: 4)
        let c = try #require(CGContext(data: &b, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(cg, in: CGRect(x: -x, y: y - cg.height + 1, width: cg.width, height: cg.height))
        return b.map(Int.init)
    }
    static func near(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 3 } }

    @Test func cellsFillThePageInOrder() {
        var s = Self.small()
        let a = (0..<4).map { s.cell($0) }
        #expect(a[0].photo.minX == 3 && a[0].photo.minY == 3)            // auto-spacing: a hundredth of the short side
        #expect(a[1].photo.minY == a[0].photo.minY && a[1].photo.minX > a[0].photo.maxX)
        #expect(abs(a[3].caption.maxX - 397) < 0.01 && abs(a[3].caption.maxY - 297) < 0.01)
        #expect(a[0].photo.maxY == a[0].caption.minY)
        s.order = .down
        #expect(s.cell(1).photo == a[2].photo && s.cell(2).photo == a[1].photo)
        s.autoSpacing = false; s.horizontal = 20; s.vertical = 10; s.caption = false
        #expect(s.cell(0).photo == CGRect(x: 20, y: 10, width: 170, height: 135))
        #expect(s.pages(for: 0) == 0 && s.pages(for: 4) == 1 && s.pages(for: 5) == 2)
        #expect(ContactSheet().problem == nil && s.problem == nil)
        s.horizontal = 200
        #expect(s.problem?.contains("no room") == true)
        s = Self.small(); s.columns = 0
        #expect(s.problem != nil)
        s = Self.small(); s.fontSize = 200
        #expect(s.problem?.contains("smaller caption") == true)
    }

    @Test func layersPagesAndPictures() throws {
        let d = try Self.folder()
        defer { try? FileManager.default.removeItem(at: d) }
        let red = try Self.photo("red.png", 600, 300, (1, 0, 0), in: d), green = try Self.photo("green.png", 30, 60, (0, 1, 0), in: d)
        let bad = d.appendingPathComponent("bad.jpg")
        try Data("no picture".utf8).write(to: bad)
        var s = Self.small()
        s.flatten = false
        let r = try s.make([red, bad, green, red, red, green], package: Self.packages(d))
        #expect(r.failed.map(\.photo) == [bad])
        #expect(r.pages.map(\.photos) == [[red, green, red, red], [green]])       // the unreadable one leaves no hole
        let layers = r.pages[0].document.layers
        #expect(layers.map(\.name) == ["Background", "red", "red.png", "green", "green.png", "red", "red.png", "red", "red.png"])
        #expect(layers[0].isBackground)
        // the photo is stored at its printed size, a small one keeps its pixels and is enlarged
        guard case .image(let i) = layers[1].content, case .image(let g) = layers[3].content else { Issue.record("not images"); return }
        let box = s.cell(0).photo
        #expect(abs(Double(i.pixelWidth) - box.width) <= 1.5 && abs(i.transform.scaleX - 1) < 0.02)
        #expect(g.pixelWidth == 30 && g.transform.scaleX > 1.5)
        #expect(Self.near(try Self.pixel(r.pages[0], Int(box.midX), Int(box.midY)), [255, 0, 0, 255]))
        #expect(Self.near(try Self.pixel(r.pages[0], Int(s.cell(1).photo.midX), Int(box.minY) + 4), [0, 255, 0, 255]))
        #expect(Self.near(try Self.pixel(r.pages[0], 1, 1), [255, 255, 255, 255]))

        // flattened: one Background that looks the same, and nothing else kept on disk
        s.flatten = true
        let flatFolder = d.appendingPathComponent("flat", isDirectory: true)
        let f = try s.make([red, green], package: Self.packages(flatFolder))
        #expect(f.pages.count == 1 && f.pages[0].document.layers.map(\.name) == ["Background"])
        #expect(Self.near(try Self.pixel(f.pages[0], Int(box.midX), Int(box.midY)), [255, 0, 0, 255]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.pages[0].package.assetsDirectory.path).count == 1)
    }

    @Test func editsDocumentsAndRotation() throws {
        let d = try Self.folder()
        defer { try? FileManager.default.removeItem(at: d) }
        let wide = try Self.photo("wide.png", 600, 300, (0.2, 0.4, 0.8), in: d)
        var e = EditSettings()
        e.crop = CropRect(x: 0, y: 0, w: 0.25, h: 1)               // tall now: 150 × 300
        try Sidecar.save(e, for: wide)
        var s = Self.small()
        s.flatten = false; s.caption = false
        let box = s.cell(0).photo.size
        let tall = try s.thumbnail(.init(wide), in: box)
        #expect(tall.height > tall.width)
        s.rotate = true
        let turned = try s.thumbnail(.init(wide), in: box)
        #expect(turned.width > turned.height && turned.width > tall.width)
        // a document goes on as it looks
        let p = DocumentPackage(directory: d.appendingPathComponent("doc.photon"))
        try p.write(DocumentFactory.blank(width: 80, height: 40, background: .color, color: RGB(0, 0, 1)), preview: nil)
        let r = try s.make([p.directory], package: Self.packages(d))
        #expect(r.failed.isEmpty)
        #expect(Self.near(try Self.pixel(r.pages[0], Int(s.cell(0).photo.midX), Int(s.cell(0).photo.midY)), [0, 0, 255, 255]))
        // one open in the app: as it is there, not as it was saved
        s.caption = true
        let now = DocumentFactory.blank(width: 80, height: 40, background: .color, color: RGB(1, 0, 0))
        let o = try s.make([ContactSheet.Source(now, in: p, name: "Untitled-1")], package: Self.packages(d.appendingPathComponent("open")))
        #expect(Self.near(try Self.pixel(o.pages[0], Int(s.cell(0).photo.midX), Int(s.cell(0).photo.midY)), [255, 0, 0, 255]))
        #expect(o.pages[0].document.layers.last?.name == "Untitled-1")
    }

    @Test func longNamesAreShortened() {
        let s = Self.small(), box = s.cell(0).caption
        func shown(_ n: String) -> (String, Double) {
            guard case .text(let t) = s.captionLayer(n, in: box).content else { return ("", 0) }
            return (t.plainText, TypeLayout.cached(t, ppi: s.ppi).size.width)
        }
        #expect(shown("DSC_0001.ARW").0 == "DSC_0001.ARW")
        let long = shown("a very long file name that goes on and on and on and never ends.jpeg")
        #expect(long.0.contains("…") && long.0.hasPrefix("a ve") && long.0.hasSuffix(".jpeg") && long.1 <= box.width && long.1 > box.width * 0.85)
    }

    @Test func foldersInNameOrderAndStopping() throws {
        let d = try Self.folder()
        defer { try? FileManager.default.removeItem(at: d) }
        for n in ["p10.png", "p2.png", "p1.png"] { try Self.photo(n, 20, 20, (1, 1, 0), in: d) }
        try Data().write(to: d.appendingPathComponent("notes.txt"))
        let sub = d.appendingPathComponent("more", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Self.photo("a.png", 20, 20, (1, 1, 0), in: sub)
        #expect(ContactSheet.sources([d]).map(\.lastPathComponent) == ["p1.png", "p2.png", "p10.png"])
        #expect(ContactSheet.sources([d], subfolders: true).map(\.lastPathComponent) == ["p1.png", "p2.png", "p10.png", "a.png"])
        #expect(ContactSheet.sources([d.appendingPathComponent("p2.png"), d.appendingPathComponent("notes.txt"), d.appendingPathComponent("gone.png")]).count == 1)
        #expect(throws: CancellationError.self) {
            try Self.small().make(ContactSheet.sources([d]), package: Self.packages(d.appendingPathComponent("out")), progress: { $0 < 1 })
        }
    }
}
