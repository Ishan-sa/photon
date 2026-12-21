import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// Unusual files and the files that go with a photo (2026-12-21 audit).
@Suite(.serialized, .isolatedEngines) struct PhotosAuditFilesTests {
    static func props(_ u: URL) -> [CFString: Any] { PhotosAuditOwnerTests.props(u) }

    @Test func trashingAPhotoTakesEverythingThatIsItsAndNothingElse() throws {
        let dir = PhotosAuditMergeTests.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func touch(_ n: String) { try! Data("x".utf8).write(to: dir.appendingPathComponent(n)) }
        for n in ["a.ARW", "a.JPG", "a.xmp", "a.ARW.photon.json", "a.ARW.copy-1.photon.json", "a.ARW.copy-12.photon.json",
                  "ab.ARW", "ab.ARW.photon.json", "ab.xmp", "b.ARW", "b.DNG", "b.xmp", "b.ARW.photon.json", "c.jpg", "c.xmp"] { touch(n) }
        let fills = FillStore.folder(for: dir.appendingPathComponent("a.ARW"))
        try FileManager.default.createDirectory(at: fills, withIntermediateDirectories: true)
        let items = try PhotoScanner.scan(dir, separateJPEGs: false)
        func files(_ n: String) -> [String] { PhotoScanner.files(of: items.first { $0.master.lastPathComponent == n }!).map(\.lastPathComponent) }
        #expect(files("a.ARW").first == "a.ARW")
        #expect(Set(files("a.ARW")) == ["a.ARW", "a.JPG", "a.xmp", "a.ARW.photon.json", "a.ARW.copy-1.photon.json", "a.ARW.copy-12.photon.json", ".a.ARW.photon"])
        // b.xmp is as much the DNG's: it stays with it
        #expect(Set(files("b.ARW")) == ["b.ARW", "b.ARW.photon.json"])
        #expect(Set(files("c.jpg")) == ["c.jpg", "c.xmp"])
    }

    @Test func photosInTheTrashLeaveEveryCollection() throws {
        var lib = CollectionLibrary()
        let a = URL(fileURLWithPath: "/tmp/x/a.jpg"), b = URL(fileURLWithPath: "/tmp/x/b.jpg")
        let one = try lib.create("One", kind: .collection, photos: [a, b]), two = try lib.create("Two", kind: .collection, photos: [a])
        lib.removeEverywhere([a])
        #expect(lib[one]?.photos == [CollectionLibrary.key(b)] && lib[two]?.photos == [])
    }

    @Test func takingAMarkBackLeavesWhatWasSetSince() {
        let before = LibraryMetadata(rating: 2, keywords: ["sea"]), after = LibraryMetadata(rating: 5, keywords: ["sea"])
        var now = after
        now.flag = .pick; now.keywords = ["sea", "dusk"]
        let back = now.changed(from: after, to: before)
        #expect(back.rating == 2 && back.flag == .pick && back.keywords == ["sea", "dusk"])
        #expect(back.changed(from: before, to: after) == now)
    }

    @Test func aStepKeepsItsStampThroughUndoAndRedo() {
        var a = EditSettings(), b = EditSettings()
        a.light.exposure = 1; b.light.exposure = 2
        var h = EditHistory()
        h.record(from: EditSettings(), to: a, stamp: 4)
        h.record(from: a, to: b, stamp: 9)
        #expect(h.undo.last?.stamp == 9)
        #expect(h.undo(from: b) == a && h.redo.last?.stamp == 9 && h.undo.last?.stamp == 4)
        #expect(h.redo(from: a) == b && h.undo.last?.stamp == 9)
    }

