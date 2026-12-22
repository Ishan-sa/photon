import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// No export, merge or enhance ever writes over an original photo.
@Suite struct OutputSafetyTests {
    let dir = TestImages.dir()
    func photo(_ name: String) -> URL {
        let u = dir.appendingPathComponent(name)
        TestImages.write(TestImages.cgImage(24, 16) { x, y in (UInt8(x * 9), UInt8(y * 9), 50) }, to: u, type: .jpeg)
        return u
    }

    @Test func exportsNeverLandOnTheOriginalsUnderAnotherSpelling() async throws {
        let a = photo("a.jpg")
        let before = try Data(contentsOf: a)
        var o = ExportOptions(); o.format = .jpeg
        var e = EditSettings(); e.light.exposure = 1
        let job = ExportJob(item: PhotoItem(master: a), settings: e)
        let other = dir.deletingLastPathComponent().appendingPathComponent(dir.lastPathComponent.uppercased())
        if FileManager.default.fileExists(atPath: other.path) {
            let r = try await Exporter(options: o).run([job], to: other)
            #expect(r[0].error != nil)
        }
        let link = dir.deletingLastPathComponent().appendingPathComponent("link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        #expect(try await Exporter(options: o).run([job], to: link)[0].error != nil)
        #expect(try Data(contentsOf: a) == before)
    }

    @Test func anotherFoldersEditedPhotoIsNotOverwritten() async throws {
        let a = photo("a.jpg")
        let shoot = dir.appendingPathComponent("Other shoot")
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        let theirs = shoot.appendingPathComponent("a.jpg")
        TestImages.write(TestImages.cgImage(5, 5) { _, _ in (1, 1, 1) }, to: theirs, type: .jpeg)
        var e = EditSettings(); e.light.exposure = 1
        try Sidecar.save(e, for: theirs)                     // a photo someone edits, not an earlier export
        let before = try Data(contentsOf: theirs)
        var o = ExportOptions(); o.format = .jpeg
        let r = try await Exporter(options: o).run([ExportJob(item: PhotoItem(master: a), settings: e)], to: shoot, existing: .replace)
        #expect(r[0].error != nil, "not even when told to replace")
        #expect(try Data(contentsOf: theirs) == before)
    }

    /// Camera numbering repeats: another shoot's photo can have the same name and no edits yet.
    @Test func anExportKeepsAFileThatIsAlreadyThere() async throws {
        let a = photo("a.jpg")
        let shoot = dir.appendingPathComponent("Untouched shoot")
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        let theirs = shoot.appendingPathComponent("A.jpg")
        TestImages.write(TestImages.cgImage(5, 5) { _, _ in (1, 1, 1) }, to: theirs, type: .jpeg)
        let before = try Data(contentsOf: theirs)
        let ex = try Exporter(options: ExportOptions()), jobs = [ExportJob(item: PhotoItem(master: a), settings: EditSettings())]
        for name in ["a 2.jpg", "a 3.jpg"] {
            let r = await ex.run(jobs, to: shoot)
            #expect(r[0].error == nil && r[0].name == name)
            #expect(FileManager.default.fileExists(atPath: shoot.appendingPathComponent(name).path))
        }
        #expect(await ex.run(jobs, to: shoot, existing: .skip)[0].error != nil)
        #expect(try Data(contentsOf: theirs) == before)
        #expect(await ex.run(jobs, to: shoot, existing: .replace)[0].error == nil)
        #expect(try Data(contentsOf: theirs) != before, "replaced only when asked")
    }

    @Test func aMergeIsNeverWrittenOverOneOfItsPhotos() throws {
        let set = try PhotoMergeSynthFixture.bracket(in: dir)
        let hashes = try set.map { try Data(contentsOf: $0) }
        #expect(throws: (any Error).self) { _ = try PhotoMerge.mergeHDR(set, options: HDRMergeOptions(), output: set[0]) }
        #expect(try set.map { try Data(contentsOf: $0) } == hashes)
    }

    @Test func enhanceNeverReplacesItsPhoto() throws {
        let a = photo("a.jpg"), before = try Data(contentsOf: a)
        var o = EnhanceOptions(); o.denoise = false; o.superResolution = true
        #expect(throws: SafeFiles.Refusal.original(a)) {
            _ = try Enhance.enhance(photo: a, isRAW: false, settings: EditSettings(), options: o, output: a)
        }
        #expect(try Data(contentsOf: a) == before)
    }

