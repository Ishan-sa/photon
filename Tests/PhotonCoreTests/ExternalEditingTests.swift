import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Photo ▸ Edit In: the files other programs get, what's never handed over, and noticing a save.
@Suite struct ExternalEditingTests {
    static func photo(_ dir: URL, _ name: String = "a.jpg", w: Int = 120, h: Int = 80) -> URL {
        let u = dir.appendingPathComponent(name)
        let cg = TestImages.cgImage(w, h) { x, y in (UInt8(40 + x), UInt8(60 + y), 90) }
        TestImages.write(cg, to: u, type: name.hasSuffix("png") ? .png : .jpeg,
                         props: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09"], kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test 1"]])
        return u
    }
    static func props(_ u: URL) throws -> [CFString: Any] {
        let s = try #require(CGImageSourceCreateWithURL(u as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any])
    }

    @Test(arguments: ExternalFileOptions.Format.allCases, [8, 16])
    func theCopyIsWhatWasAskedFor(_ format: ExternalFileOptions.Format, _ bits: Int) throws {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = PhotoItem(master: Self.photo(dir))
        let before = try Data(contentsOf: item.master)
        var e = EditSettings(); e.light.exposure = 1
        var o = ExternalFileOptions(); o.format = format; o.bitDepth = bits; o.colorSpace = .adobeRGB; o.resolution = 300; o.compression = .zip
        let p = try ExternalEdit.prepare(item, settings: e, marks: LibraryMetadata(rating: 4, keywords: ["House"]), what: .copyWithAdjustments, options: o, stack: true)
        #expect(p.file.lastPathComponent == "a-Edit." + format.fileExtension)
        let i = try Self.props(p.file)
        #expect(i[kCGImagePropertyDepth] as? Int == (format == .jpeg ? 8 : bits))
        #expect((i[kCGImagePropertyProfileName] as? String)?.contains("Adobe RGB") == true)
        #expect((i[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue.rounded() == 300)
        #expect(i[kCGImagePropertyHasAlpha] as? Bool != true)
        let info = PhotoInfo.read(p.file)
        #expect(info.pixelSize == CGSize(width: 120, height: 80))
        #expect(info.captureDate != nil && info.camera?.contains("Test 1") == true, "\(format): \(info)")
        if format == .tiff { #expect((i[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFCompression] as? Int == 8) }
        // it has the adjustments in its pixels, and none left to do
        let shown = TestImages.srgb8(try SourceImage(url: p.file, isRAW: false).image(light: LightParams(), maxDimension: nil))
        let want = TestImages.srgb8(Pipeline.render(try SourceImage(url: item.master, isRAW: false), e, maxDimension: nil))
        let k = (40 * 120 + 60) * 4
        for c in 0..<3 { #expect(abs(Int(shown.p[k + c]) - Int(want.p[k + c])) <= 3, "channel \(c)") }
        #expect(Sidecar.peek(for: p.file).map(\.isDefault) ?? true)
        // the marks, and on top of the original in a stack
        let m = try #require(Sidecar.metadata(for: p.file))
        #expect(m.rating == 4 && m.keywords == ["House"] && m.stack?.top == true)
        #expect(p.original?.stack?.id == m.stack?.id && p.original?.stack?.top == false)
        #expect(try Data(contentsOf: item.master) == before)
    }

    @Test func aRawIsNeverHandedOver() throws {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("a.ARW")
        try Data("not a real one".utf8).write(to: raw)
        for item in [PhotoItem(master: raw), PhotoItem(master: raw, copyIndex: 1), PhotoItem(master: dir.appendingPathComponent("b.dng"))] {
            #expect(ExternalEdit.choices(item) == [.copyWithAdjustments])
            for w in [ExternalEditWhat.copy, .original] {
                #expect(throws: ExternalEditError.raw(item.master.lastPathComponent)) {
                    try ExternalEdit.prepare(item, settings: EditSettings(), marks: LibraryMetadata(), what: w, options: ExternalFileOptions(), stack: false)
                }
            }
        }
        #expect(ExternalEdit.choices(PhotoItem(master: dir.appendingPathComponent("c.mov"))).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["a.ARW"])
    }

    /// A real one (a linear DNG): the copy has Photon's version of it, and the RAW isn't touched.
    @Test func aRawsCopyHasItsAdjustments() throws {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("r.dng")
        var img = PlanarImage(width: 300, height: 200)
        for i in img.data.indices { img.data[i] = 0.18 }
        try EnhanceDNGWriter.write(img, metadata: .init(make: "Test", model: "Camera", software: "Photon tests"), to: raw)
        let before = try Data(contentsOf: raw)
        func middle(_ exposure: Double) throws -> Int {
            var e = EditSettings(); e.light.exposure = exposure
            let p = try ExternalEdit.prepare(PhotoItem(master: raw), settings: e, marks: LibraryMetadata(), what: .copyWithAdjustments, options: ExternalFileOptions(), stack: true)
            #expect(p.file.pathExtension == "tif" && !PhotoItem(master: p.file).isRAW)
            let s = TestImages.srgb8(try SourceImage(url: p.file, isRAW: false).image(light: LightParams(), maxDimension: nil))
            return Int(s.p[(s.w * s.h / 2 + s.w / 2) * 4 + 1])
        }
        let a = try middle(0), b = try middle(1)
        #expect(a > 60 && b > a + 25, "\(a) \(b)")
        #expect(try Data(contentsOf: raw) == before)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { !$0.hasSuffix(".json") }) == ["r.dng", "r-Edit.tif", "r-Edit-2.tif"])
    }

    @Test func editACopyAndEditOriginal() throws {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = PhotoItem(master: Self.photo(dir))
        var e = EditSettings(); e.light.contrast = 20
        func go(_ w: ExternalEditWhat) throws -> ExternalEdit.Prepared {
            try ExternalEdit.prepare(item, settings: e, marks: LibraryMetadata(), what: w, options: ExternalFileOptions(), stack: false)
        }
        let c = try go(.copy)
        #expect(c.file.lastPathComponent == "a-Edit.jpg" && c.original == nil)
        #expect(try Data(contentsOf: c.file) == Data(contentsOf: item.master))
        #expect(Sidecar.peek(for: c.file)?.light.contrast == 20)
        #expect(try go(.copy).file.lastPathComponent == "a-Edit-2.jpg")
        let o = try go(.original)
        #expect(o.file == item.master && !o.isNew)
    }

    @Test func namesNeverMakeAPartnerOrReplaceAnything() throws {
        let raw = PhotoItem(master: URL(fileURLWithPath: "/x/a.ARW"))
        var o = ExternalFileOptions(); o.naming = FileNameTemplate("{name}")
        #expect(ExternalEdit.destination(for: raw, options: o, ext: "tif", taken: { _ in false }).lastPathComponent == "a-2.tif")
        o.naming = FileNameTemplate("{text}-{seq:3}", text: "Villa", start: 5)
        #expect(ExternalEdit.destination(for: raw, options: o, ext: "tif", index: 2, taken: { _ in false }).lastPathComponent == "Villa-007.tif")
    }

    /// Lightroom lists PSDs; one named like a RAW is a photo of its own, not its hidden partner.
    @Test func psdsAreListed() throws {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for n in ["a.ARW", "a.psd", "b.psd", "a.jpg"] { try Data([1]).write(to: dir.appendingPathComponent(n)) }
        let items = try PhotoScanner.scan(dir)
        #expect(items.map(\.master.lastPathComponent) == ["a.ARW", "a.psd", "b.psd"])
        #expect(items[0].companion?.lastPathComponent == "a.jpg" && items[1].companion == nil)
    }

    @Test func settingsAreKeptAndReadLeniently() throws {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ExternalEditingStore(file: dir.appendingPathComponent("s/External Editing.json"))
        #expect(store.load() == ExternalEditingSettings() && store.load().stackWithOriginal && store.load().primary == nil)
        let app = ExternalApp(name: "X", path: "/Applications/X.app", bundleID: "x.y")
        try store.change { s in
            var o = ExternalFileOptions(); o.format = .psd; o.bitDepth = 8; o.compression = .lzw; o.colorSpace = .displayP3; o.quality = 70; o.resolution = 72; o.naming = FileNameTemplate("{name}-X")
            s.primary = ExternalEditor(app: app, options: o); s.additional = ExternalEditor(app: app)
            try s.save(ExternalEditor(name: "One", app: app, options: o)); try s.save(ExternalEditor(name: "one", app: app)); try s.save(ExternalEditor(name: "Two", app: app))
            s.stackWithOriginal = false
        }
        let s = store.load()
        #expect(s.presets.map(\.name) == ["one", "Two"] && s.primary?.options.format == .psd && s.primary?.options.resolution == 72 && !s.stackWithOriginal)
        // every field that's there is written
        let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: store.file)) as? [String: Any])
        #expect(Set(saved.keys) == Set(Mirror(reflecting: s).children.compactMap(\.label)))
        let opts = try #require((saved["primary"] as? [String: Any])?["options"] as? [String: Any])
        #expect(Set(opts.keys) == Set(Mirror(reflecting: ExternalFileOptions()).children.compactMap(\.label)))
        // a newer or damaged file: what can be read is
        try Data(#"{"presets":[{"nope":1},{"id":"\#(UUID().uuidString)","name":"P","app":{"name":"X","path":"/X.app"},"options":{"format":"webp","bitDepth":12,"resolution":-5}}],"later":1}"#.utf8).write(to: store.file)
        let l = store.load()
        #expect(l.presets.map(\.name) == ["P"] && l.presets[0].options.format == .tiff && l.presets[0].options.bitDepth == 16 && l.presets[0].options.resolution == 1)
        #expect(throws: ExternalEditError.badName) { try store.change { try $0.save(ExternalEditor(name: "  ", app: app)) } }
    }

    @Test func onlyRealProgramsAreTaken() throws {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func app(_ n: String, _ info: [String: Any]?) throws -> URL {
            let u = dir.appendingPathComponent(n)
            try FileManager.default.createDirectory(at: u.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            if let info { try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: u.appendingPathComponent("Contents/Info.plist")) }
            return u
        }
        let a = try ExternalApp(bundle: app("Paint.app", ["CFBundleExecutable": "Paint", "CFBundleIdentifier": "p.q"]))
        #expect(a.name == "Paint" && a.bundleID == "p.q")
        #expect(throws: ExternalEditError.notAnApp("Empty.app")) { try ExternalApp(bundle: app("Empty.app", nil)) }
        #expect(throws: ExternalEditError.notAnApp("x.txt")) { try ExternalApp(bundle: dir.appendingPathComponent("x.txt")) }
        #expect(throws: ExternalEditError.photonItself) { try ExternalApp(bundle: app("Photon.app", ["CFBundleExecutable": "Photon", "CFBundleIdentifier": ExternalApp.photonID])) }
    }

    /// In a test run the launcher in place is the stub, and the real one refuses.
    @Test func testsStartNothing() async {
        #expect(ExternalEditing.launcher is StubLauncher)
        await #expect(throws: ExternalEditError.self) { try await WorkspaceLauncher().open([], with: ExternalApp(name: "TextEdit", path: "/System/Applications/TextEdit.app")) }
    }

    @Test func aSaveIsNoticedOnceItIsWhole() throws {
        let dir = TestImages.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = Self.photo(dir), b = Self.photo(dir, "b.jpg", w: 60, h: 60)
        var t = ExternalEditTracker()
        t.track(a)
        #expect(t.check() == ([], false))
        let whole = try Data(contentsOf: b)
        // written over in place, in two halves
        try whole.prefix(whole.count / 2).write(to: a)
        #expect(t.check() == ([], true))
        #expect(t.check() == ([], false))               // it stopped changing, but isn't finished
        try whole.write(to: a)
        #expect(t.check() == ([], true))
        #expect(t.check() == ([a], false))
        #expect(t.check() == ([], false))
        // deleted for a moment and put back by a rename
        try FileManager.default.removeItem(at: a)
        #expect(t.check() == ([], false))
        try FileManager.default.copyItem(at: b, to: a)
        #expect(t.check().more)
        #expect(t.check().saved == [a])
    }
}
