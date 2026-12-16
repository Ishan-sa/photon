import Testing
import Foundation
@testable import PhotonCore

private func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("is-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}
private func touch(_ dir: URL, _ names: [String]) {
    for n in names { FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data([0])) }
}

@Test func roundTrip() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    let photo = d.appendingPathComponent("a.jpg")
    var s = EditSettings(); s.light.exposure = 0.7; s.transform.vertical = 30; s.guides = [Guide(x1: 1, y1: 2, x2: 3, y2: 40)]
    try Sidecar.save(s, for: photo)
    #expect(Sidecar.url(for: photo).lastPathComponent == "a.jpg.photon.json")
    #expect(try Sidecar.load(for: photo) == s)
}

@Test func defaultDeletesFile() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    let photo = d.appendingPathComponent("a.jpg")
    var s = EditSettings(); s.light.contrast = 10
    try Sidecar.save(s, for: photo)
    try Sidecar.save(EditSettings(), for: photo)
    #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: photo).path))
}

@Test func noXattrs() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    let photo = d.appendingPathComponent("a.jpg")
    var s = EditSettings(); s.light.contrast = 10
    try Sidecar.save(s, for: photo)
    #expect((try FileManager.default.contentsOfDirectory(atPath: d.path)).sorted() == ["a.jpg", "a.jpg.photon.json"])
}

@Test func sidecarSaveReadOnlyThrows() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    chmod(d.path, 0o555)
    defer { chmod(d.path, 0o755) }
    var s = EditSettings(); s.light.contrast = 10
    #expect(throws: SidecarError.self) { try Sidecar.save(s, for: d.appendingPathComponent("a.jpg")) }
}

@Test func pairsRawAndJpeg() throws {
    let d = tempDir(); touch(d, ["DSC2.JPG", "DSC1.ARW", "DSC1.JPG", "DSC10.jpg", "notes.txt"])
    let items = try PhotoScanner.scan(d)
    #expect(items.map(\.master.lastPathComponent) == ["DSC1.ARW", "DSC2.JPG", "DSC10.jpg"])
    #expect(items[0].companion?.lastPathComponent == "DSC1.JPG")
    #expect(items[0].badge == "RAW+JPG")
}

@Test func skipsAppleDouble() throws {
    let d = tempDir(); touch(d, ["._a.jpg", "a.jpg", ".hidden.jpg", "a.jpg.photon.json"])
    #expect(try PhotoScanner.scan(d).map(\.master.lastPathComponent) == ["a.jpg"])
}

@Test func stripsStraightened() {
    #expect(ExportNaming.outputName(for: PhotoItem(master: URL(fileURLWithPath: "/x/DSC03868 - straightened.jpg"))) == "DSC03868.jpg")
    #expect(ExportNaming.outputName(for: PhotoItem(master: URL(fileURLWithPath: "/x/DSC03868 - straightened 2.jpg"))) == "DSC03868.jpg")
    #expect(ExportNaming.outputName(for: PhotoItem(master: URL(fileURLWithPath: "/x/DSC1.ARW"))) == "DSC1.jpg")
}

@Test func straightenedWins() {
    let plain = PhotoItem(master: URL(fileURLWithPath: "/x/A.jpg"))
    let str = PhotoItem(master: URL(fileURLWithPath: "/x/A - straightened.jpg"))
    let other = PhotoItem(master: URL(fileURLWithPath: "/x/B.jpg"))
    let r = ExportNaming.plan([plain, str, other])
    #expect(r.keep == [str, other])
    #expect(r.skipped.count == 1 && r.skipped[0].0 == plain)
}

@Test func exportFolderNames() {
    let f = URL(fileURLWithPath: "/a/7670 156 St (Left Side) - Edit")
    #expect(ExportNaming.exportFolder(for: f, preset: .fullRes).path == "/a/7670 156 St (Left Side) - Edit - Export")
    #expect(ExportNaming.exportFolder(for: f, preset: .mls).path == "/a/7670 156 St (Left Side) - Edit - MLS")
}

/// Runs on a real exFAT volume when IS_EXFAT_DIR points at one (scripts/test-exfat.sh mounts one).
@Test func noAppleDoubleOnExFAT() throws {
    guard let root = ProcessInfo.processInfo.environment["IS_EXFAT_DIR"] else { return }
    let d = URL(fileURLWithPath: root).appendingPathComponent("t-\(UUID().uuidString)")
    try FileHygiene.makeDirectory(d)
    touch(d, ["a.jpg"]); FileHygiene.dropAppleDouble(for: d.appendingPathComponent("a.jpg"))
    var s = EditSettings(); s.light.contrast = 10
    try Sidecar.save(s, for: d.appendingPathComponent("a.jpg"))
    #expect((try FileManager.default.contentsOfDirectory(atPath: d.path)).sorted() == ["a.jpg", "a.jpg.photon.json"])
    #expect(!FileManager.default.fileExists(atPath: URL(fileURLWithPath: root).appendingPathComponent("._" + d.lastPathComponent).path))
}

@Test func sidecarMissingKeysUseDefaults() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    let photo = d.appendingPathComponent("a.jpg")
    try #"{"transform": {"vertical": 12}, "light": {"exposure": 0.5}}"#.write(to: Sidecar.url(for: photo), atomically: true, encoding: .utf8)
    let s = try #require(try Sidecar.load(for: photo))
    #expect(s.transform.vertical == 12 && s.transform.scale == 100 && s.transform.constrainCrop)
    #expect(s.light.exposure == 0.5 && s.crop.isFull)
}

@Test func unreadableSidecarIsKept() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    let photo = d.appendingPathComponent("a.jpg")
    try "not json".write(to: Sidecar.url(for: photo), atomically: true, encoding: .utf8)
    #expect(throws: SidecarError.self) { try Sidecar.load(for: photo) }
    let bak = Sidecar.url(for: photo).appendingPathExtension("bak")
    #expect(try String(contentsOf: bak, encoding: .utf8) == "not json")
}

@Test func extraRastersWithSameNameStayVisible() throws {
    let d = tempDir(); touch(d, ["DSC1.jpg", "DSC1.tif", "DSC2.ARW", "DSC2.JPG", "DSC2.heic"])
    let items = try PhotoScanner.scan(d)
    #expect(Set(items.map(\.master.lastPathComponent)) == ["DSC1.jpg", "DSC1.tif", "DSC2.ARW", "DSC2.heic"])
    #expect(items.first { $0.master.lastPathComponent == "DSC2.ARW" }?.companion?.lastPathComponent == "DSC2.JPG")
}

@Test func legacySidecarIsReadThenReplaced() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    let photo = d.appendingPathComponent("a.jpg")
    try Data(#"{"version":1,"light":{"exposure":0.5}}"#.utf8).write(to: d.appendingPathComponent("a.jpg.infocus.json"))
    var e = try #require(try Sidecar.load(for: photo))
    #expect(e.light.exposure == 0.5)
    e.light.contrast = 10
    try Sidecar.save(e, for: photo)
    #expect((try FileManager.default.contentsOfDirectory(atPath: d.path)).sorted() == ["a.jpg", "a.jpg.photon.json"])
    #expect(try Sidecar.load(for: photo)?.light.contrast == 10)
}
