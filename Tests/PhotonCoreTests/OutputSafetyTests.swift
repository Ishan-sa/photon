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
        let r = try await Exporter(options: o).run([ExportJob(item: PhotoItem(master: a), settings: e)], to: shoot)
        #expect(r[0].error != nil)
        #expect(try Data(contentsOf: theirs) == before)
    }

    @Test func aMergeIsNeverWrittenOverOneOfItsPhotos() throws {
        let set = try PhotoMergeSynthFixture.bracket(in: dir)
        let hashes = try set.map { try Data(contentsOf: $0) }
        #expect(throws: (any Error).self) { _ = try PhotoMerge.mergeHDR(set, options: HDRMergeOptions(), output: set[0]) }
        #expect(try set.map { try Data(contentsOf: $0) } == hashes)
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