    /// Disks that can't swap two names (exFAT cards and SSDs) take the long way round. scripts/test-exfat.sh
    @Test(.enabled(if: ProcessInfo.processInfo.environment["IS_EXFAT_DIR"] != nil)) func replacingOnAnExFATDisk() throws {
        let fm = FileManager.default
        let d = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IS_EXFAT_DIR"]!).appendingPathComponent("replacing-\(UUID().uuidString)")
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: d) }
        let canvas = DocCanvas(width: 10, height: 10)
        func document(_ name: String, _ layer: String) throws -> (DocumentPackage, PhotonDocument) {
            let p = DocumentPackage(directory: d.appendingPathComponent(name))
            let id = try p.addAsset(image: TestImages.cgImage(4, 4) { _, _ in (9, 9, 9) }, format: canvas.pixelFormat)
            let doc = PhotonDocument(canvas: canvas, layers: [DocLayer(.paint(PaintContent(width: 4, height: 4, transform: .centred(in: canvas), bitmapAssetID: id)), name: layer)])
            try p.write(doc)
            return (p, doc)
        }
        let (old, _) = try document("Old.photon", "old"), (new, doc) = try document("New.photon", "new")
        #expect(throws: (any Error).self) { try SafeFiles.replacing(old.directory) { _ in throw CocoaError(.fileWriteOutOfSpace) } }
        #expect(try old.read().layers.map(\.name) == ["old"])
        let saved = try new.saveAs(to: old.directory, doc)
        #expect(try saved.read() == doc)
        #expect(doc.referencedFiles.allSatisfy { fm.fileExists(atPath: saved.assetURL($0).path) })
        #expect(try fm.contentsOfDirectory(atPath: d.path).filter { !$0.hasPrefix("._") }.sorted() == ["New.photon", "Old.photon"])
        let photo = d.appendingPathComponent("p.jpg")
        var e = EditSettings(); e.light.exposure = 1
        for x in [1.0, 2] { e.light.exposure = x; try Sidecar.save(e, for: photo) }
        #expect(try Sidecar.load(for: photo) == e)
    }

    /// Locks and checks on a save cost little: marking hundreds of photos stays quick.
    @Test func savingManySidecarsStaysQuick() throws {
        let photos = (0..<300).map { dir.appendingPathComponent("p\($0).jpg") }
        // the fastest of six batches: a real slowdown shows in all of them, a busy moment doesn't
        var ms = Double.infinity
        for rating in [3, 4] {
            for start in stride(from: 0, to: photos.count, by: 100) {
                let t = Date()
                for p in photos[start..<(start + 100)] { try Sidecar.saveMetadata(LibraryMetadata(rating: rating), for: p) }
                ms = min(ms, Date().timeIntervalSince(t) / 100 * 1000)
            }
        }
        print("sidecar save: \(ms) ms each")
        #expect(ms < 20)
    }

    @Test func anImportThatFailsLeavesNoHalfPhoto() throws {
        let a = photo("card.jpg")
        let to = dir.appendingPathComponent("library")
        // the card says the file is bigger than what could be read off it
        let c = ImportCandidate(master: a, companion: nil, captureDate: nil, fileDate: Date(), size: 999_999)
        let r = PhotoImporter.copy([c], options: ImportOptions(destination: to))
        #expect(r.imported.isEmpty && r.failures.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: to.path).isEmpty)
    }

    @Test func aDNGThatCantBeWrittenKeepsTheOneThere() throws {
        let out = dir.appendingPathComponent("m.dng")
        let px = Data(repeating: 0, count: 4 * 4 * 8)
        try LinearDNG.write(rgba: px, width: 4, height: 4, to: out, info: .init(), exif: .init(), preview: nil)
        let before = try Data(contentsOf: out)
        chmod(dir.path, 0o555)
        defer { chmod(dir.path, 0o755) }
        #expect(throws: (any Error).self) { try LinearDNG.write(rgba: px, width: 4, height: 4, to: out, info: .init(), exif: .init(), preview: nil) }
        #expect(try Data(contentsOf: out) == before)
    }
}

enum PhotoMergeSynthFixture {
    /// Three small bracketed JPEGs.
    static func bracket(in dir: URL) throws -> [URL] {
        let scene = dir.appendingPathComponent("scene.jpg")
        try PhotoMergeSynth.writeScene(to: scene, width: 300, height: 200, seed: 3)
        return try PhotoMergeSynth.bracket(from: scene, to: dir, name: "b", evs: [-2, 0, 2], maxEdge: nil, shift: false, movingObject: false, startSecond: 0).urls
    }
}
