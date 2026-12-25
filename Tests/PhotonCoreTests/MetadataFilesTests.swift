import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Metadata ▸ Save Metadata to File and Read Metadata from File.
@Suite struct MetadataFilesTests {
    let dir: URL
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("metafiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func photo(_ name: String = "a.jpg", _ w: Int = 60, _ h: Int = 40, orientation: Int = 1) throws -> PhotoItem {
        let u = dir.appendingPathComponent(name), type = name.hasSuffix("jpg") ? "public.jpeg" : "public.tiff"
        let d = try #require(CGImageDestinationCreateWithURL(u as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(d, TestImages.cgImage(w, h) { _, _ in (90, 90, 90) }, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(d))
        return PhotoItem(master: u)
    }

    /// Something other than its start in every setting that's written.
    private func edited() -> EditSettings {
        var e = EditSettings()
        e.light.exposure = -0.35; e.light.contrast = 12; e.light.highlights = -60; e.light.shadows = 41; e.light.whites = 7; e.light.blacks = -9
        e.light.texture = 5; e.light.clarity = 14; e.light.dehaze = 3; e.light.vibrance = 22; e.light.saturation = -4
        for i in 0..<8 { e.hsl.hue[i] = Double(i * 3 - 10); e.hsl.saturation[i] = Double(20 - i * 5); e.hsl.luminance[i] = Double(i + 1) }
        e.toneCurve.shadows = -11; e.toneCurve.darks = 4; e.toneCurve.lights = 6; e.toneCurve.highlights = -3
        e.toneCurve.shadowSplit = 20; e.toneCurve.midSplit = 45; e.toneCurve.highlightSplit = 80
        e.toneCurve.rgb = [CurvePoint(0, 6), CurvePoint(64, 50), CurvePoint(255, 250)]; e.toneCurve.blue = [CurvePoint(0, 0), CurvePoint(128, 140), CurvePoint(255, 255)]
        e.colorGrading.shadows = GradeWheel(hue: 220, saturation: 15, luminance: -5); e.colorGrading.midtones = GradeWheel(hue: 40, saturation: 8, luminance: 2)
        e.colorGrading.highlights = GradeWheel(hue: 50, saturation: 12, luminance: 4); e.colorGrading.global = GradeWheel(hue: 10, saturation: 3, luminance: 1)
        e.colorGrading.blending = 65; e.colorGrading.balance = -20
        e.calibration.shadowsTint = 4; e.calibration.redHue = -6; e.calibration.greenSaturation = 9; e.calibration.blueHue = -12; e.calibration.blueSaturation = 18
        e.detail.sharpenAmount = 55; e.detail.sharpenRadius = 1.2; e.detail.sharpenDetail = 35; e.detail.sharpenMasking = 40; e.detail.noiseLuminance = 18; e.detail.noiseColor = 25
        e.lens.profileVignetting = 80; e.lens.removeChromaticAberration = true; e.lens.distortion = 6; e.lens.vignetting = 15; e.lens.vignettingMidpoint = 40
        e.lens.purpleAmount = 3; e.lens.purpleHueLow = 25; e.lens.greenAmount = 2; e.lens.greenHueHigh = 66
        e.effects.vignetteAmount = -14; e.effects.vignetteMidpoint = 44; e.effects.vignetteRoundness = 10; e.effects.vignetteFeather = 70; e.effects.vignetteHighlights = 30
        e.effects.grainAmount = 12; e.effects.grainSize = 30; e.effects.grainRoughness = 60
        e.hdr.enabled = true; e.hdr.limit = 3; e.hdr.sdr.brightness = 8
        e.lensBlur.active = true; e.lensBlur.amount = 35
        return e
    }

