import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// File ▸ Scripts, on pictures drawn here.
@Suite struct ScriptsTests {
    static func dir() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("scripts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// A picture of rectangles on one colour, top left first.
    static func drawing(_ w: Int, _ h: Int, _ ground: (Int, Int, Int), _ boxes: [(CGRect, (Int, Int, Int))] = []) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        func fill(_ r: CGRect, _ k: (Int, Int, Int)) {
            c.setFillColor(CGColor(srgbRed: CGFloat(k.0) / 255, green: CGFloat(k.1) / 255, blue: CGFloat(k.2) / 255, alpha: 1))
            c.fill(CGRect(x: r.minX, y: CGFloat(h) - r.maxY, width: r.width, height: r.height))
        }
        fill(CGRect(x: 0, y: 0, width: w, height: h), ground)
        for (r, k) in boxes { fill(r, k) }
        return c.makeImage()!
    }

    static func save(_ cg: CGImage, _ u: URL, _ props: [CFString: Any] = [:]) throws {
        let type = u.pathExtension == "png" ? UTType.png : u.pathExtension == "tif" ? UTType.tiff : .jpeg
        let d = try #require(CGImageDestinationCreateWithURL(u as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(d, cg, props as CFDictionary)
        #expect(CGImageDestinationFinalize(d))
    }

