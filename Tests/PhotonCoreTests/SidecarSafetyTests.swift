import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Nothing that goes wrong with a sidecar (damaged, unreadable, written by a newer Photon, two
/// writers at once) may lose the edits it held without keeping them somewhere.
@Suite struct SidecarSafetyTests {
    let dir = TestImages.dir()
    var photo: URL { dir.appendingPathComponent("a.jpg") }
    var sidecar: URL { Sidecar.url(for: photo) }

    init() { FileManager.default.createFile(atPath: dir.appendingPathComponent("a.jpg").path, contents: Data([0])) }

    func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
    /// Whether any file in the folder still holds `text`.
    func kept(_ text: String) -> Bool {
        files().contains { (try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8))?.contains(text) ?? false }
    }
    func edits(_ x: Double) -> EditSettings { var e = EditSettings(); e.light.exposure = x; return e }

    @Test func savingOverADamagedSidecarKeepsWhatItHeld() throws {
        try Sidecar.save(edits(1), snapshots: [Snapshot(name: "Keep me", settings: edits(2))], for: photo)
        var d = try Data(contentsOf: sidecar)
        d.removeLast(20)                                     // cut short by a sync service
        try d.write(to: sidecar)
        try Sidecar.save(edits(3), for: photo)
        #expect(kept("Keep me"), "the snapshot in the damaged file is gone: \(files())")
        #expect(try Sidecar.load(for: photo) == edits(3))
    }

    @Test func layersFromANewerPhotonAreKept() throws {
        try #"{"version":1,"light":{"exposure":1},"layers":[{"id":"7D8E1B0C-0000-4000-8000-000000000001","name":"Future","adjustment":{"type":"holographic","amount":5}}]}"#
            .write(to: sidecar, atomically: true, encoding: .utf8)
        var e = try #require(try Sidecar.load(for: photo))
        #expect(e.layers.isEmpty)
        e.light.contrast = 10
        try Sidecar.save(e, for: photo)
        #expect(kept("holographic"), "a layer this Photon can't read was dropped: \(files())")
        // once it's kept, later saves don't pile up copies
        let n = files().count
        e.light.contrast = 20
        try Sidecar.save(e, for: photo)
        #expect(files().count == n)
    }

    @Test func aNewerPhotonsFileIsKeptOnce() throws {
        try #"{"version":9,"light":{"exposure":1},"aurora":{"amount":5}}"#.write(to: sidecar, atomically: true, encoding: .utf8)
        var e = try #require(try Sidecar.load(for: photo))
        for c in [10.0, 20, 30] { e.light.contrast = c; try Sidecar.save(e, for: photo) }
        #expect(kept("aurora"))
        #expect(files() == ["a.jpg", "a.jpg.photon.json", "a.jpg.photon.json.bak"])
    }

    @Test func aSidecarThatCantBeReadIsNeverOverwritten() throws {
        try Sidecar.save(edits(1), for: photo)
        let before = try Data(contentsOf: sidecar)
        chmod(sidecar.path, 0)
        defer { chmod(sidecar.path, 0o644) }
        #expect(throws: SidecarError.self) { _ = try Sidecar.load(for: photo) }
        #expect(throws: SidecarError.self) { try Sidecar.save(edits(2), for: photo) }
        #expect(throws: SidecarError.self) { try Sidecar.saveMetadata(LibraryMetadata(rating: 3), for: photo) }
        chmod(sidecar.path, 0o644)
        #expect(try Data(contentsOf: sidecar) == before)
    }

    @Test func theOldNamedSidecarGoesOnlyOnceTheNewOneIsWritten() throws {
        let legacy = Sidecar.legacyURL(for: photo)
        try JSONEncoder().encode(edits(1)).write(to: legacy)
        // something in the way of the new file, so writing it fails
        try FileManager.default.createDirectory(at: sidecar.appendingPathComponent("x"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try Sidecar.save(edits(2), for: photo) }
        #expect(FileManager.default.fileExists(atPath: legacy.path))
    }

    @Test func twoWritersAtOnceLoseNothing() async throws {
        let photo = photo
        for i in 1...40 {
            try? FileManager.default.removeItem(at: sidecar)
            let e = edits(Double(i) / 10)
            async let a: Void = Task.detached { try Sidecar.save(e, for: photo) }.value
            async let b: Void = Task.detached { try Sidecar.saveMetadata(LibraryMetadata(rating: 4), for: photo) }.value
            _ = try await (a, b)
            #expect(Sidecar.metadata(for: photo)?.rating == 4, "round \(i)")
            #expect(try Sidecar.load(for: photo)?.light.exposure == Double(i) / 10, "round \(i)")
        }
        #expect(files() == ["a.jpg", "a.jpg.photon.json"])
    }

    @Test func aFolderOfOddSidecarsIsLookedAtWithoutMovingThem() throws {
        try Data("{ not json".utf8).write(to: sidecar)
        let facts = SmartCatalog.fact(PhotoItem(master: photo), needs: [.develop], membership: [:])
        #expect(!facts.hasAdjustments)
        #expect(files().contains("a.jpg.photon.json"), "\(files())")
    }
}

/// XMP from other programs can hold anything.
@Suite struct XMPSafetyTests {
    func xmp(_ attrs: String) -> Data {
        Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" \(attrs)/>
        </rdf:RDF></x:xmpmeta>
        """.utf8)
    }

    @Test(arguments: ["nan", "inf", "-inf", "1e300", "-1e300", "99999999999999999999", "", "five"])
    func aRatingThatIsNoNumberDoesntCrash(_ r: String) {
        let m = LibraryMetadataXMP.parse(xmp: xmp("xmp:Rating=\"\(r)\" xmp:Label=\"Red\""))
        #expect((0...5).contains(m?.rating ?? 0))
        #expect(m?.label == .red)
    }

    @Test(arguments: ["nan", "inf", "1e300", "-5"])
    func oddWhiteBalanceStillSaves(_ k: String) throws {
        let e = try #require(XMPDevelop.settings(xmp: xmp("crs:WhiteBalance=\"Custom\" crs:Temperature=\"\(k)\" crs:Tint=\"\(k)\" crs:Exposure2012=\"1\""), isRAW: true))
        #expect(e.light.exposure == 1)
        _ = try JSONEncoder().encode(e)                       // NaN and infinity can't be written as JSON
        if let k = e.light.whiteBalance.kelvin { #expect((2000...50000).contains(k)) }
        if let t = e.light.whiteBalance.tint { #expect(abs(t) <= 150) }
    }
}