    /// A 60 × 40 scene, upright: red top left, green top right, blue bottom left, white bottom right.
    static func corner(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> (UInt8, UInt8, UInt8) {
        switch (x < w / 2, y < h / 2) { case (true, true): (220, 20, 20); case (false, true): (20, 200, 20); case (true, false): (20, 20, 220); default: (240, 240, 240) }
    }

    /// The scene stored the way a camera held in orientation `o` stores it.
    static func stored(_ o: Int, w: Int, h: Int) -> CGImage {
        let (sw, sh) = o >= 5 ? (h, w) : (w, h)
        return TestImages.cgImage(sw, sh) { x, y in
            let (ux, uy): (Int, Int) = switch o {
            case 2: (w - 1 - x, y)
            case 3: (w - 1 - x, h - 1 - y)
            case 4: (x, h - 1 - y)
            case 5: (y, x)
            case 6: (w - 1 - y, x)
            case 7: (w - 1 - y, h - 1 - x)
            case 8: (y, h - 1 - x)
            default: (x, y)
            }
            return corner(ux, uy, w, h)
        }
    }

    static func corners(_ img: CIImage) -> [String] {
        let (w, h, p) = TestImages.srgb8(img)
        func name(_ x: Int, _ y: Int) -> String {
            let i = (y * w + x) * 4
            let (r, g, b) = (Int(p[i]), Int(p[i + 1]), Int(p[i + 2]))
            return min(r, g, b) > 180 ? "white" : r > max(g, b) + 60 ? "red" : g > max(r, b) + 60 ? "green" : b > max(r, g) + 60 ? "blue" : "\(r),\(g),\(b)"
        }
        return [name(w / 4, h / 4), name(w * 3 / 4, h / 4), name(w / 4, h * 3 / 4), name(w * 3 / 4, h * 3 / 4)]
    }
    static let upright = ["red", "green", "blue", "white"]

    @Test(arguments: 1...8) func everyOrientationIsUprightEverywhere(_ o: Int) async throws {
        let dir = PhotosAuditMergeTests.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let u = dir.appendingPathComponent("o\(o).jpg")
        TestImages.write(Self.stored(o, w: 240, h: 160), to: u, type: .jpeg, props: [kCGImagePropertyOrientation: o, kCGImageDestinationLossyCompressionQuality: 0.95])
        let src = try SourceImage(url: u, isRAW: false)
        #expect(src.size == CGSize(width: 240, height: 160))
        #expect(Self.corners(Pipeline.render(src, EditSettings(), maxDimension: nil)) == Self.upright, "full size")
        #expect(Self.corners(Pipeline.render(src, EditSettings(), maxDimension: 120)) == Self.upright, "proxy")
        let r = try Exporter(options: ExportOptions()).export(ExportJob(item: PhotoItem(master: u), settings: EditSettings()), name: "e.jpg", to: dir)
        #expect(r.error == nil && r.size == CGSize(width: 240, height: 160))
        let e = try SourceImage(url: dir.appendingPathComponent("e.jpg"), isRAW: false)
        #expect(Self.corners(Pipeline.render(e, EditSettings(), maxDimension: nil)) == Self.upright, "exported")
        let s = try Enhance.enhance(photo: u, isRAW: false, settings: EditSettings(), options: EnhanceOptions(superResolution: true), upscaler: NearestTileModel())
        let sr = try SourceImage(url: s.output, isRAW: false)
        #expect(sr.size == CGSize(width: 480, height: 320) && Self.corners(Pipeline.render(sr, EditSettings(), maxDimension: nil)) == Self.upright, "Super Resolution")
        #expect(Self.corners(BaseCurveView.shown(try MergeSource(url: u).linear(maxDimension: nil))) == Self.upright, "merge source")
        #expect(Self.corners(BaseCurveView.shown(try MergeSource(url: u).linear(maxDimension: 120))) == Self.upright, "merge preview source")
        let pkg = DocumentPackage(directory: dir.appendingPathComponent("o\(o).photon"))
        let doc = try DocumentFactory.fromPhoto(u, settings: EditSettings(), into: pkg)
        #expect(doc.canvas.width == 240 && doc.canvas.height == 160)
        #expect(Self.corners(DocumentRenderer(package: pkg).render(doc, scale: 1)) == Self.upright, "Edit in Compose")
    }

    /// A linear picture as it's seen (JPEG sources go through the inverse base curve).
    enum BaseCurveView {
        static func shown(_ i: CIImage) -> CIImage { i.applyingFilter("CIExposureAdjust", parameters: ["inputEV": 0.6]).applyingFilter("CIColorClamp") }
    }

    @Test func greyCMYKDeepAndTinyPhotosDevelopAndExport() async throws {
        let dir = PhotosAuditMergeTests.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func make(_ name: String, _ w: Int, _ h: Int, bits: Int, space: CFString, comps: Int, info: UInt32, type: UTType, fill: UInt8) -> URL {
            let bpp = bits * comps, row = w * bpp / 8
            let data = Data(repeating: fill, count: row * h)
            let cg = CGImage(width: w, height: h, bitsPerComponent: bits, bitsPerPixel: bpp, bytesPerRow: row, space: CGColorSpace(name: space)!, bitmapInfo: CGBitmapInfo(rawValue: info),
                             provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            let u = dir.appendingPathComponent(name)
            TestImages.write(cg, to: u, type: type)
            return u
        }
        let none = CGImageAlphaInfo.none.rawValue
        let files = [
            make("grey.jpg", 90, 60, bits: 8, space: CGColorSpace.genericGrayGamma2_2, comps: 1, info: none, type: .jpeg, fill: 128),
            make("grey16.tif", 90, 60, bits: 16, space: CGColorSpace.genericGrayGamma2_2, comps: 1, info: none, type: .tiff, fill: 128),
            make("cmyk.jpg", 90, 60, bits: 8, space: CGColorSpace.genericCMYK, comps: 4, info: none, type: .jpeg, fill: 60),
            make("cmyk.tif", 90, 60, bits: 8, space: CGColorSpace.genericCMYK, comps: 4, info: none, type: .tiff, fill: 60),
            make("rgb16.png", 90, 60, bits: 16, space: CGColorSpace.adobeRGB1998, comps: 3, info: none, type: .png, fill: 100),
            make("one.png", 1, 1, bits: 8, space: CGColorSpace.sRGB, comps: 3, info: none, type: .png, fill: 90),
            make("line.jpg", 300, 1, bits: 8, space: CGColorSpace.sRGB, comps: 3, info: none, type: .jpeg, fill: 90),
            make("Küche – 厨房 🏠.jpg", 90, 60, bits: 8, space: CGColorSpace.sRGB, comps: 3, info: none, type: .jpeg, fill: 90),
        ]
        var e = EditSettings()
        e.light.exposure = 0.3; e.light.clarity = 20; e.detail.sharpenAmount = 40; e.effects.vignetteAmount = -20; e.effects.grainAmount = 10
        e.crop = CropRect(x: 0.1, y: 0.1, w: 0.7, h: 0.7); e.transform.rotate = 2
        for u in files {
            let src = try SourceImage(url: u, isRAW: false)
            let plain = PhotosAuditMergeTests.mean(Pipeline.render(src, EditSettings(), maxDimension: nil))
            let small = PhotosAuditMergeTests.mean(Pipeline.render(src, EditSettings(), maxDimension: 40))
            #expect(plain.max()! > 20 && plain.max()! < 252, "\(u.lastPathComponent) shows \(plain)")
            for c in 0..<3 { #expect(abs(plain[c] - small[c]) < 6, "\(u.lastPathComponent): full \(plain), preview \(small)") }
            for (n, format) in ExportOptions.Format.allCases.enumerated() {
                var o = ExportOptions(); o.format = format; o.resize = .longEdge; o.resizeValue = 50
                try Sidecar.save(e, for: u)
                #expect(try Sidecar.load(for: u) == e)
                let r = try Exporter(options: o).export(ExportJob(item: PhotoItem(master: u), settings: n == 0 ? EditSettings() : e), name: "out\(n)." + format.fileExtension, to: dir)
                #expect(r.error == nil, "\(u.lastPathComponent) → \(format.label): \(r.error ?? "")")
                #expect(r.bytes > 0 && SourceImage.orientedSize(dir.appendingPathComponent(r.name)) == r.size, "\(u.lastPathComponent) → \(format.label) \(r.size) \(r.bytes)")
                if n == 0 {
                    let back = PhotosAuditMergeTests.mean(Pipeline.render(try SourceImage(url: dir.appendingPathComponent(r.name), isRAW: false), EditSettings(), maxDimension: nil))
                    for c in 0..<3 { #expect(abs(plain[c] - back[c]) < 6, "\(u.lastPathComponent) exported: \(plain) → \(back)") }
                }
            }
        }
    }

    @Test func brokenFilesAreRefusedNotExported() async throws {
        let dir = PhotosAuditMergeTests.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let good = PhotosAuditMergeTests.photo(dir, "good.jpg", w: 600, h: 400)
        let data = try Data(contentsOf: good)
        try Data().write(to: dir.appendingPathComponent("zero.jpg"))
        try Data("not a photo".utf8).write(to: dir.appendingPathComponent("text.jpg"))
        try Data().write(to: dir.appendingPathComponent("zero.ARW"))
        try data.prefix(200).write(to: dir.appendingPathComponent("header.jpg"))
        let raw = dir.appendingPathComponent("raw.dng")
        try EnhanceFixtures.writeRAW(EnhanceFixtures.scene(), to: raw)
        try Data(contentsOf: raw).prefix(900).write(to: dir.appendingPathComponent("cut.dng"))
        for n in ["zero.jpg", "text.jpg", "zero.ARW", "header.jpg", "cut.dng"] {
            let u = dir.appendingPathComponent(n), item = PhotoItem(master: u)
            let r = try Exporter(options: ExportOptions()).export(ExportJob(item: item, settings: EditSettings()), name: n + ".out.jpg", to: dir)
            #expect(r.error != nil, "\(n) was exported as \(r.size)")
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(n + ".out.jpg").path), "\(n)")
        }
        // a merge says which photo it can't read
        #expect(throws: (any Error).self) { try PhotoMerge.mergeHDR([good, dir.appendingPathComponent("zero.jpg")], options: HDRMergeOptions()) }
    }
}