    private func back(_ e: EditSettings, _ about: LightroomDevelop.Photo, into old: String? = nil) throws -> (EditSettings, [String], String) {
        let meta = try #require(old.map { CGImageMetadataCreateMutableCopy(CGImageMetadataCreateFromXMPData(Data($0.utf8) as CFData)!) } ?? CGImageMetadataCreateMutable())
        let left = XMPDevelopWriter.put(e, into: meta, photo: about)
        let d = try #require(CGImageMetadataCreateXMPData(meta, nil) as Data?)
        let read = try #require(CGImageMetadataCreateFromXMPData(d as CFData))
        var p = about
        if let o = CGImageMetadataCopyStringValueWithPath(read, nil, "tiff:Orientation" as CFString) as String? { p.shown = try #require(Int(o)) }
        return (try #require(LightroomDevelop.convert(XMPDevelop.tree(read), photo: p)).settings, left, String(decoding: d, as: UTF8.self))
    }

    @Test(arguments: [true, false]) func everySliderComesBack(isRAW: Bool) throws {
        var e = edited()
        if isRAW { e.light.whiteBalance = WhiteBalance(kelvin: 4800, tint: 8); e.lens.profile = false } else { e.light.temperature = 14; e.light.tint = -6 }
        var (b, left, xml) = try back(e, .init(isRAW: isRAW, width: 6000, height: 4000))
        #expect(left.isEmpty)
        if isRAW {
            // whole numbers of Lightroom's scale: a little off on Photon's
            let w = b.light.whiteBalance
            #expect(abs((w.kelvin ?? 0) - 4800) < 60 && abs((w.tint ?? 99) - 8) < 1)
            b.light.whiteBalance = e.light.whiteBalance
            #expect(xml.contains("LensProfileEnable") && b.lens.profile == false)
        }
        b.lens.profile = e.lens.profile
        #expect(b.light == e.light && b.hsl == e.hsl && b.toneCurve == e.toneCurve && b.colorGrading == e.colorGrading && b.calibration == e.calibration)
        #expect(b.detail == e.detail && b.lens == e.lens && b.effects == e.effects && b.hdr == e.hdr && b.lensBlur == e.lensBlur)
        #expect(b.crop.isFull && b.transform.rotate == 0 && xml.contains("15.4"))
    }

    @Test func blackAndWhiteComesBack() throws {
        var e = EditSettings()
        e.light.treatment = Treatment(monochrome: true, mix: [5, -10, 15, 0, 20, -25, 3, 8])
        #expect(try back(e, .init(isRAW: true, width: 6000, height: 4000)).0.light.treatment == e.light.treatment)
    }

    /// Turned in the camera, turned in Photon, straightened and cropped: the same part of the picture.
    @Test(arguments: 1...8) func theCropComesBack(file: Int) throws {
        for turns in 0..<4 {
            for angle in [0, 2.5, -4] {
                var e = EditSettings()
                e.quarterTurns = turns
                e.transform.rotate = angle; e.transform.scale = 110; e.transform.offsetX = 3; e.transform.offsetY = -2; e.transform.aspect = 5
                e.transform.vertical = -20; e.transform.horizontal = 10
                e.crop = CropRect(x: 0.2, y: 0.15, w: 0.5, h: 0.6)
                let b = try back(e, .init(isRAW: true, width: 6000, height: 4000, shown: file, file: file)).0, what = "file \(file), turns \(turns), \(angle)°"
                #expect(b.quarterTurns == turns, "\(what)")
                let c = [b.crop.x - 0.2, b.crop.y - 0.15, b.crop.w - 0.5, b.crop.h - 0.6].map(abs).max()!
                #expect(c < 0.0005, "\(what): \(b.crop)")
                let t = b.transform
                #expect(abs(t.rotate - angle) < 0.001 && abs(t.scale - 110) < 0.01 && abs(t.offsetX - 3) < 0.11 && abs(t.offsetY + 2) < 0.11 && t.aspect == 5, "\(what): \(t)")
                #expect(abs(t.vertical + 20) < 1.2 && abs(t.horizontal - 10) < 1.2, "\(what): \(t)")
            }
        }
    }

    @Test func whatPhotonDoesntWriteStays() throws {
        let old = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
         xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" photoshop:City="Dubai" crs:ProcessVersion="11.0" crs:Exposure2012="+1.00" crs:Sharpness="40" crs:CameraProfile="Camera ST">
        <crs:MaskGroupBasedCorrections><rdf:Seq><rdf:li><rdf:Description crs:What="Correction" crs:CorrectionAmount="1" crs:CorrectionActive="true" crs:CorrectionName="Sky" crs:LocalExposure2012="0.25">
        <crs:CorrectionMasks><rdf:Seq><rdf:li crs:What="Mask/Gradient" crs:MaskActive="true" crs:MaskValue="1" crs:ZeroX="0.5" crs:ZeroY="0.4" crs:FullX="0.5" crs:FullY="0.1"/></rdf:Seq></crs:CorrectionMasks>
        </rdf:Description></rdf:li></rdf:Seq></crs:MaskGroupBasedCorrections></rdf:Description></rdf:RDF></x:xmpmeta>
        """
        var e = EditSettings()
        e.light.contrast = 10
        let (b, left, xml) = try back(e, .init(isRAW: true, width: 6000, height: 4000), into: old)
        #expect(b.light.exposure == 0 && b.light.contrast == 10 && b.detail.sharpenAmount == 0, "back at its start, where the file said something")
        #expect(b.layers.map(\.name) == ["Sky"] && xml.contains("Dubai") && xml.contains("Camera ST") && xml.contains("11.0") && left.isEmpty)
        #expect(!xml.contains("Highlights2012"), "nothing said about what nobody set")
    }

    @Test func aPhotoWithoutEditsGetsNone() throws {
        let p = try photo(), r = try MetadataFiles.save(p, marks: LibraryMetadata(rating: 3), settings: EditSettings())
        let xml = String(decoding: try Data(contentsOf: r.file), as: UTF8.self)
        #expect(r.changed && r.file.lastPathComponent == "a.jpg.xmp" && !xml.contains("camera-raw"))
        #expect(MetadataFiles.read(p, over: LibraryMetadata())?.settings == nil)
    }

    @Test func marksTextsAndFacesGoThereAndBack() throws {
        let p = try photo(orientation: 6), was = try Data(contentsOf: p.master)
        var m = LibraryMetadata(rating: 4, label: .green, keywords: ["Marina", "Çınar & Co"])
        m.flag = .pick
        m.texts = PhotoTexts(title: "Living room", caption: "At <dusk>", creator: "Somebody", copyright: "© Somebody")
        m.setName("Ana", of: UUID(), at: CGRect(x: 0.2, y: 0.1, width: 0.2, height: 0.3))
        let list = KeywordList()
        var e = EditSettings(); e.light.exposure = 0.5
        let first = try MetadataFiles.save(p, marks: m, settings: e, keywords: list)
        #expect(first.changed && first.left.isEmpty)
        #expect(try Data(contentsOf: p.master) == was, "the photo itself is never written to")

        var own = LibraryMetadata(rating: 1, keywords: ["Old"])
        own.flag = .pick; own.quick = true; own.texts.title = "Mine"
        let f = try #require(MetadataFiles.read(p, over: own))
        #expect(f.marks.rating == 4 && f.marks.label == .green && Set(f.marks.keywords) == ["Marina", "Çınar & Co", "Ana"])
        #expect(f.marks.flag == .pick && f.marks.quick && f.marks.texts.isEmpty && f.marks.people == ["Ana"])
        #expect(FaceRects.overlap(f.marks.faces[0].rect, m.faces[0].rect) > 0.98)
        #expect(PhotoTexts.inFiles(p.master) == m.texts && f.settings?.light.exposure == 0.5)

        // the same again changes nothing, its date included
        let bytes = try Data(contentsOf: first.file)
        #expect(try MetadataFiles.save(p, marks: m, settings: e, keywords: list).changed == false)
        #expect(try Data(contentsOf: first.file) == bytes)
        // keywords and texts taken away go from it
        m.keywords = []; m.texts.caption = ""
        #expect(try MetadataFiles.save(p, marks: m, settings: e, keywords: list).changed)
        let g = try #require(MetadataFiles.read(p, over: LibraryMetadata()))
        #expect(g.marks.keywords.isEmpty && PhotoTexts.inFiles(p.master).caption == nil && PhotoTexts.inFiles(p.master).title == "Living room")
    }

    @Test func whatAPacketSaysIsAllOfIt() throws {
        func says(_ inside: String) throws -> Set<String> {
            try #require(MetadataFiles.says(Data("""
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/"
             xmlns:xmp="http://ns.adobe.com/xap/1.0/">\(inside)</rdf:Description></rdf:RDF></x:xmpmeta>
            """.utf8)))
        }
        let a = "<dc:subject><rdf:Bag><rdf:li>One</rdf:li><rdf:li>Two</rdf:li></rdf:Bag></dc:subject>", b = "<xmp:Rating>3</xmp:Rating>"
        #expect(try says(a + b) == says(b + a) && says(a).filter { $0.contains("subject") }.count == 2)
        #expect(try says(a) != says(a.replacingOccurrences(of: "Two", with: "Three")) && says(a) != says(a + b))
    }

    /// Texts in other languages are the file's own.
    @Test func aTitleInAnotherLanguageStays() throws {
        let p = try photo("t.jpg"), beside = dir.appendingPathComponent("t.jpg.xmp")
        try Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title><rdf:Alt>
        <rdf:li xml:lang="x-default">Old</rdf:li><rdf:li xml:lang="de">Wohnzimmer</rdf:li></rdf:Alt></dc:title></rdf:Description></rdf:RDF></x:xmpmeta>
        """.utf8).write(to: beside)
        var m = LibraryMetadata(); m.texts.title = "New"
        try MetadataFiles.save(p, marks: m, settings: nil)
        #expect(PhotoTexts.inFiles(p.master).title == "New")
        let file = String(decoding: try Data(contentsOf: beside), as: UTF8.self)
        #expect(file.contains("Wohnzimmer"), "\(file)")
    }

    /// The same where the system drops them (macOS 26 does): they're put back.
    @Test func otherLanguagesArePutBack() {
        func packet(_ li: String) -> String {
            """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title><rdf:Alt>\(li)</rdf:Alt></dc:title></rdf:Description></rdf:RDF></x:xmpmeta>
            """
        }
        let new = "<rdf:li xml:lang=\"x-default\">New</rdf:li>", de = "<rdf:li xml:lang=\"de\">Küche &amp; Bad</rdf:li>"
        let old = Data(packet("<rdf:li xml:lang=\"x-default\">Old</rdf:li>" + de).utf8)
        var t = PhotoTexts(); t.title = "New"
        #expect(MetadataFiles.keeping(old, in: packet(new), but: t) == packet(new + de))
        #expect(MetadataFiles.keeping(old, in: packet(new + de), but: t) == packet(new + de), "not twice")
        // whatever is written in its place: the default text in every language, no list, an attribute, nothing
        #expect(MetadataFiles.keeping(old, in: packet(new + "<rdf:li xml:lang=\"de\">New</rdf:li>"), but: t) == packet(new + de))
        func title(_ inside: String, _ attribute: String = "") -> String {
            "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"\(attribute)>\(inside)</rdf:Description></rdf:RDF></x:xmpmeta>"
        }
        for odd in [title("<dc:title>New</dc:title>"), title("<dc:title/>"), title("", " dc:title=\"New\""), title("")] {
            let made = MetadataFiles.keeping(old, in: odd, but: t), l = MetadataFiles.languages("title", in: Data(made.utf8))
            #expect(l.map(\.language) == ["x-default", "de"] && l.map(\.text) == ["New", "Küche & Bad"], "\(made)")
            #expect(!made.contains("dc:title=") && CGImageMetadataCreateFromXMPData(Data(made.utf8) as CFData) != nil)
        }
        t.title = ""
        #expect(MetadataFiles.keeping(old, in: packet(new), but: t) == packet(new), "a cleared title is cleared in all of them")
    }

    /// Saved and read back, a photo is as it was: also what Photon has no way to write.
    @Test func savingAndReadingTakesNothingAway() throws {
        let p = try photo("w.jpg")
        var e = edited()
        e.layers = [Layer(.brightnessContrast(BrightnessContrast()), name: "Window")]
        e.layers[0].mask = Mask()
        e.pointColor.swatches = [PointColorSwatch(color: RGB(0.5, 0.4, 0.3))]
        e.light.profile = ProfileSetting(name: "vivid", amount: 80)
        e.transform.upright.mode = .guided; e.guides = [Guide(x1: 0.1, y1: 0.1, x2: 0.1, y2: 0.9)]
        e.transform.rotate = 1.5; e.crop = CropRect(x: 0.1, y: 0.1, w: 0.8, h: 0.75, ratio: .free)
        #expect(try MetadataFiles.save(p, marks: LibraryMetadata(), settings: e).left == ["Profile", "Masks, healing and Remove", "Point Color", "Upright: Guided"])
        var b = try #require(MetadataFiles.read(p, over: LibraryMetadata(), settings: e)?.settings)
        #expect(abs(b.crop.x - 0.1) < 1e-4 && abs(b.crop.h - 0.75) < 1e-4 && abs(b.transform.rotate - 1.5) < 1e-4)
        b.crop = e.crop; b.transform.rotate = e.transform.rotate
        #expect(b == e)
    }

    @Test func onlyACurveAndNothingAtAllAreSaidToo() throws {
        let p = try photo("c.jpg")
        var e = EditSettings(); e.toneCurve.rgb = [CurvePoint(0, 0), CurvePoint(128, 150), CurvePoint(255, 255)]
        try MetadataFiles.save(p, marks: LibraryMetadata(), settings: e)
        #expect(MetadataFiles.read(p, over: LibraryMetadata())?.settings?.toneCurve == e.toneCurve)
        // back at the start: said over what was there, and read as that
        try MetadataFiles.save(p, marks: LibraryMetadata(), settings: EditSettings())
        #expect(MetadataFiles.read(p, over: LibraryMetadata())?.settings?.isDefault == true)
    }

    /// The point of it: a rated photo takes no notice of regions Lightroom adds later, until it's told to.
    @Test func aRatedPhotoTakesRegionsAddedLater() throws {
        let p = try photo()
        var theirs = LibraryMetadata(rating: 2)
        theirs.setName("Omar", of: UUID(), at: CGRect(x: 0.5, y: 0.2, width: 0.2, height: 0.3))
        try MetadataFiles.save(p, marks: theirs, settings: nil)
        var own = LibraryMetadata(rating: 5)
        own.removeFace(UUID(), at: CGRect(x: 0.05, y: 0.05, width: 0.1, height: 0.1))
        let f = try #require(MetadataFiles.read(p, over: own))
        #expect(f.marks.rating == 2 && f.marks.people == ["Omar"] && f.marks.faces.contains(where: \.removed), "and what was taken away here stays away")
    }

    @Test func nothingIsClearedByAPhotoThatSaysNothing() throws {
        let p = try photo("plain.jpg")
        #expect(MetadataFiles.read(p, over: LibraryMetadata(rating: 5, keywords: ["Mine"])) == nil)
        try Data("not xmp".utf8).write(to: dir.appendingPathComponent("plain.jpg.xmp"))
        #expect(MetadataFiles.read(p, over: LibraryMetadata(rating: 5)) == nil)
        #expect(throws: MetadataFiles.Problem.unreadable("plain.jpg.xmp")) { try MetadataFiles.save(p, marks: LibraryMetadata(rating: 1), settings: nil) }
        #expect(try Data(contentsOf: dir.appendingPathComponent("plain.jpg.xmp")) == Data("not xmp".utf8))
        #expect(throws: MetadataFiles.Problem.self) { try MetadataFiles.save(p.virtualCopy(1), marks: LibraryMetadata(rating: 1), settings: nil) }
        #expect(MetadataFiles.read(p.virtualCopy(1), over: LibraryMetadata()) == nil)
    }

    @Test func aJPEGNeverWritesItsRAWsFile() throws {
        let p = try photo("b.jpg")
        try Data("raw".utf8).write(to: dir.appendingPathComponent("b.arw"))
        let raws = dir.appendingPathComponent("b.xmp")
        try Data(#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="1"/></rdf:RDF></x:xmpmeta>"#.utf8).write(to: raws)
        let was = try Data(contentsOf: raws)
        #expect(MetadataFiles.file(for: dir.appendingPathComponent("b.arw")) == raws)
        #expect(try MetadataFiles.save(p, marks: LibraryMetadata(rating: 4), settings: nil).file.lastPathComponent == "b.jpg.xmp")
        #expect(try Data(contentsOf: raws) == was && MetadataFiles.read(p, over: LibraryMetadata())?.marks.rating == 4)
        // and its own goes where it goes, the RAW's stays
        #expect(PhotoImporter.sidecars(of: p.master, in: ["b.jpg", "b.arw", "b.xmp", "b.jpg.xmp"]).map(\.lastPathComponent) == ["b.jpg.xmp"])
        #expect(PhotoImporter.sidecars(of: dir.appendingPathComponent("b.arw"), in: ["b.jpg", "b.arw", "b.xmp", "b.jpg.xmp"]).map(\.lastPathComponent) == ["b.xmp"])
    }

    @Test func whatHasNoPlaceIsNamed() throws {
        var e = EditSettings()
        e.light.profile = ProfileSetting(name: "vivid"); e.transform.upright.mode = .guided; e.pointColor.swatches = [PointColorSwatch(color: RGB(0.5, 0.4, 0.3))]
        let left = try back(e, .init(isRAW: true, width: 6000, height: 4000)).1
        #expect(left == ["Profile", "Point Color", "Upright: Guided"])
    }
}
