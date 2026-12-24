import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// Lightroom-style import: listing a card (pairs as one), RAW-only copies by default, the JPEG
/// partner on request, date folders, duplicates, free names, and sources left alone.
@Suite struct PhotoImporterTests {
    private func dir(_ name: String = "") -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("import-test-\(UUID().uuidString)\(name)", isDirectory: true)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// A small JPEG, with an EXIF capture date when `captured` is "yyyy:MM:dd HH:mm:ss".
    @discardableResult
    private func jpeg(_ folder: URL, _ name: String, captured: String? = nil, shade: UInt8 = 120) -> URL {
        let w = 24, h = 16
        let data = [UInt8](repeating: shade, count: w * h * 4)
        let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                         provider: CGDataProvider(data: Data(data) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let url = folder.appendingPathComponent(name)
        let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [:]
        if let captured { props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: captured] }
        CGImageDestinationAddImage(d, cg, props as CFDictionary)
        precondition(CGImageDestinationFinalize(d))
        return url
    }

    /// A stand-in RAW: any bytes do for pairing and copying.
    @discardableResult
    private func raw(_ folder: URL, _ name: String, bytes: Int = 300, date: Date? = nil) -> URL {
        let url = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data((0..<bytes).map { UInt8($0 % 251) }))
        if let date { try! FileManager.default.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: url.path) }
        return url
    }

    private func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Every file under `folder` with its bytes and modification date.
    private func fingerprint(_ folder: URL) -> [String: String] {
        var out: [String: String] = [:]
        for p in names(folder) {
            let u = folder.appendingPathComponent(p)
            let a = try! FileManager.default.attributesOfItem(atPath: u.path)
            let data = (try? Data(contentsOf: u)) ?? Data()
            out[p] = "\(data.hashValue) \((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
        return out
    }

    /// A card: a RAW+JPEG pair, a lone JPEG, a lone RAW, and a subfolder with another pair.
    private func card() -> URL {
        let c = dir("-card")
        raw(c, "DSC0001.ARW"); jpeg(c, "DSC0001.JPG", captured: "2024:05:01 10:00:00")
        jpeg(c, "DSC0002.JPG", captured: "2024:05:01 09:00:00")
        raw(c, "DSC0003.ARW", date: Date(timeIntervalSince1970: 1_700_000_000))
        let sub = c.appendingPathComponent("101MSDCF", isDirectory: true)
        try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        raw(sub, "DSC0101.ARW"); jpeg(sub, "DSC0101.JPG", captured: "2024:06:02 12:00:00")
        FileManager.default.createFile(atPath: c.appendingPathComponent("notes.txt").path, contents: Data([1]))
        return c
    }

    @Test func pairsCollapseToTheirRAW() throws {
        let c = card()
        let top = try PhotoImporter.candidates(in: [c])
        #expect(Set(top.map(\.name)) == ["DSC0001.ARW", "DSC0002.JPG", "DSC0003.ARW"])
        let pair = try #require(top.first { $0.name == "DSC0001.ARW" })
        #expect(pair.companion?.lastPathComponent == "DSC0001.JPG" && pair.isRAW)
        #expect(pair.captureDate == PhotoInfo.exifDate("2024:05:01 10:00:00"))     // read from the JPEG partner
        // capture time order: DSC0002 (9:00), DSC0001 (10:00); DSC0003 has only its file date (2023)
        #expect(top.map(\.name) == ["DSC0003.ARW", "DSC0002.JPG", "DSC0001.ARW"])
        #expect(PhotoImporter.sorted(top, by: .name).map(\.name) == ["DSC0001.ARW", "DSC0002.JPG", "DSC0003.ARW"])

        let all = try PhotoImporter.candidates(in: [c], includeSubfolders: true)
        #expect(all.count == 4 && all.contains { $0.name == "DSC0101.ARW" && $0.companion != nil })

        // choosing just a pair's JPEG brings the pair, edited as the RAW
        let one = try PhotoImporter.candidates(in: [c.appendingPathComponent("DSC0001.JPG")])
        #expect(one.map(\.name) == ["DSC0001.ARW"] && one[0].companion != nil)
        #expect(try PhotoImporter.only(["dsc0002", "DSC0003.ARW"], in: top).map(\.name).sorted() == ["DSC0002.JPG", "DSC0003.ARW"])
        #expect(throws: (any Error).self) { try PhotoImporter.only(["nope"], in: top) }
    }

    @Test func copiesOnlyTheRAWByDefaultAndThePartnerOnRequest() throws {
        let c = card(), d1 = dir("-dest"), d2 = dir("-dest")
        let list = try PhotoImporter.candidates(in: [c])
        let r = PhotoImporter.copy(list, options: ImportOptions(destination: d1))
        #expect(r.failures.isEmpty && r.duplicates.isEmpty)
        #expect(names(d1) == ["DSC0001.ARW", "DSC0002.JPG", "DSC0003.ARW"])           // no DSC0001.JPG
        #expect(Set(r.imported.map(\.lastPathComponent)) == ["DSC0001.ARW", "DSC0002.JPG", "DSC0003.ARW"])
        #expect(try Data(contentsOf: d1.appendingPathComponent("DSC0001.ARW")) == Data(contentsOf: c.appendingPathComponent("DSC0001.ARW")))

        let r2 = PhotoImporter.copy(list, options: ImportOptions(destination: d2, withPartner: true))
        #expect(names(d2) == ["DSC0001.ARW", "DSC0001.JPG", "DSC0002.JPG", "DSC0003.ARW"])
        #expect(r2.partners.map(\.lastPathComponent) == ["DSC0001.JPG"])
        // the copies pair up again in Photon
        #expect(try PhotoScanner.scan(d2).first { $0.master.lastPathComponent == "DSC0001.ARW" }?.companion != nil)
    }

    @Test func dateFoldersUseCaptureTimeElseTheFileDate() throws {
        let c = card(), d = dir("-dest")
        let list = try PhotoImporter.candidates(in: [c], includeSubfolders: true)
        let r = PhotoImporter.copy(list, options: ImportOptions(destination: d, byDate: true, withPartner: true))
        #expect(r.failures.isEmpty)
        let fileDay = PhotoImporter.dateFolder(Date(timeIntervalSince1970: 1_700_000_000))
        #expect(PhotoImporter.dateFolder(PhotoInfo.exifDate("2024:05:01 10:00:00")!) == "2024/2024-05-01")
        #expect(Set(names(d).filter { $0.contains(".") }) == [
            "2024/2024-05-01/DSC0001.ARW", "2024/2024-05-01/DSC0001.JPG", "2024/2024-05-01/DSC0002.JPG",
            "2024/2024-06-02/DSC0101.ARW", "2024/2024-06-02/DSC0101.JPG", "\(fileDay)/DSC0003.ARW",
        ])
    }

    @Test func suspectedDuplicatesAreSkippedAndReported() throws {
        let c = card(), d = dir("-dest")
        let list = try PhotoImporter.candidates(in: [c])
        _ = PhotoImporter.copy(list, options: ImportOptions(destination: d))
        let before = fingerprint(d)
        // the same card again: everything is already there
        let plan = PhotoImporter.plan(list, options: ImportOptions(destination: d))
        #expect(plan.copies.isEmpty && plan.duplicates.count == 3)
        let r = PhotoImporter.perform(plan)
        #expect(r.imported.isEmpty && Set(r.duplicates.map(\.lastPathComponent)) == ["DSC0001.ARW", "DSC0002.JPG", "DSC0003.ARW"])
        #expect(fingerprint(d) == before)
        // allowed: copied again under free names, nothing replaced
        let again = PhotoImporter.copy(list, options: ImportOptions(destination: d, withPartner: true, skipDuplicates: false))
        #expect(Set(again.imported.map(\.lastPathComponent)) == ["DSC0001-2.ARW", "DSC0002-2.JPG", "DSC0003-2.ARW"])
        #expect(again.partners.map(\.lastPathComponent) == ["DSC0001-2.JPG"])          // the pair keeps one name
        for (k, v) in before { #expect(fingerprint(d)[k] == v) }
    }

    @Test func neverOverwritesAFileWithTheSameName() throws {
        let c = card(), d = dir("-dest")
        // a different photo already called DSC0001.ARW (another size): not a duplicate, never replaced
        raw(d, "DSC0001.ARW", bytes: 999)
        raw(d, "DSC0001-2.JPG", bytes: 5)                        // the partner's -2 name is taken too
        let before = try Data(contentsOf: d.appendingPathComponent("DSC0001.ARW"))
        let list = try PhotoImporter.candidates(in: [c]).filter { $0.name == "DSC0001.ARW" }
        let r = PhotoImporter.copy(list, options: ImportOptions(destination: d, withPartner: true))
        #expect(r.duplicates.isEmpty && r.failures.isEmpty)
        #expect(r.imported.map(\.lastPathComponent) == ["DSC0001-3.ARW"] && r.partners.map(\.lastPathComponent) == ["DSC0001-3.JPG"])
        #expect(try Data(contentsOf: d.appendingPathComponent("DSC0001.ARW")) == before)

        // two photos with one name from different card folders get distinct names
        let s1 = dir("-a"), s2 = dir("-b"), d2 = dir("-dest")
        jpeg(s1, "IMG_1.JPG", shade: 10); jpeg(s2, "IMG_1.JPG", shade: 200)
        let two = try PhotoImporter.candidates(in: [s1, s2])
        let r2 = PhotoImporter.copy(two, options: ImportOptions(destination: d2))
        #expect(names(d2) == ["IMG_1-2.JPG", "IMG_1.JPG"] && r2.failures.isEmpty)

        // a name taken after planning makes that photo fail instead of overwriting
        let d3 = dir("-dest")
        let plan = PhotoImporter.plan(two, options: ImportOptions(destination: d3))
        raw(d3, "IMG_1.JPG", bytes: 7)
        let r3 = PhotoImporter.perform(plan)
        #expect(r3.failures.count == 1)
        #expect(try Data(contentsOf: d3.appendingPathComponent("IMG_1.JPG")).count == 7)
    }

    @Test func sourcesAreNeverTouched() throws {
        let c = card(), d = dir("-dest")
        let before = fingerprint(c)
        let list = try PhotoImporter.candidates(in: [c], includeSubfolders: true)
        _ = PhotoImporter.copy(list, options: ImportOptions(destination: d, byDate: true, withPartner: true))
        _ = PhotoImporter.copy(list, options: ImportOptions(destination: d, skipDuplicates: false))
        #expect(fingerprint(c) == before)
        // Add (no destination) plans nothing
        #expect(PhotoImporter.plan(list, options: ImportOptions()).copies.isEmpty)
    }

    // MARK: Sidecars and the RAW+JPEG preference

    private func xmp(_ folder: URL, _ name: String, _ attrs: String) {
        let text = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" \(attrs)/>
        </rdf:RDF></x:xmpmeta>
        """
        FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data(text.utf8))
    }

    @Test func sidecarsAreCopiedWithTheirPhotoUnderItsNewName() throws {
        let c = dir("-card"), dest = dir("-dest")
        raw(c, "DSC1.ARW"); jpeg(c, "DSC1.JPG")
        xmp(c, "DSC1.xmp", "xmp:Rating=\"3\"")
        FileManager.default.createFile(atPath: c.appendingPathComponent("DSC1.THM").path, contents: Data([1, 2]))
        FileManager.default.createFile(atPath: c.appendingPathComponent("DSC1.WAV").path, contents: Data([3]))
        jpeg(c, "IMG2.JPG"); xmp(c, "IMG2.JPG.xmp", "xmp:Rating=\"1\"")
        let before = fingerprint(c)
        let list = try PhotoImporter.candidates(in: [c], separateJPEGs: false)
        let pair = try #require(list.first { $0.name == "DSC1.ARW" })
        #expect(pair.sidecars.map(\.lastPathComponent) == ["DSC1.THM", "DSC1.WAV", "DSC1.xmp"])
        #expect(list.first { $0.name == "IMG2.JPG" }?.sidecars.map(\.lastPathComponent) == ["IMG2.JPG.xmp"])
        // a taken name moves the photo and its sidecars to a free one together
        FileManager.default.createFile(atPath: dest.appendingPathComponent("DSC1.xmp").path, contents: Data([9]))
        let r = PhotoImporter.copy(list, options: ImportOptions(destination: dest, withPartner: true))
        #expect(r.failures.isEmpty)
        #expect(names(dest) == ["DSC1-2.ARW", "DSC1-2.JPG", "DSC1-2.THM", "DSC1-2.WAV", "DSC1-2.xmp", "DSC1.xmp", "IMG2.JPG", "IMG2.JPG.xmp"])
        #expect(Set(r.sidecars.map(\.lastPathComponent)) == ["DSC1-2.THM", "DSC1-2.WAV", "DSC1-2.xmp", "IMG2.JPG.xmp"])
        #expect(fingerprint(c) == before)
        // the copied .xmp still reads as the photo's
        #expect(LibraryMetadataXMP.read(dest.appendingPathComponent("DSC1-2.ARW"))?.rating == 3)
    }

    /// Photos edited in Photon where they are: the copies have the edits, the virtual copies and the fills.
    @Test func editsMadeInPhotonGoAlong() throws {
        let from = dir(), to = dir()
        defer { for d in [from, to] { try? FileManager.default.removeItem(at: d) } }
        let a = jpeg(from, "IMG_1.jpg", shade: 90)
        var e = EditSettings(); e.light.exposure = 1
        try Sidecar.save(e, snapshots: [Snapshot(name: "One", settings: e)], for: a)
        try Sidecar.saveMetadata({ var m = LibraryMetadata(); m.rating = 4; return m }(), for: a)
        var c = e; c.light.contrast = 20
        try Sidecar.save(c, for: VirtualCopy.id(for: a, index: 2))
        let fills = FillStore.folder(for: a)
        try FileManager.default.createDirectory(at: fills, withIntermediateDirectories: true)
        try Data([1, 2]).write(to: fills.appendingPathComponent("fill.png"))
        jpeg(from, "IMG_10.jpg", shade: 30)                     // its name starts alike: nothing of IMG_1's is its
        let before = fingerprint(from)
        // one of that name is there already
        jpeg(to, "IMG_1.jpg", shade: 200)
        var o = ImportOptions(); o.destination = to; o.byDate = false; o.skipDuplicates = false
        let r = PhotoImporter.copy(try PhotoImporter.candidates(in: [from]), options: o)
        #expect(r.failures.isEmpty && r.imported.count == 2, "\(r.failures)")
        let copy = to.appendingPathComponent("IMG_1-2.jpg")
        #expect(Sidecar.peek(for: copy) == e && Sidecar.snapshots(for: copy).count == 1 && Sidecar.metadata(for: copy)?.rating == 4)
        #expect(VirtualCopy.indices(of: copy) == [2] && Sidecar.peek(for: VirtualCopy.id(for: copy, index: 2)) == c)
        #expect(FileManager.default.fileExists(atPath: FillStore.folder(for: copy).appendingPathComponent("fill.png").path))
        #expect(Sidecar.peek(for: to.appendingPathComponent("IMG_1.jpg")) == nil && Sidecar.peek(for: to.appendingPathComponent("IMG_10.jpg")) == nil)
        #expect(fingerprint(from) == before, "the source is only read")
    }

    /// Edits left behind by a photo that's gone are never taken for the copy's.
    @Test func aCopyDoesntFindAnotherPhotosEdits() throws {
        let from = dir(), to = dir()
        defer { for d in [from, to] { try? FileManager.default.removeItem(at: d) } }
        jpeg(from, "IMG_1.jpg")
        var e = EditSettings(); e.light.exposure = -2
        try Sidecar.save(e, for: to.appendingPathComponent("IMG_1.jpg"))
        var o = ImportOptions(); o.destination = to; o.byDate = false
        let r = PhotoImporter.copy(try PhotoImporter.candidates(in: [from]), options: o)
        #expect(r.imported.map(\.lastPathComponent) == ["IMG_1-2.jpg"])
    }

    @Test func treatingJPEGsAsSeparatePhotos() throws {
        let c = dir("-card")
        raw(c, "DSC1.ARW"); jpeg(c, "DSC1.JPG"); xmp(c, "DSC1.xmp", "xmp:Rating=\"2\"")
        let paired = try PhotoImporter.candidates(in: [c], separateJPEGs: false)
        #expect(paired.map(\.name) == ["DSC1.ARW"] && paired[0].companion?.lastPathComponent == "DSC1.JPG")
        #expect(PhotoItem(master: paired[0].master, companion: paired[0].companion).fileNameWithPartner == "DSC1.ARW + JPG")
        let separate = try PhotoImporter.candidates(in: [c], separateJPEGs: true)
        #expect(Set(separate.map(\.name)) == ["DSC1.ARW", "DSC1.JPG"])
        #expect(separate.allSatisfy { $0.companion == nil })
        // the .xmp belongs to the RAW, not to the JPEG beside it
        #expect(separate.first { $0.name == "DSC1.ARW" }?.sidecars.count == 1)
        #expect(separate.first { $0.name == "DSC1.JPG" }?.sidecars.isEmpty == true)
        #expect(try PhotoScanner.scan(c, separateJPEGs: true).count == 2)
        #expect(try PhotoScanner.scan(c, separateJPEGs: false).count == 1)
    }

    /// A JPEG imported later for a RAW already in the library becomes its partner (no second photo)
    /// unless JPEGs are treated as separate photos.
    @Test func aLaterJPEGJoinsItsRAW() throws {
        let card1 = dir("-raw"), card2 = dir("-jpeg"), lib = dir("-lib")
        raw(card1, "DSC7.ARW"); jpeg(card2, "DSC7.JPG")
        _ = PhotoImporter.copy(try PhotoImporter.candidates(in: [card1]), options: ImportOptions(destination: lib))
        let later = try PhotoImporter.candidates(in: [card2], separateJPEGs: false)
        let r = PhotoImporter.copy(later, options: ImportOptions(destination: lib))
        #expect(r.imported.map(\.lastPathComponent) == ["DSC7.JPG"])
        let items = try PhotoScanner.scan(lib, separateJPEGs: false)
        #expect(items.count == 1 && items[0].isRAW && items[0].companion?.lastPathComponent == "DSC7.JPG")
        #expect(try PhotoScanner.scan(lib, separateJPEGs: true).count == 2)
    }

    @Test func developSettingsAreReadFromXMP() throws {
        let c = dir("-xmp")
        raw(c, "DSC5.ARW")
        xmp(c, "DSC5.xmp", """
        crs:Exposure2012="+0.75" crs:Contrast2012="-12" crs:Highlights2012="-40" crs:Shadows2012="+35" \
        crs:Vibrance="+20" crs:Clarity2012="+10" crs:WhiteBalance="Custom" crs:Temperature="5600" crs:Tint="+8" \
        crs:ConvertToGrayscale="False" crs:HueAdjustmentOrange="-5" crs:SaturationAdjustmentBlue="-30" crs:Sharpness="40" \
        crs:PostCropVignetteAmount="-15" crs:HasCrop="True" crs:CropLeft="0.1" crs:CropTop="0.2" crs:CropRight="0.9" crs:CropBottom="0.8" crs:CropAngle="0" \
        xmp:Rating="4"
        """)
        let e = try #require(XMPDevelop.settings(for: c.appendingPathComponent("DSC5.ARW")))
        #expect(e.light.exposure == 0.75 && e.light.contrast == -12 && e.light.highlights == -40 && e.light.shadows == 35)
        #expect(e.light.vibrance == 20 && e.light.clarity == 10)
        let wb = AdobeWhiteBalance.decoder(kelvin: 5600, tint: 8)          // the same light in the decoder's numbers
        #expect(e.light.whiteBalance.kelvin == wb.kelvin && e.light.whiteBalance.tint == wb.tint)
        #expect(e.hsl.hue[1] == -5 && e.hsl.saturation[5] == -30 && e.detail.sharpenAmount == 40 && e.effects.vignetteAmount == -15)
        #expect(abs(e.crop.x - 0.1) < 1e-9 && abs(e.crop.w - 0.8) < 1e-9 && abs(e.crop.y - 0.2) < 1e-9 && abs(e.crop.h - 0.6) < 1e-9)
        // Photon's own edits win; a photo with only a rating in its XMP has no develop settings
        let photo = c.appendingPathComponent("DSC5.ARW")
        #expect(try Sidecar.loadOrXMP(for: photo)?.light.exposure == 0.75)
        // rating it in Photon keeps those settings
        try Sidecar.saveMetadata(LibraryMetadata(rating: 2), for: photo)
        #expect(try Sidecar.load(for: photo)?.light.exposure == 0.75)
        var mine = EditSettings(); mine.light.exposure = -1
        try Sidecar.save(mine, for: photo)
        #expect(try Sidecar.loadOrXMP(for: photo)?.light.exposure == -1)
        raw(c, "DSC6.ARW"); xmp(c, "DSC6.xmp", "xmp:Rating=\"2\"")
        #expect(XMPDevelop.settings(for: c.appendingPathComponent("DSC6.ARW")) == nil)
        // a JPEG's temperature and tint are relative
        let j = try #require(XMPDevelop.settings(xmp: Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:WhiteBalance="Custom" crs:Temperature="+12" crs:Tint="-4"/>
        </rdf:RDF></x:xmpmeta>
        """.utf8), isRAW: false))
        #expect(j.light.temperature == 12 && j.light.tint == -4 && j.light.whiteBalance.kelvin == nil)
    }
}
