import Foundation
import Testing
@testable import PhotonCore

@Suite struct SidecarTrackerTests {
    let dir: URL
    let photo: URL

    init() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tracker-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        photo = dir.appendingPathComponent("a.jpg")
        FileManager.default.createFile(atPath: photo.path, contents: Data([0]))
    }

    func settings(exposure: Double) -> EditSettings { var s = EditSettings(); s.light.exposure = exposure; return s }

    @Test func seesEditsSavedByAnotherProgram() throws {
        var t = SidecarTracker()
        let mine = settings(exposure: 0.5)
        try Sidecar.save(mine, for: photo)
        t.record(mine, for: photo)
        #expect(t.changes().isEmpty)

        let theirs = settings(exposure: -1)
        try Sidecar.save(theirs, for: photo)                 // e.g. photon-cli
        let c = t.changes()
        #expect(c.count == 1 && c.first?.photo == photo && c.first?.settings == theirs)
        #expect(t.changes().count == 1)                       // still new until recorded
        t.record(theirs, for: photo)
        #expect(t.changes().isEmpty)
    }

    @Test func aPhotoWithoutEditsThatGetsSomeAndLosesThem() throws {
        var t = SidecarTracker()
        t.record(EditSettings(), for: photo)                  // no sidecar yet
        #expect(t.changes().isEmpty)
        try Sidecar.save(settings(exposure: 1), for: photo)
        #expect(t.changes().first?.settings.light.exposure == 1)
        t.record(settings(exposure: 1), for: photo)
        try FileManager.default.removeItem(at: Sidecar.url(for: photo))     // reset elsewhere
        #expect(t.changes().first?.settings == EditSettings())
    }

    @Test func rewritingTheSameEditsIsNotAChange() throws {
        var t = SidecarTracker()
        let s = settings(exposure: 0.3)
        try Sidecar.save(s, for: photo)
        t.record(s, for: photo)
        try Sidecar.save(s, for: photo)
        #expect(t.changes().isEmpty)
    }

    @Test func anUnreadableSidecarIsSkippedAndLeftAlone() throws {
        var t = SidecarTracker()
        try Sidecar.save(settings(exposure: 0.3), for: photo)
        t.record(settings(exposure: 0.3), for: photo)
        try Data("{ half written".utf8).write(to: Sidecar.url(for: photo))
        #expect(t.changes().isEmpty)
        #expect(FileManager.default.fileExists(atPath: Sidecar.url(for: photo).path))   // not moved aside
    }

    @Test func untrackedPhotosAreIgnored() throws {
        var t = SidecarTracker()
        try Sidecar.save(settings(exposure: 2), for: photo)
        #expect(t.changes().isEmpty)
        t.record(EditSettings(), for: photo)
        t.forget(photo)
        #expect(t.changes().isEmpty && t.tracked.isEmpty)
    }
}
