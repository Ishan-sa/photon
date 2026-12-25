import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Export presets, file name templates, output sharpening, the new sizes and the metadata choices.
@Suite struct ExportPresetTests {
    static func photo(_ dir: URL, _ name: String = "DSC0042.jpg", w: Int = 240, h: Int = 160, props: [CFString: Any] = [:]) -> URL {
        let u = dir.appendingPathComponent(name)
        TestImages.write(TestImages.cgImage(w, h) { x, y in (UInt8(x * 255 / w), UInt8(y * 255 / h), (x / 12 + y / 12) % 2 == 0 ? 90 : 160) }, to: u, type: .jpeg, props: props)
        return u
    }
    static func job(_ u: URL, copy: Int? = nil) -> ExportJob { ExportJob(item: PhotoItem(master: u, copyIndex: copy), settings: EditSettings()) }
    static func props(_ u: URL) -> [CFString: Any] { CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(u as CFURL, nil)!, 0, nil) as! [CFString: Any] }

    // MARK: What was saved before

    @Test func settingsSavedByOlderVersionsCarryOver() throws {
        // as 2026-12's version wrote them
        let old = #"{"format":"heic","quality":83,"resize":"shortEdge","resizeValue":1500,"maxKB":900,"colorProfile":"displayP3","stripLocation":true,"suffix":"-web","watermark":{"imagePath":"/w.png","size":0.2,"margin":0.015,"opacity":0.5,"corner":"topLeft"}}"#
        let o = try JSONDecoder().decode(ExportOptions.self, from: Data(old.utf8))
        #expect(o.format == .heic && o.quality == 83 && o.resize == .shortEdge && o.resizeValue == 1500 && o.maxKB == 900 && o.colorProfile == .displayP3)
        #expect(o.stripLocation && o.suffix == "-web" && o.watermark?.corner == .topLeft && o.watermark?.opacity == 0.5)
        // and what's new does what that version did
        #expect(o.metadata == .all && !o.enlarge && o.resolution == 300 && o.sharpening == nil && o.naming == nil && o.existing == .ask)
        #expect(ExportNaming.outputName(for: PhotoItem(master: URL(fileURLWithPath: "/a/b.ARW")), options: o) == "b-web.heic")
        // round trip, and a value from a later version loses only itself
        var n = o; n.naming = .init("{name}-{seq:2}", start: 4); n.sharpening = .init(.glossy, .high); n.resize = .megapixels
        #expect(try JSONDecoder().decode(ExportOptions.self, from: JSONEncoder().encode(n)) == n)
        let later = try JSONDecoder().decode(ExportOptions.self, from: Data(#"{"format":"jxl","quality":70,"metadata":"some"}"#.utf8))
        #expect(later.format == .jpeg && later.quality == 70 && later.metadata == .all)
    }

    /// Every setting there is, each other than it starts as.
    static func everySetting() -> ExportOptions {
        var o = ExportOptions()
        o.format = .tiff; o.quality = 61; o.resize = .dimensions; o.resizeValue = 1234; o.resizeHeight = 987; o.megapixels = 3.5; o.percentage = 42; o.enlarge = true
        o.resolution = 240; o.sharpening = OutputSharpening(.matte, .low); o.maxKB = 777; o.colorProfile = .proPhotoRGB; o.bitDepth = 8
        o.hdr = HDRExport(maximizeCompatibility: false); o.convertsInk = true
        o.metadata = .copyrightAndContact; o.stripLocation = true; o.removePeople = true
        var w = WatermarkStyle(imagePath: "/w.png"); w.size = 0.3; w.margin = 0.05; w.opacity = 0.4; w.corner = .center
        o.watermark = w; o.suffix = "-x"; o.naming = FileNameTemplate("{text}-{seq:2}", text: "T", start: 5); o.uppercaseExtension = true; o.existing = .skip
        o.video = VideoExportOptions(include: false, format: .hevc, quality: .low)
        return o
    }

    /// A setting added to ExportOptions later fails this until it's in `everySetting`, and then until
    /// it's read back (`init(from:)` names each one).
    @Test func everySettingSurvivesAPreset() throws {
        let o = Self.everySetting(), start = ExportOptions()
        for (a, b) in zip(Mirror(reflecting: o).children, Mirror(reflecting: start).children) {
            #expect("\(a.value)" != "\(b.value)", "ExportOptions.\(a.label ?? "?") is new: give it a value in everySetting(), and read it in init(from:)")
        }
        let same = { (x: ExportOptions, how: String) in
            for (a, b) in zip(Mirror(reflecting: x).children, Mirror(reflecting: o).children) { #expect("\(a.value)" == "\(b.value)", "\(how) lost \(a.label ?? "?")") }
            #expect(x == o)
        }
        let dest = ExportDestination(.folder, path: "/d", subfolder: "s"), dir = TestImages.dir()
        try ExportPresetStore(folder: dir.appendingPathComponent("a")).save(ExportPreset(name: "All", options: o, destination: dest))
        let saved = try #require(ExportPresetStore(folder: dir.appendingPathComponent("a")).named("All"))           // a new store: from the file
        same(saved.options, "saving")
        let file = dir.appendingPathComponent("all.photonexport"), other = ExportPresetStore(folder: dir.appendingPathComponent("b"))
        try other.export(saved, to: file)
        same(try other.add(from: file).options, "exporting and importing")
        same(try #require(ExportPresetStore(folder: other.folder).named("All")).options, "importing")
        #expect(other.list()[0].destination == dest)
    }

    // MARK: Names

    @Test func templates() {
        var f = FileNameTemplate.Facts(name: "DSC0042", date: PhotoInfo.exifDate("2026:12:21 09:05:07"), rating: 4, folder: "Maple", size: CGSize(width: 2048, height: 1365), index: 6, total: 40)
        func name(_ p: String, _ text: String = "12 Maple St", start: Int = 1) -> String { FileNameTemplate(p, text: text, start: start).render(f) }
        #expect(name("{name}") == "DSC0042")
        #expect(name("{text}-{seq:3}") == "12 Maple St-007")
        #expect(name("{seq}", start: 100) == "106" && name("{seq:2}", start: 100) == "106")
        #expect(name("{text} ({seq} of {total})") == "12 Maple St (7 of 40)")
        #expect(name("{date}-{name}") == "20261221-DSC0042" && name("{date:yyyy-MM-dd HHmmss}") == "2026-12-21 090507")
        #expect(name("{folder}_{size}_{rating}") == "Maple_2048x1365_4" && name("{width}w{height}h") == "2048w1365h")
        #expect(name("{text}-{number}") == "12 Maple St-0042")
        // a token with nothing to say takes its dash along
        #expect(name("{name}-{copy}") == "DSC0042" && name("{copy}-{name}") == "DSC0042" && name("{name}-{copy}-{seq}") == "DSC0042-7")
        f.copy = "Copy 1"
        #expect(name("{name}-{copy}") == "DSC0042-Copy 1")
        // names a file can't have
        #expect(name("{text}", "a/b:c") == "a-b-c" && name("{text}", "../x") == "-x" && name("{text}", "") == "DSC0042")
        #expect(name("{text}", String(repeating: "é", count: 400)).utf8.count <= 230)
        for bad in ["", "{nope}", "{name", "name}", "{seq:9}", "{seq:x}", "{name:2}", "fixed"] { #expect(FileNameTemplate(bad).problem != nil, "\(bad)") }
        for t in FileNameTemplate.builtIns { #expect(FileNameTemplate(t.pattern).problem == nil) }
    }

    @Test func namesOfAnExport() async throws {
        let dir = TestImages.dir(), out = dir.appendingPathComponent("out")
        let a = Self.photo(dir, "b/IMG_1.jpg".replacingOccurrences(of: "b/", with: "")), b = Self.photo(dir, "IMG_2.jpg", w: 160, h: 240)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 5), for: b)
        var o = ExportOptions()
        o.naming = FileNameTemplate("{text}-{rating}-{seq:3}", text: "Maple", start: 9)
        let r = try await Exporter(options: o).run([Self.job(a), Self.job(b)], to: out)
        #expect(r.map(\.name) == ["Maple-0-009.jpg", "Maple-5-010.jpg"] && r.allSatisfy { $0.error == nil })
        // the finished size in the name, in the photos' order, and the same names twice are numbered
        o.naming = FileNameTemplate("{size}"); o.resize = .longEdge; o.resizeValue = 120; o.uppercaseExtension = true
        let jobs = [a, b, a, b, a, a, a, a, a, a].map { Self.job($0) }
        #expect(try await Exporter(options: o).run(jobs, to: out).map(\.name)
                == ["120x80.JPG", "80x120.JPG", "120x80 2.JPG", "80x120 2.JPG", "120x80 3.JPG", "120x80 4.JPG", "120x80 5.JPG", "120x80 6.JPG", "120x80 7.JPG", "120x80 8.JPG"])
        // a virtual copy: by its own name, or by {copy}
        o = ExportOptions(); o.naming = FileNameTemplate("{name}-{seq}")
        #expect(ExportNaming.names(for: [Self.job(a, copy: 1).item], options: o) == ["IMG_1-copy-1-1.jpg"])
        o.naming = FileNameTemplate("{name} ({copy})")
        #expect(ExportNaming.names(for: [Self.job(a, copy: 1).item], options: o) == ["IMG_1 (Copy 1).jpg"])
        // one that can't be used exports nothing
        o.naming = FileNameTemplate("{nope}")
        #expect(try await Exporter(options: o).run([Self.job(a)], to: out)[0].error?.contains("{nope}") == true)
    }

    /// Whatever the template says, an original is never written to and a file there already stays.
    @Test func templatesNeverReachAnOriginal() async throws {
        let dir = TestImages.dir(), shoot = dir.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        let a = Self.photo(dir, "a.jpg"), theirs = Self.photo(shoot, "x.jpg", w: 40, h: 30)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 1), for: theirs)
        let before = try Data(contentsOf: theirs), mine = try Data(contentsOf: a)
        for pattern in ["{text}", "{text}{copy}", "{text}-{width}"] {
            var o = ExportOptions()
            o.naming = FileNameTemplate(pattern, text: pattern.contains("width") ? "x" : "x")
            if pattern.contains("width") { try FileManager.default.copyItem(at: theirs, to: shoot.appendingPathComponent("x-240.jpg")) }
            for e in Exporter.Existing.allCases { _ = try await Exporter(options: o).run([Self.job(a)], to: shoot, existing: e) }
            #expect(try Data(contentsOf: theirs) == before)
        }
        // up and out of the folder, or back among the originals
        var o = ExportOptions(); o.naming = FileNameTemplate("{text}", text: "../a")
        _ = try await Exporter(options: o).run([Self.job(a)], to: shoot, existing: .replace)
        #expect(try Data(contentsOf: a) == mine)
        #expect(ExportDestination(.photos, subfolder: "../../x/./y").url(photos: dir)?.path == dir.standardizedFileURL.appendingPathComponent("x/y").path)
        #expect(try await Exporter(options: o).run([Self.job(a)], to: ExportDestination(.photos, subfolder: "..").url(photos: dir)!)[0].error?.contains("original") == true)
    }

    // MARK: Sizes

    @Test func sizes() {
        let landscape = CGSize(width: 6000, height: 4000), portrait = CGSize(width: 4000, height: 6000)
        func size(_ r: ExportOptions.Resize, _ s: CGSize, _ change: (inout ExportOptions) -> Void = { _ in }) -> CGSize { var o = ExportOptions(); o.resize = r; change(&o); return o.targetSize(for: s) }
        #expect(size(.megapixels, landscape) { $0.megapixels = 6 } == CGSize(width: 3000, height: 2000))
        #expect(size(.percentage, landscape) { $0.percentage = 25 } == CGSize(width: 1500, height: 1000))
        // Width & height is a box as it stands; Dimensions turns with the photo
        #expect(size(.widthHeight, portrait) { $0.resizeValue = 1080; $0.resizeHeight = 1920 } == CGSize(width: 1080, height: 1620))
        #expect(size(.widthHeight, landscape) { $0.resizeValue = 1080; $0.resizeHeight = 1920 } == CGSize(width: 1080, height: 720))
        #expect(size(.dimensions, landscape) { $0.resizeValue = 1200; $0.resizeHeight = 1800 } == CGSize(width: 1800, height: 1200))
        #expect(size(.dimensions, portrait) { $0.resizeValue = 1800; $0.resizeHeight = 1200 } == CGSize(width: 1200, height: 1800))
        // Don't Enlarge is on
        for r in ExportOptions.Resize.allCases { #expect(size(r, landscape) { $0.resizeValue = 9000; $0.resizeHeight = 9000; $0.megapixels = 100; $0.percentage = 200 } == landscape) }
        #expect(size(.longEdge, landscape) { $0.resizeValue = 9000; $0.enlarge = true } == CGSize(width: 9000, height: 6000))
        #expect(size(.percentage, landscape) { $0.percentage = 200; $0.enlarge = true } == CGSize(width: 12000, height: 8000))
    }

    @Test func enlargesOnlyWhenAskedAndWritesTheResolution() throws {
        let dir = TestImages.dir(), out = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let a = Self.photo(dir)
        var o = ExportOptions(); o.resize = .longEdge; o.resizeValue = 480; o.resolution = 72
        #expect(try Exporter(options: o).export(Self.job(a), name: "1.jpg", to: out).size == CGSize(width: 240, height: 160))
        o.enlarge = true
        #expect(try Exporter(options: o).export(Self.job(a), name: "2.jpg", to: out).size == CGSize(width: 480, height: 320))
        let p = Self.props(out.appendingPathComponent("2.jpg"))
        #expect(p[kCGImagePropertyPixelWidth] as? Int == 480 && p[kCGImagePropertyDPIWidth] as? Double == 72)
        o.resizeValue = 70000
        #expect(try Exporter(options: o).export(Self.job(a), name: "3.jpg", to: out).error?.contains("too large") == true)
    }

    // MARK: Output sharpening

    @Test func sharpensEdgesAndNothingElse() {
        // a soft grey edge, a coloured edge of even brightness, and flat areas with a little noise
        let w = 120, h = 40
        let cg = TestImages.cgImage(w, h) { x, y in
            let t = min(1, max(0, (Double(x) - 57) / 6)), v = UInt8(70 + 110 * t)
            return y < 30 ? (v, v, v) : (UInt8(120 + (x * 7 + y * 13) % 2), 120, 120)
        }
        let img = CIImage(cgImage: cg)
        func row(_ s: OutputSharpening?, _ ppi: Double = 300, y: Int = 15) -> [Int] {
            let p = TestImages.srgb8(s?.apply(img, resolution: ppi) ?? img)
            return (0..<w).map { Int(p.p[(y * p.w + $0) * 4]) }
        }
        func steepness(_ r: [Int]) -> Int { zip(r.dropFirst(), r).map { $0 - $1 }.max()! }
        let plain = row(nil)
        for m in OutputSharpening.Medium.allCases {
            let s = OutputSharpening.Amount.allCases.map { row(.init(m, $0)) }
            #expect(steepness(plain) < steepness(s[0]) && steepness(s[0]) <= steepness(s[1]) && steepness(s[1]) < steepness(s[2]), "\(m)")
            for r in s {
                #expect(abs(r[10] - plain[10]) <= 1 && abs(r[110] - plain[110]) <= 1)                        // away from the edge
                #expect(r.max()! - plain.max()! <= 30 && plain.min()! - r.min()! <= 30, "\(m) \(r.max()!) \(r.min()!)")    // halos stay small
            }
            let noise = zip(row(.init(m, .high), y: 5), row(nil, y: 5)).map { abs($0 - $1) }
            #expect(noise.prefix(30).max()! <= 1)
        }
        // more on matte than on glossy, and wider at a higher resolution
        #expect(OutputSharpening(.matte).strength(resolution: 300).amount > OutputSharpening(.glossy).strength(resolution: 300).amount)
        #expect(OutputSharpening(.matte).strength(resolution: 360).radius > OutputSharpening(.matte).strength(resolution: 240).radius)
        // grey stays grey
        let p = TestImages.srgb8(OutputSharpening(.matte, .high).apply(img, resolution: 300))
        for x in 50..<70 { let i = (15 * p.w + x) * 4; #expect(abs(Int(p.p[i]) - Int(p.p[i + 1])) <= 1 && abs(Int(p.p[i]) - Int(p.p[i + 2])) <= 1) }
    }

    // MARK: Metadata

    @Test func metadataChoices() throws {
        let dir = TestImages.dir(), out = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let a = Self.photo(dir, props: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifExposureTime: 0.01, kCGImagePropertyExifFNumber: 8, kCGImagePropertyExifDateTimeOriginal: "2026:12:21 10:00:00",
                                             kCGImagePropertyExifLensModel: "16-35", kCGImagePropertyExifBodySerialNumber: "123"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Sony", kCGImagePropertyTIFFModel: "A7", kCGImagePropertyTIFFCopyright: "© Test", kCGImagePropertyTIFFArtist: "Someone"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCopyrightNotice: "© Test", kCGImagePropertyIPTCByline: ["Someone"], kCGImagePropertyIPTCKeywords: ["kitchen", "Ann Lee"],
                                             kCGImagePropertyIPTCCaptionAbstract: "The kitchen", kCGImagePropertyIPTCCity: "Surrey", kCGImagePropertyIPTCExtPersonInImage: ["Ann Lee"]],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 49.1, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 122.8, kCGImagePropertyGPSLongitudeRef: "W"],
        ])
        func exported(_ m: ExportMetadata, people: Bool = false, place: Bool = false) throws -> (exif: [CFString: Any], tiff: [CFString: Any], iptc: [CFString: Any], gps: Bool) {
            var o = ExportOptions(); o.metadata = m; o.removePeople = people; o.stripLocation = place
            #expect(try Exporter(options: o).export(Self.job(a), name: "m.jpg", to: out).error == nil)
            let p = Self.props(out.appendingPathComponent("m.jpg"))
            return (p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:],
                    p[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:], p[kCGImagePropertyGPSDictionary] != nil)
        }
        let all = try exported(.all)
        #expect(all.tiff[kCGImagePropertyTIFFModel] as? String == "A7" && all.exif[kCGImagePropertyExifExposureTime] != nil && all.gps)
        #expect(all.iptc[kCGImagePropertyIPTCCity] as? String == "Surrey" && (all.iptc[kCGImagePropertyIPTCKeywords] as? [String])?.count == 2)

        let camera = try exported(.allExceptCamera)
        #expect(camera.tiff[kCGImagePropertyTIFFMake] == nil && camera.tiff[kCGImagePropertyTIFFModel] == nil && camera.exif[kCGImagePropertyExifExposureTime] == nil)
        #expect(camera.exif[kCGImagePropertyExifLensModel] == nil && camera.exif[kCGImagePropertyExifBodySerialNumber] == nil)
        #expect(camera.exif[kCGImagePropertyExifDateTimeOriginal] != nil && camera.iptc[kCGImagePropertyIPTCCaptionAbstract] != nil && camera.gps)

        let copyright = try exported(.copyrightOnly)
        #expect(copyright.tiff[kCGImagePropertyTIFFCopyright] as? String == "© Test" && copyright.iptc[kCGImagePropertyIPTCCopyrightNotice] as? String == "© Test")
        #expect(copyright.tiff[kCGImagePropertyTIFFModel] == nil && copyright.tiff[kCGImagePropertyTIFFArtist] == nil && !copyright.gps)
        #expect(copyright.exif[kCGImagePropertyExifDateTimeOriginal] == nil && copyright.iptc[kCGImagePropertyIPTCKeywords] == nil && copyright.iptc[kCGImagePropertyIPTCCity] == nil)

        let contact = try exported(.copyrightAndContact)
        #expect(contact.tiff[kCGImagePropertyTIFFArtist] as? String == "Someone" && contact.iptc[kCGImagePropertyIPTCByline] != nil && contact.iptc[kCGImagePropertyIPTCKeywords] == nil)

        let clean = try exported(.all, people: true, place: true)
        #expect(!clean.gps && clean.iptc[kCGImagePropertyIPTCCity] == nil && clean.iptc[kCGImagePropertyIPTCExtPersonInImage] == nil)
        #expect(clean.iptc[kCGImagePropertyIPTCKeywords] as? [String] == ["kitchen"] && clean.tiff[kCGImagePropertyTIFFModel] as? String == "A7")
        // nothing of them anywhere in the file, XMP included
        let raw = String(decoding: try Data(contentsOf: out.appendingPathComponent("m.jpg")), as: UTF8.self)
        #expect(!raw.contains("Ann Lee") && !raw.contains("Surrey"))
    }

    // MARK: Presets

    @Test func presetsAreKeptRenamedSharedAndRemoved() throws {
        let store = ExportPresetStore(folder: TestImages.dir().appendingPathComponent("presets"))
        #expect(store.list().isEmpty && store.named("mls and portals (2048 PX)")?.isBuiltIn == true)
        var o = ExportOptions(); o.quality = 71; o.naming = .init("{text}-{seq}", text: "A")
        var p = try store.save(ExportPreset(name: " Client A/B ", options: o, destination: .init(.folder, path: "/tmp/x", subfolder: "s")))
        #expect(p.name == "Client A/B" && store.list() == [p])
        #expect(throws: (any Error).self) { try store.save(ExportPreset(name: "client a/b", options: o, destination: .init())) }
        #expect(throws: (any Error).self) { try store.save(ExportPreset(name: "  ", options: o, destination: .init())) }
        #expect(throws: (any Error).self) { try store.save(ExportPreset.builtIns[0]) }
        // another whose file name comes out the same has its own file
        let q = try store.save(ExportPreset(name: "Client A:B", options: o, destination: .init()))
        #expect(store.list().count == 2)
        p.options.quality = 80; p.name = "Client B"
        try store.save(p)
        #expect(store.list().count == 2 && store.named("Client B")?.options.quality == 80 && store.named("Client A/B") == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.folder.path).count == 2)
        // to a file and back: a new preset, its name kept apart
        let file = TestImages.dir().appendingPathComponent("b.photonexport")
        try store.export(p, to: file)
        let back = try store.add(from: file)
        #expect(back.name == "Client B 2" && back.id != p.id && back.options == p.options && back.destination == p.destination)
        try Data("{}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try store.add(from: file) }
        try store.delete(q.id)
        #expect(store.list().map(\.name) == ["Client B", "Client B 2"])
        // a file in there that can't be read is neither shown nor replaced
        let odd = store.folder.appendingPathComponent("Odd.photonexport")
        try Data("half a file".utf8).write(to: odd)
        try store.save(ExportPreset(name: "Odd", options: o, destination: .init()))
        #expect(try Data(contentsOf: odd) == Data("half a file".utf8) && store.named("Odd") != nil)
    }

    @Test func photonsPresetsAreSound() {
        let all = ExportPreset.builtIns
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map { $0.name.lowercased() }).count == all.count && Set(all.map(\.destination.subfolder)).count == all.count)
        for p in all { #expect(p.isBuiltIn && p.options.sharpening != nil && !p.options.enlarge && p.options.existing == .ask && p.destination.base == .photos) }
        let shot = CGSize(width: 6000, height: 4000)
        #expect(all.map { $0.options.targetSize(for: shot) } == [CGSize(width: 2048, height: 1365), CGSize(width: 1920, height: 1280), CGSize(width: 3508, height: 2339), shot,
                                                                 CGSize(width: 1080, height: 720), CGSize(width: 1080, height: 720)])
        // Zillow: "we suggest 1536 pixels wide by 1152 pixels high"
        #expect(all[0].options.targetSize(for: shot).height >= 1152)
    }

    @Test func severalPresetsInOneRun() async throws {
        let dir = TestImages.dir()
        let jobs = [Self.photo(dir, "a.jpg"), Self.photo(dir, "b.jpg")].map { Self.job($0) }
        var small = ExportOptions(); small.resize = .longEdge; small.resizeValue = 100
        var png = ExportOptions(); png.format = .png
        let web = dir.appendingPathComponent("Exports/Web"), print = dir.appendingPathComponent("Exports/Print")
        final class Log: @unchecked Sendable { let lock = NSLock(); var seen: [Int] = [] }
        let log = Log()
        let r = await ExportRun.run(jobs, [.init(name: "Web", options: small, folder: web), .init(name: "Print", options: png, folder: print)]) { d, t in log.lock.withLock { log.seen.append(d); #expect(t == 4) } }
        #expect(r.map(\.exported) == [2, 2] && log.seen.max() == 4)
        #expect(r[0].results.map(\.size.width) == [100, 100] && r[1].results.map(\.name) == ["a.png", "b.png"])
        // two of them into one folder, even told to replace: the second keeps the first's files
        let same = await ExportRun.run(jobs, [.init(name: "1", options: small, folder: web), .init(name: "2", options: ExportOptions(), folder: web)], existing: .replace)
        #expect(same[0].results.map(\.name) == ["a.jpg", "b.jpg"] && same[1].results.map(\.name) == ["a 2.jpg", "b 2.jpg"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: web.path).sorted() == ["a 2.jpg", "a.jpg", "b 2.jpg", "b.jpg"])
        // a preset's own choice for existing files goes first; one that fails doesn't stop the next
        var skip = small; skip.existing = .skip
        var broken = small; broken.watermark = WatermarkStyle(imagePath: "/nowhere.png")
        let mixed = await ExportRun.run(jobs, [.init(name: "broken", options: broken, folder: web), .init(name: "skip", options: skip, folder: web)], existing: .replace)
        #expect(mixed[0].exported == 0 && mixed[1].results.allSatisfy { $0.error?.contains("Skipped") == true })
        // cancelled: no more is started
        let none = await ExportRun.run(jobs, [.init(name: "Web", options: small, folder: web)], cancelled: { true })
        #expect(none.isEmpty)
    }

    @Test func aPresetKeepsItsWatermarkWhenAnotherIsChosen() throws {
        let dir = TestImages.dir()
        let a = dir.appendingPathComponent("a.png"), b = dir.appendingPathComponent("b.png")
        TestImages.write(TestImages.cgImage(8, 8) { _, _ in (200, 10, 10) }, to: a)
        TestImages.write(TestImages.cgImage(8, 8) { _, _ in (10, 10, 200) }, to: b)
        let store = dir.appendingPathComponent("support")
        let x = try WatermarkStore.install(from: a, in: store), y = try WatermarkStore.install(from: b, in: store)
        #expect(x != y && FileManager.default.contentsEqual(atPath: x.path, andPath: a.path) && FileManager.default.contentsEqual(atPath: y.path, andPath: b.path))
        #expect(try WatermarkStore.install(from: a, in: store) == x)
    }
}
