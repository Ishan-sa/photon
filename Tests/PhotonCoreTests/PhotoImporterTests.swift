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
}