    static func open(_ u: URL) throws -> (CGImage, [CFString: Any]) {
        let s = try #require(CGImageSourceCreateWithURL(u as CFURL, nil))
        return (try #require(CGImageSourceCreateImageAtIndex(s, 0, nil)), CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] ?? [:])
    }

    static func rgb(_ cg: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(cg, in: CGRect(x: -x, y: y + 1 - cg.height, width: cg.width, height: cg.height))
        let p = c.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Int(p[$0]) }
    }
    static func near(_ a: [Int], _ b: [Int], _ by: Int = 3) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= by } }

    @Test func fitImageByHand() {
        let c = DocumentFactory.blank(width: 6000, height: 4000, background: .white).canvas, small = DocumentFactory.blank(width: 300, height: 200, background: .white).canvas
        func size(_ f: FitImage, _ c: DocCanvas) -> [Int]? { f.size(for: c).map { [$0.0, $0.1] } }
        #expect(size(FitImage(width: 1024, height: 1024), c) == [1024, 683])                   // 4000 × 1024 / 6000 = 682.67
        #expect(size(FitImage(width: 5000, height: 1000), c) == [1500, 1000])
        #expect(size(FitImage(width: 900, height: 900), small) == [900, 600])
        #expect(size(FitImage(width: 900, height: 900, dontEnlarge: true), small) == nil)
        #expect(size(FitImage(width: 300, height: 900), small) == nil)
        #expect(FitImage(width: 0, height: 10).problem != nil && FitImage(width: 30_000, height: 1).problem == nil && FitImage(width: 30_001, height: 1).problem != nil)
    }

    // MARK: Layers

    static func box(_ n: String, _ r: CGRect, _ k: RGB) -> DocLayer {
        DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(origin: .zero, size: r.size)), fill: FillContent(.solid(k)), transform: LayerTransform(x: r.midX, y: r.midY))), name: n)
    }

    @Test func emptyLayersGo() throws {
        let u = try Self.dir()
        defer { try? FileManager.default.removeItem(at: u) }
        let pkg = DocumentPackage(directory: u.appendingPathComponent("a.photon"))
        try pkg.ensureFolders()
        var d = DocumentFactory.blank(width: 100, height: 80, background: .white)
        func paint(_ n: String) -> DocLayer { DocLayer(.paint(PaintContent(width: 100, height: 80, transform: .centred(in: d.canvas))), name: n) }
        var locked = paint("locked"); locked.locks.all = true
        var hidden = paint("hidden"); hidden.visible = false
        let full = Self.box("full", CGRect(x: 10, y: 10, width: 30, height: 30), RGB(1, 0, 0))
        let nested = DocLayer(.group(GroupContent(children: [DocLayer(.group(GroupContent(children: [paint("deep")])), name: "inner")])), name: "outer")
        let kept = DocLayer(.group(GroupContent(children: [paint("beside"), full])), name: "kept")
        d.layers += [paint("empty"), locked, hidden, nested, kept, DocLayer(.adjustment(Adjustment.Kind.invert.defaultAdjustment), name: "invert")]
        #expect(LayerScript.deleteEmptyLayers.applies(to: d))
        let r = try LayerScript.deleteEmptyLayers.run(on: &d, renderer: DocumentRenderer(package: pkg))
        #expect(Set(r.layers) == ["empty", "hidden", "deep", "inner", "outer", "beside"])
        #expect(d.allLayers.map(\.name).sorted() == ["Background", "full", "invert", "kept", "locked"])
        // nothing left to do, and the only layer stays
        #expect(try LayerScript.deleteEmptyLayers.run(on: &d, renderer: DocumentRenderer(package: pkg)).layers.isEmpty)
        var one = DocumentFactory.blank(width: 10, height: 10, background: .transparent)
        #expect(try LayerScript.deleteEmptyLayers.run(on: &one, renderer: DocumentRenderer(package: pkg)).layers.isEmpty && one.layers.count == 1)
    }

    @Test func effectsAndMasksGoIntoThePixels() throws {
        let u = try Self.dir()
        defer { try? FileManager.default.removeItem(at: u) }
        let pkg = DocumentPackage(directory: u.appendingPathComponent("a.photon"))
        try pkg.ensureFolders()
        var d = DocumentFactory.blank(width: 100, height: 80, background: .white)
        var a = Self.box("styled", CGRect(x: 10, y: 10, width: 30, height: 30), RGB(1, 0, 0))
        a.styles = [.colorOverlay(StyleColorOverlay(color: RGB(0, 0, 1)))]
        var b = Self.box("masked", CGRect(x: 50, y: 10, width: 40, height: 40), RGB(0, 1, 0))
        b.vectorMask = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 40)))
        d.layers += [a, b]
        let before = DocumentRenderer(package: pkg).cgImage(DocumentRenderer(package: pkg).picture(d, scale: 1), colorSpace: .sRGB)!
        #expect(Self.near(Self.rgb(before, 20, 20), [0, 0, 255]))
        #expect(LayerScript.flattenEffects.applies(to: d) && LayerScript.flattenMasks.applies(to: d))
        #expect(try LayerScript.flattenEffects.run(on: &d, renderer: DocumentRenderer(package: pkg)).layers == ["styled"])
        #expect(try LayerScript.flattenMasks.run(on: &d, renderer: DocumentRenderer(package: pkg)).layers == ["masked"])
        #expect(d.allLayers.allSatisfy { $0.styles.isEmpty && $0.mask == nil && $0.vectorMask == nil } && d.layers.map(\.name) == ["Background", "styled", "masked"])
        #expect(!LayerScript.flattenEffects.applies(to: d) && !LayerScript.flattenMasks.applies(to: d))
        let r = DocumentRenderer(package: pkg), after = r.cgImage(r.picture(d, scale: 1), colorSpace: .sRGB)!
        for (x, y) in [(20, 20), (5, 5), (55, 30), (65, 45), (75, 30), (95, 70)] { #expect(Self.near(Self.rgb(before, x, y), Self.rgb(after, x, y)), "\(x), \(y)") }
        #expect(Self.near(Self.rgb(after, 75, 30), [255, 255, 255]))
    }

    // MARK: Image Processor

    @Test func processesAFolder() throws {
        let u = try Self.dir()
        defer { try? FileManager.default.removeItem(at: u) }
        let from = u.appendingPathComponent("in"), sub = from.appendingPathComponent("day 2"), out = u.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Self.save(Self.drawing(300, 200, (200, 40, 40), [(CGRect(x: 0, y: 0, width: 150, height: 200), (20, 60, 180))]), from.appendingPathComponent("one.png"),
                      [kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [400]]])
        try Self.save(Self.drawing(100, 200, (30, 160, 60)), sub.appendingPathComponent("two.jpg"))
        try Data("not a photo".utf8).write(to: from.appendingPathComponent("broken.jpg"))
        let bytes = try Data(contentsOf: from.appendingPathComponent("one.png"))
        #expect(SourceFiles.list([from]).map(\.lastPathComponent) == ["broken.jpg", "one.png"])
        let files = SourceFiles.list([from], subfolders: true)
        #expect(files.map(\.lastPathComponent) == ["broken.jpg", "one.png", "two.jpg"])

        var p = ImageProcessor()
        #expect(p.jpeg && p.quality == 5 && !p.psd && p.maximizeCompatibility && !p.tiff && !p.lzw && p.includeICC && !p.convertToSRGB)
        p.psd = true; p.tiff = true; p.lzw = true; p.copyright = "© Nobody"
        p.jpegFit = .init(on: true, width: 60, height: 60)
        var made = try p.run(files.map { ContactSheet.Source($0) }, to: .init(out, keeping: from))
        #expect(made.map { $0.error == nil } == [false, true, true])
        func name(_ x: URL) -> String { x.standardizedFileURL.path.replacingOccurrences(of: out.standardizedFileURL.path + "/", with: "") }
        #expect(made[1].files.map(name) == ["JPEG/one.jpg", "PSD/one.psd", "TIFF/one.tif"])
        #expect(made[2].files.map(name) == ["day 2/JPEG/two.jpg", "day 2/PSD/two.psd", "day 2/TIFF/two.tif"])
        let (j, jp) = try Self.open(made[1].files[0]), (t, tp) = try Self.open(made[1].files[2]), (j2, _) = try Self.open(made[2].files[0])
        #expect(j.width == 60 && j.height == 40 && j2.width == 30 && j2.height == 60 && t.width == 300 && t.height == 200)
        #expect(Self.near(Self.rgb(j, 10, 20), [20, 60, 180], 8) && Self.near(Self.rgb(t, 250, 100), [200, 40, 40]))
        #expect((tp[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFCompression] as? Int == 5)
        #expect((jp[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifISOSpeedRatings] as? [Int] == [400])
        for f in [made[1].files[0], made[1].files[2]] { #expect(PhotoTexts.inFiles(f).copyright == "© Nobody") }
        #expect(tp[kCGImagePropertyProfileName] != nil)

        // again: nothing is written over
        made = try p.run([ContactSheet.Source(files[1])], to: .init(out))
        #expect(made[0].files.map(name) == ["JPEG/one-2.jpg", "PSD/one-2.psd", "TIFF/one-2.tif"])
        #expect(try Data(contentsOf: from.appendingPathComponent("one.png")) == bytes)
        // beside the source
        var q = ImageProcessor(); q.includeICC = false
        let own = try #require(try q.run([ContactSheet.Source(files[2])], to: .init())[0].files.first)
        #expect(own.standardizedFileURL.path == sub.appendingPathComponent("JPEG/two.jpg").standardizedFileURL.path)
        let bare = try Data(contentsOf: own), tagged = try Data(contentsOf: made[0].files[0])
        #expect(!bare.contains(Data("ICC_PROFILE".utf8)) && tagged.contains(Data("ICC_PROFILE".utf8)))
    }

    @Test func aPSDsOptions() throws {
        let u = try Self.dir()
        defer { try? FileManager.default.removeItem(at: u) }
        let photo = u.appendingPathComponent("one.png")
        try Self.save(Self.drawing(60, 40, (200, 40, 40)), photo)
        let o = try OpenedSource(ContactSheet.Source(photo))
        o.doc.layers.append(Self.box("blue", CGRect(x: 0, y: 0, width: 30, height: 40), RGB(0, 0, 1)))
        let r = DocumentRenderer(package: o.package), whole = u.appendingPathComponent("whole.psd"), lean = u.appendingPathComponent("lean.psd")
        _ = try PSDExport.write(o.doc, renderer: r, to: whole, copyright: "", profile: true, compatible: true)
        _ = try PSDExport.write(o.doc, renderer: r, to: lean, copyright: "© Nobody", profile: false, compatible: false)
        let (a, ap) = try Self.open(whole)
        #expect(Self.near(Self.rgb(a, 10, 10), [0, 0, 255]) && Self.near(Self.rgb(a, 50, 10), [200, 40, 40]) && ap[kCGImagePropertyProfileName] != nil)
        // no picture of all layers in it, and it says so (macOS then puts the layers together itself)
        let f = try PSDFile.parse(try Data(contentsOf: lean)), blank = try #require(try f.decodeComposite())
        #expect(blank.count == 3 && blank.allSatisfy { $0.count == 2400 && $0.allSatisfy { $0 == 255 } } && f.resources.first { $0.id == 0x0421 }?.data[4] == 0)
        let bytes = try Data(contentsOf: lean), full = try Data(contentsOf: whole)
        #expect(bytes.contains(Data("© Nobody".utf8)) && !bytes.contains(Data("acsp".utf8)) && full.contains(Data("acsp".utf8)))
        // the layers are all there
        let pkg = DocumentPackage(directory: u.appendingPathComponent("back.photon"))
        try pkg.ensureFolders()
        let back = try PSDImport.read(lean, into: pkg).document, rr = DocumentRenderer(package: pkg), shown = try #require(rr.cgImage(rr.picture(back, scale: 1), colorSpace: .sRGB))
        #expect(back.layers.count == 2 && Self.near(Self.rgb(shown, 10, 10), [0, 0, 255]) && Self.near(Self.rgb(shown, 50, 10), [200, 40, 40]))
    }

    // MARK: Statistics

    /// Three shots of one wall, a passer-by at another place in each: the median has none of them.
    @Test func theMedianTakesPassersByOut() throws {
        let u = try Self.dir()
        defer { try? FileManager.default.removeItem(at: u) }
        for i in 0..<3 {
            try Self.save(Self.drawing(120, 80, (180, 170, 90), [(CGRect(x: 10 + i * 35, y: 30, width: 20, height: 50), (20, 20, 20))]), u.appendingPathComponent("shot \(i + 1).png"))
        }
        let pkg = DocumentPackage(directory: u.appendingPathComponent("out.photon"))
        var made = try StackStatistics(.median).run(SourceFiles.list([u]).filter { $0.pathExtension == "png" }.map { ContactSheet.Source($0) }, into: pkg)
        #expect(made.files.count == 3 && made.failed.isEmpty && made.document.layers.count == 1 && made.document.canvas.width == 120 && made.document.canvas.height == 80)
        #expect(LayerStack.applies(to: made.document.layer(made.layer)))
        for x in [20, 55, 90, 5] { #expect(try Self.near(StackModeTests.pixel(made.document, pkg, x, 60), [180, 170, 90, 255])) }
        StackModeTests.set(.minimum, made.layer, &made.document)
        for x in [20, 55, 90] { #expect(try Self.near(StackModeTests.pixel(made.document, pkg, x, 60), [20, 20, 20, 255])) }
        #expect(throws: (any Error).self) { try StackStatistics(.mean).run([ContactSheet.Source(u.appendingPathComponent("shot 1.png"))], into: DocumentPackage(directory: u.appendingPathComponent("no.photon"))) }
    }

    /// The same scene 6 and 9 pixels off: aligned, the range of the three is next to nothing.
    @Test func alignsHandheldShots() throws {
        let u = try Self.dir()
        defer { try? FileManager.default.removeItem(at: u) }
        var boxes: [(CGRect, (Int, Int, Int))] = []
        for i in 0..<160 {
            boxes.append((CGRect(x: (i * 97) % 640, y: (i * 61) % 440, width: 12 + (i * 7) % 40, height: 10 + (i * 11) % 34), ((i * 53) % 256, (i * 101) % 256, (i * 29) % 256)))
        }
        for (i, (dx, dy)) in [(6, -4), (0, 0), (-9, 5)].enumerated() {
            try Self.save(Self.drawing(600, 400, (120, 120, 120), boxes.map { ($0.0.offsetBy(dx: CGFloat(dx - 20), dy: CGFloat(dy - 20)), $0.1) }), u.appendingPathComponent("\(i).png"))
        }
        let files = SourceFiles.list([u]).map { ContactSheet.Source($0) }
        func range(_ align: Bool, _ name: String) throws -> Double {
            let pkg = DocumentPackage(directory: u.appendingPathComponent(name)), m = try StackStatistics(.range, align: align).run(files, into: pkg)
            if align { #expect(m.aligned.sorted() == ["0", "2"]) }
            let r = DocumentRenderer(package: pkg), cg = try #require(r.cgImage(r.render(m.document, scale: 1), colorSpace: .sRGB))
            var sum = 0, n = 0
            for y in stride(from: 40, to: 360, by: 9) { for x in stride(from: 40, to: 560, by: 9) { sum += Self.rgb(cg, x, y).reduce(0, +); n += 3 } }
            return Double(sum) / Double(n)
        }
        let off = try range(false, "off.photon"), on = try range(true, "on.photon")
        print("range of three shots: \(off) as they are, \(on) aligned")
        #expect(off > 20 && on < off / 4)
    }
}
